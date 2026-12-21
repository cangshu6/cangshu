import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../live_stream/live_models.dart';
import '../../live_stream/live_store.dart';
import '../../zh_script.dart';
import '../widgets/glass.dart';
import 'live_appearance_pages.dart';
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
              // 旧关注记录标题可能是占位，补全前先用主播名顶上。
              LiveStore.isPlaceholderTitle(room)
                  ? (room.nick.isNotEmpty ? room.nick : zh('直播间'))
                  : room.title,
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
  var _refreshQueued = false;

  /// 已见过的关注 key：页面保活期间新关注的房间（可能只有占位
  /// 字段）要自动补一轮详情，不能只在首次进页刷新。
  final _knownFavoriteKeys = <String>{};

  @override
  void initState() {
    super.initState();
    _knownFavoriteKeys.addAll(widget.store.favorites.map((e) => e.key));
    widget.store.addListener(_onStoreChanged);
    // 首次进关注页自动刷一轮：开播状态 + 补全旧记录缺的字段。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshStatus();
    });
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    final keys = widget.store.favorites.map((e) => e.key).toSet();
    final hasNew = keys.difference(_knownFavoriteKeys).isNotEmpty;
    _knownFavoriteKeys
      ..clear()
      ..addAll(keys);
    if (!hasNew || !mounted) return;
    if (_refreshing) {
      _refreshQueued = true;
    } else {
      // 等当前帧的关注切换落定再刷，避免与播放页返回动画抢帧。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshStatus();
      });
    }
  }

  /// 并发池刷新关注：并发 6。先 light 详情拿开播状态/人气，
  /// 合并后仍缺封面/标题/主播名/分区（旧占位记录或 light 返回
  /// 稀疏）再补一轮完整详情。合并走 LiveStore.mergeRoom，
  /// 空字段绝不覆盖已有字段；失败保留旧记录不误判下播。
  Future<void> _refreshStatus() async {
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    if (widget.store.favorites.isEmpty) return;
    setState(() => _refreshing = true);
    try {
      do {
        _refreshQueued = false;
        final favorites = List<LiveRoom>.of(widget.store.favorites);
        final updated = <String, LiveRoom>{};
        var cursor = 0;
        Future<void> worker() async {
          while (cursor < favorites.length) {
            final room = favorites[cursor++];
            final site = widget.sites[room.platform];
            if (site == null) continue;
            var merged = room;
            try {
              final detail = await site
                  .roomDetail(room.roomId, light: true)
                  .timeout(const Duration(seconds: 8));
              merged = LiveStore.mergeRoom(merged, detail.room);
            } catch (_) {
              // light 失败也继续尝试完整详情补字段。
            }
            if (LiveStore.roomNeedsDetail(merged)) {
              try {
                final detail = await site
                    .roomDetail(room.roomId)
                    .timeout(const Duration(seconds: 12));
                merged = LiveStore.mergeRoom(merged, detail.room);
              } catch (_) {
                // 保留已合并结果，下次进页/下拉再补。
              }
            }
            if (!identical(merged, room)) updated[room.key] = merged;
          }
        }

        await Future.wait([for (var i = 0; i < 6; i++) worker()]);
        if (!mounted) return;
        // 合并回写 + 开播置顶 + 落盘（store 内完成）。
        await widget.store.applyFavoriteUpdates(updated);
        if (!mounted) return;
      } while (_refreshQueued);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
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

/// 三方认证平台配置：官方登录页 + 回读 cookie 的域名。
/// 结构借鉴 Focus Live 的三方认证页，代码为仓鼠自有实现。
class _LiveAuthConfig {
  const _LiveAuthConfig({
    required this.platform,
    required this.name,
    required this.loginUrl,
    required this.cookieUrls,
    required this.hint,
  });

  final LivePlatform platform;

  /// 认证页显示名（B站用全称哔哩哔哩）。
  final String name;
  final String loginUrl;

  /// 登录完成后逐个域名回读 cookie（登录态常跨子域，如斗鱼
  /// acf_* 在 www、LTP0 在 passport，两个都要读）。
  final List<String> cookieUrls;
  final String hint;
}

/// 顺序照 Focus Live 三方认证页：哔哩哔哩/虎牙/抖音/快手/斗鱼。
const _liveAuthConfigs = <_LiveAuthConfig>[
  _LiveAuthConfig(
    platform: LivePlatform.bilibili,
    name: '哔哩哔哩',
    loginUrl: 'https://passport.bilibili.com/login',
    cookieUrls: [
      'https://www.bilibili.com/',
      'https://live.bilibili.com/',
      'https://passport.bilibili.com/',
    ],
    hint: '在哔哩哔哩官方页面扫码或输入账号登录，完成后点右上角「完成」。',
  ),
  _LiveAuthConfig(
    platform: LivePlatform.huya,
    name: '虎牙',
    loginUrl: 'https://www.huya.com/',
    cookieUrls: [
      'https://www.huya.com/',
      'https://m.huya.com/',
      'https://udblgn.huya.com/',
    ],
    hint: '打开虎牙官网后点右上角「登录」，用短信或二维码登录，完成后点右上角「完成」。',
  ),
  _LiveAuthConfig(
    platform: LivePlatform.douyin,
    name: '抖音',
    loginUrl: 'https://www.douyin.com/',
    cookieUrls: ['https://www.douyin.com/', 'https://live.douyin.com/'],
    hint: '打开抖音网页版后点「登录」，扫码或验证码登录，完成后点右上角「完成」。',
  ),
  _LiveAuthConfig(
    platform: LivePlatform.kuaishou,
    name: '快手',
    loginUrl: 'https://live.kuaishou.com/',
    cookieUrls: ['https://live.kuaishou.com/', 'https://www.kuaishou.com/'],
    hint: '打开快手直播网页后点「登录」，扫码或验证码登录，完成后点右上角「完成」。',
  ),
  _LiveAuthConfig(
    platform: LivePlatform.douyu,
    name: '斗鱼',
    loginUrl: 'https://www.douyu.com/',
    cookieUrls: ['https://www.douyu.com/', 'https://passport.douyu.com/'],
    hint: '打开斗鱼官网后点右上角「登录」，完成后点右上角「完成」。',
  ),
];

class LiveMinePage extends StatelessWidget {
  const LiveMinePage({super.key, required this.store, required this.sites});

  final LiveStore store;
  final Map<LivePlatform, LiveSite> sites;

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
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final loggedIn = _liveAuthConfigs
            .where((c) => store.isLoggedIn(c.platform))
            .toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 110),
          children: [
            GlassCard(
              child: ListTile(
                leading: const Icon(Icons.verified_user_outlined),
                title: Text(zh('三方认证')),
                subtitle: Text(
                  loggedIn.isEmpty
                      ? zh('未登录任何平台，登录后解锁原画/高清档')
                      : zh(
                          '已登录 ${loggedIn.map((c) => c.name).join('、')}'
                          '（${loggedIn.length}/${_liveAuthConfigs.length}）',
                        ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => _LiveAuthPage(store: store),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            GlassCard(
              child: ListTile(
                leading: const Icon(Icons.delete_sweep_outlined),
                title: Text(zh('清空观看历史')),
                subtitle: Text(zh('只清历史，不影响关注与登录状态')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: store.history.isEmpty
                    ? null
                    : () => _clearHistory(context),
              ),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(
                zh('外观与主题'),
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            GlassCard(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.palette_outlined),
                    title: Text(zh('主题定制')),
                    subtitle: Text(zh('自定义应用皮肤、夜间模式与主色调')),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LiveThemePage(store: store),
                      ),
                    ),
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.image_outlined),
                    title: Text(zh('背景设置')),
                    subtitle: Text(zh('图片/视频壁纸与模糊强度')),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LiveBackgroundPage(store: store),
                      ),
                    ),
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.text_fields),
                    title: Text(zh('字体与字号')),
                    subtitle: Text(zh('全局字体样式与文字大小')),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LiveFontPage(store: store),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 三方认证页：五平台列表 + 未登录/已登录状态，点平台选登录方式。
class _LiveAuthPage extends StatelessWidget {
  const _LiveAuthPage({required this.store});

  final LiveStore store;

  Future<void> _onPlatformTap(
    BuildContext context,
    _LiveAuthConfig config,
  ) async {
    final loggedIn = store.isLoggedIn(config.platform);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text(
                  zh('选择登录方式'),
                  style: Theme.of(sheetContext).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  zh(
                    loggedIn
                        ? '${config.name}已登录，可重新登录刷新状态'
                        : '${config.name}未登录，游客可看大部分房间',
                  ),
                  style: Theme.of(sheetContext).textTheme.bodySmall?.copyWith(
                    color: Theme.of(
                      sheetContext,
                    ).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (config.platform == LivePlatform.huya) ...[
                // 虎牙照 Focus Live 先分短信/二维码；两者都进虎牙
                // 官方网页登录（页面内对应入口），完成后回读 cookie，
                // 不做自研短信接口，避免死按钮。
                ListTile(
                  leading: const Icon(Icons.sms_outlined),
                  title: Text(zh('短信登录')),
                  subtitle: Text(zh('在虎牙官方网页用短信验证码登录')),
                  onTap: () => Navigator.of(sheetContext).pop('sms'),
                ),
                ListTile(
                  leading: const Icon(Icons.qr_code_2_rounded),
                  title: Text(zh('二维码登录')),
                  subtitle: Text(zh('在虎牙官方网页扫码登录')),
                  onTap: () => Navigator.of(sheetContext).pop('qr'),
                ),
              ] else
                ListTile(
                  leading: const Icon(Icons.public_rounded),
                  title: Text(zh('网页登录')),
                  subtitle: Text(
                    zh('打开${config.name}官方登录页，登录后自动获取 Cookie'),
                  ),
                  onTap: () => Navigator.of(sheetContext).pop('web'),
                ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(zh('手动输入')),
                subtitle: Text(zh('设置 Cookie（粘贴 k=v; k2=v2）')),
                onTap: () => Navigator.of(sheetContext).pop('manual'),
              ),
              if (loggedIn)
                ListTile(
                  leading: Icon(
                    Icons.logout_rounded,
                    color: Theme.of(sheetContext).colorScheme.error,
                  ),
                  title: Text(
                    zh('退出登录'),
                    style: TextStyle(
                      color: Theme.of(sheetContext).colorScheme.error,
                    ),
                  ),
                  subtitle: Text(zh('清除本机保存的 Cookie')),
                  onTap: () => Navigator.of(sheetContext).pop('logout'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'web':
        await _webLogin(context, config, config.hint);
      case 'sms':
        await _webLogin(
          context,
          config,
          '打开虎牙官网后点右上角「登录」，选择短信验证码登录，完成后点右上角「完成」。',
        );
      case 'qr':
        await _webLogin(
          context,
          config,
          '打开虎牙官网后点右上角「登录」，选择二维码扫码登录，完成后点右上角「完成」。',
        );
      case 'manual':
        await _editCookie(context, config);
      case 'logout':
        await _logout(context, config);
    }
  }

  Future<void> _webLogin(
    BuildContext context,
    _LiveAuthConfig config,
    String hint,
  ) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) =>
            _LiveWebLoginPage(store: store, config: config, hint: hint),
      ),
    );
    if (ok == true && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh('${config.name}已登录'))));
    }
  }

  Future<void> _editCookie(
    BuildContext context,
    _LiveAuthConfig config,
  ) async {
    final platform = config.platform;
    final current = store
        .cookiesFor(platform)
        .entries
        .map((e) => '${e.key}=${e.value}')
        .join('; ');
    final controller = TextEditingController(text: current);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('手动输入 · ${config.name} Cookie')),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Text(
                zh(
                  '在浏览器登录${config.name}后，从开发者工具复制完整 Cookie '
                  '（k=v; k2=v2 格式）粘贴到这里。保存后立即生效，'
                  '只存本机 live 目录。',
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
          SnackBar(
            content: Text(
              zh(
                store.isLoggedIn(platform)
                    ? '${config.name} Cookie 已保存，已检测到登录状态'
                    : '${config.name} Cookie 已保存，但未检测到登录状态',
              ),
            ),
          ),
        );
      }
    }
    controller.dispose();
  }

  Future<void> _logout(BuildContext context, _LiveAuthConfig config) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh('退出${config.name}登录？')),
        content: Text(zh('将清除本机保存的 Cookie 与网页登录状态，该平台回到游客档位。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(zh('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(zh('退出登录')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await store.clearCookies(config.platform);
    // 连 WebView 里的登录态一起清，下次网页登录不会自动带上旧账号。
    for (final url in config.cookieUrls) {
      try {
        await CookieManager.instance().deleteCookies(url: WebUri(url));
      } catch (_) {}
    }
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(zh('${config.name}已退出登录'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(zh('三方认证'))),
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              for (final config in _liveAuthConfigs) ...[
                GlassCard(
                  child: ListTile(
                    leading: CircleAvatar(
                      radius: 20,
                      backgroundColor: livePlatformColor(config.platform),
                      child: Text(
                        config.name[0],
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    title: Text(zh(config.name)),
                    subtitle: Text(
                      zh(_statusText(config)),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        _statusPill(context, config),
                        const Icon(Icons.chevron_right_rounded),
                      ],
                    ),
                    onTap: () => _onPlatformTap(context, config),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              const SizedBox(height: 2),
              Text(
                zh(
                  '游客可看大部分房间，登录主要解锁原画/高清档。'
                  '登录 Cookie 只保存在本机 live 目录，不会上传；'
                  '退出登录会同时清除网页登录状态。',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  String _statusText(_LiveAuthConfig config) {
    final count = store.cookiesFor(config.platform).length;
    if (store.isLoggedIn(config.platform)) return '已登录 · 已保存 $count 项 Cookie';
    if (count > 0) return '未登录 · 已保存 $count 项 Cookie';
    return '未登录（游客档位）';
  }

  Widget _statusPill(BuildContext context, _LiveAuthConfig config) {
    final loggedIn = store.isLoggedIn(config.platform);
    final scheme = Theme.of(context).colorScheme;
    final color = loggedIn ? Colors.green : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        zh(loggedIn ? '已登录' : '未登录'),
        style: TextStyle(
          fontSize: 12,
          height: 1.2,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// 网页登录：WebView 打开平台官方登录页，顶部标题 + 「完成」，
/// 完成后回读各域名 cookie 存入 live_store 对应平台（只存本机）。
class _LiveWebLoginPage extends StatefulWidget {
  const _LiveWebLoginPage({
    required this.store,
    required this.config,
    required this.hint,
  });

  final LiveStore store;
  final _LiveAuthConfig config;
  final String hint;

  @override
  State<_LiveWebLoginPage> createState() => _LiveWebLoginPageState();
}

class _LiveWebLoginPageState extends State<_LiveWebLoginPage> {
  InAppWebViewController? _controller;
  Timer? _poll;
  var _progress = 0.0;
  var _busy = false;
  var _detected = false;
  DateTime? _lastBlockedAt;

  @override
  void initState() {
    super.initState();
    // 轮询检测登录标志 cookie，检测到只提示点「完成」保存，
    // 不自动关页，避免登录流程中途被打断。
    _poll = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _checkDetected(),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<Map<String, String>> _collectCookies() async {
    final urls = <String>{...widget.config.cookieUrls};
    try {
      final current = await _controller?.getUrl();
      if (current != null && current.scheme.startsWith('http')) {
        urls.add(current.toString());
      }
    } catch (_) {}
    final result = <String, String>{};
    for (final url in urls) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(url),
        );
        for (final cookie in cookies) {
          final name = cookie.name.trim();
          final value = '${cookie.value}';
          if (name.isNotEmpty && value.isNotEmpty) result[name] = value;
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> _checkDetected() async {
    if (_detected || _busy || _controller == null) return;
    final cookies = await _collectCookies();
    if (!mounted || _detected) return;
    if (LiveStore.hasLoginCookie(widget.config.platform, cookies)) {
      setState(() => _detected = true);
    }
  }

  Future<void> _finish() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final cookies = await _collectCookies();
      if (!mounted) return;
      if (cookies.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(zh('未读取到 Cookie，请先在页面内完成登录'))),
        );
        return;
      }
      if (!LiveStore.hasLoginCookie(widget.config.platform, cookies)) {
        final saveAnyway = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(zh('未检测到登录状态')),
            content: Text(
              zh(
                '可能还没登录完成。继续登录，或仍然保存当前 '
                '${cookies.length} 项 Cookie（可能只是游客状态）。',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(zh('继续登录')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(zh('仍然保存')),
              ),
            ],
          ),
        );
        if (saveAnyway != true || !mounted) return;
      }
      await widget.store.mergeCookies(widget.config.platform, cookies);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(zh('保存登录状态失败：$e'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onBack() async {
    final controller = _controller;
    if (controller != null && await controller.canGoBack()) {
      await controller.goBack();
    } else if (mounted) {
      Navigator.of(context).pop(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: zh('关闭'),
            icon: const Icon(Icons.close_rounded),
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          ),
          title: Text(zh('${widget.config.name}登录')),
          actions: [
            IconButton(
              tooltip: zh('刷新'),
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _busy ? null : () => _controller?.reload(),
            ),
            TextButton(
              onPressed: _busy ? null : _finish,
              child: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      zh('完成'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              if (_progress < 1)
                LinearProgressIndicator(value: _progress, minHeight: 2),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                color: (_detected ? Colors.green : scheme.primary)
                    .withValues(alpha: 0.1),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(
                      _detected
                          ? Icons.check_circle_rounded
                          : Icons.info_outline_rounded,
                      size: 18,
                      color: _detected ? Colors.green : scheme.primary,
                    ),
                    Expanded(
                      child: Text(
                        zh(
                          _detected
                              ? '已检测到登录状态，点右上角「完成」保存（只存本机）'
                              : widget.hint,
                        ),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(height: 1.4),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: InAppWebView(
                  initialUrlRequest: URLRequest(
                    url: WebUri(widget.config.loginUrl),
                  ),
                  initialSettings: InAppWebViewSettings(
                    // 桌面 UA 才能拿到网页版登录（含短信/扫码入口），
                    // 移动 UA 多被导去下载 App 或 H5 页，不下发网页 cookie。
                    userAgent:
                        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                        'AppleWebKit/537.36 (KHTML, like Gecko) '
                        'Chrome/131.0.0.0 Safari/537.36',
                    javaScriptEnabled: true,
                    domStorageEnabled: true,
                    thirdPartyCookiesEnabled: true,
                    supportZoom: true,
                    useWideViewPort: true,
                    loadWithOverviewMode: true,
                    useShouldOverrideUrlLoading: true,
                  ),
                  onWebViewCreated: (controller) => _controller = controller,
                  onProgressChanged: (_, progress) {
                    if (mounted) {
                      setState(() => _progress = progress / 100);
                    }
                  },
                  onLoadStop: (_, _) => _checkDetected(),
                  shouldOverrideUrlLoading: (_, action) async {
                    final schemeName = action.request.url?.scheme ?? '';
                    if (schemeName == 'http' ||
                        schemeName == 'https' ||
                        schemeName == 'about' ||
                        schemeName == 'data' ||
                        schemeName == 'blob') {
                      return NavigationActionPolicy.ALLOW;
                    }
                    // 拦截 intent:// 等跳 App 的深链，留在网页内登录。
                    final now = DateTime.now();
                    if (mounted &&
                        (_lastBlockedAt == null ||
                            now.difference(_lastBlockedAt!) >
                                const Duration(seconds: 3))) {
                      _lastBlockedAt = now;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(zh('已阻止跳转到外部应用，请在网页内完成登录')),
                        ),
                      );
                    }
                    return NavigationActionPolicy.CANCEL;
                  },
                  onCreateWindow: (controller, action) async {
                    final request = action.request;
                    if (request.url != null) {
                      await controller.loadUrl(urlRequest: request);
                    }
                    return true;
                  },
                  onReceivedError: (_, request, error) {
                    if (request.isForMainFrame != true || !mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(zh('页面加载失败：${error.description}')),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
