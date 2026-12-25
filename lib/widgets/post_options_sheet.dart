import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../models/post_model.dart';
import '../services/supabase_service.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../screens/edit_post_screen.dart';
import 'reel_download_banner.dart'; // Shabdika 3.0: Download Bite
import 'restriction_popup.dart'; // Shabdika 3.0: account-restriction popup

/// Shared post options bottom sheet — used by HomeFeedScreen, PostDetailScreen,
/// and any future screen that displays posts. Handles:
///   - Owner: Edit, Make Private/Public (optional), Publish Draft (optional), Delete
///   - Non-owner: Report (with reason picker), Block User, Hide
///   - Bites: Download Bite (Shabdika 3.0 — watermark + @username burned in)
class PostOptionsSheet {
  PostOptionsSheet._();

  static void show({
    required BuildContext context,
    required PostModel post,
    /// Called when "Hide this post" is chosen (non-owner & owner).
    VoidCallback? onHide,
    /// Called after a successful delete. Receives the deleted post id.
    void Function(String postId)? onDeleted,
    /// Called after a successful block. Receives the blocked author uid.
    void Function(String authorUid)? onBlocked,
    /// Called after editing and the screen should refresh. Receives updated post.
    void Function(PostModel updated)? onEdited,
    // ── Post-detail-only owner extras ──────────────────────────────────────
    /// If provided (owner only), adds a "Make Private / Make Public" option.
    VoidCallback? onMakePrivate,
    bool? isPublic,
    /// If provided (owner only, draft posts), adds a "Publish Post" option.
    VoidCallback? onPublishDraft,
    bool? isDraft,
  }) {
    final svc = SupabaseService.instance;
    final isOwn = post.authorUid == AuthService.instance.currentUid;
    // Moderator powers — admins & moderators can moderate ANY post:
    // delete it and issue a warning to its author (requirement #3/#5).
    final profile = AuthService.instance.currentProfile;
    final canModerate = !isOwn &&
        (profile?.role == 'admin' || profile?.isModerator == true);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final col = AppColors.of(context);
        return Container(
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 20),

              // ── Shabdika 3.0 — Download (Byte / Audio / Photo) ──────────
              // Lives in the three-dot menu. Rev 14: the global pill + gold
              // "Share to other apps" flow now covers EVERY downloadable
              // post type — reels burn watermark + @username, audio saves
              // as the branded MP4, photos keep the original file.
              // Poetry PNG download stays on the post-detail screen (it
              // needs the rendered view).
              if ((post.type == 'reel' && (post.videoUrl ?? '').isNotEmpty) ||
                  (post.type == 'audio' && (post.audioUrl ?? '').isNotEmpty) ||
                  (post.type == 'photo' &&
                      (post.coverImageUrl ?? '').isNotEmpty))
                ListenableBuilder(
                  listenable: ReelDownloadController.instance,
                  builder: (context, _) {
                    final c = ReelDownloadController.instance;
                    final busy = c.busy && c.reelId == post.id;
                    String title;
                    String subtitle;
                    VoidCallback onTap;
                    if (post.type == 'audio') {
                      title = "Download Audio";
                      subtitle =
                          "Saved as branded video — watermark + @username";
                      onTap = () {
                        Navigator.pop(sheetCtx);
                        ReelDownloadController.instance.startAudio(post);
                      };
                    } else if (post.type == 'photo') {
                      title = "Download Photo";
                      subtitle = "Original photo saved to your Shabdika album";
                      onTap = () {
                        Navigator.pop(sheetCtx);
                        ReelDownloadController.instance.startImage(post);
                      };
                    } else {
                      title = busy ? "Saving Byte..." : "Download Byte";
                      subtitle = "Watermark + @username burned in";
                      onTap = () {
                        Navigator.pop(sheetCtx);
                        ReelDownloadController.instance.start(post);
                      };
                    }
                    return ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                            color: AppConstants.goldColor.withValues(alpha: 0.12),
                            shape: BoxShape.circle),
                        child: busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppConstants.goldColor))
                            : const Icon(Icons.download_rounded,
                                color: AppConstants.goldColor),
                      ),
                      title: Text(
                        title,
                        style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: col.text),
                      ),
                      subtitle: Text(
                        subtitle,
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: AppColors.of(context).muted),
                      ),
                      onTap: busy ? () {} : onTap,
                    );
                  },
                ),

              if (isOwn) ...[
                // ── Edit ────────────────────────────────────────────────
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: AppConstants.inkColor.withValues(alpha: 0.08), shape: BoxShape.circle),
                    child: const Icon(Icons.edit_outlined, color: AppConstants.inkColor),
                  ),
                  title: Text("Edit Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text)),
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    if (onEdited != null) {
                      final updated = await Navigator.push<PostModel>(
                        context,
                        MaterialPageRoute(builder: (_) => EditPostScreen(post: post)),
                      );
                      if (updated != null) onEdited(updated);
                    } else {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => EditPostScreen(post: post)));
                    }
                  },
                ),

                // ── Publish Draft (optional) ─────────────────────────
                if ((isDraft == true) && onPublishDraft != null)
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: const Color(0xFF00BA7C).withValues(alpha: 0.1), shape: BoxShape.circle),
                      child: const Icon(Icons.public, color: Color(0xFF00BA7C)),
                    ),
                    title: Text("Publish Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: const Color(0xFF00BA7C))),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      onPublishDraft();
                    },
                  ),

                // ── Make Private / Public (optional) ─────────────────
                if ((isDraft != true) && onMakePrivate != null)
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: AppConstants.inkColor.withValues(alpha: 0.08), shape: BoxShape.circle),
                      child: Icon((isPublic ?? true) ? Icons.lock_outline : Icons.public, color: AppConstants.inkColor),
                    ),
                    title: Text(
                      (isPublic ?? true) ? "Make Private" : "Make Public",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      onMakePrivate();
                    },
                  ),

                // ── Pin to profile (Task 58, max 3) ─────────────────
                if (isDraft != true)
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: AppConstants.goldColor.withValues(alpha: 0.12), shape: BoxShape.circle),
                      // Task 62 — filled pin + "Unpin" wording when the post
                      // is ALREADY pinned (the tap toggles either way, but the
                      // label must say what will actually happen).
                      child: Icon(
                        (post.pinnedAt != null) ? Icons.push_pin : Icons.push_pin_outlined,
                        color: AppConstants.goldColor,
                      ),
                    ),
                    title: Text(
                      (post.pinnedAt != null) ? "Unpin from Profile" : "Pin to Profile",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text),
                    ),
                    subtitle: Text(
                      (post.pinnedAt != null)
                          ? "Remove this post from the top of your profile"
                          : "Show this post at the top of your profile (max 3)",
                      style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted),
                    ),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      final (ok, pinned, error) = await svc.togglePinPost(post.id);
                      if (!context.mounted) return;
                      // Shabdika 3.0 — pinning is a posts UPDATE; the server
                      // restriction trigger blocks it for restricted accounts.
                      // Restriction errors open the premium popup and STOP
                      // (no extra snackbar on top of it).
                      if (!ok &&
                          error != null &&
                          RestrictionPopup.maybeShowFromError(context, error)) {
                        return;
                      }
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        behavior: SnackBarBehavior.floating,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        content: Text(
                          ok
                              ? (pinned
                                  ? "Pinned to your profile. Manage it from the Pinned section."
                                  : "Unpinned from your profile.")
                              : (error ?? "Could not update the pin."),
                          style: GoogleFonts.dmSans(),
                        ),
                        backgroundColor: ok ? AppConstants.inkColor : Colors.red,
                      ));
                    },
                  ),

                // ── Delete ──────────────────────────────────────────
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.1), shape: BoxShape.circle),
                    child: const Icon(Icons.delete_outline_rounded, color: Colors.red),
                  ),
                  title: Text("Delete Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.red)),
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    final confirm = await _confirmDelete(context);
                    if (confirm == true) {
                      try {
                        await svc.deletePost(post.id);
                        onDeleted?.call(post.id);
                      } catch (e) {
                        // Shabdika 3.0 — if the server blocked the delete
                        // because of an account restriction, show the premium
                        // restriction popup (no extra snackbar on top).
                        if (context.mounted &&
                            RestrictionPopup.maybeShowFromError(context, e)) {
                          return;
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text("Could not delete the post. Please try again.",
                                style: GoogleFonts.dmSans()),
                            backgroundColor: Colors.red,
                          ));
                        }
                      }
                    }
                  },
                ),
              ] else ...[
                // ── Moderator: Warn author (requirement #5) ─────────
                if (canModerate)
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), shape: BoxShape.circle),
                      child: const Icon(Icons.warning_amber_rounded, color: Colors.orange),
                    ),
                    title: Text("Warn @${post.authorUsername ?? 'writer'}", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.orange)),
                    subtitle: Text("Send a moderation warning to this writer", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _showModeratorWarnDialog(context, post, svc);
                    },
                  ),

                // ── Moderator: Delete any post (requirement #3) ─────
                if (canModerate)
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.1), shape: BoxShape.circle),
                      child: const Icon(Icons.delete_sweep_outlined, color: Colors.red),
                    ),
                    title: Text("Delete Post (Moderator)", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.red)),
                    subtitle: Text("Remove this post as a moderation action", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted)),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      final confirm = await _confirmModeratorDelete(context);
                      if (confirm != true) return;
                      try {
                        await svc.adminDeletePost(post.id);
                        onDeleted?.call(post.id);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text("Post removed by moderation.", style: GoogleFonts.dmSans()),
                            backgroundColor: AppConstants.inkColor,
                            behavior: SnackBarBehavior.floating,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ));
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text("Could not remove the post. Please try again.", style: GoogleFonts.dmSans()),
                            backgroundColor: Colors.red,
                          ));
                        }
                      }
                    },
                  ),

                // ── Admin/Moderator: Move to / out of the 18+ category ──
                // rev 21 — a post published without the 18+ flag that should
                // be age-restricted can be re-categorized here. Only admins
                // and moderators see this tile; regular users never do.
                if (canModerate)
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: const Color(0xFFB3261E).withValues(alpha: 0.10), shape: BoxShape.circle),
                      child: Icon(
                        post.ageRestricted
                            ? Icons.remove_moderator_outlined
                            : Icons.no_adult_content_outlined,
                        color: const Color(0xFFB3261E),
                      ),
                    ),
                    title: Text(
                      post.ageRestricted ? "Remove 18+ Category" : "Move to 18+ Category",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: const Color(0xFFB3261E)),
                    ),
                    subtitle: Text(
                      post.ageRestricted
                          ? "Make this post visible to all readers again"
                          : "Restrict this post to age-verified readers only",
                      style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _confirmAgeRestriction(context, post, !post.ageRestricted, svc,
                          onEdited: onEdited);
                    },
                  ),

                // ── Report ──────────────────────────────────────────
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.1), shape: BoxShape.circle),
                    child: const Icon(Icons.flag_outlined, color: Colors.red),
                  ),
                  title: Text("Report Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _showReportReasons(context, post, svc);
                  },
                ),

                // ── Block User ──────────────────────────────────────
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.08), shape: BoxShape.circle),
                    child: const Icon(Icons.person_off_outlined, color: Colors.red),
                  ),
                  title: Text("Block User", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.red)),
                  subtitle: Text("Hide all content from this user", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _confirmBlock(context, post.authorUid, post.authorName, svc, onBlocked);
                  },
                ),
              ],

              // ── Hide (always shown) ──────────────────────────────────
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: Colors.grey.withValues(alpha: 0.1), shape: BoxShape.circle),
                  child: Icon(Icons.block_outlined, color: Colors.grey.shade600),
                ),
                title: Text("Hide this post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  onHide?.call();
                },
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Internal helpers ────────────────────────────────────────────────────────

  static void _showReportReasons(BuildContext context, PostModel post, SupabaseService svc) {
    const reasons = [
      ("Sexual Content", Icons.no_adult_content_outlined),
      ("Hate Speech or Discrimination", Icons.sentiment_very_dissatisfied_outlined),
      ("Harassment or Bullying", Icons.warning_amber_outlined),
      ("Spam or Misleading", Icons.report_gmailerrorred_outlined),
      ("Violence or Threats", Icons.personal_injury_outlined),
      ("Intellectual Property Violation", Icons.copyright_outlined),
      ("Suicide or Self-harm", Icons.health_and_safety_outlined),
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetCtx) {
        final col = AppColors.of(context);
        return Container(
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 16),
              Text(
                "Why are you reporting this?",
                style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text),
              ),
              const SizedBox(height: 4),
              Text(
                "Your report is anonymous. We review all reports.",
                style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
              ),
              const SizedBox(height: 16),
              ...reasons.map((r) => ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: AppConstants.inkColor.withValues(alpha: 0.06), shape: BoxShape.circle),
                  child: Icon(r.$2, color: AppConstants.inkColor, size: 20),
                ),
                title: Text(r.$1, style: GoogleFonts.dmSans(fontWeight: FontWeight.w600, fontSize: 14, color: col.text)),
                trailing: Icon(Icons.chevron_right_rounded, color: col.muted),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _submitReport(context, post, r.$1, svc);
                },
              )),
            ],
          ),
        );
      },
    );
  }

  static Future<void> _submitReport(BuildContext context, PostModel post, String reason, SupabaseService svc) async {
    try {
      await svc.reportPost(
        postId: post.originalPostId ?? post.id,
        reportedUid: post.authorUid,
        reason: reason,
      );
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Report submitted. Thank you for keeping the community safe.", style: GoogleFonts.dmSans()),
          backgroundColor: AppConstants.inkColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Failed to submit report. Please try again.", style: GoogleFonts.dmSans()),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  static void _confirmBlock(
    BuildContext context,
    String authorUid,
    String authorName,
    SupabaseService svc,
    void Function(String)? onBlocked,
  ) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Block $authorName?", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16)),
        content: Text(
          "Blocking will remove them from your followers/following and hide all their content from you and vice versa.",
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              await svc.blockUserByMe(authorUid);
              onBlocked?.call(authorUid);
            },
            child: Text("BLOCK", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  /// Moderator warning dialog (requirement #5) — sends a warning to the
  /// post's author via the admin_warn_user RPC.
  static void _showModeratorWarnDialog(BuildContext context, PostModel post, SupabaseService svc) {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Warn @${post.authorUsername ?? 'writer'}", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              "The writer will receive this warning in their inbox.",
              style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              maxLines: 3,
              maxLength: 300,
              decoration: InputDecoration(
                hintText: "Reason for warning (optional)",
                hintStyle: GoogleFonts.dmSans(fontSize: 13),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                isDense: true,
              ),
              style: GoogleFonts.dmSans(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              final reason = controller.text.trim().isNotEmpty
                  ? controller.text.trim()
                  : "Community guidelines warning from the moderation team";
              Navigator.pop(ctx);
              try {
                await svc.adminWarnUser(targetUid: post.authorUid, reason: reason);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text("Warning sent to @${post.authorUsername ?? 'writer'}.", style: GoogleFonts.dmSans()),
                    backgroundColor: AppConstants.inkColor,
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ));
                }
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text("Could not send the warning. Please try again.", style: GoogleFonts.dmSans()),
                    backgroundColor: Colors.red,
                  ));
                }
              }
            },
            child: Text("SEND WARNING", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  static Future<bool?> _confirmModeratorDelete(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Remove this post?", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          "The post will be removed from Shabdika and the writer will be notified that it was removed by moderation.",
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text("REMOVE", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.red)),
          ),
        ],
      ),
    );
  }

  /// rev 21 — admin/moderator re-categorizes a post into (or out of) the 18+
  /// category via admin_set_post_age_restricted. Marking 18+ approves the
  /// post for the age gate immediately (the moderation action IS the review)
  /// and the author is notified server-side. [onEdited] lets the host screen
  /// swap in the updated post so the 18+ badge updates without a refetch.
  static Future<void> _confirmAgeRestriction(
    BuildContext context,
    PostModel post,
    bool restricted,
    SupabaseService svc, {
    void Function(PostModel updated)? onEdited,
  }) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          restricted ? "Move to 18+ category?" : "Remove from 18+ category?",
          style: GoogleFonts.dmSans(fontWeight: FontWeight.bold),
        ),
        content: Text(
          restricted
              ? "Only age-verified readers will be able to view this post, and the writer will be notified of the change."
              : "This post will become visible to all readers again, and the writer will be notified of the change.",
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(restricted ? "MOVE TO 18+" : "REMOVE 18+",
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: const Color(0xFFB3261E))),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await svc.adminSetPostAgeRestricted(post.originalPostId ?? post.id, restricted);
      final updated = post.copyWith(
        ageRestricted: restricted,
        reviewStatus: restricted ? 'approved' : null,
      );
      onEdited?.call(updated);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
            restricted
                ? "Post moved to the 18+ category. Only age-verified readers can view it now."
                : "Post removed from the 18+ category.",
            style: GoogleFonts.dmSans(),
          ),
          backgroundColor: AppConstants.inkColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text("Could not update the post's 18+ category. Please try again.",
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  static Future<bool?> _confirmDelete(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Delete permanently?", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          "Your soulful piece, along with its likes and comments, will be etched away forever.",
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text("DELETE", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.red)),
          ),
        ],
      ),
    );
  }
}
