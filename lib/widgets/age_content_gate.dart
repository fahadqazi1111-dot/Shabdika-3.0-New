// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// Task 54 — Age-restricted content toolkit.
//
//  • AgeGateBlur        — blurs any media behind a cute overlay badge
//                         ("Age restricted" / "Pending review" / "Rejected")
//  • ensureAgeVerified  — one-time 18+ date-of-birth verification dialog
//  • showPendingReviewDialog — the cute "your post is in review" popup that
//                         appears right after publishing an age-restricted post

import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/post_model.dart';
import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Blur gate
// ─────────────────────────────────────────────────────────────────────────────

/// Wraps [child] (usually a photo / reel cover / video poster) with a blur
/// + branded overlay. The whole area is tappable via [onTap].
class AgeGateBlur extends StatelessWidget {
  final Widget child;
  final String label;
  final String? subtitle;
  final Color accent;
  final IconData icon;
  final VoidCallback onTap;

  const AgeGateBlur({
    super.key,
    required this.child,
    required this.label,
    required this.accent,
    required this.icon,
    required this.onTap,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    // NO StackFit.expand here — in feeds/details this widget sits inside
    // unbounded-height scroll columns (Task 52 lesson: Stack(fit: expand)
    // under unbounded constraints explodes at layout time). The stack sizes
    // itself to the media child (which is aspect-ratio bounded), and every
    // overlay is Positioned.fill so it matches the media's size exactly.
    //
    // Task 55 fix — the badge overlay MUST be Positioned.fill, never a bare
    // Center: a bare Center receives the stack's loose incoming constraints
    // (unbounded height inside scroll columns), shrink-wraps to the badge's
    // own height and is then pinned at the Stack's default topStart alignment
    // — the badge ended up tucked into the top edge of the media. Inside a
    // Positioned.fill the Center always resolves against the media's final
    // bounds, so the badge is perfectly centered in every context.
    return Stack(
      children: [
        child,
        Positioned.fill(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
            child: child,
          ),
        ),
        Positioned.fill(
          child: ColoredBox(color: Colors.black.withOpacity(0.34)),
        ),
        Positioned.fill(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.55),
                    shape: BoxShape.circle,
                    border: Border.all(color: accent, width: 1.6),
                  ),
                  child: Icon(icon, color: accent, size: 22),
                ),
                const SizedBox(height: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.55),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: accent.withOpacity(0.7)),
                  ),
                  child: Text(
                    label,
                    style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.4,
                      color: Colors.white,
                    ),
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Text(
                      subtitle!,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 9, color: Colors.white70),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Positioned.fill(
          child: GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
          ),
        ),
      ],
    );
  }
}

/// Badge data for a post depending on its age/review state.
/// Returns null when the post needs no gate on public surfaces.
class AgeGateBadge {
  final String label;
  final String? subtitle;
  final Color accent;
  final IconData icon;
  const AgeGateBadge(this.label, this.accent, this.icon, {this.subtitle});
}

AgeGateBadge? ageGateBadgeFor(PostModel post, {required bool isOwn}) {
  if (post.isPendingReview) {
    return AgeGateBadge(
      'Pending review',
      const Color(0xFFFFB300),
      Icons.hourglass_top_rounded,
      subtitle: 'Our team usually reviews within 24 hours',
    );
  }
  if (post.isRejected) {
    return AgeGateBadge(
      'Rejected',
      const Color(0xFFEF5350),
      Icons.block_rounded,
      subtitle: isOwn ? 'This post was not approved' : null,
    );
  }
  if (post.isAgeGated) {
    return AgeGateBadge(
      'Age restricted',
      AppConstants.goldColor,
      Icons.lock_rounded,
      subtitle: isOwn ? null : '18+ • verify once to view',
    );
  }
  return null;
}

// ─────────────────────────────────────────────────────────────────────────────
// One-time age verification
// ─────────────────────────────────────────────────────────────────────────────

/// Ensures the viewer passed the one-time 18+ verification.
/// Returns true when verified (already before, or successfully now).
Future<bool> ensureAgeVerified(BuildContext context) async {
  final already = await SupabaseService.instance.isAgeVerified();
  if (already) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => const AgeVerifyDialog(),
  );
  return ok ?? false;
}

class AgeVerifyDialog extends StatefulWidget {
  const AgeVerifyDialog({super.key});

  @override
  State<AgeVerifyDialog> createState() => _AgeVerifyDialogState();
}

class _AgeVerifyDialogState extends State<AgeVerifyDialog> {
  bool _checking = false;

  Future<void> _pickAndVerify() async {
    if (_checking) return;
    final now = DateTime.now();
    final dob = await showDatePicker(
      context: context,
      initialDate: DateTime(now.year - 20, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: now,
      helpText: 'Select your date of birth',
      cancelText: 'Cancel',
      confirmText: 'Confirm',
    );
    if (dob == null || !mounted) return;

    setState(() => _checking = true);
    final age = now.year - dob.year;
    if (age < 18) {
      setState(() => _checking = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'You must be 18 or older to view age-restricted posts.',
            style: GoogleFonts.dmSans(),
          ),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.red.shade700,
        ),
      );
      return;
    }

    final ok = await SupabaseService.instance.verifyMyAge(dob);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() => _checking = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Verification failed. Please try again.',
            style: GoogleFonts.dmSans(),
          ),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppConstants.goldColor.withOpacity(0.35)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withOpacity(0.12),
                shape: BoxShape.circle,
                border: Border.all(color: AppConstants.goldColor, width: 1.6),
              ),
              child: const Icon(Icons.verified_user_rounded,
                  color: AppConstants.goldColor, size: 30),
            ),
            const SizedBox(height: 14),
            Text(
              'Age verification',
              style: GoogleFonts.playfairDisplay(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: col.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'This post has age-restricted content (18+).\n'
              'Confirm your date of birth once — we won\u2019t ask again.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 12.5, height: 1.5, color: col.muted),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton.icon(
                onPressed: _checking ? null : _pickAndVerify,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.goldColor,
                  disabledBackgroundColor:
                      AppConstants.goldColor.withOpacity(0.4),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: _checking
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.black))
                    : const Icon(Icons.cake_rounded,
                        color: Colors.black, size: 20),
                label: Text(
                  _checking ? 'Checking…' : 'Select date of birth',
                  style: GoogleFonts.dmSans(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.black),
                ),
              ),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text('Not now',
                  style: GoogleFonts.dmSans(
                      fontSize: 12, color: col.muted)),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Cute "pending review" popup after publishing
// ─────────────────────────────────────────────────────────────────────────────

/// Shown right after publishing an age-restricted post.
Future<void> showPendingReviewDialog(BuildContext context) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      final col = AppColors.of(dialogContext);
      return Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: BorderRadius.circular(24),
            border:
                Border.all(color: AppConstants.goldColor.withOpacity(0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withOpacity(0.12),
                  shape: BoxShape.circle,
                  border:
                      Border.all(color: AppConstants.goldColor, width: 1.6),
                ),
                child: const Icon(Icons.hourglass_top_rounded,
                    color: AppConstants.goldColor, size: 32),
              ),
              const SizedBox(height: 16),
              Text(
                'Post submitted!',
                style: GoogleFonts.playfairDisplay(
                  fontSize: 21,
                  fontWeight: FontWeight.w600,
                  color: col.text,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Your post is in review. Our team will review it — '
                'usually takes 24 hours.\n\n'
                'You can follow its status on your profile — '
                'we\u2019ll notify you as soon as it\u2019s approved.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 12.5, height: 1.55, color: col.muted),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  child: Text(
                    'Got it',
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.black),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Media gate for detail/pager views
// ─────────────────────────────────────────────────────────────────────────────

/// Wraps bounded media (photo cover / reel cover) with the age gate when the
/// viewer hasn't passed 18+ verification yet. Own posts are never gated.
class AgeMediaGate extends StatefulWidget {
  final PostModel post;
  final Widget child;

  const AgeMediaGate({super.key, required this.post, required this.child});

  @override
  State<AgeMediaGate> createState() => _AgeMediaGateState();
}

class _AgeMediaGateState extends State<AgeMediaGate> {
  bool? _locked; // null = resolving (renders blurred to avoid content flash)

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    final isOwn =
        widget.post.authorUid == SupabaseService.instance.currentUid;
    if (!widget.post.isAgeGated || isOwn) {
      if (mounted) setState(() => _locked = false);
      return;
    }
    final verified = await SupabaseService.instance.isAgeVerified();
    if (mounted) setState(() => _locked = !verified);
  }

  Future<void> _unlock() async {
    final ok = await ensureAgeVerified(context);
    if (ok && mounted) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_locked == false) return widget.child;
    return AgeGateBlur(
      child: widget.child,
      label: 'Age restricted',
      subtitle: '18+ • verify once to view',
      accent: AppConstants.goldColor,
      icon: Icons.lock_rounded,
      onTap: _unlock,
    );
  }
}
