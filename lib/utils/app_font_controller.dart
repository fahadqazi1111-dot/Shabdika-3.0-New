import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tear-off type of the generated google_fonts static font methods. Every
/// generated method accepts (at least) these optional named parameters, so
/// each tear-off is assignable to this typedef.
typedef FontBuilder = TextStyle Function({
  TextStyle? textStyle,
  Color? color,
  double? fontSize,
  FontWeight? fontWeight,
  double? letterSpacing,
});

/// Task 58 — app-wide font style preference.
///
/// The user picks one of the curated Google Fonts in the profile settings
/// sheet; the choice is applied to the whole app text theme on this device
/// (persisted in SharedPreferences) and synced to `users.app_font_style`
/// so it follows the account to other devices.
class AppFontController extends ChangeNotifier {
  AppFontController._();
  static final AppFontController instance = AppFontController._();

  static const String prefsKey = 'app_font_style';

  /// Curated font choices shown in the picker. Values are Google Fonts names
  /// (resolved at runtime via [resolveFont] / [_fontBuilders]).
  ///
  /// Shabdika 3.0 — the last five entries are Devanagari (Hindi) families:
  /// they render Hindi/Devanagari text in their own script instead of the
  /// OS fallback font, exactly like the Latin fonts render English.
  static const List<String> availableFonts = [
    'DM Sans',
    'Poppins',
    'Nunito',
    'Playfair Display',
    'Lora',
    'Merriweather',
    'Oswald',
    'Roboto',
    'Hind',
    'Mukta',
    'Noto Sans Devanagari',
    'Rozha One',
    'Kalam',
  ];

  /// Fonts whose primary script is Devanagari (Hindi). Used by the editors
  /// and pickers to show a Devanagari preview sample for these entries.
  static const List<String> devanagariFonts = [
    'Hind',
    'Mukta',
    'Noto Sans Devanagari',
    'Rozha One',
    'Kalam',
  ];

  /// Font name → google_fonts builder. Verified tear-offs of the generated
  /// static methods in google_fonts 8.x.
  static final Map<String, FontBuilder> _fontBuilders = {
    'DM Sans': GoogleFonts.dmSans,
    'Poppins': GoogleFonts.poppins,
    'Nunito': GoogleFonts.nunito,
    'Playfair Display': GoogleFonts.playfairDisplay,
    'Lora': GoogleFonts.lora,
    'Merriweather': GoogleFonts.merriweather,
    'Oswald': GoogleFonts.oswald,
    'Roboto': GoogleFonts.roboto,
    'Hind': GoogleFonts.hind,
    'Mukta': GoogleFonts.mukta,
    'Noto Sans Devanagari': GoogleFonts.notoSansDevanagari,
    'Rozha One': GoogleFonts.rozhaOne,
    'Kalam': GoogleFonts.kalam,
  };

  /// Resolves a Google Fonts name into a TextStyle. Falls back to DM Sans
  /// when the name is unknown (e.g. an old pref value).
  static TextStyle resolveFont(
    String fontName, {
    Color? color,
    double? fontSize,
    FontWeight? fontWeight,
    double? letterSpacing,
  }) {
    final build = _fontBuilders[fontName] ?? GoogleFonts.dmSans;
    return build(
      color: color,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
    );
  }

  String _font = 'DM Sans';
  bool _loaded = false;

  String get font => _font;
  bool get loaded => _loaded;

  /// Loads the persisted choice (local pref wins over the server-synced one;
  /// the server value is only a hint applied when no local choice exists).
  Future<void> load({String? serverFont}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final local = prefs.getString(prefsKey);
      final next = (local != null && local.isNotEmpty)
          ? local
          : (serverFont != null && serverFont.isNotEmpty && _isValid(serverFont)
              ? serverFont
              : null);
      if (next != null && _isValid(next)) {
        _font = next;
      }
    } catch (_) {
      // prefs unavailable — keep default
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> setFont(String fontName) async {
    if (!_isValid(fontName) || fontName == _font) return;
    _font = fontName;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, fontName);
    } catch (_) {}
  }

  bool _isValid(String f) => availableFonts.contains(f);

  /// The Google Fonts TextStyle for the current choice.
  TextStyle get textStyle => resolveFont(_font);

  /// Applies the chosen font to a base text theme (used by MaterialApp).
  TextTheme applyTo(TextTheme base) {
    try {
      return base.apply(fontFamily: textStyle.fontFamily);
    } catch (_) {
      return base;
    }
  }
}
