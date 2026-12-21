// ignore_for_file: deprecated_member_use, use_build_context_synchronously, unused_import, unused_local_variable

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../widgets/reel_download_banner.dart'; // Shabdika 3.0: audio → branded MP4 video download
import 'package:path_provider/path_provider.dart';
import '../utils/sound_util.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../utils/time_util.dart';
import '../utils/format_util.dart';
import '../utils/app_font_controller.dart'; // Task 60: per-post caption font
import '../models/post_model.dart';
import '../widgets/soulful_audio_player_widget.dart';
import '../widgets/comments_bottom_sheet.dart';
import '../widgets/post_share_sheet.dart'; // Task 46: Instagram-style share
import 'gifting/gift_picker_sheet.dart'; // Shabdika 3.0 — gifting
import '../widgets/age_content_gate.dart'; // Task 54: review banners + gates
import '../screens/profile/user_list_screen.dart';
import '../services/supabase_service.dart';
import '../services/auth_service.dart';
import '../screens/edit_post_screen.dart';
import 'package:share_plus/share_plus.dart';
import '../utils/share_caption_util.dart'; // Shabdika 3.0 — download share caption
import '../models/comment_model.dart';
import '../models/user_model.dart';
import '../utils/image_util.dart';
import '../widgets/badge_icon.dart';
import 'home_screen.dart';
import '../widgets/social_post_content.dart';
import '../widgets/clickable_caption.dart';
import '../widgets/relative_time_text.dart';
import '../widgets/collab_avatar_stack.dart'; // Shabdika 3.0: collab avatar stack
import '../widgets/post_options_sheet.dart';
import '../services/translation_service.dart'; // Shabdika 3.0 — Translate on profile posts

/// Opens a single post (deep links, notifications, feeds, etc.).
/// For the Instagram-style vertical pager used on profile grids, see
/// [UserPostsPagerScreen].
class PostDetailScreen extends StatelessWidget {
  final PostModel post;
  const PostDetailScreen({super.key, required this.post});

  @override
  Widget build(BuildContext context) {
    return _PostDetailBody(post: post);
  }
}

/// Instagram-style vertical pager: swipe up/down to move between ALL posts
/// of the same author (or any list). Each page is a full
/// [_PostDetailBody]; long posts scroll inside their page and, once the
/// inner scroll hits an edge, further dragging flips to the next/previous
/// post (scroll chaining).
class UserPostsPagerScreen extends StatefulWidget {
  final List<PostModel> posts;
  final int initialIndex;

  /// Task 48: when set (profile grid pages), the pager keeps appending the
  /// author's older posts (fetchUserPostsPage, 24/page) as you near the end
  /// — scrolling a 50-post profile now reaches the last post instead of
  /// stopping at the first page.
  final String? authorUid;
  final String? privacy;
  final String? status;

  const UserPostsPagerScreen({
    super.key,
    required this.posts,
    this.initialIndex = 0,
    this.authorUid,
    this.privacy,
    this.status,
  }) : assert(initialIndex >= 0);

  @override
  State<UserPostsPagerScreen> createState() => _UserPostsPagerScreenState();
}

class _UserPostsPagerScreenState extends State<UserPostsPagerScreen> {
  late final PageController _pageController;
  late List<PostModel> _posts;
  int _index = 0;

  // Task 48: infinite scroll state.
  bool _loadingMore = false;
  bool _hasMore = true;

  @override
  void initState() {
    super.initState();
    _posts = List<PostModel>.from(widget.posts);
    if (_posts.isEmpty) {
      _index = 0;
    } else {
      final maxIdx = _posts.length - 1;
      _index = widget.initialIndex > maxIdx ? maxIdx : widget.initialIndex;
    }
    _pageController = PageController(initialPage: _index);
  }

  /// Task 48: appends the next page of the author's posts (deduped) when the
  /// user swipes within 3 pages of the end. No-op when authorUid is unset
  /// (reposts/saved pagers keep their fixed lists).
  Future<void> _loadMore() async {
    final uid = widget.authorUid;
    if (uid == null ||
        _loadingMore ||
        !_hasMore ||
        _posts.isEmpty ||
        !mounted) {
      return;
    }
    _loadingMore = true;
    try {
      final page = await SupabaseService.instance.fetchUserPostsPage(
        uid,
        privacy: widget.privacy,
        status: widget.status ?? 'published',
        offset: _posts.length,
        limit: 24,
      );
      if (!mounted) return;
      final known = _posts.map((p) => p.id).toSet();
      final fresh =
          page.where((p) => !known.contains(p.id)).toList();
      if (fresh.isEmpty) {
        _hasMore = false;
        return;
      }
      setState(() => _posts = [..._posts, ...fresh]);
      if (page.length < 24) _hasMore = false;
    } catch (_) {
      _hasMore = false;
    } finally {
      _loadingMore = false;
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _replacePost(PostModel updated) {
    if (!mounted) return;
    setState(() {
      _posts = [
        for (final p in _posts) p.id == updated.id ? updated : p,
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_posts.isEmpty) {
      // Nothing left to show (e.g. every post got deleted mid-session).
      return const SizedBox.shrink();
    }
    return PageView.builder(
      controller: _pageController,
      scrollDirection: Axis.vertical,
      allowImplicitScrolling: true,
      itemCount: _posts.length,
      onPageChanged: (i) {
        if (mounted) setState(() => _index = i);
        // Task 48: keep the author's older posts coming.
        if (i >= _posts.length - 3) _loadMore();
      },
      itemBuilder: (context, i) {
        final post = _posts[i];
        return _PostDetailBody(
          key: ValueKey('pager-${post.id}'),
          post: post,
          verticalChain: _pageController,
          onPostUpdated: _replacePost,
          onLeave: () => Navigator.of(context).pop(),
        );
      },
    );
  }
}

/// The full post detail UI (Scaffold + AppBar + body). Used standalone by
/// [PostDetailScreen] and as a page inside [UserPostsPagerScreen].
class _PostDetailBody extends StatefulWidget {
  final PostModel post;
  /// Shown in the AppBar (e.g. "2/17") when this body is a pager page.
  final String? pagerCounter;
  /// When set, overscroll at the top/bottom edge of this page's content
  /// flips to the previous/next page of that controller.
  final PageController? verticalChain;
  /// Called when this page's post is edited through the options sheet so
  /// the pager list stays in sync.
  final ValueChanged<PostModel>? onPostUpdated;
  /// Called when the post disappears (hidden/blocked/deleted) and the
  /// whole pager should close.
  final VoidCallback? onLeave;

  const _PostDetailBody({
    super.key,
    required this.post,
    this.pagerCounter,
    this.verticalChain,
    this.onPostUpdated,
    this.onLeave,
  });

  @override
  State<_PostDetailBody> createState() => _PostDetailBodyState();
}

class _PostDetailBodyState extends State<_PostDetailBody> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final GlobalKey _contentKey = GlobalKey();
  bool _isDownloading = false;
  late PostModel _post;
  bool _isLiked = false;
  bool _isReposted = false;
  bool _isSaved = false;
  int _liveRepostCount = 0;
  late Stream<PostModel?> _repostCountStream;
  final List<StreamSubscription<dynamic>> _subs = [];

  String _displayAuthorUid = '';
  String _displayAuthorName = '';
  String? _displayAuthorImage;

  late Stream<UserModel?> _authorStream;
  late Stream<List<CommentModel>> _commentsStream;
  late Stream<PostModel?> _postStream;

  // Scroll-chaining state (pager mode): accumulated overscroll at the
  // inner scroll edges drives the vertical PageView.
  double _chainAccum = 0;
  bool _chainFired = false;

  @override
  void initState() {
    super.initState();
    _post = widget.post;
    final targetId = _post.originalPostId ?? _post.id;

    _displayAuthorUid   = _post.authorUid;
    _displayAuthorName  = _post.authorName;
    _displayAuthorImage = _post.authorImage;

    _authorStream   = _supabaseService.getUserStream(_displayAuthorUid);
    _commentsStream = _supabaseService.getCommentsStream(targetId);
    _postStream     = _supabaseService.getPostStream(targetId);

    _repostCountStream = _supabaseService.getPostStream(targetId);

    if (_post.originalPostId != null) {
      _supabaseService.getPostStream(_post.originalPostId!).first.then((originalPost) {
        if (originalPost != null && mounted) {
          setState(() {
            _displayAuthorUid   = originalPost.authorUid;
            _displayAuthorName  = originalPost.authorName;
            _displayAuthorImage = originalPost.authorImage;
            _authorStream = _supabaseService.getUserStream(_displayAuthorUid);

            _post = _post.copyWith(
              audioUrl: originalPost.audioUrl,
              coverImageUrl: originalPost.coverImageUrl,
              content: originalPost.content,
              title: originalPost.title,
            );
          });
        }
      });
    }

    // Fetch fresh data immediately so counts/content are never stale on open.
    _supabaseService.getPost(targetId).then((fresh) {
      if (fresh != null && mounted) {
        setState(() => _post = _post.copyWith(
          likesCount: fresh.likesCount,
          commentsCount: fresh.commentsCount,
          sharesCount: fresh.sharesCount,
          repostsCount: fresh.repostsCount,
          recentLikes: fresh.recentLikes,
          content: fresh.content ?? _post.content,
          title: fresh.title ?? _post.title,
        ));
      }
    });

    _checkStatus();
  }

  @override
  void dispose() {
    // Pager pages come and go as the user swipes — cancel every manual
    // stream subscription so realtime listeners don't leak per page.
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    super.dispose();
  }

  void _checkStatus() {
  final targetId = _post.originalPostId ?? _post.id;

  _subs.add(SupabaseService.instance.isPostSavedStream(targetId).listen((saved) {
    if (mounted) setState(() => _isSaved = saved);
  }));

  _subs.add(SupabaseService.instance.isPostLikedStream(targetId).listen((liked) {
    if (mounted) setState(() => _isLiked = liked);
  }));

  _subs.add(SupabaseService.instance.isPostRepostedStream(targetId).listen((reposted) {
    if (mounted) setState(() => _isReposted = reposted);
  }));

  // Update repost count from stream
  _subs.add(_repostCountStream.listen((updatedPost) {
    if (mounted && updatedPost != null) {
      setState(() {
        _liveRepostCount = updatedPost.repostsCount;
      });
    }
  }));

  // Update counts AND content whenever the post row changes.
  _subs.add(_postStream.listen((updatedPost) {
    if (mounted && updatedPost != null) {
      setState(() => _post = _post.copyWith(
        likesCount:    updatedPost.likesCount,
        commentsCount: updatedPost.commentsCount,
        sharesCount:   updatedPost.sharesCount,
        repostsCount:  updatedPost.repostsCount,
        recentLikes:   updatedPost.recentLikes,
        content:       updatedPost.content ?? _post.content,
        title:         updatedPost.title ?? _post.title,
        caption:       updatedPost.caption ?? _post.caption,
      ));
    }
  }));
}

  // Task 46 — snaps the optimistic state back if the server toggle failed.
  void _handleToggleLike() async {
    final wasLiked = _isLiked;
    final previousPost = _post;
    setState(() {
      if (_isLiked) {
        _isLiked = false;
        _post = _post.copyWith(likesCount: _post.likesCount - 1);
      } else {
        _isLiked = true;
        SoundUtil.playLikeSound();
        _post = _post.copyWith(likesCount: _post.likesCount + 1);
      }
    });
    final ok = await SupabaseService.instance.toggleLike(_post.id, originalPostId: _post.originalPostId);
    if (!ok && mounted) {
      setState(() {
        _isLiked = wasLiked;
        _post = previousPost;
      });
    }
  }

  void _handleToggleRepost() async {
  SoundUtil.playRepostSound();

  // Task 46 — capture the pre-toggle values first so a failed server call
  // can snap the UI back exactly.
  final wasReposted = _isReposted;
  final previousCount = _liveRepostCount;

  // Optimistic update
  final newRepostedState = !_isReposted;
  final newRepostCount = newRepostedState ? _liveRepostCount + 1 : _liveRepostCount - 1;

  setState(() {
    _isReposted = newRepostedState;
    _liveRepostCount = newRepostCount;
  });

  // Task 46 — snap back if the server toggle failed.
  final ok = await _supabaseService.toggleRepost(_post);
  if (!ok && mounted) {
    setState(() {
      _isReposted = wasReposted;
      _liveRepostCount = previousCount;
    });
  }
}

  void _showComments() {
    final targetId = _post.originalPostId ?? _post.id;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // Task 58: for reposts the comments live on the original post —
      // _displayAuthorUid resolves to the original author in both cases.
      builder: (context) => CommentsBottomSheet(postId: targetId, postAuthorUid: _displayAuthorUid),
    );
  }

  void _showOptions() {
    PostOptionsSheet.show(
      context: context,
      post: _post,
      onHide: () => _leavePage(),
      onDeleted: (_) => _leavePage(),
      onBlocked: (_) => _leavePage(),
      onEdited: (updated) {
        if (mounted) setState(() => _post = updated);
        widget.onPostUpdated?.call(updated);
      },
      isPublic: _post.isPublic,
      onMakePrivate: () {
        _supabaseService.updatePostStatus(_post.id, isPublic: !_post.isPublic);
        if (mounted) setState(() => _post = _post.copyWith(isPublic: !_post.isPublic));
        widget.onPostUpdated?.call(_post);
      },
      isDraft: _post.status == 'draft',
      onPublishDraft: () async {
        final nav = Navigator.of(context);
        await _supabaseService.publishDraft(_post.id);
        if (mounted) {
          SupabaseService.tabSwitchNotifier.value = 0;
          nav.popUntil((route) => route.settings.name == '/main' || route.isFirst);
        }
      },
    );
  }

  /// The post is gone (hidden/blocked/deleted): in the pager close the
  /// whole pager; standalone the body is the screen root so pop normally.
  void _leavePage() {
    if (widget.onLeave != null) {
      widget.onLeave!();
      return;
    }
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  /// Pager mode: when the inner scroll view is at its top/bottom edge and
  /// the user keeps dragging, flip to the previous/next post instead.
  bool _handleScrollNotification(ScrollNotification n) {
    final chain = widget.verticalChain;
    if (chain == null || !chain.hasClients) return false;
    if (n is OverscrollNotification) {
      _chainAccum += n.overscroll;
      if (!_chainFired && _chainAccum.abs() > 64) {
        _chainFired = true;
        final duration = const Duration(milliseconds: 260);
        final curve = Curves.easeOutCubic;
        if (_chainAccum > 0) {
          chain.nextPage(duration: duration, curve: curve);
        } else {
          chain.previousPage(duration: duration, curve: curve);
        }
      }
    } else if (n is ScrollEndNotification) {
      _chainAccum = 0;
      _chainFired = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        title: Text("POST", style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, letterSpacing: 2, color: col.ink)),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          if (widget.pagerCounter != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Center(
                child: Text(
                  widget.pagerCounter!,
                  style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: col.muted, letterSpacing: 1),
                ),
              ),
            ),
          IconButton(
            icon: Icon(Icons.more_vert, color: col.ink),
            onPressed: _showOptions,
          ),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: _handleScrollNotification,
        child: SingleChildScrollView(
          // Clamping physics reports OverscrollNotifications at the edges,
          // which powers the swipe-to-next-post chaining in pager mode.
          physics: widget.verticalChain != null ? const ClampingScrollPhysics() : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildReviewBanner(),
              // Task 54 — non-authors can't open posts that are still under
              // review; the author sees their post with the status banner.
              if (_post.isPendingReview && !_viewerIsAuthor) ...[
                _buildUnderReviewCard(),
                const SizedBox(height: 32),
              ] else ...[
                _buildHeader(),
                _buildContent(),
                // Shabdika 3.0 — Translate option on written posts opened
                // from a profile (same detection + sheet as the home feed).
                if ((_post.content ?? '').trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: _buildTranslateButton(),
                  ),
                _buildActionButtons(),
                _buildLikesAndCaption(),
                const SizedBox(height: 32),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ── Task 54: review status banner + under-review card ────────────────

  bool get _viewerIsAuthor =>
      _post.authorUid == SupabaseService.instance.currentUid;

  Widget _buildReviewBanner() {
    if (_viewerIsAuthor && _post.isPendingReview) {
      return _statusBanner(
        color: const Color(0xFFFFB300),
        icon: Icons.hourglass_top_rounded,
        title: 'Pending review',
        subtitle: 'Our team usually reviews within 24 hours — we\u2019ll notify you.',
      );
    }
    if (_viewerIsAuthor && _post.isRejected) {
      return _statusBanner(
        color: const Color(0xFFEF5350),
        icon: Icons.block_rounded,
        title: 'Rejected',
        subtitle: 'This post was not approved by our team.',
      );
    }
    if (_post.isAgeGated && !_viewerIsAuthor) {
      return _statusBanner(
        color: AppConstants.goldColor,
        icon: Icons.lock_rounded,
        title: 'Age restricted',
        subtitle: '18+ content — verify your age once to view.',
      );
    }
    return const SizedBox.shrink();
  }

  Widget _statusBanner({required Color color, required IconData icon, required String title, required String subtitle}) {
    final col = AppColors.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: color)),
                const SizedBox(height: 2),
                Text(subtitle, style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnderReviewCard() {
    final col = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: col.border),
        ),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFB300).withOpacity(0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.hourglass_top_rounded,
                  color: Color(0xFFFFB300), size: 28),
            ),
            const SizedBox(height: 12),
            Text('This post is under review',
                style: GoogleFonts.dmSans(
                    fontSize: 15, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 6),
            Text(
              'The author marked it age-restricted. It will be visible once our team approves it.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 12, height: 1.5, color: col.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: StreamBuilder<UserModel?>(
            stream: _authorStream,
            initialData: _displayAuthorName != 'Writer' ? UserModel(
              uid: _displayAuthorUid,
              name: _displayAuthorName,
              username: _post.authorUsername ?? 'writer',
              email: _post.authorUsername != null ? "${_post.authorUsername}@shabdka.com" : "writer@shabdka.com",
              profileImageUrl: _displayAuthorImage,
              categories: [],
              createdAt: DateTime.now(),
            ) : null,
            builder: (context, snapshot) {
              final liveUser = snapshot.data;
              final name     = (liveUser?.name != null && liveUser!.name.isNotEmpty)
                  ? liveUser.name
                  : (_displayAuthorName != 'Writer' ? _displayAuthorName : "Writer");
              final imageUrl = liveUser?.profileImageUrl ?? _displayAuthorImage;
              final isVerified = liveUser?.isVerified ?? false;

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => ProfileScreen(uid: _displayAuthorUid)),
                  );
                },
                child: Row(
                  children: [
                    UserAvatar(name: name, imageUrl: imageUrl, radius: 18),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  name,
                                  style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              // Task 71 — moderator authors wear the GREEN tick
                              // here as well (same rule as their profile).
                              if (isVerified || _post.authorIsAdmin)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(Icons.verified,
                                      color: _post.authorIsModerator
                                          ? Colors.green.shade600
                                          : Colors.blue,
                                      size: 14),
                                ),
                              if (_post.authorIsAdmin)
                                const Padding(
                                  padding: EdgeInsets.only(left: 4),
                                  child: BadgeIcon(badgeId: 'admin', size: 14),
                                ),
                            ],
                          ),
                          if (_post.formattedAuthorUsername.isNotEmpty)
                            Text(
                              _post.formattedAuthorUsername,
                              style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor, fontWeight: FontWeight.w600),
                            ),
                          Text(
                            (['GHAZAL', 'STORY', 'AUDIO'].contains(_post.category.toUpperCase()))
                                ? _post.category.toUpperCase()
                                : "POETRY",
                            style: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(context).muted, fontWeight: FontWeight.bold, letterSpacing: 1),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }
          ),
        ),
        // Shabdika 3.0 — shared avatar stack for collaborative posts.
        if (_post.collaboratorUids.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: CollabAvatarStack(
              authorUid: _post.authorUid,
              authorName: _post.authorName,
              authorImage: _post.authorImage,
              collaboratorUids: _post.collaboratorUids,
            ),
          ),
      ],
    );
  }

  Widget _buildContent() {
    return RepaintBoundary(
      key: _contentKey,
      child: SocialPostContent(post: _post, isDetailView: true),
    );
  }

  Future<void> _downloadPost() async {
    if (_isDownloading) return;
    setState(() => _isDownloading = true);
    try {
      if (_post.type == 'audio' && _post.audioUrl != null) {
        // Shabdika 3.0 — audio posts download as a branded MP4 VIDEO:
        // the cover image (or the Shabdika logo when there is none) becomes
        // the static background, the audio is the soundtrack, and the same
        // watermark as Byte downloads is burned in. The MP4 is saved into
        // the gallery so it can be shared to any platform; live progress
        // shows in the global download pill.
        ReelDownloadController.instance.startAudio(_post);
      } else if (_post.type == 'photo' &&
          (_post.coverImageUrl ?? '').isNotEmpty) {
        // Rev 14 — photo posts: the ORIGINAL image goes to the Shabdika
        // gallery album and the persistent share copy — same global pill,
        // same gold "Share to other apps" button as Byte downloads.
        ReelDownloadController.instance.startImage(_post);
      } else {
        // Poetry / text posts — render the branded PNG (logo badge burned
        // in) and hand it to the global pill: it saves to the gallery AND
        // the share copy, then the pill's "Share to other apps" button
        // shares the FILE with the auto caption + clipboard copy. (The
        // separate Share button still shares the link only — untouched.)
        final bytes = await _captureWithLogo();
        if (bytes == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                  content:
                      Text('Could not create the post image — please try again')),
            );
          }
          return;
        }
        ReelDownloadController.instance.startPostPng(_post, bytes);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  // Captures the actual rendered post widget and stamps the logo badge on top.
  Future<Uint8List?> _captureWithLogo() async {
    final boundary = _contentKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;

    final contentImg = await boundary.toImage(pixelRatio: 3.0);
    final w = contentImg.width.toDouble();
    final h = contentImg.height.toDouble();

    // Load app logo from asset bundle
    final logoData = await rootBundle.load('assets/images/logo.jpeg');
    final logoCodec = await ui.instantiateImageCodec(
      logoData.buffer.asUint8List(), targetWidth: 54, targetHeight: 54,
    );
    final logoImg = (await logoCodec.getNextFrame()).image;

    // Composite: post content + logo badge top-left
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));

    canvas.drawImage(contentImg, Offset.zero, Paint());

    const double px = 3.0;
    const double left = 18 * px;
    const double top = 18 * px;
    const double logoSz = 18 * px;
    const double padH = 8 * px;
    const double padV = 6 * px;
    const double gap = 5 * px;

    // Measure "शब्दिका" label
    final pb = ui.ParagraphBuilder(ui.ParagraphStyle(maxLines: 1))
      ..pushStyle(ui.TextStyle(
        color: AppConstants.goldColor,
        fontSize: 12 * px,
        fontWeight: FontWeight.bold,
      ))
      ..addText('शब्दिका');
    final para = pb.build()..layout(const ui.ParagraphConstraints(width: 300));
    final textW = para.maxIntrinsicWidth;

    final badgeW = padH + logoSz + gap + textW + padH;
    final badgeH = padV * 2 + logoSz;

    // Badge background pill
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, badgeW, badgeH),
        Radius.circular(10 * px),
      ),
      Paint()..color = const Color(0xCC000000),
    );

    // Rounded logo
    final logoRect = Rect.fromLTWH(left + padH, top + padV, logoSz, logoSz);
    final logoRRect = RRect.fromRectAndRadius(logoRect, Radius.circular(4 * px));
    canvas.save();
    canvas.clipRRect(logoRRect);
    canvas.drawImageRect(
      logoImg,
      Rect.fromLTWH(0, 0, logoImg.width.toDouble(), logoImg.height.toDouble()),
      logoRect,
      Paint(),
    );
    canvas.restore();

    // App name label
    canvas.drawParagraph(para, Offset(left + padH + logoSz + gap, top + padV));

    final picture = recorder.endRecording();
    final combined = await picture.toImage(contentImg.width, contentImg.height);
    final data = await combined.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  }

// In PostDetailScreen - Update _buildActionButtons

/// Bottom action row of a post page.
///
/// Responsive: the classic single Row (icon buttons + counts) overflows on
/// narrow phones — the last buttons (Save / Save Video) were pushed outside
/// the screen. This layout measures the available width and switches between
/// a roomy single row and a compact one; a Wrap guarantees every button
/// stays fully visible on any screen size (nothing is clipped, nothing
/// overflows horizontally).
Widget _buildActionButtons() {
  final originalId = _post.originalPostId ?? _post.id;

  Widget likeAction() => _buildActionIcon(
        icon: _isLiked ? Icons.favorite : Icons.favorite_border,
        color: _isLiked ? AppConstants.roseColor : AppColors.of(context).ink,
        count: _post.likesCount,
        onTap: _handleToggleLike,
      );

  Widget commentAction() => StreamBuilder<List<CommentModel>>(
        stream: _commentsStream,
        builder: (context, snapshot) {
          final count = snapshot.data?.length ?? _post.commentsCount;
          return _buildActionIcon(
            icon: Icons.chat_bubble_outline,
            count: count,
            onTap: _showComments,
          );
        },
      );

  Widget repostAction() => _buildActionIcon(
        icon: Icons.repeat,
        color: _isReposted ? Colors.green.shade600 : AppColors.of(context).ink,
        count: _liveRepostCount,
        onTap: _handleToggleRepost,
      );

  Widget shareAction() => _buildActionIcon(
        icon: Icons.send_rounded,
        count: _post.sharesCount,
        onTap: () {
          // Task 46 — Instagram-style share sheet (DM share + platforms).
          PostShareSheet.show(context, _post);
        },
        isShare: true,
      );

  Widget giftAction() => _buildActionIcon(
        icon: Icons.card_giftcard_rounded,
        color: AppConstants.goldColor,
        count: null,
        onTap: () {
          GiftPickerSheet.show(
            context,
            originalId,
            authorName: _post.authorName,
            isReel: _post.type == 'reel',
          );
        },
      );

  Widget saveAction() => IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        icon: Icon(_isSaved ? Icons.bookmark : Icons.bookmark_border,
            size: 28,
            color: _isSaved ? AppConstants.goldColor : AppColors.of(context).ink),
        onPressed: () {
          final targetId = _post.originalPostId ?? _post.id;
          setState(() => _isSaved = !_isSaved);
          _supabaseService.toggleSavePost(targetId);
        },
      );

  Widget downloadAction() => _isDownloading
          ? SizedBox(
              width: 22, height: 22,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: AppColors.of(context).ink),
            )
          : IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              icon: Icon(Icons.download_rounded,
                  size: 26, color: AppColors.of(context).ink),
              onPressed: _downloadPost,
            );

  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: LayoutBuilder(builder: (context, constraints) {
      // ~330 px is the tightest realistic width for one row with every
      // count visible (5 icons + counts + save + download + gaps). On
      // narrower screens the Wrap moves the trailing buttons to a second
      // line instead of clipping them off-screen.
      final roomy = constraints.maxWidth >= 400;
      final gap = roomy ? 24.0 : 12.0;
      return Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: gap,
        runSpacing: 10,
        children: [
          likeAction(),
          commentAction(),
          repostAction(),
          shareAction(),
          giftAction(),
          saveAction(),
          downloadAction(),
        ],
      );
    }),
  );
}

  Widget _buildLikesAndCaption() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StreamBuilder<PostModel?>(
            stream: _postStream,
            builder: (context, postSnap) {
              final post = postSnap.data ?? _post;
              if (post.likesCount <= 0) return const SizedBox.shrink();

              return StreamBuilder<List<UserModel>>(
                stream: _supabaseService.getFollowingStream(AuthService.instance.currentUid ?? ""),
                builder: (context, followingSnap) {
                  final following = followingSnap.data ?? [];
                  String? followedName;

                  for (var likerUid in post.recentLikes) {
                    final f = following.where((u) => u.uid == likerUid).firstOrNull;
                    if (f != null) {
                      followedName = f.name;
                      break;
                    }
                  }

                  return GestureDetector(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => UserListScreen(
                            title: "Likes",
                            userStream: _supabaseService.getPostLikesStream(post.id),
                          ),
                        ),
                      );
                    },
                    child: Text(
                      FormatUtil.formatLikeString(
                        likesCount: post.likesCount,
                        isLikedByMe: _isLiked,
                        followedUserWhoLiked: followedName,
                      ),
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                  );
                }
              );
            }
          ),
          const SizedBox(height: 8),
          StreamBuilder<UserModel?>(
            stream: _authorStream,
            initialData: _displayAuthorName != 'Writer' ? UserModel(
              uid: _displayAuthorUid,
              name: _displayAuthorName,
              username: _post.authorUsername ?? 'writer',
              email: _post.authorUsername != null ? "${_post.authorUsername}@shabdka.com" : "writer@shabdka.com",
              profileImageUrl: _displayAuthorImage,
              categories: [],
              createdAt: DateTime.now(),
            ) : null,
            builder: (context, snapshot) {
              final liveUser = snapshot.data;
              final name = (liveUser?.name != null && liveUser!.name.isNotEmpty)
                  ? liveUser.name
                  : (_displayAuthorName != 'Writer' ? _displayAuthorName : "Writer");

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_post.caption != null && _post.caption!.isNotEmpty) ...[
                    ClickableCaption(
                      authorName: name,
                      authorUid: _post.authorUid,
                      text: _post.caption!,
                      // Revision 6 — the DETAIL page always shows the FULL
                      // description (clamping lives in the feed cards only).
                      collapsedLines: null,
                      // Task 60 — caption renders in the font the author picked
                      // on the finalize screen (per-post font style).
                      style: AppFontController.resolveFont(
                        _post.fontStyle ?? 'DM Sans',
                        fontSize: 14,
                        color: AppColors.of(context).text,
                      ),
                    ),
                  ] else ...[
                    Text(name, style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.of(context).text)),
                  ],
                ],
              );
            }
          ),
          const SizedBox(height: 8),
          RelativeTimeText(
            dateTime: _post.createdAt,
            style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.of(context).muted, letterSpacing: 0.5),
          ),
          // Task 58 — exact upload date & time
          const SizedBox(height: 2),
          Text(
            'Posted on ${TimeUtil.formatExact(_post.createdAt)}',
            style: GoogleFonts.dmSans(
                fontSize: 10.5, color: AppColors.of(context).muted.withValues(alpha: 0.75)),
          ),
        ],
      ),
    );
  }


  Widget _buildActionIcon({required IconData icon, required int? count, required VoidCallback onTap, Color? color, bool isShare = false}) {
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          isShare
              ? Transform.rotate(angle: -0.4, child: Icon(icon, size: 28, color: color ?? col.ink))
              : Icon(icon, size: 28, color: color ?? col.ink),
          if (count != null && count > 0) ...[
            const SizedBox(width: 4),
            Text(
              FormatUtil.formatCount(count),
              style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: col.ink),
            ),
          ],
        ],
      ),
    );
  }

  // ── Shabdika 3.0 — Translate on profile posts ─────────────────────────────
  // Same language detection + translation behaviour as the home feed's
  // written posts. The original post text is never replaced — the
  // translation opens in its own sheet.

  Widget _buildTranslateButton() {
    final detected = TranslationService.detect(_post.content ?? '');
    if (detected == PostLanguage.unknown) return const SizedBox.shrink();
    final options = TranslationService.optionsFor(detected);
    if (options.isEmpty) return const SizedBox.shrink();
    return GestureDetector(
      onTap: () => _showTranslateSheet(detected, options),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF6A0DAD).withOpacity(0.08),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: const Color(0xFF6A0DAD).withOpacity(0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.translate_rounded,
              size: 14, color: Color(0xFF6A0DAD)),
          const SizedBox(width: 6),
          Text(
            'Translate (${TranslationService.detectedLabel(detected)})',
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF6A0DAD)),
          ),
        ]),
      ),
    );
  }

  void _showTranslateSheet(
      PostLanguage detected, List<TranslationOption> options) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final col = AppColors.of(ctx);
        return Container(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 14),
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 6),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Translate',
                        style: GoogleFonts.playfairDisplay(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: col.text)),
                    Text(
                        'Original: ${TranslationService.detectedLabel(detected)}',
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: col.muted)),
                  ]),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                children: [
                  for (final opt in options)
                    _PostTranslateOptionTile(
                      label: opt.label,
                      text: _post.content ?? '',
                      target: opt.targetCode,
                    ),
                ],
              ),
            ),
          ]),
        );
      },
    );
  }

}

/// One translation target inside the post translate sheet: shows the label,
/// lazily translates on first tap and reveals the result beneath it.
class _PostTranslateOptionTile extends StatefulWidget {
  final String label;
  final String text;
  final String target; // google translate code

  const _PostTranslateOptionTile({
    required this.label,
    required this.text,
    required this.target,
  });

  @override
  State<_PostTranslateOptionTile> createState() =>
      _PostTranslateOptionTileState();
}

class _PostTranslateOptionTileState extends State<_PostTranslateOptionTile> {
  String? _translated;
  bool _loading = false;
  String? _error;

  Future<void> _load() async {
    if (_translated != null || _loading) return;
    setState(() => _loading = true);
    try {
      final out = await TranslationService.translate(widget.text, widget.target);
      if (mounted) setState(() {
        _translated = out;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() {
        _error = 'Translation unavailable right now';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final open = _translated != null || _error != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: const Color(0xFF6A0DAD).withOpacity(open ? 0.5 : 0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _load,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(children: [
              const Icon(Icons.translate_rounded,
                  size: 16, color: Color(0xFF6A0DAD)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(widget.label,
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
              ),
              if (_loading)
                const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Color(0xFF6A0DAD)))
              else
                Icon(
                    open
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 20, color: col.muted),
            ]),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Text(
              _error ?? _translated!,
              style: GoogleFonts.dmSans(
                  fontSize: 14, height: 1.7, color: col.text),
            ),
          ),
      ]),
    );
  }
}
