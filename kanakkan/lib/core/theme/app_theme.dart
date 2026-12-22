import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

class AppTheme {
  AppTheme._();

  static const Color seedColor = Color(0xFF0F766E);
  static const Color scaffoldBg = Color(0xFFF6F8F7);
  static const Color darkScaffoldBg = Color(0xFF0F1413);
  static const Color darkCardBg = Color(0xFF171E1C);

  static final ThemeData lightTheme = _buildTheme(
        brightness: Brightness.light,
        scaffoldBackground: scaffoldBg,
        surfaceColor: Colors.white,
      );

  static final ThemeData darkTheme = _buildTheme(
        brightness: Brightness.dark,
        scaffoldBackground: darkScaffoldBg,
        surfaceColor: darkCardBg,
      );

  static ThemeData _buildTheme({
    required Brightness brightness,
    required Color scaffoldBackground,
    required Color surfaceColor,
  }) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
    final baseTheme = ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
    );
    final interFont = GoogleFonts.inter().fontFamily;
    final jakartaFont = GoogleFonts.plusJakartaSans().fontFamily;
    final baseText = baseTheme.textTheme;
    final textTheme = baseText.copyWith(
      displayLarge: baseText.displayLarge?.copyWith(fontFamily: jakartaFont),
      displayMedium: baseText.displayMedium?.copyWith(fontFamily: jakartaFont),
      displaySmall: baseText.displaySmall?.copyWith(fontFamily: jakartaFont),
      headlineLarge: baseText.headlineLarge?.copyWith(fontFamily: jakartaFont),
      headlineMedium: baseText.headlineMedium?.copyWith(fontFamily: jakartaFont),
      headlineSmall: baseText.headlineSmall?.copyWith(fontFamily: jakartaFont),
      titleLarge: baseText.titleLarge?.copyWith(fontFamily: jakartaFont),
      titleMedium: baseText.titleMedium?.copyWith(fontFamily: jakartaFont),
      titleSmall: baseText.titleSmall?.copyWith(fontFamily: jakartaFont),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      fontFamily: interFont,
      textTheme: textTheme,
      scaffoldBackgroundColor: scaffoldBackground,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBackground,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: surfaceColor,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(
              alpha: brightness == Brightness.dark ? 0.35 : 0.5,
            ),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceColor,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colorScheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colorScheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
      ),
    );
  }
}
