import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Task 54 hotfix — holds an Android microphone-type foreground service
/// while a voice call is active, so the OS keeps the mic + CPU alive when
/// the screen locks or the app is backgrounded (Android 11+ silences
/// background mics otherwise). No-op on iOS/desktop — iOS keeps call audio
/// alive via the UIBackgroundModes=audio entitlement (already present).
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
}
