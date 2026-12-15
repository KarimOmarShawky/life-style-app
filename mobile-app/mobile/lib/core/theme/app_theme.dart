import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Livora design system — proposal 06, "Data Ink".
///
/// One central theme source for every screen. The system is deliberately
/// quiet: ink text on white, deep blue for primary actions, and burnt
/// orange reserved for the few elements that carry data or demand action
/// (progress, focus, selection). Flat surfaces, hairline outlines and
/// high contrast instead of decoration (Tufte's data-ink ratio, Nielsen's
/// minimalist design, WCAG contrast).
abstract final class AppTheme {
  // Data Ink palette (proposal 06).
  static const Color ink = Color(0xFF101418);
  static const Color accent = Color(0xFFC75109);
  static const Color primary = Color(0xFF0F3D5C);
  static const Color surface = Color(0xFFFAFAFA);
  static const Color background = Color(0xFFFFFFFF);

  // Dark-mode counterparts: same hues, lifted for contrast on ink.
  static const Color _inkSurface = Color(0xFF171D23);
  static const Color _inkSurfaceHigh = Color(0xFF1F272F);
  static const Color _primaryOnDark = Color(0xFF8FC1E3);
  static const Color _accentOnDark = Color(0xFFE8853D);

  static const double radiusSm = 8;
  static const double radiusMd = 12;
  static const double radiusLg = 16;
  static const double radiusXl = 20;

  /// Preferred typeface. IBM Plex Sans Arabic covers Arabic and Latin in
  /// one family; when it is not bundled on the device the platform font
  /// takes over through the fallback chain, so text never breaks.
  static const String fontFamily = 'IBM Plex Sans Arabic';
  static const List<String> fontFamilyFallback = <String>[
    'IBM Plex Sans',
    'Noto Sans Arabic',
    'Roboto',
  ];

  static ThemeData light() => _base(Brightness.light);

  static ThemeData dark() => _base(Brightness.dark);

  static ColorScheme _scheme(Brightness brightness) {
    if (brightness == Brightness.dark) {
      return const ColorScheme.dark(
        primary: _primaryOnDark,
        onPrimary: ink,
        primaryContainer: primary,
        onPrimaryContainer: background,
        secondary: _accentOnDark,
        onSecondary: ink,
        secondaryContainer: Color(0xFF4A2A10),
        onSecondaryContainer: Color(0xFFF6D9C4),
        tertiary: _accentOnDark,
        onTertiary: ink,
        surface: ink,
        onSurface: Color(0xFFF2F4F6),
        surfaceContainerLowest: ink,
        surfaceContainerLow: _inkSurface,
        surfaceContainer: _inkSurface,
        surfaceContainerHigh: _inkSurfaceHigh,
        surfaceContainerHighest: _inkSurfaceHigh,
        onSurfaceVariant: Color(0xFFB9C2CA),
        outline: Color(0xFF7C8894),
        outlineVariant: Color(0xFF39434C),
        error: Color(0xFFF2B8B5),
        onError: Color(0xFF601410),
      );
    }
    return const ColorScheme.light(
      primary: primary,
      onPrimary: background,
      primaryContainer: Color(0xFFDCE9F2),
      onPrimaryContainer: primary,
      secondary: accent,
      onSecondary: background,
      secondaryContainer: Color(0xFFF9E3D3),
      onSecondaryContainer: Color(0xFF7A3203),
      tertiary: accent,
      onTertiary: background,
      surface: background,
      onSurface: ink,
      surfaceContainerLowest: background,
      surfaceContainerLow: surface,
      surfaceContainer: surface,
      surfaceContainerHigh: Color(0xFFF1F1F1),
      surfaceContainerHighest: Color(0xFFEAEAEA),
      onSurfaceVariant: Color(0xFF4A545E),
      outline: Color(0xFF6B7680),
      outlineVariant: Color(0xFFD8DDE1),
      error: Color(0xFFB3261E),
      onError: background,
    );
  }

  static ThemeData _base(Brightness brightness) {
    final ColorScheme scheme = _scheme(brightness);
    final bool isDark = brightness == Brightness.dark;
    final Color accentColor = isDark ? _accentOnDark : accent;

    final ThemeData base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
    );
    // Tabular figures keep numbers aligned in lists, timers and money.
    final TextTheme text = base.textTheme.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );

    return base.copyWith(
      textTheme: text,
      scaffoldBackgroundColor: isDark ? ink : surface,
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        backgroundColor: isDark ? ink : surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle:
            isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        titleTextStyle: text.titleLarge?.copyWith(
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        color: isDark ? _inkSurface : background,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          // NB: never Size.fromHeight() here — it sets width to infinity and
          // blows up any Row that places buttons side by side (Focus Timer
          // controls vanished because of it).
          minimumSize: const Size(64, 52),
          backgroundColor: isDark ? _primaryOnDark : primary,
          foregroundColor: isDark ? ink : background,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          foregroundColor: scheme.onSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
          side: BorderSide(color: scheme.outline),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: isDark ? _primaryOnDark : primary,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? _inkSurface : background,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: scheme.error),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        elevation: 0,
        backgroundColor: isDark ? ink : background,
        indicatorColor: scheme.secondaryContainer,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? accentColor
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        elevation: 0,
        backgroundColor: accentColor,
        foregroundColor: isDark ? ink : background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? _inkSurfaceHigh : ink,
        contentTextStyle: const TextStyle(color: background),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        insetPadding: const EdgeInsets.all(16),
      ),
      dialogTheme: DialogThemeData(
        elevation: 0,
        backgroundColor: isDark ? _inkSurface : background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusXl),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        elevation: 0,
        backgroundColor: isDark ? _inkSurface : background,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTheme.radiusXl),
          ),
        ),
      ),
      dividerTheme: DividerThemeData(
        space: 1,
        thickness: 1,
        color: scheme.outlineVariant,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.primary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        side: BorderSide(color: scheme.outlineVariant),
        backgroundColor: isDark ? _inkSurface : background,
        selectedColor: accentColor,
        labelStyle: TextStyle(color: scheme.onSurface),
        secondaryLabelStyle:
            TextStyle(color: isDark ? ink : background),
        checkmarkColor: isDark ? ink : background,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accentColor,
        linearTrackColor: scheme.surfaceContainerHighest,
        circularTrackColor: scheme.surfaceContainerHighest,
      ),
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.surfaceContainerHighest,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? background
              : scheme.onSurfaceVariant,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? accentColor
              : Colors.transparent,
        ),
        checkColor: WidgetStateProperty.all(isDark ? ink : background),
        side: BorderSide(color: scheme.outline, width: 1.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(4),
        ),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => states.contains(WidgetState.selected)
              ? accentColor
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
