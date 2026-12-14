import 'package:flutter/material.dart';

import '../widgets/glass.dart';

/// Infuse／VidHub 風浮動膠囊底部欄：選中膠囊展開出字、其他收埋
/// 得圖示，彈性過渡。新版霓虹主題選中態青粉漸變，原版用原色。
/// tab 數量少（收納開關）時自適應闊度置中。
class FloatingTabBar extends StatelessWidget {
  const FloatingTabBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
    this.neon = false,
  });

  final List<FloatingTabItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool neon;

  static const double height = 56;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: GlassSurface(
          borderRadius: BorderRadius.circular(999),
          blurSigma: 24,
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < items.length; i++)
                    Flexible(
                      child: _FloatingTab(
                        item: items[i],
                        selected: i == selectedIndex,
                        neon: neon,
                        onTap: () => onSelected(i),
                      ),
                    ),
                ],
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
  });

  final FloatingTabItem item;
  final bool selected;
  final bool neon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final foreground = selected
        ? (neon ? Colors.white : scheme.onPrimaryContainer)
        : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      child: InkWell(
        key: item.tabKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        splashColor: scheme.onSurface.withValues(alpha: 0.06),
        highlightColor: scheme.onSurface.withValues(alpha: 0.04),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutBack,
          height: 44,
          padding: EdgeInsets.symmetric(horizontal: selected ? 16 : 14),
          decoration: BoxDecoration(
            gradient: selected
                ? LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: neon
                        ? const [Color(0xFF0891B2), Color(0xFF7C3AED), Color(0xFFDB2777)]
                        : [
                            scheme.primaryContainer.withValues(
                              alpha: dark ? 0.90 : 0.95,
                            ),
                            scheme.primaryContainer.withValues(
                              alpha: dark ? 0.60 : 0.70,
                            ),
                          ],
                  )
                : null,
            border: selected && !neon
                ? Border.all(
                    color: scheme.primary.withValues(alpha: 0.45),
                    width: 0.9,
                  )
                : null,
            borderRadius: BorderRadius.circular(999),
            boxShadow: selected && neon
                ? [
                    BoxShadow(
                      color: const Color(0xFF22D3EE).withValues(alpha: 0.35),
                      blurRadius: 14,
                      offset: const Offset(-4, 2),
                    ),
                    BoxShadow(
                      color: const Color(0xFFEC4899).withValues(alpha: 0.35),
                      blurRadius: 14,
                      offset: const Offset(4, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconTheme(
                data: IconThemeData(color: foreground, size: 21),
                child: selected ? item.selectedIcon : item.icon,
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 380),
                curve: Curves.easeOutBack,
                alignment: Alignment.centerLeft,
                child: selected
                    ? Padding(
                        padding: const EdgeInsets.only(left: 7),
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontSize: 13,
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
