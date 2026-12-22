// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:ffmpeg_kit_flutter_new_video/statistics.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, rootBundle;
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/post_model.dart';
import '../utils/share_caption_util.dart';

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
  static const String _logoAsset = 'assets/images/logo.jpeg';

  /// Shabdika 3.0 — persistent copies of the LAST finished download, kept so
  /// the "Share to other apps" action can hand the REAL watermarked file to
  /// the native share sheet (the gallery save + temp cleanup would otherwise
  /// destroy it). Copies older than a week are cleaned automatically.
  static const String _shareDirName = 'shabdika_shared';
  String? _lastShareFile;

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
      // Keep a persistent copy for the "Share to other apps" action (the
      // finally-block below wipes the temp output right after this).
      await _persistShareCopy(outPath, 'mp4');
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

  /// Shabdika 3.0 — audio posts download as a branded MP4 VIDEO so they
  /// share anywhere exactly like a Byte:
  ///   - post has a cover image → it becomes the static video background
  ///   - no cover image        → the Shabdika logo fills the frame
  ///   - the audio becomes the video's soundtrack
  ///   - the SAME animated Shabdika watermark + @username branding used on
  ///     Byte downloads is burned in (watermark bottom-left, @user bottom-right)
  /// The MP4 lands in the device gallery ("Shabdika" album) like every Byte.
  Future<void> downloadAudioAsVideo(
    PostModel post, {
    void Function(double progress, ReelDownloadPhase phase)? onProgress,
  }) async {
    void report(double p, ReelDownloadPhase ph) {
      if (onProgress != null) onProgress(p, ph);
    }

    final url = post.audioUrl;
    if (url == null || url.isEmpty) {
      throw ReelDownloadException('This audio post has no audio link');
    }

    final tmp = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final ext = url.toLowerCase().contains('.m4a') ? 'm4a' : 'mp3';
    final audioPath = '${tmp.path}/aud_raw_$stamp.$ext';
    final bgPath = '${tmp.path}/aud_bg_$stamp.img';
    final wmPath = '${tmp.path}/shabdika_wm_$stamp.png';
    final outPath = '${tmp.path}/aud_vid_$stamp.mp4';

    try {
      // ── 0. Make sure we may write into the gallery before doing any work ──
      report(0.0, ReelDownloadPhase.downloading);
      try {
        if (!await Gal.hasAccess(toAlbum: true)) {
          await Gal.requestAccess(toAlbum: true);
        }
      } catch (_) {/* putVideo will surface a real error if it still fails */}

      // ── 1. Stream the audio file (0–60 %) ──
      await _downloadToFile(url, audioPath,
          onProgress: (frac) =>
              report(0.60 * frac, ReelDownloadPhase.downloading));
      final audio = File(audioPath);
      if (!audio.existsSync() || audio.lengthSync() < 2048) {
        throw ReelDownloadException(
            'Audio download failed — please check your internet');
      }

      // ── 2. Cover image, or the Shabdika logo as the background (60–70 %) ──
      final cover = post.coverImageUrl;
      var hasBg = false;
      if (cover != null && cover.isNotEmpty) {
        try {
          await _downloadToFile(cover, bgPath, onProgress: (frac) {
            if (frac > 0) {
              report(0.60 + 0.10 * frac, ReelDownloadPhase.downloading);
            }
          });
          hasBg = File(bgPath).existsSync() && File(bgPath).lengthSync() > 128;
        } catch (_) {
          hasBg = false; // fall back to the logo below
        }
      }
      if (!hasBg) {
        await _materializeAsset(_logoAsset, bgPath);
        hasBg = File(bgPath).existsSync();
      }
      if (!hasBg) {
        throw ReelDownloadException('Could not prepare the video background');
      }
      report(0.70, ReelDownloadPhase.watermarking);

      // ── 3. Materialise the watermark asset ──
      await _materializeAsset(_wmAsset, wmPath);

      // ── 4. Compose the MP4 — MANDATORY watermark, encoder fallback chain ──
      double? durationSec;
      try {
        final session = await FFprobeKit.getMediaInformation(audioPath);
        final d = session.getMediaInformation()?.getDuration();
        if (d != null) durationSec = double.tryParse(d);
      } catch (_) {
        durationSec = null; // fall back to indeterminate compose progress
      }

      final username = _sanitizeUsername(post.authorUsername ?? post.authorName);
      bool burned = false;
      Object? lastError;
      for (final encoder in const ['libopenh264', 'libx264', 'mpeg4']) {
        try {
          if (await _composeAudioVideo(
            bgPath: bgPath,
            audioPath: audioPath,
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
          print('AudioVideoDownload: encoder $encoder failed, trying next…');
        } catch (e) {
          lastError = e;
          print('AudioVideoDownload: encoder $encoder threw $e');
        }
        final partial = File(outPath);
        if (partial.existsSync()) partial.deleteSync();
      }
      if (!burned && username != null) {
        // One retry WITHOUT the username text (drawtext/fonts can fail on
        // some devices) — the Shabdika watermark alone still burns in.
        print('AudioVideoDownload: retrying compose without username');
        for (final encoder in const ['libopenh264', 'libx264', 'mpeg4']) {
          try {
            if (await _composeAudioVideo(
              bgPath: bgPath,
              audioPath: audioPath,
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
        final detail = lastError?.toString() ?? 'all encoders failed';
        final short = detail.length > 90 ? detail.substring(0, 90) : detail;
        throw ReelDownloadException(
            "Couldn't create the video from this audio — please try again ($short)");
      }
      report(0.92, ReelDownloadPhase.watermarking);

      // ── 5. Save to the device gallery ──
      report(0.94, ReelDownloadPhase.saving);
      try {
        await Gal.putVideo(outPath, album: albumName);
      } on GalException catch (e) {
        throw ReelDownloadException(_galMessage(e));
      } catch (e) {
        print('AudioVideoDownload: Gal.putVideo failed: $e');
        throw ReelDownloadException('Could not save to your gallery');
      }
      // Keep a persistent copy for the "Share to other apps" action (the
      // finally-block below wipes the temp output right after this).
      await _persistShareCopy(outPath, 'mp4');
      report(1.0, ReelDownloadPhase.saving);
    } on ReelDownloadException {
      rethrow;
    } catch (e) {
      print('AudioVideoDownload: failed: $e');
      throw ReelDownloadException('Download failed — please try again');
    } finally {
      for (final p in [audioPath, bgPath, wmPath, outPath]) {
        try {
          final f = File(p);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// Keeps a persistent copy of the finished watermarked file for the
  /// "Share to other apps" action. The gallery save already succeeded at
  /// this point, so any failure here only disables sharing (never the
  /// download itself). Returns the persistent path (null on failure).
  Future<String?> _persistShareCopy(String srcPath, String ext) async {
    try {
      return await persistShareBytes(await File(srcPath).readAsBytes(), ext);
    } catch (e) {
      print('ReelDownload: persist share copy failed: $e');
      return null;
    }
  }

  /// Shabdika 3.0 rev 14 — mime type of the last persisted share file
  /// ('video/mp4' for Byte/audio saves, 'image/png' for photo/post saves).
  String? _lastShareMime;

  String _mimeForExt(String ext) => switch (ext.toLowerCase()) {
        'png' => 'image/png',
        'jpg' || 'jpeg' => 'image/jpeg',
        'm4a' => 'audio/mp4',
        'aac' => 'audio/aac',
        'mp3' => 'audio/mpeg',
        _ => 'video/mp4',
      };

  /// Rev 14 — byte-based persistent share copy used by the photo/post-PNG
  /// download flows. Same folder, week-pruning and "last share file"
  /// wiring as the file-based copy, so the pill's "Share to other apps"
  /// button works for EVERY download type.
  Future<String?> persistShareBytes(Uint8List bytes, String ext) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/$_shareDirName');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // Safety valve — drop week-old copies from earlier downloads.
      final weekAgo = DateTime.now().subtract(const Duration(days: 7));
      for (final e in dir.listSync()) {
        try {
          if (e is File && e.statSync().modified.isBefore(weekAgo)) {
            e.deleteSync();
          }
        } catch (_) {}
      }
      final dest =
          '${dir.path}/shabdika_${DateTime.now().millisecondsSinceEpoch}.$ext';
      await File(dest).writeAsBytes(bytes, flush: true);
      _lastShareFile = dest;
      _lastShareMime = _mimeForExt(ext);
      return dest;
    } catch (e) {
      print('ReelDownload: persist share bytes failed: $e');
      return null;
    }
  }

  /// Rev 14 — saves [bytes] (PNG/JPEG) into the Shabdika gallery album.
  /// Throws [ReelDownloadException] with the friendly permission message
  /// when photo access is denied.
  Future<void> saveImageToGallery(Uint8List bytes,
      {String name = 'shabdika.png'}) async {
    try {
      if (!await Gal.hasAccess(toAlbum: true)) {
        await Gal.requestAccess(toAlbum: true);
      }
      await Gal.putImageBytes(bytes, album: albumName, name: name);
    } on GalException catch (e) {
      throw ReelDownloadException(_galMessage(e));
    } catch (e) {
      print('ReelDownload: Gal.putImageBytes failed: $e');
      throw ReelDownloadException('Could not save to your gallery');
    }
  }

  /// Shabdika 3.0 rev 14 — photo-post download: fetches the ORIGINAL image
  /// (no re-render), saves it to the Shabdika gallery album AND keeps the
  /// persistent share copy — the exact same flow as Byte downloads, so the
  /// global pill's "Share to other apps" button works for photos too.
  Future<void> downloadImageFile(
    PostModel post, {
    void Function(double fraction, ReelDownloadPhase phase)? onProgress,
  }) async {
    final url = post.coverImageUrl;
    if (url == null || url.isEmpty) {
      throw ReelDownloadException('This photo has no image to download');
    }
    onProgress?.call(0.02, ReelDownloadPhase.downloading);
    final Uint8List bytes;
    try {
      final resp =
          await http.get(Uri.parse(url)).timeout(const Duration(minutes: 3));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        throw ReelDownloadException(
            'Download failed (HTTP ${resp.statusCode})');
      }
      bytes = resp.bodyBytes;
    } on ReelDownloadException {
      rethrow;
    } catch (e) {
      print('ReelDownload: image fetch failed: $e');
      throw ReelDownloadException('Download failed — please try again');
    }
    // Storage URLs often carry no extension — sniff the magic bytes.
    final isJpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
    final ext = isJpeg ? 'jpg' : 'png';
    onProgress?.call(0.5, ReelDownloadPhase.saving);
    await saveImageToGallery(bytes, name: 'shabdika_${post.id}.$ext');
    onProgress?.call(0.92, ReelDownloadPhase.saving);
    await persistShareBytes(bytes, ext);
    onProgress?.call(1.0, ReelDownloadPhase.saving);
  }

  /// Shabdika 3.0 — "Share to other apps": opens the phone's NATIVE share
  /// sheet with the ACTUAL downloaded file (the watermarked MP4 that just
  /// went to the gallery — never a link) plus the auto caption:
  ///   Download Shabdika and follow Shabdika
  ///   <Play Store link on Android / App Store link on iOS>
  ///
  /// Some target apps (Instagram and friends) IGNORE pre-filled captions,
  /// so the caption is ALWAYS copied to the clipboard first — the user can
  /// simply long-press → paste inside those apps.
  /// Returns true when the share sheet was opened.
  Future<bool> shareLastDownload() async {
    final path = _lastShareFile;
    if (path == null || !File(path).existsSync()) {
      throw ReelDownloadException(
          'Nothing ready to share yet — download something first');
    }
    final caption = await ShareCaptionUtil.build();
    // Clipboard FIRST — even if the share sheet is cancelled or the target
    // app drops the caption, the text is already on the clipboard.
    try {
      await Clipboard.setData(ClipboardData(text: caption));
    } catch (e) {
      print('ReelDownload: clipboard copy failed: $e');
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          // Rev 14 — the last download can be a Byte (video/mp4), a saved
          // audio-video (video/mp4) or a photo/post PNG (image/png) — hand
          // the share sheet the mime the file actually has.
          files: [XFile(path, mimeType: _lastShareMime ?? 'video/mp4')],
          text: caption,
        ),
      );
      return true;
    } catch (e) {
      print('ReelDownload: native share failed: $e');
      throw ReelDownloadException(
          "Couldn't open the share sheet — please try again");
    }
  }

  /// Streams [url] to [path] with optional byte-accurate progress.
  Future<void> _downloadToFile(
    String url,
    String path, {
    void Function(double fraction)? onProgress,
  }) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp =
          await client.send(req).timeout(const Duration(minutes: 5));
      if (resp.statusCode != 200) {
        throw ReelDownloadException('Download failed (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? -1;
      final sink = File(path).openWrite();
      int received = 0;
      var lastEmit = DateTime.now();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (onProgress != null) {
            final now = DateTime.now();
            if (total > 0) {
              if (now.isAfter(lastEmit.add(const Duration(milliseconds: 150)))) {
                lastEmit = now;
                onProgress(received / total);
              }
            } else if (now
                .isAfter(lastEmit.add(const Duration(milliseconds: 400)))) {
              lastEmit = now;
              onProgress(-1);
            }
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
  }

  /// Copies a bundled asset to a real file on disk.
  Future<void> _materializeAsset(String asset, String destPath) async {
    final data = await rootBundle.load(asset);
    await File(destPath).writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
  }

  /// Composes the audio-post MP4 with [encoder]; true when the output file
  /// is valid. The background image (cover or Shabdika logo) is the static
  /// video, the audio is the soundtrack, and the watermark/username branding
  /// is IDENTICAL to the Byte download burn (same filter expressions).
  Future<bool> _composeAudioVideo({
    required String bgPath,
    required String audioPath,
    required String wmPath,
    required String outPath,
    required String encoder,
    required double? durationSec,
    required String? username,
    required void Function(double progress) onProgress,
  }) async {
    final usernameFilter = username != null && username.isNotEmpty
        ? ";[v1]drawtext=fontfile=/system/fonts/Roboto-Regular.ttf:"
            "text='@$username':fontcolor=white@0.88:fontsize=h/32:"
            "x=w-tw-28:y=H-th-40:shadowx=2:shadowy=2:"
            "shadowcolor=black@0.45[vout]"
        : ';[v1]null[vout]';

    // Rev 15 (green-line fix) — the burn path is THE file the user saves.
    // The source reel can carry macroblock-unaligned dimensions (e.g. a
    // 720×404 compress side-effect): several Samsung/ MediaTek gallery
    // decoders show a thin green strip for any height not divisible by 16.
    // trunc(iw/16)*16 is a NO-OP for aligned sources and shaves at most 15px
    // off unaligned ones — invisible, and it removes the artifact class.
    final cmd = '-y -loop 1 -i "$bgPath" -i "$audioPath" -i "$wmPath" '
        '-filter_complex '
        '"[0:v]scale=720:1280:force_original_aspect_ratio=decrease:'
        'force_divisible_by=2,pad=720:1280:(ow-iw)/2:(oh-ih)/2:color=0x1D1026,'
        'setsar=1,fps=30[bg];'
        '[2:v]scale=iw*0.26:-1[wm];'
        '[bg][wm]overlay=x=28+6*sin(t*2*PI/4.4):'
        'y=H-h-44-12*abs(sin(t*2*PI/3.4)):format=auto[v1]$usernameFilter" '
        '-map "[vout]" -map 1:a '
        '${_codecArgs(encoder, 2500)} -pix_fmt yuv420p '
        '-c:a aac -b:a 160k -ar 44100 '
        '-movflags +faststart -shortest "$outPath"';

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
      const Duration(minutes: 8),
      onTimeout: () => false,
    );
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
        '"[0:v]scale=trunc(iw/16)*16:trunc(ih/16)*16,setsar=1[v0];'
        '[1:v]scale=iw*0.26:-1[wm];[v0][wm]overlay=x=28+6*sin(t*2*PI/4.4):'
        'y=H-h-44-12*abs(sin(t*2*PI/3.4)):format=auto[v1]$usernameFilter" '
        '-map "[vout]" -map 0:a? '
        '${_codecArgs(encoder, 3500)} -pix_fmt yuv420p -c:a copy '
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
  ///
  /// Rev 15 (green-line fix) — THE codec-args helper for every downloaded
  /// file this service encodes. libx264 is pinned to H.264 BASELINE
  /// (baseline forbids B-frames): the buggy Samsung-class hardware decoders
  /// (confirmed: Galaxy A52s 5G / Android 14) render high-profile B-frame
  /// streams with green horizontal bands. openh264 is baseline by design and
  /// mpeg4 (MPEG-4 Part 2) has no B-frame profile issues, so they stay as-is.
  /// The level is left AUTO so every output resolution (720×1280 audio posts
  /// up to 1080p reels) stays spec-valid — a wrong fixed level is itself a
  /// decode-corruption risk on strict decoders.
  String _codecArgs(String encoder, int bitrateK) {
    if (encoder == 'libx264') {
      return '-c:v libx264 -preset veryfast -profile:v baseline '
          '-g 30 -b:v ${bitrateK}k';
    }
    return '-c:v $encoder -b:v ${bitrateK}k';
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
