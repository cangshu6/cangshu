import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'motion.dart';

abstract final class AppTheme {
  static ThemeMode mode(String preference) => switch (preference) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  static SystemUiOverlayStyle systemBars(Brightness brightness) {
    final icons = brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: icons,
      statusBarBrightness: brightness,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static ThemeData build(
    Color seed,
    Brightness brightness, {
    required bool television,
    bool pureBlack = false,
    bool bundledFont = true,
    bool neon = false,
  }) {
    final white = seed == Colors.white;
    var seeded = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: white || seed == Colors.black
          ? DynamicSchemeVariant.monochrome
          : DynamicSchemeVariant.tonalSpot,
    );
    if (white && brightness == Brightness.light) {
      seeded = seeded.copyWith(surface: Colors.white);
    }
    final cream = brightness == Brightness.light
        ? seeded.copyWith(
            surface: const Color(0xFFF6F3EC),
            surfaceDim: const Color(0xFFEFEBDF),
            surfaceContainerLowest: const Color(0xFFFFFDF8),
            surfaceContainerLow: const Color(0xFFFBF8F1),
            surfaceContainer: const Color(0xFFEFE9DB),
            surfaceContainerHigh: const Color(0xFFE9E2D0),
            surfaceContainerHighest: const Color(0xFFE3DCC8),
            onSurface: const Color(0xFF2B2B26),
            onSurfaceVariant: const Color(0xFF8A8574),
            outlineVariant: const Color(0xFFE3DDCC),
          )
        : seeded.copyWith(
            surface: const Color(0xFF171712),
            surfaceDim: const Color(0xFF121210),
            surfaceContainerLowest: const Color(0xFF10100D),
            surfaceContainerLow: const Color(0xFF1D1D18),
            surfaceContainer: const Color(0xFF22221C),
            surfaceContainerHigh: const Color(0xFF2A2A22),
            surfaceContainerHighest: const Color(0xFF33332A),
            onSurface: const Color(0xFFECE8DA),
            onSurfaceVariant: const Color(0xFFA39D8B),
            outlineVariant: const Color(0xFF3A392E),
          );
    final styled = neon ? _neon(seeded, brightness) : cream;
    final scheme = pureBlack && brightness == Brightness.dark
        ? styled.copyWith(
            surface: Colors.black,
            surfaceDim: Colors.black,
            surfaceContainerLowest: Colors.black,
            surfaceContainerLow: const Color(0xFF0B0B0B),
            surfaceContainer: const Color(0xFF121212),
            surfaceContainerHigh: const Color(0xFF1A1A1A),
            surfaceContainerHighest: const Color(0xFF242424),
          )
        : styled;
    final theme = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: bundledFont ? 'NotoSansTC' : null,
      fontFamilyFallback: const [
        'Noto Sans TC',
        'PingFang TC',
        'Microsoft JhengHei',
        'sans-serif',
      ],
      scaffoldBackgroundColor: scheme.surface,
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLowest,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant)),
        backgroundColor: scheme.surfaceContainerLowest,
        selectedColor: scheme.primaryContainer,
        side: BorderSide(color: scheme.outlineVariant),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          textStyle: const TextStyle(
            fontFamily: 'NotoSansTC',
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
      ),
      pageTransitionsTheme: pageTransitions(television: television),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: systemBars(brightness),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        space: 1,
        thickness: 1,
      ),
    );
    final titled = theme.copyWith(
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: theme.textTheme.titleLarge?.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return theme.textTheme.labelMedium?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          );
        }),
      ),
    );
    return television ? _television(titled) : titled;
  }

  /// 新版霓虹：跟新 icon 青／紫／粉漸變光暈協調。
  /// 深色深霓虹（深藍黑底＋青主色＋粉強調），淺色淺霓虹
  /// （淺藍白底＋深青／紫／粉，保證文字對比可讀）。
  static ColorScheme _neon(ColorScheme base, Brightness brightness) {
    if (brightness == Brightness.dark) {
      return base.copyWith(
        primary: const Color(0xFF22D3EE),
        onPrimary: const Color(0xFF04222B),
        primaryContainer: const Color(0xFF0E3A4A),
        onPrimaryContainer: const Color(0xFFA5F3FC),
        secondary: const Color(0xFFA78BFA),
        onSecondary: const Color(0xFF1E1040),
        secondaryContainer: const Color(0xFF2E2158),
        onSecondaryContainer: const Color(0xFFDDD6FE),
        tertiary: const Color(0xFFF472B6),
        onTertiary: const Color(0xFF3B0A22),
        tertiaryContainer: const Color(0xFF4A1230),
        onTertiaryContainer: const Color(0xFFFBCFE8),
        surface: const Color(0xFF0B0E14),
        surfaceDim: const Color(0xFF070A10),
        surfaceContainerLowest: const Color(0xFF0E1420),
        surfaceContainerLow: const Color(0xFF111827),
        surfaceContainer: const Color(0xFF151E30),
        surfaceContainerHigh: const Color(0xFF1B2740),
        surfaceContainerHighest: const Color(0xFF22314F),
        onSurface: const Color(0xFFE8F4FF),
        onSurfaceVariant: const Color(0xFF9FB3C8),
        outline: const Color(0xFF3D5173),
        outlineVariant: const Color(0xFF26324D),
      );
    }
    return base.copyWith(
      primary: const Color(0xFF0891B2),
      onPrimary: Colors.white,
      primaryContainer: const Color(0xFFCFFAFE),
      onPrimaryContainer: const Color(0xFF164E63),
      secondary: const Color(0xFF7C3AED),
      onSecondary: Colors.white,
      secondaryContainer: const Color(0xFFEDE9FE),
      onSecondaryContainer: const Color(0xFF4C1D95),
      tertiary: const Color(0xFFDB2777),
      onTertiary: Colors.white,
      tertiaryContainer: const Color(0xFFFCE7F3),
      onTertiaryContainer: const Color(0xFF831843),
      surface: const Color(0xFFF2F7FF),
      surfaceDim: const Color(0xFFE3EDFB),
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: const Color(0xFFF7FAFF),
      surfaceContainer: const Color(0xFFEAF2FF),
      surfaceContainerHigh: const Color(0xFFDCE9FD),
      surfaceContainerHighest: const Color(0xFFCBDCF8),
      onSurface: const Color(0xFF14213D),
      onSurfaceVariant: const Color(0xFF52637D),
      outline: const Color(0xFF8FA8C8),
      outlineVariant: const Color(0xFFC9D9F2),
    );
  }

  static ThemeData _television(ThemeData theme) {
    final colors = theme.colorScheme;
    final button = ButtonStyle(
      overlayColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.focused)
            ? colors.onSurface.withValues(alpha: 0.12)
            : null,
      ),
      minimumSize: const WidgetStatePropertyAll(Size(52, 48)),
    );
    return theme.copyWith(
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      focusColor: colors.primary.withValues(alpha: 0.16),
      iconButtonTheme: IconButtonThemeData(style: button),
      filledButtonTheme: FilledButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(style: button),
      textButtonTheme: TextButtonThemeData(style: button),
    );
  }
}
