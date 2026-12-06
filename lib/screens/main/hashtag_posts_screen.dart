import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../models/post_model.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../post_detail_screen.dart';
import '../../utils/time_util.dart';

class HashtagPostsScreen extends StatelessWidget {
  final String hashtag;
  final SupabaseService _supabaseService = SupabaseService.instance;

  HashtagPostsScreen({super.key, required this.hashtag});

  Color _parseBgColor(String? value) {
    if (value == null || value.isEmpty) return AppConstants.inkColor;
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
      return AppConstants.inkColor;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.of(context).bg,
      appBar: AppBar(
        title: Text(
          "#$hashtag",
          style: GoogleFonts.dmSans(fontWeight: FontWeight.bold),
        ),
        backgroundColor: AppColors.of(context).surface,
        elevation: 0,
      ),
      body: StreamBuilder<List<PostModel>>(
        stream: _supabaseService.getPostsByHashtag(hashtag),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (!snapshot.hasData || snapshot.data!.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.tag, size: 48, color: AppConstants.mutedColor),
                  const SizedBox(height: 12),
                  Text(
                    "No posts for #$hashtag yet",
                    style: GoogleFonts.dmSans(color: AppConstants.mutedColor),
                  ),
                ],
              ),
            );
          }

          final posts = List<PostModel>.from(snapshot.data!)
            ..sort((a, b) => b.likesCount.compareTo(a.likesCount));

          return ListView.builder(
            itemCount: posts.length,
            itemBuilder: (context, index) {
              final post = posts[index];
              final hasImage = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;
              final bgColor = _parseBgColor(post.backgroundColor);

              return GestureDetector(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)),
                ),
                child: Container(
                  color: AppColors.of(context).surface,
                  margin: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Thumbnail
                      Container(
                        width: 80,
                        height: 80,
                        decoration: BoxDecoration(
                          color: hasImage ? Colors.transparent : bgColor,
                          image: hasImage
                              ? DecorationImage(
                                  image: ImageUtil.getImageProvider(post.coverImageUrl!),
                                  fit: BoxFit.cover,
                                )
                              : null,
                        ),
                        child: hasImage
                            ? null
                            : Center(
                                child: Text(
                                  (post.content ?? post.title ?? '').length > 30
                                      ? '${(post.content ?? post.title ?? '').substring(0, 30)}…'
                                      : (post.content ?? post.title ?? ''),
                                  textAlign: TextAlign.center,
                                  maxLines: 3,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 9,
                                    color: bgColor.computeLuminance() < 0.5
                                        ? Colors.white
                                        : AppConstants.inkColor,
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(width: 12),
                      // Info
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  UserAvatar(
                                    name: post.authorName,
                                    imageUrl: post.authorImage,
                                    radius: 10,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      post.authorName,
                                      style: GoogleFonts.dmSans(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                              if (post.title != null && post.title!.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  post.title!,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.of(context).text,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ] else if (post.content != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  post.content!,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 13,
                                    color: AppColors.of(context).muted,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  const Icon(Icons.favorite, size: 12, color: AppConstants.roseColor),
                                  const SizedBox(width: 3),
                                  Text(
                                    post.likesCount.toString(),
                                    style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor),
                                  ),
                                  const SizedBox(width: 10),
                                  const Icon(Icons.chat_bubble_outline, size: 12, color: AppConstants.mutedColor),
                                  const SizedBox(width: 3),
                                  Text(
                                    post.commentsCount.toString(),
                                    style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor),
                                  ),
                                  const Spacer(),
                                  Text(
                                    TimeUtil.formatRelative(post.createdAt),
                                    style: GoogleFonts.dmSans(fontSize: 10, color: AppConstants.mutedColor),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
