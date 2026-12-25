import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models.dart';
import '../../zh_script.dart';
import '../widgets/cover_image.dart';

/// Arcane 风格深色 UI（照 hao 2026-12-25 截图：首页横向行 /
/// 分类胶囊+三列网格 / 详情全屏海报）。
///
/// 作用范围：只给仓鼠影视 / 动漫 / 短剧用——发现页按 scopeKey
/// 判定（无 scopeKey=影视，'anime'/'shortdrama'，漫画 'comic'
/// 与影视库 'maccms' 不进），详情页按 !comic && !novel 判定，
/// 底部导航只在 AppShell（这三个子软件共用）里开启。其他子
/// 软件（漫画/音乐/小说/直播/电台/电视）不引用本文件。
///
/// 用法：页面根部 ArcaneTheme.wrap(context, child)，只换
/// Theme 不动数据/导航逻辑；用户在设置里选的浅色/深色在这
/// 三个子软件的发现/详情页被本深色覆盖（截图即深色），
/// 追剧/我的页仍跟随全局主题。
abstract final class ArcaneTheme {
  static const background = Color(0xFF12131A);
  static const surface = Color(0xFF1B1C24);
  static const capsule = Color(0xFF2A2B34);
  static const capsuleSelected = Color(0xFFF4F4F6);
  static const textPrimary = Color(0xFFF5F5F7);
  static const textSecondary = Color(0xFFA7A9B4);
  static const accent = Color(0xFFE3B34E);
  static const playBackground = Color(0xFFDCE9F7);
  static const playForeground = Color(0xFF101116);

  static ThemeData themeOf(BuildContext context) {
    final base = Theme.of(context);
    const scheme = ColorScheme.dark(
      primary: playBackground,
      onPrimary: playForeground,
      primaryContainer: capsule,
      onPrimaryContainer: textPrimary,
      secondary: accent,
      onSecondary: playForeground,
      secondaryContainer: capsule,
      onSecondaryContainer: textPrimary,
      tertiary: accent,
      onTertiary: playForeground,
      surface: background,
      onSurface: textPrimary,
      onSurfaceVariant: textSecondary,
      surfaceDim: Color(0xFF0D0E13),
      surfaceBright: capsule,
      surfaceContainerLowest: Color(0xFF0D0E13),
      surfaceContainerLow: surface,
      surfaceContainer: Color(0xFF20212B),
      surfaceContainerHigh: capsule,
      surfaceContainerHighest: Color(0xFF34353F),
      outline: Color(0xFF4A4B57),
      outlineVariant: Color(0xFF2E2F3A),
    );
    return base.copyWith(
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      dividerColor: scheme.outlineVariant,
      iconTheme: const IconThemeData(color: textPrimary),
      textTheme: base.textTheme.apply(
        bodyColor: textPrimary,
        displayColor: textPrimary,
      ),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: background,
        foregroundColor: textPrimary,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: playBackground,
          foregroundColor: playForeground,
          shape: const StadiumBorder(),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: textPrimary),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: accent,
      ),
    );
  }

  static Widget wrap(BuildContext context, Widget child) =>
      Theme(data: themeOf(context), child: child);
}

/// 截图式海报卡：圆角海报 + 左下备注角标（更新至 N 集/正片/
/// HD 中字这类，取 remark > badge > 共 N 集）+ 右下评分
/// （源给了 score 才有，没有就不编）+ 下方片名居中一行。
class ArcanePosterCard extends StatelessWidget {
  const ArcanePosterCard({
    super.key,
    required this.drama,
    required this.onTap,
    this.onMore,
    this.coverAspect = 'portrait',
    this.exploreBlur = false,
  });
  final Drama drama;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final String coverAspect;
  final bool exploreBlur;

  static double aspectRatio(String coverAspect) =>
      coverAspect == 'landscape' ? 16 / 9 : 2 / 3;

  /// 卡高：海报 + 8 间距 + 片名一行（15 号字，含放大上限留白）。
  static double extentFor(
    BuildContext context,
    double width, {
    String coverAspect = 'portrait',
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(15) * 1.35;
    return (width / aspectRatio(coverAspect) + 8 + title).ceilToDouble();
  }

  String get _remark {
    if (drama.remark.isNotEmpty) return drama.remark;
    if (drama.badge.isNotEmpty) return drama.badge;
    if (drama.episodes > 0) return '共 ${drama.episodes} ${drama.episodeUnit}';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final remark = _remark;
    return Semantics(
      button: true,
      label: zhContent(drama.title),
      child: InkWell(
        onTap: onTap,
        onLongPress: onMore,
        onSecondaryTap: onMore,
        borderRadius: BorderRadius.circular(14),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        splashFactory: NoSplash.splashFactory,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: aspectRatio(coverAspect),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DramaCover(
                    drama: drama,
                    radius: 14,
                    details: false,
                    exploreBlur: exploreBlur,
                  ),
                  const IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.all(Radius.circular(14)),
                        gradient: LinearGradient(
                          begin: Alignment.center,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xB3000000)],
                        ),
                      ),
                    ),
                  ),
                  if (drama.badges.isNotEmpty)
                    Positioned(
                      left: 8,
                      top: 8,
                      child: VersionBadges(badges: drama.badges),
                    )
                  else if (drama.vip)
                    const Positioned(left: 8, top: 8, child: VipBadge()),
                  if (remark.isNotEmpty)
                    Positioned(
                      left: 9,
                      right: drama.score.isEmpty ? 9 : 44,
                      bottom: 8,
                      child: Text(
                        zhContent(remark),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          height: 1.2,
                        ),
                      ),
                    ),
                  if (drama.score.isNotEmpty)
                    Positioned(
                      right: 9,
                      bottom: 8,
                      child: Text(
                        drama.score,
                        style: const TextStyle(
                          color: Color(0xFFFFC542),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              zhContent(drama.title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: ArcaneTheme.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 首页分区大标题行：左大标题，右 > 进分类页（截图样式）。
class ArcaneSectionHeader extends StatelessWidget {
  const ArcaneSectionHeader({
    super.key,
    required this.title,
    required this.onMore,
  });
  final String title;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onMore,
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    splashFactory: NoSplash.splashFactory,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 10, 14),
      child: Row(
        children: [
          Expanded(
            child: Text(
              zhContent(title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: ArcaneTheme.textPrimary,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                height: 1.2,
              ),
            ),
          ),
          const Icon(
            Icons.chevron_right_rounded,
            size: 30,
            color: ArcaneTheme.textSecondary,
          ),
        ],
      ),
    ),
  );
}

/// 分类页顶部胶囊行：选中白底黑字，未选深灰底白字，横向滚动
/// 并把选中项滚到可见处（截图样式）。
class ArcaneCapsuleTabs extends StatefulWidget {
  const ArcaneCapsuleTabs({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onSelected,
  });
  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<ArcaneCapsuleTabs> createState() => _ArcaneCapsuleTabsState();
}

class _ArcaneCapsuleTabsState extends State<ArcaneCapsuleTabs> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};

  @override
  void didUpdateWidget(covariant ArcaneCapsuleTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    final context = _keys[widget.selectedIndex]?.currentContext;
    if (context == null || !mounted) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: ListView.separated(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: widget.labels.length,
      separatorBuilder: (_, _) => const SizedBox(width: 10),
      itemBuilder: (context, index) {
        final selected = index == widget.selectedIndex;
        return Center(
          child: Material(
            key: _keys.putIfAbsent(index, GlobalKey.new),
            color: selected
                ? ArcaneTheme.capsuleSelected
                : ArcaneTheme.capsule,
            borderRadius: BorderRadius.circular(999),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => widget.onSelected(index),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 11,
                ),
                child: Text(
                  zhContent(widget.labels[index]),
                  maxLines: 1,
                  style: TextStyle(
                    color: selected
                        ? ArcaneTheme.playForeground
                        : ArcaneTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// 分类页三列海报网格（截图样式），数据去重与长按追剧跟
/// DramaSliverGrid 一致。
class ArcaneSliverGrid extends StatelessWidget {
  const ArcaneSliverGrid({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.coverAspect = 'portrait',
  });
  final double width;
  final List<Drama> items;
  final void Function(BuildContext context, Drama drama) onOpen;
  final ValueChanged<Drama>? onMore;
  final String coverAspect;

  @override
  Widget build(BuildContext context) {
    final seen = <String>{};
    final unique = [
      for (final drama in items)
        if (seen.add(drama.id)) drama,
    ];
    const columns = 3;
    const spacing = 12.0;
    final tileWidth = (width - (columns - 1) * spacing) / columns;
    return SliverGrid.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: spacing,
        mainAxisSpacing: 20,
        mainAxisExtent: ArcanePosterCard.extentFor(
          context,
          tileWidth,
          coverAspect: coverAspect,
        ),
      ),
      itemCount: unique.length,
      itemBuilder: (context, index) {
        final drama = unique[index];
        return RepaintBoundary(
          key: ValueKey(drama.id),
          child: ArcanePosterCard(
            drama: drama,
            coverAspect: coverAspect,
            exploreBlur: true,
            onTap: () => onOpen(context, drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
      },
    );
  }
}
