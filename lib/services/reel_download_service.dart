// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/post_model.dart';

/// Task 47 — saves a reel to the phone's gallery with a TikTok-style
/// Shabdika watermark burned into the video.
///
/// Flow:
///   1. stream the reel MP4 (public `post_media` bucket URL) to a temp file
///   2. copy the watermark asset next to it
///   3. ffmpeg overlay filter burns the watermark (bottom-right, 38% width)
///      — encoded with libopenh264 (video ffmpeg variant), audio stream copied
///   4. `Gal.putVideo` drops it into the device gallery ("Shabdika" album)
///
/// Graceful degradation: if ffmpeg fails for ANY reason (unsupported codec,
/// low memory, missing encoder…) the ORIGINAL un-watermarked video is saved
/// instead — download always wins over watermark.
class ReelDownloadService {
  ReelDownloadService._();
  static final ReelDownloadService instance = ReelDownloadService._();

  static const String albumName = 'Shabdika';

  /// Downloads [post]'s reel video and saves it (watermarked when possible).
  /// Returns a user-facing Hindi message describing the outcome.
  Future<String> download(PostModel post) async {
    final url = post.videoUrl;
    if (url == null || url.isEmpty) return 'Video link nahi mila';

    final tmp = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final rawPath = '${tmp.path}/reel_raw_$stamp.mp4';
    final wmPath = '${tmp.path}/shabdika_wm_$stamp.png';
    final outPath = '${tmp.path}/reel_wm_$stamp.mp4';

    try {
      // ── 1. Stream the video to a temp file (never loads whole MP4 in RAM)
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(url));
        final resp =
            await client.send(req).timeout(const Duration(minutes: 5));
        if (resp.statusCode != 200) return 'Video download fail ho gaya';
        await resp.stream.pipe(File(rawPath).openWrite());
      } finally {
        client.close();
      }
      final raw = File(rawPath);
      if (!raw.existsSync() || raw.lengthSync() < 2048) {
        return 'Video download fail ho gaya';
      }

      // ── 2. Materialise the watermark asset
      final wmData = await rootBundle.load('assets/images/watermark.png');
      await File(wmPath).writeAsBytes(
        wmData.buffer.asUint8List(wmData.offsetInBytes, wmData.lengthInBytes),
        flush: true,
      );

      // ── 3. Burn the watermark (any failure → keep original)
      File toSave = raw;
      try {
        final cmd = '-y -i "$rawPath" -i "$wmPath" '
            '-filter_complex '
            '"[1:v]scale=iw*0.38:-1[wm];[0:v][wm]overlay=W-w-26:H-h-54:format=auto" '
            '-c:v libopenh264 -b:v 3500k -pix_fmt yuv420p -c:a copy "$outPath"';
        final session = await FFmpegKit.execute(cmd);
        final rc = await session.getReturnCode();
        if (ReturnCode.isSuccess(rc)) {
          final out = File(outPath);
          if (out.existsSync() && out.lengthSync() > 2048) toSave = out;
        } else {
          print('ReelDownload: watermark burn failed, rc=$rc — saving original');
        }
      } catch (e) {
        print('ReelDownload: watermark burn threw $e — saving original');
      }

      // ── 4. Save to the device gallery
      try {
        await Gal.putVideo(toSave.path, album: albumName);
      } catch (e) {
        print('ReelDownload: Gal.putVideo failed: $e');
        return 'Gallery mein save nahi ho paya — permission check kijiye';
      }

      return identical(toSave, raw)
          ? 'Reel save ho gaya (watermark skip hua)'
          : 'Reel gallery mein save ho gaya 🎉';
    } catch (e) {
      print('ReelDownload: download failed: $e');
      return 'Download fail ho gaya, dobara try kijiye';
    } finally {
      for (final p in [rawPath, wmPath, outPath]) {
        try {
          final f = File(p);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }
}
