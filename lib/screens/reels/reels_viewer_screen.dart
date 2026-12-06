// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:video_player/video_player.dart';

import '../../models/post_model.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../../services/coin_service.dart'; // Shabdika 3.0: gifting + views
import '../../utils/image_util.dart';
import '../../utils/constants.dart';
import '../../utils/app_font_controller.dart'; // Task 60: per-post caption font
import '../../widgets/comments_bottom_sheet.dart';
import '../../widgets/post_options_sheet.dart';
import '../../widgets/post_share_sheet.dart'; // Task 46: Instagram-style share
import '../gifting/gift_picker_sheet.dart'; // Shabdika 3.0: gift rail button
import '../../widgets/age_content_gate.dart'; // Task 54: age gate
import '../../widgets/reel_download_banner.dart'; // Task 49: global download pill
import '../../widgets/user_avatar.dart';
import '../../widgets/collab_avatar_stack.dart'; // Shabdika 3.0: collab avatar stack
import '../home_screen.dart'; // ProfileScreen
import '../../utils/time_util.dart'; // Task 58: exact date/time
import '../create/sound_page_screen.dart'; // Task 58: sound page

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Bytes viewer (Instagram-style).
///   • Full-screen vertical snap pager of `type='reel'` posts
///   • Video plays on the ACTIVE page only (loop, tap = play/pause,
///     double-tap = like); neighbours stay on their thumbnail
///   • Reuses the whole posts social graph: like / comments / share
///   • [authorUid] — when opened from a PROFILE grid, the pager is locked
///     to that author's Bytes only (no other users' Bytes in the scroll).
/// ─────────────────────────────────────────────────────────────────────────

class ReelsViewerScreen extends StatefulWidget {
  /// Optional: scroll to this Byte when the viewer opens (profile-grid taps).
  final String? initialPostId;

  /// Optional: profile entry point — restrict the scroll to this author's
  /// Bytes. Null (home feed, notifications, sound page) keeps the global feed.
  final String? authorUid;

  const ReelsViewerScreen({super.key, this.initialPostId, this.authorUid});

  @override
  State<ReelsViewerScreen> createState() => _ReelsViewerScreenState();
}

class _ReelsViewerScreenState extends State<ReelsViewerScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final PageController _pageController = PageController();

  late final Future<List<PostModel>> _future;
  List<PostModel> _reels = const [];

  // Local social-state overlays (optimistic, seeded from batch fetch)
  final Map<String, bool> _liked = {};
  final Map<String, int> _likeOverrides = {};

  int _activeIndex = 0;
  bool _muted = false;
  bool _jumped = false;

  @override
  void initState() {
    super.initState();
    final uid = AuthService.instance.currentUid;
    // Task 41 — stale-while-revalidate: paint the cached list on frame ONE
    // (no full-screen loader), then refresh in the background.
    // Author-scoped viewers read the author cache — never the global feed —
    // so a profile Byte never starts inside someone else's scroll.
    final cached = _supabaseService.getCachedReels(authorUid: widget.authorUid);
    if (cached != null && cached.isNotEmpty) _reels = List<PostModel>.from(cached);
    _future = _supabaseService.getReelsPosts(authorUid: widget.authorUid);
    _future.then((reels) async {
      if (!mounted) return;
      setState(() => _reels = reels);
      // Shabdika 3.0 — record a view for the first Byte shown (the page
      // controller's onPageChanged never fires for the initial index).
      if (reels.isNotEmpty) {
        final initialIdx = (widget.initialPostId != null)
            ? reels.indexWhere((r) => r.id == widget.initialPostId)
            : 0;
        if (initialIdx >= 0) {
          CoinService.instance.recordPostView(reels[initialIdx].id);
        }
      }
      if (reels.isNotEmpty && uid != null) {
        try {
          final state = await _supabaseService
              .getBatchSocialState(reels.map((r) => r.id).toList());
          if (mounted) setState(() => _liked.addAll(state['liked'] ?? {}));
        } catch (_) {}
      }
      // Jump to the tapped Byte (profile grid entry point).
      final target = widget.initialPostId;
      if (target != null && !_jumped && mounted) {
        final idx = reels.indexWhere((r) => r.id == target);
        if (idx > 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _jumped = true;
              _pageController.jumpToPage(idx);
              setState(() => _activeIndex = idx);
            }
          });
        }
      }
    });
  }

  /// Task 41 — report / hide / (own) delete via the shared post options
  /// sheet. Reports land in the same post_reports pipeline the admin
  /// dashboard already reviews.
  void _openReelOptions(PostModel post) {
    PostOptionsSheet.show(
      context: context,
      post: post,
      onHide: () => _removeReelLocally(post.id),
      onDeleted: (_) => _removeReelLocally(post.id),
      onBlocked: (_) => _removeReelLocally(post.id),
    );
  }

  void _removeReelLocally(String postId) {
    if (!mounted) return;
    setState(() {
      _reels.removeWhere((r) => r.id == postId);
      if (_activeIndex >= _reels.length) {
        _activeIndex = _reels.isEmpty ? 0 : _reels.length - 1;
      }
    });
    if (_reels.isEmpty && mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  // Task 46 — snaps the optimistic heart back if the server toggle failed.
  Future<void> _toggleLike(PostModel post) async {
    final was = _liked[post.id] ?? false;
    final previousOverride = _likeOverrides[post.id];
    setState(() {
      _liked[post.id] = !was;
      final base = _likeOverrides[post.id] ?? post.likesCount;
      _likeOverrides[post.id] = was ? (base - 1) : (base + 1);
    });
    final ok = await _supabaseService.toggleLike(post.id);
    if (!ok && mounted) {
      setState(() {
        _liked[post.id] = was;
        if (previousOverride != null) {
          _likeOverrides[post.id] = previousOverride;
        } else {
          _likeOverrides.remove(post.id);
        }
      });
    }
  }

  void _openComments(PostModel post) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => CommentsBottomSheet(postId: post.id, postAuthorUid: post.authorUid),
    );
  }

  // Task 46 — Instagram-style share sheet (DM share + platforms).
  void _share(PostModel post) {
    PostShareSheet.show(context, post);
  }

  // Shabdika 3.0 — gift the Byte's creator straight from the action rail.
  Future<void> _gift(PostModel post) async {
    await GiftPickerSheet.show(
      context,
      post.originalPostId ?? post.id,
      authorName: post.authorName,
      isReel: true,
    );
  }

  // Task 49 — TikTok-style download: the global ReelDownloadController runs
  // the job and the root-mounted progress pill shows live progress; the
  // video keeps playing underneath. (Shabdika 3.0 — the rail button moved
  // into the three-dot menu as "Download Byte"; the controller stays.)

  void _openAuthorProfile(PostModel post) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ProfileScreen(uid: post.authorUid)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: FutureBuilder<List<PostModel>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done && _reels.isEmpty) {
            return const Center(
                child: CircularProgressIndicator(
                    strokeWidth: 2.5, color: Colors.white70));
          }
          if (_reels.isEmpty) {
            return SafeArea(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.movie_filter_outlined,
                        size: 56, color: Colors.white24),
                    const SizedBox(height: 12),
                    Text('No Bytes yet',
                        style: GoogleFonts.dmSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Colors.white70)),
                    const SizedBox(height: 4),
                    Text('Be the first — tap + and pick "Add Byte"',
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: Colors.white38)),
                  ],
                ),
              ),
            );
          }

          return Stack(
            children: [
              PageView.builder(
                controller: _pageController,
                scrollDirection: Axis.vertical,
                // Pre-build the next page so its video initializes while the
                // current one plays — swiping down never shows a loader.
                allowImplicitScrolling: true,
                itemCount: _reels.length,
                onPageChanged: (i) {
                  setState(() => _activeIndex = i);
                  // Shabdika 3.0 — record a view for the newly active Byte.
                  if (i < _reels.length) {
                    CoinService.instance.recordPostView(_reels[i].id);
                  }
                },
                itemBuilder: (context, i) {
                  final post = _reels[i];
                  return _ReelPage(
                    key: ValueKey(post.id),
                    post: post,
                    isActive: i == _activeIndex,
                    muted: _muted,
                    liked: _liked[post.id] ?? false,
                    likeCount: _likeOverrides[post.id] ?? post.likesCount,
                    onToggleLike: () => _toggleLike(post),
                    onOpenComments: () => _openComments(post),
                    onShare: () => _share(post),
                    onGift: () => _gift(post),
                    onOpenProfile: () => _openAuthorProfile(post),
                    onOpenOptions: () => _openReelOptions(post),
                  );
                },
              ),

              // Top bar: back + title + mute
              SafeArea(
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.arrow_back_rounded,
                          color: Colors.white, size: 24),
                    ),
                    const SizedBox(width: 4),
                    // Revision 2 — the official Bytes badge sits beside the
                    // header title (pre-rendered circle with transparent
                    // corners, so no extra clipping needed).
                    Image.asset(
                      'assets/images/bytes_logo.png',
                      width: 34,
                      height: 34,
                      fit: BoxFit.contain,
                    ),
                    const SizedBox(width: 10),
                    Text('Bytes',
                        style: GoogleFonts.dmSans(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Colors.white)),
                    const Spacer(),
                    IconButton(
                      onPressed: () => setState(() => _muted = !_muted),
                      icon: Icon(
                        _muted
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// One full-screen Byte page
// ═══════════════════════════════════════════════════════════════════════════

class _ReelPage extends StatefulWidget {
  final PostModel post;
  final bool isActive;
  final bool muted;
  final bool liked;
  final int likeCount;
  final VoidCallback onToggleLike;
  final VoidCallback onOpenComments;
  final VoidCallback onShare;
  final VoidCallback onGift; // Shabdika 3.0 — replaces the download rail button
  final VoidCallback onOpenProfile;
  final VoidCallback onOpenOptions;

  const _ReelPage({
    super.key,
    required this.post,
    required this.isActive,
    required this.muted,
    required this.liked,
    required this.likeCount,
    required this.onToggleLike,
    required this.onOpenComments,
    required this.onShare,
    required this.onGift,
    required this.onOpenProfile,
    required this.onOpenOptions,
  });

  @override
  State<_ReelPage> createState() => _ReelPageState();
}

class _ReelPageState extends State<_ReelPage> {
  VideoPlayerController? _controller;
  bool _ready = false;
  bool _failed = false;
  bool _showPlayIcon = false;
  // Task 54 — age gate: age-restricted Bytes stay blurred until the viewer
  // passes the one-time 18+ verification (video never loads while locked).
  bool _locked = false;
  // Task 58 — expandable Byte description
  bool _captionExpanded = false;

  @override
  void initState() {
    super.initState();
    _resolveLock();
  }

  Future<void> _resolveLock() async {
    final isOwn = widget.post.authorUid == SupabaseService.instance.currentUid;
    if (!widget.post.isAgeGated || isOwn) {
      _init();
      return;
    }
    final verified = await SupabaseService.instance.isAgeVerified();
    if (!mounted) return;
    if (verified) {
      _init();
    } else {
      setState(() => _locked = true);
    }
  }

  Future<void> _unlock() async {
    final ok = await ensureAgeVerified(context);
    if (!ok || !mounted) return;
    setState(() => _locked = false);
    _init();
  }

  Future<void> _init() async {
    final url = widget.post.videoUrl;
    if (url == null || url.isEmpty) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    // Self-healing: a stale CDN edge or transient hiccup can fail the first
    // init of a video the server serves fine. Retry once with a cache-buster
    // (bypasses every cache layer) before surfacing the failure UI.
    VideoPlayerController? c = await _tryLoad(url);
    if (c == null) {
      final busted = Uri.tryParse(url);
      if (busted != null) {
        c = await _tryLoad(busted
            .replace(queryParameters: {
              ...busted.queryParameters,
              'shabdika_retry': '1',
            })
            .toString());
      }
    }
    if (c == null) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    await c.setLooping(true);
    if (!mounted) {
      c.dispose();
      return;
    }
    setState(() {
      _controller = c!;
      _ready = true;
    });
    _applyActiveState();
  }

  Future<VideoPlayerController?> _tryLoad(String url) async {
    final c = VideoPlayerController.networkUrl(Uri.parse(url));
    try {
      await c.initialize();
      return c;
    } catch (e) {
      debugPrint('ReelPage init: $e');
      try {
        await c.dispose();
      } catch (_) {}
      return null;
    }
  }

  void _applyActiveState() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (widget.isActive) {
      c.setVolume(widget.muted ? 0.0 : 1.0);
      if (!c.value.isPlaying) c.play();
    } else {
      if (c.value.isPlaying) c.pause();
    }
  }

  @override
  void didUpdateWidget(covariant _ReelPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive ||
        oldWidget.muted != widget.muted) {
      _applyActiveState();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _togglePlay() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.isPlaying) {
      c.pause();
    } else {
      c.play();
    }
    setState(() => _showPlayIcon = !c.value.isPlaying);
    Future.delayed(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _showPlayIcon = false);
    });
  }

  String _formatCount(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final hasThumb =
        post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;

    // Task 54 — locked age gate: blurred cover + verify prompt. The video
    // controller is not even created until the viewer unlocks.
    if (_locked) {
      return AgeGateBlur(
        child: hasThumb
            ? Image(
                image: ImageUtil.getImageProvider(post.coverImageUrl!),
                fit: BoxFit.cover,
              )
            : Container(color: Colors.black),
        label: 'Age restricted',
        subtitle: '18+ • verify once to watch',
        accent: AppConstants.goldColor,
        icon: Icons.lock_rounded,
        onTap: _unlock,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        // ── Media ──
        if (_ready && _controller!.value.isInitialized)
          Center(
            child: AspectRatio(
              aspectRatio: _controller!.value.aspectRatio,
              child: VideoPlayer(_controller!),
            ),
          )
        else if (hasThumb)
          Image(
            image: ImageUtil.getImageProvider(post.coverImageUrl!),
            fit: BoxFit.cover,
          )
        else
          Container(color: Colors.black),

        if (!_ready && !_failed && hasThumb)
          const Center(
              child: CircularProgressIndicator(
                  strokeWidth: 2.5, color: Colors.white70)),

        if (_failed)
          const Center(
            child: Icon(Icons.error_outline_rounded,
                size: 44, color: Colors.white38),
          ),

        // ── Gestures: tap = play/pause, double-tap = like ──
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _togglePlay,
            onDoubleTap: widget.onToggleLike,
            child: _showPlayIcon
                ? const Center(
                    child: Icon(Icons.play_arrow_rounded,
                        size: 84, color: Colors.white70))
                : const SizedBox.shrink(),
          ),
        ),

        // ── Bottom gradient + author + caption ──
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 40, 16, 22),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0),
                  Colors.black.withValues(alpha: 0.55),
                  Colors.black.withValues(alpha: 0.75),
                ],
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTap: widget.onOpenProfile,
                        child: Row(
                          children: [
                            UserAvatar(
                              name: post.authorName,
                              imageUrl: post.authorImage,
                              radius: 15,
                              onTap: widget.onOpenProfile,
                            ),
                            const SizedBox(width: 9),
                            Flexible(
                              child: Text(
                                post.authorName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white),
                              ),
                            ),
                            // Task 71 — moderators wear the GREEN tick here
                            // (profile rule), everyone else verified stays blue.
                            if (post.authorIsVerified || post.authorIsAdmin)
                              Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(Icons.verified,
                                      color: post.authorIsModerator
                                          ? Colors.green.shade600
                                          : const Color(0xFF1D9BF0),
                                      size: 14)),
                          ],
                        ),
                      ),
                      // Shabdika 3.0 — shared avatar stack for collaborative
                      // Bytes (author + accepted collaborators).
                      if (post.collaboratorUids.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        CollabAvatarStack(
                          authorUid: post.authorUid,
                          authorName: post.authorName,
                          authorImage: post.authorImage,
                          collaboratorUids: post.collaboratorUids,
                        ),
                      ],
                      if ((post.caption ?? post.title ?? '').trim().isNotEmpty) ...[
                        const SizedBox(height: 8),
                        // Task 58 — expandable Byte description
                        GestureDetector(
                          onTap: () =>
                              setState(() => _captionExpanded = !_captionExpanded),
                          child: Text(
                            (post.caption ?? post.title!).trim(),
                            maxLines: _captionExpanded ? 24 : 3,
                            overflow: TextOverflow.ellipsis,
                            // Task 60 — Byte description uses the author's
                            // per-post font picked on the finalize screen.
                            style: AppFontController.resolveFont(
                                post.fontStyle ?? 'DM Sans',
                                fontSize: 13,
                                color: Colors.white).copyWith(height: 1.35),
                          ),
                        ),
                        if (!_captionExpanded &&
                            (post.caption ?? post.title ?? '').trim().length > 120)
                          GestureDetector(
                            onTap: () => setState(() => _captionExpanded = true),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text('more',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white70)),
                            ),
                          ),
                      ],
                      // Task 58 — exact upload date & time
                      const SizedBox(height: 6),
                      Row(children: [
                        Text(
                          'Posted ${TimeUtil.formatExactShort(post.createdAt)}',
                          style: GoogleFonts.dmSans(
                              fontSize: 10.5,
                              color: Colors.white.withValues(alpha: 0.75)),
                        ),
                        // Shabdika 3.0 — TikTok-style view count on every Byte.
                        const SizedBox(width: 10),
                        Icon(Icons.visibility_rounded,
                            size: 12,
                            color: Colors.white.withValues(alpha: 0.75)),
                        const SizedBox(width: 4),
                        Text(
                          '${_formatCount(post.viewsCount)} views',
                          style: GoogleFonts.dmSans(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white.withValues(alpha: 0.75)),
                        ),
                      ]),
                      // Task 58 — sound ticker → sound page (TikTok-style)
                      if (post.soundId != null) ...[
                        const SizedBox(height: 8),
                        GestureDetector(
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) =>
                                      SoundPageScreen(soundId: post.soundId!)),
                            );
                          },
                          child: Row(
                            children: [
                              const Icon(Icons.music_note_rounded,
                                  size: 13, color: Colors.white),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Original sound • open sound page',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11.5, color: Colors.white),
                                ),
                              ),
                              const Icon(Icons.chevron_right_rounded,
                                  size: 14, color: Colors.white70),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        // ── Right action rail ──
        Positioned(
          right: 10,
          bottom: 96,
          child: Column(
            children: [
              _railButton(
                icon: widget.liked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                color: widget.liked ? Colors.redAccent : Colors.white,
                label: _formatCount(widget.likeCount),
                onTap: widget.onToggleLike,
              ),
              const SizedBox(height: 18),
              _railButton(
                icon: Icons.chat_bubble_outline_rounded,
                color: Colors.white,
                label: _formatCount(post.commentsCount),
                onTap: widget.onOpenComments,
              ),
              const SizedBox(height: 18),
              _railButton(
                icon: Icons.share_rounded,
                color: Colors.white,
                label: _formatCount(post.sharesCount),
                onTap: widget.onShare,
              ),
              const SizedBox(height: 18),
              // Shabdika 3.0 — Gift button on the Byte action rail (gold).
              _railButton(
                icon: Icons.card_giftcard_rounded,
                color: const Color(0xFFD4AF37),
                label: 'Gift',
                onTap: widget.onGift,
              ),
              const SizedBox(height: 18),
              _railButton(
                icon: Icons.more_vert_rounded,
                color: Colors.white,
                label: '',
                onTap: widget.onOpenOptions,
              ),
              const SizedBox(height: 18),
              // Task 58 — tappable music box → sound page
              GestureDetector(
                onTap: post.soundId == null
                    ? null
                    : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) =>
                                  SoundPageScreen(soundId: post.soundId!)),
                        ),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white54, width: 1.4),
                  ),
                  child: const Icon(Icons.music_note_rounded,
                      size: 20, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _railButton({
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 31, color: color),
          const SizedBox(height: 4),
          Text(label,
              style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white)),
        ],
      ),
    );
  }
}
