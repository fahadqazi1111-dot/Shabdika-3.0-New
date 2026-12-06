// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/post_model.dart';
import '../screens/gifting/gift_picker_sheet.dart';
import '../screens/post_detail_screen.dart';
import '../screens/reels/reels_viewer_screen.dart';
import '../services/coin_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../utils/format_util.dart';
import 'natural_ratio_image.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Post of the Day (auto-featured)
//
// The server picks the post/Byte that collected the most likes in the last
// 24 h (get_post_of_the_day RPC). The feed injects this premium featured
// card after every two-three regular posts. Zero admin intervention.
// ═══════════════════════════════════════════════════════════════════════════

class PostOfTheDayCard extends StatelessWidget {
  final PostModel post;
  final int likesToday;
  final VoidCallback? onGiftSent;

  const PostOfTheDayCard({
    super.key,
    required this.post,
    this.likesToday = 0,
    this.onGiftSent,
  });

  void _open(BuildContext context) {
    if (post.type == 'reel') {
      Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => ReelsViewerScreen(initialPostId: post.id)));
    } else {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppConstants.goldColor.withOpacity(0.55), width: 1.3),
        boxShadow: [
          BoxShadow(
            color: AppConstants.goldColor.withOpacity(0.12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(19),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Premium gold header ribbon
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFFB8860B), AppConstants.goldColor, Color(0xFFF9E79F)],
              ),
            ),
            child: Row(children: [
              const Icon(Icons.emoji_events_rounded,
                  size: 16, color: Colors.black87),
              const SizedBox(width: 8),
              Text('POST OF THE DAY',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                      letterSpacing: 1.6)),
              const Spacer(),
              const Icon(Icons.auto_awesome_rounded,
                  size: 13, color: Colors.black54),
            ]),
          ),
          // Content preview — tap opens the post
          GestureDetector(
            onTap: () => _open(context),
            child: Container(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      CircleAvatar(
                        radius: 16,
                        backgroundColor:
                            AppConstants.goldColor.withOpacity(0.15),
                        backgroundImage: (post.authorImage != null &&
                                post.authorImage!.isNotEmpty)
                            ? NetworkImage(post.authorImage!)
                            : null,
                        child: (post.authorImage == null ||
                                post.authorImage!.isEmpty)
                            ? Text(post.authorName.isNotEmpty
                                ? post.authorName[0].toUpperCase()
                                : '?')
                            : null,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(post.authorName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                      color: col.text)),
                              // Revision 2 — the card shows EXACTLY the
                              // server's featured-window count (likes the
                              // post collected in the selection window).
                              // The old fallback to post.likesCount showed
                              // the ALL-TIME number labelled "today" — a
                              // wrong count is worse than a small one.
                              Text(
                                  '${FormatUtil.formatCount(likesToday)} ${likesToday == 1 ? 'like' : 'likes'} today',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 10.5, color: col.muted)),
                            ]),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppConstants.goldColor.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(
                              post.type == 'reel'
                                  ? Icons.flash_on_rounded
                                  : Icons.menu_book_rounded,
                              size: 12,
                              color: AppConstants.goldColor),
                          const SizedBox(width: 4),
                          Text(post.type == 'reel' ? 'Byte' : 'Post',
                              style: GoogleFonts.dmSans(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: AppConstants.goldColor)),
                        ]),
                      ),
                    ]),
                    const SizedBox(height: 12),
                    // Revision 1 — the preview shows the COMPLETE post text
                    // (no top/bottom cropping). Long poems wrap naturally;
                    // the card grows to fit while the design stays intact.
                    Text(
                      _previewText(),
                      style: GoogleFonts.dmSans(
                          fontSize: 14,
                          height: 1.6,
                          color: col.text,
                          fontStyle: FontStyle.italic),
                    ),
                    if (post.coverImageUrl != null &&
                        post.coverImageUrl!.isNotEmpty &&
                        post.type != 'poetry') ...[
                      const SizedBox(height: 12),
                      // Revision 1 — full-bleed preview at the image's
                      // natural aspect ratio. Nothing is cut off top or
                      // bottom anymore (the old fixed 130px cover chopped
                      // tall media); extreme ratios letterbox gracefully.
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: NaturalRatioImage(
                          imageUrl: post.coverImageUrl!,
                          minRatio: 0.75,
                          maxRatio: 1.91,
                          letterboxColor: col.card,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Row(children: [
                      // Gift the champion directly from the featured card
                      Expanded(
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor:
                                AppConstants.goldColor,
                            foregroundColor: Colors.black,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () async {
                            final sent = await GiftPickerSheet.show(
                              context,
                              post.originalPostId ?? post.id,
                              authorName: post.authorName,
                              isReel: post.type == 'reel',
                            );
                            if (sent) {
                              CoinService.instance.loadWallet();
                              onGiftSent?.call();
                            }
                          },
                          icon: const Icon(Icons.card_giftcard_rounded,
                              size: 17),
                          label: Text('Send Gift',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF6A0DAD),
                            side: BorderSide(
                                color: const Color(0xFF6A0DAD)
                                    .withOpacity(0.45)),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () => _open(context),
                          icon: const Icon(Icons.arrow_forward_rounded,
                              size: 16),
                          label: Text('View',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ]),
                  ]),
            ),
          ),
        ]),
      ),
    );
  }

  String _previewText() {
    final raw = post.caption ?? post.content ?? post.title ?? '';
    return raw.trim().isEmpty ? 'A beautiful piece of the day' : raw.trim();
  }
}
