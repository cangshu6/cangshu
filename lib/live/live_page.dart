import 'dart:async';

import 'package:flutter/material.dart';

import '../local_store.dart';

import '../ui/app_scope.dart';
import '../ui/shell/app_shell.dart';
import '../ui/widgets/focus_ring.dart';
import '../ui/widgets/glass.dart';
import '../ui/widgets/horizontal_scroll_bar.dart';
import '../ui/widgets/scroll_arrows.dart';
import '../ui/widgets/status_view.dart';
import '../zh_script.dart';
import 'live_models.dart';
import 'live_player_page.dart';
import 'live_repository.dart';
import 'live_sources.dart';
import 'live_store.dart';

/// 收藏分类的伪 ID：它不是真实分类，只在分类栏里代表「我的收藏」。
const _favouritesId = '__favourites';

/// 直播频道列表页。
///
/// 顶部是直播源与分类，下面是该分类的频道网格；点频道进入全屏播放。
/// 收藏与最近观看来自 [LiveStore]，按用户隔离保存。
class LivePage extends StatefulWidget {
  const LivePage({
    super.key,
    required this.repository,
    required this.store,
    this.greenMode = false,
  });
  final LiveRepository repository;
  final LiveStore store;
  final bool greenMode;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  LiveSource? _source;
  List<LivePlatform> _platforms = const [];
  String _platform = '';
  List<LiveChannel> _channels = const [];
  List<LiveChannel> _lastGood = const [];
  String _lastGoodPlatform = '';
  bool _loading = true;
  bool _failed = false;
  String? _error;
  int _generation = 0;
  // 房间型源（斗鱼 / 哔哩哔哩 / 虎牙）按页返回，一页 30 个房间。
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;

  List<LiveSource> get _sources => LiveSource.visibleAll(widget.greenMode);

  /// 直播收藏顯示清單：綠色模式下成人/已卸載源收藏成條隱藏
  /// （數量跟住），記錄保留，關閉綠色即返嚟。
  List<LiveChannel> get _visibleFavourites => widget.greenMode
      ? [
          for (final channel in widget.store.favourites)
            if (LiveSource.isGreenVisibleSource(channel.source)) channel,
        ]
      : widget.store.favourites;

  // 两条横向栏各自持有 controller：桌面端要靠它显示可拖动的滚动条。
  final _sourceScroll = ScrollController();
  final _platformScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_storeChanged);
    final sources = _sources;
    if (sources.isNotEmpty) {
      _source = sources.first;
      unawaited(_loadPlatforms());
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    _sourceScroll.dispose();
    _platformScroll.dispose();
    super.dispose();
  }

  void _storeChanged() {
    if (!mounted) return;
    // 只刷新收藏列表内容，不动当前分类，否则点收藏会跳回其它分类。
    if (_platform == _favouritesId) {
      setState(() => _channels = _visibleFavourites);
    } else {
      setState(() {});
    }
  }

  Future<void> _loadPlatforms({bool force = false}) async {
    final source = _source;
    if (source == null) return;
    final token = ++_generation;
    setState(() {
      _loading = true;
      _failed = false;
      _error = null;
      _channels = const [];
    });
    try {
      final platforms = await widget.repository.platforms(source, force: force);
      if (!mounted || token != _generation) return;
      setState(() {
        _platforms = platforms;
        _platform = platforms.isEmpty ? '' : platforms.first.id;
      });
      if (platforms.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      await _loadChannels(platforms.first);
    } catch (error) {
      if (!mounted || token != _generation) return;
      setState(() {
        _loading = false;
        _failed = true;
        _error = '$error';
      });
    }
  }

  Future<void> _loadChannels(
    LivePlatform platform, {
    bool append = false,
  }) async {
    final source = _source;
    if (source == null) return;
    if (append && (!_hasMore || _loadingMore)) return;
    final token = _generation;
    final page = append ? _page + 1 : 1;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
        _failed = false;
        _error = null;
        _platform = platform.id;
      }
    });
    try {
      final channels = await widget.repository.channels(
        source,
        platform,
        page: page,
      );
      if (!mounted || token != _generation) return;
      setState(() {
        _page = page;
        if (append) {
          final seen = {for (final item in _channels) item.key};
          _channels = [
            ..._channels,
            for (final item in channels)
              if (seen.add(item.key)) item,
          ];
          _loadingMore = false;
        } else {
          _channels = channels;
          _lastGood = channels;
          _lastGoodPlatform = platform.id;
          _loading = false;
        }
        // 不足一页说明后面没有了；房间型源没有总数接口，只能用页长判断。
        _hasMore = source.paginated && channels.length >= 24;
      });
    } catch (error) {
      if (!mounted || token != _generation) return;
      setState(() {
        if (append) {
          _loadingMore = false;
          // 續載失敗保留「加载更多」掣俾用戶重試同一頁，唔好
          // 一次網絡失敗就當冇下一頁，要切分類先返嚟。
        } else {
          _loading = false;
          // 同一分类重新加载失败时保留上一次的内容，避免闪回空态。
          _channels = _lastGoodPlatform == platform.id ? _lastGood : const [];
          _failed = _channels.isEmpty;
          _error = '$error';
        }
      });
    }
  }

  void _selectSource(LiveSource source) {
    if (source.id == _source?.id) return;
    widget.repository.clear();
    setState(() {
      _source = source;
      _platforms = const [];
      _platform = '';
      _channels = const [];
      _lastGood = const [];
      _lastGoodPlatform = '';
      _page = 1;
      _hasMore = false;
      _loadingMore = false;
    });
    unawaited(_loadPlatforms());
  }

  void _selectPlatform(String id) {
    if (id == _platform) return;
    if (id == _favouritesId) {
      ++_generation;
      setState(() {
        _platform = _favouritesId;
        _channels = _visibleFavourites;
        _loading = false;
        _failed = false;
        _error = null;
        _hasMore = false;
        _loadingMore = false;
      });
      return;
    }
    final platform = _platforms.where((item) => item.id == id).firstOrNull;
    if (platform == null) return;
    unawaited(_loadChannels(platform));
  }

  Future<void> _open(int index) async {
    final source = _source;
    final channel = _channels[index];
    if (source == null) return;
    await widget.store.remember(channel);
    if (!mounted) return;
    // 与点播 PlaybackPage 一致经 root navigator 推出：播放页盖住整个
    // shell（桌面侧栏、手机浮动列），全屏时才是真全屏；留在分頁
    // navigator 里桌面侧栏会一直占着左边。
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => LivePlayerPage(
          repository: widget.repository,
          store: widget.store,
          source: source,
          channels: _channels,
          index: index,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(zh('直播')),
      actions: [
        IconButton(
          tooltip: zh('刷新'),
          onPressed: _loading
              ? null
              : () => unawaited(_loadPlatforms(force: true)),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: _body(context),
  );

  Widget _body(BuildContext context) {
    final sources = _sources;
    if (sources.isEmpty) {
      return StatusView(
        title: zh('暂无可用的直播源'),
        message: zh('当前分级模式屏蔽了全部直播源，关闭后即可观看。'),
        icon: Icons.live_tv_outlined,
      );
    }
    if (_failed) {
      return StatusView(
        title: zh('直播源暂时不可用'),
        message: _error,
        icon: Icons.cloud_off_rounded,
        action: zh('重试'),
        onAction: () => unawaited(_loadPlatforms(force: true)),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sources.length > 1) _sourceBar(sources),
        _platformBar(),
        const Divider(height: 1),
        Expanded(child: _channelBody(context)),
      ],
    );
  }

  Widget _sourceBar(List<LiveSource> sources) => SizedBox(
    height: 56,
    child: HorizontalScrollArrows(
      controller: _sourceScroll,
      builder: (context, controller) => HorizontalScrollBar(
        controller: controller,
        child: ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          itemCount: sources.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final source = sources[index];
            return _Chip(
              label: zh(source.name),
              selected: source.id == _source?.id,
              onTap: () => _selectSource(source),
            );
          },
        ),
      ),
    ),
  );

  Widget _platformBar() => SizedBox(
    height: 52,
    child: HorizontalScrollArrows(
      controller: _platformScroll,
      builder: (context, controller) => HorizontalScrollBar(
        controller: controller,
        child: ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          itemCount: _platforms.length + 1,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            if (index == 0) {
              return _Chip(
                label: zh('收藏 ${_visibleFavourites.length}'),
                selected: _platform == _favouritesId,
                onTap: () => _selectPlatform(_favouritesId),
              );
            }
            final platform = _platforms[index - 1];
            return _Chip(
              label: zh(platform.name),
              badge: platform.count > 0 ? '${platform.count}' : null,
              selected: platform.id == _platform,
              onTap: () => _selectPlatform(platform.id),
            );
          },
        ),
      ),
    ),
  );

  Widget _channelBody(BuildContext context) {
    if (_loading && _channels.isEmpty) {
      return StatusView.loading(title: zh('正在加载频道'));
    }
    if (_channels.isEmpty) {
      final favourite = _platform == _favouritesId;
      final platform = _platforms
          .where((item) => item.id == _platform)
          .firstOrNull;
      return StatusView(
        title: favourite ? zh('还没有收藏频道') : zh('该分类暂时没有频道'),
        message: favourite ? zh('在播放页点收藏，之后可以在这里快速找到。') : zh('可以重试加载，或换个分类看看。'),
        icon: favourite ? Icons.star_border_rounded : Icons.tv_off_rounded,
        // 收藏空係真空、唔係載入失敗，唔出重試掣；一般分類
        // 空就俾重試（冇分類時重載成個源嘅分類清單）。
        action: favourite ? null : zh('重试'),
        onAction: favourite
            ? null
            : () => unawaited(
                platform == null
                    ? _loadPlatforms(force: true)
                    : _loadChannels(platform),
              ),
      );
    }
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        24 + ShellBottomInset.of(context),
      ),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisExtent: 176,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: _channels.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _channels.length) {
          final platform = _platforms
              .where((item) => item.id == _platform)
              .firstOrNull;
          return _MoreTile(
            loading: _loadingMore,
            onTap: platform == null
                ? null
                : () => unawaited(_loadChannels(platform, append: true)),
          );
        }
        final ordered = _platform == _favouritesId
            ? _channels
            : [
                for (final c in _channels)
                  if (widget.store.isFavourite(c.key)) c,
                for (final c in _channels)
                  if (!widget.store.isFavourite(c.key)) c,
              ];
        final channel = ordered[index];
        final origIndex = _channels.indexOf(channel);
        return _ChannelTile(
          channel: channel,
          favourite: widget.store.isFavourite(channel.key),
          onToggleFavourite: () =>
              unawaited(widget.store.toggleFavourite(channel)),
          onTap: () => unawaited(_open(origIndex >= 0 ? origIndex : index)),
        );
      },
    );
  }
}

class _MoreTile extends StatelessWidget {
  const _MoreTile({required this.loading, required this.onTap});

  final bool loading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 16,
      child: GlassCard(
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: loading ? null : onTap,
          child: Center(
            child: loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: colors.onSurfaceVariant,
                      ),
                      Text(
                        zh('加载更多'),
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });
  final String label;
  final String? badge;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FocusRing(
    radius: 999,
    child: GlassChip(
      label: label,
      badge: badge,
      selected: selected,
      onTap: onTap,
      fontSize: 14,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
    ),
  );
}

class _ChannelTile extends StatelessWidget {
  const _ChannelTile({
    required this.channel,
    required this.onTap,
    this.favourite = false,
    this.onToggleFavourite,
  });
  final LiveChannel channel;
  final VoidCallback onTap;
  final bool favourite;
  final VoidCallback? onToggleFavourite;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // 房间型直播源把「主播 · 房间标题 · 热度」放在 subtitle 里。
    final secondary = channel.number.isNotEmpty
        ? channel.number
        : channel.subtitle;
    return FocusRing(
      radius: 16,
      child: GlassCard(
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _LiveCover(channel: channel),
                    if (onToggleFavourite != null)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onToggleFavourite,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.48),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                                width: 0.8,
                              ),
                            ),
                            child: Icon(
                              favourite
                                  ? Icons.star_rounded
                                  : Icons.star_outline_rounded,
                              size: 16,
                              color: favourite
                                  ? const Color(0xFFFFC542)
                                  : Colors.white.withValues(alpha: 0.9),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        zh(channel.name),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (secondary.isNotEmpty)
                        Text(
                          zh(secondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 直播間封面圖：用頻道自己的 headers（Referer/User-Agent）攞圖，
/// 封面地址失效時退回 logo 地址再試，兩者都唔得就顯示佔位圖。
/// 直播截圖會不斷更新，唔入海報磁碟快取，靠 Flutter 圖片快取。
class _LiveCover extends StatefulWidget {
  const _LiveCover({required this.channel});
  final LiveChannel channel;

  @override
  State<_LiveCover> createState() => _LiveCoverState();
}

class _LiveCoverState extends State<_LiveCover> {
  var _attempt = 0;

  List<String> get _candidates => [
    if (widget.channel.cover.isNotEmpty) widget.channel.cover,
    if (widget.channel.logo.isNotEmpty &&
        widget.channel.logo != widget.channel.cover)
      widget.channel.logo,
  ];

  @override
  void didUpdateWidget(covariant _LiveCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channel.key != widget.channel.key ||
        oldWidget.channel.coverUrl != widget.channel.coverUrl) {
      _attempt = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: glassCellColor(context),
      child: Center(
        child: Icon(
          Icons.live_tv_outlined,
          size: 32,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
    final candidates = _candidates;
    if (_attempt >= candidates.length) return placeholder;
    final headers = widget.channel.headers;
    return Image.network(
      candidates[_attempt],
      headers: headers.isEmpty ? null : headers,
      fit: BoxFit.cover,
      cacheWidth: 440,
      excludeFromSemantics: true,
      loadingBuilder: (_, child, progress) =>
          progress == null ? child : placeholder,
      errorBuilder: (_, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _attempt++);
        });
        return placeholder;
      },
    );
  }
}

/// 全局共享的直播仓库：复用同一个 HttpClient 与频道缓存，避免每次进入直播页
/// 都新建连接池；进程退出时随应用一起释放。
LiveRepository? _shared;

LiveRepository sharedLiveRepository() => _shared ??= LiveRepository();

/// 直播收藏/最近观看存储（單用戶，全局一份）。
LiveStore? _liveStore;

LiveStore liveStoreFor(LocalStore owner) =>
    _liveStore ??= LiveStore(owner.preferences)..load();

/// 直播主標籤頁：殼層 tab 直接掛呢個，唔再經「我的」推入。
///
/// 18+ 開關（showAdultContent）變化時以 greenMode 重新掛 [LivePage]
/// （key 帶 greenMode，源清單即時跟返 livePublic 規則重篩）。
class LiveTabPage extends StatelessWidget {
  const LiveTabPage({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final repository = sharedLiveRepository()
      ..appRepository = AppScope.of(context).repository;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final greenMode = !store.showAdultContent;
        return LivePage(
          key: ValueKey('live-tab|$greenMode'),
          repository: repository,
          store: liveStoreFor(store),
          greenMode: greenMode,
        );
      },
    );
  }
}
