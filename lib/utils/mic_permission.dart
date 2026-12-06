import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

/// Shabdika 2.0 — iOS-safe microphone permission gate.
///
/// WHY THIS EXISTS
/// ───────────────
/// On iOS, permission_handler only works for permissions whose preprocessor
/// macro (e.g. PERMISSION_MICROPHONE=1) was compiled into the Pods build.
/// Without the macro, request()/status ALWAYS reported permanentlyDenied —
/// even when the user granted the app in iOS Settings. The Podfile now
/// sets PERMISSION_MICROPHONE=1 (fix), but this helper additionally:
///   • treats `.limited` as usable (macOS/iOS photos semantics, future-proof)
///   • deep-links the user to Settings with a clear message when the
///     permission is denied, so they can flip it and return.
Future<bool> ensureMicPermission({
  BuildContext? context,
  String? feature,
}) async {
  try {
    var status = await Permission.microphone.status;
    if (!status.isGranted && !status.isLimited) {
      status = await Permission.microphone.request();
    }
    if (status.isGranted || status.isLimited) return true;

    debugPrint('ensureMicPermission: denied ($status) — pointing user to Settings');
    if (context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(feature == null
              ? 'Microphone permission is needed. Please enable it in Settings.'
              : 'Microphone permission is needed for $feature. Please enable it in Settings.'),
          action: SnackBarAction(
            label: 'Open Settings',
            onPressed: openAppSettings,
          ),
        ),
      );
    }
    return false;
  } catch (e) {
    debugPrint('ensureMicPermission: $e');
    return false;
  }
}
