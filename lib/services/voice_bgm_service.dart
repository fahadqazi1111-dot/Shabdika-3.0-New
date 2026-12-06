// lib/services/voice_bgm_service.dart
//
// Shabdika 3.0 LIVE — host Background Music for Voice Rooms.
//
// Hosts pick a track from the admin-managed `bgm_tracks` catalog or any file
// on their device and play it during a live session. The audio is mixed into
// the host's own published stream via the Zego media player's aux channel
// (`enableAux(true)`), so EVERY listener and co-host hears the music — not
// just the device that plays it. Microphone audio flows through the normal
// publish path and is untouched: the engine sums mic + aux on the publish
// side, and the volume slider only changes the music level, never the voice.
//
// ── Why tracks failed to load (Zego error 1008005) ──────────────────────────
// Zego's media player returns 1008005 (MediaPlayerFileFormatError) when it
// cannot fetch/parse the resource: its network stack is far less tolerant
// than a browser (slow mobile networks, CDN quirks) and it only plays a
// small set of audio formats (mp3 / m4a / aac / wav / flac / ogg-vorbis).
// Device-picked files are often opus / amr / wma / webm — all unsupported.
//
// The fix loads EVERY track from a validated LOCAL file and never asks the
// Zego player to touch the network:
//   1. Catalog track → downloaded to a stable cache path (size-validated).
//      Device file → copied to cache with a clean ASCII name (content://
//      paths, spaces and unicode names break the native loader).
//   2. If the extension is outside the supported set the file is transcoded
//      to a clean AAC .m4a (44.1 kHz stereo) with FFmpeg.
//   3. loadResource(local) — the supported path.
//   4. Fallback A: transcode + reload (handles mislabeled extensions).
//   5. Fallback B: loadResourceFromMediaData(bytes) — bypasses path probing
//      entirely and always works for decodable audio.
// One media player lives for the whole room session (lazy-created on first
// play, destroyed when the room closes).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:zego_express_engine/zego_express_engine.dart';

import '../data/bgm_catalog.dart';

class VoiceBgmService {
  VoiceBgmService._();
  static final VoiceBgmService instance = VoiceBgmService._();

  ZegoMediaPlayer? _player;
  bool _creating = false;

  /// Extensions the Zego media player decodes natively. Anything else is
  /// transcoded to AAC before loading.
  static const _supportedExtensions = [
    'mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg',
  ];

  /// Current track (null = nothing selected / stopped).
  final ValueNotifier<BgmTrack?> track = ValueNotifier<BgmTrack?>(null);

  /// True while the player is actively playing.
  final ValueNotifier<bool> playing = ValueNotifier<bool>(false);

  /// True while the track is being fetched/converted before playback.
  final ValueNotifier<bool> preparing = ValueNotifier<bool>(false);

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

  // ── Local file resolution ─────────────────────────────────────────────────

  /// Directory that holds the downloaded/converted copies.
  Future<Directory> _cacheDir() async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/bgm_room_cache');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Returns a clean local path for [t]:
  ///  • device pick  → sanitized copy in cache (always)
  ///  • catalog track → stable cache path, downloaded once (reused forever)
  /// Returns null (with [error] set) when nothing usable could be produced.
  Future<String?> _resolveLocalFile(BgmTrack t) async {
    final isDevice = t.id.startsWith('device:');
    final dir = await _cacheDir();

    if (isDevice) {
      final src = t.url;
      if (src.isEmpty || !File(src).existsSync()) {
        error.value = 'That file is no longer available on this device';
        return null;
      }
      final f = File(src);
      if (f.lengthSync() < 512) {
        error.value = 'That file looks empty — pick another audio file';
        return null;
      }
      final ext = _extOf(src) ?? 'audio';
      // ASCII-only name — unicode/spaces in picked file names break the
      // native path handling on some devices. A deterministic hash keeps
      // the copy (and its converted sibling) cacheable across replays.
      final hash = (src.hashCode.abs() % 1000000000).toString();
      final destFile = File('${dir.path}/device_$hash.$ext');
      if (destFile.existsSync() &&
          destFile.lengthSync() == f.lengthSync()) {
        return destFile.path;
      }
      try {
        await f.copy(destFile.path);
        return destFile.path;
      } catch (e) {
        debugPrint('VoiceBgm: device copy failed: $e');
        error.value = 'Could not read that audio file';
        return null;
      }
    }

    // ── Catalog track: reuse a previously downloaded copy when present.
    final safeId = t.id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final ext = _extOf(t.url) ?? 'mp3';
    final cached = '${dir.path}/bgm_$safeId.$ext';
    final cachedFile = File(cached);
    if (cachedFile.existsSync() && cachedFile.lengthSync() > 10240) {
      return cached;
    }

    final data = await _downloadTrackBytes(t);
    if (data == null || data.length < 1024) {
      error.value = 'Could not download this track — check your connection';
      return null;
    }
    try {
      await cachedFile.writeAsBytes(data, flush: true);
      return cached;
    } catch (e) {
      debugPrint('VoiceBgm: cache write failed: $e');
      error.value = 'Could not save this track locally';
      return null;
    }
  }

  String? _extOf(String path) {
    final clean = path.split('?').first.split('#').first;
    final dot = clean.lastIndexOf('.');
    if (dot < 0 || dot == clean.length - 1) return null;
    return clean.substring(dot + 1).toLowerCase();
  }

  /// Downloads a catalog track — first a plain HTTP GET of the public URL,
  /// then (if that fails) the authenticated Supabase Storage download.
  Future<Uint8List?> _downloadTrackBytes(BgmTrack t) async {
    // 1) Direct HTTP (public bucket) — streams efficiently on mobile.
    try {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 15);
      final req = await client.getUrl(Uri.parse(t.url));
      final resp = await req.close();
      if (resp.statusCode == 200) {
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp) {
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        client.close(force: true);
        if (bytes.length > 1024) return bytes;
      } else {
        client.close(force: true);
      }
    } catch (e) {
      debugPrint('VoiceBgm: http download failed: $e');
    }
    // 2) Authenticated Supabase download (works even when the bucket is not
    //    public or Cloudflare interferes with raw GETs).
    try {
      final data = await Supabase.instance.client.storage
          .from('post_media')
          .download(t.storagePath);
      if (data.isNotEmpty) return Uint8List.fromList(data);
    } catch (e) {
      debugPrint('VoiceBgm: supabase download failed: $e');
    }
    return null;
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

      preparing.value = true;
      final String activePath;
      try {
        final resolved = await _resolveLocalFile(t);
        if (resolved == null) {
          preparing.value = false;
          playing.value = false;
          return false;
        }
        // Unsupported container (opus/amr/wma/webm/…)? Convert up-front so
        // the Zego player only ever sees a format it understands.
        activePath = await _prepareFormat(resolved);
      } finally {
        preparing.value = false;
      }

      var load = await player.loadResource(activePath);
      if (load.errorCode != 0) {
        debugPrint(
            'VoiceBgm: loadResource(${_shortPath(activePath)}) failed '
            'code=${load.errorCode}');
        // Fallback A — rebuild the file as a clean AAC .m4a and retry
        // (fixes mislabeled extensions and odd encodings). Skipped when the
        // active file is already a conversion product.
        final converted = activePath.endsWith('_cv.m4a')
            ? null
            : await _transcodeToM4a(activePath, force: true);
        if (converted != null && converted != activePath) {
          await player.stop();
          load = await player.loadResource(converted);
          if (load.errorCode == 0) {
            return await _startAndVerify(player, t);
          }
          debugPrint('VoiceBgm: converted load failed code=${load.errorCode}');
        }
        // Fallback B — hand the raw bytes to the engine; this bypasses all
        // file-path probing and works for every decodable source.
        final bytesPath = converted ?? activePath;
        try {
          final bytes = await File(bytesPath).readAsBytes();
          await player.stop();
          load = await player.loadResourceFromMediaData(bytes, 0);
          debugPrint('VoiceBgm: mediaData load code=${load.errorCode}');
        } catch (e) {
          debugPrint('VoiceBgm: mediaData fallback failed: $e');
        }
      }
      if (load.errorCode != 0) {
        playing.value = false;
        error.value = _friendlyLoadError(load.errorCode);
        return false;
      }
      return await _startAndVerify(player, t);
    } catch (e) {
      debugPrint('VoiceBgm: play failed: $e');
      error.value = 'Playback failed — try another track';
      playing.value = false;
      return false;
    }
  }

  /// Calls start() and verifies the engine really is playing.
  Future<bool> _startAndVerify(ZegoMediaPlayer player, BgmTrack t) async {
    await player.start();
    final state = await player.getCurrentState();
    final ok = state == ZegoMediaPlayerState.Playing;
    playing.value = ok;
    if (ok) {
      track.value = t;
      error.value = null;
    } else {
      error.value = 'Playback did not start — try another track';
    }
    return ok;
  }

  /// Converts files whose extension is outside Zego's supported set to a
  /// clean AAC .m4a. Supported formats pass through untouched (fast path).
  Future<String> _prepareFormat(String path) async {
    final ext = _extOf(path);
    if (ext != null && _supportedExtensions.contains(ext)) return path;
    final converted = await _transcodeToM4a(path, force: false);
    return converted ?? path;
  }

  /// FFmpeg conversion to AAC 44.1 kHz stereo .m4a. The result is cached so
  /// a track is converted only once. Returns null on failure.
  Future<String?> _transcodeToM4a(String path, {required bool force}) async {
    final src = File(path);
    if (!src.existsSync() || src.lengthSync() < 512) return null;
    final out = '${src.path._withoutExt()}_cv.m4a';
    final outFile = File(out);
    if (!force && outFile.existsSync() && outFile.lengthSync() > 10240) {
      return out;
    }
    try {
      final session = await FFmpegKit.execute(
          '-y -i "${src.path}" -vn -c:a aac -b:a 160k -ar 44100 -ac 2 "$out"');
      final code = await session.getReturnCode();
      if (ReturnCode.isSuccess(code) &&
          outFile.existsSync() &&
          outFile.lengthSync() > 10240) {
        debugPrint('VoiceBgm: transcoded ${_shortPath(path)} → ${_shortPath(out)}');
        return out;
      }
      debugPrint('VoiceBgm: transcode failed code=$code');
      try {
        if (outFile.existsSync()) outFile.deleteSync();
      } catch (_) {}
      return null;
    } catch (e) {
      debugPrint('VoiceBgm: transcode error: $e');
      return null;
    }
  }

  String _shortPath(String p) =>
      p.length > 48 ? '…${p.substring(p.length - 40)}' : p;

  /// Human-friendly message for a Zego load error code.
  String _friendlyLoadError(int code) {
    switch (code) {
      case 1008005:
        return 'This audio format is not supported (code 1008005) — try an MP3 or M4A file';
      case 1008006:
        return 'The track file could not be found (code 1008006)';
      case 1008007:
        return 'The track file appears to be corrupted (code 1008007)';
      case 1008008:
        return 'The track has no playable audio stream (code 1008008)';
      case 1008010:
        return 'The track could not be parsed (code 1008010)';
      case 1008003:
        return 'Music engine is missing its resource path (code 1008003)';
      default:
        return 'Track could not be loaded (code $code) — try another one';
    }
  }

  /// Plays a music file the host picked from their own device
  /// (Gallery / Files). The file is copied into the app cache under a clean
  /// ASCII name and mixed into the room exactly like a catalog track —
  /// nothing is uploaded anywhere.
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
    error.value = null;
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
  /// native player so the next session starts clean, and sweeps stale cache
  /// copies (older than 24 h).
  Future<void> handleRoomClosed() async {
    final p = _player;
    _player = null;
    playing.value = false;
    preparing.value = false;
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
    unawaited(_sweepCache());
  }

  /// Deletes cache copies older than 24 h so long podcast sessions never
  /// accumulate hundreds of downloads.
  Future<void> _sweepCache() async {
    try {
      final dir = await _cacheDir();
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      for (final f in dir.listSync()) {
        if (f is File) {
          try {
            if (f.statSync().modified.isBefore(cutoff)) f.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}

extension on String {
  /// `/a/b/file.mp3` → `/a/b/file`
  String _withoutExt() {
    final dot = lastIndexOf('.');
    final slash = lastIndexOf('/');
    return (dot > slash && dot > 0) ? substring(0, dot) : this;
  }
}
