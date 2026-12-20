// ignore_for_file: avoid_print

import 'dart:io';

import '../services/supabase_service.dart';

/// Shabdika 3.0 — caption builder for "downloaded file" shares.
///
/// When a user shares a DOWNLOADED Byte/audio-video (the actual watermarked
/// file, not a link) the share is accompanied by a ready-made caption:
///
///   Download Shabdika and follow Shabdika
///   <store link for the CURRENT device's platform>
///
/// The store link follows the device: Play Store on Android, App Store on
/// iOS. The admin can override both URLs (Admin Dashboard → Store Links,
/// admin_config keys 'playstore_url' / 'appstore_url' — Task 48); until then
/// the hardcoded fallbacks keep the caption working everywhere.
///
/// NOTE: some target apps (notably Instagram) IGNORE pre-filled captions,
/// so callers must ALSO copy this caption to the clipboard — the user can
/// then simply long-press → paste inside those apps.
class ShareCaptionUtil {
  ShareCaptionUtil._();

  /// The fixed caption line shown on every downloaded-file share.
  static const String captionText = 'Download Shabdika and follow Shabdika';

  /// Fallbacks used when the admin has not set the store links yet.
  /// (Android package id matches android/app/build.gradle.kts applicationId.)
  static const String fallbackPlayStore =
      'https://play.google.com/store/apps/details?id=com.shabdika.app';
  static const String fallbackAppStore = 'https://apps.apple.com/app/shabdika';

  /// One fetch per app session is enough — admin links change rarely and the
  /// dialog writes straight into admin_config.
  static Map<String, String>? _linksCache;

  /// Full caption: fixed line, then a NEW LINE, then the device's store link.
  static Future<String> build() async {
    final link = await storeLink();
    return '$captionText\n$link';
  }

  /// The store link for the CURRENT device:
  ///   Android → Play Store, iOS → App Store.
  /// Admin-configured URL wins; cached after the first successful fetch;
  /// hardcoded fallback when offline / not configured.
  static Future<String> storeLink() async {
    final isIos = Platform.isIOS;
    try {
      _linksCache ??= await SupabaseService.instance.getStoreLinks();
      final links = _linksCache!;
      if (isIos) {
        final v = links['appstore_url'];
        if (v != null && v.isNotEmpty) return v;
        return fallbackAppStore;
      }
      final v = links['playstore_url'];
      if (v != null && v.isNotEmpty) return v;
      return fallbackPlayStore;
    } catch (e) {
      print('ShareCaptionUtil: store link fetch failed, using fallback: $e');
      return isIos ? fallbackAppStore : fallbackPlayStore;
    }
  }
}
