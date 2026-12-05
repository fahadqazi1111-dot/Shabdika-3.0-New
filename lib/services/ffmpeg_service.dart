// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:path_provider/path_provider.dart';

/// One host clip of a recorded live session.
///
/// [offsetSec] is the clip's start on the session timeline (0 = the moment the
/// main host pressed Record). [audioOnly] clips (camera was off) contribute
/// audio only — they get no grid cell.
class LiveChunkInput {
  final String path;
  final double offsetSec;
  final bool audioOnly;

  const LiveChunkInput({
    required this.path,
    required this.offsetSec,
    this.audioOnly = false,
  });
}

class FFmpegService {
  static final FFmpegService _instance = FFmpegService._internal();
  factory FFmpegService() => _instance;
  FFmpegService._internal();

  bool _isProcessing = false;

  // ── Shabdika 3.0 LIVE — video helpers for the recording pipeline ──────────

  /// Duration of a media file in seconds (0 when it cannot be probed).
  Future<int> probeDurationSeconds(String path) async {
    try {
      final session = await FFprobeKit.getMediaInformation(path);
      final info = await session.getMediaInformation();
      final ms = double.tryParse(info?.getDuration() ?? '');
      if (ms == null) return 0;
      return (ms / 1000).round();
    } catch (e) {
      print('FFmpeg: probeDurationSeconds failed: $e');
      return 0;
    }
  }

  /// Merges the per-host clips of one live session into the final grid video.
  ///
  /// Layout mirrors the live room exactly:
  ///   1 host  → full frame · 2 hosts → full-width halves (top/bottom)
  ///   3 hosts → 2x2 grid, bottom-right empty · 4 hosts → 2x2 grid
  /// Audio-only clips are mixed into the soundtrack without a cell.
  ///
  /// Every clip is aligned on the session timeline via [LiveChunkInput.
  /// offsetSec]: video gets a black lead-in, audio gets silence lead-in, so
  /// all hosts stay in perfect sync regardless of when they joined.
  ///
  /// IMPORTANT: the inputs are raw camera/mic captures — the merged file can
  /// never contain app UI, buttons or comments by construction.
  ///
  /// [maxSeconds] caps the output length (the admin-configured in-app
  /// portion); pass null to keep everything (the full YouTube episode).
  ///
  /// Filter graph (validated on FFmpeg 7.1 — the app bundles 7.1.1):
  ///  video: scale→pad→setsar→fps→tpad(lead)→tpad(clone tail)→setpts
  ///  audio: aresample→stereo→adelay(lead silence)→apad
  ///  grid:  xstack (fill=black) · mix: amix(normalize=0)
  Future<bool> mergeLiveGrid({
    required List<LiveChunkInput> chunks,
    required String outputPath,
    int outW = 720,
    int outH = 1280,
    int? maxSeconds,
  }) async {
    if (_isProcessing) return false;
    if (chunks.isEmpty) return false;
    _isProcessing = true;
    try {
      final videoChunks =
          chunks.where((c) => !c.audioOnly).toList();

      // Cell geometry per the live-room grid.
      int cellW = outW, cellH = outH;
      String? layout;
      if (videoChunks.length == 2) {
        cellW = outW;
        cellH = outH ~/ 2;
        layout = '0_0|0_h0';
      } else if (videoChunks.length >= 3) {
        cellW = outW ~/ 2;
        cellH = outH ~/ 2;
        layout = videoChunks.length == 3
            ? '0_0|w0_0|0_h0'
            : '0_0|w0_0|0_h0|w0_h0';
      }

      final chains = <String>[];
      final videoLabels = <String>[];
      final audioLabels = <String>[];
      int vIdx = 0;
      int aIdx = 0;
      for (var i = 0; i < chunks.length; i++) {
        final c = chunks[i];
        final off = c.offsetSec < 0 ? 0.0 : c.offsetSec;
        if (!c.audioOnly) {
          chains.add(
              '[$i:v]scale=$cellW:$cellH:force_original_aspect_ratio=decrease,'
              'pad=$cellW:$cellH:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=15,'
              'tpad=start_mode=add:start_duration=$off,'
              'tpad=stop_mode=clone:stop_duration=7200,'
              'setpts=PTS-STARTPTS[v$vIdx]');
          videoLabels.add('[v$vIdx]');
          vIdx++;
        }
        chains.add(
            '[$i:a]aresample=44100,'
            'aformat=sample_fmts=fltp:channel_layouts=stereo,'
            'adelay=${(off * 1000).round()}:all=1,apad[a$aIdx]');
        audioLabels.add('[a$aIdx]');
        aIdx++;
      }

      // Compose the video output.
      if (videoChunks.length >= 2) {
        chains.add('${videoLabels.join()}'
            'xstack=inputs=${videoChunks.length}:layout=$layout:fill=black[vout]');
      } else if (videoChunks.length == 1) {
        chains.add('${videoLabels.first}null[vout]');
      } else {
        // No camera on anywhere — black video with the mixed soundtrack.
        chains.add('color=black:s=$outW:$outH:r=15[bg]');
        chains.add('[bg]null[vout]');
      }

      // Compose the audio output.
      if (audioLabels.length == 1) {
        chains.add('${audioLabels.first}anull[aout]');
      } else {
        chains.add('${audioLabels.join()}'
            'amix=inputs=${audioLabels.length}:duration=longest:'
            'dropout_transition=0:normalize=0[aout]');
      }

      final filter = chains.join(';');
      final trimArg =
          (maxSeconds != null && maxSeconds > 0) ? '-t $maxSeconds ' : '';

      // Encoder ladder — libx264 when present, then openh264, then the
      // always-available native mpeg4 encoder.
      final encoders = [
        '-c:v libx264 -preset ultrafast -b:v 1600k',
        '-c:v libopenh264 -b:v 1600k',
        '-c:v mpeg4 -b:v 1800k',
      ];
      for (final enc in encoders) {
        final command = '-y ${chunks.map((c) => '-i "${c.path}"').join(' ')} '
            '-filter_complex "$filter" '
            '-map "[vout]" -map "[aout]" -r 15 $enc -pix_fmt yuv420p '
            '-c:a aac -b:a 96k -ar 44100 '
            '-movflags +faststart $trimArg"$outputPath"';
        print('FFmpeg: mergeLiveGrid → ${videoChunks.length} video / '
            '${chunks.length - videoChunks.length} audio-only clips');
        final session = await FFmpegKit.execute(command);
        final code = await session.getReturnCode();
        if (ReturnCode.isSuccess(code) &&
            await File(outputPath).exists() &&
            await File(outputPath).length() > 0) {
          return true;
        }
        final logs = (await session.getAllLogsAsString()) ?? '';
        print('FFmpeg: merge attempt failed ($enc): '
            '${logs.length > 600 ? logs.substring(logs.length - 600) : logs}');
      }
      return false;
    } catch (e) {
      print('FFmpeg: mergeLiveGrid failed: $e');
      return false;
    } finally {
      _isProcessing = false;
    }
  }

  /// Fast container-level trim of the first [seconds] of a video (stream copy,
  /// no re-encode — instant even for large recordings).
  Future<bool> trimVideoCopy(String inputPath, String outputPath, int seconds) async {
    if (_isProcessing) return false;
    _isProcessing = true;
    try {
      // Try a copy first (fast, exact bitrate). Some encodings shift keyframes
      // slightly — acceptable for the in-app preview portion.
      final command =
          '-y -ss 0 -i "$inputPath" -t $seconds -c copy -movflags +faststart "$outputPath"';
      final session = await FFmpegKit.execute(command);
      final code = await session.getReturnCode();
      return ReturnCode.isSuccess(code) && await File(outputPath).exists() && await File(outputPath).length() > 0;
    } catch (e) {
      print('FFmpeg: trimVideoCopy failed: $e');
      return false;
    } finally {
      _isProcessing = false;
    }
  }

  /// Re-encode trim fallback (slower, always produces a valid MP4).
  Future<bool> trimVideoReencode(String inputPath, String outputPath, int seconds) async {
    if (_isProcessing) return false;
    _isProcessing = true;
    try {
      final encoders = ['libopenh264', 'libx264', 'mpeg4'];
      for (final enc in encoders) {
        final command = '-y -ss 0 -i "$inputPath" -t $seconds '
            '-c:v $enc -preset ultrafast -b:v 1200k -c:a aac -b:a 96k '
            '-movflags +faststart "$outputPath"';
        final session = await FFmpegKit.execute(command);
        final code = await session.getReturnCode();
        if (ReturnCode.isSuccess(code) && await File(outputPath).exists()) {
          return true;
        }
      }
      return false;
    } catch (e) {
      print('FFmpeg: trimVideoReencode failed: $e');
      return false;
    } finally {
      _isProcessing = false;
    }
  }

  /// Grabs a poster frame from a video for the recordings grid.
  Future<String?> videoSnapshot(String videoPath, String outputPath,
      {int atSecond = 1}) async {
    if (_isProcessing) return null;
    _isProcessing = true;
    try {
      final command =
          '-y -ss $atSecond -i "$videoPath" -frames:v 1 -q:v 5 "$outputPath"';
      final session = await FFmpegKit.execute(command);
      final code = await session.getReturnCode();
      if (ReturnCode.isSuccess(code) && await File(outputPath).exists()) {
        return outputPath;
      }
      // Retry at 0s in case the video is shorter than 1s.
      final retry = await FFmpegKit.execute(
          '-y -ss 0 -i "$videoPath" -frames:v 1 -q:v 5 "$outputPath"');
      if (ReturnCode.isSuccess(await retry.getReturnCode()) &&
          await File(outputPath).exists()) {
        return outputPath;
      }
      return null;
    } catch (e) {
      print('FFmpeg: videoSnapshot failed: $e');
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Applies basic noise reduction to an audio file
  Future<String?> applyNoiseReduction(String inputPath) async {
    if (_isProcessing) {
      print("FFmpeg: Already processing another session. Ignoring.");
      return null;
    }
    
    _isProcessing = true;
    try {
      final directory = await getTemporaryDirectory();
      final outputPath = '${directory.path}/nr_${DateTime.now().millisecondsSinceEpoch}.m4a';
      
      // Command for simple noise reduction (highpass + afftdn)
      // Optimized for low memory (-preset superfast -threads 1)
      final command = '-y -i "$inputPath" -af "highpass=f=200, lowpass=f=3000, afftdn=nr=10:nf=-25:tn=1" -preset superfast -threads 1 "$outputPath"';
      
      print("FFmpeg: Executing Noise Reduction...");
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final logs = await session.getLogs();
      
      if (ReturnCode.isSuccess(returnCode)) {
        print("FFmpeg: Noise reduction successful: $outputPath");
        return outputPath;
      } else {
        print("FFmpeg: Noise reduction failed. Code: $returnCode");
        for (var log in logs) { print("FFmpeg Log: ${log.getMessage()}"); }
        return null;
      }
    } catch (e) {
      print("FFmpeg: Error during noise reduction: $e");
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Mixes voice recording with a background music track
  Future<String?> mixBackgroundMusic(String voicePath, String musicPath, {double musicVolume = 0.2}) async {
    if (_isProcessing) {
      print("FFmpeg: Already processing another session. Ignoring.");
      return null;
    }

    _isProcessing = true;
    try {
      final directory = await getTemporaryDirectory();
      final outputPath = '${directory.path}/mixed_${DateTime.now().millisecondsSinceEpoch}.m4a';
      
      // amix=inputs=2:duration=shortest mixes based on shortest track.
      // Optimized for low memory (-preset superfast -threads 1)
      final command = '-y -i "$voicePath" -i "$musicPath" -filter_complex "[0:a]volume=1.0[v];[1:a]volume=$musicVolume[m];[v][m]amix=inputs=2:duration=shortest" -preset superfast -threads 1 "$outputPath"';
      
      print("FFmpeg: Executing Mix...");
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final logs = await session.getLogs();
      
      if (ReturnCode.isSuccess(returnCode)) {
        print("FFmpeg: Mix successful: $outputPath");
        return outputPath;
      } else {
        print("FFmpeg: Mix failed. Code: $returnCode");
        for (var log in logs) { print("FFmpeg Log: ${log.getMessage()}"); }
        return null;
      }
    } catch (e) {
      print("FFmpeg: Error during mix: $e");
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Extreme compression for Base64 storage (32kbps mono)
  Future<String?> compressAudio(String inputPath) async {
    if (_isProcessing) return null;

    _isProcessing = true;
    try {
      final directory = await getTemporaryDirectory();
      final outputPath = '${directory.path}/compressed_${DateTime.now().millisecondsSinceEpoch}.m4a';
      
      // -b:a 32k: Extreme compression for speech
      // -ac 1: Mono (reduces size)
      // -ar 22050: Lower sample rate (sufficient for voice)
      final command = '-y -i "$inputPath" -b:a 32k -ac 1 -ar 22050 -preset superfast -threads 1 "$outputPath"';
      
      print("FFmpeg: Executing Extreme Compression...");
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      
      if (ReturnCode.isSuccess(returnCode)) {
        print("FFmpeg: Compression successful: $outputPath");
        return outputPath;
      }
      return null;
    } catch (e) {
      print("FFmpeg: Error during compression: $e");
      return null;
    } finally {
      _isProcessing = false;
    }
  }
}
