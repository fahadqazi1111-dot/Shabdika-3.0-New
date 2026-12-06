// ignore_for_file: avoid_print

// BGM mixing service — downloads/caches the selected track, then mixes it
// with the user's voice recording using FFmpeg (volumes, loop, fades,
// limiter). Output is an .m4a (AAC) ready to upload like a normal recording.

import 'dart:io';

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:path_provider/path_provider.dart';

import '../data/bgm_catalog.dart';

class BgmMixerService {
  static final BgmMixerService _instance = BgmMixerService._internal();
  factory BgmMixerService() => _instance;
  BgmMixerService._internal();

  bool _isProcessing = false;
  bool get isProcessing => _isProcessing;

  /// Resolves a local music file path for the selection:
  /// - custom local file → returned as-is
  /// - catalog track → downloaded to a cached temp file (once)
  Future<String?> resolveMusicFile(BgmSelection selection,
      {void Function(String status)? onStatus}) async {
    final local = selection.localPath;
    if (local != null && local.isNotEmpty) {
      if (File(local).existsSync()) return local;
      return null;
    }
    final url = selection.url;
    if (url == null || url.isEmpty) return null;

    final cacheDir = await getTemporaryDirectory();
    final bgmDir = Directory('${cacheDir.path}/bgm_cache');
    if (!bgmDir.existsSync()) bgmDir.createSync(recursive: true);

    // Stable cache key from the URL file name (e.g. happy-carefree.mp3)
    final name = url.split('/').last.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final dest = '${bgmDir.path}/$name';
    final f = File(dest);
    if (f.existsSync() && f.lengthSync() > 10000) return dest;

    onStatus?.call('Downloading music...');
    final ok = await _downloadToFile(url, dest);
    return ok ? dest : null;
  }

  Future<bool> _downloadToFile(String url, String destPath) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 20);
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close();
      if (resp.statusCode != 200) {
        print('BgmMixer: download failed ${resp.statusCode} for $url');
        return false;
      }
      final sink = File(destPath).openWrite();
      await resp.pipe(sink);
      await sink.flush();
      await sink.close();
      return File(destPath).lengthSync() > 10000;
    } catch (e) {
      print('BgmMixer: download error: $e');
      try {
        final f = File(destPath);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
      return false;
    } finally {
      client?.close(force: true);
    }
  }

  /// Probes the duration (seconds) of a local audio file.
  Future<int?> probeDurationSec(String path) async {
    ap.AudioPlayer? player;
    try {
      player = ap.AudioPlayer();
      await player.setSource(ap.DeviceFileSource(path));
      final d = await player.getDuration();
      if (d == null || d.inMilliseconds <= 0) return null;
      return d.inMilliseconds ~/ 1000;
    } catch (e) {
      print('BgmMixer: probe error: $e');
      return null;
    } finally {
      try {
        await player?.dispose();
      } catch (_) {}
    }
  }

  /// Mixes the voice recording with the selected background music.
  ///
  /// - Voice volume and music volume come from the mixer sliders (0.0 - 2.0).
  /// - Music automatically loops if it is shorter than the voice recording.
  /// - Gentle fade-in / fade-out on the music channel.
  /// - A limiter on the final bus prevents clipping distortion.
  ///
  /// Returns the mixed .m4a path, or null on failure (caller should fall
  /// back to the original recording).
  Future<String?> mix({
    required String voicePath,
    required BgmSelection selection,
    required int voiceDurationSec,
    void Function(String status)? onStatus,
  }) async {
    if (_isProcessing) {
      print('BgmMixer: already processing, skipping.');
      return null;
    }
    _isProcessing = true;
    String? musicPath;
    try {
      onStatus?.call('Preparing music...');
      musicPath = await resolveMusicFile(selection, onStatus: onStatus);
      if (musicPath == null) {
        print('BgmMixer: could not resolve music file.');
        return null;
      }

      final dir = await getTemporaryDirectory();
      final outputPath =
          '${dir.path}/bgm_mix_${DateTime.now().millisecondsSinceEpoch}.m4a';

      final voiceVol = selection.voiceVolume.clamp(0.0, 2.0).toStringAsFixed(2);
      final musicVol = selection.musicVolume.clamp(0.0, 2.0).toStringAsFixed(2);

      // Decide whether the music needs to loop under the voice.
      // Catalog rows carry their duration in the selection; custom files
      // are probed on the spot.
      int? musicDur;
      if (selection.isCustom) {
        musicDur = await probeDurationSec(musicPath);
      } else {
        musicDur = selection.durationSec > 0 ? selection.durationSec : null;
      }
      final needsLoop = voiceDurationSec > 0 &&
          (musicDur == null || musicDur < voiceDurationSec);
      final loopArg = needsLoop ? '-stream_loop -1 ' : '';

      // Fade-out on the music channel just before the voice ends.
      String musicChain;
      if (voiceDurationSec >= 6) {
        final fadeStart = (voiceDurationSec - 2.5).clamp(0.0, 1e9).toStringAsFixed(1);
        musicChain =
            '[1:a]volume=$musicVol,afade=t=in:st=0:d=0.8,afade=t=out:st=$fadeStart:d=2.5[a1]';
      } else {
        musicChain = '[1:a]volume=$musicVol[a1]';
      }

      final filter =
          '[0:a]volume=$voiceVol[a0];$musicChain;[a0][a1]amix=inputs=2:duration=first:dropout_transition=3:normalize=0,alimiter=limit=0.95[aout]';

      final command = '-y -i "$voicePath" ${loopArg}-i "$musicPath" '
          '-filter_complex "$filter" '
          '-map "[aout]" -c:a aac -b:a 128k -ar 44100 -threads 1 "$outputPath"';

      onStatus?.call('Mixing your voice with music...');
      print('BgmMixer: executing mix (loop=$needsLoop)');
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode)) {
        final out = File(outputPath);
        if (out.existsSync() && out.lengthSync() > 1000) {
          print('BgmMixer: mix success: $outputPath (${out.lengthSync()} bytes)');
          return outputPath;
        }
        print('BgmMixer: mix output missing/too small.');
        return null;
      }

      print('BgmMixer: mix failed. Code: $returnCode');
      final logs = await session.getLogs();
      for (final log in logs.take(12)) {
        print('BgmMixer log: ${log.getMessage()}');
      }
      return null;
    } catch (e) {
      print('BgmMixer: error: $e');
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Task 58 — TikTok-style reel audio mix: merges the reel's recorded
  /// (original) video sound with a selected music track.
  ///
  /// - Video stream is stream-copied (no re-encode — fast, quality-lossless).
  /// - [selection.voiceVolume] scales the ORIGINAL video sound (0.0–2.0).
  /// - [selection.musicVolume] scales the MUSIC (0.0–2.0).
  /// - Music fades out 2.5 s before the video ends and is looped when shorter.
  /// - Limiter keeps the final bus clip-free.
  ///
  /// Returns the mixed .mp4 path, or null on failure (caller falls back to
  /// uploading the untouched video — the reel never blocks on mixing).
  Future<String?> mixReelAudio({
    required String videoPath,
    required BgmSelection selection,
    required int videoDurationSec,
    void Function(String status)? onStatus,
  }) async {
    if (_isProcessing) {
      print('BgmMixer: already processing, skipping reel mix.');
      return null;
    }
    _isProcessing = true;
    try {
      onStatus?.call('Preparing music…');
      final musicPath = await resolveMusicFile(selection, onStatus: onStatus);
      if (musicPath == null) {
        print('BgmMixer: could not resolve reel music file.');
        return null;
      }

      final dir = await getTemporaryDirectory();
      final outputPath =
          '${dir.path}/reel_mix_${DateTime.now().millisecondsSinceEpoch}.mp4';

      final videoVol =
          selection.voiceVolume.clamp(0.0, 2.0).toStringAsFixed(2);
      final musicVol =
          selection.musicVolume.clamp(0.0, 2.0).toStringAsFixed(2);

      // Loop the music when it is shorter than the reel.
      int? musicDur;
      if (selection.isCustom) {
        musicDur = await probeDurationSec(musicPath);
      } else {
        musicDur = selection.durationSec > 0 ? selection.durationSec : null;
      }
      final needsLoop = videoDurationSec > 0 &&
          (musicDur == null || musicDur < videoDurationSec);
      final loopArg = needsLoop ? '-stream_loop -1 ' : '';

      // Fade the music out just before the video ends.
      String musicChain;
      if (videoDurationSec >= 6) {
        final fadeStart =
            (videoDurationSec - 2.5).clamp(0.0, 1e9).toStringAsFixed(1);
        musicChain =
            '[1:a]volume=$musicVol,afade=t=in:st=0:d=0.8,afade=t=out:st=$fadeStart:d=2.5[a1]';
      } else {
        musicChain = '[1:a]volume=$musicVol[a1]';
      }

      final filter =
          '[0:a]volume=$videoVol[a0];$musicChain;[a0][a1]amix=inputs=2:duration=first:dropout_transition=3:normalize=0,alimiter=limit=0.95[aout]';

      final command = '-y -i "$videoPath" ${loopArg}-i "$musicPath" '
          '-filter_complex "$filter" '
          '-map 0:v -map "[aout]" '
          '-c:v copy -c:a aac -b:a 128k -ar 44100 '
          '-shortest "$outputPath"';

      onStatus?.call('Mixing music with your reel…');
      print('BgmMixer: executing reel mix (loop=$needsLoop)');
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();

      if (ReturnCode.isSuccess(returnCode)) {
        final out = File(outputPath);
        if (out.existsSync() && out.lengthSync() > 1000) {
          print('BgmMixer: reel mix success: $outputPath');
          return outputPath;
        }
        print('BgmMixer: reel mix output missing/too small.');
        return null;
      }

      print('BgmMixer: reel mix failed. Code: $returnCode');
      final logs = await session.getLogs();
      for (final log in logs.take(12)) {
        print('BgmMixer reel log: ${log.getMessage()}');
      }
      return null;
    } catch (e) {
      print('BgmMixer reel mix error: $e');
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Best-effort cleanup of old mixed/cached files (call on screen dispose
  /// or app start — keeps temp storage small).
  Future<void> cleanupOldFiles({int maxAgeHours = 24}) async {
    try {
      final dir = await getTemporaryDirectory();
      final cutoff = DateTime.now().subtract(Duration(hours: maxAgeHours));
      for (final d in [dir, Directory('${dir.path}/bgm_cache')]) {
        if (!d.existsSync()) continue;
        for (final f in d.listSync()) {
          if (f is File &&
              (f.path.contains('bgm_mix_') ||
                  f.parent.path.endsWith('bgm_cache'))) {
            final stat = f.statSync();
            if (stat.modified.isBefore(cutoff)) {
              try {
                f.deleteSync();
              } catch (_) {}
            }
          }
        }
      }
    } catch (_) {}
  }
}
