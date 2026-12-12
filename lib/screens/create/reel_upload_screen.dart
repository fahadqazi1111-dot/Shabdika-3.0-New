// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_compress/video_compress.dart';
import 'package:video_player/video_player.dart';
import 'package:video_thumbnail/video_thumbnail.dart';

import '../../models/post_model.dart';
import '../../services/auth_service.dart';
import '../../services/bgm_mixer_service.dart';
import '../../services/ffmpeg_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';
import '../../data/bgm_catalog.dart';
import 'reel_sound_picker_sheet.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Byte upload studio.
///   gallery video (≤60 s) → preview → compress to 720p H.264 (storage
///   friendly: ~5–15 MB for a 60 s Byte) → JPEG thumbnail → upload both to
///   the `post_media` bucket → hand a ready-to-publish PostModel back.
/// ─────────────────────────────────────────────────────────────────────────

class ReelUploadScreen extends StatefulWidget {
  final String videoPath;

  /// Task 58 — preselected music (e.g. from a sound page's "Use This Sound").
  final BgmSelection? initialSound;

  const ReelUploadScreen({super.key, required this.videoPath, this.initialSound});

  @override
  State<ReelUploadScreen> createState() => _ReelUploadScreenState();
}

class _ReelUploadScreenState extends State<ReelUploadScreen> {
  VideoPlayerController? _controller;
  bool _busy = false;
  String _phase = '';
  double _progress = 0; // 0..1

  // Task 54 — custom thumbnail: either a frame from the video (position
  // slider) or an image picked from the gallery. Null = auto first frame.
  String? _customThumbPath;
  String? _autoThumbPreview; // first-frame preview shown in the thumb bar

  // Task 58 — TikTok-style music: selected sound + volume mixing
  BgmSelection? _bgm;
  bool _showMixSliders = false;
  double _musicVol = 0.35; // 0.0 – 1.0 (music volume)
  double _videoVol = 1.0;  // 0.0 – 1.0 (original Byte sound)

  @override
  void initState() {
    super.initState();
    _bgm = widget.initialSound;
    if (_bgm != null) {
      _musicVol = _bgm!.musicVolume.clamp(0.0, 1.0);
      _videoVol = _bgm!.voiceVolume.clamp(0.0, 1.0);
    }
    _initPreview();
    _extractFrame(0).then((p) {
      if (p != null && mounted) setState(() => _autoThumbPreview = p);
    });
  }

  /// Extracts a JPEG frame from the source video at [timeMs].
  Future<String?> _extractFrame(int timeMs) async {
    try {
      return await VideoThumbnail.thumbnailFile(
        video: widget.videoPath,
        timeMs: timeMs < 0 ? 0 : timeMs,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 720,
        quality: 88,
      );
    } catch (e) {
      debugPrint('ReelUpload extractFrame: $e');
      return null;
    }
  }

  /// Frame picker: scrub through the video with a slider, live preview,
  /// confirm to use that frame as the Byte's thumbnail.
  Future<void> _pickFrame() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final durMs = controller.value.duration.inMilliseconds;
    if (durMs <= 0) return;

    double pos = 0;
    String? preview;
    final use = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF17171F),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('Choose thumbnail frame',
              style: GoogleFonts.dmSans(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 220,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: preview != null
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.file(
                            File(preview!), // promoted via closure-safe assert
                            fit: BoxFit.cover))
                    : const Center(
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white54)),
              ),
              const SizedBox(height: 8),
              Slider(
                value: pos,
                min: 0,
                max: 1,
                activeColor: AppConstants.goldColor,
                onChanged: (v) => setDialogState(() => pos = v),
                onChangeEnd: (v) async {
                  final p =
                      await _extractFrame((durMs * v).round() - 50 < 0 ? 0 : (durMs * v).round() - 50);
                  if (p != null) setDialogState(() => preview = p);
                },
              ),
              Text(
                '${(pos * durMs / 1000).toStringAsFixed(1)}s of ${durMs ~/ 1000}s',
                style: GoogleFonts.dmSans(
                    fontSize: 11, color: Colors.white54),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text('Cancel',
                  style: GoogleFonts.dmSans(color: Colors.white54)),
            ),
            TextButton(
              onPressed:
                  preview == null ? null : () => Navigator.pop(dialogContext, true),
              child: Text('Use this frame',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      color: preview == null
                          ? Colors.white24
                          : AppConstants.goldColor)),
            ),
          ],
        ),
      ),
    );
    if (use == true && preview != null && mounted) {
      setState(() => _customThumbPath = preview);
    }
  }

  /// Gallery thumbnail pick.
  Future<void> _pickThumbFromGallery() async {
    try {
      final XFile? picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1080,
        imageQuality: 88,
      );
      if (picked != null && mounted) {
        setState(() => _customThumbPath = picked.path);
      }
    } catch (e) {
      debugPrint('ReelUpload thumb gallery: $e');
    }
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
      // 0) Read source metadata (fast) — needed for the 120 s cap.
      if (mounted) setState(() => _phase = 'Reading video…');
      int srcMs = 0;
      try {
        final MediaInfo src = await VideoCompress.getMediaInfo(widget.videoPath);
        srcMs = src.duration?.round() ?? 0;
      } catch (_) {
        // metadata unavailable — proceed without cap info
      }

      // Revision 5 — HARD 120-SECOND LIMIT (defensive re-check; the picker
      // already validated). The upload is BLOCKED before any processing or
      // network work, with the friendly message the product requires.
      if (srcMs > 121000) {
        if (mounted) {
          setState(() => _busy = false);
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Icon(Icons.timelapse_rounded, color: AppConstants.goldColor),
                  const SizedBox(width: 10),
                  Text('Video too long',
                      style: GoogleFonts.playfairDisplay(
                          fontWeight: FontWeight.bold)),
                ],
              ),
              content: Text(
                'You cannot upload a video longer than 120 seconds.',
                style: GoogleFonts.dmSans(fontSize: 14, height: 1.5),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('OK',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold,
                          color: AppConstants.goldColor)),
                ),
              ],
            ),
          );
          if (mounted) Navigator.of(context).pop(); // leave the reel flow
        }
        return;
      }

      // Revision 5 — videos within the 120 s cap upload WHOLE. The old
      // silent trim-to-60s is gone: the product now wants over-length
      // uploads BLOCKED (never trimmed), which happens above.
      const int? trimMs = null;

      // 1) Compress — 720p cap keeps Bytes ~5–25 MB (Supabase-storage
      //    friendly). The plugin returns NULL when the native transcoder
      //    fails (it swallows the real error), so we use a fallback chain:
      //    a) exact-720p cap → b) plugin default strategy → c) original file
      //    (only if small enough AND already ≤ 120 s).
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
        // Tier 2 — the native transcoder failed on this device: run an
        // FFmpegKit CRF pass (720p, x264 CRF 24) instead. Compressed Bytes
        // are what keep the app's egress near the CDN budget, so a raw
        // camera original (up to 30 MB) must never reach storage when the
        // device can still encode it here.
        if (mounted) {
          setState(() {
            _phase = 'Optimizing video…';
            _progress = 0;
          });
        }
        File? tier2;
        if (srcMs <= 121000) {
          final ffPath =
              '${Directory.systemTemp.path}/reel_ff_${DateTime.now().millisecondsSinceEpoch}.mp4';
          final ff = await FFmpegService().compressVideo720(
              widget.videoPath, ffPath,
              durationSec: srcMs > 0 ? (srcMs / 1000).round() : null,
              onProgress: (f) {
                if (mounted) setState(() => _progress = f);
              });
          if (ff != null && await File(ff).exists() && await File(ff).length() > 0) {
            tier2 = File(ff);
          }
        }
        if (tier2 != null) {
          compressed = tier2;
          durationSec = srcMs > 0 ? (srcMs / 1000).round() : 0;
        } else {
          // Tier 3 — transcoding failed on this device. Fall back to the
          // original file ONLY if it is storage-safe (≤ 30 MB) and already
          // within the 120 s cap (no trim is possible without transcoding).
          final File origin = File(widget.videoPath);
          final bool originOk =
              origin.existsSync() && origin.lengthSync() <= 30 * 1024 * 1024;
          if (!originOk || srcMs > 121000) {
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
      }

      // 1.5) Task 58 — TikTok-style music mix. Music volume 0 → keep the
      //      original audio untouched. Mixing failure NEVER blocks publishing:
      //      the Byte simply goes out with its original sound.
      //      Task 60: remember the PRE-MIX file so the finalize screen can
      //      still swap the audio (mix again from a clean base + re-upload).
      final String preMixPath = compressed.path;
      if (_bgm != null && _musicVol > 0) {
        if (mounted) {
          setState(() {
            _phase = 'Mixing music…';
            _progress = 0;
          });
        }
        final selection = _bgm!.copyWith(
          musicVolume: _musicVol,
          voiceVolume: _videoVol,
        );
        final mixedPath = await BgmMixerService().mixReelAudio(
          videoPath: compressed.path,
          selection: selection,
          videoDurationSec: durationSec,
        );
        if (mixedPath != null && File(mixedPath).existsSync()) {
          compressed = File(mixedPath);
        } else {
          debugPrint('ReelUpload: music mix failed — publishing original audio.');
        }
      }

      // 2) Thumbnail — custom pick (video frame or gallery image) wins;
      //    otherwise auto-extract the first frame so grids/feeds stay light.
      if (mounted) setState(() => _phase = 'Creating thumbnail…');
      final String customThumb = _customThumbPath ?? '';
      final String? thumbPath = (customThumb.isNotEmpty && File(customThumb).existsSync())
          ? customThumb
          : await VideoThumbnail.thumbnailFile(
              video: compressed.path,
              imageFormat: ImageFormat.JPEG,
              maxWidth: 720,
              quality: 85,
            );
      if (thumbPath == null) throw Exception('Could not create thumbnail.');

      // 3) Uploads.
      if (mounted) {
        setState(() {
          _phase = 'Uploading Byte…';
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
        authorIsModerator: profile?.isModerator ?? false, // Task 71 fix — role OR badge
        soundId: _bgm?.soundId,
        // Task 60 — transient: lets the finalize screen re-mix + re-upload
        // when the user picks a different audio there.
        localVideoPath: preMixPath,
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

  Future<void> _openMusicPicker() async {
    final sel = await showModalBottomSheet<BgmSelection>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ReelSoundPickerSheet(initial: _bgm),
    );
    if (sel != null && mounted) {
      setState(() {
        _bgm = sel;
        _musicVol = sel.musicVolume.clamp(0.0, 1.0);
        _videoVol = sel.voiceVolume.clamp(0.0, 1.0);
        _showMixSliders = true;
      });
    }
  }

  /// Task 58 — sound selection + volume mixing controls.
  Widget _buildSoundBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: _bgm == null
          ? TextButton.icon(
              onPressed: _openMusicPicker,
              icon: const Icon(Icons.music_note_rounded,
                  size: 18, color: AppConstants.goldColor),
              label: Text('Add Music',
                  style: GoogleFonts.dmSans(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: AppConstants.goldColor)),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Icon(Icons.music_note_rounded,
                        size: 16, color: AppConstants.goldColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _bgm!.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.white),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          setState(() => _showMixSliders = !_showMixSliders),
                      icon: Icon(
                          _showMixSliders
                              ? Icons.expand_less_rounded
                              : Icons.tune_rounded,
                          size: 20,
                          color: Colors.white70),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() {
                        _bgm = null;
                        _showMixSliders = false;
                      }),
                      icon: const Icon(Icons.close_rounded,
                          size: 18, color: Colors.white54),
                    ),
                  ],
                ),
                if (_showMixSliders) ...[
                  _mixSlider('Music', _musicVol, Colors.deepPurpleAccent,
                      (v) => setState(() => _musicVol = v)),
                  _mixSlider('Original sound', _videoVol, Colors.deepOrangeAccent,
                      (v) => setState(() => _videoVol = v)),
                ],
              ],
            ),
    );
  }

  Widget _mixSlider(String label, double value, Color color,
      ValueChanged<double> onChanged) {
    return Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(label,
              style: GoogleFonts.dmSans(
                  fontSize: 10.5, color: Colors.white70)),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 2),
            child: Slider(
              value: value,
              min: 0,
              max: 1,
              activeColor: color,
              inactiveColor: Colors.white24,
              onChanged: onChanged,
            ),
          ),
        ),
        Text('${(value * 100).round()}%',
            style: GoogleFonts.dmSans(fontSize: 10.5, color: Colors.white70)),
      ],
    );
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
        title: Text('New Byte',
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

          // Duration hint (moved to top — music bar lives at the bottom now)
          if (!_busy)
            Positioned(
              left: 16,
              top: 8,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('Max 120 seconds • 720p',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: Colors.white70)),
              ),
            ),

          // Task 58 — TikTok-style music bar (Add Music / selected sound +
          // music + original-sound volume mixing)
          if (!_busy)
            Positioned(
              left: 16,
              right: 16,
              bottom: 92,
              child: _buildSoundBar(),
            ),

          // Task 54 — thumbnail picker bar (frame from video / gallery)
          if (!_busy)
            Positioned(
              left: 16,
              right: 16,
              bottom: 18,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14)),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 42,
                        height: 60,
                        child: (_customThumbPath ?? _autoThumbPreview) != null
                            ? Image.file(
                                File(_customThumbPath ?? _autoThumbPreview!),
                                fit: BoxFit.cover)
                            : const ColoredBox(
                                color: Colors.white12,
                                child: Center(
                                    child: SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 1.6,
                                            color: Colors.white38)))),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('THUMBNAIL',
                              style: GoogleFonts.dmSans(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 1,
                                  color: Colors.white70)),
                          const SizedBox(height: 2),
                          Text(
                            _customThumbPath != null
                                ? 'Custom thumbnail selected'
                                : 'Auto — first frame',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 10, color: Colors.white54),
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _pickFrame,
                      icon: const Icon(Icons.movie_filter_rounded,
                          size: 16, color: AppConstants.goldColor),
                      label: Text('Frame',
                          style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: AppConstants.goldColor)),
                    ),
                    TextButton.icon(
                      onPressed: _pickThumbFromGallery,
                      icon: const Icon(Icons.photo_library_rounded,
                          size: 16, color: Colors.white70),
                      label: Text('Gallery',
                          style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.white70)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
