import 'package:flutter/material.dart';

import '../settings/app_settings.dart';

class AppTheme {
  static const seed = Color(0xFF0F766E);

  static ThemeData resolve(AppSettings settings, Brightness platformBrightness) {
    final mode = settings.themeMode;
    final brightness = switch (mode) {
      'light' => Brightness.light,
      'dark' => Brightness.dark,
      'high_contrast' => Brightness.dark,
      _ => platformBrightness,
    };
    if (mode == 'high_contrast') return highContrast();
    return brightness == Brightness.dark ? dark() : light();
  }

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.light,
    );
    return _base(scheme);
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
    );
    return _base(scheme);
  }

  /// Low-stimulus variants (core spec §5.4): a neutral grey seed instead
  /// of the saturated teal, so every surface, container and accent loses
  /// its color stimulus while the layout stays identical. Selected in
  /// app.dart while `lowStimulusMode` is on (high-contrast still wins —
  /// it is the stronger, explicit accessibility choice).
  static const lowStimulusSeed = Color(0xFF5F6B6B);

  static ThemeData lowStimulusLight() {
    final scheme = ColorScheme.fromSeed(
      seedColor: lowStimulusSeed,
      brightness: Brightness.light,
    );
    return _base(scheme);
  }

  static ThemeData lowStimulusDark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: lowStimulusSeed,
      brightness: Brightness.dark,
    );
    return _base(scheme);
  }

  static ThemeData highContrast() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFFFFEB3B),
      onPrimary: Colors.black,
      secondary: Color(0xFF80DEEA),
      onSecondary: Colors.black,
      error: Color(0xFFFF8A80),
      onError: Colors.black,
      surface: Colors.black,
      onSurface: Colors.white,
      surfaceContainerHighest: Color(0xFF1A1A1A),
      onSurfaceVariant: Colors.white,
      outline: Colors.white,
      outlineVariant: Color(0xFFBDBDBD),
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: Colors.white,
      onInverseSurface: Colors.black,
      inversePrimary: Color(0xFF0F766E),
      tertiary: Color(0xFFFFD54F),
      onTertiary: Colors.black,
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: Colors.black,
      cardTheme: const CardThemeData(
        color: Color(0xFF111111),
        elevation: 0,
        margin: EdgeInsets.symmetric(vertical: 6),
        shape: RoundedRectangleBorder(
          side: BorderSide(color: Colors.white, width: 1.5),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
      dividerTheme: const DividerThemeData(color: Colors.white70),
    );
  }

  static ThemeData _base(ColorScheme scheme) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      visualDensity: VisualDensity.standard,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 6),
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 72,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        indicatorColor: scheme.primaryContainer,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
    );
  }
}
