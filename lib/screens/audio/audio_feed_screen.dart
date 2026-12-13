// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../widgets/skeleton_loading.dart';
import '../../services/supabase_service.dart';
import '../../models/post_model.dart';

import '../../utils/image_util.dart';
import '../../utils/time_util.dart';
import '../../utils/format_util.dart';
import '../post_detail_screen.dart';
import '../../widgets/soulful_audio_player_widget.dart';
import '../home_screen.dart';

class AudioFeedScreen extends StatefulWidget {
  const AudioFeedScreen({super.key});

  @override
  State<AudioFeedScreen> createState() => _AudioFeedScreenState();
}

class _AudioFeedScreenState extends State<AudioFeedScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final ScrollController _scrollController = ScrollController();

  Stream<List<PostModel>> get _audioStream =>
      _supabaseService.getPostsStream(type: 'audio');


  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: col.ink,
        child: StreamBuilder<List<PostModel>>(
          stream: _audioStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              return _buildLoading();
            }
            final allPosts = (snapshot.data ?? [])
                .where((p) => p.status == 'published' && p.isPublic)
                .toList();

            // Sort copies for different sections
            final byLikes = List<PostModel>.from(allPosts)
              ..sort((a, b) => b.likesCount.compareTo(a.likesCount));
            final byDate = List<PostModel>.from(allPosts)
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

            final featured = byLikes.isNotEmpty ? byLikes.first : null;
            final trending = byLikes.take(6).toList();
            final recent = byDate.take(20).toList();

            return CustomScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverAppBar(
                  floating: true,
                  pinned: true,
                  backgroundColor: col.surface,
                  elevation: 0,
                  surfaceTintColor: Colors.transparent,
                  title: Row(
                    children: [
                      // Dark-mode clarity — brand purple reads badly on the
                      // deep background, so the header glyph goes white.
                      Icon(Icons.graphic_eq_rounded,
                          color: Theme.of(context).brightness == Brightness.dark
                              ? Colors.white
                              : col.ink,
                          size: 22),
                      const SizedBox(width: 8),
                      Text(
                        "Voice",
                        style: GoogleFonts.playfairDisplay(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: col.text,
                        ),
                      ),
                    ],
                  ),
                ),
                if (featured != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                      child: _buildFeatured(featured),
                    ),
                  ),
                if (trending.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildSectionHeader(
                            "Trending Now", Icons.trending_up_rounded),
                        SizedBox(
                          height: 180,
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 20),
                            itemCount: trending.length,
                            itemBuilder: (context, i) =>
                                _buildTrendingCard(trending[i]),
                          ),
                        ),
                      ],
                    ),
                  ),
                SliverToBoxAdapter(
                  child: _buildSectionHeader(
                      "Recently Added", Icons.schedule_rounded),
                ),
                if (recent.isEmpty)
                  SliverFillRemaining(child: _buildEmptyState())
                else
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _buildAudioTile(recent[i]),
                      childCount: recent.length,
                    ),
                  ),
                // Shabdika 3.0 — floating glass dock clearance
                SliverPadding(
                    padding: EdgeInsets.only(
                        bottom: MediaQuery.of(context).padding.bottom + 100)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildLoading() {
    return ListView.builder(
      padding: const EdgeInsets.all(20),
      itemCount: 5,
      itemBuilder: (_, __) => const Padding(
        padding: EdgeInsets.only(bottom: 16),
        child: SkeletonLoading(width: double.infinity, height: 100, borderRadius: 16),
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    final col = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
      child: Row(
        children: [
          Icon(icon, size: 18, color: col.ink),
          const SizedBox(width: 8),
          Text(
            title,
            style: GoogleFonts.playfairDisplay(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: col.text,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFeatured(PostModel post) {
    return GestureDetector(
      onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => PostDetailScreen(post: post))),
      child: Container(
        height: 200,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
                color: AppConstants.inkColor.withOpacity(0.2),
                blurRadius: 20,
                offset: const Offset(0, 8))
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: Stack(
            fit: StackFit.expand,
            children: [
              post.coverImageUrl != null
                  ? Image(
                      image:
                          ImageUtil.getImageProvider(post.coverImageUrl!),
                      fit: BoxFit.cover)
                  : Container(color: AppConstants.inkColor),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withOpacity(0.75)
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 14,
                left: 14,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                      color: AppConstants.goldColor,
                      borderRadius: BorderRadius.circular(8)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.star_rounded,
                          color: Colors.white, size: 12),
                      const SizedBox(width: 4),
                      Text("FEATURED",
                          style: GoogleFonts.dmSans(
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                              letterSpacing: 1)),
                    ],
                  ),
                ),
              ),
              Positioned(
                bottom: 16,
                left: 16,
                right: 16,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      post.title ?? "Untitled",
                      style: GoogleFonts.playfairDisplay(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 10,
                          backgroundImage: post.authorImage != null
                              ? ImageUtil.getImageProvider(
                                  post.authorImage!)
                              : null,
                          backgroundColor:
                              AppConstants.goldColor.withOpacity(0.3),
                        ),
                        const SizedBox(width: 6),
                        Text(post.authorName,
                            style: GoogleFonts.dmSans(
                                color: Colors.white70, fontSize: 12)),
                        const Spacer(),
                        const Icon(Icons.favorite,
                            color: Colors.white70, size: 14),
                        const SizedBox(width: 4),
                        Text(FormatUtil.formatCount(post.likesCount),
                            style: GoogleFonts.dmSans(
                                color: Colors.white70, fontSize: 12)),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTrendingCard(PostModel post) {
    return GestureDetector(
      onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => PostDetailScreen(post: post))),
      child: Container(
        width: 140,
        margin: const EdgeInsets.only(right: 14),
        decoration: BoxDecoration(
          color: AppColors.of(context).surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.of(context).border),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.06),
                blurRadius: 10,
                offset: const Offset(0, 4))
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
              child: Container(
                height: 90,
                color: AppConstants.inkColor,
                child: post.coverImageUrl != null
                    ? Image(
                        image: ImageUtil.getImageProvider(
                            post.coverImageUrl!),
                        fit: BoxFit.cover,
                        width: double.infinity)
                    : Center(
                        child: Icon(Icons.mic_rounded,
                            color: Colors.white.withOpacity(0.4),
                            size: 36)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(post.title ?? "Untitled",
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 12,
                          color: AppColors.of(context).text),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Row(children: [
                    const Icon(Icons.favorite_rounded,
                        size: 11, color: AppConstants.roseColor),
                    const SizedBox(width: 3),
                    Text(FormatUtil.formatCount(post.likesCount),
                        style: GoogleFonts.dmSans(
                            fontSize: 10,
                            color: AppColors.of(context).muted)),
                  ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAudioTile(PostModel post) {
    return GestureDetector(
      onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => PostDetailScreen(post: post))),
      child: Container(
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 14),
        decoration: BoxDecoration(
          color: AppColors.of(context).surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.of(context).border),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 52,
                      height: 52,
                      color:
                          AppConstants.inkColor.withOpacity(0.08),
                      child: post.coverImageUrl != null
                          ? Image(
                              image: ImageUtil.getImageProvider(
                                  post.coverImageUrl!),
                              fit: BoxFit.cover)
                          : const Icon(Icons.music_note_rounded,
                              color: AppConstants.goldColor, size: 28),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(post.title ?? "Untitled",
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: AppColors.of(context).text),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        const SizedBox(height: 3),
                        GestureDetector(
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => ProfileScreen(
                                      uid: post.authorUid))),
                          child: Text(post.authorName,
                              style: GoogleFonts.dmSans(
                                  fontSize: 12,
                                  color: AppColors.of(context).muted)),
                        ),
                      ],
                    ),
                  ),
                  Text(TimeUtil.formatRelative(post.createdAt),
                      style: GoogleFonts.dmSans(
                          fontSize: 11,
                          color: AppConstants.mutedColor)),
                ],
              ),
            ),
            if (post.audioUrl != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: SoulfulAudioPlayer(post: post),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.mic_none_rounded,
              size: 56,
              color: AppConstants.goldColor.withOpacity(0.3)),
          const SizedBox(height: 16),
          Text("No Voices Yet",
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: AppColors.of(context).text)),
          const SizedBox(height: 8),
          Text("Be the first to share your soulful voice.",
              style: GoogleFonts.dmSans(
                  fontSize: 13, color: AppColors.of(context).muted),
              textAlign: TextAlign.center),
        ],
      ),
    );
  }
}
