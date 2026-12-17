import 'package:flutter/material.dart';

/// Electric Amethyst / Midnight Violet design tokens for GBA LinkSync.
class AppColors {
  static const Color bgDeep = Color(0xFF0A0812);
  static const Color surfaceBar = Color(0xFF120D1F);
  static const Color cardSurface = Color(0xFF161126);
  static const Color cardCloudSurface = Color(0xFF1A1230);
  static const Color driveBannerStart = Color(0xFF21123D);
  static const Color driveBannerEnd = Color(0xFF14132C);

  static const Color primary = Color(0xFF8B5CF6); // Vivid royal violet
  static const Color accent = Color(0xFFC084FC); // Electric lavender-violet
  static const Color accentBright = Color(0xFFD8B4FE);
  static const Color pinkHighlight = Color(0xFFF472B6); // Cyberpunk magenta accent
  static const Color cyanTurbo = Color(0xFF38BDF8); // Crisp sky-cyan for high-FPS / Cloud
}

class AppTheme {
  static ThemeData get dark {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      brightness: Brightness.dark,
      primary: AppColors.accent,
      onPrimary: const Color(0xFF1A0B2E),
      secondary: AppColors.pinkHighlight,
      surface: AppColors.cardSurface,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.bgDeep,
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.surfaceBar,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      cardTheme: CardThemeData(
        color: AppColors.cardSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: AppColors.accent.withValues(alpha: 0.14)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: const Color(0xFF171128),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppColors.accent.withValues(alpha: 0.22)),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Color(0xFF161026),
        surfaceTintColor: Colors.transparent,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.accentBright,
          side: BorderSide(color: AppColors.accent.withValues(alpha: 0.35)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.accent,
        linearTrackColor: Color(0xFF281D42),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: const Color(0xFF1E1633),
        selectedColor: AppColors.primary.withValues(alpha: 0.45),
        side: BorderSide(color: AppColors.accent.withValues(alpha: 0.25)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF23183C),
        contentTextStyle: const TextStyle(color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
