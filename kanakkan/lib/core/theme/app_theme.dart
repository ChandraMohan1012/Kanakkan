import 'package:material_ui/material_ui.dart';

import '../../providers/palette_provider.dart';

ThemeData buildKanakkanTheme(AppPalette palette, Brightness brightness) {
  final warm = palette == AppPalette.amber;
  final dark = brightness == Brightness.dark;
  Color pick(int teal, int tealDark, int amber, int amberDark) => Color(
    0xFF000000 | (warm ? (dark ? amberDark : amber) : (dark ? tealDark : teal)),
  );
  final action = pick(0x00796C, 0x62D8CE, 0xEAB371, 0xECB778);
  final onAction = pick(0xFFFFFF, 0x062F2B, 0x2D2014, 0x2D2014);
  final ink = pick(0x0C162B, 0xF2F8F7, 0x28231F, 0xFFFAF6);
  final accent = pick(0x00695F, 0x75E4D0, 0x8C541B, 0xEFBA7F);
  final bg = pick(0xF3F8F9, 0x0F191A, 0xFFFEFD, 0x191613);
  final c = ColorScheme.fromSeed(seedColor: action, brightness: brightness)
      .copyWith(
        primary: action,
        onPrimary: onAction,
        primaryContainer: pick(0xD6F7EF, 0x173536, 0xFFF1E3, 0x272320),
        onPrimaryContainer: accent,
        secondary: pick(0x62D8CE, 0x75E4D0, 0xEAB371, 0xECB778),
        onSecondary: const Color(0xFF172121),
        secondaryContainer: pick(0xA2F4E8, 0x224F49, 0xFFE2BD, 0x473523),
        onSecondaryContainer: ink,
        surface: pick(0xFFFFFF, 0x172526, 0xFFFEFD, 0x191613),
        surfaceContainerLow: pick(0xE2F8F4, 0x1B3839, 0xFFF7ED, 0x27231F),
        onSurface: ink,
        onSurfaceVariant: pick(0x526477, 0xADC3C4, 0x74675F, 0xBEB4AC),
        outlineVariant: pick(0xDBE8E8, 0x344849, 0xE8DFD6, 0x403931),
      );
  final base = ThemeData(
    fontFamily: "Manrope",
    useMaterial3: true,
    colorScheme: c,
  );
  return base.copyWith(
    scaffoldBackgroundColor: bg,

    textTheme: base.textTheme
        .apply(bodyColor: ink, displayColor: ink)
        .copyWith(
          titleLarge: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -.6,
            color: ink,
          ),
          titleMedium: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 16,
            fontWeight: FontWeight.w800,
            letterSpacing: -.35,
            color: ink,
          ),
          titleSmall: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: ink,
          ),
        ),
    navigationBarTheme: NavigationBarThemeData(
      height: 64,
      backgroundColor: c.surface,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.primaryContainer,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      foregroundColor: ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: 'Manrope',
        color: ink,
        fontWeight: FontWeight.w800,
        fontSize: 21,
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: action,
      foregroundColor: onAction,
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surface,
      contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 14),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: c.outlineVariant),
      ),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: accent, width: 1.6),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.surface,
      selectedColor: c.primaryContainer,
      side: BorderSide(color: c.outlineVariant),
      labelStyle: TextStyle(
        color: ink,
        fontFamily: 'Manrope',
        fontWeight: FontWeight.w700,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: accent,
      textColor: ink,
      subtitleTextStyle: TextStyle(
        fontSize: 13,
        fontFamily: 'Manrope',
        color: c.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    ),

    dividerColor: c.outlineVariant,
    iconTheme: IconThemeData(color: accent, size: 22),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: accent),
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      elevation: 1,
      shadowColor: ink.withValues(alpha: .12),
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.outlineVariant),
        borderRadius: BorderRadius.circular(18),
      ),
    ),
  );
}

final _themes = <(AppPalette, Brightness), ThemeData>{};
ThemeData themeFor(AppPalette p, Brightness b) =>
    _themes.putIfAbsent((p, b), () => buildKanakkanTheme(p, b));
