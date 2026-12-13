// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  AppColors — ThemeExtension holding all brand-specific colors.
//  Access via AppColors.of(context). Works in both light and dark modes.
// ─────────────────────────────────────────────────────────────────────────────
class AppColors extends ThemeExtension<AppColors> {
  final Color bg;
  final Color surface;
  final Color card;
  final Color ink;
  final Color gold;
  final Color muted;
  final Color border;
  final Color text;
  final Color subtext;
  final Color inputFill;
  final Color shimmer;

  const AppColors({
    required this.bg,
    required this.surface,
    required this.card,
    required this.ink,
    required this.gold,
    required this.muted,
    required this.border,
    required this.text,
    required this.subtext,
    required this.inputFill,
    required this.shimmer,
  });

  static const light = AppColors(
    bg: Color(0xFFFFF8F0),
    surface: Color(0xFFFFFFFF),
    card: Color(0xFFFFFFFF),
    ink: Color(0xFF6A0DAD),
    gold: Color(0xFFD4AF37),
    muted: Color(0xFF6B7280),
    border: Color(0xFFE5E0D8),
    text: Color(0xFF1A1A2E),
    subtext: Color(0xFF4A4A5A),
    inputFill: Color(0xFFF5F0EC),
    shimmer: Color(0xFFEEE8E0),
  );

  // Revision 6 — dark palette tuned for FULL visibility: brighter primary /
  // secondary text, clearly-visible borders and separations, and a cleaner
  // surface ramp so cards, sheets and inputs all read as distinct layers.
  static const dark = AppColors(
    bg: Color(0xFF0C0C13),
    surface: Color(0xFF171722),
    card: Color(0xFF222232),
    ink: Color(0xFF9B59B6),
    gold: Color(0xFFD4AF37),
    muted: Color(0xFF98A2B6),
    border: Color(0xFF33334C),
    text: Color(0xFFEDEAF4),
    subtext: Color(0xFFB9B3CB),
    inputFill: Color(0xFF202030),
    shimmer: Color(0xFF232334),
  );

  static AppColors of(BuildContext context) =>
      Theme.of(context).extension<AppColors>() ?? light;

  @override
  AppColors copyWith({
    Color? bg,
    Color? surface,
    Color? card,
    Color? ink,
    Color? gold,
    Color? muted,
    Color? border,
    Color? text,
    Color? subtext,
    Color? inputFill,
    Color? shimmer,
  }) =>
      AppColors(
        bg: bg ?? this.bg,
        surface: surface ?? this.surface,
        card: card ?? this.card,
        ink: ink ?? this.ink,
        gold: gold ?? this.gold,
        muted: muted ?? this.muted,
        border: border ?? this.border,
        text: text ?? this.text,
        subtext: subtext ?? this.subtext,
        inputFill: inputFill ?? this.inputFill,
        shimmer: shimmer ?? this.shimmer,
      );

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    return AppColors(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      card: Color.lerp(card, other.card, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      gold: Color.lerp(gold, other.gold, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      border: Color.lerp(border, other.border, t)!,
      text: Color.lerp(text, other.text, t)!,
      subtext: Color.lerp(subtext, other.subtext, t)!,
      inputFill: Color.lerp(inputFill, other.inputFill, t)!,
      shimmer: Color.lerp(shimmer, other.shimmer, t)!,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  AppTheme — light and dark ThemeData
// ─────────────────────────────────────────────────────────────────────────────
class AppTheme {
  static ThemeData get light => _build(Brightness.light, AppColors.light);
  static ThemeData get dark => _build(Brightness.dark, AppColors.dark);

  static ThemeData _build(Brightness brightness, AppColors c) {
    final isDark = brightness == Brightness.dark;
    final base = isDark ? ThemeData.dark() : ThemeData.light();
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: c.bg,
      textTheme: GoogleFonts.dmSansTextTheme(base.textTheme).apply(
        bodyColor: c.text,
        displayColor: c.text,
      ),
      primaryColor: c.ink,
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: c.ink,
        onPrimary: Colors.white,
        primaryContainer: c.ink.withOpacity(0.12),
        onPrimaryContainer: c.ink,
        secondary: c.gold,
        onSecondary: Colors.black,
        secondaryContainer: c.gold.withOpacity(0.12),
        onSecondaryContainer: c.gold,
        surface: c.surface,
        onSurface: c.text,
        error: const Color(0xFFE53935),
        onError: Colors.white,
      ),
      cardTheme: CardThemeData(
        color: c.card,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: c.border),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: c.surface,
        foregroundColor: c.text,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: c.text),
        titleTextStyle: GoogleFonts.playfairDisplay(
          fontSize: 22,
          fontWeight: FontWeight.bold,
          color: c.text,
        ),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: c.surface,
        selectedItemColor: c.ink,
        unselectedItemColor: c.muted.withOpacity(0.6),
        selectedLabelStyle: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold),
        unselectedLabelStyle: GoogleFonts.dmSans(fontSize: 10),
        elevation: 0,
      ),
      dividerColor: c.border,
      dividerTheme: DividerThemeData(color: c.border, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.inputFill,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.ink, width: 1.5),
        ),
        hintStyle: TextStyle(color: c.muted, fontSize: 14),
        labelStyle: TextStyle(color: c.muted),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.surface,
        elevation: 6,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark ? c.card : const Color(0xFF1A1A2E),
        contentTextStyle: GoogleFonts.dmSans(color: isDark ? c.text : Colors.white, fontSize: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        behavior: SnackBarBehavior.floating,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: c.ink,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: c.ink),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: c.text),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: c.inputFill,
        selectedColor: c.ink.withOpacity(0.15),
        labelStyle: GoogleFonts.dmSans(fontSize: 12, color: c.text),
        side: BorderSide(color: c.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      extensions: [c],
    );
  }
}
