import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/post_model.dart';
import '../services/stories_service.dart';
import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../screens/chat/share_target_picker_screen.dart';

// Task 47: real brand logos.
//
// We previously used `font_awesome_flutter` for these 4 brand icons
// (WhatsApp, X, Facebook, Instagram). However, font_awesome_flutter's
// 10.x line `extends IconData`, which Flutter 3.38+ marks as `final` +
// `@RecordUse`, breaking the build with:
//   Error: The class 'IconData' can't be extended outside of its
//   library because it's a final class.
// font_awesome_flutter 11.0.0 fixes this but introduces a breaking API
// change (`FaIconData` wrapper, no longer an `IconData`). Rather than
// chase the moving target, we now construct the `IconData` directly
// using the same code points + font family that font_awesome_flutter
// used under the hood. The font files remain bundled with the app via
// the `font_awesome_flutter` package's font assets — the package stays
// listed as a dependency ONLY for its bundled font files, NOT for any
// Dart code. This avoids the `extends IconData` compile error while
// keeping the exact same icon glyphs.
//
// Code points (from font_awesome_flutter 10.x source):
//   WhatsApp    0xf232  (FontAwesomeBrands)
//   X (Twitter) 0xe61b  (FontAwesomeBrands)
//   Facebook F  0xf39e  (FontAwesomeBrands)
//   Instagram   0xf16d  (FontAwesomeBrands)
class _BrandIcons {
  static const _fontFamily = 'FontAwesomeBrands';
  static const _fontPackage = 'font_awesome_flutter';

  static const IconData whatsapp =
      IconData(0xf232, fontFamily: _fontFamily, fontPackage: _fontPackage);
  static const IconData xTwitter =
      IconData(0xe61b, fontFamily: _fontFamily, fontPackage: _fontPackage);
  static const IconData facebookF =
      IconData(0xf39e, fontFamily: _fontFamily, fontPackage: _fontPackage);
  static const IconData instagram =
      IconData(0xf16d, fontFamily: _fontFamily, fontPackage: _fontPackage);
}

/// Task 46 — Instagram-style share sheet for any post.
///
///   • "Send in Message" → pick from your followers + following (Instagram
///     style, multi-select) → the post lands in their DMs as a rich card.
///   • Platform row → WhatsApp, X, Facebook, Instagram + More (system sheet).
///   • Every share path runs through [SupabaseService.incrementShareCount]
///     so the existing share counter + rewards ledger keep working.
class PostShareSheet {
  PostShareSheet._();

  /// Canonical public URL for a post — served by the Shabdika share-landing
  /// Supabase Edge Function (branded OG-preview page + "open in app" deep
  /// link). Task 47: replaces the old Firebase hosting URL that 404'd.
  static String postUrl(String postId) =>
      'https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/share-landing?id=$postId';

  static void show(BuildContext context, PostModel post) {
    final col = AppColors.of(context);
    final targetId = post.originalPostId ?? post.id;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetCtx) {
        return Container(
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 34),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Share',
                style: GoogleFonts.playfairDisplay(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: col.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                post.title?.isNotEmpty == true
                    ? post.title!
                    : 'Share this piece with the world',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
              ),
              const SizedBox(height: 16),

              // ── Share to Story (Task 59) ────────────────────────────
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [
                        Color(0xFF833AB4),
                        Color(0xFFFD1D1D),
                        Color(0xFFFCB045),
                      ],
                    ),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.auto_awesome,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                title: Text(
                  'Share to Story',
                  style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: col.text,
                  ),
                ),
                subtitle: Text(
                  'Plays inside a story on your profile for 24 hours',
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: col.muted),
                onTap: () => _shareToStory(context, sheetCtx, targetId),
              ),

              const Divider(height: 20),

              // ── Send in Message ────────────────────────────────────────
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: AppConstants.inkColor.withValues(alpha: 0.08),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.send_rounded,
                    color: AppConstants.inkColor,
                    size: 20,
                  ),
                ),
                title: Text(
                  'Send in Message',
                  style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: col.text,
                  ),
                ),
                subtitle: Text(
                  'Share to your followers & following',
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: col.muted),
                onTap: () async {
                  final sent = await Navigator.push<bool>(
                    sheetCtx,
                    MaterialPageRoute(
                      builder: (_) => ShareTargetPickerScreen(
                        post: post,
                        postUrl: postUrl(targetId),
                      ),
                    ),
                  );
                  if (sheetCtx.mounted && sent == true) Navigator.pop(sheetCtx);
                },
              ),

              const Divider(height: 20),

              // ── Platforms ──────────────────────────────────────────────
              Text(
                'Share on',
                style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.bold,
                  color: col.muted,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _PlatformButton(
                    label: 'WhatsApp',
                    color: const Color(0xFF25D366),
                    icon: _BrandIcons.whatsapp,
                    onTap: () => _launch(
                      context,
                      'https://wa.me/?text=${Uri.encodeComponent('${_shareText(post)}\n${postUrl(targetId)}')}',
                      targetId,
                    ),
                  ),
                  _PlatformButton(
                    label: 'X',
                    color: Colors.black,
                    icon: _BrandIcons.xTwitter,
                    onTap: () => _launch(
                      context,
                      'https://twitter.com/intent/tweet?text=${Uri.encodeComponent(_shareText(post))}&url=${Uri.encodeComponent(postUrl(targetId))}',
                      targetId,
                    ),
                  ),
                  _PlatformButton(
                    label: 'Facebook',
                    color: const Color(0xFF1877F2),
                    icon: _BrandIcons.facebookF,
                    onTap: () => _launch(
                      context,
                      'https://www.facebook.com/sharer/sharer.php?u=${Uri.encodeComponent(postUrl(targetId))}',
                      targetId,
                    ),
                  ),
                  _PlatformButton(
                    label: 'Instagram',
                    gradient: const LinearGradient(
                      colors: [
                        Color(0xFF833AB4),
                        Color(0xFFFD1D1D),
                        Color(0xFFFCB045),
                      ],
                    ),
                    icon: _BrandIcons.instagram,
                    onTap: () => _shareInstagram(context, targetId),
                  ),
                  _PlatformButton(
                    label: 'More',
                    color: col.muted,
                    icon: Icons.ios_share_rounded,
                    onTap: () => _systemShare(context, post, targetId),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // ── Copy link ────────────────────────────────────────────
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.link_rounded,
                    color: AppConstants.goldColor,
                    size: 20,
                  ),
                ),
                title: Text(
                  'Copy Link',
                  style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 14.5,
                    color: col.text,
                  ),
                ),
                onTap: () async {
                  await Clipboard.setData(
                    ClipboardData(text: postUrl(targetId)),
                  );
                  SupabaseService.instance.incrementShareCount(targetId);
                  if (sheetCtx.mounted) {
                    Navigator.pop(sheetCtx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Link copied!',
                          style: GoogleFonts.dmSans(),
                        ),
                        backgroundColor: AppConstants.inkColor,
                        behavior: SnackBarBehavior.floating,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    );
                  }
                },
              ),
            ],
          ),
        );
      },
    );
  }

  static String _shareText(PostModel post) {
    final title = post.title?.trim();
    if (title != null && title.isNotEmpty) return '"$title" — Shabdika';
    final content = (post.content ?? '').trim();
    if (content.length > 60) return '"${content.substring(0, 60)}…" — Shabdika';
    if (content.isNotEmpty) return '"$content" — Shabdika';
    return 'Check out this piece on Shabdika';
  }

  /// Task 59 — embeds the post/reel into the caller's story as a playable
  /// card (server-side `create_post_share_story`). The RPC already bumps the
  /// share counter + records the rewards share, so nothing extra is needed.
  static Future<void> _shareToStory(
    BuildContext context,
    BuildContext sheetCtx,
    String targetId,
  ) async {
    try {
      await StoriesService.instance.sharePostToStory(targetId);
      if (!sheetCtx.mounted) return;
      Navigator.pop(sheetCtx);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Added to your story ✨',
            style: GoogleFonts.dmSans(),
          ),
          backgroundColor: AppConstants.inkColor,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } on StoriesException catch (e) {
      if (!sheetCtx.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message, style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } catch (_) {
      if (!sheetCtx.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Could not share to your story. Please try again.',
            style: GoogleFonts.dmSans(),
          ),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }
  }

  static Future<void> _launch(
    BuildContext context,
    String url,
    String targetId,
  ) async {
    SupabaseService.instance.incrementShareCount(targetId);
    final uri = Uri.parse(url);
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && context.mounted)
        _toast(context, 'Could not open the app. Link copied instead!');
      if (!ok) await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {
      if (context.mounted)
        _toast(context, 'Could not open the app. Link copied instead!');
      await Clipboard.setData(ClipboardData(text: url));
    }
  }

  /// Instagram has no public web share intent — copy the link, then open the
  /// app so the user can paste it into a story or DM.
  static Future<void> _shareInstagram(
    BuildContext context,
    String targetId,
  ) async {
    SupabaseService.instance.incrementShareCount(targetId);
    await Clipboard.setData(ClipboardData(text: postUrl(targetId)));
    try {
      await launchUrl(
        Uri.parse('https://instagram.com'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
    if (context.mounted)
      _toast(context, 'Link copied — paste it in your Instagram story or DM');
  }

  static Future<void> _systemShare(
    BuildContext context,
    PostModel post,
    String targetId,
  ) async {
    SupabaseService.instance.incrementShareCount(targetId);
    await SharePlus.instance.share(
      ShareParams(text: '${_shareText(post)}\n${postUrl(targetId)}'),
    );
  }

  static void _toast(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: GoogleFonts.dmSans()),
        backgroundColor: AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}

class _PlatformButton extends StatelessWidget {
  final String label;

  /// Solid brand colour for non-gradient buttons. Gradient buttons
  /// (Instagram) may omit it — the gradient drives both bg and icon.
  final Color? color;
  final LinearGradient? gradient;
  final IconData icon;
  final VoidCallback onTap;

  const _PlatformButton({
    required this.label,
    this.color,
    required this.icon,
    required this.onTap,
    this.gradient,
  });

  @override
  Widget build(BuildContext context) {
    final Color solid = color ?? AppColors.of(context).muted;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient:
                  gradient ??
                  LinearGradient(
                    colors: [
                      solid.withValues(alpha: 0.12),
                      solid.withValues(alpha: 0.12),
                    ],
                  ),
            ),
            child: Icon(
              icon,
              color: gradient != null ? Colors.white : solid,
              size: 22,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: GoogleFonts.dmSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: AppColors.of(context).subtext,
            ),
          ),
        ],
      ),
    );
  }
}
