import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

/// Result of the camera permission gate.
enum CameraPermissionResult {
  /// Granted (or limited) — the camera can be used.
  granted,

  /// The user denied this ask. The call can still continue audio-first;
  /// the call screen falls back to the no-camera UI.
  denied,

  /// Permanently denied (or restricted) — only Settings can fix it now.
  /// Callers should stop the flow and point the user to Settings.
  permanentlyDenied,
}

/// Shabdika 3.0 — camera permission gate for VIDEO calls.
///
/// WHY THIS EXISTS
/// ───────────────
/// The app never asked for android.permission.CAMERA at all: the manifest
/// entry was missing, so `Permission.camera.request()` could never succeed
/// on Android and every video call announced
/// "Camera permission is off — your video will be unavailable."
/// The manifest now declares CAMERA; this helper performs the proper
/// runtime ask with the same pattern as `ensureMicPermission`:
///   • request ONLY when not already granted (never nag otherwise)
///   • treat `.limited` as usable
///   • deep-link to Settings with a clear message when the permission is
///     permanently denied, so the user can flip it and return.
Future<CameraPermissionResult> ensureCameraPermission({
  BuildContext? context,
  String? feature,
}) async {
  try {
    PermissionStatus status = await Permission.camera.status;

    // Not granted yet → this is the actual system prompt (first ask).
    // If already granted this branch is skipped and NO prompt/UI appears.
    if (!status.isGranted && !status.isLimited) {
      status = await Permission.camera.request();
    }

    if (status.isGranted || status.isLimited) return CameraPermissionResult.granted;

    if (status.isPermanentlyDenied || status.isRestricted) {
      debugPrint('ensureCameraPermission: permanently denied ($status)');
      if (context != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(feature == null
                ? 'Camera permission is off. Please enable it in Settings.'
                : 'Camera permission is needed for $feature. Please enable it in Settings.'),
            action: SnackBarAction(
              label: 'Open Settings',
              onPressed: openAppSettings,
            ),
          ),
        );
      }
      return CameraPermissionResult.permanentlyDenied;
    }

    // Plain denial for THIS ask — the caller decides whether to proceed
    // (a video call can still start audio-first, no local video).
    debugPrint('ensureCameraPermission: denied ($status)');
    return CameraPermissionResult.denied;
  } catch (e) {
    debugPrint('ensureCameraPermission: $e');
    return CameraPermissionResult.denied;
  }
}
