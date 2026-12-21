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
///
/// 信息页结构借鉴 Focus Live：顶部主播/平台/分区 + 热度行（右侧
/// 「原画 线路1」可点切换画质/线路），页签只有「直播间信息」，
/// 下方信息卡（头像/主播/平台、标题、分区/房间号/人气/粉丝/已开播
/// chips）与简介卡。粉丝/热度/开播时间等可选字段缺失时不显示对应 chip。
///
/// 自动换线刻意做钝（虎牙多线路曾来回切）：有画面后报错先观察、
/// 停摆判定放宽、起播后有最短停留、换线有冷却与次数上限；
/// 手动选线后锁定，只有彻底断流（连续报错/长时间无帧/EOS 后无恢复）
/// 才自动切走，且锁定转移到新线路防连环切换。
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

class _LivePlayerPageState extends State<LivePlayerPage>
    with SingleTickerProviderStateMixin {
  // 自动换线阈值（放宽版，宁可多等几秒也不来回切）。
  static const _connectTimeout = Duration(seconds: 30);
  static const _manualConnectTimeout = Duration(seconds: 45);
  static const _stallTimeout = Duration(seconds: 25);
  static const _manualStallTimeout = Duration(seconds: 35);
  static const _minDwellAfterFrames = Duration(seconds: 25);
  static const _autoSwitchCooldown = Duration(seconds: 12);
  static const _severeNoProgress = Duration(seconds: 12);
  static const _maxAutoSwitches = 6;

  late final Player _player;
  late final VideoController _videoController;
  late final TabController _tabController;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  /// 每 30 秒跳一次，仅刷新「已开播时长」文本，不重建整页。
  final _minuteTick = ValueNotifier<int>(0);
  var _tickCount = 0;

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
  var _userPaused = false;
  var _controlsVisible = true;
  Timer? _controlsTimer;
  Timer? _watchdog;
  Timer? _failureTimer;
  var _generation = 0;
  var _resigned = false;
  DateTime _attemptStarted = DateTime.now();
  DateTime _lastProgress = DateTime.now();
  Duration _lastPosition = Duration.zero;
  var _hasFrames = false;
  DateTime? _firstFrameAt;

  // 自动换线防抖状态。
  var _manualLineLock = false;
  var _autoSwitchCount = 0;
  DateTime? _lastAutoSwitchAt;
  var _errorStreak = 0;
  DateTime? _eosAt;

  @override
  void initState() {
    super.initState();
    _room = widget.room;
    _tabController = TabController(length: 1, vsync: this);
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
        // 缓冲结束不单独算进度（防抖动误判），只在已有画面时刷新。
        if (!value && _hasFrames && _playing) {
          _lastProgress = DateTime.now();
        }
      }),
      _player.stream.position.listen((position) {
        if (position != _lastPosition) {
          _lastPosition = position;
          _lastProgress = DateTime.now();
          // 真有进度推进 = 流活着，清掉报错计数与 EOS 标记。
          _errorStreak = 0;
          _eosAt = null;
        }
      }),
      _player.stream.videoParams.listen((params) {
        final w = params.dw ?? params.w ?? 0;
        final h = params.dh ?? params.h ?? 0;
        if (w > 0 && h > 0) {
          if (!_hasFrames) {
            _hasFrames = true;
            _firstFrameAt = DateTime.now();
            _errorStreak = 0;
            _eosAt = null;
          }
          _lastProgress = DateTime.now();
          if (mounted && _loading) setState(() => _loading = false);
        }
      }),
      _player.stream.error.listen((_) => _onPlayerError()),
      _player.stream.completed.listen((completed) {
        if (completed) _onEos();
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
    _failureTimer?.cancel();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _tabController.dispose();
    _minuteTick.dispose();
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
    _failureTimer?.cancel();
    setState(() {
      _loading = true;
      _loadingText = '正在进入直播间…';
      _error = null;
      _notLive = false;
      _resigned = false;
      _manualLineLock = false;
      _autoSwitchCount = 0;
      _lastAutoSwitchAt = null;
      _errorStreak = 0;
      _eosAt = null;
      _userPaused = false;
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
    _failureTimer?.cancel();
    setState(() {
      _qualityIndex = index;
      _loading = true;
      _loadingText = '正在取${_qualities[index].name}线路…';
      _error = null;
      _resigned = false;
      _errorStreak = 0;
      _eosAt = null;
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
    _failureTimer?.cancel();
    setState(() {
      _urlIndex = index;
      _loading = true;
      _loadingText = _urls.length > 1
          ? '正在连接线路 ${index + 1}/${_urls.length}…'
          : '正在连接直播流…';
      _error = null;
    });
    _hasFrames = false;
    _firstFrameAt = null;
    _errorStreak = 0;
    _eosAt = null;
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
      // open 本身抛错是确凿失败，不走防抖观察，直接换线（仍受上限约束）。
      _autoAdvance('线路连接失败');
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

  // ---------------------------------------------------- 自动换线（防抖版）

  bool get _failureGuarded =>
      !mounted || _notLive || _error != null || _urls.isEmpty || _userPaused;

  /// 播放器报错：先观察，不立刻换线。
  /// - 有画面且进度刚推进过：伪错误，忽略（position 推进会清计数）。
  /// - 有画面：连续 ≥3 次且 ≥10 秒无进度才算彻底断流换线；
  ///   否则挂一个延迟复查，期间恢复就作罢。
  /// - 无画面（连接中）：给足连接时间，报错多次/超时才换；
  ///   手动锁定线路给更久（45 秒量级）。
  void _onPlayerError() {
    if (_failureGuarded) return;
    final now = DateTime.now();
    _errorStreak++;
    final attemptElapsed = now.difference(_attemptStarted);
    // 刚切线 3 秒内的报错多为上一条流的残留，先攒计数不动作。
    if (attemptElapsed < const Duration(seconds: 3) && _errorStreak < 3) {
      return;
    }
    if (_hasFrames) {
      final noProgress = now.difference(_lastProgress);
      if (_playing && noProgress < const Duration(seconds: 8)) return;
      if (_errorStreak >= 3 &&
          noProgress >= const Duration(seconds: 10)) {
        _autoAdvance('播放出错'); // 彻底断流：手动锁定也切
        return;
      }
      _scheduleFailureRecheck('播放出错');
      return;
    }
    // 连接中无画面。
    if (_manualLineLock) {
      if (attemptElapsed < const Duration(seconds: 20) &&
          _errorStreak < 5) {
        return;
      }
    } else if (attemptElapsed < const Duration(seconds: 8) &&
        _errorStreak < 3) {
      return;
    }
    _autoAdvance('线路连接失败');
  }

  /// EOS（断流/被踢线）：不立刻切，先等几秒确认无恢复再换线；
  /// 手动锁定/刚起播时等更久。期间有新进度则作罢。
  void _onEos() {
    if (_failureGuarded) return;
    final now = DateTime.now();
    if (now.difference(_attemptStarted) < const Duration(seconds: 3) &&
        !_hasFrames) {
      return; // 切线残留
    }
    _eosAt = now;
    _errorStreak += 2;
    if (!_hasFrames) {
      _autoAdvance('直播流中断');
      return;
    }
    final dwell = _firstFrameAt == null
        ? _minDwellAfterFrames
        : now.difference(_firstFrameAt!);
    final wait = (_manualLineLock || dwell < _minDwellAfterFrames)
        ? const Duration(seconds: 8)
        : const Duration(seconds: 4);
    _scheduleFailureRecheck('直播流中断', delay: wait);
  }

  /// 延迟复查：到期仍长时间无进度才换线；已恢复（进度推进）则作罢。
  void _scheduleFailureRecheck(
    String reason, {
    Duration delay = const Duration(seconds: 6),
  }) {
    _failureTimer?.cancel();
    _failureTimer = Timer(delay, () {
      if (_failureGuarded) return;
      final noProgress = DateTime.now().difference(_lastProgress);
      if (noProgress >= _severeNoProgress ||
          (_eosAt != null && noProgress >= const Duration(seconds: 8))) {
        _autoAdvance(reason);
      } else if (_errorStreak > 0 &&
          noProgress >= const Duration(seconds: 6)) {
        // 还没到彻底断流线，再观察一轮（恢复了 position 会清计数）。
        _scheduleFailureRecheck(reason, delay: const Duration(seconds: 5));
      }
    });
  }

  /// 真正执行自动换线：受冷却与次数上限约束，逐条试完后重签一次。
  /// 手动锁定时只有调用方判定「彻底断流」才会走到这里，
  /// 锁定转移到新线路，防止切过去又连环自动切。
  void _autoAdvance(String reason) {
    if (_failureGuarded) return;
    if (_autoSwitchCount >= _maxAutoSwitches) {
      setState(() {
        _loading = false;
        _error = '$reason，自动换线已达上限，请手动选线或重试';
      });
      return;
    }
    final now = DateTime.now();
    final lastSwitch = _lastAutoSwitchAt;
    if (lastSwitch != null &&
        now.difference(lastSwitch) < _autoSwitchCooldown &&
        _hasFrames) {
      // 冷却内不切：挂复查，冷却后若仍无进度再切，恢复则作罢。
      _scheduleFailureRecheck(
        reason,
        delay: _autoSwitchCooldown - now.difference(lastSwitch),
      );
      return;
    }
    _autoSwitchCount++;
    _lastAutoSwitchAt = now;
    _failureTimer?.cancel();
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

  /// 看门狗：连接 30 秒无画面（手动锁定 45 秒）、播放中 25 秒无进度
  /// （手动锁定 35 秒）才换线。位置只要还在推进就永不触发。
  void _tick() {
    if (++_tickCount % 15 == 0) _minuteTick.value++;
    if (_failureGuarded) return;
    final now = DateTime.now();
    if (_loading && !_hasFrames) {
      // 位置在推进（哪怕视频参数还没报）说明流活着，不算连接超时。
      if (now.difference(_lastProgress) < const Duration(seconds: 10) &&
          _lastPosition > Duration.zero) {
        return;
      }
      final timeout =
          _manualLineLock ? _manualConnectTimeout : _connectTimeout;
      if (now.difference(_attemptStarted) > timeout) {
        _autoAdvance('线路连接超时');
      }
      return;
    }
    if (_playing || _buffering) {
      final timeout = _manualLineLock ? _manualStallTimeout : _stallTimeout;
      if (now.difference(_lastProgress) > timeout) {
        _autoAdvance('直播停摆');
      }
    }
  }

  // -------------------------------------------------------------- 手动切换

  /// 手动选线：锁定该线路，自动换线只在彻底断流时才介入。
  /// 点当前线路 = 只锁定不重连（出错态则重连）。
  void _manualSelectLine(int index) {
    if (index < 0 || index >= _urls.length) return;
    final sameLine = index == _urlIndex;
    _userPaused = false;
    setState(() {
      _manualLineLock = true;
      _autoSwitchCount = 0;
      _lastAutoSwitchAt = null;
    });
    if (sameLine && _error == null && (_playing || _hasFrames)) return;
    _resigned = false;
    unawaited(_openUrl(index, _generation));
  }

  /// 手动选画质：解除线路锁定（新画质的线路列表是另一套）。
  void _manualSelectQuality(int index) {
    if (index == _qualityIndex && _error == null) return;
    _userPaused = false;
    setState(() {
      _manualLineLock = false;
      _autoSwitchCount = 0;
      _lastAutoSwitchAt = null;
    });
    unawaited(_playQuality(index));
  }

  void _unlockLine() {
    if (!_manualLineLock) return;
    setState(() => _manualLineLock = false);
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
      _userPaused = true;
      await _player.pause();
    } else {
      _userPaused = false;
      _lastProgress = DateTime.now();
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

  // ------------------------------------------------------- 画质/线路选择器

  String get _qualityName => _qualities.isEmpty
      ? '清晰度'
      : _qualities[_qualityIndex.clamp(0, _qualities.length - 1)].name;

  String get _lineLabel =>
      _urls.isEmpty ? '线路' : '线路 ${_urlIndex + 1}';

  /// 画质+线路合一的底部弹层：内容可滚动、选项网格排布，
  /// 横屏（高度小）也能完整看到全部 6 条线路（网格 6 列 + 滚动兜底）。
  Future<void> _pickQualityOrLine() async {
    if (_qualities.isEmpty && _urls.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final size = MediaQuery.sizeOf(sheetContext);
        final landscape = size.width > size.height;
        final theme = Theme.of(sheetContext);
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: size.height * 0.88),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      zh('画质 / 线路'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (_manualLineLock)
                      TextButton.icon(
                        onPressed: () {
                          _unlockLine();
                          Navigator.of(sheetContext).pop();
                        },
                        icon: const Icon(Icons.lock_open_rounded, size: 16),
                        label: Text(zh('解除线路锁定')),
                      ),
                  ],
                ),
                if (_qualities.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(zh('清晰度'), style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  _optionGrid(
                    landscape: landscape,
                    portraitColumns: 3,
                    landscapeColumns: 4,
                    count: _qualities.length,
                    itemBuilder: (i) => _sheetOption(
                      sheetContext,
                      label: zh(_qualities[i].name),
                      selected: i == _qualityIndex,
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _manualSelectQuality(i);
                      },
                    ),
                  ),
                ],
                if (_urls.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(zh('线路'), style: theme.textTheme.titleSmall),
                      if (_manualLineLock) ...[
                        const SizedBox(width: 6),
                        const Icon(Icons.lock_rounded, size: 14),
                        const SizedBox(width: 2),
                        Text(
                          zh('已锁定，彻底断流才自动切'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  _optionGrid(
                    landscape: landscape,
                    portraitColumns: 3,
                    landscapeColumns: 6,
                    count: _urls.length,
                    itemBuilder: (i) => _sheetOption(
                      sheetContext,
                      label: zh('线路 ${i + 1}'),
                      subtitle: Uri.tryParse(_urls[i].url)?.host ?? '',
                      selected: i == _urlIndex,
                      locked: _manualLineLock && i == _urlIndex,
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _manualSelectLine(i);
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _optionGrid({
    required bool landscape,
    required int portraitColumns,
    required int landscapeColumns,
    required int count,
    required Widget Function(int index) itemBuilder,
  }) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: count,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: landscape ? landscapeColumns : portraitColumns,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        mainAxisExtent: 52,
      ),
      itemBuilder: (_, i) => itemBuilder(i),
    );
  }

  Widget _sheetOption(
    BuildContext sheetContext, {
    required String label,
    String subtitle = '',
    required bool selected,
    bool locked = false,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(sheetContext).colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: selected
                ? Border.all(color: scheme.primary, width: 1.4)
                : null,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (locked) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.lock_rounded,
                      size: 13,
                      color: scheme.onPrimaryContainer,
                    ),
                  ] else if (selected) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: scheme.onPrimaryContainer,
                    ),
                  ],
                ],
              ),
              if (subtitle.isNotEmpty)
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- 文案拼装

  /// 人气文本（watching 优先，其次 online 数值）；都无返回空串。
  String get _watchingText {
    final watching = _room.watching.trim();
    if (watching.isNotEmpty) {
      return watching.contains('人') ? watching : '$watching人看过';
    }
    if (_room.online > 0) return '${formatWatching(_room.online)}人看过';
    return '';
  }

  /// 热度文本（heatText/heat）；无独立热度返回空串。
  String get _heatText {
    final text = _room.heatText.trim();
    if (text.isNotEmpty) return text;
    final heat = _room.heat;
    if (heat != null && heat > 0) return formatWatching(heat);
    return '';
  }

  String get _followersText {
    final text = _room.followersText.trim().replaceAll('粉丝', '').trim();
    if (text.isNotEmpty) return text;
    final followers = _room.followers;
    if (followers != null && followers > 0) {
      return formatWatching(followers);
    }
    return '';
  }

  /// 已开播时长（startTime 实时算优先，其次站点时长文本）。
  String get _durationText {
    final start = _room.startTime;
    if (start != null) {
      final text = formatLiveDuration(start);
      if (text.isNotEmpty) return text;
    }
    return _room.liveDurationText
        .trim()
        .replaceFirst(RegExp(r'^已开播[:：]?\s*'), '');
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
                    _roomHeader(),
                    TabBar(
                      controller: _tabController,
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      tabs: [Tab(text: zh('直播间信息'))],
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabController,
                        children: [_infoList()],
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  /// 顶部：主播名 + 平台/分区；热度行右侧「原画 线路1」切换画质/线路。
  Widget _roomHeader() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final heat = _heatText;
    final watching = _watchingText;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _room.nick.isEmpty ? zh('主播') : _room.nick,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            [
              _room.platform.label,
              if (_room.categoryName.isNotEmpty) _room.categoryName,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                Icons.local_fire_department_rounded,
                size: 17,
                color: livePlatformColor(_room.platform),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  [
                    if (heat.isNotEmpty) '${zh('热度')} $heat',
                    if (watching.isNotEmpty) watching,
                    if (heat.isEmpty && watching.isEmpty)
                      _room.isLive ? zh('直播中') : zh('未开播'),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              FilledButton.tonal(
                onPressed: (_qualities.isEmpty && _urls.isEmpty)
                    ? null
                    : _pickQualityOrLine,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(zh('$_qualityName $_lineLabel')),
                    if (_manualLineLock) ...[
                      const SizedBox(width: 4),
                      const Icon(Icons.lock_rounded, size: 13),
                    ],
                    const Icon(Icons.arrow_drop_down_rounded, size: 18),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 「直播间信息」页签内容：信息卡 + 简介卡 + 画质/线路（全量展示）。
  Widget _infoList() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final intro = _detail?.intro.trim() ?? '';
    final tags = _detail?.tags ?? const <String>[];
    final followers = _followersText;
    final watching = _watchingText;
    final heat = _heatText;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      children: [
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  spacing: 12,
                  children: [
                    _avatar(48),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _room.nick.isEmpty ? zh('主播') : _room.nick,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            [
                              _room.platform.label,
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
                          onPressed: () =>
                              widget.store.toggleFavorite(_room),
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
                const SizedBox(height: 12),
                Text(
                  _room.title.isEmpty ? zh('直播间') : _room.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_room.categoryName.isNotEmpty)
                      _infoChip(
                        Icons.category_rounded,
                        zh('分区'),
                        _room.categoryName,
                      ),
                    _infoChip(
                      Icons.tag_rounded,
                      zh('房间号'),
                      _room.roomId,
                    ),
                    if (watching.isNotEmpty)
                      _infoChip(
                        Icons.visibility_rounded,
                        zh('人气'),
                        watching,
                      ),
                    if (heat.isNotEmpty)
                      _infoChip(
                        Icons.local_fire_department_rounded,
                        zh('热度'),
                        heat,
                      ),
                    if (followers.isNotEmpty)
                      _infoChip(
                        Icons.people_rounded,
                        zh('粉丝'),
                        followers,
                      ),
                    // 时长随时间走，单独监听分钟跳动刷新。
                    ValueListenableBuilder<int>(
                      valueListenable: _minuteTick,
                      builder: (context, _, _) {
                        final duration = _durationText;
                        if (duration.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return _infoChip(
                          Icons.schedule_rounded,
                          zh('已开播'),
                          duration,
                        );
                      },
                    ),
                    for (final tag in tags)
                      if (tag.trim().isNotEmpty)
                        _infoChip(Icons.label_rounded, '', tag.trim()),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  zh('直播间简介'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  intro.isEmpty ? zh('暂无简介') : intro,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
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
                  onSelected: (_) => _manualSelectQuality(i),
                ),
            ],
          ),
        ],
        if (_urls.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Text(
                zh('线路'),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (_manualLineLock) ...[
                const SizedBox(width: 6),
                const Icon(Icons.lock_rounded, size: 14),
                const SizedBox(width: 2),
                Text(
                  zh('已锁定'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                TextButton(
                  onPressed: _unlockLine,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(zh('解除锁定')),
                ),
              ],
            ],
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
                  onSelected: (_) => _manualSelectLine(i),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _infoChip(IconData icon, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 5),
          Text(
            label.isEmpty ? value : '$label $value',
            style: TextStyle(fontSize: 12.5, color: scheme.onSurface),
          ),
        ],
      ),
    );
  }

  Widget _avatar(double size) {
    final fallback = CircleAvatar(
      radius: size / 2,
      backgroundColor:
          livePlatformColor(_room.platform).withValues(alpha: 0.2),
      child: Icon(Icons.person_rounded, size: size * 0.5),
    );
    if (_room.avatar.isEmpty) return fallback;
    return ClipOval(
      child: Image.network(
        _room.avatar,
        width: size,
        height: size,
        fit: BoxFit.cover,
        headers: liveCoverHeaders(_room.platform),
        cacheWidth: 160,
        cacheHeight: 160,
        errorBuilder: (_, _, _) => fallback,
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
                  _room.nick.isEmpty
                      ? (_room.title.isEmpty ? zh('直播间') : _room.title)
                      : _room.nick,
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
                    if (_room.categoryName.isNotEmpty) _room.categoryName,
                    if (_watchingText.isNotEmpty) _watchingText,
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
            onPressed: (_qualities.isEmpty && _urls.isEmpty)
                ? null
                : _pickQualityOrLine,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  zh('$_qualityName $_lineLabel'),
                  style: const TextStyle(color: Colors.white),
                ),
                if (_manualLineLock) ...[
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.lock_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
                ],
              ],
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
}
