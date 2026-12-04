// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';

import 'poetry_editor_screen.dart';
import 'audio_recorder_screen.dart';
import 'media_upload_flow.dart'; // Shabdika 2.0: photo posts + Bytes
import '../audio/live_room_entry_screen.dart';
import '../main/home_feed_screen.dart';
import '../../services/firestore_service.dart';
import '../../services/supabase_service.dart';
import '../../models/post_model.dart';
import '../../widgets/age_content_gate.dart'; // Task 54: pending-review popup
import '../../widgets/restriction_popup.dart'; // Shabdika 3.0: restriction popup





class CreateChoiceSheet extends StatelessWidget {
  const CreateChoiceSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(28),
          topRight: Radius.circular(28),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: col.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              "What soul are you pouring today?",
              style: GoogleFonts.playfairDisplay(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: col.text,
              ),
            ),
            const SizedBox(height: 16),
            GridView.count(
              shrinkWrap: true,
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.1,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _buildOption(
                  context: context,
                  icon: Icons.edit_note_rounded,
                  label: "Poetry & Ghazal",
                  subtitle: "Rhymes of Soul",
                  color: AppConstants.goldColor,
                  onTap: () => _handlePoetryCreate(context, 'Poetry & Ghazal'),
                ),
                _buildOption(
                  context: context,
                  icon: Icons.podcasts_rounded,
                  label: "Live Room",
                  subtitle: "Voices in Real-time",
                  color: const Color(0xFF9C27B0), // Purple for Live
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (context) => const LiveRoomEntryScreen()),
                    );
                  },
                ),
                _buildOption(
                  context: context,
                  icon: Icons.mic_rounded,
                  label: "Record Voice",
                  subtitle: "Speak your heart",
                  color: const Color(0xFF2196F3),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (context) => AudioRecorderScreen()),
                    );
                  },
                ),
                _buildOption(
                  context: context,
                  icon: Icons.menu_book_rounded,
                  label: "Story",
                  subtitle: "Narrated Journeys",
                  color: const Color(0xFF4CAF50),
                  onTap: () => _handlePoetryCreate(context, 'Story'),
                ),
                // Shabdika 2.0: gallery photo posts + Instagram-style Bytes
                _buildOption(
                  context: context,
                  icon: Icons.photo_rounded,
                  label: "Upload Photo",
                  subtitle: "Share a picture",
                  color: const Color(0xFF00897B),
                  onTap: () {
                    final nav = Navigator.of(context);
                    nav.pop(); // close the sheet first
                    startPhotoPost(nav.context);
                  },
                ),
                _buildOption(
                  context: context,
                  icon: Icons.movie_creation_rounded,
                  label: "Add Byte",
                  subtitle: "Short videos",
                  color: const Color(0xFFE91E63),
                  onTap: () {
                    final nav = Navigator.of(context);
                    nav.pop(); // close the sheet first
                    startReelPost(nav.context);
                  },
                ),
              ],
            ),

          ],
        ),
      ),
    );
  }

  Future<void> _handlePoetryCreate(BuildContext context, String category) async {
    // Capture the NAVIGATOR's context — it stays mounted after the sheet
    // pops, so we can still show the review popup once publishing finishes.
    final nav = Navigator.of(context);
    Navigator.pop(context); // Close sheet
    final result = await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => PoetryEditorScreen(initialCategory: category)),
    );
    
    if (result != null && result is PostModel) {
      // Trigger Background Uploader
      if (result.status == 'draft') {
        try {
          await SupabaseService.instance.saveDraft(result);
        } catch (e) {
          // Shabdika 3.0 — restriction wiring (requirement #4/#5): the server
          // blocks draft saves for restricted accounts (posts insert). Show
          // the premium restriction popup and stop (no extra snackbar).
          debugPrint('saveDraft: $e');
          if (nav.context.mounted &&
              RestrictionPopup.maybeShowFromError(nav.context, e)) {
            return;
          }
          if (nav.context.mounted) {
            ScaffoldMessenger.of(nav.context).showSnackBar(
              const SnackBar(
                content: Text('Could not save the draft. Please try again.'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }
      } else {
        HomeFeedScreen.pendingUpload.value = result;
        try {
          await SupabaseService.instance.createPost(result);
          // Task 54 — age-restricted posts enter the review queue.
          if (result.ageRestricted && nav.context.mounted) {
            await showPendingReviewDialog(nav.context);
          }
        } catch (e) {
          // Task 54 hotfix — a failed publish used to escape uncaught
          // (silent nothing). Always tell the user what happened.
          debugPrint('poetry publish: $e');
          // Shabdika 3.0 — restriction wiring (requirement #4/#5): the
          // server raises ACCOUNT_RESTRICTED for restricted publishers;
          // show the premium popup and stop (no extra snackbar on top).
          if (nav.context.mounted &&
              RestrictionPopup.maybeShowFromError(nav.context, e)) {
            return;
          }
          if (nav.context.mounted) {
            ScaffoldMessenger.of(nav.context).showSnackBar(
              const SnackBar(
                content: Text('Could not publish. Please try again.'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        } finally {
          HomeFeedScreen.pendingUpload.value = null;
        }
      }
    }
  }

  Widget _buildOption({
    required IconData icon,
    required String label,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
    required BuildContext context,
  }) {
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: col.border),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.04),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: col.text,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                fontSize: 9,
                color: col.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
