// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:video_compress/video_compress.dart';
import 'package:video_player/video_player.dart';
import 'package:video_thumbnail/video_thumbnail.dart';

import '../../models/post_model.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Reel upload studio.
///   gallery video (≤60 s) → preview → compress to 720p H.264 (storage
///   friendly: ~5–15 MB for a 60 s reel) → JPEG thumbnail → upload both to
///   the `post_media` bucket → hand a ready-to-publish PostModel back.
/// ─────────────────────────────────────────────────────────────────────────

class ReelUploadScreen extends StatefulWidget {
  final String videoPath;
  const ReelUploadScreen({super.key, required this.videoPath});

  @override
  State<ReelUploadScreen> createState() => _ReelUploadScreenState();
}

class _ReelUploadScreenState extends State<ReelUploadScreen> {
  VideoPlayerController? _controller;
  bool _busy = false;
  String _phase = '';
  double _progress = 0; // 0..1

  @override
  void initState() {
    super.initState();
    _initPreview();
  }

  Future<void> _initPreview() async {
    final c = VideoPlayerController.file(File(widget.videoPath));
    try {
      await c.initialize();
      await c.setLooping(true);
    } catch (e) {
      debugPrint('ReelUpload preview init: $e');
    }
    if (!mounted) {
      c.dispose();
      return;
    }
    setState(() => _controller = c);
    c.play();
  }

  @override
  void dispose() {
    VideoCompress.cancelCompression(); // if user backs out mid-compress
    _controller?.dispose();
    super.dispose();
  }

  /// video_compress swallows native transcode failures (returns NULL) — e.g.
  /// some devices/codecs fail MediaCodec scaling. Null/empty = failed attempt.
  bool _badResult(MediaInfo? info) =>
      info == null || info.file == null || !info.file!.existsSync();

  /// One compression attempt. Never throws — returns null on any failure so
  /// the caller can fall back to the next tier.
  Future<MediaInfo?> _compressAttempt(VideoQuality quality, int? trimMs) async {
    try {
      return await VideoCompress.compressVideo(
        widget.videoPath,
        quality: quality,
        deleteOrigin: false, // never touch the user's gallery file
        includeAudio: true,
        duration: trimMs,
      );
    } on StateError {
      // Plugin still busy from a previous attempt — give it a beat, retry once.
      await Future.delayed(const Duration(milliseconds: 800));
      try {
        return await VideoCompress.compressVideo(
          widget.videoPath,
          quality: quality,
          deleteOrigin: false,
          includeAudio: true,
          duration: trimMs,
        );
      } catch (_) {
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  Future<void> _processAndContinue() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _phase = 'Reading video…';
      _progress = 0;
    });

    try {
      // 0) Read source metadata (fast) — needed for the 60 s cap.
      if (mounted) setState(() => _phase = 'Reading video…');
      int srcMs = 0;
      try {
        final MediaInfo src = await VideoCompress.getMediaInfo(widget.videoPath);
        srcMs = src.duration?.round() ?? 0;
      } catch (_) {
        // metadata unavailable — proceed without cap info
      }

      // 60 s cap: longer videos are silently trimmed during compression.
      final int? trimMs = srcMs > 61000 ? 60000 : null;

      // 1) Compress — 720p cap keeps reels ~5–15 MB (Supabase-storage
      //    friendly). The plugin returns NULL when the native transcoder
      //    fails (it swallows the real error), so we use a fallback chain:
      //    a) exact-720p cap → b) plugin default strategy → c) original file
      //    (only if small enough AND already ≤ 60 s).
      // video_compress 3.1.4: compressProgress$ is an ObservableBuilder (not
      // a Stream) — use .subscribe() and keep the Subscription to unsubscribe.
      final sub = VideoCompress.compressProgress$.subscribe((p) {
        if (mounted) {
          setState(() => _progress = p <= 1.0 ? p : (p / 100).clamp(0.0, 1.0));
        }
      });
      MediaInfo? info = await _compressAttempt(VideoQuality.Res1280x720Quality, trimMs);
      if (_badResult(info)) {
        if (mounted) setState(() => _phase = 'Compressing (retry)…');
        info = await _compressAttempt(VideoQuality.DefaultQuality, trimMs);
      }
      sub.unsubscribe();

      File compressed;
      int durationSec;
      if (info != null && !_badResult(info)) {
        compressed = info.file!;
        durationSec = ((info.duration ?? 0) / 1000).round();
      } else {
        // Tier 3 — transcoding failed on this device. Fall back to the
        // original file ONLY if it is storage-safe (≤ 30 MB) and already
        // within the 60 s cap (no trim is possible without transcoding).
        final File origin = File(widget.videoPath);
        final bool originOk =
            origin.existsSync() && origin.lengthSync() <= 30 * 1024 * 1024;
        if (!originOk || srcMs > 61000) {
          throw Exception(
              'This video could not be processed on your device. Try a different one (shorter videos from the default camera app work best).');
        }
        if (mounted) {
          setState(() {
            _phase = 'Preparing upload…';
            _progress = 0;
          });
        }
        compressed = origin;
        durationSec = (srcMs / 1000).round();
      }

      // 2) Thumbnail — small JPEG so grids/feeds stay light.
      if (mounted) setState(() => _phase = 'Creating thumbnail…');
      final String? thumbPath = await VideoThumbnail.thumbnailFile(
        video: compressed.path,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 720,
        quality: 85,
      );
      if (thumbPath == null) throw Exception('Could not create thumbnail.');

      // 3) Uploads.
      if (mounted) {
        setState(() {
          _phase = 'Uploading reel…';
          _progress = 0;
        });
      }
      final uid = AuthService.instance.currentUid;
      if (uid == null) throw Exception('Please log in again.');

      final videoUrl = await SupabaseService.instance.uploadMedia(
        file: compressed,
        path: 'reels',
        bucket: 'post_media',
      );
      final thumbUrl = await SupabaseService.instance.uploadMedia(
        file: File(thumbPath),
        path: 'covers',
        bucket: 'post_media',
      );

      // 4) Build the post and hand it to the finalize flow.
      final profile = await SupabaseService.instance.getUserProfile(uid);
      final post = PostModel(
        id: '',
        authorUid: uid,
        authorName:
            (profile != null && profile.name.isNotEmpty) ? profile.name : 'Writer',
        authorUsername:
            (profile != null && profile.username.isNotEmpty) ? profile.username : null,
        authorImage: profile?.profileImageUrl,
        type: 'reel',
        category: 'Reel',
        videoUrl: videoUrl,
        coverImageUrl: thumbUrl,
        videoDurationSeconds: durationSec,
        status: 'published',
        isPublic: true,
        createdAt: DateTime.now(),
        authorIsVerified: profile?.isVerified ?? false,
        authorIsAdmin: profile?.role == 'admin',
      );

      if (!mounted) return;
      Navigator.of(context).pop(post);
    } catch (e) {
      debugPrint('ReelUpload process: $e');
      if (mounted) {
        setState(() {
          _busy = false;
          _phase = '';
          _progress = 0;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', ''),
                style: GoogleFonts.dmSans()),
            backgroundColor: Colors.red.shade700,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final aspect = controller?.value.aspectRatio ?? 9 / 16;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text('New Reel',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold, color: Colors.white)),
        actions: [
          TextButton(
            onPressed: _busy ? null : _processAndContinue,
            child: Text('NEXT',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
          ),
        ],
      ),
      body: Stack(
        children: [
          // Video preview
          Center(
            child: controller != null && controller.value.isInitialized
                ? AspectRatio(
                    aspectRatio: aspect,
                    child: VideoPlayer(controller),
                  )
                : const CircularProgressIndicator(
                    strokeWidth: 2.5, color: Colors.white70),
          ),

          // Tap to play / pause
          if (controller != null && controller.value.isInitialized)
            Positioned.fill(
              child: GestureDetector(
                onTap: () {
                  if (controller.value.isPlaying) {
                    controller.pause();
                  } else {
                    controller.play();
                  }
                  if (mounted) setState(() {});
                },
                behavior: HitTestBehavior.opaque,
              ),
            ),

          // Processing overlay
          if (_busy)
            Positioned.fill(
              child: Container(
                color: Colors.black.withValues(alpha: 0.72),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_phase,
                          style: GoogleFonts.dmSans(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Colors.white)),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: 220,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: _progress > 0 ? _progress : null,
                            minHeight: 5,
                            backgroundColor: Colors.white24,
                            valueColor: const AlwaysStoppedAnimation<Color>(
                                AppConstants.goldColor),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Duration hint
          if (!_busy)
            Positioned(
              left: 16,
              bottom: 20,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('Max 60 seconds • 720p',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: Colors.white70)),
              ),
            ),
        ],
      ),
    );
  }
}
