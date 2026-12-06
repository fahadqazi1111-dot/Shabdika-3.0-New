import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — looping call ringtone (bundled asset) for 1:1 voice calls.
///   • startIncoming() — callee side: full-volume ring until accept/decline
///   • startRingback() — caller side: softer ring while waiting ("Ringing…")
///   • stopIncoming() / stopRingback() / stopAll() — state transitions
/// Two persistent players (same pattern as SoundUtil) so start is instant
/// and the WAV loops seamlessly.
/// ─────────────────────────────────────────────────────────────────────────

class CallRingtone {
  CallRingtone._();

  static final AudioPlayer _incoming =
      AudioPlayer()..setPlayerMode(PlayerMode.lowLatency);
  static final AudioPlayer _ringback =
      AudioPlayer()..setPlayerMode(PlayerMode.lowLatency);

  static bool _incomingOn = false;
  static bool _ringbackOn = false;

  static const String _asset = 'sounds/call_ringtone.wav';

  static Future<void> startIncoming() async {
    if (_incomingOn) return;
    _incomingOn = true;
    try {
      await _ringback.stop();
      _ringbackOn = false;
      await _incoming.stop();
      await _incoming.setReleaseMode(ReleaseMode.loop);
      await _incoming.play(AssetSource(_asset), volume: 1.0);
    } catch (e) {
      debugPrint('CallRingtone.startIncoming: $e');
    }
  }

  static Future<void> startRingback() async {
    if (_ringbackOn) return;
    _ringbackOn = true;
    try {
      await _incoming.stop();
      _incomingOn = false;
      await _ringback.stop();
      await _ringback.setReleaseMode(ReleaseMode.loop);
      await _ringback.play(AssetSource(_asset), volume: 0.45);
    } catch (e) {
      debugPrint('CallRingtone.startRingback: $e');
    }
  }

  static Future<void> stopIncoming() async {
    _incomingOn = false;
    try {
      await _incoming.stop();
    } catch (e) {
      debugPrint('CallRingtone.stopIncoming: $e');
    }
  }

  static Future<void> stopRingback() async {
    _ringbackOn = false;
    try {
      await _ringback.stop();
    } catch (e) {
      debugPrint('CallRingtone.stopRingback: $e');
    }
  }

  static Future<void> stopAll() async {
    await stopIncoming();
    await stopRingback();
  }
}
