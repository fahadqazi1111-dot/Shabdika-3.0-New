import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../widgets/age_content_gate.dart'; // Task 54: age-restricted blur gates
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../models/admin_models.dart';
import '../../widgets/skeleton_loading.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import '../../services/connectivity_service.dart';
import '../../services/chat_service.dart'; // Shabdika 2.0: DM badge on home header
import '../chat/dm_list_screen.dart'; // Shabdika 2.0: inbox from home header
import '../../models/post_model.dart';
import 'notifications_screen.dart';
import '../../utils/image_util.dart';
import '../../models/user_model.dart';
import '../../widgets/soulful_audio_player_widget.dart';
import '../../utils/format_util.dart';
import '../home_screen.dart';
import '../../widgets/comments_bottom_sheet.dart';
import '../../utils/sound_util.dart';
import '../profile/user_list_screen.dart';
import '../post_detail_screen.dart';
import '../audio/live_explore_screen.dart' as audio_live;
// Shabdika 3.0: Live — multi-host video live hub + header icon
import '../live/live_explore_screen.dart';
import '../../models/live_session_models.dart';
import '../../services/live_service.dart';
import '../reels/reels_viewer_screen.dart'; // Shabdika 2.0: Bytes (B-Y-T-E-S) viewer
import 'user_search_screen.dart';
import '../edit_post_screen.dart';
import '../../widgets/badge_icon.dart';
import '../../widgets/natural_ratio_image.dart'; // Task 46: no-crop media
import '../../widgets/post_share_sheet.dart'; // Task 46: Instagram-style share
import '../../widgets/clickable_caption.dart';
import '../../utils/time_util.dart'; // Task 58: exact date/time
import '../../widgets/relative_time_text.dart';
import '../../widgets/post_options_sheet.dart';
import '../../widgets/story_tray.dart'; // Shabdika 2.0 Phase 3: stories rail
// Shabdika 3.0 — economy, shop, gifting, boosting, translation, birthdays
import '../../services/coin_service.dart';
import '../../services/translation_service.dart';
import '../../models/commerce_models.dart';
import '../gifting/gift_picker_sheet.dart';
import '../gifting/boost_sheet.dart';
import '../gifting/wallet_screen.dart';
import '../shop/shop_screen.dart';
import '../profile/blue_tick_manage_screen.dart'; // rev 22 — Blue Tick management page (apply + tracking)
import '../../widgets/post_of_the_day_card.dart';
import '../../widgets/birthday_balloons_overlay.dart';
import '../../widgets/collab_avatar_stack.dart'; // Shabdika 3.0: collab avatar stack

class HomeFeedScreen extends StatefulWidget {
  const HomeFeedScreen({super.key});

  // Global static notifier to track background uploads seamlessly across screens
  static final ValueNotifier<PostModel?> pendingUpload = ValueNotifier(null);

  @override
  State<HomeFeedScreen> createState() => _HomeFeedScreenState();
}

class _HomeFeedScreenState extends State<HomeFeedScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final List<String> _categories = ["For You", "Suggested", "Poetry & Ghazal", "Story", "Audio"];
  int _selectedCategoryIndex = 0;

  // Shabdika 2.0 Phase 3: stories rail handle — pull-to-refresh also refreshes stories.
  final GlobalKey<StoryTrayState> _storyTrayKey = GlobalKey<StoryTrayState>();
  final ScrollController _scrollController = ScrollController();
  int _newPostsCount = 0;
  List<PostModel> _lastKnownPosts = [];
  bool _showNewPostsBanner = false;
  final Set<String> _hiddenPostIds = {};
  CommunityChallenge? _activeChallenge;
  StreamSubscription<CommunityChallenge?>? _activeChallengeSubscription;
  List<PostModel> _suggestedPosts = [];
  StreamSubscription<List<PostModel>>? _suggestedSubscription;

  // Optimistic local overrides — updated instantly on tap, cleared by stream
  final Map<String, PostModel> _localPostUpdates = {};

  // Posts created this session — prepended to the feed before the next poll picks them up.
  final List<PostModel> _localNewPosts = [];
  // Per-post local social state overrides (null = batch-loaded map)
  final Map<String, bool> _localLiked = {};
  final Map<String, bool> _localReposted = {};
  final Map<String, bool> _localSaved = {};

  // Batch-loaded social state — filled once per new set of post IDs.
  // Eliminates 3× per-post stream subscriptions (30+ DB connections for 10 posts).
  final Map<String, bool> _likedMap = {};
  final Map<String, bool> _repostedMap = {};
  final Map<String, bool> _savedMap = {};
  final Set<String> _loadedSocialIds = {};
  // Populated after each successful batch fetch — gates user interaction until
  // social state is known, preventing double-like / double-unlike bugs.
  final Set<String> _confirmedSocialIds = {};

  // Main feed stream — cached per category so it never resets on parent rebuild
  final Map<String, Stream<List<PostModel>>> _feedStreamCache = {};

  // ── Shabdika 2.0: infinite scroll state ──────────────────────────────
  // The polled stream provides the first 50 posts; _pagedExtraPosts holds
  // pages beyond that, loaded as the user scrolls (cursor = offset).
  final List<PostModel> _pagedExtraPosts = [];
  bool _isLoadingMore = false;
  bool _hasMorePosts = true;
  int _nextPageOffset = 50; // the base stream already covers the first 50
  static const int _feedPageSize = 20;

  // After 30 s with no data, show a retry button instead of endless skeleton.
  Timer? _feedSlowTimer;
  bool _feedSlowLoad = false;

  // Periodic timer that forces a rebuild every 60 s so relative time labels
  // (e.g. "5m", "2h") stay current between stream poll cycles.
  Timer? _timeRefreshTimer;



  // Suggested writers cached so category switches don't re-query
  Future<List<Map<String, dynamic>>>? _suggestedWritersFuture;

  // Following list — subscribed ONCE at feed level, shared across all post cards
  List<UserModel> _myFollowing = [];
  StreamSubscription<List<UserModel>>? _followingSubscription;

  // Shabdika 2.0: pending DM requests — badge on the home header inbox icon.
  // Task 48: badge now prefers the UNREAD MESSAGE total; falls back to
  // pending requests when nothing is unread. 9+ cap in the pill.
  int _dmRequests = 0;
  int _dmUnread = 0;
  // Shabdika 3.0 — Live header icon is hidden when the admin disables the
  // feature; config is fetched once per screen load.
  Future<LiveConfig>? _liveConfigFuture;
  final ChatService _chatService = ChatService.instance;

  // ── Shabdika 3.0 — Post of the Day + birthday celebration ──────────
  PostModel? _postOfTheDay;
  int _postOfTheDayLikes = 0;
  Set<String> _birthdayUids = {};
  Set<String> _activeBoostIds = {};
  int _coinBalanceHint = 0;

  // ── Shabdika 3.0 — Blue Tick suggestion card (feed) ──
  // Shown near the top of the feed for users WITHOUT the blue tick.
  // Session-only state: dismissed cards never persist across restarts.
  bool _hasBlueTick = false;
  bool _blueTickCardDismissed = false;

  Future<void> _loadDmBadge() async {
    final results = await Future.wait<int>([
      _chatService.totalUnreadDmCount(),
      _chatService.pendingDmRequestCount(),
    ]);
    if (mounted) {
      setState(() {
        _dmUnread = results[0];
        _dmRequests = results[1];
      });
    }
  }

  bool _isFollowing(String uid) => _myFollowing.any((u) => u.uid == uid);

  /// Shabdika 3.0 — re-evaluates whether the Blue Tick suggestion card
  /// should render (users WITHOUT blue verification, until they dismiss it
  /// or get verified). Never persisted — a fresh session starts clean.
  ///
  /// rev 20 — STABILITY: (a) no setState when the flag did not actually
  /// change (redundant notifier ticks no longer rebuild the feed), and
  /// (b) while the profile is still UNKNOWN (null) the card does not render
  /// at all — a VERIFIED user never sees a flash of the card before their
  /// profile loads. The card now appears exactly once (non-verified) and
  /// stays put, or never (verified).
  void _syncBlueTickSuggestion() {
    final profile = AuthService.instance.profileNotifier.value ??
        AuthService.instance.currentProfile;
    final verified = profile?.isVerified;
    if (verified == null) return; // identity not resolved yet — no flash
    if (verified == _hasBlueTick) return; // nothing changed — no rebuild
    if (!mounted) return;
    setState(() => _hasBlueTick = verified);
  }

  /// True while the Blue Tick suggestion card should occupy a feed slot.
  bool get _showBlueTickSuggestionCard => !_hasBlueTick && !_blueTickCardDismissed;

  /// Shabdika 3.0 — attractive one-time feed card inviting users WITHOUT the
  /// blue verification tick to apply. Includes a small profile-style preview
  /// so the user sees exactly how the badge will look on their own profile.
  Widget _buildBlueTickSuggestionCard() {
    final col = AppColors.of(context);
    final profile = AuthService.instance.currentProfile;
    const blue = Color(0xFF1D9BF0);
    final name = (profile?.name.isNotEmpty ?? false) ? profile!.name : 'You';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: blue.withValues(alpha: 0.35), width: 1.2),
        boxShadow: [
          BoxShadow(
              color: blue.withValues(alpha: 0.08),
              blurRadius: 14,
              offset: const Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Profile-style preview — avatar + name + BLUE tick, exactly
              // like the badge will appear on the user's own posts.
              Stack(
                clipBehavior: Clip.none,
                children: [
                  UserAvatar(
                    name: name,
                    imageUrl: profile?.profileImageUrl,
                    radius: 22,
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: col.card,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.verified_rounded,
                          color: blue, size: 16),
                    ),
                  ),
                ],
              ),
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
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: col.text),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.verified_rounded,
                            color: blue, size: 15),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Get verified on Shabdika',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold,
                          fontSize: 13.5,
                          color: col.text),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Show everyone your content is authentic',
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5, color: col.muted),
                    ),
                  ],
                ),
              ),
              // Dismiss — session-only, never persisted.
              GestureDetector(
                onTap: () =>
                    setState(() => _blueTickCardDismissed = true),
                child: Padding(
                  padding: const EdgeInsets.only(left: 6, top: 2),
                  child: Icon(Icons.close_rounded,
                      size: 16, color: col.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: blue,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () => BlueTickManageScreen.push(context),
              icon: const Icon(Icons.verified_rounded, size: 17),
              label: Text(
                'Apply for Blue Tick',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold, fontSize: 13),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Shabdika 3.0 — fetches the Post of the Day (auto-featured by likes),
  /// today's birthday UIDs (feed pills), the ACTIVE boost campaign ids
  /// (Sponsored ranking) and the wallet balance hint that powers the
  /// Gift/Boost sheets' instant display.
  Future<void> _loadEconomyExtras() async {
    final results = await Future.wait([
      CoinService.instance.getPostOfTheDay(),
      CoinService.instance.getBirthdayUids(),
      CoinService.instance.loadWallet(),
      CoinService.instance.getActiveBoostTargets(),
    ]);
    if (!mounted) return;
    setState(() {
      final featured = results[0] as (PostModel, int)?;
      _postOfTheDay = featured?.$1;
      _postOfTheDayLikes = featured?.$2 ?? 0;
      _birthdayUids = results[1] as Set<String>;
      final w = results[2] as WalletSnapshot?;
      // rev 21 — mode-aware: demo mode shows/moves the demo wallet.
      if (w != null) {
        _coinBalanceHint = CoinService.instance.spendableBalanceOf(w);
      }
      _activeBoostIds = results[3] as Set<String>;
    });
  }

  /// True while this post has a live (admin-activated) boost campaign.
  bool _isBoosted(PostModel post) => _activeBoostIds.contains(post.id);


  void _loadSocialState(List<PostModel> posts) {
    final targetIds = posts
        .map((p) => p.originalPostId ?? p.id)
        .where((id) => !_loadedSocialIds.contains(id))
        .toList();
    if (targetIds.isEmpty) return;
    _loadedSocialIds.addAll(targetIds);
    _supabaseService.getBatchSocialState(targetIds).then((state) {
      if (!mounted) return;
      setState(() {
        _confirmedSocialIds.addAll(targetIds);
        _likedMap.addAll(state['liked'] ?? {});
        _repostedMap.addAll(state['reposted'] ?? {});
        _savedMap.addAll(state['saved'] ?? {});
      });
    });
  }

  @override
  void initState() {
    super.initState();
    // Shabdika 2.0: infinite scroll — load the next page as the user nears
    // the bottom of the feed.
    _scrollController.addListener(_onFeedScroll);
    _activeChallengeSubscription = _supabaseService.getActiveChallengeStream().listen((c) {
      if (mounted && c?.id != _activeChallenge?.id) {
        setState(() => _activeChallenge = c);
      }
    });
    _suggestedSubscription = _supabaseService.getEvergreenPostsStream().listen((posts) {
      if (mounted) setState(() => _suggestedPosts = posts);
    });

    final uid = AuthService.instance.currentUid;
    if (uid != null) {
      _followingSubscription = _supabaseService.getFollowingStream(uid).listen((list) {
        if (mounted) setState(() => _myFollowing = list);
      });
    }
    _startSlowLoadTimer();
    _loadDmBadge(); // Shabdika 2.0: inbox badge on home header
    _loadEconomyExtras(); // Shabdika 3.0: Post of the Day + birthdays + balance

    // Shabdika 3.0 — Blue Tick suggestion: track the current user's verified
    // flag reactively (profile may still be loading when initState runs).
    AuthService.instance.profileNotifier.addListener(_syncBlueTickSuggestion);
    _syncBlueTickSuggestion();

    // Refresh time labels every 60 s so "5m ago" etc. stay current between polls.
    _timeRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });

    // Shabdika 3.0 — fetch Live config once so the header Live icon can hide
    // when the admin disables the feature.
    _liveConfigFuture = LiveService.instance.loadConfig();

    // Listen for post edits, new posts, deletions, privacy changes, and blocks — applied instantly.
    SupabaseService.postUpdatedNotifier.addListener(_onPostUpdated);
    SupabaseService.newPostNotifier.addListener(_onNewPost);
    SupabaseService.postDeletedNotifier.addListener(_onPostDeleted);
    SupabaseService.postMadePrivateNotifier.addListener(_onPostMadePrivate);
    SupabaseService.userBlockedNotifier.addListener(_onUserBlocked);
  }

  /// Shabdika 2.0 — infinite scroll trigger: when the user is within 800 px
  /// of the bottom, fetch the next page of feed posts.
  void _onFeedScroll() {
    if (!_scrollController.hasClients) return;
    if (_isLoadingMore || !_hasMorePosts) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 800) {
      _loadMoreFeedPosts();
    }
  }

  Future<void> _loadMoreFeedPosts() async {
    final category = _categories[_selectedCategoryIndex];
    if (category == 'Suggested') return; // curated feed — no extra pages
    if (_isLoadingMore || !_hasMorePosts) return;
    _isLoadingMore = true;
    if (mounted) setState(() {});
    try {
      final page = await _supabaseService.fetchFeedPage(
        category: (category == 'For You') ? null : category,
        offset: _nextPageOffset,
        limit: _feedPageSize,
      );
      if (!mounted) return;
      setState(() {
        if (page.length < _feedPageSize) _hasMorePosts = false;
        final existingIds = _pagedExtraPosts.map((p) => p.id).toSet();
        for (final p in page) {
          if (!existingIds.contains(p.id)) _pagedExtraPosts.add(p);
        }
        _nextPageOffset += _feedPageSize;
        _isLoadingMore = false;
      });
      // Batch-load social state for newly appended posts.
      _loadSocialState(page);
    } catch (_) {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  void _resetFeedPagination() {
    _pagedExtraPosts.clear();
    _nextPageOffset = 50;
    _hasMorePosts = true;
    _isLoadingMore = false;
  }

  void _onPostUpdated() {
    final post = SupabaseService.postUpdatedNotifier.value;
    if (post != null && mounted) {
      setState(() => _localPostUpdates[post.id] = post);
    }
  }

  void _onNewPost() {
    final post = SupabaseService.newPostNotifier.value;
    if (post != null && mounted) {
      setState(() {
        _localNewPosts.removeWhere((p) => p.id == post.id);
        _localNewPosts.insert(0, post);
      });
    }
  }

  void _onPostDeleted() {
    final postId = SupabaseService.postDeletedNotifier.value;
    if (postId != null && mounted) {
      setState(() {
        _hiddenPostIds.add(postId);
        _localNewPosts.removeWhere((p) => p.id == postId);
      });
    }
  }

  void _onPostMadePrivate() {
    final postId = SupabaseService.postMadePrivateNotifier.value;
    if (postId != null && mounted) {
      setState(() {
        _hiddenPostIds.add(postId);
        _localNewPosts.removeWhere((p) => p.id == postId);
      });
    }
  }

  void _onUserBlocked() {
    final blockedUid = SupabaseService.userBlockedNotifier.value;
    if (blockedUid == null || !mounted) return;
    setState(() {
      // Instantly hide posts from the blocked author in local lists.
      for (final p in _localNewPosts) {
        if (p.authorUid == blockedUid) _hiddenPostIds.add(p.id);
      }
      _localNewPosts.removeWhere((p) => p.authorUid == blockedUid);
      // Also sweep stream-cached posts across all category caches.
      for (final key in List.of(_feedStreamCache.keys)) {
        final cached = SupabaseService.instance.getCachedFeedPosts(category: key) ?? [];
        for (final p in cached) {
          if (p.authorUid == blockedUid) _hiddenPostIds.add(p.id);
        }
      }
      // Remove from suggested posts section.
      _suggestedPosts.removeWhere((p) => p.authorUid == blockedUid);
      // Force suggested writers to re-fetch without the blocked user.
      _suggestedWritersFuture = null;
    });
  }

  void _startSlowLoadTimer() {
    _feedSlowTimer?.cancel();
    _feedSlowLoad = false;
    _feedSlowTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) setState(() => _feedSlowLoad = true);
    });
  }

  @override
  void dispose() {
    SupabaseService.postUpdatedNotifier.removeListener(_onPostUpdated);
    SupabaseService.newPostNotifier.removeListener(_onNewPost);
    SupabaseService.postDeletedNotifier.removeListener(_onPostDeleted);
    SupabaseService.postMadePrivateNotifier.removeListener(_onPostMadePrivate);
    SupabaseService.userBlockedNotifier.removeListener(_onUserBlocked);
    _scrollController.removeListener(_onFeedScroll);
    _feedSlowTimer?.cancel();
    _timeRefreshTimer?.cancel();
    _activeChallengeSubscription?.cancel();
    _followingSubscription?.cancel();
    _suggestedSubscription?.cancel();
    AuthService.instance.profileNotifier.removeListener(_syncBlueTickSuggestion);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.of(context).bg,
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          _buildSliverAppBar(),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildDynamicUploadBanner(),
                const SizedBox(height: 8), // Ensure space below AppBar
                _buildLiveRoomsBanner(),
                const SizedBox(height: 8),
                _buildCategoryBar(),
                const Divider(thickness: 1, height: 1),
              ],
            ),
          ),
        ],
        body: _buildMainFeed(),
      ),
    );
  }

  Widget _buildDynamicUploadBanner() {
    return ValueListenableBuilder<PostModel?>(
      valueListenable: HomeFeedScreen.pendingUpload,
      builder: (context, pendingPost, child) {
        if (pendingPost == null) return const SizedBox.shrink();
        
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.of(context).surface,
            border: Border(bottom: BorderSide(color: AppColors.of(context).border)),
          ),
          child: Row(
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: AppConstants.goldColor),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Posting...", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.of(context).text)),
                    Text(pendingPost.title ?? "A soulful piece", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Shabdika 3.0 — the big Live button area is a perfectly matched PAIR of
  /// premium buttons: "Join Live" (purple) and "Shabdika Shop" (gold).
  /// Both share identical height, radius, padding, icon size, typography and
  /// a trailing chevron — only the colors and content differ.
  Widget _buildLiveRoomsBanner() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: _buildTopPairButton(
              gradient: const LinearGradient(
                colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              shadowColor: AppConstants.inkColor.withValues(alpha: 0.2),
              iconCircleColor: Colors.white.withValues(alpha: 0.15),
              // Radio icon — the Live identity.
              icon: const Icon(Icons.radio_rounded, color: Colors.white, size: 20),
              title: "Join Live",
              titleColor: Colors.white,
              subtitle: "Rooms in real-time",
              subtitleColor: Colors.white70,
              chevronColor: Colors.white70,
              onTap: _showLiveRoomsOptions,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _buildTopPairButton(
              gradient: const LinearGradient(
                colors: [Color(0xFFF9A825), Color(0xFFFFD54F)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              shadowColor: const Color(0xFFF9A825).withValues(alpha: 0.3),
              iconCircleColor: Colors.white.withValues(alpha: 0.85),
              // The Shabdika logo in a small white circle — the Shop identity.
              icon: ClipOval(
                child: Image.asset(
                  'assets/images/logo.jpeg',
                  width: 26,
                  height: 26,
                  fit: BoxFit.cover,
                ),
              ),
              title: "Shabdika Shop",
              titleColor: Colors.black87,
              subtitle: "Shop & sell with coins",
              subtitleColor: Colors.black54,
              chevronColor: Colors.black54,
              onTap: () => Navigator.push(
                  context, MaterialPageRoute(builder: (_) => const ShopScreen())),
            ),
          ),
        ],
      ),
    );
  }

  /// One half of the matched Live/Shop pair. Every metric (padding, radius,
  /// icon circle, title/subtitle scale, chevron) is fixed here so the two
  /// halves can never drift apart visually.
  Widget _buildTopPairButton({
    required Gradient gradient,
    required Color shadowColor,
    required Color iconCircleColor,
    required Widget icon,
    required String title,
    required Color titleColor,
    required String subtitle,
    required Color subtitleColor,
    required Color chevronColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 68,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          gradient: gradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: shadowColor,
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: iconCircleColor,
              ),
              child: Center(child: icon),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.dmSans(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: titleColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.dmSans(fontSize: 10.5, color: subtitleColor),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, color: chevronColor, size: 18),
          ],
        ),
      ),
    );
  }

  void _showLiveRoomsOptions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        decoration: BoxDecoration(
          color: AppColors.of(context).surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40, height: 4,
                decoration: BoxDecoration(color: AppColors.of(context).border, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              "Join Live",
              style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
            ),
            const SizedBox(height: 18),
            // 2×2 premium grid: Live Rooms · All Rooms · My Rooms · Podcast.
            // Scroll-safe: on short screens (small phones, landscape, tablet
            // split view) the sheet scrolls instead of clipping a row — all
            // four options always stay reachable.
            SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildRoomTile(
                          icon: Icons.cell_tower_rounded,
                          color: Colors.redAccent,
                          label: "Live Rooms",
                          subtitle: "Join rooms that are live right now",
                          onTap: () {
                            Navigator.pop(context);
                            Navigator.push(context, MaterialPageRoute(builder: (_) => const audio_live.LiveExploreScreen()));
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildRoomTile(
                          icon: Icons.grid_view_rounded,
                          color: AppConstants.inkColor,
                          label: "All Rooms",
                          subtitle: "Browse all available live rooms",
                          onTap: () {
                            Navigator.pop(context);
                            Navigator.push(context, MaterialPageRoute(builder: (_) => const audio_live.LiveExploreScreen(allRooms: true)));
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _buildRoomTile(
                          icon: Icons.mic_rounded,
                          color: AppConstants.goldColor,
                          label: "My Rooms",
                          subtitle: "Rooms you host or participate in",
                          onTap: () {
                            Navigator.pop(context);
                            Navigator.push(context, MaterialPageRoute(builder: (_) => const audio_live.LiveExploreScreen(myRoomsOnly: true)));
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildRoomTile(
                          icon: Icons.podcasts_rounded,
                          color: const Color(0xFF8B5CF6),
                          label: "Podcast",
                          subtitle: "Multi-host video podcasts",
                          onTap: () {
                            Navigator.pop(context);
                            Navigator.push(context, MaterialPageRoute(builder: (_) => const LiveExploreScreen()));
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One premium card of the Join Live 2×2 grid — soft color-tinted rounded
  /// card with a gradient icon chip, a bold label, a short descriptive
  /// subtitle, a subtle border and a soft colored shadow. Fixed card height
  /// keeps the grid perfectly aligned; Ink+InkWell give the tactile ripple.
  Widget _buildRoomTile({
    required IconData icon,
    required Color color,
    required String label,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final textColor = AppColors.of(context).text;
    final mutedColor = AppColors.of(context).muted;
    return Material(
      color: Colors.transparent,
      child: Ink(
        height: 124,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              color.withValues(alpha: 0.13),
              color.withValues(alpha: 0.05),
            ],
          ),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: color.withValues(alpha: 0.22), width: 1),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.16),
              blurRadius: 14,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [color.withValues(alpha: 0.85), color],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.35),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Icon(icon, color: Colors.white, size: 22),
              ),
              const Spacer(),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.w800, fontSize: 14.5, color: textColor),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                    fontSize: 10.5, height: 1.25, color: mutedColor),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Revision 8 — compact, evenly-spaced header actions. The old default
  // IconButtons (48px each, five of them) overflowed the app bar on normal
  // phones and jammed the search icon against the logo/wordmark. Uniform
  // 40px slots with 21.5px icons keep every action visible with clean,
  // consistent spacing.
  Widget _headerAction({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final button = SizedBox(
      width: 40,
      height: 40,
      child: IconButton(
        onPressed: onTap,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        iconSize: 21.5,
        icon: Icon(icon, color: color),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip, child: button) : button;
  }

  Widget _buildSliverAppBar() {
    // Revision 7 — dark-mode clarity: the purple ink on the deep background
    // read badly, so header icons go WHITE in dark mode and the Hindi
    // "शब्दिका" wordmark turns brand gold. Light mode keeps the original.
    final isDarkHeader = Theme.of(context).brightness == Brightness.dark;
    final headerIcon =
        isDarkHeader ? Colors.white : AppConstants.inkColor;
    final titleColor =
        isDarkHeader ? const Color(0xFFE6C65A) : const Color(0xFF4A145C);
    return SliverAppBar(
      floating: true,
      pinned: true,
      backgroundColor: AppColors.of(context).surface,
      elevation: 0,
      automaticallyImplyLeading: false,
      centerTitle: false,
      titleSpacing: 12,
      title: Row(
        children: [
          Container(
            height: 30,
            width: 30,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.5), width: 1),
              image: const DecorationImage(
                image: AssetImage('assets/images/logo.jpeg'),
                fit: BoxFit.cover,
              ),
            ),
          ),
          const SizedBox(width: 8),
          // Flexible — the wordmark can never push the action row around
          // again; on very narrow screens it truncates instead of squeezing.
          Flexible(
            child: Text(
              AppConstants.appName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.yatraOne(
                fontSize: 24,
                color: titleColor,
                height: 1.0,
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Subtle indicator if we are likely in offline/stale mode
          ValueListenableBuilder<bool>(
            valueListenable: ValueNotifier(false), // TODO: Connect to a real offline notifier if available
            builder: (context, isOffline, _) {
              if (ConnectivityService.isOffline) {
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Colors.orange.withOpacity(0.1), borderRadius: BorderRadius.circular(4)),
                  child: Text("Offline", style: GoogleFonts.dmSans(fontSize: 8, fontWeight: FontWeight.bold, color: Colors.orange.shade900)),
                );
              }
              return const SizedBox.shrink();
            },
          ),
        ],
      ),
      actions: [
        _headerAction(
          icon: Icons.search_rounded,
          color: headerIcon,
          tooltip: 'Search',
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const UserSearchScreen())),
        ),
        StreamBuilder<int>(
          stream: _supabaseService.getUnreadNotificationCount(),
          builder: (context, snap) {
            final count = snap.data ?? 0;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                _headerAction(
                  icon: Icons.notifications_none_rounded,
                  color: headerIcon,
                  tooltip: 'Notifications',
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => NotificationsScreen())),
                ),
                if (count > 0)
                  Positioned(
                    top: 5,
                    right: 5,
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                      child: Center(
                        child: Text(
                          count > 99 ? "99+" : count.toString(),
                          style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        // Shabdika 3.0: Shabdika Podcast — multi-host live podcast hub
        // (TikTok-style), placed between the notification bell and Bytes.
        // Hidden when the admin disables the feature.
        FutureBuilder<LiveConfig>(
          future: _liveConfigFuture,
          builder: (context, snap) {
            final cfg = snap.data;
            if (cfg != null && !cfg.enabled) return const SizedBox.shrink();
            return _headerAction(
              icon: Icons.sensors_rounded,
              color: headerIcon,
              tooltip: 'Shabdika Podcast',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const LiveExploreScreen()),
              ),
            );
          },
        ),
        // Shabdika 2.0: Bytes — Instagram-style vertical video feed,
        // placed right BEFORE the inbox (Messages) bubble.
        _headerAction(
          icon: Icons.movie_filter_rounded,
          color: headerIcon,
          tooltip: 'Bytes',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ReelsViewerScreen()),
          ),
        ),
        // Shabdika 2.0: inbox (Messages) — sits right after the notification bell.
        Stack(
          clipBehavior: Clip.none,
          children: [
            _headerAction(
              icon: Icons.chat_bubble_outline_rounded,
              color: headerIcon,
              tooltip: 'Messages',
              onTap: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const DmListScreen()),
                );
                _loadDmBadge();
              },
            ),
            if (_dmUnread > 0 || _dmRequests > 0)
              Positioned(
                top: 5,
                right: 5,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                  decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                  child: Center(
                    child: Builder(builder: (context) {
                      // Task 48: unread messages take priority; 9+ when >9.
                      final n = _dmUnread > 0 ? _dmUnread : _dmRequests;
                      return Text(
                        n > 9 ? '9+' : '$n',
                        style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                      );
                    }),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildCategoryBar() {
    return SizedBox(
      height: 60,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        itemCount: _categories.length,
        itemBuilder: (context, index) {
          final isSelected = _selectedCategoryIndex == index;
          return Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilterChip(
              selected: isSelected,
              label: Text(_categories[index]),
              onSelected: (val) {
                setState(() {
                  _selectedCategoryIndex = index;
                  _resetFeedPagination(); // Shabdika 2.0: fresh pages per category
                });
              },
              labelStyle: GoogleFonts.dmSans(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected ? Colors.white : AppConstants.mutedColor,
              ),
              backgroundColor: AppColors.of(context).surface,
              selectedColor: AppColors.of(context).ink,
              checkmarkColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: isSelected ? AppConstants.inkColor : AppConstants.borderColor),
              ),
            ),
          );
        },
      ),
    );
  }



  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: Text(
        title,
        style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.of(context).text),
      ),
    );
  }

  Widget _buildSuggestedWriters() {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _suggestedWritersFuture ??= _supabaseService.getSuggestedWriters(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return SizedBox(
            height: 110,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 24),
              itemCount: 4,
              itemBuilder: (context, index) => const Padding(
                padding: EdgeInsets.only(right: 16),
                child: SkeletonLoading(width: 80, height: 110, borderRadius: 16),
              ),
            ),
          );
        }

        final writers = (snapshot.data ?? []).take(7).toList();
        return SizedBox(
          height: 110,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 24),
            itemCount: writers.length + 1,
            itemBuilder: (context, index) {
              if (index < writers.length) {
                return _buildWriterAvatar(writers[index]);
              } else {
                return _buildSeeAllWriters();
              }
            },
          ),
        );
      },
    );
  }

  Widget _buildSeeAllWriters() {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => UserListScreen(
              title: "Discover Writers",
              userStream: _supabaseService.getUsersStream(searchQuery: ''),
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.only(right: 24),
        child: Column(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: AppConstants.goldColor),
                color: AppConstants.goldColor.withValues(alpha: 0.05),
              ),
              child: const Icon(Icons.arrow_forward_rounded, color: AppConstants.goldColor),
            ),
            const SizedBox(height: 8),
            Text("See All", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
          ],
        ),
      ),
    );
  }

  Widget _buildWriterAvatar(Map<String, dynamic> writer) {
    final name = (writer['display_name'] ?? writer['name'])?.toString() ?? "Writer";
    final imageUrl = (writer['photo_url'] ?? writer['profileImageUrl'])?.toString();
    final uid = writer['uid']?.toString();

    return Padding(
      padding: const EdgeInsets.only(right: 16),
      child: Column(
        children: [
          UserAvatar(
            name: name,
            imageUrl: imageUrl,
            radius: 32,
            onTap: uid != null ? () => Navigator.push(context, MaterialPageRoute(builder: (context) => ProfileScreen(uid: uid))) : null,
          ),
          const SizedBox(height: 8),
          Text(name.split(" ")[0], style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  String _normalizeCategory(String? cat) {
    if (cat == null) return "POETRY";
    final c = cat.toUpperCase();
    if (c == "GHAZAL" || c == "STORY" || c == "AUDIO") return c;
    return "POETRY"; // Default professional category
  }

  Widget _buildMainFeed() {
    final category = _categories[_selectedCategoryIndex];

    // Suggested tab: show evergreen posts directly from pre-subscribed state
    if (category == "Suggested") {
      if (_suggestedPosts.isEmpty) {
        final col = AppColors.of(context);
        return Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.auto_awesome_outlined, size: 56, color: col.muted.withValues(alpha: 0.4)),
              const SizedBox(height: 16),
              Text("No suggested posts yet.", style: GoogleFonts.dmSans(color: col.muted, fontSize: 15)),
              const SizedBox(height: 8),
              Text("Check back soon — curated posts will appear here.", textAlign: TextAlign.center, style: GoogleFonts.dmSans(color: col.muted.withValues(alpha: 0.7), fontSize: 13)),
            ],
          ),
        );
      }
      return _buildFeedListView(_suggestedPosts, isSuggestedFeed: true);
    }

    final feedStream = _feedStreamCache.putIfAbsent(
      category,
      () => SupabaseService.instance.getPostsStream(category: category),
    );
    // Grab already-cached posts so StreamBuilder shows real data on frame 0 — no skeleton flash.
    final initialPosts = SupabaseService.instance.getCachedFeedPosts(category: category);
    return StreamBuilder<List<PostModel>>(
      stream: feedStream,
      initialData: initialPosts,
      builder: (context, snapshot) {
        // Always prefer cached data over any loading/error state.
        final cached = (snapshot.data ?? <PostModel>[])
            .where((p) => !_hiddenPostIds.contains(p.id))
            .toList();

        if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
          if (cached.isNotEmpty) {
            _feedSlowTimer?.cancel();
            return _buildFeedListView(cached);
          }
          if (_feedSlowLoad) return _buildSlowLoadState();
          return ListView.builder(
            padding: EdgeInsets.zero,
            itemCount: 5,
            itemBuilder: (_, __) => const SkeletonPostCard(),
          );
        }

        if (snapshot.hasError) {
          final error = snapshot.error.toString();
          if (error.contains('RESOURCE_EXHAUSTED') || error.contains('unavailable')) {
            debugPrint("🚀 [OFFLINE MODE] Showing cached posts due to Quota/Network error.");
          } else {
            debugPrint("⚠️ [Firestore] Home feed error: $error");
          }
          if (cached.isNotEmpty) {
            _feedSlowTimer?.cancel();
            return _buildFeedListView(cached);
          }
          if (_feedSlowLoad) return _buildSlowLoadState();
          return ListView.builder(
            padding: EdgeInsets.zero,
            itemCount: 5,
            itemBuilder: (_, __) => const SkeletonPostCard(),
          );
        }

        if ((!snapshot.hasData || snapshot.data!.isEmpty) && !ConnectivityService.isOffline) {
          if (cached.isNotEmpty) return _buildFeedListView(cached);
          // Don't show "no posts" until the first real network poll has returned.
          // While the poll is in flight, keep showing skeleton so the user never sees blank.
          if (snapshot.connectionState != ConnectionState.active) {
            return ListView.builder(
              padding: EdgeInsets.zero,
              itemCount: 5,
              itemBuilder: (_, __) => const SkeletonPostCard(),
            );
          }
          return _buildEmptyState();
        }

        // Data arrived — cancel the slow-load timer.
        _feedSlowTimer?.cancel();

        final posts = (snapshot.data ?? []).where((p) => !_hiddenPostIds.contains(p.id)).toList();

        if (_lastKnownPosts.isNotEmpty && posts.isNotEmpty) {
          final newCount = posts.where((p) => !_lastKnownPosts.any((old) => old.id == p.id)).length;
          if (newCount > 0 && !_showNewPostsBanner) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() { _newPostsCount = newCount; _showNewPostsBanner = true; });
            });
          }
        }
        if (_lastKnownPosts.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() { _lastKnownPosts = List.from(posts); });
          });
        }

        return _buildFeedListView(posts);
      },
    );
  }

  /// Task 50 — a single feed item must NEVER take the whole list down. If
  /// anything throws while building a card (bad data row, parse edge case,
  /// widget overflow guard, …) we degrade to a small "unavailable" row — a
  /// thrown error in release mode would otherwise render the ENTIRE feed
  /// blank because the sliver's layout dies with the item.
  Widget _guardFeedItem(Widget Function() build) {
    try {
      return build();
    } catch (e) {
      debugPrint('Feed item crashed — degraded to fallback: $e');
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(Icons.image_not_supported_outlined,
                size: 18, color: AppColors.of(context).muted),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'This post could not be displayed.',
                style: GoogleFonts.dmSans(
                    fontSize: 13, color: AppColors.of(context).muted),
              ),
            ),
          ],
        ),
      );
    }
  }

  Widget _buildFeedListView(List<PostModel> rawPosts, {bool isSuggestedFeed = false}) {
    // Batch-load liked/reposted/saved state for any new post IDs in this render.
    _loadSocialState(rawPosts);
    // Prepend posts created this session (not on suggested feed — suggested is curated).
    final streamIds = {for (final p in rawPosts) p.id};
    final extraPosts = isSuggestedFeed
        ? <PostModel>[]
        : _localNewPosts
            .where((p) => !streamIds.contains(p.id) && !_hiddenPostIds.contains(p.id))
            .toList();
    // Shabdika 2.0: append infinite-scroll pages beyond the polled first 50,
    // deduped against stream + session posts.
    final knownIds = {...streamIds, ...extraPosts.map((e) => e.id)};
    final pagedExtra = isSuggestedFeed
        ? <PostModel>[]
        : _pagedExtraPosts
            .where((p) => !knownIds.contains(p.id) && !_hiddenPostIds.contains(p.id))
            .toList();
    _loadSocialState(pagedExtra);
    final allRawPosts = [...extraPosts, ...rawPosts, ...pagedExtra];

    final Map<String, List<PostModel>> repostGroups = {};
    final List<PostModel> feedPosts = [];
    for (final post in allRawPosts) {
      if (!post.isOriginal && post.originalPostId != null) {
        repostGroups[post.originalPostId!] ??= [];
        repostGroups[post.originalPostId!]!.add(post);
      } else {
        feedPosts.add(post);
      }
    }
    for (final entry in repostGroups.entries) {
      if (!feedPosts.any((p) => p.id == entry.key)) feedPosts.add(entry.value.first);
    }
    try {
      // Shabdika 3.0 — actively-boosted posts float to the top of the feed
      // (Sponsored content gets priority visibility), then newest first.
      feedPosts.sort((a, b) {
        final aBoost = _isBoosted(a);
        final bBoost = _isBoosted(b);
        if (aBoost != bBoost) return aBoost ? -1 : 1;
        return b.createdAt.compareTo(a.createdAt);
      });
    } catch (_) {
      // createdAt is guaranteed by fromSupabase — sort failures can never be
      // allowed to take the whole feed down (release builds render blank).
    }

    return Stack(
      children: [
        RefreshIndicator(
          color: AppConstants.inkColor,
          onRefresh: () async {
            _resetFeedPagination(); // Shabdika 2.0: pull-to-refresh reloads pages
            setState(() {
              _showNewPostsBanner = false;
              _newPostsCount = 0;
              _lastKnownPosts = List.from(rawPosts);
            });
            if (_scrollController.hasClients) {
              _scrollController.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
            }
            // Shabdika 2.0 Phase 3: refresh the stories rail too (silent on error).
            _storyTrayKey.currentState?.refresh();
          },
          child: ListView.builder(
            controller: _scrollController,
            // Shabdika 3.0 — floating glass dock: keep the last card clear
            // of the bar (body extends behind it via extendBody).
            padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).padding.bottom + 24),
            cacheExtent: 1200,
            // Shabdika 3.0 — +1 when the Blue Tick suggestion card is showing
            // (it renders between the stories rail and the first post).
            itemCount: 1 +
                (_showBlueTickSuggestionCard && !isSuggestedFeed ? 1 : 0) +
                feedPosts.length +
                (_isLoadingMore && !isSuggestedFeed && feedPosts.isNotEmpty ? 1 : 0) +
                (ConnectivityService.isOffline ? 2 : 0),
            itemBuilder: (context, index) {
              // Shabdika 2.0 Phase 3: stories rail sits above the feed list,
              // scrolls with the content and is covered by the pull-to-refresh.
              if (index == 0) {
                return RepaintBoundary(
                  child: _guardFeedItem(() => StoryTray(key: _storyTrayKey)),
                );
              }
              // Shabdika 3.0 — Blue Tick suggestion card right below the
              // stories rail (the Live/Shop button pair sits above them).
              if (_showBlueTickSuggestionCard && !isSuggestedFeed && index == 1) {
                return RepaintBoundary(
                  child: _guardFeedItem(_buildBlueTickSuggestionCard),
                );
              }
              final postIndex = index - 1 - (_showBlueTickSuggestionCard && !isSuggestedFeed ? 1 : 0);
              if (postIndex >= feedPosts.length) {
                // Shabdika 2.0: bottom spinner row while the next page loads.
                if (postIndex == feedPosts.length && _isLoadingMore && !isSuggestedFeed) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: SizedBox(
                        width: 26, height: 26,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    ),
                  );
                }
                return const Padding(padding: EdgeInsets.only(top: 8.0), child: SkeletonPostCard());
              }
              final isWritersPoint = postIndex == 1;
              // Show suggested posts section after the 4th post in For You feed
              final isSuggestedSection = !isSuggestedFeed && postIndex == 4 && _suggestedPosts.isNotEmpty;
              // Shabdika 3.0 — Post of the Day appears after every 2-3 posts
              // (3rd card, then every 6th) with a premium featured design.
              final showPostOfTheDay = !isSuggestedFeed &&
                  postIndex >= 2 &&
                  (postIndex == 2 || (postIndex - 2) % 6 == 0) &&
                  _postOfTheDay != null &&
                  _postOfTheDay!.id != feedPosts[postIndex].id;
              final reposters = repostGroups[feedPosts[postIndex].originalPostId ?? feedPosts[postIndex].id] ?? [];
              return RepaintBoundary(
                child: _guardFeedItem(() => Column(
                  children: [
                    _buildPostCard(
                      feedPosts[postIndex],
                      key: ValueKey(feedPosts[postIndex].id),
                      reposters: reposters,
                      showSuggestedBadge: isSuggestedFeed,
                    ),
                    if (showPostOfTheDay) ...[
                      const SizedBox(height: 6),
                      PostOfTheDayCard(
                        post: _postOfTheDay!,
                        likesToday: _postOfTheDayLikes,
                        onGiftSent: _loadEconomyExtras,
                      ),
                    ],
                    if (isWritersPoint) ...[
                      const Divider(thickness: 6, color: Color(0xFFF3F4F6)),
                      _buildSectionHeader("Suggested Writers"),
                      _buildSuggestedWriters(),
                      const Divider(thickness: 6, color: Color(0xFFF3F4F6)),
                    ] else if (isSuggestedSection) ...[
                      const Divider(thickness: 6, color: Color(0xFFF3F4F6)),
                      _buildSuggestedPostsSection(),
                      const Divider(thickness: 6, color: Color(0xFFF3F4F6)),
                    ] else ...[
                      const Divider(thickness: 6, color: Color(0xFFF3F4F6)),
                    ],
                  ],
                )),
              );
            },
          ),
        ),
        if (_showNewPostsBanner)
          Positioned(
            top: 12, left: 0, right: 0,
            child: Center(
              child: GestureDetector(
                onTap: () {
                  setState(() { _showNewPostsBanner = false; _newPostsCount = 0; _lastKnownPosts = List.from(rawPosts); });
                  if (_scrollController.hasClients) {
                    _scrollController.animateTo(0, duration: const Duration(milliseconds: 400), curve: Curves.easeOut);
                  }
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppConstants.inkColor,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [BoxShadow(color: AppConstants.inkColor.withValues(alpha: 0.3), blurRadius: 12, offset: const Offset(0, 4))],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 16),
                      const SizedBox(width: 8),
                      Text(
                        "$_newPostsCount new post${_newPostsCount > 1 ? 's' : ''}",
                        style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSuggestedPostsSection() {
    final posts = _suggestedPosts.take(3).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
          child: Row(
            children: [
              const Icon(Icons.auto_awesome_rounded, color: AppConstants.goldColor, size: 16),
              const SizedBox(width: 8),
              Text("Suggested Posts", style: GoogleFonts.playfairDisplay(fontSize: 17, fontWeight: FontWeight.w600, color: AppColors.of(context).text)),
              const Spacer(),
              GestureDetector(
                onTap: () => setState(() => _selectedCategoryIndex = 1),
                child: Text("See all", style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.goldColor, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
        ...posts.map((p) => Column(
          children: [
            _buildPostCard(p, key: ValueKey('suggested_${p.id}'), showSuggestedBadge: true),
            const Divider(thickness: 1, height: 1, color: Color(0xFFF3F4F6)),
          ],
        )),
      ],
    );
  }

  // ── Task 54: age-restricted gate helpers ─────────────────────────────────
  /// Verifies the viewer's age (one-time) and then opens the gated post.
  Future<void> _handleAgeGatedTap(PostModel post, {bool openReels = false}) async {
    final isOwn = post.authorUid == SupabaseService.instance.currentUid;
    if (!isOwn) {
      final ok = await ensureAgeVerified(context);
      if (!ok) return;
    }
    if (!mounted) return;
    if (openReels) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: post.id)));
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (context) => PostDetailScreen(post: post)));
    }
  }

  Widget _buildPostCard(PostModel rawPost, {
Key? key, List<PostModel> reposters = const [], bool showSuggestedBadge = false}) {
    // Merge any locally-applied overrides (edits, comment count deltas) so the
    // card reflects changes instantly without waiting for the stream to re-poll.
    final post = _localPostUpdates[rawPost.id] ?? rawPost;
    // Guard: never render a visually empty post card
    final bool isAudio = post.type == 'audio';
    final bool isReel = post.type == 'reel'; // Shabdika 2.0
    final bool isPhoto = post.type == 'photo'; // Shabdika 2.0
    final hasImage = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;
    // Task 54 — age gate: null badge = render exactly as before.
    final isOwnPost = post.authorUid == SupabaseService.instance.currentUid;
    final ageBadge = ageGateBadgeFor(post, isOwn: isOwnPost);
    Widget gated(Widget media, {bool openReels = false}) {
      final b = ageBadge;
      if (b == null) return media;
      return AgeGateBlur(
        child: media,
        label: b.label,
        subtitle: b.subtitle,
        accent: b.accent,
        icon: b.icon,
        onTap: () => _handleAgeGatedTap(post, openReels: openReels),
      );
    }
    final bool isRepost = post.repostedByUid != null;
    final bool hasContent = isAudio
        ? (post.audioUrl != null && post.audioUrl!.isNotEmpty)
        : isReel
            ? (post.videoUrl != null && post.videoUrl!.isNotEmpty)
            : (hasImage || (post.content != null && post.content!.trim().isNotEmpty) || (post.title != null && post.title!.trim().isNotEmpty));
    if (!hasContent) return const SizedBox.shrink();

    return Container(
      color: AppColors.of(context).surface,
      padding: const EdgeInsets.symmetric(vertical: 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Aggregated Repost Header
          if (isRepost || reposters.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(
                children: [
                  // Reposters avatars (up to 3) — deduped: when this card IS a
                  // repost row (original not in feed), `post` itself is also in
                  // `reposters`, which used to render the same DP twice.
                  ...(() {
                    final seen = <String>{};
                    final allReposters = <PostModel>[
                      if (isRepost) post,
                      ...reposters,
                    ].where((r) {
                      final key = (r.repostedByUid != null && r.repostedByUid!.isNotEmpty)
                          ? r.repostedByUid!
                          : r.id;
                      return seen.add(key);
                    }).toList();
                    return allReposters.take(3).map((r) => Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: CircleAvatar(
                        radius: 8,
                        backgroundColor: AppConstants.goldColor.withValues(alpha: 0.1),
                        backgroundImage: (r.repostedByImage != null && r.repostedByImage!.isNotEmpty)
                            ? ImageUtil.getImageProvider(r.repostedByImage!)
                            : null,
                        child: (r.repostedByImage == null || r.repostedByImage!.isEmpty)
                            ? const Icon(Icons.person, size: 8, color: AppConstants.goldColor)
                            : null,
                      ),
                    )).toList();
                  })(),
                  const SizedBox(width: 6),
                  Icon(Icons.repeat_rounded, size: 13, color: AppColors.of(context).muted),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      _buildRepostLabel(post, reposters),
                      style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.of(context).muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),

          // 2. Author Header
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                UserAvatar(
                  name: post.authorName,
                  // For the current user's own posts, always use the live profile pic
                  // so edits to the profile photo show immediately without waiting for
                  // the post record's author_image field to be refreshed by a poll.
                  imageUrl: (post.authorUid == _supabaseService.currentUid)
                      ? (AuthService.instance.currentProfile?.profileImageUrl ?? post.authorImage)
                      : post.authorImage,
                  radius: 18,
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => ProfileScreen(uid: post.authorUid))),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          GestureDetector(
                            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => ProfileScreen(uid: post.authorUid))),
                            child: Text(post.authorName, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.of(context).text)),
                          ),
                          // Task 71 — moderators wear the GREEN tick in the
                          // feed too (matches their profile), verified stays blue.
                          if (post.authorIsVerified || post.authorIsAdmin)
                            Padding(
                                padding: const EdgeInsets.only(left: 3),
                                child: Icon(Icons.verified,
                                    color: post.authorIsModerator
                                        ? Colors.green.shade600
                                        : Colors.blue,
                                    size: 13)),
                          if (post.authorIsAdmin)
                            const Padding(padding: EdgeInsets.only(left: 4), child: BadgeIcon(badgeId: 'admin', size: 14)),
                          // Shabdika 3.0 — Happy Birthday pill beside the name on
                          // the birthday person's posts in the feed.
                          if (_birthdayUids.contains(post.authorUid)) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                    colors: [Color(0xFFE91E63), Color(0xFF9C27B0)]),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text('🎂', style: TextStyle(fontSize: 9)),
                                  const SizedBox(width: 3),
                                  Text('Happy Birthday',
                                      style: GoogleFonts.dmSans(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white)),
                                ],
                              ),
                            ),
                          ],
                          if (showSuggestedBadge) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppConstants.goldColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.4)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.auto_awesome_rounded, size: 9, color: AppConstants.goldColor),
                                  const SizedBox(width: 3),
                                  Text("Suggested", style: GoogleFonts.dmSans(fontSize: 9, fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          if (post.authorUid != _supabaseService.currentUid && !_isFollowing(post.authorUid))
                            GestureDetector(
                              onTap: () {
                                // Optimistic local update for instant feedback
                                setState(() {
                                  _myFollowing.add(UserModel(
                                    uid: post.authorUid,
                                    name: post.authorName,
                                    username: post.authorUsername ?? '',
                                    email: '', // Not needed for local UI
                                    categories: [], // Not needed for local UI
                                    profileImageUrl: post.authorImage,
                                    followersCount: 0,
                                    followingCount: 0,
                                    isVerified: post.authorIsVerified,
                                    badges: post.authorIsAdmin ? ['admin'] : [],
                                    createdAt: DateTime.now(),
                                  ));
                                });
                                // Quietly follow in the background
                                _supabaseService.followUser(post.authorUid);
                              },
                              child: Text(
                                "• Follow",
                                style: GoogleFonts.dmSans(
                                  color: AppConstants.inkColor,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (post.formattedAuthorUsername.isNotEmpty)
                        Text(
                          post.formattedAuthorUsername,
                          style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor, fontWeight: FontWeight.w600),
                        ),
                        Row(
                          children: [
                            RelativeTimeText(
                              dateTime: post.createdAt,
                              style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.of(context).muted),
                            ),
                            Text(
                              " • ${_normalizeCategory(post.category)}",
                              style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.of(context).muted),
                            ),
                          ],
                        ),
                        // Task 58 — exact upload date & time
                        Text(
                          TimeUtil.formatExact(post.createdAt),
                          style: GoogleFonts.dmSans(
                              fontSize: 10, color: AppColors.of(context).muted.withValues(alpha: 0.75)),
                        ),
                    ],
                  ),
                ),
                GestureDetector(
                  onTap: () => _showPostOptions(post),
                  child: Icon(Icons.more_horiz, color: AppColors.of(context).muted),
                ),
              ],
            ),
          ),

          // Shabdika 3.0 — shared avatar stack for collaborative posts.
          if (post.collaboratorUids.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: CollabAvatarStack(
                authorUid: post.authorUid,
                authorName: post.authorName,
                authorImage: post.authorImage,
                collaboratorUids: post.collaboratorUids,
              ),
            ),

          // Shabdika 3.0 — premium Sponsored tag on boosted posts/Bytes.
          if (_isBoosted(post))
            Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [AppConstants.goldColor, Color(0xFFF9E79F)]),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFB8860B), width: 0.8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.rocket_launch_rounded,
                      size: 13, color: Colors.black87),
                  const SizedBox(width: 6),
                  Text('Sponsored',
                      style: GoogleFonts.dmSans(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                          letterSpacing: 0.6)),
                ],
              ),
            ),

          // 3. Media Content
          GestureDetector(
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => PostDetailScreen(post: post))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isAudio) ...[
                  AspectRatio(
                    aspectRatio: 1.5,
                    child: hasImage
                        ? Image(image: ImageUtil.getImageProvider(post.coverImageUrl!), fit: BoxFit.cover)
                        : Container(color: AppConstants.inkColor.withValues(alpha: 0.05), child: const Icon(Icons.music_note, size: 64, color: AppConstants.goldColor)),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SoulfulAudioPlayer(post: post),
                  ),
                ] else if (isReel) ...[
                  // Shabdika 2.0: Byte preview — tap opens the Instagram-style
                  // vertical Bytes viewer (inner GestureDetector wins the tap).
                  // Task 46: the cover renders at its NATURAL ratio — tall
                  // Byte covers are no longer cropped top/bottom in the feed.
                  GestureDetector(
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: post.id))),
                    child: hasImage
                        ? gated(NaturalRatioImage(
                            imageUrl: post.coverImageUrl!,
                            overlayChildren: [
                              // Bottom gradient + duration badge
                              Positioned(
                                left: 0, right: 0, bottom: 0,
                                child: Container(
                                  height: 70,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [Colors.transparent, Colors.black.withValues(alpha: 0.55)],
                                    ),
                                  ),
                                ),
                              ),
                              Center(
                                child: Container(
                                  width: 62,
                                  height: 62,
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
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.flash_on_rounded, size: 12, color: Colors.white70),
                                      const SizedBox(width: 4),
                                      Text('BYTE', style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white70, letterSpacing: 1)),
                                    ],
                                  ),
                                ),
                              ),
                              // Shabdika 3.0 — TikTok-style view count on every Byte.
                              Positioned(
                                left: 12,
                                bottom: 12,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.55),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.visibility_rounded, size: 12, color: Colors.white70),
                                      const SizedBox(width: 4),
                                      Text(
                                        FormatUtil.formatCount(post.viewsCount),
                                        style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white70),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ), openReels: true)
                        : Container(color: Colors.black),
                  ),
                ] else if (isPhoto && hasImage) ...[
                  // Shabdika 2.0: photo post — the picture IS the post.
                  // Task 46: natural aspect ratio — full photo, zero crop.
                  gated(NaturalRatioImage(imageUrl: post.coverImageUrl!)),
                  if ((post.caption ?? post.content ?? post.title ?? '').trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      // Revision 6 — long descriptions collapse behind a gold
                      // "more" pill; tapping opens the full description.
                      child: ClickableCaption(
                        text: (post.caption ?? post.content ?? post.title!).trim(),
                        style: GoogleFonts.dmSans(fontSize: 13.5, height: 1.45, color: AppColors.of(context).text),
                      ),
                    ),
                ] else ...[
                  // Large Poetry Impact Card (Instagram style)
                  gated(AspectRatio(
                    aspectRatio: 1.0, // Square
                    child: Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: _parsePostBgColor(post.backgroundColor),
                        image: hasImage ? DecorationImage(image: ImageUtil.getImageProvider(post.coverImageUrl!), fit: BoxFit.cover) : null,
                      ),
                      child: Stack(
                        children: [
                          Container(
                            color: hasImage ? Colors.black.withValues(alpha: 0.35) : Colors.transparent,
                            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 60),
                            child: Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (post.title != null && post.title!.isNotEmpty) ...[
                                    Text(
                                      post.title!.toUpperCase(),
                                      textAlign: _postTextAlign(post),
                                      textDirection: _postTextDirection(post),
                                      style: _getPostStyle(post).copyWith(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        color: _resolvePostTextColor(post, hasImage),
                                        letterSpacing: 2,
                                      ),
                                    ),
                                    const SizedBox(height: 24),
                                    Container(width: 40, height: 1, color: _resolvePostTextColor(post, hasImage).withValues(alpha: 0.3)),
                                    const SizedBox(height: 24),
                                  ],
                                  Expanded(
                                    child: Center(
                                      child: (post.content?.length ?? 0) > 200
                                          ? Text(
                                              "${post.content!.substring(0, 200)}...",
                                              textAlign: _postTextAlign(post),
                                              textDirection: _postTextDirection(post),
                                              style: _getPostStyle(post).copyWith(
                                                color: _resolvePostTextColor(post, hasImage),
                                                fontSize: 16,
                                                height: 1.8,
                                              ),
                                            )
                                          : Text(
                                              post.content ?? "",
                                              textAlign: _postTextAlign(post),
                                              textDirection: _postTextDirection(post),
                                              style: _getPostStyle(post).copyWith(
                                                color: _resolvePostTextColor(post, hasImage),
                                                fontSize: 16,
                                                height: 1.8,
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // Branding Watermark (Bottom Left)
                          Positioned(
                            bottom: 12,
                            left: 14,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.auto_awesome, size: 10, color: _resolvePostTextColor(post, hasImage).withValues(alpha: 0.3)),
                                const SizedBox(width: 4),
                                Text(
                                  "शब्दिका",
                                  style: GoogleFonts.dmSans(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 2,
                                    color: _resolvePostTextColor(post, hasImage).withValues(alpha: 0.3),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Abs bottom indicator
                          if ((post.content?.length ?? 0) > 200)
                            Positioned(
                              bottom: 10,
                              left: 0,
                              right: 0,
                              child: Center(
                                child: TextButton.icon(
                                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post))),
                                  icon: Icon(Icons.arrow_forward_rounded, size: 14, color: AppConstants.goldColor.withValues(alpha: 0.8)),
                                  label: Text("READ MORE", style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold, color: AppConstants.goldColor.withValues(alpha: 0.8))),
                                  style: TextButton.styleFrom(
                                    backgroundColor: _resolvePostTextColor(post, hasImage).withValues(alpha: 0.12),
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                ),
                              ),
                            ),
                          // Author credit watermark
                          if (post.authorUsername != null && post.authorUsername!.isNotEmpty)
                            Positioned(
                              bottom: 12,
                              right: 14,
                              child: Text(
                                "— ${post.authorUsername}",
                                style: GoogleFonts.dmSans(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: _resolvePostTextColor(post, hasImage).withValues(alpha: 0.65),
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ), openReels: false),
                  // Shabdika 3.0 — Translate button on written (poetry) posts.
                  if ((post.content ?? '').trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: _buildTranslateButton(post),
                    ),
                ],
              ],
            ),
          ),

          // 4. Action Row — social state from batch-loaded maps, no per-post streams.
          _buildActionRow(post),
                if (_activeChallenge != null && _postMatchesChallenge(post, _activeChallenge!))
                  _buildVoteButton(post, _activeChallenge!),
                const SizedBox(height: 6),
                if (post.caption != null && post.caption!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: ClickableCaption(
                      authorName: post.authorName,
                      authorUid: post.authorUid,
                      text: post.caption!,
                      style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(context).text),
                    ),
                  ),
                if ((_localPostUpdates[post.id] ?? post).commentsCount > 0)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: GestureDetector(
                      onTap: () {
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (context) => CommentsBottomSheet(
                            postId: post.originalPostId ?? post.id,
                            // Task 58: reposts — the original author is unknown
                            // client-side here, so owner moderation only applies
                            // to non-repost cards.
                            postAuthorUid: post.originalPostId == null ? post.authorUid : null,
                          ),
                        );
                      },
                      child: Text(
                        "View all ${(_localPostUpdates[post.id] ?? post).commentsCount} comments",
                        style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.of(context).muted),
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
              ],
            ),
          );
  }

  Widget _buildActionRow(PostModel post) {
    final targetId = post.originalPostId ?? post.id;
    final isOwnPost = post.authorUid == _supabaseService.currentUid; // Shabdika 3.0 — Boost gating
    final isLikedEff    = _localLiked[post.id]    ?? _likedMap[targetId]    ?? false;
    final isRepostedEff = _localReposted[post.id] ?? _repostedMap[targetId] ?? false;
    final isSavedEff    = _localSaved[post.id]    ?? _savedMap[targetId]    ?? false;
    // Block interaction until we've confirmed social state from DB for this post.
    // Prevents double-like: if user already liked a post, tapping before state loads
    // would call toggleLike which finds the existing like and removes it (wrong).
    final canInteract = _confirmedSocialIds.contains(targetId) ||
        _localLiked.containsKey(post.id) ||
        _localReposted.containsKey(post.id) ||
        _localSaved.containsKey(post.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              _buildActionIcon(
                icon: isLikedEff ? Icons.favorite : Icons.favorite_border,
                color: isLikedEff ? AppConstants.roseColor : AppConstants.inkColor,
                count: (_localPostUpdates[post.id] ?? post).likesCount,
                onTap: canInteract ? () => _optimisticToggleLike(post, isLikedEff) : null,
              ),
              const SizedBox(width: 16),
              _buildActionIcon(
                icon: Icons.chat_bubble_outline,
                count: (_localPostUpdates[post.id] ?? post).commentsCount,
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (context) => CommentsBottomSheet(
                      postId: targetId,
                      postAuthorUid: post.originalPostId == null ? post.authorUid : null,
                    ),
                  );
                },
              ),
              const SizedBox(width: 16),
              _buildActionIcon(
                icon: Icons.repeat_rounded,
                color: isRepostedEff ? const Color(0xFF00BA7C) : AppConstants.inkColor,
                count: (_localPostUpdates[post.id] ?? post).repostsCount,
                onTap: canInteract ? () => _optimisticToggleRepost(post, isRepostedEff) : null,
              ),
              const SizedBox(width: 16),
              _buildActionIcon(
                icon: Icons.send_rounded,
                count: (_localPostUpdates[post.id] ?? post).sharesCount,
                onTap: () {
                  // Task 46 — Instagram-style share sheet (DM share +
                  // WhatsApp / X / Facebook / Instagram + system More).
                  PostShareSheet.show(context, post);
                },
                isShare: true,
              ),
              // Shabdika 3.0 — Gift button right beside Share on EVERY post/Byte.
              const SizedBox(width: 16),
              _buildActionIcon(
                icon: Icons.card_giftcard_rounded,
                color: AppConstants.goldColor,
                count: null,
                onTap: () async {
                  final sent = await GiftPickerSheet.show(
                    context,
                    targetId,
                    authorName: post.authorName,
                    isReel: post.type == 'reel',
                    initialBalance: _coinBalanceHint,
                  );
                  if (sent) _loadEconomyExtras();
                },
              ),
              // Shabdika 3.0 — Boost button on your OWN posts/Bytes only.
              if (isOwnPost) ...[
                const SizedBox(width: 16),
                GestureDetector(
                  onTap: () async {
                    final boosted = await BoostSheet.show(
                      context,
                      targetId,
                      isReel: post.type == 'reel',
                      initialBalance: _coinBalanceHint,
                    );
                    if (boosted) _loadEconomyExtras();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                          colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)]),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _isBoosted(post) ? Icons.check_circle_rounded : Icons.rocket_launch_rounded,
                          size: 13,
                          color: _isBoosted(post) ? AppConstants.gold2Color : Colors.white,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _isBoosted(post) ? 'Boosted' : 'Boost',
                          style: GoogleFonts.dmSans(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                              color: _isBoosted(post) ? AppConstants.gold2Color : Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const Spacer(),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                icon: Icon(isSavedEff ? Icons.bookmark : Icons.bookmark_border, size: 28,
                    color: isSavedEff ? AppConstants.goldColor : AppConstants.inkColor),
                onPressed: canInteract ? () => _optimisticToggleSave(post, isSavedEff) : null,
              ),
            ],
          ),
        ),
        if ((_localPostUpdates[post.id] ?? post).likesCount > 0)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: GestureDetector(
              onTap: () => Navigator.push(context, MaterialPageRoute(
                  builder: (context) => UserListScreen(title: "Likes", userStream: _supabaseService.getPostLikesStream(targetId)))),
              child: Row(
                children: [
                  _buildRecentLikesStack(post.recentLikes),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      FormatUtil.formatLikeString(
                        likesCount: (_localPostUpdates[post.id] ?? post).likesCount,
                        isLikedByMe: isLikedEff,
                        followedUserWhoLiked: () {
                          for (final likerUid in post.recentLikes) {
                            final f = _myFollowing.where((u) => u.uid == likerUid).firstOrNull;
                            if (f != null) return f.name.split(' ').first;
                          }
                          return null;
                        }(),
                      ),
                      style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  // ── Shabdika 3.0 — Translate button on written posts ────────────────────
  // Detects Hindi / Urdu / Roman Hindi-Urdu / English and offers the
  // meaningful translations. The original text is never replaced — the
  // translation opens in a premium sheet underneath it.

  Widget _buildTranslateButton(PostModel post) {
    final detected = TranslationService.detect(post.content ?? '');
    // Revision 1 — English posts now ALSO get the Translate pill (Hindi +
    // Urdu targets). Only undetectable content stays button-free.
    if (detected == PostLanguage.unknown) {
      return const SizedBox.shrink();
    }
    final options = TranslationService.optionsFor(detected);
    if (options.isEmpty) return const SizedBox.shrink();
    return GestureDetector(
      onTap: () => _showTranslateSheet(post, detected, options),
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

  void _showTranslateSheet(PostModel post, PostLanguage detected,
      List<TranslationOption> options) {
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
                    _TranslateOptionTile(
                      label: opt.label,
                      text: post.content ?? '',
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

  String _buildRepostLabel(PostModel post, List<PostModel> reposters) {
    final all = <String>[];
    if (post.repostedByName != null) all.add(post.repostedByName!);
    for (final r in reposters) {
      if (r.repostedByName != null && !all.contains(r.repostedByName!)) {
        all.add(r.repostedByName!);
      }
    }
    if (all.isEmpty) return "reposted";
    if (all.length == 1) return "${all[0]} reposted";
    if (all.length == 2) return "${all[0]} and ${all[1]} reposted";
    return "${all[0]} and ${all.length - 1} others reposted";
  }

  Widget _buildRecentLikesStack(List<String> userIds) {
    if (userIds.isEmpty) return const SizedBox.shrink();
    final top3 = userIds.take(3).toList();
    // Static colored circles — no per-post network streams (performance)
    final colors = [AppConstants.roseColor, AppConstants.goldColor, AppConstants.inkColor];
    return SizedBox(
      height: 24,
      width: 20.0 + (top3.length - 1) * 12.0,
      child: Stack(
        children: List.generate(top3.length, (index) {
          return Positioned(
            left: index * 12.0,
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors[index % colors.length].withValues(alpha: 0.8),
                border: Border.all(color: Colors.white, width: 1.5),
              ),
              child: const Icon(Icons.favorite, size: 10, color: Colors.white),
            ),
          );
        }),
      ),
    );
  }

  TextStyle _getPostStyle(PostModel post) {
    const double height = 1.8;
    switch (post.fontStyle) {
      case 'Playfair Display': return GoogleFonts.playfairDisplay(fontSize: 18+2, color: AppConstants.inkColor, height: height, fontWeight: FontWeight.w500);
      case 'Roboto': return GoogleFonts.roboto(fontSize: 16, color: AppConstants.inkColor, height: 1.6);
      case 'Lora': return GoogleFonts.lora(fontSize: 17, color: AppConstants.inkColor, height: height);
      case 'Oswald': return GoogleFonts.oswald(fontSize: 16, color: AppConstants.inkColor, height: 1.5);
      // Shabdika 3.0 — Hindi (Devanagari) fonts.
      case 'Hind': return GoogleFonts.hind(fontSize: 16, color: AppConstants.inkColor, height: height);
      case 'Mukta': return GoogleFonts.mukta(fontSize: 16, color: AppConstants.inkColor, height: height);
      case 'Noto Sans Devanagari': return GoogleFonts.notoSansDevanagari(fontSize: 16, color: AppConstants.inkColor, height: height);
      case 'Rozha One': return GoogleFonts.rozhaOne(fontSize: 18+2, color: AppConstants.inkColor, height: height);
      case 'Kalam': return GoogleFonts.kalam(fontSize: 16, color: AppConstants.inkColor, height: height);
      default: return GoogleFonts.dmSans(fontSize: 16, color: AppConstants.inkColor, height: height);
    }
  }

  // ── Shabdika 3.0 — alignment + RTL rendering (feed cards) ─────────────

  /// Posts render with the alignment saved in the writing editor;
  /// posts without a value keep the original centered look.
  TextAlign _postTextAlign(PostModel post) {
    switch (post.textAlign) {
      case 'left':
        return TextAlign.left;
      case 'right':
        return TextAlign.right;
      default:
        return TextAlign.center;
    }
  }

  /// Urdu (Arabic-script) posts render right-to-left.
  TextDirection? _postTextDirection(PostModel post) {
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

  Color _parsePostBgColor(String? value) {
    if (value == null || value.isEmpty) return AppConstants.inkColor;
    try {
      final s = value.trim();
      // Integer stored as string (e.g. "4278190080")
      final asInt = int.tryParse(s);
      if (asInt != null) return Color(asInt);
      // Hex with or without #
      final hex = s.startsWith('#') ? s : '#$s';
      final parsed = hex.length == 7
          ? '0xFF${hex.substring(1)}'
          : hex.replaceAll('#', '0xFF');
      return Color(int.parse(parsed));
    } catch (_) {
      return AppConstants.inkColor;
    }
  }

  bool _isColorDark(String? value) {
    if (value == null || value.isEmpty) return true;
    try {
      return _parsePostBgColor(value).computeLuminance() < 0.5;
    } catch (_) {
      return true;
    }
  }

  // Task 68 — saved textColor wins (even over wallpapers — the editor picks
  // readable defaults); otherwise luminance-computed from bg.
  Color _resolvePostTextColor(PostModel post, bool hasImage) {
    if (post.textColor != null && post.textColor!.isNotEmpty) {
      try { return _parsePostBgColor(post.textColor); } catch (_) {}
    }
    if (hasImage) return Colors.white;
    return _isColorDark(post.backgroundColor) ? Colors.white : AppConstants.inkColor;
  }


  bool _postMatchesChallenge(PostModel post, CommunityChallenge challenge) {
    final postCat = post.category.toUpperCase();
    final challengeCat = challenge.category.toUpperCase();
    if (challengeCat.contains('AUDIO')) return postCat == 'AUDIO';
    if (challengeCat.contains('STORY')) return postCat == 'STORY';
    if (challengeCat.contains('GHAZAL') || challengeCat.contains('POETRY')) {
      return postCat == 'POETRY' || postCat == 'GHAZAL';
    }
    if (challengeCat.contains('SHAYARI')) return postCat == 'SHAYARI' || postCat == 'POETRY';
    return false;
  }

  Widget _buildVoteButton(PostModel post, CommunityChallenge challenge) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: StreamBuilder<String?>(
        stream: _supabaseService.getUserVoteStream(challenge.id),
        builder: (context, snap) {
          final myVotedPostId = snap.data;
          final isMyVote = myVotedPostId == post.id;
          final alreadyVotedElsewhere = myVotedPostId != null && myVotedPostId != post.id;
          return GestureDetector(
            onTap: () => _supabaseService.voteForPost(
              challengeId: challenge.id,
              postId: post.id,
              authorUid: post.authorUid,
              authorName: post.authorName,
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: isMyVote ? Colors.blue : Colors.blue.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.blue.withOpacity(isMyVote ? 1 : 0.2)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(isMyVote ? Icons.how_to_vote_rounded : Icons.how_to_vote_outlined, size: 16, color: isMyVote ? Colors.white : Colors.blue),
                  const SizedBox(width: 8),
                  Text(
                    isMyVote ? "✓ Your Vote" : alreadyVotedElsewhere ? "Change Vote Here" : "Vote · ${challenge.category}",
                    style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: isMyVote ? Colors.white : Colors.blue),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildActionIcon({required IconData icon, required int? count, VoidCallback? onTap, Color? color, bool isShare = false}) {
    final iconColor = color ?? AppColors.of(context).ink;
    return GestureDetector(
      onTap: onTap,
      child: Row(
        children: [
          isShare
              ? Transform.rotate(angle: -0.4, child: Icon(icon, size: 26, color: iconColor))
              : Icon(icon, size: 26, color: iconColor),
          const SizedBox(width: 4),
          if (count != null)
            Text(
              FormatUtil.formatCount(count),
              style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w600, color: iconColor),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectionErrorState() {
    final col = AppColors.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.auto_awesome_rounded, size: 48, color: AppConstants.goldColor.withValues(alpha: 0.3)),
          const SizedBox(height: 16),
          Text("Welcome to शब्दिका", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 8),
          Text("Your soulful feed is preparing...", style: GoogleFonts.dmSans(fontSize: 14, color: col.muted)),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final col = AppColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.edit_note_rounded, size: 48, color: AppConstants.goldColor.withValues(alpha: 0.3)),
            const SizedBox(height: 16),
            Text("No Soulful Ink Yet", style: GoogleFonts.playfairDisplay(fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 8),
            Text("Be the first to share your thoughts in this category.", textAlign: TextAlign.center, style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
          ],
        ),
      ),
    );
  }

  Widget _buildSlowLoadState() {
    final col = AppColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.hourglass_empty_rounded, size: 48, color: AppConstants.goldColor.withValues(alpha: 0.3)),
            const SizedBox(height: 24),
            Text("Taking longer than usual...", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 12),
            Text("We're having trouble reaching the inkwell. This usually happens during high traffic or low signal.", textAlign: TextAlign.center, style: GoogleFonts.dmSans(fontSize: 14, color: col.muted)),
            const SizedBox(height: 32),
            ElevatedButton.icon(
              onPressed: _retryFeed,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text("Retry Connection"),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.inkColor,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _retryFeed() {
    setState(() {
      _feedSlowLoad = false;
      _feedSlowTimer?.cancel();
      _startSlowLoadTimer();
      _feedStreamCache.clear();
      _loadedSocialIds.clear();
      _confirmedSocialIds.clear();
    });
  }

  // Task 46 — awaits the server toggle and snaps the optimistic UI back if
  // the like could not be saved (prevents "heart filled but count never added").
  Future<void> _optimisticToggleLike(PostModel post, bool isCurrentlyLiked) async {
    final effective = _localPostUpdates[post.id] ?? post;
    final delta = isCurrentlyLiked ? -1 : 1;
    setState(() {
      _localLiked[post.id] = !isCurrentlyLiked;
      _localPostUpdates[post.id] = effective.copyWith(
        likesCount: (effective.likesCount + delta).clamp(0, 9999999),
      );
    });
    if (!isCurrentlyLiked) SoundUtil.playLikeSound();
    final ok = await _supabaseService.toggleLike(post.id, originalPostId: post.originalPostId);
    if (!ok && mounted) {
      setState(() {
        _localLiked[post.id] = isCurrentlyLiked;
        _localPostUpdates[post.id] = effective;
      });
    }
    // Post of the Day — keep "likes today" honest: when the featured post
    // itself is liked/unliked, refetch the server's featured-window count.
    final featuredId = _postOfTheDay?.id;
    if (ok && featuredId != null &&
        (post.id == featuredId || post.originalPostId == featuredId)) {
      _loadEconomyExtras();
    }
  }

  // Task 46 — snaps the optimistic repost UI back if the server toggle failed.
  Future<void> _optimisticToggleRepost(PostModel post, bool isCurrentlyReposted) async {
    final effective = _localPostUpdates[post.id] ?? post;
    final delta = isCurrentlyReposted ? -1 : 1;
    setState(() {
      _localReposted[post.id] = !isCurrentlyReposted;
      _localPostUpdates[post.id] = effective.copyWith(
        repostsCount: (effective.repostsCount + delta).clamp(0, 9999999),
      );
    });
    HapticFeedback.lightImpact();
    final ok = await _supabaseService.toggleRepost(post);
    if (!ok && mounted) {
      setState(() {
        _localReposted[post.id] = isCurrentlyReposted;
        _localPostUpdates[post.id] = effective;
      });
    }
  }

  void _optimisticToggleSave(PostModel post, bool isCurrentlySaved) {
    setState(() => _localSaved[post.id] = !isCurrentlySaved);
    HapticFeedback.selectionClick();
    final targetId = post.originalPostId ?? post.id;
    _supabaseService.toggleSavePost(targetId);
  }

  void _showPostOptions(PostModel post) {
    PostOptionsSheet.show(
      context: context,
      post: post,
      onHide: () => setState(() => _hiddenPostIds.add(post.id)),
      onDeleted: (id) => setState(() {
        _hiddenPostIds.add(id);
        _localNewPosts.removeWhere((p) => p.id == id);
      }),
      onBlocked: (uid) {
        if (!mounted) return;
        setState(() {
          _hiddenPostIds.addAll(
            _localNewPosts.where((p) => p.authorUid == uid).map((p) => p.id),
          );
        });
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — one translation option tile: loads the translation on tap
// and renders it under the option header. Original text is never replaced.
// ═══════════════════════════════════════════════════════════════════════════

class _TranslateOptionTile extends StatefulWidget {
  final String label;
  final String text;
  final String target;
  const _TranslateOptionTile({
    required this.label,
    required this.text,
    required this.target,
  });

  @override
  State<_TranslateOptionTile> createState() => _TranslateOptionTileState();
}

class _TranslateOptionTileState extends State<_TranslateOptionTile> {
  String? _translated;
  bool _loading = false;
  String? _error;

  Future<void> _load() async {
    if (_translated != null || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final out = await TranslationService.translate(widget.text, widget.target);
      if (!mounted) return;
      setState(() {
        _translated = out;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Translation unavailable right now — check your internet';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(16)),
          onTap: _load,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              const Icon(Icons.translate_rounded,
                  size: 16, color: Color(0xFF6A0DAD)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(widget.label,
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
              ),
              if (_loading)
                const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
              else
                Icon(
                  _translated == null
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.check_circle_rounded,
                  size: 18,
                  color: _translated == null
                      ? col.muted
                      : Colors.green,
                ),
            ]),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Text(_error!,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: Colors.redAccent)),
          ),
        if (_translated != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            decoration: BoxDecoration(
              color: col.inputFill,
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(15)),
            ),
            child: Text(_translated!,
                style: GoogleFonts.dmSans(
                    fontSize: 14, height: 1.7, color: col.text)),
          ),
      ]),
    );
  }
}
