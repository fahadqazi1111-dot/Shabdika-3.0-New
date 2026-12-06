// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:ffmpeg_kit_flutter_new_video/statistics.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/post_model.dart';

/// What stage of the save pipeline is running right now (drives the UI).
enum ReelDownloadPhase { downloading, watermarking, saving }

/// Thrown for every failure — [message] is safe to show to the user (English).
class ReelDownloadException implements Exception {
  final String message;
  ReelDownloadException(this.message);
  @override
  String toString() => message;
}

/// Task 49 — saves a Byte to the phone's gallery with a TikTok-style
/// Shabdika watermark ALWAYS burned into the video, with live progress.
///
/// Pipeline (progress is reported across the WHOLE job):
///   0–70 %   stream the reel MP4 to a temp file (byte-accurate progress)
///   70–92 %  ffmpeg burns the watermark (progress from encoder statistics)
///   92–100 % `Gal.putVideo` saves it into the device gallery ("Shabdika" album)
///
/// The watermark is MANDATORY — never skipped. ffmpeg tries encoders in
/// order (libopenh264 → libx264 → mpeg4, the last one ships in every
/// FFmpegKit build) until one succeeds. If all of them fail the download
/// FAILS with an error instead of saving an un-watermarked copy.
class ReelDownloadService {
  ReelDownloadService._();
  static final ReelDownloadService instance = ReelDownloadService._();

  static const String albumName = 'Shabdika';
  static const String _wmAsset = 'assets/images/watermark.png';

  /// Downloads [post]'s Byte and saves it watermarked to the gallery.
  /// Reports overall progress (0.0–1.0; a negative value = indeterminate)
  /// through [onProgress] a few times per second.
  Future<void> download(
    PostModel post, {
    void Function(double progress, ReelDownloadPhase phase)? onProgress,
  }) async {
    void report(double p, ReelDownloadPhase ph) {
      if (onProgress != null) onProgress(p, ph);
    }

    final url = post.videoUrl;
    if (url == null || url.isEmpty) {
      throw ReelDownloadException('This Byte has no video link');
    }

    final tmp = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final rawPath = '${tmp.path}/reel_raw_$stamp.mp4';
    final wmPath = '${tmp.path}/shabdika_wm_$stamp.png';
    final outPath = '${tmp.path}/reel_wm_$stamp.mp4';

    try {
      // ── 0. Make sure we may write into the gallery before doing any work ──
      report(0.0, ReelDownloadPhase.downloading);
      try {
        if (!await Gal.hasAccess(toAlbum: true)) {
          await Gal.requestAccess(toAlbum: true);
        }
      } catch (_) {/* putVideo will surface a real error if it still fails */}

      // ── 1. Stream the video to a temp file (never loads the MP4 in RAM) ──
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(url));
        final resp =
            await client.send(req).timeout(const Duration(minutes: 5));
        if (resp.statusCode != 200) {
          throw ReelDownloadException(
              'Video download failed (HTTP ${resp.statusCode})');
        }
        final total = resp.contentLength ?? -1;
        final sink = File(rawPath).openWrite();
        int received = 0;
        var lastEmit = DateTime.now();
        try {
          await for (final chunk in resp.stream) {
            sink.add(chunk);
            received += chunk.length;
            final now = DateTime.now();
            if (total > 0) {
              if (now.isAfter(lastEmit.add(const Duration(milliseconds: 150)))) {
                lastEmit = now;
                report(0.70 * received / total, ReelDownloadPhase.downloading);
              }
            } else if (now
                .isAfter(lastEmit.add(const Duration(milliseconds: 400)))) {
              lastEmit = now;
              report(-1, ReelDownloadPhase.downloading);
            }
          }
          await sink.flush();
          await sink.close();
        } catch (e) {
          try {
            await sink.close();
          } catch (_) {}
          rethrow;
        }
      } finally {
        client.close();
      }
      final raw = File(rawPath);
      if (!raw.existsSync() || raw.lengthSync() < 2048) {
        throw ReelDownloadException(
            'Video download failed — please check your internet');
      }
      report(0.70, ReelDownloadPhase.watermarking);

      // ── 2. Materialise the watermark asset ──
      final wmData = await rootBundle.load(_wmAsset);
      await File(wmPath).writeAsBytes(
        wmData.buffer.asUint8List(wmData.offsetInBytes, wmData.lengthInBytes),
        flush: true,
      );

      // ── 3. Probe the duration once (makes the burn progress accurate) ──
      double? durationSec;
      try {
        final session = await FFprobeKit.getMediaInformation(rawPath);
        final d = session.getMediaInformation()?.getDuration();
        if (d != null) durationSec = double.tryParse(d);
      } catch (_) {
        durationSec = null; // fall back to indeterminate burn progress
      }

      // ── 4. Burn the watermark — MANDATORY, encoder fallback chain ──
      // Shabdika 3.0 — the creator's @username is burned bottom-right while
      // the Shabdika logo stays bottom-left (TikTok-style branding).
      final username = _sanitizeUsername(post.authorUsername ?? post.authorName);
      bool burned = false;
      Object? lastError;
      for (final encoder in const ['libopenh264', 'libx264', 'mpeg4']) {
        try {
          if (await _burnWithEncoder(
            rawPath: rawPath,
            wmPath: wmPath,
            outPath: outPath,
            encoder: encoder,
            durationSec: durationSec,
            username: username,
            onProgress: (p) => report(p, ReelDownloadPhase.watermarking),
          )) {
            burned = true;
            break;
          }
          print('ReelDownload: encoder $encoder failed, trying next…');
        } catch (e) {
          lastError = e;
          print('ReelDownload: encoder $encoder threw $e');
        }
        final partial = File(outPath);
        if (partial.existsSync()) partial.deleteSync();
      }
      if (!burned && username != null) {
        // One retry WITHOUT the username text (drawtext/fonts can fail on
        // some devices) — the Shabdika watermark alone still burns in.
        print('ReelDownload: retrying watermark burn without username');
        for (final encoder in const ['libopenh264', 'libx264', 'mpeg4']) {
          try {
            if (await _burnWithEncoder(
              rawPath: rawPath,
              wmPath: wmPath,
              outPath: outPath,
              encoder: encoder,
              durationSec: durationSec,
              username: null,
              onProgress: (p) => report(p, ReelDownloadPhase.watermarking),
            )) {
              burned = true;
              break;
            }
          } catch (e) {
            lastError = e;
          }
          final partial = File(outPath);
          if (partial.existsSync()) partial.deleteSync();
        }
      }
      if (!burned) {
        print('ReelDownload: ALL encoders failed — last error: $lastError');
        // Task 51: keep the short detail in the message so a single
        // screenshot of the failure pill tells us which stage/encoder died.
        final detail = lastError?.toString() ?? 'all encoders failed';
        final short = detail.length > 90 ? detail.substring(0, 90) : detail;
        throw ReelDownloadException(
            "Couldn't process the video with the watermark — please try again ($short)");
      }
      report(0.92, ReelDownloadPhase.watermarking);

      // ── 5. Save to the device gallery ──
      report(0.94, ReelDownloadPhase.saving);
      try {
        await Gal.putVideo(outPath, album: albumName);
      } on GalException catch (e) {
        throw ReelDownloadException(_galMessage(e));
      } catch (e) {
        print('ReelDownload: Gal.putVideo failed: $e');
        throw ReelDownloadException('Could not save to your gallery');
      }
      report(1.0, ReelDownloadPhase.saving);
    } on ReelDownloadException {
      rethrow;
    } catch (e) {
      print('ReelDownload: download failed: $e');
      throw ReelDownloadException('Download failed — please try again');
    } finally {
      for (final p in [rawPath, wmPath, outPath]) {
        try {
          final f = File(p);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// Burns the watermark with [encoder]; true when the output file is valid.
  /// Runs ffmpeg asynchronously and maps encoder statistics to 0.70–0.92.
  /// [username] (already sanitized) is drawn bottom-right via drawtext.
  Future<bool> _burnWithEncoder({
    required String rawPath,
    required String wmPath,
    required String outPath,
    required String encoder,
    required double? durationSec,
    required String? username,
    required void Function(double progress) onProgress,
  }) async {
    // Task 52 — cute ANIMATED watermark: the pill (logo + "Shabdika" + gold
    // heart) gently floats — an organic bob + sway driven by two sin() waves
    // with different periods (Lissajous drift). The expressions are written
    // comma-free so the filter-graph parser can never split them; x/y are
    // evaluated per frame by default (overlay eval=frame), so the watermark
    // really MOVES. Bottom-left keeps the Byte's right-side action rail clear.
    //
    // Shabdika 3.0 — the creator's @username sits bottom-right in a small,
    // professional TikTok-style type with a subtle shadow. drawtext uses the
    // device's Roboto Regular (present on every Android build).
    final usernameFilter = username != null && username.isNotEmpty
        ? ";[v1]drawtext=fontfile=/system/fonts/Roboto-Regular.ttf:"
            "text='@$username':fontcolor=white@0.88:fontsize=h/32:"
            "x=w-tw-28:y=H-th-40:shadowx=2:shadowy=2:"
            "shadowcolor=black@0.45[vout]"
        : ';[v1]null[vout]';

    final cmd = '-y -i "$rawPath" -i "$wmPath" '
        '-filter_complex '
        '"[1:v]scale=iw*0.26:-1[wm];[0:v][wm]overlay=x=28+6*sin(t*2*PI/4.4):'
        'y=H-h-44-12*abs(sin(t*2*PI/3.4)):format=auto[v1]$usernameFilter" '
        '-map "[vout]" -map 0:a? '
        '-c:v $encoder -b:v 3500k -pix_fmt yuv420p -c:a copy '
        '-movflags +faststart "$outPath"';

    final done = Completer<bool>();
    await FFmpegKit.executeAsync(
      cmd,
      (session) async {
        if (done.isCompleted) return;
        try {
          final rc = await session.getReturnCode();
          final ok = ReturnCode.isSuccess(rc);
          if (ok) {
            final out = File(outPath);
            done.complete(out.existsSync() && out.lengthSync() > 2048);
          } else {
            done.complete(false);
          }
        } catch (e) {
          done.complete(false);
        }
      },
      null,
      (Statistics stats) {
        if (durationSec == null || durationSec <= 0) return;
        final processed = stats.getTime() / 1000.0;
        final frac = (processed / durationSec).clamp(0.0, 1.0);
        onProgress(0.70 + 0.22 * frac);
      },
    );
    return done.future.timeout(
      const Duration(minutes: 6),
      onTimeout: () => false,
    );
  }

  /// Keeps only safe drawtext characters (letters, digits, dot, underscore)
  /// and strips '@' prefixes / whitespace — usernames render as @<safe>.
  String? _sanitizeUsername(String raw) {
    final cleaned = raw
        .trim()
        .replaceFirst('@', '')
        .replaceAll(RegExp(r"[^A-Za-z0-9._]"), '');
    if (cleaned.isEmpty) return null;
    return cleaned.length > 24 ? cleaned.substring(0, 24) : cleaned;
  }

  String _galMessage(GalException e) {
    switch (e.type) {
      case GalExceptionType.accessDenied:
        return 'Gallery permission denied — allow access in Settings';
      case GalExceptionType.notEnoughSpace:
        return 'Not enough storage space on your phone';
      case GalExceptionType.notSupportedFormat:
        return 'This video format is not supported';
      case GalExceptionType.unexpected:
        return 'Could not save to your gallery';
    }
  }
}
