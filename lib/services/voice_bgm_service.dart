// lib/services/voice_bgm_service.dart
//
// Shabdika 3.0 LIVE — host Background Music for Voice Rooms.
//
// Hosts pick a track from the admin-managed `bgm_tracks` catalog and play it
// during a live session. The audio is mixed into the host's own published
// stream via the Zego media player's aux channel (`enableAux(true)`), so
// EVERY listener and co-host hears the music — not just the device that
// plays it. Microphone audio flows through the normal publish path and is
// untouched: the engine sums mic + aux on the publish side, and the volume
// slider only changes the music level, never the voice level.
//
// One media player lives for the whole room session (lazy-created on first
// play, destroyed when the room closes) and is shared across the app — the
// prebuilt UI kit only uses the audio-effect player, so there is no clash.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:zego_express_engine/zego_express_engine.dart';

import '../data/bgm_catalog.dart';

class VoiceBgmService {
  VoiceBgmService._();
  static final VoiceBgmService instance = VoiceBgmService._();

  ZegoMediaPlayer? _player;
  bool _creating = false;

  /// Current track (null = nothing selected / stopped).
  final ValueNotifier<BgmTrack?> track = ValueNotifier<BgmTrack?>(null);

  /// True while the player is actively playing.
  final ValueNotifier<bool> playing = ValueNotifier<bool>(false);

  /// Music volume 0–200 (Zego scale; 60 ≈ a comfortable bed under speech).
  final ValueNotifier<int> volume = ValueNotifier<int>(60);

  /// Last error string for the UI (null = ok).
  final ValueNotifier<String?> error = ValueNotifier<String?>(null);

  bool get isActive => track.value != null;

  // ── Player lifecycle ──────────────────────────────────────────────────────

  Future<ZegoMediaPlayer?> _ensurePlayer() async {
    if (_player != null) return _player;
    if (_creating) return null;
    _creating = true;
    try {
      final ZegoMediaPlayer? p = await ZegoExpressEngine.instance
          .createMediaPlayer();
      if (p == null) {
        error.value = 'Could not start the music engine';
        return null;
      }
      // Mix into the published stream so the whole room hears the music.
      await p.enableAux(true);
      // Loop until the host stops it.
      await p.enableRepeat(true);
      await p.setVolume(volume.value);
      _player = p;
      return p;
    } catch (e) {
      debugPrint('VoiceBgm: createMediaPlayer failed: $e');
      error.value = 'Music engine unavailable in this room';
      return null;
    } finally {
      _creating = false;
    }
  }

  // ── Playback ──────────────────────────────────────────────────────────────

  /// Loads and plays [t] (or, if [t] is already current and paused, resumes).
  /// Returns true when audio is flowing.
  Future<bool> play(BgmTrack t) async {
    error.value = null;
    final player = await _ensurePlayer();
    if (player == null) return false;
    try {
      if (track.value?.id == t.id) {
        final state = await player.getCurrentState();
        if (state == ZegoMediaPlayerState.Pausing) {
          await player.resume();
          playing.value = true;
          return true;
        }
        if (state == ZegoMediaPlayerState.Playing) {
          playing.value = true;
          return true; // already playing this track — nothing to do
        }
        // NoPlay → restart below.
      }
      // Docs: stop the previous resource before loading a new one.
      await player.stop();
      var load = await player.loadResource(t.url);
      if (load.errorCode != 0 && t.storagePath.isNotEmpty) {
        // Some devices fail a straight network load — download the track
        // through the Supabase SDK and play it from disk instead.
        final local = await _downloadTrackToTemp(t);
        if (local != null) {
          load = await player.loadResource(local);
        }
      }
      if (load.errorCode != 0) {
        error.value = 'Track could not be loaded (code ${load.errorCode})';
        playing.value = false;
        return false;
      }
      await player.start();
      // start() is fire-and-forget — verify the engine really is playing.
      final state = await player.getCurrentState();
      final ok = state == ZegoMediaPlayerState.Playing;
      playing.value = ok;
      if (ok) {
        track.value = t;
      } else {
        error.value = 'Playback did not start — try another track';
      }
      return ok;
    } catch (e) {
      debugPrint('VoiceBgm: play failed: $e');
      error.value = 'Playback failed — try another track';
      playing.value = false;
      return false;
    }
  }

  /// Downloads a catalog track to a temp file so the media player can load
  /// it from disk when a straight network load fails on the device.
  Future<String?> _downloadTrackToTemp(BgmTrack t) async {
    try {
      final data = await Supabase.instance.client.storage
          .from('post_media')
          .download(t.storagePath);
      final dir = await getTemporaryDirectory();
      final safeId = t.id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      final file = File('${dir.path}/bgm_$safeId.mp3');
      await file.writeAsBytes(data, flush: true);
      return file.path;
    } catch (e) {
      debugPrint('VoiceBgm: download fallback failed: $e');
      return null;
    }
  }

  /// Plays a music file the host picked from their own device
  /// (Gallery / Files). Zego's media player accepts local absolute paths
  /// as well as network URLs, so the picked file plays straight from disk
  /// and is mixed into the room exactly like a catalog track — nothing is
  /// uploaded anywhere.
  Future<bool> playLocal(String displayName, String filePath) async {
    return play(BgmTrack(
      id: 'device:$filePath',
      title: displayName,
      category: 'Device',
      url: filePath,
      storagePath: '',
      createdAt: DateTime.now().toUtc(),
    ));
  }

  Future<void> pause() async {
    final p = _player;
    if (p == null) return;
    try {
      await p.pause();
      final state = await p.getCurrentState();
      playing.value = state == ZegoMediaPlayerState.Playing;
    } catch (_) {}
  }

  Future<void> resume() async {
    final p = _player;
    if (p == null || track.value == null) return;
    try {
      await p.resume();
      final state = await p.getCurrentState();
      playing.value = state == ZegoMediaPlayerState.Playing;
    } catch (_) {}
  }

  /// Stops playback and clears the selection (player is kept for reuse).
  Future<void> stop() async {
    final p = _player;
    try {
      if (p != null) await p.stop();
    } catch (_) {}
    playing.value = false;
    track.value = null;
  }

  // ── Volume ────────────────────────────────────────────────────────────────

  /// 0–200 (Zego scale). Affects both what the room hears and the host's
  /// local preview; the microphone level is completely separate.
  Future<void> setVolume(int v) async {
    final clamped = v.clamp(0, 200);
    volume.value = clamped;
    final p = _player;
    if (p == null) return;
    try {
      await p.setVolume(clamped);
    } catch (_) {}
  }

  // ── Room teardown ─────────────────────────────────────────────────────────

  /// Called when the room screen is disposed — stops music and frees the
  /// native player so the next session starts clean.
  Future<void> handleRoomClosed() async {
    final p = _player;
    _player = null;
    playing.value = false;
    track.value = null;
    error.value = null;
    if (p != null) {
      try {
        await p.stop();
      } catch (_) {}
      try {
        await ZegoExpressEngine.instance.destroyMediaPlayer(p);
      } catch (_) {}
    }
  }
}
