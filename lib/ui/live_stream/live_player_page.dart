import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../live_stream/live_models.dart';
import '../../live_stream/live_store.dart';
import '../../zh_script.dart';
import 'live_pages.dart' show liveCoverHeaders, livePlatformColor;

/// 仓鼠直播间：media_kit（mpv）播 FLV/HLS，无弹幕。
/// 清晰度/线路可切；报错、断流、停摆自动逐条换线，
/// 全部线路失败后重签一次地址再试，仍失败才停在错误态等手动重试。
class LivePlayerPage extends StatefulWidget {
  const LivePlayerPage({
    super.key,
    required this.store,
    required this.site,
    required this.room,
  });

  final LiveStore store;
  final LiveSite site;
  final LiveRoom room;

  @override
  State<LivePlayerPage> createState() => _LivePlayerPageState();
}

class _LivePlayerPageState extends State<LivePlayerPage> {
  late final Player _player;
  late final VideoController _videoController;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  late LiveRoom _room;
  LiveRoomDetail? _detail;
  List<LiveQuality> _qualities = const [];
  var _qualityIndex = 0;
  List<LiveStreamUrl> _urls = const [];
  var _urlIndex = 0;

  var _loading = true;
  var _loadingText = '正在进入直播间…';
  String? _error;
  var _notLive = false;
  var _playing = false;
  var _buffering = false;
  var _muted = false;
  var _fullscreen = false;
  var _controlsVisible = true;
  Timer? _controlsTimer;
  Timer? _watchdog;
  var _generation = 0;
  var _resigned = false;
  DateTime _attemptStarted = DateTime.now();
  DateTime _lastProgress = DateTime.now();
  Duration _lastPosition = Duration.zero;
  var _hasFrames = false;

  @override
  void initState() {
    super.initState();
    _room = widget.room;
    _player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 64 * 1024 * 1024,
        logLevel: MPVLogLevel.error,
      ),
    );
    _videoController = VideoController(_player);
    _subscriptions.addAll([
      _player.stream.playing.listen((value) {
        if (!mounted) return;
        setState(() {
          _playing = value;
          if (value) _loading = false;
        });
        if (value) _lastProgress = DateTime.now();
      }),
      _player.stream.buffering.listen((value) {
        if (!mounted) return;
        setState(() => _buffering = value);
        if (!value) _lastProgress = DateTime.now();
      }),
      _player.stream.position.listen((position) {
        if (position != _lastPosition) {
          _lastPosition = position;
          _lastProgress = DateTime.now();
        }
      }),
      _player.stream.videoParams.listen((params) {
        final w = params.dw ?? params.w ?? 0;
        final h = params.dh ?? params.h ?? 0;
        if (w > 0 && h > 0) {
          _hasFrames = true;
          _lastProgress = DateTime.now();
          if (mounted && _loading) setState(() => _loading = false);
        }
      }),
      _player.stream.error.listen((_) => _onStreamFailure('播放出错')),
      _player.stream.completed.listen((completed) {
        // 直播流 EOS 多为地址失效/被踢线，换线重连。
        if (completed) _onStreamFailure('直播流中断', force: true);
      }),
    ]);
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) => _tick());
    _loadRoom();
    _armControlsTimer();
  }

  @override
  void dispose() {
    _generation++;
    _watchdog?.cancel();
    _controlsTimer?.cancel();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    // 站点请求中吸收的 cookie 落盘。
    unawaited(widget.store.persistCookies());
    unawaited(_player.dispose());
    if (_fullscreen) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  // -------------------------------------------------------------- 加载/取流

  Future<void> _loadRoom() async {
    final gen = ++_generation;
    setState(() {
      _loading = true;
      _loadingText = '正在进入直播间…';
      _error = null;
      _notLive = false;
      _resigned = false;
    });
    try {
      final detail = await widget.site.roomDetail(widget.room.roomId);
      if (!mounted || gen != _generation) return;
      _detail = detail;
      setState(() => _room = detail.room);
      // 进房记历史（详情字段比卡片全）。
      unawaited(widget.store.addHistory(detail.room));
      if (!detail.room.isLive) {
        setState(() {
          _loading = false;
          _notLive = true;
        });
        return;
      }
      final qualities = await widget.site.playQualities(detail);
      if (!mounted || gen != _generation) return;
      if (qualities.isEmpty) {
        setState(() {
          _loading = false;
          _error = '没有可用的清晰度，可能未开播或被风控';
        });
        return;
      }
      _qualities = qualities;
      _qualityIndex = 0;
      await _playQuality(0, gen: gen);
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _error = '进入直播间失败：$e';
      });
    }
  }

  Future<void> _playQuality(int index, {int? gen}) async {
    final detail = _detail;
    if (detail == null || index < 0 || index >= _qualities.length) return;
    final generation = gen ?? ++_generation;
    setState(() {
      _qualityIndex = index;
      _loading = true;
      _loadingText = '正在取${_qualities[index].name}线路…';
      _error = null;
      _resigned = false;
    });
    try {
      final urls = await widget.site.playUrls(detail, _qualities[index]);
      if (!mounted || generation != _generation) return;
      if (urls.isEmpty) {
        setState(() {
          _loading = false;
          _error = '${_qualities[index].name}没有可用线路，换个清晰度试试';
        });
        return;
      }
      _urls = urls;
      await _openUrl(0, generation);
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '取流失败：$e';
      });
    }
  }

  Future<void> _openUrl(int index, int generation) async {
    if (index < 0 || index >= _urls.length) return;
    final stream = _urls[index];
    setState(() {
      _urlIndex = index;
      _loading = true;
      _loadingText = _urls.length > 1
          ? '正在连接线路 ${index + 1}/${_urls.length}…'
          : '正在连接直播流…';
      _error = null;
    });
    _hasFrames = false;
    _attemptStarted = DateTime.now();
    _lastProgress = DateTime.now();
    _lastPosition = Duration.zero;
    await _applyUserAgent(stream.headers);
    if (!mounted || generation != _generation) return;
    try {
      await _player.open(
        Media(
          stream.url,
          httpHeaders: stream.headers.isEmpty ? null : stream.headers,
        ),
      );
    } catch (_) {
      _onStreamFailure('线路连接失败');
    }
  }

  /// mpv 会用自己的 user-agent 覆盖 http-header-fields 里的 UA，
  /// 部分 CDN 校验 UA，显式同步一次（照影视直播的经验）。
  Future<void> _applyUserAgent(Map<String, String> headers) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    var agent =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'user-agent' &&
          entry.value.trim().isNotEmpty) {
        agent = entry.value.trim();
        break;
      }
    }
    try {
      await platform.setProperty(
        'user-agent',
        agent,
        waitForInitialization: true,
      );
    } catch (_) {}
  }

  /// 报错/断流/停摆统一走换线：逐条试完后重签地址再试一轮。
  void _onStreamFailure(String reason, {bool force = false}) {
    if (!mounted || _notLive || _error != null) return;
    // 起播后短时间内的伪错误（切清晰度残留）忽略：有画面且在播不换线。
    // 断流 EOS / 停摆看门狗走 force，不受此守卫影响。
    if (!force && _hasFrames && _playing && !_buffering) return;
    final generation = _generation;
    if (_urlIndex + 1 < _urls.length) {
      unawaited(_openUrl(_urlIndex + 1, generation));
      return;
    }
    if (!_resigned && _detail != null && _qualities.isNotEmpty) {
      // 地址可能过期（斗鱼约 5 分钟）：重签一次再逐条试。
      _resigned = true;
      unawaited(_resignUrls(generation));
      return;
    }
    setState(() {
      _loading = false;
      _error = '$reason，所有线路都试过了';
    });
  }

  Future<void> _resignUrls(int generation) async {
    final detail = _detail;
    if (detail == null) return;
    setState(() {
      _loading = true;
      _loadingText = '线路失效，正在重新取流…';
    });
    try {
      final urls = await widget.site.playUrls(
        detail,
        _qualities[_qualityIndex],
      );
      if (!mounted || generation != _generation) return;
      if (urls.isEmpty) {
        setState(() {
          _loading = false;
          _error = '重新取流没有可用线路';
        });
        return;
      }
      _urls = urls;
      await _openUrl(0, generation);
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '重新取流失败：$e';
      });
    }
  }

  /// 停摆看门狗：连接 18 秒无画面、或播放中 12 秒无进度/长缓冲，换线。
  void _tick() {
    if (!mounted || _error != null || _notLive || _urls.isEmpty) return;
    final now = DateTime.now();
    if (_loading && !_hasFrames) {
      if (now.difference(_attemptStarted) > const Duration(seconds: 18)) {
        _onStreamFailure('线路连接超时', force: true);
      }
      return;
    }
    if (_playing || _buffering) {
      if (now.difference(_lastProgress) > const Duration(seconds: 12)) {
        _lastProgress = now;
        _onStreamFailure('直播停摆', force: true);
      }
    }
  }

  // -------------------------------------------------------------- 控制

  void _armControlsTimer() {
    _controlsTimer?.cancel();
    _controlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing && _error == null) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _armControlsTimer();
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
    _armControlsTimer();
  }

  Future<void> _toggleMute() async {
    setState(() => _muted = !_muted);
    await _player.setVolume(_muted ? 0 : 100);
  }

  Future<void> _setFullscreen(bool value) async {
    setState(() {
      _fullscreen = value;
      _controlsVisible = true;
    });
    _armControlsTimer();
    if (value) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
      );
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  Future<void> _pickQuality() async {
    if (_qualities.isEmpty) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(zh('清晰度'))),
            for (var i = 0; i < _qualities.length; i++)
              ListTile(
                title: Text(zh(_qualities[i].name)),
                trailing: i == _qualityIndex
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(i),
              ),
          ],
        ),
      ),
    );
    if (picked != null && picked != _qualityIndex && mounted) {
      await _playQuality(picked);
    }
  }

  Future<void> _pickLine() async {
    if (_urls.isEmpty) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(zh('线路'))),
            for (var i = 0; i < _urls.length; i++)
              ListTile(
                title: Text(zh('线路 ${i + 1}')),
                subtitle: Text(
                  Uri.tryParse(_urls[i].url)?.host ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: i == _urlIndex
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(i),
              ),
          ],
        ),
      ),
    );
    if (picked != null && picked != _urlIndex && mounted) {
      _resigned = false;
      await _openUrl(picked, _generation);
    }
  }

  // -------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) _setFullscreen(false);
      },
      child: Scaffold(
        backgroundColor: _fullscreen ? Colors.black : null,
        body: _fullscreen
            ? _videoArea(expand: true)
            : SafeArea(
                child: Column(
                  children: [
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: _videoArea(expand: false),
                    ),
                    Expanded(child: _infoArea()),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _videoArea({required bool expand}) {
    final showSpinner =
        _error == null && !_notLive && (_loading || _buffering);
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: expand ? StackFit.expand : StackFit.loose,
        children: [
          Positioned.fill(
            child: Video(
              controller: _videoController,
              controls: NoVideoControls,
              fill: Colors.black,
              fit: BoxFit.contain,
              pauseUponEnteringBackgroundMode: false,
            ),
          ),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleControls,
              onDoubleTap: _togglePlay,
            ),
          ),
          if (showSpinner)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 10,
                children: [
                  const CircularProgressIndicator(color: Colors.white),
                  if (_loading)
                    Text(
                      zh(_loadingText),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                ],
              ),
            ),
          if (_notLive) _centerMessage('主播未开播', retryLabel: '刷新状态'),
          if (_error != null) _centerMessage(_error!, retryLabel: '重试'),
          if (_controlsVisible) ...[
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _topBar(),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: _bottomBar(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _centerMessage(String message, {required String retryLabel}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Icon(
              _notLive ? Icons.tv_off_rounded : Icons.cloud_off_rounded,
              color: Colors.white70,
              size: 38,
            ),
            Text(
              zh(message),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
            FilledButton.tonal(
              onPressed: _loadRoom,
              child: Text(zh(retryLabel)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black54, Colors.transparent],
        ),
      ),
      padding: EdgeInsets.fromLTRB(4, _fullscreen ? 10 : 2, 8, 14),
      child: Row(
        children: [
          IconButton(
            tooltip: zh('返回'),
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: () {
              if (_fullscreen) {
                _setFullscreen(false);
              } else {
                Navigator.of(context).maybePop();
              }
            },
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _room.title.isEmpty ? zh('直播间') : _room.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  [
                    _room.platform.label,
                    if (_room.nick.isNotEmpty) _room.nick,
                    if (_room.watching.isNotEmpty)
                      '${_room.watching}人看过',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          ListenableBuilder(
            listenable: widget.store,
            builder: (context, _) {
              final fav = widget.store.isFavorite(_room);
              return IconButton(
                tooltip: zh(fav ? '取消关注' : '关注'),
                icon: Icon(
                  fav
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: fav ? Colors.redAccent : Colors.white,
                ),
                onPressed: () => widget.store.toggleFavorite(_room),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final qualityName = _qualities.isEmpty
        ? zh('清晰度')
        : _qualities[_qualityIndex.clamp(0, _qualities.length - 1)].name;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black54, Colors.transparent],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(4, 14, 8, 2),
      child: Row(
        children: [
          IconButton(
            tooltip: zh(_playing ? '暂停' : '播放'),
            icon: Icon(
              _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: Colors.white,
            ),
            onPressed: _error != null || _notLive ? null : _togglePlay,
          ),
          IconButton(
            tooltip: zh(_muted ? '取消静音' : '静音'),
            icon: Icon(
              _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Colors.white,
            ),
            onPressed: _toggleMute,
          ),
          IconButton(
            tooltip: zh('重新取流'),
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            onPressed: _loadRoom,
          ),
          const Spacer(),
          TextButton(
            onPressed: _qualities.isEmpty ? null : _pickQuality,
            child: Text(
              zh(qualityName),
              style: const TextStyle(color: Colors.white),
            ),
          ),
          TextButton(
            onPressed: _urls.length < 2 ? null : _pickLine,
            child: Text(
              zh(_urls.isEmpty ? '线路' : '线路 ${_urlIndex + 1}'),
              style: const TextStyle(color: Colors.white),
            ),
          ),
          IconButton(
            tooltip: zh(_fullscreen ? '退出全屏' : '横屏全屏'),
            icon: Icon(
              _fullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              color: Colors.white,
            ),
            onPressed: () => _setFullscreen(!_fullscreen),
          ),
        ],
      ),
    );
  }

  Widget _infoArea() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final intro = _detail?.intro ?? '';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      children: [
        Text(
          _room.title.isEmpty ? zh('直播间') : _room.title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          spacing: 10,
          children: [
            if (_room.avatar.isNotEmpty)
              ClipOval(
                child: Image.network(
                  _room.avatar,
                  width: 40,
                  height: 40,
                  fit: BoxFit.cover,
                  headers: liveCoverHeaders(_room.platform),
                  cacheWidth: 120,
                  cacheHeight: 120,
                  errorBuilder: (_, _, _) => CircleAvatar(
                    radius: 20,
                    backgroundColor: livePlatformColor(
                      _room.platform,
                    ).withValues(alpha: 0.2),
                    child: const Icon(Icons.person_rounded, size: 20),
                  ),
                ),
              )
            else
              CircleAvatar(
                radius: 20,
                backgroundColor: livePlatformColor(
                  _room.platform,
                ).withValues(alpha: 0.2),
                child: const Icon(Icons.person_rounded, size: 20),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _room.nick.isEmpty ? zh('主播') : _room.nick,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    [
                      _room.platform.label,
                      if (_room.categoryName.isNotEmpty) _room.categoryName,
                      if (_room.watching.isNotEmpty)
                        '${_room.watching}人看过'
                      else if (_room.online > 0)
                        '${formatWatching(_room.online)}人看过',
                      _room.isLive ? zh('直播中') : zh('未开播'),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            ListenableBuilder(
              listenable: widget.store,
              builder: (context, _) {
                final fav = widget.store.isFavorite(_room);
                return FilledButton.tonalIcon(
                  onPressed: () => widget.store.toggleFavorite(_room),
                  icon: Icon(
                    fav
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 18,
                  ),
                  label: Text(zh(fav ? '已关注' : '关注')),
                );
              },
            ),
          ],
        ),
        if (_qualities.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            zh('清晰度'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < _qualities.length; i++)
                ChoiceChip(
                  label: Text(zh(_qualities[i].name)),
                  selected: i == _qualityIndex,
                  onSelected: (_) {
                    if (i != _qualityIndex) _playQuality(i);
                  },
                ),
            ],
          ),
        ],
        if (_urls.length > 1) ...[
          const SizedBox(height: 16),
          Text(
            zh('线路'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < _urls.length; i++)
                ChoiceChip(
                  label: Text(zh('线路 ${i + 1}')),
                  selected: i == _urlIndex,
                  onSelected: (_) {
                    if (i != _urlIndex) {
                      _resigned = false;
                      _openUrl(i, _generation);
                    }
                  },
                ),
            ],
          ),
        ],
        if (intro.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            zh('直播间简介'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            intro,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.55,
            ),
          ),
        ],
      ],
    );
  }
}
