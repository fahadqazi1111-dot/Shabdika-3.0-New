import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shabdika 3.0 Revision 6 — app-wide appearance preference.
///
/// The user picks System / Light / Dark in Settings → Appearance; the choice
/// is applied to the whole app instantly and persisted on this device
/// (SharedPreferences). Default = System, so the app follows the OS until
/// the user explicitly picks a mode.
class ThemeController extends ChangeNotifier {
  ThemeController._();
  static final ThemeController instance = ThemeController._();

  static const String prefsKey = 'app_theme_mode';

  ThemeMode _mode = ThemeMode.system;
  bool _loaded = false;

  ThemeMode get mode => _mode;
  bool get loaded => _loaded;

  /// Loads the persisted choice. Called once during app boot — before the
  /// real MaterialApp builds — so there is never a theme flash on launch.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefsKey);
      switch (saved) {
        case 'light':
          _mode = ThemeMode.light;
          break;
        case 'dark':
          _mode = ThemeMode.dark;
          break;
        case 'system':
        default:
          _mode = ThemeMode.system;
      }
    } catch (_) {
      // prefs unavailable — keep the System default
    }
    _loaded = true;
    notifyListeners();
  }

  /// Switches the app theme instantly and persists the choice.
  Future<void> setMode(ThemeMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = switch (mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };
      await prefs.setString(prefsKey, value);
    } catch (_) {}
  }
}
