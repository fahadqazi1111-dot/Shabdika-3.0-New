import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../models/post_model.dart';
import '../utils/constants.dart';
import '../utils/image_util.dart';
import '../screens/reels/reels_viewer_screen.dart'; // Task 46: reel detail → viewer
import 'natural_ratio_image.dart'; // Task 46: no-crop media
import 'soulful_audio_player_widget.dart';
import 'age_content_gate.dart'; // Task 54: age media gate

class SocialPostContent extends StatelessWidget {
  final PostModel post;
  final bool isDetailView;
  final bool isFeed;

  const SocialPostContent({
    super.key,
    required this.post,
    this.isDetailView = false,
    this.isFeed = false,
  });

  Color? _parseColor(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      final s = value.trim();
      final asInt = int.tryParse(s);
      if (asInt != null) return Color(asInt);
      final hex = s.startsWith('#') ? s : '#$s';
      final parsed = hex.length == 7
          ? '0xFF${hex.substring(1)}'
          : hex.replaceAll('#', '0xFF');
      return Color(int.parse(parsed));
    } catch (_) {
      return null;
    }
  }

  Color _resolveTextColor(bool hasImage) {
    // Task 68 — a user-chosen text color ALWAYS wins (poetry editor "Aa"
    // strip), including over mood wallpapers. The wallpaper path draws its
    // own scrim so dark text stays readable.
    final tc = _parseColor(post.textColor);
    if (tc != null) return tc;
    if (hasImage) return Colors.white;
    final bg = _parseColor(post.backgroundColor);
    if (bg != null) return bg.computeLuminance() < 0.5 ? Colors.white : AppConstants.inkColor;
    return Colors.white;
  }

  @override
  Widget build(BuildContext context) {
    final bool isAudio = post.type == 'audio';
    final bool hasImage = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;

    if (isAudio) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: isDetailView ? 1.2 : 1.5,
            child: hasImage
                ? SoulfulImage(imageUrl: post.coverImageUrl!, fit: BoxFit.cover)
                : Container(
                    decoration: BoxDecoration(color: AppConstants.inkColor.withValues(alpha: 0.08)),
                    child: const Icon(Icons.music_note, size: 64, color: AppConstants.goldColor),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SoulfulAudioPlayer(post: post),
          ),
        ],
      );
    }

    // Task 46 — photo posts: the picture IS the post. Rendered at its natural
    // ratio (no crop, no dark scrim); the caption shows in the section below.
    // Task 54 — gated for unverified viewers when age-restricted.
    if (hasImage && post.type == 'photo') {
      return AgeMediaGate(
        post: post,
        child: NaturalRatioImage(imageUrl: post.coverImageUrl!),
      );
    }

    // Task 46 — reel posts in detail/pager views: natural-ratio cover + play
    // badge, tap opens the full vertical reels viewer (video never plays
    // inline here).
    if (hasImage && post.type == 'reel') {
      return AgeMediaGate(
        post: post,
        child: GestureDetector(
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: post.id))),
        child: NaturalRatioImage(
          imageUrl: post.coverImageUrl!,
          overlayChildren: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black.withValues(alpha: 0.45)],
                ),
              ),
            ),
            Center(
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white70, width: 1.6),
                ),
                child: const Icon(Icons.play_arrow_rounded, size: 40, color: Colors.white),
              ),
            ),
            Positioned(
              right: 12,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text('REEL', style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white70, letterSpacing: 1)),
              ),
            ),
          ],
        ),
      ),
      );
    }

    // Text Post
    final bgColor = _parseColor(post.backgroundColor) ?? AppConstants.inkColor;

    final textColor = _resolveTextColor(hasImage);

    // Feed view: fixed square aspect ratio for uniform grid look.
    // Detail view: minimum height = screen width so the card looks identical to
    // the feed card; for long poems the box grows beyond the minimum naturally.
    if (!isDetailView) {
      return AspectRatio(
        aspectRatio: 1.0,
        child: _buildTextPostInner(bgColor, textColor, hasImage),
      );
    }

    return LayoutBuilder(
      builder: (ctx, constraints) => IntrinsicHeight(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxWidth),
          child: _buildTextPostInner(bgColor, textColor, hasImage),
        ),
      ),
    );
  }

  Widget _buildTextPostInner(Color bgColor, Color textColor, bool hasImage) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: hasImage ? Colors.transparent : bgColor,
        image: hasImage
            ? DecorationImage(image: ImageUtil.getImageProvider(post.coverImageUrl!), fit: BoxFit.cover)
            : null,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Container(
            decoration: BoxDecoration(
              color: hasImage ? Colors.black.withValues(alpha: 0.35) : Colors.transparent,
            ),
            padding: EdgeInsets.fromLTRB(
              isDetailView ? 32 : 40,
              isDetailView ? 54 : 68,
              isDetailView ? 32 : 40,
              // Extra bottom padding in detail view so text clears the author watermark.
              isDetailView ? 48 : 68,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.max,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (post.title != null && post.title!.isNotEmpty) ...[
                  Text(
                    post.title!.toUpperCase(),
                    textAlign: _postTextAlign,
                    textDirection: _postTextDirection,
                    style: _getPostStyle(post.fontStyle, isDetailView, textColor).copyWith(
                      fontSize: isDetailView ? 22 : 18,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 2,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(width: 40, height: 1, color: textColor.withValues(alpha: 0.3)),
                  const SizedBox(height: 24),
                ],
                // Detail view: let the text expand to its full natural height.
                // Feed view: keep Expanded so the card maintains the square ratio.
                if (isDetailView)
                  Text(
                    post.content ?? "",
                    textAlign: _postTextAlign,
                    textDirection: _postTextDirection,
                    style: _getPostStyle(post.fontStyle, isDetailView, textColor),
                  )
                else
                  Expanded(
                    child: Center(
                      child: isFeed && (post.content?.length ?? 0) > 200
                          ? Text(
                              "${post.content!.substring(0, 200)}...",
                              textAlign: _postTextAlign,
                              textDirection: _postTextDirection,
                              style: _getPostStyle(post.fontStyle, isDetailView, textColor),
                            )
                          : SingleChildScrollView(
                              child: Text(
                                post.content ?? "",
                                textAlign: _postTextAlign,
                                textDirection: _postTextDirection,
                                style: _getPostStyle(post.fontStyle, isDetailView, textColor),
                              ),
                            ),
                    ),
                  ),
              ],
            ),
          ),

          // Branding Watermark (Bottom Left)
          Positioned(
            bottom: 12,
            left: 14,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_awesome, size: 10, color: textColor.withValues(alpha: 0.3)),
                const SizedBox(width: 4),
                Text(
                  "शब्दिका",
                  style: GoogleFonts.dmSans(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 2,
                    color: textColor.withValues(alpha: 0.3),
                  ),
                ),
              ],
            ),
          ),

          // Read More button (Bottom Center) — feed only
          if (isFeed && (post.content?.length ?? 0) > 200)
            Positioned(
              bottom: 10,
              left: 0,
              right: 0,
              child: Center(
                child: TextButton.icon(
                  onPressed: () {},
                  icon: Icon(Icons.arrow_forward_rounded, size: 14, color: AppConstants.goldColor.withValues(alpha: 0.8)),
                  label: Text("READ MORE", style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold, color: AppConstants.goldColor.withValues(alpha: 0.8))),
                  style: TextButton.styleFrom(
                    backgroundColor: textColor.withValues(alpha: 0.12),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ),
            ),

          // Author credit (Bottom Right)
          if (post.authorUsername != null && post.authorUsername!.isNotEmpty)
            Positioned(
              bottom: 12,
              right: 14,
              child: Text(
                "— ${post.authorUsername}",
                style: GoogleFonts.dmSans(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: textColor.withValues(alpha: 0.65),
                ),
              ),
            ),
        ],
      ),
    );
  }

  TextStyle _getPostStyle(String? font, bool isDetail, Color color) {
    final double baseSize = isDetail ? 18 : 16;
    const double height = 1.8;
    switch (font) {
      case 'Playfair Display': return GoogleFonts.playfairDisplay(fontSize: baseSize + 2, color: color, height: height, fontWeight: FontWeight.w500);
      case 'Roboto': return GoogleFonts.roboto(fontSize: baseSize, color: color, height: height);
      case 'Lora': return GoogleFonts.lora(fontSize: baseSize + 1, color: color, height: height);
      case 'Oswald': return GoogleFonts.oswald(fontSize: baseSize, color: color, height: height);
      // Shabdika 3.0 — Hindi (Devanagari) fonts.
      case 'Hind': return GoogleFonts.hind(fontSize: baseSize, color: color, height: height);
      case 'Mukta': return GoogleFonts.mukta(fontSize: baseSize, color: color, height: height);
      case 'Noto Sans Devanagari': return GoogleFonts.notoSansDevanagari(fontSize: baseSize, color: color, height: height);
      case 'Rozha One': return GoogleFonts.rozhaOne(fontSize: baseSize + 2, color: color, height: height);
      case 'Kalam': return GoogleFonts.kalam(fontSize: baseSize, color: color, height: height);
      default: return GoogleFonts.dmSans(fontSize: baseSize, color: color, height: height);
    }
  }

  // ── Shabdika 3.0 — alignment + RTL rendering ──────────────────────────

  /// Renders the post with the alignment saved in the writing editor
  /// (posts.text_align). Posts without a saved value keep the original
  /// centered look.
  TextAlign get _postTextAlign {
    switch (post.textAlign) {
      case 'left':
        return TextAlign.left;
      case 'right':
        return TextAlign.right;
      default:
        return TextAlign.center;
    }
  }

  /// Urdu (Arabic-script) posts render right-to-left so bidi text shapes
  /// correctly; everything else keeps the inherited direction.
  TextDirection? get _postTextDirection {
    if (post.textAlign == 'right' && _isArabicScript(post.content ?? '')) {
      return TextDirection.rtl;
    }
    return null;
  }

  static bool _isArabicScript(String text) {
    var arabic = 0;
    var total = 0;
    for (final rune in text.runes) {
      if (rune == 0x20 || rune == 0x0A || rune == 0x09 || rune == 0x0D) continue;
      if (rune >= 0x30 && rune <= 0x39) continue;
      total++;
      if ((rune >= 0x0600 && rune <= 0x06FF) ||
          (rune >= 0x0750 && rune <= 0x077F) ||
          (rune >= 0xFB50 && rune <= 0xFDFF) ||
          (rune >= 0xFE70 && rune <= 0xFEFF)) {
        arabic++;
      }
    }
    return total > 0 && arabic * 2 >= total;
  }

}
