import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Task 54 hotfix — holds an Android microphone-type foreground service
/// while a voice call is active, so the OS keeps the mic + CPU alive when
/// the screen locks or the app is backgrounded (Android 11+ silences
/// background mics otherwise). No-op on iOS/desktop — iOS keeps call audio
/// alive via the UIBackgroundModes=audio entitlement (already present).
///
/// Shabdika 3.0 revision 5 — the same mechanism now also powers VOICE
/// ROOMS: [startRoom] / [stopRoom] run the identical foreground service
/// with a "Voice room active" notification while the user is inside a live
/// audio room, so minimising the app (or locking the screen) no longer
/// disconnects the room or mutes its mic.
class CallKeepAlive {
  static const MethodChannel _channel =
      MethodChannel('shabdika/call_keepalive');

  /// Start the keep-alive service (call once the mic permission is granted
  /// and the call is actually connecting). Failures are logged, never fatal
  /// — a blocked FGS degrades to the old behavior, the call still works
  /// while the app stays foregrounded.
  static Future<void> start() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('start');
    } catch (e) {
      debugPrint('CallKeepAlive.start: $e');
    }
  }

  /// Stop the keep-alive service (call from the call screen teardown).
  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('stop');
    } catch (e) {
      debugPrint('CallKeepAlive.stop: $e');
    }
  }

  /// Revision 5 — start the keep-alive service in "voice room" mode.
  /// Same microphone-type foreground service as calls; the notification
  /// reads "Voice room active" so users understand why Shabdika keeps a
  /// persistent notification while the room is open.
  static Future<void> startRoom() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('startRoom');
    } catch (e) {
      debugPrint('CallKeepAlive.startRoom: $e');
    }
  }

  /// Revision 5 — stop the voice-room keep-alive service (room dispose).
  static Future<void> stopRoom() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('stopRoom');
    } catch (e) {
      debugPrint('CallKeepAlive.stopRoom: $e');
    }
  }
}
