import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../tv/tv_epg.dart';
import '../../tv/tv_models.dart';
import '../../tv/tv_store.dart';
import '../../zh_script.dart';

/// 仓鼠电视子软件：大厅进入，底部页签只有 2 个——
/// 首页照参考截图：上方 16:9 播放器，下方当前频道卡
/// （台名 + 当前节目 + 节目预告日历图标），左频道分类、右频道列表
/// （编号 + 台名，选中高亮），点频道切换，可搜索频道；
/// 点底部「直播源切换」弹出底部弹层（标题「选择直播源」+ 搜索 +
/// 双列源卡片，选中灰底对勾，齿轮进源管理刷新/删除）；
/// 「直播源导入」：M3U/TXT 地址与文件导入、多源保存/切换/删除。
/// 零内置源，数据存 tv/ 物理分开；播放 media_kit（HLS/FLV）。
/// 仓鼠图标只作标识不可点；首页系统返回回大厅，导入页先回首页。
class TvAppPage extends StatefulWidget {
  const TvAppPage({super.key});

  @override
  State<TvAppPage> createState() => _TvAppPageState();
}

class _TvAppPageState extends State<TvAppPage> {
  static const _channelItemExtent = 64.0;
  static const _groupItemExtent = 62.0;

  TvStore? _store;
  var _tab = 0;

  late final Player _player;
  late final VideoController _videoController;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  TvChannel? _current;
  String? _group;
  var _playing = false;
  var _userPaused = false;
  var _buffering = false;
  var _hasFrames = false;
  String? _error;
  var _autoRetries = 0;
  Timer? _errorTimer;
  Timer? _minuteTimer;
  IconData? _tapIcon;
  Timer? _tapIconTimer;

  var _searching = false;
  var _query = '';
  final _searchController = TextEditingController();
  final _channelScroll = ScrollController();
  final _groupScroll = ScrollController();

  // 频道分组/编号缓存，频道列表换了才重算（列表可能上万台）。
  List<TvChannel>? _cachedChannels;
  List<String> _groups = [];
  Map<String, List<TvChannel>> _byGroup = {};
  Map<String, int> _numberOf = {};

  @override
  void initState() {
    super.initState();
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
          if (value) {
            _buffering = false;
            _error = null;
            _autoRetries = 0;
          }
        });
      }),
      _player.stream.buffering.listen((value) {
        if (!mounted) return;
        setState(() => _buffering = value);
      }),
      _player.stream.videoParams.listen((params) {
        final w = params.dw ?? params.w ?? 0;
        final h = params.dh ?? params.h ?? 0;
        if (w > 0 && h > 0 && !_hasFrames) {
          _hasFrames = true;
          if (mounted && _error != null) setState(() => _error = null);
        }
      }),
      _player.stream.error.listen((_) => _onPlayerTrouble()),
      _player.stream.completed.listen((completed) {
        if (completed) _onPlayerTrouble();
      }),
    ]);
    // 当前节目随时间推进，每分钟刷新一次频道卡。
    _minuteTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _current != null) setState(() {});
    });
    unawaited(_init());
  }

  Future<void> _init() async {
    final store = await TvStore.load();
    if (!mounted) {
      store.dispose();
      return;
    }
    store.addListener(_onStoreChanged);
    setState(() => _store = store);
    // 进电视接着上次的台播（没有就播第一个台），并后台拉节目单。
    final channel = store.lastChannel ?? store.channels.firstOrNull;
    if (channel != null) _play(channel);
    unawaited(store.ensureEpg());
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _errorTimer?.cancel();
    _minuteTimer?.cancel();
    _tapIconTimer?.cancel();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _searchController.dispose();
    _channelScroll.dispose();
    _groupScroll.dispose();
    _store?.removeListener(_onStoreChanged);
    _store?.dispose();
    unawaited(_player.dispose());
    super.dispose();
  }

  // ---------------------------------------------------------- 播放

  void _play(TvChannel channel) {
    _autoRetries = 0;
    _userPaused = false;
    setState(() {
      _current = channel;
      _group = channel.group;
      _error = null;
    });
    _store?.rememberChannel(channel);
    unawaited(_open(channel));
    _scrollToCurrent();
  }

  Future<void> _open(TvChannel channel) async {
    _hasFrames = false;
    if (mounted) {
      setState(() {
        _buffering = true;
        _error = null;
      });
    }
    await _applyUserAgent(channel.headers);
    if (!mounted || _current?.key != channel.key) return;
    try {
      await _player.open(
        Media(
          channel.url,
          httpHeaders: channel.headers.isEmpty ? null : channel.headers,
        ),
      );
    } catch (_) {
      _onPlayerTrouble();
    }
  }

  /// mpv 会用自己的 user-agent 覆盖 http-header-fields 里的 UA，
  /// 部分 CDN 校验 UA，显式同步一次（照仓鼠直播的经验）。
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

  /// 播放器报错/断流：有画面时多半是伪错误，先观察；确认没在播
  /// 就自动重连两次，还不行摆错误卡让用户重试或换台。
  void _onPlayerTrouble() {
    final channel = _current;
    if (!mounted || channel == null || _playing || _userPaused) return;
    _errorTimer?.cancel();
    _errorTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || _current?.key != channel.key || _playing) return;
      if (_autoRetries < 2) {
        _autoRetries++;
        unawaited(_open(channel));
      } else {
        setState(() {
          _buffering = false;
          _error = '这个频道播不出来，点重试或换个频道';
        });
      }
    });
  }

  void _togglePlay() {
    if (_current == null) return;
    _userPaused = _playing;
    unawaited(_player.playOrPause());
    setState(() => _tapIcon = _playing ? Icons.pause_rounded : Icons.play_arrow_rounded);
    _tapIconTimer?.cancel();
    _tapIconTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _tapIcon = null);
    });
  }

  /// 源切换/导入/刷新后：回首页，播该源上次的台（没有就第一个）。
  void _onSourceReady() {
    final store = _store;
    if (store == null) return;
    setState(() {
      _tab = 0;
      _searching = false;
      _query = '';
      _searchController.clear();
    });
    final channel = store.lastChannel ?? store.channels.firstOrNull;
    if (channel != null) {
      _play(channel);
    } else {
      setState(() {
        _current = null;
        _group = null;
      });
      unawaited(_player.stop());
    }
  }

  /// 删源后同步：当前台不在列表里了就切到现源的台，没有源就停播。
  void _onSourcesChanged() {
    final store = _store;
    if (store == null) return;
    final current = _current;
    if (current != null &&
        store.channels.any((c) => c.key == current.key)) {
      return;
    }
    final channel = store.lastChannel ?? store.channels.firstOrNull;
    if (channel != null) {
      _play(channel);
    } else {
      setState(() {
        _current = null;
        _group = null;
        _error = null;
      });
      unawaited(_player.stop());
    }
  }

  void _scrollToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _searching) return;
      final channel = _current;
      if (channel == null) return;
      _ensureCache();
      final groupIndex = _groups.indexOf(channel.group);
      if (groupIndex >= 0 && _groupScroll.hasClients) {
        _groupScroll.jumpTo(
          (groupIndex * _groupItemExtent).clamp(
            0,
            _groupScroll.position.maxScrollExtent,
          ),
        );
      }
      final list = _byGroup[channel.group] ?? const [];
      final index = list.indexWhere((c) => c.key == channel.key);
      if (index >= 0 && _channelScroll.hasClients) {
        // 当前台尽量停在列表上部三分之一处。
        final target = index * _channelItemExtent - _channelItemExtent * 2;
        _channelScroll.jumpTo(
          target.clamp(0, _channelScroll.position.maxScrollExtent),
        );
      }
    });
  }

  void _ensureCache() {
    final channels = _store?.channels ?? const <TvChannel>[];
    if (identical(_cachedChannels, channels)) return;
    _cachedChannels = channels;
    _groups = [];
    _byGroup = {};
    _numberOf = {};
    for (final channel in channels) {
      final list = _byGroup.putIfAbsent(channel.group, () {
        _groups.add(channel.group);
        return [];
      });
      list.add(channel);
      _numberOf[channel.key] = list.length;
    }
  }

  // ---------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    _ensureCache();
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _tab != 0) setState(() => _tab = 0);
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _header(store),
              if (_tab == 0 && _searching) _searchBar(),
              Expanded(
                child: Stack(
                  children: [
                    Offstage(
                      offstage: _tab != 0,
                      child: TickerMode(
                        enabled: _tab == 0,
                        child: _homePage(store),
                      ),
                    ),
                    Offstage(
                      offstage: _tab != 1,
                      child: TickerMode(
                        enabled: _tab == 1,
                        child: _TvImportPage(
                          store: store,
                          onSourceReady: _onSourceReady,
                          onSourcesChanged: _onSourcesChanged,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: _bottomBar(context),
      ),
    );
  }

  Widget _header(TvStore store) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
      child: Row(
        children: [
          // 仓鼠图标只作标识，不可点（返回走系统返回键）。
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Image.asset(
              'assets/cangshu-icon-1024.png',
              width: 34,
              height: 34,
              cacheWidth: 102,
              errorBuilder: (_, _, _) => const Icon(
                Icons.live_tv_rounded,
                size: 30,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            zh('仓鼠电视'),
            style: const TextStyle(
              fontSize: 23,
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
            ),
          ),
          const Spacer(),
          if (_tab == 0 && store.channels.isNotEmpty)
            IconButton(
              icon: Icon(
                _searching ? Icons.search_off_rounded : Icons.search_rounded,
                size: 27,
              ),
              onPressed: () => setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _query = '';
                  _searchController.clear();
                }
              }),
            ),
        ],
      ),
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
      child: TextField(
        controller: _searchController,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: zh('搜索频道'),
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () => setState(() {
                    _query = '';
                    _searchController.clear();
                  }),
                ),
          filled: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onChanged: (value) => setState(() => _query = value.trim()),
      ),
    );
  }

  Widget _homePage(TvStore store) {
    if (store.sources.isEmpty) {
      return _emptyGuide(
        title: '还没导入直播源',
        subtitle: '仓鼠电视不带内置源，导入你自己的 M3U/TXT 直播源就能看',
        buttonLabel: '去导入直播源',
      );
    }
    if (store.channels.isEmpty) {
      return _emptyGuide(
        title: '当前直播源没有频道',
        subtitle: '去导入页刷新这个源，或切换到其他直播源',
        buttonLabel: '去直播源导入',
      );
    }
    return Column(
      children: [
        _playerArea(),
        _currentCard(store),
        Expanded(child: _searching && _query.isNotEmpty
            ? _searchResults()
            : _groupAndChannels()),
      ],
    );
  }

  Widget _emptyGuide({
    required String title,
    required String subtitle,
    required String buttonLabel,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ColoredBox(
            color: Colors.black,
            child: Center(
              child: Icon(
                Icons.live_tv_outlined,
                size: 56,
                color: Colors.white.withValues(alpha: 0.35),
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    zh(title),
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    zh(subtitle),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: () => setState(() => _tab = 1),
                    icon: const Icon(Icons.download_rounded),
                    label: Text(zh(buttonLabel)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _playerArea() {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Video(
              controller: _videoController,
              controls: NoVideoControls,
              fill: Colors.black,
              fit: BoxFit.contain,
              pauseUponEnteringBackgroundMode: false,
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _togglePlay,
            ),
            if (_buffering && _error == null)
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            if (_tapIcon != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(_tapIcon, size: 40, color: Colors.white),
                ),
              ),
            if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.signal_wifi_off_rounded,
                        size: 40,
                        color: Colors.white70,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        zh(_error!),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: () {
                          final channel = _current;
                          if (channel != null) _play(channel);
                        },
                        child: Text(zh('重试')),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _currentCard(TvStore store) {
    final scheme = Theme.of(context).colorScheme;
    final channel = _current;
    final guide = store.guide;
    final current = channel == null ? null : guide?.currentFor(channel);
    final next = channel == null ? null : guide?.nextFor(channel);
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          _channelLogo(channel, size: 46),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  channel?.name ?? zh('未选择频道'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  current == null
                      ? zh(store.epgLoading ? '正在拉取节目单…' : '暂无节目信息')
                      : '${_hhmm(current.start)}–${_hhmm(current.stop)}  ${current.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (next != null)
                  Text(
                    zh('接下来 ${_hhmm(next.start)}  ${next.title}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.calendar_month_outlined, size: 28),
            tooltip: zh('节目预告'),
            onPressed: channel == null
                ? null
                : () => _showProgrammeSheet(store, channel),
          ),
        ],
      ),
    );
  }

  Widget _channelLogo(TvChannel? channel, {required double size}) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.smart_display_outlined,
        size: size * 0.58,
        color: scheme.onSurfaceVariant,
      ),
    );
    final logo = channel?.logo ?? '';
    if (logo.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        logo,
        width: size,
        height: size,
        fit: BoxFit.contain,
        cacheWidth: (size * 3).round(),
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  Widget _groupAndChannels() {
    final group = _group != null && _byGroup.containsKey(_group)
        ? _group!
        : (_groups.firstOrNull ?? '');
    final list = _byGroup[group] ?? const <TvChannel>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: ListView.builder(
              controller: _groupScroll,
              itemExtent: _groupItemExtent,
              itemCount: _groups.length,
              itemBuilder: (context, index) {
                final name = _groups[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _groupTile(name, selected: name == group),
                );
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ListView.builder(
              controller: _channelScroll,
              itemExtent: _channelItemExtent,
              itemCount: list.length,
              itemBuilder: (context, index) =>
                  _channelTile(list[index], index + 1),
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupTile(String name, {required bool selected}) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          setState(() => _group = name);
          if (_channelScroll.hasClients) _channelScroll.jumpTo(0);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _channelTile(TvChannel channel, int number, {bool showGroup = false}) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _current?.key == channel.key;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _play(channel),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Text(
                  number.toString().padLeft(3, '0'),
                  style: TextStyle(
                    fontSize: 14,
                    color: selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        channel.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? scheme.onPrimaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                      if (showGroup)
                        Text(
                          channel.group,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (selected && _playing)
                  Icon(
                    Icons.graphic_eq_rounded,
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchResults() {
    final query = _query.toLowerCase();
    final results = (_store?.channels ?? const <TvChannel>[])
        .where(
          (c) =>
              c.name.toLowerCase().contains(query) ||
              c.group.toLowerCase().contains(query),
        )
        .toList();
    if (results.isEmpty) {
      return Center(
        child: Text(
          zh('没找到这个频道'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      itemExtent: _channelItemExtent,
      itemCount: results.length,
      itemBuilder: (context, index) {
        final channel = results[index];
        return _channelTile(
          channel,
          _numberOf[channel.key] ?? index + 1,
          showGroup: true,
        );
      },
    );
  }

  Widget _bottomBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <(IconData, IconData, String)>[
      (Icons.live_tv_outlined, Icons.live_tv_rounded, '直播源切换'),
      (Icons.download_outlined, Icons.download_rounded, '直播源导入'),
    ];
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.96),
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: InkWell(
                  // 「直播源切换」不切整页：回播放首页并弹出选源弹层；
                  // 「直播源导入」才切到导入页。
                  onTap: i == 0
                      ? () {
                          if (_tab != 0) setState(() => _tab = 0);
                          _showSourceSheet();
                        }
                      : () => setState(() => _tab = i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _tab == i ? items[i].$2 : items[i].$1,
                          size: 25,
                          color: _tab == i
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          zh(items[i].$3),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: _tab == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _tab == i
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------- 选直播源弹层

  /// 点底部「直播源切换」：底部弹层选源（照 hao 截图），
  /// 点卡片切源并关弹层；齿轮在弹层里进管理（刷新/删除）。
  void _showSourceSheet() {
    final store = _store;
    if (store == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => _TvSourceSheet(
        store: store,
        onPick: _pickSource,
        onGoImport: () {
          if (mounted) setState(() => _tab = 1);
        },
        onSourceReady: _onSourceReady,
        onSourcesChanged: _onSourcesChanged,
      ),
    );
  }

  /// 弹层里点了某个源：切过去播它的台；点的就是当前源则什么都不做
  /// （弹层已关，播放不打断）。
  Future<void> _pickSource(TvSource source) async {
    final store = _store;
    if (store == null || source.id == store.activeSourceId) return;
    try {
      await store.setActive(source.id);
      if (mounted) _onSourceReady();
    } catch (e) {
      if (mounted) _toast(context, '切换直播源失败：$e');
    }
  }

  // ---------------------------------------------------------- 节目预告

  void _showProgrammeSheet(TvStore store, TvChannel channel) {
    unawaited(store.ensureEpg());
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final scheme = Theme.of(context).colorScheme;
            final programmes = store.guide?.programmesFor(channel) ?? const [];
            return SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${channel.name} · ${zh('节目预告')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(sheetContext).pop(),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: programmes.isEmpty
                        ? _programmeEmpty(store, scheme)
                        : _programmeList(programmes, scheme),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _programmeEmpty(TvStore store, ColorScheme scheme) {
    final source = store.activeSource;
    final String message;
    if (store.epgLoading) {
      message = '正在拉取节目单…';
    } else if (source == null || source.epgUrl.isEmpty) {
      message = '这个直播源没有提供节目单（EPG）';
    } else if (store.epgError != null) {
      message = '节目单拉取失败：${store.epgError}';
    } else {
      message = '暂无节目信息';
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (store.epgLoading) ...[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
            ],
            Text(
              zh(message),
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (!store.epgLoading &&
                source != null &&
                source.epgUrl.isNotEmpty) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(store.ensureEpg(force: true)),
                child: Text(zh('重新拉取节目单')),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _programmeList(List<EpgProgramme> programmes, ColorScheme scheme) {
    final now = DateTime.now();
    // 预先算滚动位置，让正在播的那档一打开就在眼前。
    var offset = 0.0;
    String? lastDay;
    for (final programme in programmes) {
      final day = _dayLabel(programme.start, now);
      if (day != lastDay) {
        offset += 38;
        lastDay = day;
      }
      if (programme.isOnAt(now) || programme.start.isAfter(now)) break;
      offset += 58;
    }
    final children = <Widget>[];
    lastDay = null;
    for (final programme in programmes) {
      final day = _dayLabel(programme.start, now);
      if (day != lastDay) {
        lastDay = day;
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Text(
              zh(day),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: scheme.primary,
              ),
            ),
          ),
        );
      }
      final onAir = programme.isOnAt(now);
      final past = !programme.stop.isAfter(now);
      children.add(
        Container(
          height: 58,
          margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: onAir ? scheme.primaryContainer : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Text(
                '${_hhmm(programme.start)}–${_hhmm(programme.stop)}',
                style: TextStyle(
                  fontSize: 13,
                  color: past && !onAir
                      ? scheme.onSurfaceVariant.withValues(alpha: 0.6)
                      : scheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      programme.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight:
                            onAir ? FontWeight.w700 : FontWeight.w500,
                        color: past && !onAir
                            ? scheme.onSurface.withValues(alpha: 0.45)
                            : scheme.onSurface,
                      ),
                    ),
                    if (programme.desc.isNotEmpty)
                      Text(
                        programme.desc,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (onAir)
                Text(
                  zh('正在播'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return ListView(
      controller: ScrollController(
        initialScrollOffset: (offset - 80).clamp(0, double.infinity),
      ),
      padding: const EdgeInsets.only(bottom: 20),
      children: children,
    );
  }
}

String _hhmm(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String _dayLabel(DateTime time, DateTime now) {
  final day = DateTime(time.year, time.month, time.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = day.difference(today).inDays;
  return switch (diff) {
    0 => '今天',
    1 => '明天',
    2 => '后天',
    _ => '${time.month}月${time.day}日',
  };
}

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(zh(text))),
  );
}

/// 「选择直播源」底部弹层（照 hao 截图）：标题居中、右上齿轮、
/// 搜索框实时过滤、双列卡片网格（选中灰底 + 右下对勾），
/// 点卡片切源并关闭。齿轮切到弹层内的源管理（刷新/删除/去导入），
/// 左上返回箭头回选源，不留死按钮。
class _TvSourceSheet extends StatefulWidget {
  const _TvSourceSheet({
    required this.store,
    required this.onPick,
    required this.onGoImport,
    required this.onSourceReady,
    required this.onSourcesChanged,
  });

  final TvStore store;

  /// 点了源卡片（弹层先关，再由首页切源播放）。
  final Future<void> Function(TvSource source) onPick;

  /// 去直播源导入页签（弹层先关）。
  final VoidCallback onGoImport;

  /// 管理里刷新成功后回首页播放。
  final VoidCallback onSourceReady;

  /// 管理里删源后让首页同步当前频道。
  final VoidCallback onSourcesChanged;

  @override
  State<_TvSourceSheet> createState() => _TvSourceSheetState();
}

class _TvSourceSheetState extends State<_TvSourceSheet> {
  final _searchController = TextEditingController();
  var _query = '';
  var _managing = false;
  String? _busyId;

  TvStore get store => widget.store;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        // 搜索键盘弹起时按剩余高度缩，避免弹层溢出屏幕。
        final available = MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom;
        return SizedBox(
          height: available * 0.82,
          child: Column(
            children: [
              _titleRow(scheme),
              if (!_managing) _searchField(scheme),
              Expanded(
                child: _managing ? _manageList(scheme) : _sourceGrid(scheme),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _titleRow(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Text(
            zh(_managing ? '直播源管理' : '选择直播源'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          Row(
            children: [
              if (_managing)
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 26),
                  tooltip: zh('返回选择直播源'),
                  onPressed: () => setState(() => _managing = false),
                ),
              const Spacer(),
              if (!_managing)
                IconButton(
                  icon: const Icon(Icons.settings_outlined, size: 27),
                  tooltip: zh('直播源管理'),
                  onPressed: () => setState(() => _managing = true),
                )
              else
                IconButton(
                  icon: const Icon(Icons.add_rounded, size: 27),
                  tooltip: zh('导入直播源'),
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.onGoImport();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _searchField(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      child: TextField(
        controller: _searchController,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: zh('搜索 直播源'),
          prefixIcon: const Icon(Icons.search_rounded, size: 26),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () => setState(() {
                    _query = '';
                    _searchController.clear();
                  }),
                ),
          filled: true,
          fillColor: scheme.surfaceContainerHighest,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
        ),
        onChanged: (value) => setState(() => _query = value.trim()),
      ),
    );
  }

  Widget _sourceGrid(ColorScheme scheme) {
    if (store.sources.isEmpty) {
      return _sheetEmpty(
        scheme,
        '还没有直播源',
        '仓鼠电视不带内置源，先导入你自己的 M3U/TXT 直播源',
        showImportButton: true,
      );
    }
    final query = _query.toLowerCase();
    final sources = query.isEmpty
        ? store.sources
        : store.sources
              .where((s) => s.name.toLowerCase().contains(query))
              .toList();
    if (sources.isEmpty) {
      return _sheetEmpty(scheme, '没找到这个直播源', '换个关键词试试');
    }
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
        18,
        0,
        18,
        18 + MediaQuery.paddingOf(context).bottom,
      ),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
        mainAxisExtent: 92,
      ),
      itemCount: sources.length,
      itemBuilder: (context, index) => _sourceCard(scheme, sources[index]),
    );
  }

  Widget _sourceCard(ColorScheme scheme, TvSource source) {
    final selected = source.id == store.activeSourceId;
    final dark = scheme.brightness == Brightness.dark;
    // 照截图：未选近白底细边框，选中整卡灰底、右下对勾。
    final fill = selected
        ? (dark ? const Color(0xFF4D4D4D) : const Color(0xFFDBDBDB))
        : (dark ? const Color(0xFF2B2B2B) : const Color(0xFFF8F8F8));
    final border = dark ? const Color(0xFF3D3D3D) : const Color(0xFFE2E2E2);
    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          Navigator.of(context).pop();
          unawaited(widget.onPick(source));
        },
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Align(
                alignment: Alignment.topLeft,
                child: Text(
                  source.name,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16.5, height: 1.35),
                ),
              ),
            ),
            if (selected)
              const Positioned(
                right: 10,
                bottom: 8,
                child: Icon(Icons.check_rounded, size: 24),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sheetEmpty(
    ColorScheme scheme,
    String title,
    String subtitle, {
    bool showImportButton = false,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              zh(title),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              zh(subtitle),
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (showImportButton) ...[
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onGoImport();
                },
                icon: const Icon(Icons.download_rounded),
                label: Text(zh('去导入直播源')),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------- 源管理

  Widget _manageList(ColorScheme scheme) {
    if (store.sources.isEmpty) {
      return _sheetEmpty(
        scheme,
        '还没有直播源',
        '先导入你自己的 M3U/TXT 直播源',
        showImportButton: true,
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(
        18,
        2,
        18,
        18 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        for (final source in store.sources) _manageRow(scheme, source),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: () {
            Navigator.of(context).pop();
            widget.onGoImport();
          },
          icon: const Icon(Icons.download_rounded),
          label: Text(zh('去直播源导入')),
        ),
      ],
    );
  }

  Widget _manageRow(ColorScheme scheme, TvSource source) {
    final active = source.id == store.activeSourceId;
    final busy = _busyId == source.id;
    final subtitle = [
      source.fromFile ? zh('本地文件') : source.url,
      zh('${source.channelCount} 个频道'),
      if (active) zh('使用中'),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(
              Icons.live_tv_rounded,
              size: 27,
              color: active ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    source.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (!source.fromFile)
              IconButton(
                icon: busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                tooltip: zh('刷新这个源'),
                onPressed: _busyId == null
                    ? () => unawaited(_refresh(source))
                    : null,
              ),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded),
              tooltip: zh('删除'),
              onPressed: _busyId == null
                  ? () => unawaited(_delete(source))
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _refresh(TvSource source) async {
    setState(() => _busyId = source.id);
    try {
      final refreshed = await store.refreshSource(source);
      if (!mounted) return;
      _toast(context, '已刷新「${refreshed.name}」，共 ${refreshed.channelCount} 个频道');
      Navigator.of(context).pop();
      widget.onSourceReady();
    } catch (e) {
      if (mounted) _toast(context, '刷新失败：$e');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _delete(TvSource source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('删除直播源')),
        content: Text(zh('确定删除「${source.name}」吗？它的频道和节目单缓存会一起删掉。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyId = source.id);
    try {
      await store.removeSource(source.id);
      if (!mounted) return;
      _toast(context, '已删除「${source.name}」');
      widget.onSourcesChanged();
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }
}

/// 直播源导入页签：地址/文件导入、源列表切换/刷新/删除。
class _TvImportPage extends StatefulWidget {
  const _TvImportPage({
    required this.store,
    required this.onSourceReady,
    required this.onSourcesChanged,
  });

  final TvStore store;

  /// 导入/切换/刷新成功后回首页播放。
  final VoidCallback onSourceReady;

  /// 删除源后让首页同步当前频道。
  final VoidCallback onSourcesChanged;

  @override
  State<_TvImportPage> createState() => _TvImportPageState();
}

class _TvImportPageState extends State<_TvImportPage> {
  final _nameController = TextEditingController();
  final _urlController = TextEditingController();
  var _busy = false;

  TvStore get store => widget.store;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) _toast(context, '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromUrl() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      _toast(context, '先填直播源地址');
      return;
    }
    await _run(() async {
      final source = await store.addFromUrl(
        name: _nameController.text,
        url: url,
      );
      if (!mounted) return;
      _urlController.clear();
      _nameController.clear();
      _toast(context, '已导入「${source.name}」，共 ${source.channelCount} 个频道');
      widget.onSourceReady();
    });
  }

  Future<void> _importFromFiles() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['m3u', 'm3u8', 'txt'],
      );
    } catch (error) {
      if (mounted) _toast(context, '导入失败：$error');
      return;
    }
    if (files.isEmpty || !mounted) return;
    await _run(() async {
      var added = 0;
      var failed = 0;
      for (final file in files) {
        try {
          if (((await file.length()) ?? 0) > 32 * 1024 * 1024) {
            failed++;
            continue;
          }
          final bytes = file.path != null
              ? await File(file.path!).readAsBytes()
              : await file.readAsBytes();
          final name = file.name.replaceAll(
            RegExp(r'\.(m3u8?|txt)$', caseSensitive: false),
            '',
          );
          await store.addFromBytes(name: name, bytes: bytes);
          added++;
        } catch (_) {
          failed++;
        }
      }
      if (!mounted) return;
      if (added > 0) {
        _toast(
          context,
          failed > 0 ? '已导入 $added 个直播源，$failed 个失败' : '已导入 $added 个直播源',
        );
        widget.onSourceReady();
      } else {
        _toast(context, '导入失败，没解析到频道，确认是 M3U/TXT 直播源');
      }
    });
  }

  Future<void> _switchTo(TvSource source) async {
    if (source.id == store.activeSourceId) {
      widget.onSourceReady();
      return;
    }
    await _run(() async {
      await store.setActive(source.id);
      if (mounted) widget.onSourceReady();
    });
  }

  Future<void> _refresh(TvSource source) async {
    await _run(() async {
      final refreshed = await store.refreshSource(source);
      if (!mounted) return;
      _toast(context, '已刷新「${refreshed.name}」，共 ${refreshed.channelCount} 个频道');
      widget.onSourceReady();
    });
  }

  Future<void> _delete(TvSource source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('删除直播源')),
        content: Text(zh('确定删除「${source.name}」吗？它的频道和节目单缓存会一起删掉。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await store.removeSource(source.id);
    if (!mounted) return;
    _toast(context, '已删除「${source.name}」');
    widget.onSourcesChanged();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
          children: [
            _addCard(scheme),
            const SizedBox(height: 18),
            Text(
              zh('已导入的直播源'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              zh('点一个源就切换过去播放；仓鼠电视不带内置源，源只存在这台手机上'),
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            if (store.sources.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Center(
                  child: Text(
                    zh('还没有直播源，在上面导入一个吧'),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              for (final source in store.sources) _sourceCard(scheme, source),
          ],
        );
      },
    );
  }

  Widget _addCard(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            zh('添加直播源'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            zh('支持 M3U（带分类/台标/节目单）和 TXT（分类,#genre# + 台名,地址）'),
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _nameController,
            decoration: InputDecoration(
              labelText: zh('名称（可不填）'),
              filled: true,
              fillColor: scheme.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: zh('直播源地址'),
              hintText: 'https://…/playlist.m3u',
              filled: true,
              fillColor: scheme.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _importFromUrl,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link_rounded),
                  label: Text(zh(_busy ? '导入中…' : '按地址导入')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _importFromFiles,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: Text(zh('从文件导入')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceCard(ColorScheme scheme, TvSource source) {
    final active = source.id == store.activeSourceId;
    final updated = DateTime.fromMillisecondsSinceEpoch(source.updatedAt);
    final subtitle = [
      source.fromFile ? zh('本地文件') : source.url,
      zh('${source.channelCount} 个频道'),
      zh(source.epgUrl.isEmpty ? '无节目单' : '带节目单'),
      '${updated.month.toString().padLeft(2, '0')}-${updated.day.toString().padLeft(2, '0')} ${_hhmm(updated)}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: active
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _busy ? null : () => unawaited(_switchTo(source)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
            child: Row(
              children: [
                Icon(
                  Icons.live_tv_rounded,
                  size: 28,
                  color: active
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              source.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: active
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurface,
                              ),
                            ),
                          ),
                          if (active) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                zh('使用中'),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onPrimary,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: active
                              ? scheme.onPrimaryContainer
                                  .withValues(alpha: 0.75)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!source.fromFile)
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: zh('刷新这个源'),
                    onPressed: _busy ? null : () => unawaited(_refresh(source)),
                  ),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  tooltip: zh('删除'),
                  onPressed: _busy ? null : () => unawaited(_delete(source)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
