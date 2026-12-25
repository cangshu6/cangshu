import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// B 真 Liquid Glass 風底部 tab（自製 BackdropFilter，唔用 package：
/// liquidum 只支援 iOS/Android＋要 Impeller，veneer／
/// uikit_liquid_glass 係 iOS 原生 platform view，四平台 build
/// 唔穩）。全透明透底玻璃條、選中白玻璃膠囊滑動、圖示變色；
/// 新版霓虹主題膠囊帶青粉光暈邊，原版白玻璃。收納開關令 tab
/// 數量變少時等寬自適應；角標跟圖示走。
class FloatingTabBar extends StatelessWidget {
  const FloatingTabBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
    this.onReorder,
    this.neon = false,
    this.arcane = false,
  });

  final List<FloatingTabItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// 長按拖拉排序（fix25）：oldIndex 拖去 newIndex。
  final void Function(int oldIndex, int newIndex)? onReorder;
  final bool neon;

  /// Arcane 深色毛玻璃（影视/动漫/短剧，照截图）：深色半透明
  /// 悬浮胶囊、图标+文字常显、选中白玻璃胶囊。AppShell 只
  /// 服务这三个子软件，由它开启；其他地方默认关。
  final bool arcane;

  static const double height = 66;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = arcane || theme.brightness == Brightness.dark;
    return RepaintBoundary(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: arcane
                      ? [
                          const Color(0xFF2A2B34).withValues(alpha: 0.72),
                          const Color(0xFF17181F).withValues(alpha: 0.62),
                          const Color(0xFF23242E).withValues(alpha: 0.68),
                        ]
                      : [
                          Colors.white.withValues(alpha: dark ? 0.14 : 0.42),
                          Colors.white.withValues(alpha: dark ? 0.05 : 0.18),
                          Colors.white.withValues(alpha: dark ? 0.10 : 0.30),
                        ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: dark ? 0.28 : 0.65),
                  width: 0.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? 0.35 : 0.12),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final count = items.length;
                      final tabWidth = constraints.maxWidth / count;
                      return Stack(
                        children: [
                          // 選中白玻璃膠囊：滑動到選中 tab。
                          AnimatedPositioned(
                            duration: const Duration(milliseconds: 420),
                            curve: Curves.easeOutBack,
                            left: tabWidth * selectedIndex,
                            top: 0,
                            width: tabWidth,
                            height: 56,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Colors.white.withValues(
                                        alpha: dark ? 0.34 : 0.92,
                                      ),
                                      Colors.white.withValues(
                                        alpha: dark ? 0.18 : 0.68,
                                      ),
                                    ],
                                  ),
                                  border: Border.all(
                                    color: neon
                                        ? const Color(
                                            0xFF22D3EE,
                                          ).withValues(alpha: 0.55)
                                        : Colors.white.withValues(
                                            alpha: dark ? 0.45 : 0.9,
                                          ),
                                    width: 0.9,
                                  ),
                                  boxShadow: neon
                                      ? [
                                          BoxShadow(
                                            color: const Color(
                                              0xFF22D3EE,
                                            ).withValues(alpha: 0.35),
                                            blurRadius: 16,
                                            offset: const Offset(-4, 2),
                                          ),
                                          BoxShadow(
                                            color: const Color(
                                              0xFFEC4899,
                                            ).withValues(alpha: 0.35),
                                            blurRadius: 16,
                                            offset: const Offset(4, 2),
                                          ),
                                        ]
                                      : [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: dark ? 0.25 : 0.08,
                                            ),
                                            blurRadius: 12,
                                            offset: const Offset(0, 3),
                                          ),
                                        ],
                                ),
                              ),
                            ),
                          ),
                          Row(
                            children: [
                              for (var i = 0; i < count; i++)
                                Expanded(
                                  child: onReorder == null
                                      ? _FloatingTab(
                                          item: items[i],
                                          selected: i == selectedIndex,
                                          neon: neon,
                                          arcane: arcane,
                                          onTap: () => onSelected(i),
                                        )
                                      : DragTarget<int>(
                                          onAcceptWithDetails: (details) {
                                            if (details.data != i) {
                                              onReorder!(details.data, i);
                                            }
                                          },
                                          builder: (context, candidates, _) =>
                                              LongPressDraggable<int>(
                                                data: i,
                                                axis: Axis.horizontal,
                                                feedback: Material(
                                                  type: MaterialType
                                                      .transparency,
                                                  child: SizedBox(
                                                    width: tabWidth,
                                                    child: _FloatingTab(
                                                      item: items[i],
                                                      selected:
                                                          i == selectedIndex,
                                                      neon: neon,
                                                      arcane: arcane,
                                                      onTap: () {},
                                                    ),
                                                  ),
                                                ),
                                                childWhenDragging: Opacity(
                                                  opacity: 0.35,
                                                  child: _FloatingTab(
                                                    item: items[i],
                                                    selected:
                                                        i == selectedIndex,
                                                    neon: neon,
                                                    arcane: arcane,
                                                    onTap: () =>
                                                        onSelected(i),
                                                  ),
                                                ),
                                                child: _FloatingTab(
                                                  item: items[i],
                                                  selected:
                                                      i == selectedIndex,
                                                  neon: neon,
                                                  arcane: arcane,
                                                  onTap: () => onSelected(i),
                                                ),
                                              ),
                                        ),
                                ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FloatingTabItem {
  const FloatingTabItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.tabKey,
  });

  final Widget icon;
  final Widget selectedIcon;
  final String label;
  final Key? tabKey;
}

class _FloatingTab extends StatelessWidget {
  const _FloatingTab({
    required this.item,
    required this.selected,
    required this.neon,
    required this.onTap,
    this.arcane = false,
  });

  final FloatingTabItem item;
  final bool selected;
  final bool neon;
  final bool arcane;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    // 圖示透明變色：未選半透明、選中實色（霓虹青、原版主色）。
    final foreground = arcane
        ? (selected ? Colors.white : Colors.white.withValues(alpha: 0.62))
        : selected
        ? (neon
              ? (dark ? const Color(0xFF67E8F9) : const Color(0xFF0891B2))
              : scheme.primary)
        : scheme.onSurface.withValues(alpha: 0.55);
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      child: InkWell(
        key: item.tabKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        splashColor: Colors.white.withValues(alpha: 0.10),
        highlightColor: Colors.white.withValues(alpha: 0.06),
        child: SizedBox(
          height: 56,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedScale(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutBack,
                scale: selected ? 1.12 : 1.0,
                child: IconTheme(
                  data: IconThemeData(color: foreground, size: arcane ? 24 : 22),
                  child: selected ? item.selectedIcon : item.icon,
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutBack,
                child: selected || arcane
                    ? Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: arcane ? 11.5 : 10.5,
                            height: 1.1,
                            fontWeight: FontWeight.w700,
                            color: foreground,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
