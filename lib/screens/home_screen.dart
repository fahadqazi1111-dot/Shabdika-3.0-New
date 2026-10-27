// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../services/supabase_service.dart';
import '../models/user_model.dart';
import '../models/post_model.dart';
import '../utils/image_util.dart';
import '../screens/post_detail_screen.dart';
import '../screens/profile/user_list_screen.dart';
import '../widgets/skeleton_loading.dart';
import '../widgets/badge_icon.dart';
import '../utils/format_util.dart';
import '../screens/profile/edit_profile_screen.dart';
import '../screens/profile/insights_screen.dart';
import '../screens/rewards/rewards_dashboard_screen.dart';
import '../widgets/writing_stats_widget.dart';
import '../services/chat_service.dart';
import '../screens/chat/dm_chat_screen.dart';
import '../screens/reels/reels_viewer_screen.dart'; // Shabdika 2.0: reels
import '../services/stories_service.dart';
import '../screens/stories/story_viewer_screen.dart';
import 'profile/profile_photo_viewer.dart';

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
    SupabaseService.postMadePrivateNotifier.addListener(_onPostMadePrivate);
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
  }

  void _onPostMadePrivate() {
    final postId = SupabaseService.postMadePrivateNotifier.value;
    if (postId == null || !mounted) return;
    setState(() => _localPrivatizedIds.add(postId));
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
        // Auth session still initializing — retry after next frame.
        if (mounted) setState(() => _isLoadingUid = true);
        Future.delayed(const Duration(milliseconds: 800), () {
          if (mounted && (_targetUid == null || _targetUid!.isEmpty)) _initTarget();
        });
        return;
      }
      
      setState(() {
        _targetUid = currentUid;
        _isLoadingUid = false;
        _userNotFound = false;
      });
      
      _setupTabs(currentUid);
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
    _tabController = TabController(length: _isOwner ? 5 : 2, vsync: this);
    _tabController!.addListener(() {
      if (_isSelectionMode && _tabController!.indexIsChanging && mounted) {
        setState(() { _isSelectionMode = false; _selectedPostIds.clear(); });
      }
    });
    _loadTargetStory();
    // Shabdika 2.0 — prefetch followers/following lists so tapping those
    // stats opens the list INSTANTLY (no cold two-query wait).
    SupabaseService.instance.warmFollowLists(_targetUid!);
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
    SupabaseService.postMadePrivateNotifier.removeListener(_onPostMadePrivate);
    _tabController?.dispose();
    super.dispose();
  }

  void _showSettings() {
    final outerCtx = context;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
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

          return Container(
            decoration: BoxDecoration(
              color: AppColors.of(sheetCtx).surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            ),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.of(sheetCtx).border, borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 20),
                Text("Settings", style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(sheetCtx).text)),
                const SizedBox(height: 20),
                _buildSettingsOption(
                  icon: Icons.person_outline_rounded,
                  label: "Edit Profile",
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    Navigator.push(outerCtx, MaterialPageRoute(builder: (_) => const EditProfileScreen()));
                  },
                ),
                const SizedBox(height: 12),
                // ── Privacy toggle ────────────────────────────────────────
                GestureDetector(
                  onTap: handlePrivacyToggle,
                  child: Container(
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
                            color: AppConstants.inkColor.withOpacity(0.1),
                          ),
                          child: Icon(
                            isPrivate ? Icons.lock_rounded : Icons.public_rounded,
                            color: AppConstants.inkColor,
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
                                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: AppColors.of(sheetCtx).text),
                              ),
                              Text(
                                isPrivate
                                    ? "Only followers can see your posts"
                                    : "Anyone can see your posts",
                                style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(sheetCtx).muted),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: isPrivate,
                          onChanged: (_) => handlePrivacyToggle(),
                          activeColor: AppConstants.inkColor,
                          activeTrackColor: AppConstants.inkColor.withOpacity(0.4),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildSettingsOption(
                  icon: Icons.lock_outline_rounded,
                  label: "Change Password",
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _changePassword();
                  },
                ),
                const SizedBox(height: 12),
                _buildSettingsOption(
                  icon: Icons.shield_outlined,
                  label: "Privacy & Security",
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _showPrivacySecuritySheet();
                  },
                ),
                const SizedBox(height: 12),
                _buildSettingsOption(
                  icon: Icons.pause_circle_outline_rounded,
                  label: "Deactivate Account",
                  color: Colors.orange,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _confirmDeactivate();
                  },
                ),
                const SizedBox(height: 12),
                _buildSettingsOption(
                  icon: Icons.delete_forever_rounded,
                  label: "Delete Account Permanently",
                  color: Colors.red,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _confirmDeleteAccount();
                  },
                ),
                const SizedBox(height: 12),
                _buildSettingsOption(
                  icon: Icons.logout_rounded,
                  label: "Logout",
                  color: AppConstants.roseColor,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _confirmLogout();
                  },
                ),
              ],
            ),
          );
        },
      ),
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

  Widget _buildSettingsOption({required IconData icon, required String label, required VoidCallback onTap, Color? color}) {
    final c = color ?? AppConstants.goldColor;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: c.withOpacity(0.05),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.withOpacity(0.15)),
        ),
        child: Row(
          children: [
            Container(width: 40, height: 40, decoration: BoxDecoration(shape: BoxShape.circle, color: c.withOpacity(0.1)), child: Icon(icon, color: c, size: 20)),
            const SizedBox(width: 14),
            Text(label, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: color ?? AppColors.of(context).text)),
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
              await AuthService.instance.signOut();
              if (mounted) Navigator.pushReplacementNamed(context, '/auth');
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
        return Scaffold(
          backgroundColor: col.bg,
          bottomSheet: (_isOwner && _isSelectionMode && _selectedPostIds.isNotEmpty)
              ? _buildSelectionBar()
              : null,
          body: NestedScrollView(
            headerSliverBuilder: (ctx, _) => [
              // Task 42 — template header: deep-purple patterned appbar that
              // visually merges with the cover strip below it.
              SliverAppBar(
                backgroundColor: _kProfileCoverPurple,
                surfaceTintColor: Colors.transparent,
                elevation: 0,
                pinned: true,
                automaticallyImplyLeading: !_isOwner,
                leading: !_isOwner
                    ? IconButton(icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white), onPressed: () => Navigator.pop(context))
                    : null,
                title: Text(user.name, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white)),
                flexibleSpace: ClipRect(
                  child: CustomPaint(
                    painter: _DiamondCoverPatternPainter(),
                    child: const SizedBox.expand(),
                  ),
                ),
                actions: [
                  if (_isOwner)
                    IconButton(icon: const Icon(Icons.settings_outlined, color: Colors.white), onPressed: _showSettings),
                  if (!_isOwner)
                    IconButton(
                      icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                      onPressed: () => _showUserOptions(user.uid, user.name),
                    ),
                  const SizedBox(width: 4),
                ],
              ),
              SliverToBoxAdapter(child: _buildProfileHeader(user)),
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
                (!_isOwner && user.isPrivate)
                    ? _buildPrivacyGatedGrid()
                    : _buildInstagramGrid(_targetUid!, privacy: 'public'),
                _buildRepostsGrid(_targetUid!),
                if (_isOwner) ...[
                  _buildInstagramGrid(_targetUid!, privacy: 'private'),
                  _buildInstagramGrid(_targetUid!, status: 'draft'),
                  _buildSavedGrid(_targetUid!),
                ],
              ],
            ),
          ),
        );
      },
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

  /// Task 42 — profile top section rebuilt after the user's reference
  /// template: deep-purple patterned cover strip continuing the appbar, then
  /// an overlapping rounded card (28 px top corners) that holds avatar +
  /// stats, name, handle, bio, category chips and actions. The posts grid
  /// below the tab bar is intentionally untouched.
  Widget _buildProfileHeader(UserModel user) {
    final col = AppColors.of(context);
    return Stack(
      children: [
        // Purple strip the card overlaps — reads as one block with the appbar.
        SizedBox(
          height: 64,
          width: double.infinity,
          child: ClipRect(
            child: CustomPaint(
              painter: _DiamondCoverPatternPainter(),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 38),
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              boxShadow: [
                BoxShadow(
                  color: _kProfileCoverPurple.withValues(alpha: 0.12),
                  blurRadius: 18,
                  offset: const Offset(0, -6),
                ),
              ],
            ),
            child: _buildProfileInfo(user),
          ),
        ),
      ],
    );
  }

  Widget _buildProfileInfo(UserModel user) {
    final col = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final storyGroup = _targetStoryGroup;
    final hasStory = storyGroup != null && storyGroup.stories.isNotEmpty;
    final storyUnviewed = storyGroup?.hasUnviewed ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  GestureDetector(
                    // Instagram behaviour: active story → story viewer,
                    // otherwise → full-screen profile-photo viewer.
                    // Task 41: long-press → explicit View Story / View Pic sheet.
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
                        // now opens the photo viewer / story viewer.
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
              const SizedBox(width: 18),
              // Template stats card — elevated capsule with Playfair numbers.
              Expanded(child: _buildStatsCard(user)),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Flexible(
                child: Text(user.name,
                    style: GoogleFonts.playfairDisplay(
                        fontWeight: FontWeight.bold, fontSize: 26, color: col.text),
                    overflow: TextOverflow.ellipsis),
              ),
              if (user.isVerified || user.badges.contains('admin'))
                const Padding(
                    padding: EdgeInsets.only(left: 5),
                    child: BadgeIcon(badgeId: 'verified', size: 17)),
              ...user.badges
                  .where((b) => b != 'verified')
                  .map((b) => Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: BadgeIcon(badgeId: b, size: 17))),
            ],
          ),
          const SizedBox(height: 3),
          Text(user.formattedUsername,
              style: GoogleFonts.dmSans(
                  fontSize: 14,
                  color: AppConstants.goldColor,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3)),
          if (user.bio != null && user.bio!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(user.bio!, style: GoogleFonts.dmSans(fontSize: 14, color: col.subtext, height: 1.55), maxLines: 5, overflow: TextOverflow.ellipsis),
          ],
          // Template tag chips — the writer's categories.
          if (user.categories.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: user.categories
                  .take(4)
                  .map((c) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: isDark ? col.card : Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                              color: isDark ? col.border : const Color(0xFFEBDCC8)),
                        ),
                        child: Text(c,
                            style: GoogleFonts.dmSans(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: col.ink)),
                      ))
                  .toList(),
            ),
          ],
          const SizedBox(height: 16),
          if (_isOwner)
            Row(
              children: [
                Expanded(
                  child: _buildOwnerAction(
                    icon: Icons.auto_graph_rounded,
                    label: 'Insights',
                    gradient: const LinearGradient(
                      colors: [Color(0xFF4A145C), Color(0xFF9B30D0)],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                    shadow: const Color(0xFF4A145C),
                    onTap: () => Navigator.push(context,
                        MaterialPageRoute(builder: (_) => InsightsScreen(uid: _targetUid!))),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildOwnerAction(
                    icon: Icons.stars_rounded,
                    label: 'Rewards',
                    gradient: const LinearGradient(
                      colors: [Color(0xFF8A6D1B), Color(0xFFD4AF37)],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                    shadow: const Color(0xFFD4AF37),
                    onTap: _openRewards,
                  ),
                ),
              ],
            )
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
                          const SizedBox(width: 10),
                          _MessageButton(targetUid: user.uid),
                        ],
                      ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  // ── Stats card v3 (Task 42) — reference-template look: elevated capsule
  // (white in light / lifted card in dark) with Playfair numbers, hairline
  // dividers, tappable cells. Labels are small + uppercase like the template,
  // maxLines 1 so they can never wrap again.
  Widget _buildStatsCard(UserModel user) {
    final col = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
      decoration: BoxDecoration(
        color: isDark ? col.card : Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: isDark ? col.border : Colors.white),
        boxShadow: [
          BoxShadow(
            color: _kProfileCoverPurple.withValues(alpha: isDark ? 0.25 : 0.12),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          _buildStatCell(
            col,
            FormatUtil.formatCount(
                (user.publicPostsCount + _localPostCountOffset)
                    .clamp(0, 999999)
                    .toInt()),
            "Posts",
            null,
          ),
          _statDivider(col),
          _buildStatCell(col, FormatUtil.formatCount(user.followersCount),
              "Followers", () {
            Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => UserListScreen(
                        title: "Followers",
                        userStream: SupabaseService.instance
                            .getFollowersStream(user.uid),
                        listType: 'followers',
                        isOwner: _isOwner)));
          }),
          _statDivider(col),
          _buildStatCell(col, FormatUtil.formatCount(user.followingCount),
              "Following", () {
            Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => UserListScreen(
                        title: "Following",
                        userStream: SupabaseService.instance
                            .getFollowingStream(user.uid),
                        listType: 'following',
                        isOwner: _isOwner)));
          }),
        ],
      ),
    );
  }

  Widget _statDivider(AppColors col) => Container(
      width: 1,
      height: 26,
      margin: const EdgeInsets.symmetric(vertical: 10),
      color: col.border.withValues(alpha: 0.55));

  Widget _buildStatCell(
      AppColors col, String value, String label, VoidCallback? onTap) {
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const SizedBox(height: 2),
                Text(label.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: col.muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Full-width premium gradient action pill (owner: Insights / Rewards).
  Widget _buildOwnerAction({
    required IconData icon,
    required String label,
    required Gradient gradient,
    required Color shadow,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(23),
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: BorderRadius.circular(23),
            boxShadow: [
              BoxShadow(
                color: shadow.withValues(alpha: 0.35),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: Colors.white),
              const SizedBox(width: 7),
              Text(label,
                  style: GoogleFonts.dmSans(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                      letterSpacing: 0.3)),
              const SizedBox(width: 5),
              const Icon(Icons.arrow_forward_ios_rounded,
                  size: 10, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }

  void _openRewards() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const RewardsDashboardScreen()));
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

  Widget _buildInstagramGrid(String uid, {String? privacy, String? status}) {
    final gridKey = '${privacy ?? ''}|${status ?? ''}';
    return StreamBuilder<List<PostModel>>(
      stream: SupabaseService.instance.getUserPostsStream(uid, privacy: privacy, status: status, limit: _gridPageSize),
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
        final hydrated = SupabaseService.instance
            .isCacheHydrated(SupabaseService.userPostsCacheKey(uid, privacy: privacy, status: status, limit: _gridPageSize));
        if (posts.isEmpty &&
            (_gridExtraPosts[gridKey] ?? const <PostModel>[]).isEmpty) {
          if (!hydrated) return _buildGridSkeleton();
          return _buildEmptyState(privacy == 'public' ? "No posts yet" : status == 'draft' ? "No drafts" : privacy == 'private' ? "No private posts" : "Nothing here yet");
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

        return NotificationListener<ScrollNotification>(
          onNotification: (scrollInfo) {
            if (scrollInfo is ScrollEndNotification &&
                scrollInfo.metrics.pixels >= scrollInfo.metrics.maxScrollExtent - 600) {
              _loadMoreGridPosts(gridKey, uid, privacy: privacy, status: status);
            }
            return false;
          },
          child: GridView.builder(
            padding: EdgeInsets.fromLTRB(2, 2, 2, _isSelectionMode ? 80 : 2),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 2,
              crossAxisSpacing: 2,
            ),
            itemCount: allPosts.length + (isLoadingMore ? 3 : 0),
            itemBuilder: (context, index) {
              if (index >= allPosts.length) {
                return _buildGridSkeletonCell();
              }
              return _buildGridCell(
                allPosts[index],
                selectable: _isOwner,
                pagerPosts: allPosts,
                pagerIndex: index,
              );
            },
          ),
        );
      },
    );
  }

  /// Shabdika 2.0 — loads the next page of the profile grid when the user
  /// scrolls near the bottom (cursor = offset, deduped by post id).
  Future<void> _loadMoreGridPosts(String gridKey, String uid, {String? privacy, String? status}) async {
    if (_gridLoadingMore[gridKey] ?? false) return;
    if (_gridHasMore[gridKey] == false) return;
    _gridLoadingMore[gridKey] = true;
    if (mounted) setState(() {});
    try {
      final offset = _gridNextOffset[gridKey] ?? _gridPageSize;
      final page = await SupabaseService.instance.fetchUserPostsPage(
        uid,
        privacy: privacy,
        status: status,
        offset: offset,
        limit: _gridPageSize,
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

  Widget _buildGridCell(PostModel post, {bool selectable = false, List<PostModel>? pagerPosts, int pagerIndex = 0}) {
    final isAudio = post.type == 'audio';
    final isReel = post.type == 'reel'; // Shabdika 2.0
    final hasImage = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;
    final isSelected = _selectedPostIds.contains(post.id);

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
          if (isReel) {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: post.id)),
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
          Container(
            decoration: BoxDecoration(
              color: hasImage ? null : bgColor,
              image: hasImage ? DecorationImage(image: ImageUtil.getImageProvider(post.coverImageUrl), fit: BoxFit.cover) : null,
              border: Border.all(color: Colors.grey.shade300, width: 0.5),
            ),
            child: hasImage
                ? null
                : isAudio
                    ? Center(child: Icon(Icons.mic_rounded, color: Colors.white.withOpacity(0.7), size: 28))
                    : Padding(
                        padding: const EdgeInsets.all(6),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (post.title != null)
                              Text(post.title!, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                                  style: GoogleFonts.playfairDisplay(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.white.withOpacity(0.9))),
                            const SizedBox(height: 3),
                            Text(post.content ?? "", maxLines: 3, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                                style: GoogleFonts.dmSans(fontSize: 7.5, color: Colors.white.withOpacity(0.7), height: 1.3)),
                          ],
                        ),
                      ),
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
        // Task 42 — template action colours: filled purple when not following,
        // purple-outline pill on white once followed.
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final cardColor = isDark ? AppColors.of(context).card : Colors.white;

        String label;
        Color bg;
        Color fg;
        BorderSide? side;
        if (isFollowing) {
          label = 'Unfollow';
          bg = cardColor;
          fg = _kProfileAccentPurple;
          side = const BorderSide(color: _kProfileAccentPurple, width: 1.5);
        } else if (isRequested) {
          label = 'Requested';
          bg = isDark ? cardColor : Colors.grey.shade200;
          fg = AppConstants.mutedColor;
          side = BorderSide(color: Colors.grey.shade400);
        } else if (widget.isTargetPrivate) {
          label = 'Request';
          bg = _kProfileAccentPurple;
          fg = Colors.white;
        } else {
          label = 'Follow';
          bg = _kProfileAccentPurple;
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
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
                  minimumSize: const Size(double.infinity, 48),
                  elevation: 0,
                ),
                child: Text(label, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15)),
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
              'Aap sirf un writers ko message kar sakte ho jo aapko wapas follow karte hain.',
              style: GoogleFonts.dmSans()),
          backgroundColor: AppConstants.inkColor,
        ));
        return;
      }
      final convId = await ChatService.instance.requestDm(widget.targetUid);
      final convs = await ChatService.instance.getConversations();
      final conv = convs.where((c) => c.id == convId).firstOrNull;
      if (!mounted) return;
      if (conv != null) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => DmChatScreen(
              conversation: conv,
              peerName: conv.otherName ?? 'Writer',
              peerPhoto: conv.otherPhoto,
            ),
          ),
        );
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
            width: 52,
            height: 48,
            decoration: BoxDecoration(
              color: _kProfileAccentPurple,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: _kProfileAccentPurple.withValues(alpha: 0.30),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: _busy
                ? const Padding(
                    padding: EdgeInsets.all(14),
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
    const double ringSize = 104;
    const double gapSize = 96;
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
          // Gap ring — matches the header card so the avatar floats.
          Container(
            width: gapSize,
            height: gapSize,
            decoration: BoxDecoration(shape: BoxShape.circle, color: col.surface),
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

// ─── Task 42: profile header palette + cover pattern (reference template) ──
const Color _kProfileCoverPurple = Color(0xFF4B0F78);
const Color _kProfileAccentPurple = Color(0xFF6A11A8);

/// Diamond-lattice cover pattern: faint white diamond strokes with a small
/// gold dot at each centre — mirrors the SVG pattern of the reference HTML.
class _DiamondCoverPatternPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 44.0;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: 0.07);
    final dot = Paint()
      ..color = const Color(0xFFD9B45A).withValues(alpha: 0.28);
    double y = -cell;
    while (y < size.height + cell) {
      double x = -cell;
      while (x < size.width + cell) {
        final path = Path()
          ..moveTo(x + cell / 2, y)
          ..lineTo(x + cell, y + cell / 2)
          ..lineTo(x + cell / 2, y + cell)
          ..lineTo(x, y + cell / 2)
          ..close();
        canvas.drawPath(path, stroke);
        canvas.drawCircle(Offset(x + cell / 2, y + cell / 2), 2, dot);
        x += cell;
      }
      y += cell;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
