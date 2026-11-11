// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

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
///   • reels   → max 60 s, H.264 720p compress (~5–15 MB) + tiny JPEG thumb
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

/// Gallery video (≤60 s) → ReelUploadScreen (compress + music + thumbnail +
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

/// Task 58 — just the gallery video pick (≤60 s), shared by the "Add Reel"
/// button and the sound page's "Use This Sound" flow.
Future<String?> pickReelVideoFromGallery(BuildContext navContext) async {
  final XFile? picked = await ImagePicker().pickVideo(
    source: ImageSource.gallery,
    maxDuration: const Duration(seconds: 60),
  );
  if (picked == null) return null;
  return picked.path;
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
