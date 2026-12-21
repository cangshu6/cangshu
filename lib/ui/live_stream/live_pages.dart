import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../live_stream/live_models.dart';
import '../../live_stream/live_store.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import 'live_player_page.dart';

/// 仓鼠直播五页（推荐/分类/搜索/关注/我的）+ 共用房间卡/网格。
/// 结构借鉴 Focus Live 的页签划分，代码为仓鼠自有实现；无弹幕。

Color livePlatformColor(LivePlatform platform) => switch (platform) {
  LivePlatform.bilibili => const Color(0xFFFB7299),
  LivePlatform.douyu => const Color(0xFFFF5D23),
  LivePlatform.huya => const Color(0xFFFF9600),
  LivePlatform.douyin => const Color(0xFFFE2C55),
  LivePlatform.kuaishou => const Color(0xFFFF4906),
};

/// 封面图防盗链 Referer（B站等封面不带 Referer 会 403）。
Map<String, String> liveCoverHeaders(LivePlatform platform) => {
  'Referer': switch (platform) {
    LivePlatform.bilibili => 'https://live.bilibili.com/',
    LivePlatform.douyu => 'https://www.douyu.com/',
    LivePlatform.huya => 'https://www.huya.com/',
    LivePlatform.douyin => 'https://live.douyin.com/',
    LivePlatform.kuaishou => 'https://live.kuaishou.com/',
  },
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
};

/// 五平台页签：品牌色点 + 名，横向滚动。
class LivePlatformTabs extends StatelessWidget {
  const LivePlatformTabs({
    super.key,
    required this.platform,
    required this.onChanged,
  });

  final LivePlatform platform;
  final ValueChanged<LivePlatform> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        spacing: 8,
        children: [
          for (final p in LivePlatform.values)
            Semantics(
              button: true,
              selected: p == platform,
              label: zh(p.label),
              child: InkWell(
                onTap: () => onChanged(p),
                borderRadius: BorderRadius.circular(999),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: p == platform
                        ? livePlatformColor(p).withValues(alpha: 0.16)
                        : scheme.surfaceContainerHighest.withValues(
                            alpha: 0.45,
                          ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: p == platform
                          ? livePlatformColor(p).withValues(alpha: 0.65)
                          : glassBorderColor(context),
                      width: 0.9,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: livePlatformColor(p),
                          shape: BoxShape.circle,
                        ),
                      ),
                      Text(
                        zh(p.label),
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.15,
                          fontWeight: p == platform
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: p == platform
                              ? scheme.onSurface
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
    );
  }
}

/// 打开直播间播放页。
Future<void> openLiveRoom(
  BuildContext context, {
  required LiveStore store,
  required LiveSite site,
  required LiveRoom room,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => LivePlayerPage(store: store, site: site, room: room),
    ),
  );
}

String _watchingText(LiveRoom room) {
  if (room.watching.isNotEmpty) return room.watching;
  if (room.online > 0) return formatWatching(room.online);
  return '';
}

/// 房间卡：16:9 封面 + 标题 + 主播 + 热度，右上关注按钮真实切换。
class LiveRoomCard extends StatelessWidget {
  const LiveRoomCard({
    super.key,
    required this.room,
    required this.store,
    required this.onTap,
  });

  final LiveRoom room;
  final LiveStore store;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final watching = _watchingText(room);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (room.cover.isNotEmpty)
                      Image.network(
                        room.cover,
                        fit: BoxFit.cover,
                        headers: liveCoverHeaders(room.platform),
                        // 双列卡封面按显示尺寸解码，多页保活不占内存。
                        cacheWidth: 480,
                        errorBuilder: (_, _, _) => _coverPlaceholder(context),
                      )
                    else
                      _coverPlaceholder(context),
                    if (!room.isLive)
                      ColoredBox(
                        color: Colors.black.withValues(alpha: 0.45),
                        child: Center(
                          child: Text(
                            zh('未开播'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: _badge(
                        room.isLive ? zh('直播中') : zh('未开播'),
                        room.isLive
                            ? livePlatformColor(room.platform)
                            : Colors.black54,
                      ),
                    ),
                    if (watching.isNotEmpty)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: _badge(watching, Colors.black54),
                      ),
                    Positioned(
                      top: 2,
                      right: 2,
                      child: ListenableBuilder(
                        listenable: store,
                        builder: (context, _) {
                          final fav = store.isFavorite(room);
                          return IconButton(
                            tooltip: zh(fav ? '取消关注' : '关注'),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => store.toggleFavorite(room),
                            icon: Icon(
                              fav
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              size: 20,
                              color: fav ? Colors.redAccent : Colors.white,
                              shadows: const [
                                Shadow(color: Colors.black54, blurRadius: 6),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              room.title.isEmpty ? zh('直播间') : room.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.25,
              ),
            ),
            const SizedBox(height: 3),
            Row(
              spacing: 5,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: livePlatformColor(room.platform),
                    shape: BoxShape.circle,
                  ),
                ),
                if (room.avatar.isNotEmpty)
                  ClipOval(
                    child: Image.network(
                      room.avatar,
                      width: 16,
                      height: 16,
                      fit: BoxFit.cover,
                      headers: liveCoverHeaders(room.platform),
                      cacheWidth: 48,
                      cacheHeight: 48,
                      errorBuilder: (_, _, _) =>
                          const SizedBox(width: 16, height: 16),
                    ),
                  ),
                Expanded(
                  child: Text(
                    [
                      if (room.nick.isNotEmpty) room.nick,
                      room.platform.label,
                      if (room.categoryName.isNotEmpty) room.categoryName,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.88),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _coverPlaceholder(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: livePlatformColor(room.platform).withValues(alpha: 0.18),
      child: Center(
        child: Icon(
          Icons.live_tv_rounded,
          size: 34,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
        ),
      ),
    );
  }
}

/// 双列房间网格。底部留白让过悬浮胶囊底栏。
class LiveRoomGrid extends StatelessWidget {
  const LiveRoomGrid({
    super.key,
    required this.rooms,
    required this.store,
    required this.onRoomTap,
    this.controller,
    this.bottomPadding = 110,
    this.footer,
  });

  final List<LiveRoom> rooms;
  final LiveStore store;
  final ValueChanged<LiveRoom> onRoomTap;
  final ScrollController? controller;
  final double bottomPadding;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final cardWidth = (width - 16 * 2 - 12) / 2;
    // 封面 16:9 + 两行标题 + 主播行。
    final extent = cardWidth * 9 / 16 + 6 + 42 + 3 + 18;
    return GridView.builder(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPadding),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        mainAxisExtent: extent,
      ),
      itemCount: rooms.length + (footer == null ? 0 : 1),
      itemBuilder: (context, index) {
        if (index >= rooms.length) return footer!;
        final room = rooms[index];
        return LiveRoomCard(
          key: ValueKey(room.key),
          room: room,
          store: store,
          onTap: () => onRoomTap(room),
        );
      },
    );
  }
}

/// 分页房间列表通用逻辑：下拉刷新 + 触底加载 + 去重 + 错误重试。
mixin _RoomPager<T extends StatefulWidget> on State<T> {
  final rooms = <LiveRoom>[];
  final scrollController = ScrollController();
  var _page = 0;
  var loading = false;
  var loadingMore = false;
  var hasMore = true;
  Object? error;
  var _generation = 0;

  Future<List<LiveRoom>> fetchRooms(int page);
  LiveStore get pagerStore;
  void onRoomTap(LiveRoom room);

  void initPager({bool autoLoad = true}) {
    scrollController.addListener(_onScroll);
    if (autoLoad) loadFirst();
  }

  void disposePager() {
    _generation++;
    scrollController.dispose();
  }

  void _onScroll() {
    if (!scrollController.hasClients) return;
    final pos = scrollController.position;
    if (pos.pixels > pos.maxScrollExtent - 700) loadMore();
  }

  Future<void> loadFirst() async {
    final gen = ++_generation;
    setState(() {
      loading = true;
      error = null;
      hasMore = true;
    });
    try {
      final list = await fetchRooms(1);
      if (!mounted || gen != _generation) return;
      setState(() {
        rooms
          ..clear()
          ..addAll(list);
        _page = 1;
        hasMore = list.isNotEmpty;
        loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        error = e;
        loading = false;
      });
    }
  }

  Future<void> loadMore() async {
    if (loading || loadingMore || !hasMore || error != null) return;
    final gen = _generation;
    setState(() => loadingMore = true);
    try {
      final list = await fetchRooms(_page + 1);
      if (!mounted || gen != _generation) return;
      final seen = rooms.map((e) => e.key).toSet();
      final fresh = list.where((e) => seen.add(e.key)).toList();
      setState(() {
        rooms.addAll(fresh);
        _page++;
        // 空页或整页重复都视为到底，避免无限请求。
        hasMore = fresh.isNotEmpty;
        loadingMore = false;
      });
    } catch (_) {
      if (!mounted || gen != _generation) return;
      // 加载更多失败不清空已有列表，停分页，下拉刷新可重试。
      setState(() {
        hasMore = false;
        loadingMore = false;
      });
    }
  }

  Widget roomBody({required String emptyText}) {
    if (loading && rooms.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (error != null && rooms.isEmpty) {
      return _ErrorRetry(error: error!, onRetry: loadFirst);
    }
    if (rooms.isEmpty) {
      return RefreshIndicator(
        onRefresh: loadFirst,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 120, 32, 0),
              child: Text(
                zh(emptyText),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: loadFirst,
      child: LiveRoomGrid(
        rooms: rooms,
        store: pagerStore,
        onRoomTap: onRoomTap,
        controller: scrollController,
        footer: loadingMore
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CircularProgressIndicator(),
                ),
              )
            : null,
      ),
    );
  }
}

class _ErrorRetry extends StatelessWidget {
  const _ErrorRetry({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 40,
              color: scheme.onSurfaceVariant,
            ),
            Text(
              zh('加载失败，下拉或点重试'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            Text(
              '$error',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            FilledButton.tonal(onPressed: onRetry, child: Text(zh('重试'))),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 推荐

class LiveRecommendPage extends StatefulWidget {
  const LiveRecommendPage({super.key, required this.store, required this.site});

  final LiveStore store;
  final LiveSite site;

  @override
  State<LiveRecommendPage> createState() => _LiveRecommendPageState();
}

class _LiveRecommendPageState extends State<LiveRecommendPage>
    with _RoomPager<LiveRecommendPage> {
  @override
  LiveStore get pagerStore => widget.store;

  @override
  Future<List<LiveRoom>> fetchRooms(int page) =>
      widget.site.recommendRooms(page);

  @override
  void onRoomTap(LiveRoom room) =>
      openLiveRoom(context, store: widget.store, site: widget.site, room: room);

  @override
  void initState() {
    super.initState();
    initPager();
  }

  @override
  void dispose() {
    disposePager();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      roomBody(emptyText: '暂无推荐房间，下拉刷新试试');
}

// ---------------------------------------------------------------- 分类

class LiveCategoryPage extends StatefulWidget {
  const LiveCategoryPage({super.key, required this.store, required this.site});

  final LiveStore store;
  final LiveSite site;

  @override
  State<LiveCategoryPage> createState() => _LiveCategoryPageState();
}

class _LiveCategoryPageState extends State<LiveCategoryPage> {
  List<LiveCategory> _categories = const [];
  var _selected = 0;
  var _loading = true;
  Object? _error;
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final gen = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.site.categories();
      if (!mounted || gen != _generation) return;
      setState(() {
        _categories = list;
        _selected = 0;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _categories.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _categories.isEmpty) {
      return _ErrorRetry(error: _error!, onRetry: _load);
    }
    if (_categories.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 120, 32, 0),
              child: Text(
                zh('暂无分类，下拉刷新试试'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final category = _categories[_selected.clamp(0, _categories.length - 1)];
    // 无子分区的分类本身即分区，点进去直接看房间。
    final areas = category.areas.isNotEmpty
        ? category.areas
        : [LiveArea(id: category.id, name: category.name, pic: '')];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(10, 10, 4, 110),
            itemCount: _categories.length,
            itemBuilder: (context, index) {
              final cat = _categories[index];
              final selected = index == _selected;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: InkWell(
                  onTap: () => setState(() => _selected = index),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? scheme.primaryContainer.withValues(alpha: 0.75)
                          : scheme.surfaceContainerHighest.withValues(
                              alpha: 0.4,
                            ),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: selected
                            ? scheme.primary.withValues(alpha: 0.45)
                            : glassBorderColor(context),
                        width: 0.9,
                      ),
                    ),
                    child: Text(
                      cat.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: GridView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(10, 10, 16, 110),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                mainAxisExtent: 92,
              ),
              itemCount: areas.length,
              itemBuilder: (context, index) {
                final area = areas[index];
                return InkWell(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => _LiveAreaRoomsPage(
                        store: widget.store,
                        site: widget.site,
                        area: area,
                      ),
                    ),
                  ),
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    decoration: glassCellDecoration(
                      context,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: 6,
                      children: [
                        if (area.pic.isNotEmpty)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.network(
                              area.pic,
                              width: 40,
                              height: 40,
                              fit: BoxFit.cover,
                              headers: liveCoverHeaders(widget.site.platform),
                              cacheWidth: 120,
                              cacheHeight: 120,
                              errorBuilder: (_, _, _) => Icon(
                                Icons.grid_view_rounded,
                                size: 26,
                                color: livePlatformColor(widget.site.platform),
                              ),
                            ),
                          )
                        else
                          Icon(
                            Icons.grid_view_rounded,
                            size: 26,
                            color: livePlatformColor(widget.site.platform),
                          ),
                        Text(
                          area.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 13,
                            height: 1.2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _LiveAreaRoomsPage extends StatefulWidget {
  const _LiveAreaRoomsPage({
    required this.store,
    required this.site,
    required this.area,
  });

  final LiveStore store;
  final LiveSite site;
  final LiveArea area;

  @override
  State<_LiveAreaRoomsPage> createState() => _LiveAreaRoomsPageState();
}

class _LiveAreaRoomsPageState extends State<_LiveAreaRoomsPage>
    with _RoomPager<_LiveAreaRoomsPage> {
  @override
  LiveStore get pagerStore => widget.store;

  @override
  Future<List<LiveRoom>> fetchRooms(int page) =>
      widget.site.categoryRooms(widget.area, page);

  @override
  void onRoomTap(LiveRoom room) =>
      openLiveRoom(context, store: widget.store, site: widget.site, room: room);

  @override
  void initState() {
    super.initState();
    initPager();
  }

  @override
  void dispose() {
    disposePager();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          spacing: 8,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: livePlatformColor(widget.site.platform),
                shape: BoxShape.circle,
              ),
            ),
            Expanded(
              child: Text(
                '${widget.site.platform.label} · ${widget.area.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      body: roomBody(emptyText: '该分区暂无直播房间，下拉刷新试试'),
    );
  }
}

// ---------------------------------------------------------------- 搜索

/// 从粘贴文本解析直达房间：五平台链接（含短链域名待解析）/
/// 平台前缀 / 纯房间号（平台待选）。返回 null 表示按关键词搜索。
({LivePlatform? platform, String roomId, bool isShortLink})? parseLiveDirect(
  String raw,
) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  // 平台前缀：bilibili:123 / B站 123 等。
  final prefix = RegExp(
    r'^(bilibili|douyu|huya|douyin|kuaishou|B站|斗鱼|虎牙|抖音|快手)\s*[:：\s]\s*([A-Za-z0-9_-]+)$',
  ).firstMatch(text);
  if (prefix != null) {
    final name = prefix.group(1)!;
    final platform = switch (name) {
      'B站' => LivePlatform.bilibili,
      '斗鱼' => LivePlatform.douyu,
      '虎牙' => LivePlatform.huya,
      '抖音' => LivePlatform.douyin,
      '快手' => LivePlatform.kuaishou,
      _ => LivePlatformX.fromId(name),
    };
    return (platform: platform, roomId: prefix.group(2)!, isShortLink: false);
  }
  // 链接：从文本里抽第一个 URL（分享文案常带前后缀）。
  final urlMatch = RegExp(r'https?://[^\s，。；、]+').firstMatch(text);
  if (urlMatch != null) {
    final uri = Uri.tryParse(urlMatch.group(0)!);
    if (uri != null) {
      final host = uri.host.toLowerCase();
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      bool hostIs(String domain) => host == domain || host.endsWith('.$domain');
      if (hostIs('b23.tv') ||
          hostIs('v.douyin.com') ||
          hostIs('v.kuaishou.com')) {
        return (platform: null, roomId: urlMatch.group(0)!, isShortLink: true);
      }
      if (hostIs('bilibili.com') && segments.isNotEmpty) {
        // live.bilibili.com/123 或 www.bilibili.com/live/123
        final id = segments.first == 'live' && segments.length > 1
            ? segments[1]
            : segments.first;
        if (RegExp(r'^\d+$').hasMatch(id)) {
          return (
            platform: LivePlatform.bilibili,
            roomId: id,
            isShortLink: false,
          );
        }
      }
      if (hostIs('douyu.com') && segments.isNotEmpty) {
        final id = segments.first;
        if (RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id) &&
            id != 'directory' &&
            id != 'topic') {
          return (platform: LivePlatform.douyu, roomId: id, isShortLink: false);
        }
      }
      if (hostIs('huya.com') && segments.isNotEmpty) {
        final id = segments.first;
        if (RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id) && id != 'g') {
          return (platform: LivePlatform.huya, roomId: id, isShortLink: false);
        }
      }
      if (hostIs('douyin.com') && segments.isNotEmpty) {
        // live.douyin.com/123456 或 www.douyin.com/...?room_id=
        final queryId = uri.queryParameters['room_id'] ?? '';
        final id = queryId.isNotEmpty ? queryId : segments.last;
        if (RegExp(r'^\d+$').hasMatch(id)) {
          return (
            platform: LivePlatform.douyin,
            roomId: id,
            isShortLink: false,
          );
        }
      }
      if (hostIs('kuaishou.com') && segments.isNotEmpty) {
        // live.kuaishou.com/u/<id>
        final id = (segments.first == 'u' || segments.first == 'profile') &&
                segments.length > 1
            ? segments[1]
            : segments.first;
        if (RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
          return (
            platform: LivePlatform.kuaishou,
            roomId: id,
            isShortLink: false,
          );
        }
      }
    }
    return null;
  }
  // 纯房间号（数字或无空格短串）：平台待用户选，也可改走关键词搜索。
  if (RegExp(r'^[A-Za-z0-9_-]{2,32}$').hasMatch(text) &&
      RegExp(r'\d').hasMatch(text)) {
    return (platform: null, roomId: text, isShortLink: false);
  }
  return null;
}

class LiveSearchPage extends StatefulWidget {
  const LiveSearchPage({
    super.key,
    required this.store,
    required this.sites,
    required this.platformNotifier,
  });

  final LiveStore store;
  final Map<LivePlatform, LiveSite> sites;

  /// 当前平台（页头页签切换）；切平台后若已搜过关键词自动重搜。
  final ValueListenable<LivePlatform> platformNotifier;

  @override
  State<LiveSearchPage> createState() => _LiveSearchPageState();
}

class _LiveSearchPageState extends State<LiveSearchPage>
    with _RoomPager<LiveSearchPage> {
  final _controller = TextEditingController();
  var _keyword = '';
  var _searched = false;
  var _resolving = false;

  LivePlatform get _platform => widget.platformNotifier.value;
  LiveSite get _site => widget.sites[_platform]!;

  @override
  LiveStore get pagerStore => widget.store;

  @override
  Future<List<LiveRoom>> fetchRooms(int page) =>
      _site.searchRooms(_keyword, page);

  @override
  void onRoomTap(LiveRoom room) => openLiveRoom(
    context,
    store: widget.store,
    site: widget.sites[room.platform]!,
    room: room,
  );

  @override
  void initState() {
    super.initState();
    initPager(autoLoad: false);
    widget.platformNotifier.addListener(_onPlatformChanged);
  }

  @override
  void dispose() {
    widget.platformNotifier.removeListener(_onPlatformChanged);
    _controller.dispose();
    disposePager();
    super.dispose();
  }

  void _onPlatformChanged() {
    if (!mounted) return;
    setState(() {});
    if (_searched && _keyword.isNotEmpty) loadFirst();
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _resolving) return;
    FocusScope.of(context).unfocus();
    final direct = parseLiveDirect(text);
    if (direct == null) {
      _searchKeyword(text);
      return;
    }
    if (direct.isShortLink) {
      await _resolveShortLink(direct.roomId);
      return;
    }
    if (direct.platform != null) {
      _openDirect(direct.platform!, direct.roomId);
      return;
    }
    // 纯房间号：选平台直达，或按关键词搜索。
    final choice = await showModalBottomSheet<Object>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(zh('「$text」是房间号？选择平台直达')),
              subtitle: Text(zh('也可以按关键词在${_platform.label}搜索')),
            ),
            for (final p in LivePlatform.values)
              ListTile(
                leading: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: livePlatformColor(p),
                    shape: BoxShape.circle,
                  ),
                ),
                title: Text(zh('${p.label}房间 $text')),
                onTap: () => Navigator.of(sheetContext).pop(p),
              ),
            ListTile(
              leading: const Icon(Icons.search_rounded),
              title: Text(zh('按关键词搜索')),
              onTap: () => Navigator.of(sheetContext).pop('keyword'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice is LivePlatform) {
      _openDirect(choice, direct.roomId);
    } else {
      _searchKeyword(text);
    }
  }

  void _searchKeyword(String text) {
    setState(() {
      _keyword = text;
      _searched = true;
    });
    loadFirst();
  }

  void _openDirect(LivePlatform platform, String roomId) {
    openLiveRoom(
      context,
      store: widget.store,
      site: widget.sites[platform]!,
      room: LiveRoom(
        platform: platform,
        roomId: roomId,
        title: '${platform.label}房间 $roomId',
      ),
    );
  }

  /// 短链（b23.tv / v.douyin.com / v.kuaishou.com）跟随重定向
  /// 拿到真实房间链接后再解析。
  Future<void> _resolveShortLink(String url) async {
    setState(() => _resolving = true);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      );
      final resp = await req.close().timeout(const Duration(seconds: 15));
      final target = resp.redirects.isEmpty
          ? url
          : resp.redirects.last.location.toString();
      await resp.drain<void>().timeout(const Duration(seconds: 5));
      if (!mounted) return;
      final direct = parseLiveDirect(target);
      if (direct != null && direct.platform != null && !direct.isShortLink) {
        _openDirect(direct.platform!, direct.roomId);
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(zh('短链解析失败，换完整链接试试'))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(zh('短链解析失败，检查网络后重试'))));
      }
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _resolving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    hintText: zh('搜${_platform.label}房间，或粘贴链接/房间号直达'),
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _controller.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: zh('清空'),
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () => setState(_controller.clear),
                          ),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              FilledButton(
                onPressed: _resolving ? null : _submit,
                child: _resolving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(zh('搜索')),
              ),
            ],
          ),
        ),
        Expanded(
          child: !_searched
              ? ListView(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 110),
                  children: [
                    Icon(
                      Icons.link_rounded,
                      size: 36,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      zh(
                        '输入关键词搜当前平台房间；粘贴 B站/斗鱼/虎牙/抖音/快手'
                        '直播链接（含 b23.tv、v.douyin.com、v.kuaishou.com 短链）'
                        '或房间号，可直达任意平台房间。',
                      ),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                  ],
                )
              : roomBody(emptyText: '没搜到相关房间，换个关键词试试'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 关注/历史

class LiveFollowPage extends StatefulWidget {
  const LiveFollowPage({super.key, required this.store, required this.sites});

  final LiveStore store;
  final Map<LivePlatform, LiveSite> sites;

  @override
  State<LiveFollowPage> createState() => _LiveFollowPageState();
}

class _LiveFollowPageState extends State<LiveFollowPage> {
  var _tab = 0; // 0 关注 / 1 历史
  var _refreshing = false;
  var _refreshedOnce = false;

  @override
  void initState() {
    super.initState();
    // 首次进关注页自动刷一轮开播状态（light 详情，请求砍半）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_refreshedOnce) {
        _refreshedOnce = true;
        _refreshStatus();
      }
    });
  }

  /// 并发池刷新关注开播状态：并发 6、单房 8 秒超时，
  /// 失败保留旧状态不误判下播；开播的排前面。
  Future<void> _refreshStatus() async {
    if (_refreshing) return;
    final favorites = List<LiveRoom>.of(widget.store.favorites);
    if (favorites.isEmpty) return;
    setState(() => _refreshing = true);
    final updated = <String, LiveRoom>{};
    var cursor = 0;
    Future<void> worker() async {
      while (cursor < favorites.length) {
        final room = favorites[cursor++];
        final site = widget.sites[room.platform];
        if (site == null) continue;
        try {
          final detail = await site
              .roomDetail(room.roomId, light: true)
              .timeout(const Duration(seconds: 8));
          updated[room.key] = detail.room;
        } catch (_) {
          // 保留旧状态。
        }
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
    if (!mounted) return;
    final store = widget.store;
    for (var i = 0; i < store.favorites.length; i++) {
      final fresh = updated[store.favorites[i].key];
      if (fresh != null) store.favorites[i] = fresh;
    }
    store.favorites.sort((a, b) {
      if (a.isLive != b.isLive) return a.isLive ? -1 : 1;
      return b.online.compareTo(a.online);
    });
    // 写回本地（persistCookies 即整表保存；关注/历史/cookie 同文件）。
    unawaited(store.persistCookies());
    setState(() => _refreshing = false);
  }

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('清空观看历史？')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('清空')),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.store.clearHistory();
      if (mounted) setState(() {});
    }
  }

  void _open(LiveRoom room) => openLiveRoom(
    context,
    store: widget.store,
    site: widget.sites[room.platform]!,
    room: room,
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(
            spacing: 8,
            children: [
              SegmentedButton<int>(
                segments: [
                  ButtonSegment(value: 0, label: Text(zh('关注'))),
                  ButtonSegment(value: 1, label: Text(zh('历史'))),
                ],
                selected: {_tab},
                onSelectionChanged: (s) => setState(() => _tab = s.first),
                showSelectedIcon: false,
              ),
              const Spacer(),
              if (_tab == 0)
                IconButton(
                  tooltip: zh('刷新开播状态'),
                  onPressed: _refreshing ? null : _refreshStatus,
                  icon: _refreshing
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded),
                )
              else
                IconButton(
                  tooltip: zh('清空历史'),
                  onPressed: widget.store.history.isEmpty
                      ? null
                      : _clearHistory,
                  icon: const Icon(Icons.delete_sweep_outlined),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: widget.store,
            builder: (context, _) {
              final rooms = _tab == 0
                  ? widget.store.favorites
                  : widget.store.history;
              if (rooms.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      zh(
                        _tab == 0
                            ? '还没有关注的房间，在房间卡或播放页点爱心关注'
                            : '还没有观看历史，进过的房间会出现在这里',
                      ),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                );
              }
              final grid = LiveRoomGrid(
                rooms: List.of(rooms),
                store: widget.store,
                onRoomTap: _open,
              );
              return _tab == 0
                  ? RefreshIndicator(onRefresh: _refreshStatus, child: grid)
                  : grid;
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 我的

class LiveMinePage extends StatelessWidget {
  const LiveMinePage({super.key, required this.store, required this.sites});

  final LiveStore store;
  final Map<LivePlatform, LiveSite> sites;

  Future<void> _editCookie(BuildContext context, LivePlatform platform) async {
    final current = store
        .cookiesFor(platform)
        .entries
        .map((e) => '${e.key}=${e.value}')
        .join('; ');
    final controller = TextEditingController(text: current);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('${platform.label} Cookie')),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Text(
                zh(
                  '在浏览器登录${platform.label}后，从开发者工具复制完整 Cookie '
                  '（k=v; k2=v2 格式）粘贴到这里。填了才能看原画/高清档，'
                  '保存后立即生效，只存本机 live 目录。',
                ),
                style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                  color: Theme.of(
                    dialogContext,
                  ).colorScheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              TextField(
                controller: controller,
                maxLines: 6,
                minLines: 3,
                decoration: InputDecoration(
                  hintText: zh('粘贴 Cookie 字符串'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('保存')),
          ),
        ],
      ),
    );
    if (saved == true) {
      await store.setCookieString(platform, controller.text.trim());
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(zh('${platform.label} Cookie 已保存'))),
        );
      }
    }
    controller.dispose();
  }

  Future<void> _clearCookie(BuildContext context, LivePlatform platform) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('清除${platform.label} Cookie？')),
        content: Text(zh('清除后该平台回到游客档位（可能限清晰度）。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('清除')),
          ),
        ],
      ),
    );
    if (ok == true) await store.setCookieString(platform, '');
  }

  Future<void> _clearHistory(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('清空观看历史？')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('清空')),
          ),
        ],
      ),
    );
    if (ok == true) await store.clearHistory();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 110),
          children: [
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: _statCard(
                    context,
                    Icons.favorite_rounded,
                    '${store.favorites.length}',
                    '关注房间',
                  ),
                ),
                Expanded(
                  child: _statCard(
                    context,
                    Icons.history_rounded,
                    '${store.history.length}',
                    '观看历史',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              zh('平台账号 Cookie'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              zh('游客可看大部分房间；填登录 Cookie 解锁原画/高清档。'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            for (final p in LivePlatform.values) ...[
              GlassCard(
                child: ListTile(
                  leading: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: livePlatformColor(p),
                      shape: BoxShape.circle,
                    ),
                  ),
                  title: Text(zh(p.label)),
                  subtitle: Text(
                    store.cookiesFor(p).isEmpty
                        ? zh('未填写（游客档位）')
                        : zh('已填写 ${store.cookiesFor(p).length} 项'),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (store.cookiesFor(p).isNotEmpty)
                        IconButton(
                          tooltip: zh('清除'),
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => _clearCookie(context, p),
                        ),
                      FilledButton.tonal(
                        onPressed: () => _editCookie(context, p),
                        child: Text(
                          zh(store.cookiesFor(p).isEmpty ? '填入' : '编辑'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 6),
            GlassCard(
              child: ListTile(
                leading: const Icon(Icons.delete_sweep_outlined),
                title: Text(zh('清空观看历史')),
                subtitle: Text(zh('只清历史，不影响关注与 Cookie')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: store.history.isEmpty
                    ? null
                    : () => _clearHistory(context),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _statCard(
    BuildContext context,
    IconData icon,
    String value,
    String label,
  ) {
    final theme = Theme.of(context);
    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          spacing: 4,
          children: [
            Icon(icon, color: theme.colorScheme.primary),
            Text(
              value,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            Text(
              zh(label),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
