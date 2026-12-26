// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart'; // Shabdika Gold — expiry date formatting
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../utils/theme_controller.dart'; // Revision 6 — System / Light / Dark switcher
import '../services/supabase_service.dart';
import '../models/user_model.dart';
import '../models/post_model.dart';
import '../utils/image_util.dart';
import '../widgets/age_content_gate.dart'; // Task 54: age-restricted blur gates
import '../screens/post_detail_screen.dart';
import '../screens/profile/user_list_screen.dart';
import '../widgets/skeleton_loading.dart';
import '../widgets/badge_icon.dart';
import '../widgets/founding_member_badge.dart'; // Shabdika 3.0 — founding member badge
import '../utils/format_util.dart';
import '../screens/profile/edit_profile_screen.dart';
import '../screens/profile/blue_tick_manage_screen.dart'; // rev 22 — Blue Tick management page
import '../screens/profile/insights_screen.dart';
import '../screens/rewards/rewards_dashboard_screen.dart';
import '../screens/support/support_screen.dart'; // Shabdika 3.0 — profile header Support entry
import '../widgets/writing_stats_widget.dart';
import '../services/chat_service.dart';
import '../screens/chat/dm_chat_screen.dart';
import '../screens/reels/reels_viewer_screen.dart'; // Shabdika 2.0: reels
import '../services/coin_service.dart'; // Shabdika 3.0 — economy
import '../services/gold_service.dart'; // Shabdika Gold — premium status
import '../screens/gifting/gold_screen.dart'; // Shabdika Gold — premium screen
import '../screens/gifting/wallet_screen.dart'; // Shabdika 3.0 — wallet & earnings
import '../widgets/golden_badge.dart'; // Shabdika Gold — golden tick
import '../widgets/birthday_balloons_overlay.dart'; // Shabdika 3.0 — birthday
import '../services/stories_service.dart';
import '../screens/stories/story_viewer_screen.dart';
import '../services/live_service.dart'; // Shabdika 3.0 — profile Podcast tab
import '../models/live_session_models.dart'; // Shabdika 3.0 — Podcast tab
import '../screens/live/live_recording_viewer_screen.dart'; // Podcast tab player
import 'profile/profile_photo_viewer.dart';
import 'create/pinned_posts_manager_sheet.dart'; // Task 58: pinned posts

class ProfileScreen extends StatefulWidget {
  final String? uid;
  final String? username;
  const ProfileScreen({super.key, this.uid, this.username});

  // Increment to force a fresh stream subscribe — fired when user taps the profile tab.
  static final ValueNotifier<int> profileRefreshNotifier = ValueNotifier(0);

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> with SingleTickerProviderStateMixin {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final ImagePicker _picker = ImagePicker();
  TabController? _tabController;
  late bool _isOwner;
  String? _targetUid;
  bool _isLoadingUid = false;
  bool _userNotFound = false;
  String? _pendingImagePath; // Optimistic local preview while uploading

  // Task 61 — session-expired state. Previously the "wait for auth session"
  // branch of _initTarget retried FOREVER every 800 ms when the stored
  // session never restored after an app update → profile page stuck on a
  // spinner. Now the retry is bounded and the user gets a clean
  // "Session expired" card with Log in / Try again actions.
  bool _sessionExpired = false;

  // Shabdika 3.0 — birthday celebration flag (privacy-safe: only a boolean
  // is exposed by the RPC; the raw date of birth never leaves the database).
  bool _isBirthday = false;

  // Shabdika 3.0 — Founding Member badge (first 100 accounts ever created).
  // Cached per uid so revisiting a profile doesn't re-hit the RPC.
  final Map<String, bool> _foundingMember = {};

  // ── Shabdika Gold — membership status for the premium profile card.
  // Loaded LAZILY (first time the card builds / profile refresh) so the
  // profile build never blocks on the RPC. Owner profile only.
  Map<String, dynamic>? _goldStatus;
  bool _goldStatusRequested = false;

  // rev 21 — mode-aware Coin Wallet balance for the profile card. Demo mode
  // renders the DEMO wallet (demo_coins) so the number the user sees is the
  // one that actually moves when they buy coins in demo.
  int? _coinWalletBalance;
  bool _coinWalletRequested = false;

  // Task 61 — bounded retries for the uid resolution wait.
  int _uidRetries = 0;

  // Incremented to force the user StreamBuilder to re-subscribe (instant poll on focus).
  int _streamRefreshCount = 0;

  // Block state — set from cache once uid is known; updated via setState on block/unblock.
  bool _isBlockedByMe = false;
  bool _isBlockedByThem = false;
  bool get _isEitherBlocked => _isBlockedByMe || _isBlockedByThem;

  // Posts toggled private this session — instantly hidden from the public grid.
  final Set<String> _localPrivatizedIds = {};

  // Multi-select deletion state
  final Set<String> _selectedPostIds = {};
  bool _isSelectionMode = false;
  // Posts removed this session — filtered out instantly without waiting for next poll.
  final Set<String> _localDeletedPostIds = {};
  // Optimistic post count offset (decremented as posts are deleted).
  int _localPostCountOffset = 0;

  // ── Story ring state — the target user's active 24 h story group, if any.
  StoryGroupModel? _targetStoryGroup;

  // ── Shabdika 2.0: profile grid infinite scroll state (per grid key) ─────
  final Map<String, List<PostModel>> _gridExtraPosts = {};

  // Task 58 — pinned posts strip (Instagram-style, max 3)
  List<PostModel> _pinnedPosts = [];
  String? _pinnedLoadedFor;
  final Map<String, bool> _gridLoadingMore = {};
  final Map<String, bool> _gridHasMore = {};
  final Map<String, int> _gridNextOffset = {};
  // Task 42: 24 (8 grid rows) — with server-side filtered pages the first
  // paint is fuller and infinite scroll continues to the very last post.
  static const int _gridPageSize = 24;

  @override
  void initState() {
    super.initState();
    _initTarget();
    AuthService.instance.profileNotifier.addListener(_onAuthProfileChanged);
    SupabaseService.postDeletedNotifier.addListener(_onPostDeleted);
    SupabaseService.newPostNotifier.addListener(_onNewPost);
    ProfileScreen.profileRefreshNotifier.addListener(_onProfileRefresh);
    // rev 23 — the Podcast tab must react the MOMENT a recording is saved
    // (in-app pipeline, YouTube live finished) or deleted from another
    // screen; the stale cached future only updated after an app restart.
    LiveService.recordingsChanged.addListener(_onRecordingsChanged);
    SupabaseService.postMadePrivateNotifier.addListener(_onPostMadePrivate);
    // Task 66 — pin/unpin from ANY screen reloads the pinned list immediately,
    // so the freshly pinned post jumps to the top of the grid right away.
    SupabaseService.pinnedChangedNotifier.addListener(_onPinnedChanged);
    // Immediate check: handles case where profileNotifier fired before this
    // widget was mounted (e.g. profile was loaded in main() before runApp).
    WidgetsBinding.instance.addPostFrameCallback((_) => _onAuthProfileChanged());
  }

  void _onAuthProfileChanged() {
    if (widget.uid == null && widget.username == null) {
      if ((_targetUid == null || _targetUid!.isEmpty) && AuthService.instance.currentUid != null) {
        if (mounted) _initTarget();
      }
    }
  }

  void _onProfileRefresh() {
    if (mounted) setState(() => _streamRefreshCount++);
    // Pull-to-refresh also re-checks the story ring state.
    _loadTargetStory();
    // Shabdika Gold — pull-to-refresh re-checks the membership card too.
    _ensureGoldStatus(force: true);
    _refreshPodcastGrid();
  }

  /// rev 23 — re-fetch the Profile → Podcast grid the moment a recording is
  /// saved anywhere in the app ([LiveService.recordingsChanged]) or deleted
  /// from another screen, so a saved podcast appears WITHOUT an app restart.
  void _onRecordingsChanged() => _refreshPodcastGrid();

  void _refreshPodcastGrid() {
    final u = _targetUid;
    if (!mounted || u == null || u.isEmpty) return;
    setState(() =>
        _podcastFuture = LiveService.instance.hostSavedRecordings(u));
  }

  void _onPostMadePrivate() {
    final postId = SupabaseService.postMadePrivateNotifier.value;
    if (postId == null || !mounted) return;
    setState(() => _localPrivatizedIds.add(postId));
  }

  void _onPinnedChanged() {
    if (!mounted) return;
    _reloadPinned();
    // Also nudge the tab so pinned-first order recomputes in the same frame.
    setState(() {});
  }

  void _onPostDeleted() {
    final postId = SupabaseService.postDeletedNotifier.value;
    if (postId != null && mounted) {
      setState(() {
        _localDeletedPostIds.add(postId);
        _selectedPostIds.remove(postId);
        if (_selectedPostIds.isEmpty) _isSelectionMode = false;
      });
    }
  }

  void _onNewPost() {
    final post = SupabaseService.newPostNotifier.value;
    if (post == null || !mounted) return;
    // Increment count instantly when the current user publishes a new original public post.
    if (post.authorUid == _targetUid &&
        post.status == 'published' &&
        post.isPublic &&
        post.originalPostId == null) {
      setState(() => _localPostCountOffset += 1);
    }
  }

    Future<void> _initTarget() async {
    final currentUid = AuthService.instance.currentUid;
    if (widget.uid != null) {
      _targetUid = widget.uid;
      _isBlockedByMe = SupabaseService.instance.isBlockedByMe(_targetUid!);
      _isBlockedByThem = SupabaseService.instance.isBlockedByThem(_targetUid!);
      _setupTabs(currentUid);
      // Refresh counters on UID-based opens too (tag taps, comments, search).
      // Username-based opens already synced below — this closes the gap where
      // a stale capped count from an old build stayed on screen.
      _supabaseService.syncUserCounts(_targetUid!).then((_) {
        if (mounted) setState(() => _streamRefreshCount++);
      });
    } else if (widget.username != null) {
      setState(() {
        _isLoadingUid = true;
        _userNotFound = false;
      });
      final resolvedUid = await _supabaseService.getUidByUsername(widget.username!);
      if (mounted) {
        setState(() {
          if (resolvedUid != null) {
            _targetUid = resolvedUid;
            _isBlockedByMe = SupabaseService.instance.isBlockedByMe(_targetUid!);
            _isBlockedByThem = SupabaseService.instance.isBlockedByThem(_targetUid!);
            _setupTabs(currentUid);
            _supabaseService.syncUserCounts(_targetUid!).then((_) {
              if (mounted) setState(() => _streamRefreshCount++);
            });
          } else {
            _userNotFound = true;
          }
          _isLoadingUid = false;
        });
      }
    } else {
      // My own profile
      if (currentUid == null) {
        // Auth session still initializing — retry a BOUNDED number of times.
        // (Task 61: previously this looped forever → infinite spinner after
        // an app update restored no session. Now: ~10 s of grace, then a
        // clean "Session expired" card instead of a stuck loader.)
        if (_uidRetries < 12) {
          _uidRetries++;
          if (mounted) setState(() => _isLoadingUid = true);
          Future.delayed(const Duration(milliseconds: 800), () {
            if (mounted && (_targetUid == null || _targetUid!.isEmpty)) _initTarget();
          });
        } else {
          if (mounted) {
            setState(() {
              _sessionExpired = true;
              _isLoadingUid = false;
            });
          }
        }
        return;
      }

      setState(() {
        _targetUid = currentUid;
        _isLoadingUid = false;
        _userNotFound = false;
        _sessionExpired = false;
      });
      
      _setupTabs(currentUid);
      _checkBirthday(); // Shabdika 3.0 — balloons + pill when it's their day
      if (_targetUid != null && _targetUid!.isNotEmpty) {
        _supabaseService.syncUserCounts(_targetUid!).then((_) {
          if (mounted) setState(() => _streamRefreshCount++);
        });
      }
    }
  }


  void _setupTabs(String? currentUid) {
    if (_targetUid == null) return;
    _isOwner = _targetUid == currentUid;
    // Task 63 — separate Posts / Reels tabs (Instagram-style): everyone gets
    // Podcast + Posts + Reels + Reposts; owners keep Private / Drafts / Saved.
    _tabController = TabController(length: _isOwner ? 7 : 4, vsync: this);
    _tabController!.addListener(() {
      if (_isSelectionMode && _tabController!.indexIsChanging && mounted) {
        setState(() { _isSelectionMode = false; _selectedPostIds.clear(); });
      }
    });
    _loadTargetStory();
    // Shabdika 2.0 — prefetch followers/following lists so tapping those
    // stats opens the list INSTANTLY (no cold two-query wait).
    SupabaseService.instance.warmFollowLists(_targetUid!);
    // Shabdika 3.0 — Founding Member badge (runs for own AND other profiles).
    _loadFoundingMember();
  }

  /// Shabdika 3.0 — asks the server whether this profile is one of the first
  /// 100 accounts ever created (RPC is_founding_member) and shows the badge.
  Future<void> _loadFoundingMember() async {
    final uid = _targetUid;
    if (uid == null || uid.isEmpty || _foundingMember.containsKey(uid)) return;
    try {
      final res = await Supabase.instance.client
          .rpc('is_founding_member', params: {'p_uid': uid});
      if (!mounted) return;
      setState(() => _foundingMember[uid] = res == true);
    } catch (_) {
      // Absent RPC / network hiccup — silently skip, the badge is decorative.
    }
  }

  /// Loads (or refreshes) the target user's active story group for the
  /// Instagram-style ring around the profile photo. Served from the stories
  /// service's 30 s TTL cache — no extra RPC when the tray already fetched.
  Future<void> _loadTargetStory() async {
    final uid = _targetUid;
    if (uid == null || uid.isEmpty) return;
    final group = await StoriesService.instance.fetchStoryGroupFor(uid);
    if (mounted && _targetUid == uid) {
      setState(() => _targetStoryGroup = group);
    }
  }

  /// Shabdika 3.0 — detects whether the profile being viewed is celebrating a
  /// birthday today via the privacy-safe `is_user_birthday_today` RPC (the
  /// raw date of birth never leaves the database). Powers the balloons and
  /// the Happy Birthday pill in the profile header.
  Future<void> _checkBirthday() async {
    final uid = _targetUid;
    if (uid == null || uid.isEmpty) return;
    try {
      final res = await Supabase.instance.client
          .rpc('is_user_birthday_today', params: {'p_uid': uid});
      if (mounted) setState(() => _isBirthday = res == true);
    } catch (_) {
      // RPC missing/unreachable — celebration silently skipped.
    }
  }

  /// Instagram behaviour: tapping the avatar with an active story opens the
  /// story viewer; tapping it without one opens the full-screen photo view.
  void _onAvatarTap(UserModel user) {
    final group = _targetStoryGroup;
    if (group != null && group.stories.isNotEmpty) {
      _openTargetStory(group);
    } else {
      _openProfilePhotoViewer(user);
    }
  }

  Future<void> _openTargetStory(StoryGroupModel group) async {
    try {
      final groups = await StoriesService.instance.fetchStoryFeed();
      if (!mounted) return;
      var index = groups.indexWhere((g) => g.authorUid == group.authorUid);
      if (index < 0) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => StoryViewerScreen(groups: groups, initialGroupIndex: index),
        ),
      );
    } catch (_) {
      return;
    }
    // Viewed flags changed → refresh the ring colour.
    if (mounted) _loadTargetStory();
  }

  void _openProfilePhotoViewer(UserModel user) {
    ProfilePhotoViewer.open(
      context,
      uid: user.uid,
      name: user.name,
      username: user.formattedUsername,
      imageUrl: _pendingImagePath ?? user.profileImageUrl,
      isOwner: _isOwner,
      onChangePhoto: _isOwner ? _showImageOptions : null,
    );
  }

  /// Task 41 — long-press on the DP gives an EXPLICIT choice between the
  /// story and the full-screen photo, even when a story is active.
  void _onAvatarLongPress(UserModel user) {
    final group = _targetStoryGroup;
    final hasStory = group != null && group.stories.isNotEmpty;
    final col = AppColors.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 10),
            if (hasStory)
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: AppConstants.goldColor.withValues(alpha: 0.12),
                      shape: BoxShape.circle),
                  child: const Icon(Icons.auto_stories_rounded,
                      color: AppConstants.goldColor, size: 20),
                ),
                title: Text('View Story',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, fontSize: 15)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _openTargetStory(group);
                },
              ),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                    color: AppConstants.inkColor.withValues(alpha: 0.08),
                    shape: BoxShape.circle),
                child: const Icon(Icons.photo_camera_outlined,
                    color: AppConstants.inkColor, size: 20),
              ),
              title: Text('View Profile Pic',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold, fontSize: 15)),
              onTap: () {
                Navigator.pop(sheetCtx);
                _openProfilePhotoViewer(user);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    AuthService.instance.profileNotifier.removeListener(_onAuthProfileChanged);
    SupabaseService.postDeletedNotifier.removeListener(_onPostDeleted);
    SupabaseService.newPostNotifier.removeListener(_onNewPost);
    ProfileScreen.profileRefreshNotifier.removeListener(_onProfileRefresh);
    LiveService.recordingsChanged.removeListener(_onRecordingsChanged);
    SupabaseService.postMadePrivateNotifier.removeListener(_onPostMadePrivate);
    SupabaseService.pinnedChangedNotifier.removeListener(_onPinnedChanged);
    _tabController?.dispose();
    super.dispose();
  }

  // ── Task 66 — premium, fully-scrollable settings sheet ────────────────────
  // The old sheet was a fixed-height Column: on most phones the bottom tiles
  // (Delete Account / Logout) rendered BELOW the visible area and couldn't be
  // reached — which also made "Logout" look broken. Now: scrollable body,
  // grouped sections, guaranteed-navigation logout.
  void _showSettings() {
    final outerCtx = context;
    final profile = AuthService.instance.currentProfile;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetCtx) {
        final col = AppColors.of(sheetCtx);
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            bool isPrivate = AuthService.instance.currentProfile?.isPrivate ?? false;

            Future<void> handlePrivacyToggle() async {
              final newValue = !isPrivate;
              final confirmed = await showDialog<bool>(
                context: outerCtx,
                builder: (dlgCtx) => AlertDialog(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  title: Row(
                    children: [
                      Icon(
                        newValue ? Icons.lock_rounded : Icons.public_rounded,
                        color: newValue ? AppConstants.inkColor : AppConstants.goldColor,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        newValue ? "Make Profile Private?" : "Make Profile Public?",
                        style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 17),
                      ),
                    ],
                  ),
                  content: Text(
                    newValue
                        ? "Only your approved followers will be able to see your posts. New follow requests will need your approval."
                        : "Anyone on शब्दिका will be able to see your posts in the feed and on your profile.",
                    style: GoogleFonts.dmSans(fontSize: 14, height: 1.5),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dlgCtx, false),
                      child: Text("Cancel", style: GoogleFonts.dmSans(color: AppConstants.mutedColor, fontWeight: FontWeight.w600)),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: newValue ? AppConstants.inkColor : AppConstants.goldColor,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: () => Navigator.pop(dlgCtx, true),
                      child: Text(
                        newValue ? "Make Private" : "Make Public",
                        style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              );

              if (confirmed == true) {
                await SupabaseService.instance.updateProfilePrivacy(newValue);
                await AuthService.instance.loadProfile();
                setSheetState(() {});
              }
            }

            Widget sectionLabel(String text) => Padding(
                  padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
                  child: Text(
                    text,
                    style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.6,
                      color: col.muted,
                    ),
                  ),
                );

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetCtx).size.height * 0.88,
              ),
              decoration: BoxDecoration(
                color: col.surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2)),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // ── Identity header ───────────────────────────────────
                      Row(
                        children: [
                          UserAvatar(
                            name: profile?.name ?? 'Writer',
                            imageUrl: profile?.profileImageUrl,
                            radius: 22,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  profile?.name ?? 'Writer',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text),
                                ),
                                if ((profile?.username ?? '').isNotEmpty)
                                  Text(
                                    // Revision 6 — guard against handles saved
                                    // with a leading '@' (rendered '@@name').
                                    profile!.username.startsWith('@')
                                        ? profile.username
                                        : '@${profile.username}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.dmSans(fontSize: 12.5, color: AppConstants.goldColor, fontWeight: FontWeight.w600),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      sectionLabel("ACCOUNT"),
                      _buildSettingsOption(
                        icon: Icons.person_outline_rounded,
                        label: "Edit Profile",
                        subtitle: "Name, bio, photo and links",
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          Navigator.push(outerCtx, MaterialPageRoute(builder: (_) => const EditProfileScreen()));
                        },
                      ),
                      const SizedBox(height: 10),
                      // ── Task 63 — manage pinned posts (the pinned tiles now
                      // live inside the grid, so management moved into Settings) ──
                      _buildSettingsOption(
                        icon: Icons.push_pin_rounded,
                        label: "Manage Pinned Posts",
                        subtitle: "Arrange or unpin your top 3",
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          showModalBottomSheet(
                            context: outerCtx,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => PinnedPostsManagerSheet(
                              posts: List<PostModel>.from(_pinnedPosts),
                              onChanged: _reloadPinned,
                            ),
                          ).then((_) => _reloadPinned());
                        },
                      ),
                      const SizedBox(height: 10),
                      _buildSettingsOption(
                        icon: Icons.lock_outline_rounded,
                        label: "Change Password",
                        subtitle: "Update your login password",
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _changePassword();
                        },
                      ),
                      const SizedBox(height: 10),
                      // rev 22 — Blue Tick management page: apply, track the
                      // review, see expiry / days left / progress. Admins see
                      // the "already an admin" note instead.
                      _buildSettingsOption(
                        icon: Icons.verified_outlined,
                        label: "Blue Tick",
                        subtitle: "Verification status & application",
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          Navigator.push(
                            outerCtx,
                            MaterialPageRoute(
                                builder: (_) => const BlueTickManageScreen()),
                          );
                        },
                      ),
                      sectionLabel("PRIVACY"),
                      // ── Privacy toggle ────────────────────────────────────
                      GestureDetector(
                        onTap: handlePrivacyToggle,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                            color: col.ink.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: col.ink.withValues(alpha: 0.18)),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 40, height: 40,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: col.ink.withValues(alpha: 0.12),
                                ),
                                child: Icon(
                                  isPrivate ? Icons.lock_rounded : Icons.public_rounded,
                                  color: col.ink,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      isPrivate ? "Private Account" : "Public Account",
                                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text),
                                    ),
                                    Text(
                                      isPrivate
                                          ? "Only followers can see your posts"
                                          : "Anyone can see your posts",
                                      style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                                    ),
                                  ],
                                ),
                              ),
                              Switch(
                                value: isPrivate,
                                onChanged: (_) => handlePrivacyToggle(),
                                activeColor: col.ink,
                                activeTrackColor: col.ink.withValues(alpha: 0.4),
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _buildSettingsOption(
                        icon: Icons.shield_outlined,
                        label: "Privacy & Security",
                        subtitle: "Calls, blocked accounts and more",
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _showPrivacySecuritySheet();
                        },
                      ),
                      sectionLabel("APPEARANCE"),
                      // Revision 6 — System / Light / Dark theme switcher.
                      // Default: System (follows the OS). Persisted on the
                      // device via ThemeController.
                      _buildThemeSwitcher(col, setSheetState),
                      const SizedBox(height: 4),
                      sectionLabel("SESSION"),
                      // ── Task 66 — Logout now ALWAYS works: robust sign-out
                      // (survives a network hiccup), clears the isLoggedIn
                      // flag, and navigates via the ROOT navigator.
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppConstants.roseColor.withOpacity(0.10),
                            foregroundColor: AppConstants.roseColor,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: BorderSide(color: AppConstants.roseColor.withOpacity(0.35)),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          icon: const Icon(Icons.logout_rounded, size: 20),
                          label: Text(
                            "Logout",
                            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          onPressed: () {
                            Navigator.pop(sheetCtx);
                            _confirmLogout();
                          },
                        ),
                      ),
                      sectionLabel("DANGER ZONE"),
                      _buildSettingsOption(
                        icon: Icons.pause_circle_outline_rounded,
                        label: "Deactivate Account",
                        subtitle: "Temporarily hide your account",
                        color: Colors.orange,
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _confirmDeactivate();
                        },
                      ),
                      const SizedBox(height: 10),
                      _buildSettingsOption(
                        icon: Icons.delete_forever_rounded,
                        label: "Delete Account Permanently",
                        subtitle: "This cannot be undone",
                        color: Colors.red,
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _confirmDeleteAccount();
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Task 38 — Privacy & Security sheet. Currently hosts the per-user
  /// Voice Calls switch (users.calls_enabled, server-enforced in
  /// start_voice_call). Default: calls ON.
  void _showPrivacySecuritySheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          // Source of truth = live profile; optimistic flip while persisting.
          bool callsOn = AuthService.instance.currentProfile?.callsEnabled ?? true;
          bool busy = false;

          Future<void> handleCallsToggle() async {
            if (busy) return;
            final newValue = !callsOn;
            setSheetState(() { callsOn = newValue; busy = true; });
            try {
              await SupabaseService.instance.updateCallsEnabled(newValue);
              if (sheetCtx.mounted) setSheetState(() => busy = false);
            } catch (_) {
              // Revert on failure.
              if (sheetCtx.mounted) setSheetState(() { callsOn = !newValue; busy = false; });
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text("Couldn't update the calls setting. Please try again.", style: GoogleFonts.dmSans()),
                    backgroundColor: Colors.redAccent,
                  ),
                );
              }
            }
          }

          return Container(
            decoration: BoxDecoration(
              color: AppColors.of(sheetCtx).surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            ),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.of(sheetCtx).border, borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 20),
                Text("Privacy & Security", style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(sheetCtx).text)),
                const SizedBox(height: 4),
                Text("Control who can reach you on \u0936\u092c\u094d\u0926\u093f\u0915\u093e", style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.of(sheetCtx).muted)),
                const SizedBox(height: 20),
                // ── Section: CALLS ─────────────────────────────────────
                Text("CALLS", style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.2, color: AppConstants.goldColor)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppConstants.inkColor.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppConstants.inkColor.withOpacity(0.12)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40, height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (callsOn ? AppConstants.inkColor : AppConstants.mutedColor).withOpacity(0.1),
                        ),
                        child: Icon(
                          callsOn ? Icons.phone_in_talk_rounded : Icons.phone_disabled_rounded,
                          color: callsOn ? AppConstants.inkColor : AppConstants.mutedColor,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "Voice Calls",
                              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: AppColors.of(sheetCtx).text),
                            ),
                            Text(
                              callsOn
                                  ? "Other writers can call you"
                                  : "Nobody can call you \u2014 they'll see that calls are off",
                              style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(sheetCtx).muted),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: callsOn,
                        onChanged: (_) => handleCallsToggle(),
                        activeColor: AppConstants.inkColor,
                        activeTrackColor: AppConstants.inkColor.withOpacity(0.4),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  "When calls are off, nobody can start a call with you \u2014 they'll see \u201cThis user has turned off calls\u201d instead. Your other activity is not affected.",
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: AppColors.of(sheetCtx).muted, height: 1.5),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ── Revision 6 — Appearance: System / Light / Dark switcher ──────────────
  // Premium segmented pill. Selected segment wears the ink color; the whole
  // control is theme-aware (AppColors) so it looks right in all three modes.
  Widget _buildThemeSwitcher(AppColors col, StateSetter setSheetState) {
    final current = ThemeController.instance.mode;
    final options = <(ThemeMode, IconData, String)>[
      (ThemeMode.system, Icons.brightness_auto_rounded, 'System'),
      (ThemeMode.light, Icons.light_mode_rounded, 'Light'),
      (ThemeMode.dark, Icons.dark_mode_rounded, 'Dark'),
    ];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: col.inputFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Row(
        children: options.map((option) {
          final (mode, icon, label) = option;
          final selected = current == mode;
          return Expanded(
            child: GestureDetector(
              onTap: () async {
                await ThemeController.instance.setMode(mode);
                setSheetState(() {});
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 11),
                decoration: BoxDecoration(
                  // In dark mode col.ink is a lighter purple that reads badly
                  // under white text — use the deep brand ink for the filled
                  // pill there; in light mode col.ink IS that deep purple.
                  color: selected
                      ? (Theme.of(context).brightness == Brightness.dark
                          ? AppConstants.inkColor
                          : col.ink)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: selected
                      ? [BoxShadow(color: col.ink.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 2))]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: 16,
                      color: selected ? Colors.white : col.muted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                        color: selected ? Colors.white : col.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSettingsOption({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color? color,
    String? subtitle,
  }) {
    final c = color ?? AppConstants.goldColor;
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.withOpacity(0.05),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.withOpacity(0.15)),
        ),
        child: Row(
          children: [
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(shape: BoxShape.circle, color: c.withOpacity(0.1)),
              child: Icon(icon, color: c, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: color ?? col.text)),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
                      ),
                    ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: col.muted),
          ],
        ),
      ),
    );
  }

  void _confirmLogout() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Logout?", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: Text("Are you sure you want to logout from शब्दिका?", style: GoogleFonts.dmSans()),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: GoogleFonts.dmSans(color: AppConstants.mutedColor))),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              // Task 66 — logout must NEVER get stuck: sign-out errors (e.g.
              // a flaky network) are swallowed and the navigation happens
              // regardless, exactly like the side-menu logout.
              try {
                await AuthService.instance.signOut();
              } catch (_) {}
              try {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('isLoggedIn', false);
              } catch (_) {}
              if (!mounted) return;
              Navigator.of(context, rootNavigator: true)
                  .pushNamedAndRemoveUntil('/auth', (route) => false);
            },
            style: ElevatedButton.styleFrom(backgroundColor: AppConstants.inkColor, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: Text("Logout", style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _changePassword() {
    final currentPassCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    final confirmPassCtrl = TextEditingController();
    bool isLoading = false;
    bool showCurrent = false;
    bool showNew = false;
    bool showConfirm = false;
    String? errorMsg;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.of(context).surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            ),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.of(context).border, borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 20),
                Text("Change Password", style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(context).text)),
                const SizedBox(height: 20),
                if (errorMsg != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.red.shade200)),
                    child: Row(children: [
                      Icon(Icons.error_outline, color: Colors.red.shade700, size: 18),
                      const SizedBox(width: 8),
                      Expanded(child: Text(errorMsg!, style: GoogleFonts.dmSans(color: Colors.red.shade700, fontSize: 13))),
                    ]),
                  ),
                TextField(
                  controller: currentPassCtrl,
                  obscureText: !showCurrent,
                  decoration: InputDecoration(
                    labelText: "Current Password",
                    labelStyle: GoogleFonts.dmSans(fontSize: 13),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(showCurrent ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                      onPressed: () => setSheet(() => showCurrent = !showCurrent),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newPassCtrl,
                  obscureText: !showNew,
                  decoration: InputDecoration(
                    labelText: "New Password",
                    labelStyle: GoogleFonts.dmSans(fontSize: 13),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    prefixIcon: const Icon(Icons.lock_reset_outlined),
                    suffixIcon: IconButton(
                      icon: Icon(showNew ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                      onPressed: () => setSheet(() => showNew = !showNew),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmPassCtrl,
                  obscureText: !showConfirm,
                  decoration: InputDecoration(
                    labelText: "Confirm New Password",
                    labelStyle: GoogleFonts.dmSans(fontSize: 13),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    prefixIcon: const Icon(Icons.check_circle_outline),
                    suffixIcon: IconButton(
                      icon: Icon(showConfirm ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                      onPressed: () => setSheet(() => showConfirm = !showConfirm),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: isLoading ? null : () async {
                      final current = currentPassCtrl.text.trim();
                      final newPass = newPassCtrl.text.trim();
                      final confirm = confirmPassCtrl.text.trim();
                      if (current.isEmpty || newPass.isEmpty || confirm.isEmpty) {
                        setSheet(() => errorMsg = "Please fill in all fields.");
                        return;
                      }
                      if (newPass.length < 6) {
                        setSheet(() => errorMsg = "New password must be at least 6 characters.");
                        return;
                      }
                      if (newPass != confirm) {
                        setSheet(() => errorMsg = "Passwords do not match. Please try again.");
                        return;
                      }
                      setSheet(() { isLoading = true; errorMsg = null; });
                      try {
                        await AuthService.instance.updatePassword(currentPassword: current, newPassword: newPass);
                        if (!mounted) return;
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text("Password updated successfully!", style: GoogleFonts.dmSans()),
                          backgroundColor: Colors.green,
                          behavior: SnackBarBehavior.floating,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ));
                      } on AuthException catch (e) {
                        final msgLower = e.message.toLowerCase();
                        final String msg;
                        if (msgLower.contains('invalid') || msgLower.contains('wrong') || msgLower.contains('incorrect')) {
                          msg = "The current password you entered is incorrect.";
                        } else if (msgLower.contains('weak') || msgLower.contains('short')) {
                          msg = "New password is too weak. Use at least 6 characters.";
                        } else if (msgLower.contains('too many') || msgLower.contains('rate')) {
                          msg = "Too many attempts. Please try again later.";
                        } else {
                          msg = e.message;
                        }
                        setSheet(() { isLoading = false; errorMsg = msg; });
                      } catch (e) {
                        setSheet(() { isLoading = false; errorMsg = "An unexpected error occurred. Please try again."; });
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: isLoading
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : Text("Update Password", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 15)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _confirmDeactivate() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Deactivate Account?", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: Text("Your account will be hidden. You can reactivate it by logging in again.", style: GoogleFonts.dmSans(height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: GoogleFonts.dmSans(color: AppConstants.mutedColor))),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _supabaseService.deactivateAccount();
              if (mounted) Navigator.pushReplacementNamed(context, '/auth');
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: Text("Deactivate", style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteAccount() {
    final passwordController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Delete Account?", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: Colors.red)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("This is PERMANENT and cannot be undone. All your posts, reposts, and data will be deleted.", style: GoogleFonts.dmSans(height: 1.5)),
            const SizedBox(height: 16),
            TextField(
              controller: passwordController,
              obscureText: true,
              decoration: InputDecoration(
                labelText: "Enter your password to confirm",
                labelStyle: GoogleFonts.dmSans(fontSize: 13),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Cancel", style: GoogleFonts.dmSans(color: AppConstants.mutedColor))),
          ElevatedButton(
            onPressed: () async {
              final password = passwordController.text.trim();
              if (password.isEmpty) return;
              Navigator.pop(ctx);
              try {
                await _supabaseService.deleteAccount(password);
                if (mounted) Navigator.pushReplacementNamed(context, '/auth');
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text("Failed: ${e.toString()}", style: GoogleFonts.dmSans()), backgroundColor: Colors.red),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: Text("Delete Forever", style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _pickImage() async {
    final XFile? file = await _picker.pickImage(source: ImageSource.gallery, maxWidth: 512, maxHeight: 512);
    if (file == null) return;
    setState(() => _pendingImagePath = file.path);
    try {
      await SupabaseService.instance.updateProfileImage(file.path);
    } finally {
      if (mounted) setState(() => _pendingImagePath = null);
    }
  }

  Future<void> _removeImage() async => await SupabaseService.instance.updateProfileImage(null);

  void _showImageOptions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (context) => Container(
        decoration: BoxDecoration(
          color: AppColors.of(context).surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("Profile Photo", style: GoogleFonts.playfairDisplay(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 24),
            ListTile(
              onTap: () { Navigator.pop(context); _pickImage(); },
              leading: const Icon(Icons.photo_library_outlined, color: AppConstants.goldColor),
              title: Text("Choose from Gallery", style: GoogleFonts.dmSans(fontWeight: FontWeight.w600)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              tileColor: AppConstants.goldColor.withOpacity(0.05),
            ),
            const SizedBox(height: 12),
            ListTile(
              onTap: () { Navigator.pop(context); _removeImage(); },
              leading: const Icon(Icons.delete_outline, color: AppConstants.roseColor),
              title: Text("Remove Photo", style: GoogleFonts.dmSans(fontWeight: FontWeight.w600, color: AppConstants.roseColor)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              tileColor: AppConstants.roseColor.withOpacity(0.05),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoadingUid) {
      return Scaffold(
        backgroundColor: AppColors.of(context).bg,
        appBar: AppBar(
          backgroundColor: Colors.transparent, 
          elevation: 0,
          leading: IconButton(icon: Icon(Icons.arrow_back_ios_new_rounded, color: AppColors.of(context).ink), onPressed: () => Navigator.pop(context)),
        ),
        body: const Center(child: CircularProgressIndicator(color: AppConstants.goldColor)),
      );
    }

    // Task 61 — clean end-state when the stored session never restored
    // (typical after an app update). Actions: re-heal + retry, or log in.
    if (_sessionExpired) {
      return Scaffold(
        backgroundColor: AppColors.of(context).bg,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(icon: Icon(Icons.arrow_back_ios_new_rounded, color: AppColors.of(context).ink), onPressed: () => Navigator.pop(context)),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_clock_rounded, size: 64, color: AppConstants.goldColor),
                const SizedBox(height: 18),
                Text("Your session has expired",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.of(context).ink)),
                const SizedBox(height: 8),
                Text("Log in again to continue where you left off.",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 13.5, color: AppColors.of(context).muted)),
                const SizedBox(height: 26),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      // Force one token heal before giving up — covers the
                      // "refresh raced the retry loop" edge case.
                      final ok = await SupabaseService.instance.ensureFreshSession();
                      if (ok && mounted) {
                        setState(() { _uidRetries = 0; _sessionExpired = false; _isLoadingUid = true; });
                        _initTarget();
                        return;
                      }
                      await AuthService.instance.signOut();
                      if (mounted) Navigator.pushReplacementNamed(context, '/auth');
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: const Icon(Icons.login_rounded, color: Colors.white, size: 20),
                    label: Text("Log in again",
                        style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14.5)),
                  ),
                ),
                const SizedBox(height: 10),
                TextButton(
                  onPressed: () {
                    setState(() { _uidRetries = 0; _sessionExpired = false; _isLoadingUid = true; });
                    _initTarget();
                  },
                  child: Text("Try again", style: GoogleFonts.dmSans(color: AppConstants.goldColor, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_userNotFound || (_targetUid == null && widget.username != null)) {
      return Scaffold(
        backgroundColor: AppColors.of(context).bg,
        appBar: AppBar(
          backgroundColor: Colors.transparent, 
          elevation: 0,
          leading: IconButton(icon: Icon(Icons.arrow_back_ios_new_rounded, color: AppColors.of(context).ink), onPressed: () => Navigator.pop(context)),
        ),
        body: Center(
          child: Text("User not found", style: GoogleFonts.dmSans(fontSize: 16, color: AppColors.of(context).muted)),
        ),
      );
    }

    if (_targetUid == null || _targetUid!.isEmpty) {
       return Scaffold(
         backgroundColor: AppColors.of(context).bg,
         appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
         body: const SkeletonProfileHeader(),
       );
    }

    return StreamBuilder<UserModel?>(
      key: ValueKey('user_${_targetUid}_$_streamRefreshCount'),
      stream: SupabaseService.instance.getUserStream(_targetUid!),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return Scaffold(
            backgroundColor: AppColors.of(context).bg,
            appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
            body: const SkeletonProfileHeader(),
          );
        }
        final user = snapshot.data!;

        final col = AppColors.of(context);
        // Shabdika 3.0 — birthday celebration: animated balloons rise from
        // the bottom over the whole profile (pointer-transparent).
        return Scaffold(
          backgroundColor: col.bg,
          bottomSheet: (_isOwner && _isSelectionMode && _selectedPostIds.isNotEmpty)
              ? _buildSelectionBar()
              : null,
          body: _isBirthday
              ? BirthdayBalloonsOverlay(
                  child: _buildProfileBody(user, col),
                )
              : _buildProfileBody(user, col),
        );
      },
    );
  }

  Widget _buildProfileBody(UserModel user, AppColors col) {
    // Revision 7 — dark-mode clarity: header action buttons go WHITE on the
    // deep background (brand purple read badly); light mode keeps ink.
    final headerIcon = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : col.ink;
    return NestedScrollView(
            headerSliverBuilder: (ctx, _) => [
              SliverAppBar(
                backgroundColor: col.surface,
                surfaceTintColor: Colors.transparent,
                elevation: 0,
                pinned: true,
                automaticallyImplyLeading: !_isOwner,
                leading: !_isOwner
                    ? IconButton(icon: Icon(Icons.arrow_back_ios_new_rounded, color: headerIcon), onPressed: () => Navigator.pop(context))
                    : null,
                title: Text(user.name, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                actions: [
                  if (_isOwner) ...[
                    // Revision 7 — one-circle theme switcher on the profile
                    // header: sun / moon / auto. Each tap cycles
                    // System → Light → Dark → System (default = System) and
                    // persists via ThemeController, so the whole app
                    // rebuilds instantly in the chosen mode.
                    IconButton(
                      tooltip: switch (ThemeController.instance.mode) {
                        ThemeMode.system => 'Theme: System',
                        ThemeMode.light => 'Theme: Light',
                        ThemeMode.dark => 'Theme: Dark',
                      },
                      onPressed: () async {
                        final next = switch (ThemeController.instance.mode) {
                          ThemeMode.system => ThemeMode.light,
                          ThemeMode.light => ThemeMode.dark,
                          ThemeMode.dark => ThemeMode.system,
                        };
                        await ThemeController.instance.setMode(next);
                        if (mounted) setState(() {});
                      },
                      icon: Icon(
                        switch (ThemeController.instance.mode) {
                          ThemeMode.system => Icons.brightness_auto_outlined,
                          ThemeMode.light => Icons.light_mode_outlined,
                          ThemeMode.dark => Icons.dark_mode_outlined,
                        },
                        color: headerIcon,
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.headset_mic_outlined, color: headerIcon),
                      tooltip: 'Support',
                      onPressed: _openSupport,
                    ),
                  ],
                  if (_isOwner)
                    IconButton(icon: Icon(Icons.settings_outlined, color: headerIcon), onPressed: _showSettings),
                  if (!_isOwner)
                    IconButton(
                      icon: Icon(Icons.more_vert_rounded, color: headerIcon),
                      onPressed: () => _showUserOptions(user.uid, user.name),
                    ),
                  const SizedBox(width: 4),
                ],
              ),
              SliverToBoxAdapter(child: _buildProfileInfo(user)),
              SliverPersistentHeader(
                pinned: true,
                delegate: _TabBarDelegate(_buildTabBar()),
              ),
            ],
            body: (!_isOwner && _isEitherBlocked)
                ? _buildBlockedProfileBody()
                : TabBarView(
              controller: _tabController!,
              children: [
                // Task 63 — Posts tab: everything EXCEPT reels.
                (!_isOwner && user.isPrivate)
                    ? _buildPrivacyGatedGrid()
                    : _buildInstagramGrid(_targetUid!,
                        privacy: 'public',
                        excludeReels: true,
                        includeCollab: true),
                // Task 63 — Bites tab (formerly Reels): bites only.
                _buildInstagramGrid(_targetUid!,
                    privacy: 'public',
                    postType: 'reel',
                    emptyLabel: 'No Bytes yet',
                    includeCollab: true),
                // Shabdika 3.0 — Podcast tab: this host's podcast recordings
                // (third section, below Posts and Bytes).
                _buildPodcastGrid(_targetUid!),
                _buildRepostsGrid(_targetUid!),
                if (_isOwner) ...[
                  _buildInstagramGrid(_targetUid!, privacy: 'private'),
                  _buildInstagramGrid(_targetUid!, status: 'draft'),
                  _buildSavedGrid(_targetUid!),
                ],
              ],
            ),
    );
  }

  void _showUserOptions(String targetUid, String targetName) {
    final col = AppColors.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2)))),
            const SizedBox(height: 20),
            if (_isBlockedByMe)
              ListTile(
                leading: Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.orange.withOpacity(0.1), shape: BoxShape.circle), child: const Icon(Icons.person_off_outlined, color: Colors.orange)),
                title: Text("Unblock $targetName", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text)),
                subtitle: Text("Restore all interactions between you", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                onTap: () async {
                  Navigator.pop(context);
                  await SupabaseService.instance.unblockUserByMe(targetUid);
                  if (mounted) setState(() {
                    _isBlockedByMe = false;
                  });
                },
              )
            else
              ListTile(
                leading: Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.red.withOpacity(0.1), shape: BoxShape.circle), child: const Icon(Icons.person_off_outlined, color: Colors.red)),
                title: Text("Block $targetName", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.red)),
                subtitle: Text("They won't be able to see your content", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                onTap: () {
                  Navigator.pop(context);
                  _confirmBlock(targetUid, targetName);
                },
              ),
          ],
        ),
      ),
    );
  }

  void _confirmBlock(String targetUid, String targetName) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text("Block $targetName?", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: AppConstants.inkColor)),
        content: Text(
          "Blocking will:\n• Remove them from your followers and following\n• Hide all their content from you\n• Hide all your content from them\n\nYou can unblock them at any time.",
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5, color: AppColors.of(context).text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.mutedColor)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            onPressed: () async {
              Navigator.pop(ctx);
              await SupabaseService.instance.blockUserByMe(targetUid);
              if (mounted) setState(() { _isBlockedByMe = true; });
            },
            child: Text("BLOCK", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _buildBlockedProfileBody() {
    final col = AppColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.person_off_rounded, size: 72, color: col.muted.withOpacity(0.4)),
            const SizedBox(height: 20),
            Text(
              _isBlockedByMe
                  ? "You have blocked this user"
                  : "Content not available",
              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              _isBlockedByMe
                  ? "Their posts are hidden. Unblock to see their content."
                  : "This user's content is not available to you.",
              style: GoogleFonts.dmSans(fontSize: 13, color: col.muted, height: 1.5),
              textAlign: TextAlign.center,
            ),
            if (_isBlockedByMe) ...[
              const SizedBox(height: 24),
              OutlinedButton.icon(
                icon: const Icon(Icons.lock_open_rounded, size: 16),
                label: Text("Unblock", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppConstants.inkColor,
                  side: const BorderSide(color: AppConstants.inkColor),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                ),
                onPressed: () async {
                  await SupabaseService.instance.unblockUserByMe(_targetUid!);
                  if (mounted) setState(() { _isBlockedByMe = false; });
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildUnblockRow(String targetUid, String targetName) {
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            icon: const Icon(Icons.lock_open_rounded, size: 16, color: Colors.red),
            label: Text(
              "You blocked $targetName — Tap to unblock",
              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.red),
            ),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: Colors.red),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              minimumSize: const Size(double.infinity, 36),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: () async {
              await SupabaseService.instance.unblockUserByMe(targetUid);
              if (mounted) setState(() { _isBlockedByMe = false; });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildProfileInfo(UserModel user) {
    final col = AppColors.of(context);
    final storyGroup = _targetStoryGroup;
    final hasStory = storyGroup != null && storyGroup.stories.isNotEmpty;
    final storyUnviewed = storyGroup?.hasUnviewed ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Centered avatar — story ring + change-photo badge.
          Stack(
            clipBehavior: Clip.none,
            children: [
              GestureDetector(
                // Instagram behaviour: active story → story viewer,
                // otherwise → full-screen profile-photo viewer.
                // Long-press → explicit View Story / View Pic sheet.
                onTap: () => _onAvatarTap(user),
                onLongPress: () => _onAvatarLongPress(user),
                child: Hero(
                  tag: 'profile-dp-${user.uid}',
                  child: _ProfileStoryRing(
                    hasStory: hasStory,
                    unviewed: storyUnviewed,
                    child: UserAvatar(
                      name: user.name,
                      imageUrl: _pendingImagePath ?? user.profileImageUrl,
                      radius: 44,
                    ),
                  ),
                ),
              ),
              if (_isOwner)
                Positioned(
                  bottom: 0, right: 0,
                  child: GestureDetector(
                    // The badge owns "change photo" — the avatar itself
                    // opens the photo viewer / story viewer.
                    onTap: _showImageOptions,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: AppConstants.inkColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.of(context).bg, width: 2),
                      ),
                      child: const Icon(Icons.add, size: 14, color: Colors.white),
                    ),
                  ),
                ),
            ],
          ),
          // Open stats — plain numbers, nothing drawn around them.
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _buildStat("Posts", (user.publicPostsCount + _localPostCountOffset).clamp(0, 999999), onTap: () {}),
              _buildStat("Followers", user.followersCount, onTap: () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => UserListScreen(title: "Followers", userStream: SupabaseService.instance.getFollowersStream(user.uid), listType: 'followers', isOwner: _isOwner, hiddenFollowersCount: user.adminFollowersCount)));
              }),
              _buildStat("Following", user.followingCount, onTap: () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => UserListScreen(title: "Following", userStream: SupabaseService.instance.getFollowingStream(user.uid), listType: 'following', isOwner: _isOwner)));
              }),
            ],
          ),
          const SizedBox(height: 12),
          // Name + badges.
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(user.name,
                    style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text),
                    overflow: TextOverflow.ellipsis),
              ),
              // Task 64 — role-driven badges so staff NEVER lose their marks:
              //   admin     → blue tick + Shabdika logo
              //   moderator → green tick ONLY (Task 68: moderators used to
              //               show the blue verified tick too, because
              //               sync_admin_status sets is_verified for staff)
              //   verified  → blue tick
              if (!(user.role == 'moderator' || user.badges.contains('moderator')) &&
                  (user.isVerified || user.badges.contains('admin') || user.role == 'admin'))
                const Padding(padding: EdgeInsets.only(left: 4), child: BadgeIcon(badgeId: 'verified', size: 16)),
              if (user.role == 'moderator' || user.badges.contains('moderator'))
                const Padding(padding: EdgeInsets.only(left: 4), child: BadgeIcon(badgeId: 'moderator', size: 16)),
              // Shabdika logo straight from the ROLE — even if the badges
              // column was never backfilled (the Task 64 regression).
              if (user.role == 'admin' && !user.badges.contains('admin'))
                const Padding(padding: EdgeInsets.only(left: 4), child: BadgeIcon(badgeId: 'admin', size: 16)),
              ...user.badges.where((b) => b != 'verified' && b != 'moderator').map((b) => Padding(padding: const EdgeInsets.only(left: 4), child: BadgeIcon(badgeId: b, size: 16))),
              // Shabdika Gold — the GOLDEN tick for Gold subscribers
              // (users.is_gold). Visually distinct from the blue tick.
              if (user.isGold)
                const Padding(padding: EdgeInsets.only(left: 4), child: GoldenBadge(size: 16)),
              // Shabdika 3.0 — Happy Birthday pill beside the name.
              if (_isBirthday) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                        colors: [Color(0xFFE91E63), Color(0xFF9C27B0)]),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('🎂', style: TextStyle(fontSize: 10)),
                      const SizedBox(width: 4),
                      Text('Happy Birthday',
                          style: GoogleFonts.dmSans(
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white)),
                    ],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(user.formattedUsername, style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.goldColor, fontWeight: FontWeight.w600)),
          if (user.bio != null && user.bio!.isNotEmpty) ...[
            const SizedBox(height: 7),
            Text(user.bio!,
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(fontSize: 12.5, color: col.subtext, height: 1.45),
                maxLines: 3, overflow: TextOverflow.ellipsis),
          ],
          // Shabdika 3.0 — Founding Member badge: the first 100 accounts ever
          // created on Shabdika carry the gold-wreath banner on their profile
          // (visible to everyone, owner and visitors alike).
          if (_foundingMember[user.uid] == true) ...[
            const SizedBox(height: 12),
            const FoundingMemberBadge(),
          ],
          const SizedBox(height: 14),
          if (_isOwner)
            // Revision 3 — compact premium quick-access row. The old three
            // loud gradient pills (Insights / Rewards / Wallet) felt
            // cluttered, and Wallet duplicated the Coin Wallet card below.
            // Removed the Wallet pill; Insights + Rewards live in one clean
            // divided card.
            _buildQuickAccessRow(AppColors.of(context))
          else
            _isBlockedByMe
                ? _buildUnblockRow(user.uid, user.name)
                : _isBlockedByThem
                    ? const SizedBox.shrink()
                    : Row(
                        children: [
                          Expanded(
                            child: _FollowButton(
                                targetUid: user.uid,
                                isTargetPrivate: user.isPrivate),
                          ),
                          const SizedBox(width: 8),
                          _MessageButton(targetUid: user.uid),
                        ],
                      ),
          // Shabdika 3.0 — commerce & premium cards (Phase 2 design
          // reference #2): the Coin Wallet card first, the Shabdika Gold
          // premium card right after it.
          if (_isOwner) ...[
            const SizedBox(height: 16),
            _buildCoinWalletCard(user),
            const SizedBox(height: 12),
            _buildGoldCard(),
          ],
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  Widget _buildStat(String label, int value, {required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(FormatUtil.formatCount(value), style: GoogleFonts.dmSans(fontSize: 20, fontWeight: FontWeight.bold, color: AppColors.of(context).text)),
          const SizedBox(height: 2),
          Text(label, style: GoogleFonts.dmSans(fontSize: 11.5, color: AppColors.of(context).muted)),
        ],
      ),
    );
  }

  /// Revision 3 — compact premium quick-access row (owner profile).
  /// Two clean, divided cells (Insights + Rewards) in one bordered card:
  /// small gradient icon tile, label + one-line caption, chevron. Replaces
  /// the three loud gradient pills — Wallet is gone because the Coin Wallet
  /// premium card below already owns that job.
  Widget _buildQuickAccessRow(AppColors col) {
    return Container(
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: col.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildQuickAccessCell(
              icon: Icons.auto_graph_rounded,
              label: 'Insights',
              caption: 'Views, reads & reach',
              accent: const Color(0xFF7A2E8E),
              onTap: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => InsightsScreen(uid: _targetUid!))),
            ),
          ),
          Container(width: 1, height: 46, color: col.border),
          Expanded(
            child: _buildQuickAccessCell(
              icon: Icons.stars_rounded,
              label: 'Rewards',
              caption: 'Points, streaks & badges',
              accent: AppConstants.goldColor,
              onTap: _openRewards,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickAccessCell({
    required IconData icon,
    required String label,
    required String caption,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [accent.withValues(alpha: 0.85), accent],
                  ),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, size: 18, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.of(context).text)),
                    const SizedBox(height: 1),
                    Text(caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 9.5,
                            color: AppColors.of(context).muted)),
                  ],
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded,
                  size: 14, color: AppColors.of(context).muted),
            ],
          ),
        ),
      ),
    );
  }

  // ── Shabdika 3.0 — Support entry from the profile header ─────────────────

  /// Admins and active Shabdika Gold members open Support directly; everyone
  /// else gets a clear, attractive explanation with a one-tap path to
  /// upgrade (requirement 7).
  Future<void> _openSupport() async {
    final status = _goldStatus?['status']?.toString();
    final bool cachedGold =
        status == 'admin' || _goldStatus?['isGold'] == true;
    if (cachedGold) {
      _pushSupport();
      return;
    }
    // Status may not be loaded yet (or is stale) — ask the server once.
    final live = await ChatService.instance.currentUserIsGold();
    if (!mounted) return;
    if (live) {
      _pushSupport();
    } else {
      _showSupportUpsell();
    }
  }

  void _pushSupport() {
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => const SupportScreen()));
  }

  /// Attractive Gold-gate dialog for the profile Support icon.
  void _showSupportUpsell() {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
          decoration: BoxDecoration(
            color: const Color(0xFF1C1C2A),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.45)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 62,
                height: 62,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFFF9E27D),
                      AppConstants.goldColor,
                      Color(0xFF8A6D1B),
                    ],
                  ),
                ),
                child: const Icon(Icons.headset_mic_rounded,
                    color: Colors.black, size: 28),
              ),
              const SizedBox(height: 14),
              Text(
                'Priority Support is a Gold benefit',
                textAlign: TextAlign.center,
                style: GoogleFonts.playfairDisplay(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: Colors.white),
              ),
              const SizedBox(height: 8),
              Text(
                'Direct, priority help from the Shabdika team is reserved for Shabdika Gold members. Upgrade to reach support instantly, plus unlock unlimited Bytes, the golden badge and more.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    height: 1.5,
                    color: Colors.white.withValues(alpha: 0.75)),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await GoldScreen.show(context);
                    if (mounted) _ensureGoldStatus(force: true);
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.workspace_premium_rounded, size: 18),
                      const SizedBox(width: 8),
                      Text('Upgrade to Shabdika Gold',
                          style: GoogleFonts.dmSans(
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Maybe later',
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        color: Colors.white.withValues(alpha: 0.6))),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openRewards() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const RewardsDashboardScreen()));
  }

  // ── Shabdika Gold — premium profile cards (Phase 2 design ref #2) ────────

  /// Full-width dark premium row card: gold circular icon left, gold title,
  /// one-line gray subtitle, chevron right. Deliberately dark in BOTH themes
  /// so the premium cards stand out on the cream background.
  Widget _buildPremiumRowCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFF1C1C2A),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.45)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFFF9E27D),
                      AppConstants.goldColor,
                      Color(0xFF8A6D1B),
                    ],
                  ),
                ),
                child: Icon(icon, size: 22, color: Colors.black),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: GoogleFonts.dmSans(
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                            color: AppConstants.gold2Color),
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5, color: Colors.white60),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.arrow_forward_ios_rounded,
                  size: 13, color: Colors.white38),
            ],
          ),
        ),
      ),
    );
  }

  /// Coin Wallet card — rev 21: mode-aware balance (demo mode renders the
  /// DEMO wallet). The full ledger, earnings and payouts live in WalletScreen.
  Widget _buildCoinWalletCard(UserModel user) {
    _ensureCoinWalletBalance();
    final modeBalance = _coinWalletBalance;
    // Live mode keeps the fast users-row value; demo mode needs the demo
    // wallet number (users.coin_balance only mirrors the live wallet).
    final balanceText = CoinService.instance.isDemoMode
        ? (modeBalance != null
            ? FormatUtil.formatCount(modeBalance)
            : '…')
        : FormatUtil.formatCount(user.coinBalance);
    return _buildPremiumRowCard(
      icon: Icons.account_balance_wallet_rounded,
      title: 'Coin Wallet',
      subtitle:
          'Balance: $balanceText coins · Buy coins, earnings & payouts',
      onTap: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => const WalletScreen())),
    );
  }

  /// rev 21 — lazily fetches the mode-aware wallet snapshot for the profile
  /// card (demo mode: demo_coins). Mirrors the _ensureGoldStatus pattern.
  void _ensureCoinWalletBalance({bool force = false}) {
    if (!_coinWalletRequested || force) {
      _coinWalletRequested = true;
      CoinService.instance.loadWallet().then((w) {
        if (!mounted) return;
        setState(() {
          _coinWalletBalance = w == null
              ? 0
              : CoinService.instance.spendableBalanceOf(w);
        });
      });
    }
  }

  /// Shabdika Gold card — the premium entry point (requirement #2).
  /// Subtitle flips to "Active until [date]" once subscribed; status loads
  /// lazily so the profile never blocks on the RPC.
  Widget _buildGoldCard() {
    _ensureGoldStatus();
    final status = _goldStatus?['status']?.toString();
    final expiresAt = _goldStatus?['expiresAt'] as DateTime?;
    final String subtitle;
    if (status == 'admin') {
      subtitle = 'Admin — all Gold privileges unlocked';
    } else if (status == 'active') {
      subtitle = expiresAt != null
          ? 'Active until ${DateFormat('d MMM y').format(expiresAt.toLocal())}'
          : 'Active — all Gold privileges unlocked';
    } else {
      subtitle = 'Unlimited Bytes uploads · Golden badge · More';
    }
    return _buildPremiumRowCard(
      icon: Icons.workspace_premium_rounded,
      title: 'Shabdika Gold',
      subtitle: subtitle,
      onTap: () async {
        await GoldScreen.show(context);
        // Returning from the Gold screen (maybe just purchased) — refresh.
        if (mounted) _ensureGoldStatus(force: true);
      },
    );
  }

  /// Fetches the caller's Gold status once (and on [force]) without ever
  /// blocking a build. Uses the auth uid directly instead of the late
  /// `_isOwner` field so early refresh notifications cannot crash.
  void _ensureGoldStatus({bool force = false}) {
    if (_goldStatusRequested && !force) return;
    final uid = AuthService.instance.currentUid;
    if (uid == null || uid.isEmpty) return;
    if (_targetUid != null && _targetUid != uid) return; // visitor profile
    _goldStatusRequested = true;
    GoldService.instance.fetchStatus().then((s) {
      if (mounted) setState(() => _goldStatus = s);
    });
  }

  Widget _buildTabBar() {
    final col = AppColors.of(context);
    return Container(
      color: col.surface,
      child: TabBar(
        controller: _tabController,
        indicatorColor: AppConstants.inkColor,
        indicatorWeight: 2,
        labelColor: AppConstants.inkColor,
        unselectedLabelColor: Colors.grey.shade400,
        tabs: [
          const Tab(icon: Icon(Icons.grid_on_rounded, size: 22)),
          // Task 63 — dedicated Bites tab (Shabdika 3.0 rename from Reels).
          const Tab(icon: Icon(Icons.bolt_rounded, size: 22)),
          // Shabdika 3.0 — Podcast tab (recordings, below Posts & Bytes).
          const Tab(icon: Icon(Icons.podcasts_rounded, size: 22)),
          const Tab(icon: Icon(Icons.repeat_rounded, size: 22)),
          if (_isOwner) ...[
            const Tab(icon: Icon(Icons.lock_outline_rounded, size: 22)),
            const Tab(icon: Icon(Icons.edit_outlined, size: 22)),
            const Tab(icon: Icon(Icons.bookmark_outline_rounded, size: 22)),
          ],
        ],
      ),
    );
  }

  // ── Task 58: pinned posts (Instagram-style, max 3) ─────────────────
  Future<void> _ensurePinnedLoaded(String uid) async {
    if (_pinnedLoadedFor == uid) return;
    _pinnedLoadedFor = uid;
    final posts = await SupabaseService.instance
        .getUserPinnedPosts(uid, onlyPublic: !_isOwner);
    if (mounted) setState(() => _pinnedPosts = posts);
  }

  Future<void> _reloadPinned() async {
    final uid = _targetUid;
    if (uid == null) return;
    final posts = await SupabaseService.instance
        .getUserPinnedPosts(uid, onlyPublic: !_isOwner);
    if (mounted) setState(() => _pinnedPosts = posts);
  }

  /// Shabdika 3.0 — Podcast tab: the podcast recordings this user hosted,
  /// on the tab BELOW Posts and Bytes. Owners (and admins) can delete their
  /// recordings right from here; everyone else can watch them.
  /// Stable (refreshable) future for the profile Podcast tab so deletions
  /// can invalidate it without re-triggering on every rebuild.
  Future<List<LiveSession>>? _podcastFuture;
  String? _podcastFutureUid;

  Future<List<LiveSession>> _podcastFutureFor(String uid) {
    if (_podcastFutureUid != uid || _podcastFuture == null) {
      _podcastFutureUid = uid;
      _podcastFuture = LiveService.instance.hostSavedRecordings(uid);
    }
    return _podcastFuture!;
  }

  Widget _buildPodcastGrid(String uid) {
    final col = AppColors.of(context);
    return FutureBuilder<List<LiveSession>>(
      future: _podcastFutureFor(uid),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(
              child: CircularProgressIndicator(color: AppConstants.goldColor));
        }
        final recs = snap.data ?? const <LiveSession>[];
        if (recs.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(40),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.podcasts_rounded,
                      size: 56, color: col.ink.withValues(alpha: 0.25)),
                  const SizedBox(height: 16),
                  Text('No podcasts yet',
                      style: GoogleFonts.dmSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: col.text)),
                  const SizedBox(height: 6),
                  Text(
                      _isOwner
                          ? 'Host or join a video podcast — the recording appears here.'
                          : 'Recordings hosted by this writer will appear here.',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(
                          fontSize: 13, color: col.muted)),
                ],
              ),
            ),
          );
        }
        final canDelete =
            _isOwner || AuthService.instance.currentProfile?.role == 'admin';
        return GridView.builder(
          // Shabdika 3.0 — floating glass dock clearance
          padding: EdgeInsets.fromLTRB(
              12, 14, 12, MediaQuery.of(context).padding.bottom + 100),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.78),
          itemCount: recs.length,
          itemBuilder: (context, i) => _podcastCard(col, recs[i], canDelete),
        );
      },
    );
  }

  Widget _podcastCard(AppColors col, LiveSession s, bool canDelete) {
    final date = s.endedAt ?? s.startedAt;
    final dateLabel =
        date == null ? '' : DateFormat('d MMM · hh:mm a').format(date);
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LiveRecordingViewerScreen(
            recordings: [s],
            initialIndex: 0,
          ),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: col.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (s.thumbnailUrl != null && s.thumbnailUrl!.isNotEmpty)
                    SoulfulImage(imageUrl: s.thumbnailUrl, fit: BoxFit.cover)
                  else
                    Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF3B1D5E), Color(0xFF8B5CF6)],
                        ),
                      ),
                      child: Center(
                        child: Icon(Icons.podcasts_rounded,
                            size: 44,
                            color: Colors.white.withValues(alpha: 0.55)),
                      ),
                    ),
                  Center(
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.play_arrow_rounded,
                          color: Colors.white, size: 30),
                    ),
                  ),
                  if (canDelete)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: GestureDetector(
                        onTap: () => _deleteMyPodcast(s),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.delete_forever_rounded,
                              size: 16, color: Colors.white),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // The client's requirement, verbatim: below the thumbnail, the
            // "visit YouTube" button for every episode that lives there.
            if (s.hasFullEpisode)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                child: SizedBox(
                  width: double.infinity,
                  height: 34,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.redAccent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    icon: const Icon(Icons.smart_display_rounded, size: 15),
                    label: Text('To watch the full podcast, visit YouTube',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5, fontWeight: FontWeight.w800)),
                    onPressed: () => _openYouTubeLink(s.youtubeUrl!),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: col.text)),
                  const SizedBox(height: 3),
                  Text(
                      '${s.recordingDurationSeconds != null && s.recordingDurationSeconds! > 0 ? '${s.recordingDurationSeconds! ~/ 60}m · ' : ''}$dateLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 11, color: col.muted)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Opens a YouTube episode link (deep link when installed, else browser).
  Future<void> _openYouTubeLink(String url) async {
    try {
      final ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open YouTube'),
            backgroundColor: Colors.redAccent));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open YouTube'),
            backgroundColor: Colors.redAccent));
      }
    }
  }

  /// Delete one of my podcast recordings (owner or admin) — mirrors the
  /// Recordings screen flow and calls the same server RPC.
  Future<void> _deleteMyPodcast(LiveSession s) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete podcast?',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, fontSize: 17)),
        content: Text(
            '“${s.title}” will be deleted for everyone, including its video '
            'and thumbnail. This cannot be undone.',
            style: GoogleFonts.dmSans(fontSize: 13.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final error = await LiveService.instance.deleteRecordingWithError(s.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(error == null
          ? 'Podcast deleted'
          // Surface the server's reason (e.g. 'Only the host or an admin can
          // delete this recording') so a permission mismatch is never hidden
          // behind a generic "try again later".
          : 'Could not delete the podcast: $error'),
      backgroundColor: error == null ? AppConstants.inkColor : Colors.redAccent,
    ));
    if (error == null) {
      // Refresh after EVERY successful delete attempt — including the
      // "already gone" case, so a stale cached card never lingers to be
      // tapped again.
      final u = _podcastFutureUid;
      if (u != null) {
        setState(() =>
            _podcastFuture = LiveService.instance.hostSavedRecordings(u));
      }
    }
  }

  Widget _buildInstagramGrid(String uid,
      {String? privacy, String? status, String? postType, bool excludeReels = false, String? emptyLabel, bool includeCollab = false}) {
    final gridKey =
        '${postType ?? ''}|${excludeReels ? 'no-reel' : ''}|${privacy ?? ''}|${status ?? ''}${includeCollab ? '|collab' : ''}';
    // Task 63 — pinned posts live INSIDE the grid as the FIRST tiles (no more
    // separate strip), so a freshly pinned post really moves to the top for
    // the owner AND visitors. Reel pins surface on the Reels tab, all other
    // pinned posts on the Posts tab.
    final bool showPinned = privacy == 'public' || privacy == null;
    if (showPinned) {
      _ensurePinnedLoaded(uid);
    }
    return StreamBuilder<List<PostModel>>(
      stream: SupabaseService.instance.getUserPostsStream(
        uid,
        postType: postType,
        excludeType: excludeReels ? 'reel' : null,
        privacy: privacy,
        status: status,
        limit: _gridPageSize,
        includeCollab: includeCollab),
      builder: (context, snapshot) {
        final posts = (snapshot.data ?? [])
            .where((p) =>
                !_localDeletedPostIds.contains(p.id) &&
                (privacy != 'public' || !_localPrivatizedIds.contains(p.id)))
            .toList();
        if (posts.isEmpty && snapshot.connectionState != ConnectionState.active) {
          return _buildGridSkeleton();
        }
        // Only trust "No posts yet" AFTER the first real fetch completed.
        // Before that the stream's placeholder [] would flash the empty state
        // on slow connections, even when the user has many posts.
        final hydrated = SupabaseService.instance.isCacheHydrated(
            '${SupabaseService.userPostsCacheKey(uid,
                postType: postType,
                excludeType: excludeReels ? 'reel' : null,
                privacy: privacy,
                status: status,
                limit: _gridPageSize)}${includeCollab ? '|collab' : ''}');
        if (posts.isEmpty &&
            (_gridExtraPosts[gridKey] ?? const <PostModel>[]).isEmpty &&
            // Pinned tiles may still fill the grid even with an empty stream.
            !(showPinned && _pinnedPosts.isNotEmpty)) {
          if (!hydrated) return _buildGridSkeleton();
          return _buildEmptyState(emptyLabel ??
              (privacy == 'public'
                  ? "No posts yet"
                  : status == 'draft'
                      ? "No drafts"
                      : privacy == 'private'
                          ? "No private posts"
                          : "Nothing here yet"));
        }

        // Shabdika 2.0: merge infinite-scroll pages beyond the streamed first page.
        final streamIds = posts.map((p) => p.id).toSet();
        final pagedExtra = (_gridExtraPosts[gridKey] ?? const <PostModel>[])
            .where((p) =>
                !streamIds.contains(p.id) &&
                !_localDeletedPostIds.contains(p.id) &&
                (privacy != 'public' || !_localPrivatizedIds.contains(p.id)))
            .toList();
        final allPosts = [...posts, ...pagedExtra];
        final isLoadingMore = _gridLoadingMore[gridKey] ?? false;

        // Task 63 — pinned posts FIRST (owner-chosen order), deduped.
        final pinnedForTab = showPinned
            ? _pinnedPosts
                .where((p) =>
                    postType == 'reel' ? p.type == 'reel' : p.type != 'reel')
                .toList()
            : const <PostModel>[];
        final merged = <PostModel>[];
        final seen = <String>{};
        for (final p in [...pinnedForTab, ...allPosts]) {
          if (seen.add(p.id)) merged.add(p);
        }

        return NotificationListener<ScrollNotification>(
          onNotification: (scrollInfo) {
            if (scrollInfo is ScrollEndNotification &&
                scrollInfo.metrics.pixels >= scrollInfo.metrics.maxScrollExtent - 600) {
              _loadMoreGridPosts(gridKey, uid,
                  privacy: privacy,
                  status: status,
                  postType: postType,
                  excludeReels: excludeReels,
                  includeCollab: includeCollab);
            }
            return false;
          },
          child: GridView.builder(
                  // Shabdika 3.0 — floating glass dock clearance
                  padding: EdgeInsets.fromLTRB(2, 2, 2,
                      (_isSelectionMode ? 80 : 2) + MediaQuery.of(context).padding.bottom),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 2,
                    crossAxisSpacing: 2,
                  ),
                  itemCount: merged.length + (isLoadingMore ? 3 : 0),
                  itemBuilder: (context, index) {
                    if (index >= merged.length) {
                      return _buildGridSkeletonCell();
                    }
                    return _buildGridCell(
                      merged[index],
                      selectable: _isOwner,
                      pagerPosts: merged,
                      pagerIndex: index,
                      // Task 48: let the pager load this author's older posts.
                      pagerAuthorUid: uid,
                      pagerPrivacy: privacy,
                      pagerStatus: status,
                    );
                  },
                ),
        );
      },
    );
  }

  /// Shabdika 2.0 — loads the next page of the profile grid when the user
  /// scrolls near the bottom (cursor = offset, deduped by post id).
  Future<void> _loadMoreGridPosts(String gridKey, String uid,
      {String? privacy, String? status, String? postType, bool excludeReels = false, bool includeCollab = false}) async {
    if (_gridLoadingMore[gridKey] ?? false) return;
    if (_gridHasMore[gridKey] == false) return;
    _gridLoadingMore[gridKey] = true;
    if (mounted) setState(() {});
    try {
      final offset = _gridNextOffset[gridKey] ?? _gridPageSize;
      final page = await SupabaseService.instance.fetchUserPostsPage(
        uid,
        postType: postType,
        excludeType: excludeReels ? 'reel' : null,
        privacy: privacy,
        status: status,
        offset: offset,
        limit: _gridPageSize,
        includeCollab: includeCollab,
      );
      if (!mounted) return;
      setState(() {
        final list = _gridExtraPosts.putIfAbsent(gridKey, () => <PostModel>[]);
        if (page.length < _gridPageSize) _gridHasMore[gridKey] = false;
        final ids = list.map((p) => p.id).toSet();
        for (final p in page) {
          if (!ids.contains(p.id)) list.add(p);
        }
        _gridNextOffset[gridKey] = offset + _gridPageSize;
        _gridLoadingMore[gridKey] = false;
      });
    } catch (_) {
      if (mounted) setState(() => _gridLoadingMore[gridKey] = false);
    }
  }

  // ── Task 54: age-restricted grid gate ─────────────────────────────
  /// Opens a grid tile that carries an age/review badge. Own posts open
  /// directly (status banners live in the detail/pager); other people's
  /// approved age-restricted posts require the one-time 18+ verification.
  /// [authorUid] — the profile grid's owner: reels stay locked to their reels.
  Future<void> _handleAgeGatedGridTap(PostModel post, String? authorUid) async {
    final isOwn = post.authorUid == SupabaseService.instance.currentUid;
    if (!isOwn && post.isAgeGated) {
      final ok = await ensureAgeVerified(context);
      if (!ok) return;
    }
    if (!mounted) return;
    if (post.type == 'reel') {
      Navigator.push(context, MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: post.id, authorUid: authorUid)));
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
  }

  Widget _buildGridCell(PostModel post, {bool selectable = false, List<PostModel>? pagerPosts, int pagerIndex = 0, String? pagerAuthorUid, String? pagerPrivacy, String? pagerStatus}) {
    final isAudio = post.type == 'audio';
    final isReel = post.type == 'reel'; // Shabdika 2.0
    final hasImage = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;
    // Task 46 — text-style posts (poetry etc.) that carry a background image
    // must still show their words on the tile; photos/reels/voice tiles don't.
    final isTextType = !isReel && !isAudio && post.type != 'photo';
    final isSelected = _selectedPostIds.contains(post.id);
    // Task 54 — badge (null when the tile needs no age/review gate)
    final ageBadge = ageGateBadgeFor(
      post,
      isOwn: post.authorUid == SupabaseService.instance.currentUid,
    );

    Color bgColor = AppConstants.inkColor;
    if (post.backgroundColor != null && post.backgroundColor!.isNotEmpty) {
      try {
        final s = post.backgroundColor!.trim();
        final asInt = int.tryParse(s);
        if (asInt != null) {
          bgColor = Color(asInt);
        } else {
          final hex = s.startsWith('#') ? s : '#$s';
          final parsed = hex.length == 7 ? '0xFF${hex.substring(1)}' : hex.replaceAll('#', '0xFF');
          bgColor = Color(int.parse(parsed));
        }
      } catch (_) {}
    }

    return GestureDetector(
      onTap: () {
        if (selectable && _isSelectionMode) {
          setState(() {
            if (isSelected) {
              _selectedPostIds.remove(post.id);
              if (_selectedPostIds.isEmpty) _isSelectionMode = false;
            } else {
              _selectedPostIds.add(post.id);
            }
          });
        } else {
          // Shabdika 2.0: reels open in the Instagram-style reels viewer.
          // Profile grids pass their owner via pagerAuthorUid — the scroll
          // then contains ONLY that user's reels (no global feed mixing).
          if (isReel) {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: post.id, authorUid: pagerAuthorUid)),
            );
            return;
          }
          // Instagram-style: open this post inside a vertical pager that
          // also contains the rest of this grid's posts (swipe up/down).
          if (pagerPosts != null && pagerPosts.length > 1) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => UserPostsPagerScreen(
                  posts: pagerPosts,
                  initialIndex: pagerIndex,
                  authorUid: pagerAuthorUid,
                  privacy: pagerPrivacy,
                  status: pagerStatus,
                ),
              ),
            );
          } else {
            Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
          }
        }
      },
      onLongPress: selectable
          ? () => setState(() { _isSelectionMode = true; _selectedPostIds.add(post.id); })
          : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Task 54 — age/review gate: blur the media behind a status badge.
          // The tile is fixed-size (bounded), so a Stack-fit gate is safe here.
          if (ageBadge != null)
            Positioned.fill(
              child: AgeGateBlur(
                child: Container(
                  decoration: BoxDecoration(
                    color: hasImage ? null : bgColor,
                    image: hasImage ? DecorationImage(image: ImageUtil.getImageProvider(post.coverImageUrl), fit: BoxFit.cover) : null,
                  ),
                ),
                label: ageBadge.label,
                subtitle: ageBadge.subtitle,
                accent: ageBadge.accent,
                icon: ageBadge.icon,
                onTap: () => _handleAgeGatedGridTap(post, pagerAuthorUid),
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: hasImage ? null : bgColor,
              image: hasImage ? DecorationImage(image: ImageUtil.getImageProvider(post.coverImageUrl), fit: BoxFit.cover) : null,
              border: Border.all(color: Colors.grey.shade300, width: 0.5),
            ),
            child: hasImage
                ? (ageBadge != null
                    ? null // hidden behind the gate overlay above
                    : (isTextType ? _buildGridTextOverlay(post, onImage: true) : null))
                : ageBadge != null
                    ? null // hidden behind the gate overlay above
                    : isAudio
                        ? Center(child: Icon(Icons.mic_rounded, color: Colors.white.withOpacity(0.7), size: 28))
                        : _buildGridTextOverlay(post, onImage: false),
          ),
          // Shabdika 2.0: reel badge on grid cells
          if (isReel)
            Positioned(
              top: 5,
              right: 5,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: const Icon(Icons.play_arrow_rounded, size: 14, color: Colors.white),
              ),
            ),
          // Shabdika 3.0 — TikTok-style view count on bite thumbnails.
          if (isReel && post.viewsCount > 0)
            Positioned(
              bottom: 5,
              left: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.visibility_rounded,
                        size: 10, color: Colors.white70),
                    const SizedBox(width: 3),
                    Text(
                      FormatUtil.formatCount(post.viewsCount),
                      style: GoogleFonts.dmSans(
                          fontSize: 9.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
          // Task 60 — Instagram-style pin badge on pinned posts (grid)
          if (post.pinnedAt != null)
            const Positioned(
              top: 5,
              left: 5,
              child: Icon(Icons.push_pin_rounded, size: 14,
                  color: Colors.white, shadows: [
                    Shadow(color: Colors.black54, blurRadius: 4),
                  ]),
            ),
          // Selection overlay
          if (selectable && _isSelectionMode) ...[
            Positioned.fill(child: Container(color: isSelected ? AppConstants.inkColor.withValues(alpha: 0.35) : Colors.transparent)),
            Positioned(
              top: 6, right: 6,
              child: Container(
                width: 22, height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isSelected ? AppConstants.inkColor : Colors.white.withValues(alpha: 0.85),
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: isSelected ? const Icon(Icons.check_rounded, size: 13, color: Colors.white) : null,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Task 46 — text overlay for profile-grid tiles. Text posts with a
  /// background image used to show ONLY the picture; now the poem renders on
  /// the tile itself with a small "Read more" chip when the text is long.
  Widget _buildGridTextOverlay(PostModel post, {required bool onImage}) {
    final title = (post.title ?? '').trim();
    final content = (post.content ?? '').trim();
    final isLong = content.length > 90;
    return Container(
      color: onImage ? Colors.black.withValues(alpha: 0.35) : Colors.transparent,
      padding: const EdgeInsets.all(6),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (title.isNotEmpty)
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                style: GoogleFonts.playfairDisplay(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.white.withOpacity(0.95))),
          if (title.isNotEmpty) const SizedBox(height: 3),
          if (content.isNotEmpty)
            Flexible(
              child: Text(content, maxLines: 4, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(fontSize: 7.5, color: Colors.white.withOpacity(onImage ? 0.9 : 0.7), height: 1.3)),
            ),
          if (isLong) ...[
            const SizedBox(height: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.6), width: 0.7),
              ),
              child: Text('Read more', style: GoogleFonts.dmSans(fontSize: 6.5, fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectionBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: BoxDecoration(
        color: AppColors.of(context).surface,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 12, offset: const Offset(0, -4))],
      ),
      child: Row(
        children: [
          Text(
            '${_selectedPostIds.length} selected',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.of(context).text),
          ),
          const Spacer(),
          TextButton(
            onPressed: () => setState(() { _isSelectionMode = false; _selectedPostIds.clear(); }),
            child: Text('Cancel', style: GoogleFonts.dmSans(fontWeight: FontWeight.w600, color: AppConstants.mutedColor)),
          ),
          const SizedBox(width: 8),
          ElevatedButton.icon(
            onPressed: _deleteSelectedPosts,
            icon: const Icon(Icons.delete_outline_rounded, size: 16),
            label: Text('Delete', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteSelectedPosts() async {
    final ids = Set<String>.from(_selectedPostIds);
    final count = ids.length;
    setState(() {
      _localDeletedPostIds.addAll(ids);
      _localPostCountOffset -= count;
      _isSelectionMode = false;
      _selectedPostIds.clear();
    });
    for (final id in ids) {
      try {
        await SupabaseService.instance.deletePost(id);
      } catch (_) {}
    }
  }

  Widget _buildRepostsGrid(String uid) {
    return StreamBuilder<List<PostModel>>(
      stream: _supabaseService.getRepostsStream(uid),
      builder: (context, snapshot) {
        final posts = (snapshot.data ?? [])
            .where((p) =>
                !_localDeletedPostIds.contains(p.id) &&
                (p.originalPostId == null || !_localDeletedPostIds.contains(p.originalPostId!)))
            .toList();
        if (posts.isEmpty && snapshot.connectionState != ConnectionState.active) {
          return _buildGridSkeleton();
        }
        if (posts.isEmpty) return _buildEmptyState("No reposts yet");

        return GridView.builder(
          // Shabdika 3.0 — floating glass dock clearance
          padding: EdgeInsets.fromLTRB(
              2, 2, 2, 2 + MediaQuery.of(context).padding.bottom),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
          itemCount: posts.length,
          itemBuilder: (context, index) => _buildGridCell(
            posts[index],
            pagerPosts: posts,
            pagerIndex: index,
          ),
        );
      },
    );
  }

  Widget _buildSavedGrid(String uid) {
    return StreamBuilder<List<PostModel>>(
      stream: _supabaseService.getSavedPostsStream(uid),
      builder: (context, snapshot) {
        final posts = snapshot.data ?? [];
        if (posts.isEmpty && snapshot.connectionState != ConnectionState.active) {
          return _buildGridSkeleton();
        }
        if (posts.isEmpty) return _buildEmptyState("No saved posts yet");

        return GridView.builder(
          padding: const EdgeInsets.all(2),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
          itemCount: posts.length,
          itemBuilder: (context, index) => _buildGridCell(
            posts[index],
            pagerPosts: posts,
            pagerIndex: index,
          ),
        );
      },
    );
  }

  Widget _buildGridSkeleton() {
    return GridView.builder(
      padding: const EdgeInsets.all(2),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
      itemCount: 9,
      itemBuilder: (_, __) => const SkeletonLoading(width: double.infinity, height: double.infinity, borderRadius: 0),
    );
  }

  /// Single loading cell shown at the bottom of a grid while the next
  /// infinite-scroll page fetches.
  Widget _buildGridSkeletonCell() {
    return const SkeletonLoading(width: double.infinity, height: double.infinity, borderRadius: 0);
  }

  Widget _buildPrivacyGatedGrid() {
    return StreamBuilder<String>(
      stream: SupabaseService.instance.getFollowStatusStream(_targetUid!),
      initialData: SupabaseService.instance.getCachedFollowStatus(_targetUid!) ?? 'none',
      builder: (ctx, snap) {
        final status = snap.data ?? 'none';
        if (status == 'following') {
          return _buildInstagramGrid(_targetUid!, privacy: 'public');
        }
        return _buildPrivateProfileMessage();
      },
    );
  }

  Widget _buildPrivateProfileMessage() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 72, height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppConstants.inkColor.withOpacity(0.06),
              ),
              child: const Icon(Icons.lock_rounded, size: 34, color: AppConstants.inkColor),
            ),
            const SizedBox(height: 16),
            Text(
              "This account is private",
              style: GoogleFonts.playfairDisplay(fontSize: 17, fontWeight: FontWeight.bold, color: AppConstants.inkColor),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              "Send a follow request to see their posts.",
              style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.mutedColor, height: 1.5),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(String message) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.inbox_rounded, size: 48, color: Colors.grey.shade300),
          const SizedBox(height: 12),
          Text(message, style: GoogleFonts.dmSans(color: AppConstants.mutedColor, fontSize: 14)),
        ],
      ),
    );
  }
}

// Stateful follow button — handles public (Follow/Unfollow) and private
// (Request/Requested/Unfollow) profile states.
class _FollowButton extends StatefulWidget {
  final String targetUid;
  final bool isTargetPrivate;
  const _FollowButton({required this.targetUid, this.isTargetPrivate = false});

  @override
  State<_FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends State<_FollowButton> {
  String? _localOverride; // 'following' | 'requested' | 'none'

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: SupabaseService.instance.getFollowStatusStream(widget.targetUid),
      initialData: SupabaseService.instance.getCachedFollowStatus(widget.targetUid) ?? 'none',
      builder: (context, snap) {
        final status = _localOverride ?? snap.data ?? 'none';
        final isFollowing = status == 'following';
        final isRequested = status == 'requested';

        final outline = AppColors.of(context).ink;
        String label;
        Color bg;
        Color fg;
        BorderSide? side;
        if (isFollowing) {
          label = 'Unfollow';
          bg = Colors.transparent;
          fg = outline;
          side = BorderSide(color: outline);
        } else if (isRequested) {
          label = 'Requested';
          bg = Colors.transparent;
          fg = AppConstants.mutedColor;
          side = BorderSide(color: Colors.grey.shade400);
        } else if (widget.isTargetPrivate) {
          label = 'Request';
          bg = AppConstants.inkColor;
          fg = Colors.white;
        } else {
          label = 'Follow';
          bg = AppConstants.inkColor;
          fg = Colors.white;
        }

        return Row(
          children: [
            Expanded(
              child: ElevatedButton(
                onPressed: () {
                  if (isFollowing) {
                    setState(() => _localOverride = 'none');
                    SupabaseService.instance.unfollowUser(widget.targetUid);
                  } else if (isRequested) {
                    setState(() => _localOverride = 'none');
                    SupabaseService.instance.cancelFollowRequest(widget.targetUid);
                  } else if (widget.isTargetPrivate) {
                    setState(() => _localOverride = 'requested');
                    SupabaseService.instance.sendFollowRequest(widget.targetUid);
                  } else {
                    setState(() => _localOverride = 'following');
                    SupabaseService.instance.followUser(widget.targetUid);
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: bg,
                  foregroundColor: fg,
                  side: side,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(23)),
                  minimumSize: const Size(double.infinity, 46),
                  elevation: 0,
                ),
                child: Text(label, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
              ),
            ),
          ],
        );
      },
    );
  }
}

// Shabdika 2.0 Phase 2 — DM entry on other-writer profiles.
// Visible once you follow the writer; tapping checks mutual-follow
// (PRD rule) and opens the conversation (or sends a request).
class _MessageButton extends StatefulWidget {
  final String targetUid;
  const _MessageButton({required this.targetUid});

  @override
  State<_MessageButton> createState() => _MessageButtonState();
}

class _MessageButtonState extends State<_MessageButton> {
  bool _busy = false;

  Future<void> _open() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final mutual = await ChatService.instance.areMutualFollows(widget.targetUid);
      if (!mutual) {
        messenger.showSnackBar(SnackBar(
          content: Text(
              'You can only message writers who follow you back.',
              style: GoogleFonts.dmSans()),
          backgroundColor: AppConstants.inkColor,
        ));
        return;
      }
      final convId = await ChatService.instance.requestDm(widget.targetUid);
      var conv = await ChatService.instance
          .getConversations()
          .then((c) => c.where((c) => c.id == convId).firstOrNull);
      // FIX — after "Delete chat" the conversation is hidden for me
      // (hidden_for) and get_dm_conversations() filters it out, so the old
      // code found nothing and silently did nothing (spinner → back to
      // profile, no chat). Fetch the row directly and open it; sending the
      // first message unhides it for both sides (send_dm clears hidden_for).
      conv ??= await ChatService.instance.getConversationById(convId);
      if (!mounted) return;
      if (conv != null) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => DmChatScreen(
              conversation: conv!,
              peerName: conv.otherName ?? 'Writer',
              peerPhoto: conv.otherPhoto,
            ),
          ),
        );
      } else {
        messenger.showSnackBar(SnackBar(
          content: Text('Could not open chat. Please try again.',
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ));
      }
    } on ChatException catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text(e.message, style: GoogleFonts.dmSans()),
        backgroundColor: Colors.redAccent,
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text('Could not open chat. Please try again.',
            style: GoogleFonts.dmSans()),
        backgroundColor: Colors.redAccent,
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: SupabaseService.instance.getFollowStatusStream(widget.targetUid),
      initialData:
          SupabaseService.instance.getCachedFollowStatus(widget.targetUid) ?? 'none',
      builder: (context, snap) {
        // PRD: DMs are for people you follow — show the button from that point.
        if (snap.data != 'following') return const SizedBox.shrink();
        return GestureDetector(
          onTap: _busy ? null : _open,
          child: Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: AppConstants.inkColor,
              borderRadius: BorderRadius.circular(23),
            ),
            child: _busy
                ? const Padding(
                    padding: EdgeInsets.all(13),
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.chat_bubble_outline_rounded,
                    size: 20, color: Colors.white),
          ),
        );
      },
    );
  }
}

// Sliver delegate for pinned tab bar
class _TabBarDelegate extends SliverPersistentHeaderDelegate {
  final Widget tabBar;
  _TabBarDelegate(this.tabBar);

  @override
  double get minExtent => 48;
  @override
  double get maxExtent => 48;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return Container(
      color: AppColors.of(context).surface,
      child: tabBar,
    );
  }

  @override
  bool shouldRebuild(_TabBarDelegate old) => false;
}

/// ─────────────────────────────────────────────────────────────────────────
/// Instagram-style story ring around the profile photo.
///
/// Gold sweep while the user has unseen stories, muted grey once all their
/// stories are viewed, and no ring at all when there is no active story.
/// Sized for the 88 px profile avatar (ring 104 / gap 96) — same ring
/// language as the home-feed story tray.
/// ─────────────────────────────────────────────────────────────────────────
class _ProfileStoryRing extends StatelessWidget {
  final bool hasStory;
  final bool unviewed;
  final Widget child;

  const _ProfileStoryRing({
    required this.hasStory,
    required this.unviewed,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    const double ringSize = 100;
    const double gapSize = 92;
    const double avatarSize = 88;

    if (!hasStory) {
      // No active story — plain avatar at the identical layout size so the
      // header never jumps when a story appears or expires.
      return SizedBox(
        width: ringSize,
        height: ringSize,
        child: Center(child: child),
      );
    }

    final col = AppColors.of(context);
    final ring = Container(
      width: ringSize,
      height: ringSize,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: unviewed
            ? const SweepGradient(colors: [
                Color(0xFFD4AF37), // gold
                Color(0xFFF1E3A3), // pale gold
                Color(0xFFD4AF37), // gold
              ])
            : const SweepGradient(colors: [
                Color(0xFF9CA3AF), // grey-400
                Color(0xFF6B7280), // grey-500
              ]),
      ),
    );

    final Widget ringLayer = unviewed
        ? TweenAnimationBuilder<double>(
            tween: Tween(begin: 1.6, end: 0.0),
            duration: const Duration(milliseconds: 900),
            curve: Curves.easeOutCubic,
            builder: (context, angle, cachedRing) =>
                Transform.rotate(angle: angle, child: cachedRing),
            child: ring,
          )
        : ring;

    return SizedBox(
      width: ringSize,
      height: ringSize,
      child: Stack(
        alignment: Alignment.center,
        children: [
          ringLayer,
          // Gap ring — matches the profile background so the avatar floats.
          Container(
            width: gapSize,
            height: gapSize,
            decoration: BoxDecoration(shape: BoxShape.circle, color: col.bg),
          ),
          SizedBox(
            width: avatarSize,
            height: avatarSize,
            child: child,
          ),
        ],
      ),
    );
  }
}
