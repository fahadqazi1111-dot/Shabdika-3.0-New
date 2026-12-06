import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../models/post_model.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

/// Task 58 — "Manage pinned posts" sheet (Instagram-style).
///
/// Owner can reorder the pinned posts by dragging and unpin any of them.
/// Changes are persisted through the toggle_pin_post / reorder_pinned_posts
/// RPCs and applied locally via the [onChanged] callback.
class PinnedPostsManagerSheet extends StatefulWidget {
  final List<PostModel> posts;
  final VoidCallback onChanged;

  const PinnedPostsManagerSheet({
    super.key,
    required this.posts,
    required this.onChanged,
  });

  /// Convenience opener — pops when the user is done and refreshes the parent.
  static Future<void> show(BuildContext context, List<PostModel> posts) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PinnedPostsManagerSheet(
        posts: List<PostModel>.from(posts),
        onChanged: () {},
      ),
    );
  }

  @override
  State<PinnedPostsManagerSheet> createState() => _PinnedPostsManagerSheetState();
}

class _PinnedPostsManagerSheetState extends State<PinnedPostsManagerSheet> {
  late List<PostModel> _posts;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _posts = List<PostModel>.from(widget.posts);
  }

  Future<void> _persistOrder() async {
    if (_posts.length < 2) return;
    await SupabaseService.instance
        .reorderPinnedPosts(_posts.map((p) => p.id).toList());
  }

  Future<void> _unpin(int index) async {
    if (_busy) return;
    final post = _posts[index];
    setState(() => _busy = true);
    final (ok, _, error) =
        await SupabaseService.instance.togglePinPost(post.id);
    if (!mounted) return;
    setState(() {
      _posts.removeAt(index);
      _busy = false;
    });
    if (ok) {
      widget.onChanged();
      if (_posts.isEmpty && mounted) Navigator.pop(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(error ?? 'Could not unpin the post.'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
      ),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text("Pinned posts",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 4),
                Text(
                  "Drag to arrange • tap 📌 to unpin (max 3)",
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: _busy
                ? const Center(
                    child: Padding(
                        padding: EdgeInsets.all(32),
                        child: CircularProgressIndicator(strokeWidth: 2)))
                : _posts.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text("No pinned posts",
                            style: GoogleFonts.dmSans(color: col.subtext)),
                      )
                    : ReorderableListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(12),
                        itemCount: _posts.length,
                        onReorder: (oldIndex, newIndex) {
                          setState(() {
                            if (newIndex > oldIndex) newIndex -= 1;
                            final moved = _posts.removeAt(oldIndex);
                            _posts.insert(newIndex, moved);
                          });
                          _persistOrder();
                        },
                        itemBuilder: (context, i) {
                          final post = _posts[i];
                          final key = Key('pin_${post.id}_$i');
                          return Container(
                            key: key,
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: col.card,
                              borderRadius: BorderRadius.circular(14),
                              border:
                                  Border.all(color: col.border.withValues(alpha: 0.6)),
                            ),
                            child: Row(
                              children: [
                                ReorderableDragStartListener(
                                  index: i,
                                  child: Icon(Icons.drag_handle_rounded,
                                      color: col.subtext, size: 20),
                                ),
                                const SizedBox(width: 10),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: SizedBox(
                                    width: 52,
                                    height: 52,
                                    child: post.coverImageUrl != null &&
                                            post.coverImageUrl!.isNotEmpty
                                        ? Image.network(
                                            post.coverImageUrl!,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) => Container(
                                              color: AppConstants.goldColor
                                                  .withValues(alpha: 0.12),
                                              child: const Icon(Icons.article_rounded,
                                                  color: AppConstants.goldColor,
                                                  size: 20),
                                            ),
                                          )
                                        : Container(
                                            color: AppConstants.goldColor
                                                .withValues(alpha: 0.12),
                                            child: const Icon(Icons.article_rounded,
                                                color: AppConstants.goldColor,
                                                size: 20),
                                          ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        (post.caption ??
                                                post.title ??
                                                post.content ??
                                                'Untitled')
                                            .trim(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.dmSans(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13.5,
                                            color: col.text),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        post.type == 'reel'
                                            ? 'Reel'
                                            : post.type == 'audio'
                                                ? 'Audio'
                                                : 'Post',
                                        style: GoogleFonts.dmSans(
                                            fontSize: 11.5, color: col.subtext),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Unpin',
                                  icon: const Icon(Icons.push_pin,
                                      color: AppConstants.goldColor, size: 20),
                                  onPressed: () => _unpin(i),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
          SafeArea(
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text("Done",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        color: AppConstants.goldColor)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
