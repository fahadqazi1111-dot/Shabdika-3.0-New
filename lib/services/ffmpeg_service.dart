// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:path_provider/path_provider.dart';

class FFmpegService {
  static final FFmpegService _instance = FFmpegService._internal();
  factory FFmpegService() => _instance;
  FFmpegService._internal();

  bool _isProcessing = false;

  // ── Shabdika 3.0 LIVE — video helpers for the recording pipeline ──────────

  /// Fast container-level trim of the first [seconds] of a video (stream copy,
  /// no re-encode — instant even for large cloud recordings).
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
      return ReturnCode.isSuccess(code) && await File(outputPath).exists();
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
