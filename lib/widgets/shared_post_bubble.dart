import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/post_model.dart';
import '../screens/post_detail_screen.dart';
import '../screens/reels/reels_viewer_screen.dart';
import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../utils/image_util.dart';

/// Task 46 — a post shared inside a DM renders as a rich card (Instagram
/// style) instead of a bare link bubble. The message content stays the plain
/// deep-link text, so no DB schema change is needed; [matches] detects it and
/// [extractPostId] pulls the id back out.
class SharedPostBubble extends StatefulWidget {
  final String postId;
  final bool mine;
  final DateTime createdAt;
  final bool read;
  final VoidCallback? onLongPress;

  const SharedPostBubble({
    super.key,
    required this.postId,
    required this.mine,
    required this.createdAt,
    this.read = false,
    this.onLongPress,
  });

  /// Post deep links look like:
  ///   • https://shabkda-4a767.web.app/post/<uuid>   (legacy Firebase)
  ///   • shabdika://post/<uuid>                      (custom scheme)
  ///   • https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/share-landing?id=<uuid>
  ///     (Task 47 Supabase share-landing page — the new canonical share URL)
  /// One capture group = post id in every branch, so extractPostId stays
  /// untouched.
  static final RegExp linkPattern = RegExp(
    r'(?:shabkda-4a767\.web\.app/post/|shabdika://post/|share-landing\?id=)([0-9a-fA-F\-]{8,40})',
  );

  static bool matches(String content) => linkPattern.hasMatch(content.trim());

  static String? extractPostId(String content) =>
      linkPattern.firstMatch(content.trim())?.group(1);

  @override
  State<SharedPostBubble> createState() => _SharedPostBubbleState();
}

class _SharedPostBubbleState extends State<SharedPostBubble> {
  late Future<PostModel?> _future;

  @override
  void initState() {
    super.initState();
    _future = SupabaseService.instance.getPost(widget.postId);
  }

  String _stamp(DateTime t) {
    final local = t.toLocal();
    final h = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final m = local.minute.toString().padLeft(2, '0');
    final ap = local.hour >= 12 ? 'pm' : 'am';
    return '$h:$m $ap';
  }

  String _typeLabel(PostModel post) {
    switch (post.type) {
      case 'reel':
        return 'Bite';
      case 'photo':
        return 'Photo';
      case 'audio':
        return 'Voice';
      default:
        return 'Poetry';
    }
  }

  IconData _typeIcon(PostModel post) {
    switch (post.type) {
      case 'reel':
        return Icons.play_circle_fill_rounded;
      case 'photo':
        return Icons.image_rounded;
      case 'audio':
        return Icons.mic_rounded;
      default:
        return Icons.auto_stories_rounded;
    }
  }

  void _open(PostModel post) {
    if (post.type == 'reel') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ReelsViewerScreen(initialPostId: post.id),
        ),
      );
    } else {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final alignRight = widget.mine;
    return Align(
      alignment: alignRight ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: widget.onLongPress,
        child: Container(
          margin: EdgeInsets.only(
            top: 3,
            bottom: 3,
            left: alignRight ? 56 : 0,
            right: alignRight ? 0 : 56,
          ),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.78,
          ),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: widget.mine
                ? AppConstants.inkColor.withValues(alpha: 0.92)
                : col.card,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(alignRight ? 16 : 4),
              bottomRight: Radius.circular(alignRight ? 4 : 16),
            ),
            border: Border.all(color: col.border, width: 0.8),
          ),
          child: FutureBuilder<PostModel?>(
            future: _future,
            builder: (context, snap) {
              final post = snap.data;
              final loading = snap.connectionState == ConnectionState.waiting;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _typeIcon(post ?? PostModel.fromSupabase(const {})),
                        size: 12,
                        color: widget.mine
                            ? Colors.white70
                            : AppConstants.goldColor,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        post == null ? 'Shared post' : _typeLabel(post),
                        style: GoogleFonts.dmSans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6,
                          color: widget.mine
                              ? Colors.white70
                              : AppConstants.goldColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      height: 130,
                      width: double.infinity,
                      color: col.surface,
                      child: loading
                          ? const Center(
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppConstants.goldColor,
                                ),
                              ),
                            )
                          : post == null
                          ? Center(
                              child: Text(
                                'Post unavailable',
                                style: GoogleFonts.dmSans(
                                  fontSize: 12,
                                  color: col.muted,
                                ),
                              ),
                            )
                          : (post.coverImageUrl != null &&
                                post.coverImageUrl!.isNotEmpty)
                          ? Image(
                              image: ImageUtil.getImageProvider(
                                post.coverImageUrl,
                              ),
                              fit: BoxFit.cover,
                            )
                          : Container(
                              color: AppConstants.inkColor,
                              child: Center(
                                child: Text(
                                  (post.title ?? post.content ?? 'श')
                                          .trim()
                                          .isEmpty
                                      ? 'श'
                                      : (post.title ?? post.content ?? 'श')
                                            .trim(),
                                  maxLines: 4,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: GoogleFonts.playfairDisplay(
                                    fontSize: 14,
                                    color: Colors.white,
                                    height: 1.5,
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                  if (post != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      post.title?.trim().isNotEmpty == true
                          ? post.title!.trim()
                          : (post.content ?? '').trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: widget.mine ? Colors.white : col.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            post.authorName,
                            style: GoogleFonts.dmSans(
                              fontSize: 11,
                              color: widget.mine ? Colors.white70 : col.muted,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: () => _open(post),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'View',
                                style: GoogleFonts.dmSans(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                  color: widget.mine
                                      ? Colors.white
                                      : AppConstants.goldColor,
                                ),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 14,
                                color: widget.mine
                                    ? Colors.white
                                    : AppConstants.goldColor,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 3),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _stamp(widget.createdAt),
                        style: GoogleFonts.dmSans(
                          fontSize: 9.5,
                          color: widget.mine ? Colors.white60 : col.muted,
                        ),
                      ),
                      if (widget.mine && widget.read) ...[
                        const SizedBox(width: 3),
                        Icon(
                          Icons.done_all_rounded,
                          size: 12,
                          color: Colors.white70,
                        ),
                      ],
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
