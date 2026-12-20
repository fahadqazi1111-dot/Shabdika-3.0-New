// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_compress/video_compress.dart';

import '../../models/post_model.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';
import '../main/home_feed_screen.dart';
import 'finalize_post_screen.dart';
import 'reel_upload_screen.dart';
import '../../widgets/age_content_gate.dart'; // Task 54: pending-review popup
import '../../data/bgm_catalog.dart'; // Task 58: sound preselection

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — "Upload Photo" + "Add Reel" create-sheet entry points.
///
/// Both flows reuse FinalizePostScreen (caption/hashtags/mentions/visibility)
/// and SupabaseService.createPost, so photo posts and reels are just normal
/// posts with new `type` values ('photo' / 'reel') — likes, comments,
/// reposts, profile grids and notifications all work on them for free.
///
/// Storage budget (keeps Supabase usage sane):
///   • photos  → gallery pick, capped 1440px, JPEG q85 (~200–500 KB each)
///   • reels   → max 120 s, H.264 720p compress (~5–25 MB) + tiny JPEG thumb
/// ─────────────────────────────────────────────────────────────────────────

/// Gallery photo → upload → finalize → publish.
Future<void> startPhotoPost(BuildContext navContext) async {
  final XFile? picked = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    maxWidth: 1440,
    maxHeight: 1440,
    imageQuality: 85,
  );
  if (picked == null || !navContext.mounted) return;

  _showBusy(navContext, 'Uploading photo…');
  String url;
  try {
    url = await SupabaseService.instance.uploadMedia(
      file: File(picked.path),
      path: 'photos',
      bucket: 'post_media',
    );
  } catch (e) {
    debugPrint('startPhotoPost upload: $e');
    if (navContext.mounted) Navigator.of(navContext).pop(); // close busy dialog
    _toast(navContext, 'Upload failed. Please try again.');
    return;
  }
  if (navContext.mounted) Navigator.of(navContext).pop(); // close busy dialog

  final base = await _buildBasePost(
    navContext,
    type: 'photo',
    category: 'Photo',
    coverImageUrl: url,
  );
  if (base == null || !navContext.mounted) return;
  await _finalizeAndPublish(navContext, base);
}

/// Gallery video (≤120 s) → ReelUploadScreen (compress + music + thumbnail +
/// upload) → finalize → publish.
/// [initialSound] preselects a music track (Task 58 — "Use This Sound").
Future<void> startReelPost(BuildContext navContext, {BgmSelection? initialSound}) async {
  final videoPath = await pickReelVideoFromGallery(navContext);
  if (videoPath == null || !navContext.mounted) return;

  final result = await Navigator.of(navContext).push<PostModel>(
    MaterialPageRoute(
      builder: (_) => ReelUploadScreen(videoPath: videoPath, initialSound: initialSound),
    ),
  );
  if (result == null || !navContext.mounted) return;
  await _finalizeAndPublish(navContext, result);
}

/// Task 58 — just the gallery video pick, shared by the "Add Reel" button
/// and the sound page's "Use This Sound" flow.
///
/// Shabdika 3.0 revision 5 — 120-SECOND LIMIT. The duration is validated
/// HERE, before the upload flow even opens (requirement: "validate the video
/// duration before starting the upload process"). A video longer than
/// 120 s is rejected with a friendly message and the picker simply returns
/// null. A 1-second tolerance absorbs codec metadata rounding (a video the
/// device reports as 120.4 s is fine; 125 s is not).
Future<String?> pickReelVideoFromGallery(BuildContext navContext) async {
  final XFile? picked = await ImagePicker().pickVideo(
    source: ImageSource.gallery,
  );
  if (picked == null) return null;

  // Shabdika 3.0 — iOS fix for "Upload failed after 4 attempts. Path not
  // found. Cannot open file, path = '/private/var/mobile/…/MED…' (OS Error:
  // No such file or directory, errno = 2)": the picker hands back a file in
  // the SYSTEM temp folder which iOS purges as soon as the picker view
  // controller is torn down (or between sessions) — every later read
  // (compression, upload, finalize re-mix) then crashes with errno = 2.
  // Copy the video into the app's DOCUMENTS folder first and run the whole
  // upload flow against that persistent copy.
  String sourcePath = picked.path;
  try {
    final docs = await getApplicationDocumentsDirectory();
    final uploadsDir = Directory('${docs.path}/reel_uploads');
    if (!uploadsDir.existsSync()) uploadsDir.createSync(recursive: true);
    // Safety valve: remove week-old persistent copies from earlier uploads.
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    for (final f in uploadsDir.listSync()) {
      try {
        if (f is File && f.statSync().modified.isBefore(weekAgo)) {
          f.deleteSync();
        }
      } catch (_) {}
    }
    final ext = sourcePath.contains('.')
        ? sourcePath.substring(sourcePath.lastIndexOf('.'))
        : '.mp4';
    final persistentPath =
        '${uploadsDir.path}/reel_src_${DateTime.now().millisecondsSinceEpoch}$ext';
    await File(sourcePath).copy(persistentPath);
    sourcePath = persistentPath;
  } catch (e) {
    // Copy failed — keep the original picker path (previous behavior).
    debugPrint('pickReelVideoFromGallery: persistent copy failed: $e');
  }

  int durationMs = 0;
  try {
    final info = await VideoCompress.getMediaInfo(sourcePath);
    durationMs = info.duration?.round() ?? 0;
  } catch (_) {
    // Metadata unreadable — fall through; ReelUploadScreen re-validates
    // before any upload starts.
  }
  if (durationMs > 121000) {
    if (navContext.mounted) _showReelDurationLimitDialog(navContext);
    return null;
  }
  return sourcePath;
}

/// The friendly 120-second-limit message (revision 5).
Future<void> _showReelDurationLimitDialog(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.timelapse_rounded, color: AppConstants.goldColor),
          const SizedBox(width: 10),
          Text('Video too long',
              style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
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
}

// ── shared helpers ─────────────────────────────────────────────────────────

Future<PostModel?> _buildBasePost(
  BuildContext context, {
  required String type,
  required String category,
  String? coverImageUrl,
  String? videoUrl,
  int? videoDurationSeconds,
}) async {
  final uid = AuthService.instance.currentUid;
  if (uid == null) {
    _toast(context, 'Please log in again.');
    return null;
  }
  try {
    final profile = await SupabaseService.instance.getUserProfile(uid);
    return PostModel(
      id: '',
      authorUid: uid,
      authorName:
          (profile != null && profile.name.isNotEmpty) ? profile.name : 'Writer',
      authorUsername:
          (profile != null && profile.username.isNotEmpty) ? profile.username : null,
      authorImage: profile?.profileImageUrl,
      type: type,
      category: category,
      coverImageUrl: coverImageUrl,
      videoUrl: videoUrl,
      videoDurationSeconds: videoDurationSeconds,
      status: 'published',
      isPublic: true,
      createdAt: DateTime.now(),
      authorIsVerified: profile?.isVerified ?? false,
      authorIsAdmin: profile?.role == 'admin',
      authorIsModerator: profile?.isModerator ?? false, // Task 71 fix — role OR badge
    );
  } catch (e) {
    debugPrint('_buildBasePost: $e');
    _toast(context, 'Something went wrong. Please try again.');
    return null;
  }
}

Future<void> _finalizeAndPublish(BuildContext navContext, PostModel base) async {
  final result = await Navigator.of(navContext).push<PostModel>(
    MaterialPageRoute(
      builder: (_) => FinalizePostScreen(
        post: base,
        authorName: base.authorName,
        authorImage: base.authorImage,
        authorUsername: base.authorUsername,
      ),
    ),
  );
  if (result == null || !navContext.mounted) return;

  if (result.status == 'draft') {
    try {
      await SupabaseService.instance.saveDraft(result);
      _toast(navContext, 'Saved to drafts.');
    } catch (e) {
      debugPrint('_finalizeAndPublish draft: $e');
      _toast(navContext, 'Could not save draft. Please try again.');
    }
    return;
  }

  HomeFeedScreen.pendingUpload.value = result; // shows "uploading" state in feed
  try {
    // Task 58 — createPost returns the CREATED model (the server-generated id
    // lives there, the input model keeps id '').
    final created = await SupabaseService.instance.createPost(result);
    // Task 58 — register the reel's sound so it appears in the music library:
    //   library sound → posts.sound_id + uses_count+1;
    //   no sound      → a fresh "original audio" sound attributed to the creator.
    if (created.type == 'reel' && created.status == 'published') {
      final claimed = await SupabaseService.instance
          .claimReelSound(created.id, soundId: created.soundId);
      if (claimed != null) {
        debugPrint('reel sound claimed: $claimed');
      }
    }
    // Task 54 — age-restricted posts enter the review queue: swap the plain
    // published toast for the cute "your post is in review" popup.
    if (result.ageRestricted) {
      if (navContext.mounted) await showPendingReviewDialog(navContext);
    } else {
      _toast(navContext, 'Published! 🎉');
    }
  } catch (e) {
    debugPrint('_finalizeAndPublish publish: $e');
    _toast(navContext, 'Could not publish. Please try again.');
  } finally {
    HomeFeedScreen.pendingUpload.value = null;
  }
}

void _showBusy(BuildContext context, String message) {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
          decoration: BoxDecoration(
            color: AppConstants.inkColor,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(
                  strokeWidth: 2.5, color: Colors.white),
              const SizedBox(height: 14),
              Text(
                message,
                style: GoogleFonts.dmSans(
                    fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message, style: GoogleFonts.dmSans()),
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppConstants.inkColor,
    ),
  );
}
