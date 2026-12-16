import 'package:flutter/material.dart';

import '../app_scope.dart';
import 'focus_ring.dart';
import 'glass.dart';

class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final size = television ? 40.0 : 36.0;
    final iconSize = television ? 20.0 : 19.0;
    return FocusRing(
      radius: 999,
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: SizedBox.square(
          dimension: size,
          child: DecoratedBox(
            decoration: glassCellDecoration(
              context,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: IconButton(
                tooltip: tooltip,
                onPressed: onPressed,
                padding: EdgeInsets.zero,
                icon: Icon(icon, size: iconSize),
                style: IconButton.styleFrom(
                  fixedSize: Size.square(size),
                  minimumSize: Size.square(size),
                  foregroundColor: onPressed == null
                      ? colors.onSurfaceVariant.withValues(alpha: 0.38)
                      : colors.onSurface,
                  maximumSize: Size.square(size),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
