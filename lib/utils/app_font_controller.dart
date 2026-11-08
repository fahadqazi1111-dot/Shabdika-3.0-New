import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  /// (GoogleFonts.getTextFont resolves them at runtime).
  static const List<String> availableFonts = [
    'DM Sans',
    'Poppins',
    'Nunito',
    'Playfair Display',
    'Lora',
    'Merriweather',
    'Oswald',
    'Roboto',
  ];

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
  TextStyle get textStyle => GoogleFonts.getTextFont(_font);

  /// Applies the chosen font to a base text theme (used by MaterialApp).
  TextTheme applyTo(TextTheme base) {
    try {
      return base.apply(fontFamily: textStyle.fontFamily);
    } catch (_) {
      return base;
    }
  }
}
