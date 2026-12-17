import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../drama_feed.dart';
import '../../models.dart';
import '../../zh_script.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'drama_tile.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';
import 'skeleton.dart';

(int, double, double) _gridLayout(
  BuildContext context,
  double width, {
  bool landscape = false,
}) => switch (AppScope.formFactorOf(context)) {
  FormFactor.phone => (landscape ? 2 : 3, 10.0, 18.0),
  FormFactor.television => (
    ((width + 18) / (landscape ? 188 : 124)).floor().clamp(3, 8),
    18.0,
    20.0,
  ),
  FormFactor.window => (
    math.max(2, ((width + 16) / (landscape ? 268 : 168)).floor()),
    16.0,
    20.0,
  ),
  FormFactor.pad => (
    (width / (landscape ? 272 : 170)).floor().clamp(
      landscape ? 3 : 4,
      landscape ? 7 : 9,
    ),
    16.0,
    18.0,
  ),
};

double dramaTileWidth(
  BuildContext context,
  double width, {
  String coverAspect = 'portrait',
}) {
  final (columns, spacing, _) = _gridLayout(
    context,
    width,
    landscape: coverAspect == 'landscape',
  );
  return (width - (columns - 1) * spacing) / columns;
}

SliverGridDelegate dramaGridDelegate(
  BuildContext context,
  double width, {
  String coverAspect = 'portrait',
}) {
  final (columns, spacing, runSpacing) = _gridLayout(
    context,
    width,
    landscape: coverAspect == 'landscape',
  );
  final tile = dramaTileWidth(context, width, coverAspect: coverAspect);
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(
      context,
      tile,
      coverAspect: coverAspect,
    ),
  );
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatelessWidget {
  const DramaSliverGrid({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.subtitleOf,
    this.autofocus = false,
    this.entered,
    this.showScore = false,
    this.exploreBlur = false,
    this.coverAspect = 'portrait',
    this.displayMode = 'grid',
  });
  final bool exploreBlur;
  final String coverAspect;

  /// 目錄顯示方式：'grid' 卡片網格（預設）／'list' 一行一行。
  /// 列表用 DramaListRow，同一份數據（封面、標題、副標題、排名／評分）。
  final String displayMode;
  final double width;
  final List<Drama> items;

  /// 撳卡回調，帶埋卡片自己嘅 [BuildContext]：呼叫方要開
  /// 錨定面板（如跨源選源）時用卡片做錨點，唔好用成頁
  /// context——成頁 RenderBox 會令面板定位到畫面外變隱形。
  final void Function(BuildContext context, Drama drama) onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;

  /// Overrides the tile subtitle (defaults to the drama's category).
  /// Cross-source search uses it to show the source name and how many
  /// other sources carry the same title.
  final String? Function(Drama drama)? subtitleOf;
  final bool autofocus;
  final Set<Object>? entered;
  final bool showScore;

  @override
  Widget build(BuildContext context) {
    final (columns, _, _) = _gridLayout(
      context,
      width,
      landscape: coverAspect == 'landscape',
    );
    // 防禦：來源數據若有重複 id，ValueKey(drama.id) 會撞 key
    // 令成頁拋例外灰屏；入格前先按 id 去重（保留首個）。
    final seen = <String>{};
    final unique = [
      for (final drama in items)
        if (seen.add(drama.id)) drama,
    ];
    final list = displayMode == 'list';
    Widget itemBuilder(BuildContext context, int index) {
      final drama = unique[index];
      final tile = RepaintBoundary(
        child: Focus(
          key: ValueKey(drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              wrapGridRow(index, list ? 1 : columns, unique.length, event),
          child: list
              ? DramaListRow(
                  drama: drama,
                  rank: rankOf?.call(drama),
                  subtitle: subtitleOf?.call(drama),
                  autofocus: autofocus && index == 0,
                  showScore: showScore,
                  exploreBlur: exploreBlur,
                  onTap: () => onOpen(context, drama),
                  onMore: onMore == null ? null : () => onMore!(drama),
                )
              : DramaTile(
                  drama: drama,
                  coverAspect: coverAspect,
                  rank: rankOf?.call(drama),
                  subtitle: subtitleOf?.call(drama),
                  autofocus: autofocus && index == 0,
                  showScore: showScore,
                  exploreBlur: exploreBlur,
                  onTap: () => onOpen(context, drama),
                  onMore: onMore == null ? null : () => onMore!(drama),
                ),
        ),
      );
      final played = entered;
      if (played == null) return tile;
      return EnterOnce(
        key: ValueKey(drama.id),
        id: drama.id,
        played: played,
        index: index,
        child: tile,
      );
    }

    if (list) {
      return SliverList.builder(
        itemCount: unique.length,
        itemBuilder: (context, index) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [itemBuilder(context, index), const Divider(height: 1)],
        ),
      );
    }
    return SliverGrid.builder(
      gridDelegate: dramaGridDelegate(context, width, coverAspect: coverAspect),
      itemCount: unique.length,
      itemBuilder: itemBuilder,
    );
  }
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({super.key, required this.feed, required this.child});
  final DramaFeed feed;
  final Widget child;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed == widget.feed) return;
    oldWidget.feed.removeListener(_feedChanged);
    widget.feed.addListener(_feedChanged);
  }

  @override
  void dispose() {
    widget.feed.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    if (!widget.feed.canLoadMore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions) {
        _check(position, 0, scrollable);
      }
    });
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    final feed = widget.feed;
    if (metrics.extentAfter < 600 && feed.canLoadMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) => feed.loadMore());
    } else if (metrics.extentAfter < 1800 && feed.canLoadMore) {
      // 離底仲有約一屏半：預取下一頁，唔等碌到 600 先開始。
      WidgetsBinding.instance.addPostFrameCallback((_) => feed.prefetchMore());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed});
  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SizedBox(
      height: 72,
      child: FadeSwitcher(
        duration: Motion.short,
        child: KeyedSubtree(
          key: ValueKey(
            feed.loadingMore
                ? 0
                : feed.error.isNotEmpty
                ? 1
                : feed.hasMore
                ? 2
                : 3,
          ),
          child: Center(
            child: feed.loadingMore
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : feed.error.isNotEmpty
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          feed.error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FocusRing(
                        radius: 999,
                        child: TextButton(
                          onPressed: feed.hasMore
                              ? feed.loadMore
                              : () => feed.reload(force: true),
                          child: Text(zh('重试')),
                        ),
                      ),
                    ],
                  )
                : feed.hasMore
                ? null
                : Text(zh('已经到底了'), style: caption),
          ),
        ),
      ),
    );
  }
}

/// 海報網格骨架屏：跟真實網格同佈局嘅佔位卡，加流動高光。
class DramaGridSkeleton extends StatelessWidget {
  const DramaGridSkeleton({
    super.key,
    required this.padding,
    this.coverAspect = 'portrait',
  });
  final EdgeInsets padding;
  final String coverAspect;

  @override
  Widget build(BuildContext context) => Semantics(
    label: zh('正在加载'),
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth - padding.horizontal;
          final (columns, _, runSpacing) = _gridLayout(
            context,
            width,
            landscape: coverAspect == 'landscape',
          );
          final extent = DramaTile.extentFor(
            context,
            dramaTileWidth(context, width, coverAspect: coverAspect),
            coverAspect: coverAspect,
          );
          final rows = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - padding.vertical) /
                        (extent + runSpacing))
                    .ceil()
                    .clamp(1, 12)
              : 4;
          return Shimmer(
            child: GridView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              gridDelegate: dramaGridDelegate(
                context,
                width,
                coverAspect: coverAspect,
              ),
              itemCount: rows * columns,
              itemBuilder: (context, _) =>
                  _SkeletonTile(coverAspect: coverAspect),
            ),
          );
        },
      ),
    ),
  );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile({this.coverAspect = 'portrait'});
  final String coverAspect;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(DramaTile.titleStyle(context).fontSize!) * 1.28;
    final subtitle =
        scaler.scale(DramaTile.subtitleStyle(context).fontSize!) * 1.28;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: coverCardAspectRatio(coverAspect),
          // 跟 DramaTile 封面圓角一致。
          child: const SkeletonBox(radius: 14),
        ),
        const SizedBox(height: 7),
        SkeletonLine(height: title, widthFactor: .9),
        SkeletonLine(height: title, widthFactor: .6),
        const SizedBox(height: 3),
        SkeletonLine(height: subtitle, widthFactor: .4),
      ],
    );
  }
}
