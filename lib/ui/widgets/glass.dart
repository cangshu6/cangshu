import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../zh_script.dart';
import '../theme/ui_tokens.dart';

class GlassQualityScope extends InheritedWidget {
  const GlassQualityScope({
    super.key,
    required this.blurEnabled,
    required super.child,
  });

  final bool blurEnabled;

  static bool blurEnabledOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassQualityScope>()
          ?.blurEnabled ??
      true;

  @override
  bool updateShouldNotify(GlassQualityScope oldWidget) =>
      blurEnabled != oldWidget.blurEnabled;
}

class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.blurSigma = 22,
    this.showShadow = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double blurSigma;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final blurEnabled = GlassQualityScope.blurEnabledOf(context);
    final gradient = dark
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.surfaceContainerHighest.withValues(
                alpha: blurEnabled ? 0.58 : 0.88,
              ),
              colors.surfaceContainerLow.withValues(
                alpha: blurEnabled ? 0.36 : 0.78,
              ),
              colors.surfaceContainerHigh.withValues(
                alpha: blurEnabled ? 0.48 : 0.84,
              ),
            ],
            stops: const [0, 0.52, 1],
          )
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: blurEnabled ? 0.72 : 0.90),
              Colors.white.withValues(alpha: blurEnabled ? 0.38 : 0.78),
              Colors.white.withValues(alpha: blurEnabled ? 0.56 : 0.86),
            ],
            stops: const [0, 0.52, 1],
          );
    final tokens = AppUiTokens.of(context);
    final borderColor = tokens.borderColor;
    final highlight = tokens.specularHighlight;
    final bottomGlow = tokens.bottomRim;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: showShadow
            ? [
                BoxShadow(
                  color: tokens.shadowColor,
                  blurRadius: 24,
                  spreadRadius: -2,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: Builder(
          builder: (_) {
            final surface = DecoratedBox(
              decoration: BoxDecoration(
                gradient: gradient,
                borderRadius: borderRadius,
                border: Border.all(color: borderColor, width: 0.9),
              ),
              child: Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 14,
                    right: 14,
                    height: 1.2,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              highlight.withValues(alpha: 0),
                              highlight,
                              highlight.withValues(alpha: 0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 0,
                    left: 18,
                    right: 18,
                    height: 1,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              bottomGlow.withValues(alpha: 0),
                              bottomGlow,
                              bottomGlow.withValues(alpha: 0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  child,
                ],
              ),
            );
            return blurEnabled
                ? BackdropFilter(
                    filter: ui.ImageFilter.blur(
                      sigmaX: blurSigma,
                      sigmaY: blurSigma,
                    ),
                    child: surface,
                  )
                : surface;
          },
        ),
      ),
    );
  }
}

class GlassChip extends StatelessWidget {
  const GlassChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.fontSize = 13,
    this.padding = const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
    this.height = 32,
    this.focusNode,
  });

  final String label;
  final String? badge;
  final bool selected;
  final VoidCallback onTap;
  final double fontSize;
  final EdgeInsets padding;
  final double height;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final gradient = selected
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.primaryContainer.withValues(alpha: dark ? 0.84 : 0.90),
              colors.primaryContainer.withValues(alpha: dark ? 0.56 : 0.66),
            ],
          )
        : dark
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.surfaceContainerHighest.withValues(alpha: 0.52),
              colors.surfaceContainerLow.withValues(alpha: 0.30),
            ],
          )
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: 0.68),
              Colors.white.withValues(alpha: 0.34),
            ],
          );
    final borderColor = selected
        ? colors.primary.withValues(alpha: 0.55)
        : glassBorderColor(context);
    final highlight = dark
        ? Colors.white.withValues(alpha: selected ? 0.34 : 0.24)
        : Colors.white.withValues(alpha: 0.88);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          focusNode: focusNode,
          onTap: onTap,
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: SizedBox(
              height: height,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                decoration: BoxDecoration(
                  gradient: gradient,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: borderColor, width: 0.9),
                  boxShadow: selected
                      ? [
                          BoxShadow(
                            color: colors.primary.withValues(
                              alpha: dark ? 0.24 : 0.14,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned(
                      top: 0,
                      left: 12,
                      right: 12,
                      height: 1,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                highlight.withValues(alpha: 0),
                                highlight,
                                highlight.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: padding,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 5,
                        children: [
                          Text(
                            zh(label),
                            style: TextStyle(
                              fontSize: fontSize,
                              height: 1.15,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: selected
                                  ? colors.onPrimaryContainer
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                          if (badge case final badge?)
                            Text(
                              badge,
                              style: TextStyle(
                                fontSize: fontSize - 2,
                                height: 1.15,
                                color:
                                    (selected
                                            ? colors.onPrimaryContainer
                                            : colors.onSurfaceVariant)
                                        .withValues(alpha: .72),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.selected = false,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final gradient = selected
        ? LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.primaryContainer.withValues(alpha: dark ? 0.82 : 0.88),
              colors.primaryContainer.withValues(alpha: dark ? 0.54 : 0.64),
            ],
          )
        : glassGradientOf(context);
    final borderColor = selected
        ? colors.primary.withValues(alpha: 0.55)
        : glassBorderColor(context);
    final highlight = dark
        ? Colors.white.withValues(alpha: 0.28)
        : Colors.white.withValues(alpha: 0.88);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.24 : 0.06),
            blurRadius: 16,
            spreadRadius: -2,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: borderRadius,
            border: Border.all(color: borderColor, width: 0.9),
          ),
          child: Stack(
            children: [
              Positioned(
                top: 0,
                left: 14,
                right: 14,
                height: 1.1,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          highlight.withValues(alpha: 0),
                          highlight,
                          highlight.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Material(type: MaterialType.transparency, child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class GlassMaterial extends StatelessWidget {
  const GlassMaterial({
    super.key,
    required this.child,
    required this.color,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.selected = false,
  });

  final Widget child;
  final Color color;
  final BorderRadius borderRadius;
  final bool selected;

  @override
  Widget build(BuildContext context) =>
      GlassCard(borderRadius: borderRadius, selected: selected, child: child);
}

class GlassAmbientBackdrop extends StatelessWidget {
  const GlassAmbientBackdrop({
    super.key,
    required this.child,
    this.pureBlack = false,
  });

  final Widget child;
  final bool pureBlack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    if (pureBlack && dark) return child;
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        gradient: RadialGradient(
          center: const Alignment(-0.85, -0.85),
          radius: 1.45,
          colors: [
            colors.primary.withValues(alpha: dark ? 0.11 : 0.08),
            colors.secondary.withValues(alpha: dark ? 0.05 : 0.04),
            colors.surface,
          ],
          stops: const [0, 0.45, 1],
        ),
      ),
      child: child,
    );
  }
}

LinearGradient glassGradientOf(BuildContext context) {
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  final colors = theme.colorScheme;
  return dark
      ? LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.surfaceContainerHighest.withValues(alpha: 0.50),
            colors.surfaceContainerLow.withValues(alpha: 0.30),
            colors.surfaceContainer.withValues(alpha: 0.40),
          ],
          stops: const [0, 0.55, 1],
        )
      : LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.68),
            Colors.white.withValues(alpha: 0.34),
            Colors.white.withValues(alpha: 0.48),
          ],
          stops: const [0, 0.55, 1],
        );
}

Color glassCellColor(BuildContext context, {bool selected = false}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  if (selected) return colors.primaryContainer.withValues(alpha: 0.80);
  final dark = theme.brightness == Brightness.dark;
  return dark
      ? colors.surfaceContainerHighest.withValues(alpha: 0.44)
      : Colors.white.withValues(alpha: 0.54);
}

Color glassBorderColor(BuildContext context) =>
    AppUiTokens.of(context).borderColor;

LinearGradient glassCellGradientOf(
  BuildContext context, {
  bool selected = false,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final dark = theme.brightness == Brightness.dark;
  if (selected) {
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        colors.primaryContainer.withValues(alpha: dark ? 0.84 : 0.90),
        colors.primaryContainer.withValues(alpha: dark ? 0.56 : 0.66),
      ],
    );
  }
  return dark
      ? LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.surfaceContainerHighest.withValues(alpha: 0.48),
            colors.surfaceContainerLow.withValues(alpha: 0.28),
          ],
        )
      : LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.66),
            Colors.white.withValues(alpha: 0.34),
          ],
        );
}

BoxDecoration glassCellDecoration(
  BuildContext context, {
  bool selected = false,
  BorderRadius borderRadius = const BorderRadius.all(Radius.circular(12)),
}) {
  final colors = Theme.of(context).colorScheme;
  return BoxDecoration(
    gradient: glassCellGradientOf(context, selected: selected),
    borderRadius: borderRadius,
    border: Border.all(
      color: selected
          ? colors.primary.withValues(alpha: 0.55)
          : glassBorderColor(context),
      width: 0.9,
    ),
  );
}

ThemeData glassTheme(ThemeData base) {
  final dark = base.brightness == Brightness.dark;
  final colors = base.colorScheme;
  final border = dark
      ? Colors.white.withValues(alpha: 0.18)
      : Colors.white.withValues(alpha: 0.72);
  final dialogBg = (dark ? colors.surfaceContainerHigh : Colors.white)
      .withValues(alpha: dark ? 0.88 : 0.90);
  final sheetBg =
      (dark ? colors.surfaceContainerLow : colors.surfaceContainerLowest)
          .withValues(alpha: dark ? 0.90 : 0.92);
  final cardBg = (dark ? colors.surfaceContainerHighest : Colors.white)
      .withValues(alpha: dark ? 0.42 : 0.56);
  final appBarBg = (dark ? colors.surfaceContainerLow : colors.surface)
      .withValues(alpha: dark ? 0.82 : 0.84);
  final snackBg =
      (dark ? colors.surfaceContainerHighest : colors.inverseSurface)
          .withValues(alpha: dark ? 0.90 : 0.88);
  final fieldRadius = BorderRadius.circular(14);
  final tokens = AppUiTokens.fromBrightness(base.brightness);
  return base.copyWith(
    extensions: [
      ...base.extensions.values.where((ext) => ext is! AppUiTokens),
      tokens,
    ],
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: appBarBg,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      toolbarHeight: 52,
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        color: colors.onSurface,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dialogBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: border, width: 0.9),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: sheetBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: border, width: 0.9),
      ),
    ),
    cardTheme: CardThemeData(
      color: cardBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: border, width: 0.9),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: cardBg,
      selectedColor: colors.primaryContainer.withValues(
        alpha: dark ? 0.78 : 0.86,
      ),
      side: BorderSide(color: border, width: 0.9),
      shape: const StadiumBorder(),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dialogBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: border, width: 0.9),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: snackBg,
      contentTextStyle: base.textTheme.bodyMedium?.copyWith(
        color: dark ? colors.onSurface : colors.onInverseSurface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: border, width: 0.9),
      ),
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      filled: true,
      fillColor: cardBg,
      border: OutlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: border, width: 0.9),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: border, width: 0.9),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: colors.primary, width: 1.6),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: snackBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border, width: 0.8),
      ),
      textStyle: TextStyle(
        fontSize: 12,
        color: dark ? colors.onSurface : colors.onInverseSurface,
      ),
    ),
    dividerTheme: base.dividerTheme.copyWith(
      color: border.withValues(alpha: dark ? 0.10 : 0.55),
    ),
  );
}

class GlassCircleButton extends StatelessWidget {
  const GlassCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 38,
    this.iconSize = 19,
    this.foregroundColor,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // AppBar leading/actions 槽會拉高（56），唔鎖正方形
    // 就變橢圓；Center+SizedBox 鎖死圓形。
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: size,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(size / 2),
          blurSigma: 18,
          showShadow: false,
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
                maximumSize: Size.square(size),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                foregroundColor: foregroundColor ?? scheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
