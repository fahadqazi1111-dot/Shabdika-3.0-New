// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';
import '../services/supabase_service.dart';
import '../models/notification_model.dart';
import '../models/user_model.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import 'main/home_feed_screen.dart';
import 'audio/audio_feed_screen.dart';
import 'community/community_screen.dart';
import 'home_screen.dart';
import 'create/create_choice_sheet.dart';
import 'profile_setup/profile_info_screen.dart';


class MainNavScreen extends StatefulWidget {
  const MainNavScreen({super.key});

  static final ValueNotifier<int?> tabSwitchNotifier = SupabaseService.tabSwitchNotifier;

  @override
  State<MainNavScreen> createState() => _MainNavScreenState();
}

class _MainNavScreenState extends State<MainNavScreen> {
  int _selectedIndex = 0;
  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<List<NotificationModel>>? _systemAlertSubscription;
  StreamSubscription<UserModel?>? _ownProfileSubscription;
  String? _lastWatchedUid;
  final Map<int, Widget> _screenCache = {};
  final Set<int> _visitedTabs = {0};

  // Own profile — drives the restriction overlay
  UserModel? _ownProfile;

  // ── Announcements ──────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _activeAnnouncements = [];
  StreamSubscription<List<Map<String, dynamic>>>? _announcementSubscription;
  Timer? _announcementTimer;
  bool _signinCheckDone = false;
  final List<Map<String, dynamic>> _announcementQueue = [];
  bool _isShowingAnnouncement = false;

  @override
  void initState() {
    super.initState();
    _checkOnboarding();
    _initSystemSentinel();
    SupabaseService.tabSwitchNotifier.addListener(_onTabSwitch);

    // Announcements
    _announcementSubscription = SupabaseService.instance
        .getAnnouncementsStream()
        .listen((list) {
      if (!mounted) return;
      _activeAnnouncements = list.where((a) => a['is_active'] == true).toList();
      // Always check on new data if the user is signed in
      if (_activeAnnouncements.isNotEmpty) {
        _checkSignInAnnouncements();
      }
    });
    SupabaseService.newAnnouncementNotifier.addListener(_onNewAnnouncement);
    _announcementTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _checkPeriodicAnnouncements(),
    );
  }

  void _onTabSwitch() {
    final tab = SupabaseService.tabSwitchNotifier.value;
    if (tab != null && mounted) {
      setState(() {
        _visitedTabs.add(tab);
        _selectedIndex = tab;
      });
      SupabaseService.tabSwitchNotifier.value = null;
    }
  }

  // ── System sentinel: auth changes + own-profile enforcement ───────────────
  //
  // WHY profileNotifier instead of onAuthStateChange:
  //   onAuthStateChange fires the signedIn event BEFORE loadProfile() completes.
  //   At that moment, AuthService.currentUid falls back to the Supabase Auth UUID,
  //   NOT the app-level UID stored in users.uid (which may be a Firebase UID).
  //   getUserProfile(supabase_uuid) finds no row → stream emits null → overlay
  //   never appears even for a suspended user.
  //   profileNotifier fires AFTER loadProfile() sets the correct profile, so
  //   currentUid always returns the right UID here.
  void _initSystemSentinel() {
    // Sign-out: clear profile state via auth stream (still reliable for sign-out)
    _authSubscription?.cancel();
    _authSubscription = AuthService.instance.onAuthStateChange.listen((authState) {
      if (authState.session == null) {
        _lastWatchedUid = null;
        _systemAlertSubscription?.cancel();
        _ownProfileSubscription?.cancel();
        _systemAlertSubscription = null;
        _ownProfileSubscription = null;
        if (mounted) setState(() => _ownProfile = null);
      }
    });

    // Sign-in / profile update: use profileNotifier (fires AFTER loadProfile)
    AuthService.instance.profileNotifier.addListener(_handleProfileLoaded);
    _handleProfileLoaded(); // Handle already-loaded profile at mount time
  }

  void _handleProfileLoaded() {
    final profile = AuthService.instance.currentProfile;
    final uid = profile?.uid;
    if (uid == null || uid == _lastWatchedUid) return;
    _lastWatchedUid = uid;
    // Set directly (no setState) — works from initState and the first build
    // will read the correct value without a flash.
    _ownProfile = profile;
    if (mounted) setState(() => _ownProfile = profile);
    _activateProfileWatcher(uid);
  }

  void _activateProfileWatcher(String uid) {
    // Pre-seed the poll-stream cache with the known profile so the first
    // emission is the real profile, not the null default value.
    final preloaded = AuthService.instance.currentProfile;
    if (preloaded != null) SupabaseService.instance.preSeedUserProfile(preloaded);

    // Own profile stream — enforces suspension/block in real-time.
    // Filter out null emissions so the stream can't accidentally clear a valid
    // suspended profile during the brief window before the first DB fetch.
    _ownProfileSubscription?.cancel();
    _ownProfileSubscription = SupabaseService.instance
        .getOwnProfileStream()
        .where((p) => p != null)
        .cast<UserModel>()
        .listen((profile) {
      if (mounted) setState(() => _ownProfile = profile);
    });

    // Re-trigger sign-in announcement check
    _signinCheckDone = false;
    if (_activeAnnouncements.isNotEmpty) {
      _signinCheckDone = true;
      _checkSignInAnnouncements();
    }

    // System warning notifications
    _systemAlertSubscription?.cancel();
    _systemAlertSubscription = SupabaseService.instance
        .getNotificationsStream()
        .map((list) => list.where((n) => n.type == 'system' && !n.isRead).toList())
        .listen((notifications) {
      if (notifications.isNotEmpty) {
        for (var n in notifications) {
          _showSystemWarningDialog(n);
        }
      }
    });
  }

  // ── Announcements ──────────────────────────────────────────────────────────
  void _onNewAnnouncement() {
    final ann = SupabaseService.newAnnouncementNotifier.value;
    if (ann == null || !mounted) return;
    _queueAnnouncement(ann);
  }

  void _queueAnnouncement(Map<String, dynamic> ann) {
    // Avoid duplicates in queue
    final id = ann['id']?.toString();
    if (id == null) return;
    if (_announcementQueue.any((a) => a['id']?.toString() == id)) return;
    
    _announcementQueue.add(ann);
    _processNextAnnouncement();
  }

  void _processNextAnnouncement() {
    if (_isShowingAnnouncement || _announcementQueue.isEmpty || !mounted) return;
    
    _isShowingAnnouncement = true;
    final ann = _announcementQueue.removeAt(0);
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted) _showAnnouncementPopup(ann);
    });
  }

  Future<void> _checkSignInAnnouncements() async {
    if (!mounted) return;
    final uid = AuthService.instance.currentUid;
    if (uid == null) return;
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final ann in _activeAnnouncements) {
      final id = ann['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final triggers = List<String>.from(ann['trigger_modes'] ?? []);
      bool shouldShow = false;

      if (triggers.contains('on_signin')) {
        // Reduced throttle to show on every session sign-in
        final lastShown = prefs.getInt('ann_signin_${uid}_$id') ?? 0;
        if (now - lastShown > const Duration(minutes: 5).inMilliseconds) {
          await prefs.setInt('ann_signin_${uid}_$id', now);
          shouldShow = true;
        }
      }
      if (!shouldShow && triggers.contains('on_signup')) {
        final shown = prefs.getBool('ann_signup_${uid}_$id') ?? false;
        if (!shown) {
          await prefs.setBool('ann_signup_${uid}_$id', true);
          shouldShow = true;
        }
      }
      if (shouldShow && mounted) {
        _queueAnnouncement(ann);
      }
    }
  }

  Future<void> _checkPeriodicAnnouncements() async {
    if (!mounted) return;
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final ann in _activeAnnouncements) {
      final id = ann['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final triggers = List<String>.from(ann['trigger_modes'] ?? []);
      final hasHourly = triggers.contains('hourly');
      final hasCustom = triggers.contains('custom');
      if (!hasHourly && !hasCustom) continue;
      final int intervalMs;
      if (hasCustom && ann['custom_interval_minutes'] != null) {
        intervalMs = (ann['custom_interval_minutes'] as int) * 60 * 1000;
      } else {
        intervalMs = 60 * 60 * 1000;
      }
      final lastShown = prefs.getInt('ann_periodic_$id') ?? 0;
      if (now - lastShown >= intervalMs) {
        await prefs.setInt('ann_periodic_$id', now);
        if (mounted) _queueAnnouncement(ann);
      }
    }
  }

  void _showAnnouncementPopup(Map<String, dynamic> ann) {
    if (!mounted) return;
    final title = ann['title'] as String?;
    final body = ann['body'] as String?;
    final imageUrl = ann['image_url'] as String?;
    final type = (ann['type'] as String?) ?? 'text';
    final showImage = (type == 'photo' || type == 'both') && imageUrl != null && imageUrl.isNotEmpty;
    final showText = (type == 'text' || type == 'both') &&
        ((title != null && title.isNotEmpty) || (body != null && body.isNotEmpty));

    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.78),
      barrierDismissible: true,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 64),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              decoration: BoxDecoration(
                color: AppColors.of(ctx).surface,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(color: Colors.black.withOpacity(0.22), blurRadius: 32, offset: const Offset(0, 8)),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showImage)
                    CachedNetworkImage(
                      imageUrl: imageUrl,
                      height: showText ? 210 : 340,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => Container(
                        height: showText ? 210 : 340,
                        color: AppColors.of(ctx).card,
                        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                      ),
                      errorWidget: (_, __, ___) => Container(
                        height: showText ? 210 : 340,
                        color: AppColors.of(ctx).card,
                        child: Icon(Icons.broken_image_outlined, color: AppColors.of(ctx).muted, size: 48),
                      ),
                    ),
                  if (showText)
                    Padding(
                      padding: EdgeInsets.fromLTRB(24, showImage ? 18 : 28, 24, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (title != null && title.isNotEmpty) ...[
                            Text(title, style: GoogleFonts.playfairDisplay(fontSize: 21, fontWeight: FontWeight.bold, color: AppColors.of(ctx).text, height: 1.25)),
                            if (body != null && body.isNotEmpty) const SizedBox(height: 10),
                          ],
                          if (body != null && body.isNotEmpty)
                            Text(body, style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(ctx).muted, height: 1.65)),
                          const SizedBox(height: 22),
                          SizedBox(
                            width: double.infinity,
                            child: TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              style: TextButton.styleFrom(
                                backgroundColor: AppConstants.inkColor,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              child: Text("Got It", style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Positioned(
              top: -14,
              right: -14,
              child: GestureDetector(
                onTap: () => Navigator.pop(ctx),
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: AppColors.of(ctx).surface,
                    shape: BoxShape.circle,
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10)],
                  ),
                  child: Icon(Icons.close_rounded, size: 22, color: AppColors.of(ctx).ink),
                ),
              ),
            ),
          ],
        ),
      ),
    ).then((_) {
      _isShowingAnnouncement = false;
      _processNextAnnouncement();
    });
  }

  // ── System warning dialog (warn notification) ─────────────────────────────
  void _showSystemWarningDialog(NotificationModel notification) {
    if (!mounted) return;
    final content = notification.content ?? "You have a new administrative update.";
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => WillPopScope(
        onWillPop: () async => false,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          title: Row(
            children: [
              Icon(Icons.security, color: AppColors.of(context).ink),
              const SizedBox(width: 12),
              Text("OFFICIAL NOTICE", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 18, color: AppColors.of(context).text)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(content, style: GoogleFonts.dmSans(fontSize: 15, color: AppColors.of(context).text)),
              const SizedBox(height: 24),
              Text("Note: Continued violations may result in account suspension.",
                  style: TextStyle(fontSize: 11, color: AppColors.of(context).muted, fontStyle: FontStyle.italic)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                SupabaseService.instance.markNotificationAsRead(notification.id);
                Navigator.pop(context);
              },
              style: TextButton.styleFrom(
                backgroundColor: AppConstants.inkColor,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text("I UNDERSTAND", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _checkOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('onboardingComplete') == true) return;
    final complete = await SupabaseService.instance.isOnboardingComplete();
    if (complete) {
      await prefs.setBool('onboardingComplete', true);
      return;
    }
    if (!mounted) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const ProfileInfoScreen()));
  }

  Widget _buildScreenForIndex(int index) {
    switch (index) {
      case 0: return const HomeFeedScreen();
      case 1: return const AudioFeedScreen();
      case 3: return const CommunityScreen();
      case 4: return const ProfileScreen();
      default: return const SizedBox.shrink();
    }
  }

  Widget _getScreen(int index) =>
      _screenCache.putIfAbsent(index, () => _buildScreenForIndex(index));

  void _onItemTapped(int index) {
    if (index == 2) {
      final profile = AuthService.instance.currentProfile;
      if (profile != null && profile.isBlocked) {
        String message = "Your account is temporarily restricted.";
        if (profile.blockedUntil != null) {
          final remaining = profile.blockedUntil!.difference(DateTime.now());
          if (!remaining.isNegative) {
            final days = remaining.inDays;
            final hours = remaining.inHours % 24;
            message += " Access will be restored in ${days > 0 ? '$days d ' : ''}$hours h.";
          }
        }
        showModalBottomSheet(
          context: context,
          backgroundColor: Colors.transparent,
          builder: (context) => Container(
            decoration: BoxDecoration(
              color: AppColors.of(context).surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
            ),
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.block_rounded, color: Colors.red, size: 48),
                const SizedBox(height: 16),
                Text("Action Restricted", style: GoogleFonts.playfairDisplay(fontSize: 24, fontWeight: FontWeight.bold, color: AppColors.of(context).text)),
                const SizedBox(height: 12),
                Text(message, textAlign: TextAlign.center, style: GoogleFonts.dmSans(color: AppColors.of(context).muted)),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.inkColor,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    minimumSize: const Size(double.infinity, 50),
                  ),
                  child: const Text("UNDERSTOOD", style: TextStyle(color: Colors.white)),
                ),
              ],
            ),
          ),
        );
        return;
      }
      _showCreateChoice();
      return;
    }
    setState(() {
      _visitedTabs.add(index);
      _selectedIndex = index;
    });
    if (index == 4) ProfileScreen.profileRefreshNotifier.value++;
  }

  void _showCreateChoice() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const CreateChoiceSheet(),
    );
  }

  // ── Account restriction overlay ───────────────────────────────────────────
  bool _isRestricted(UserModel? p) {
    if (p == null) return false;
    if (p.isBlockedByAdmin) return true;
    if (p.status == 'suspended') return true;
    if (p.blockedUntil != null && p.blockedUntil!.isAfter(DateTime.now())) return true;
    return false;
  }

  Widget _buildAccountRestrictedOverlay(UserModel profile) {
    final isSuspended = profile.status == 'suspended';
    final reason = profile.blockReason;
    final expiry = profile.blockedUntil;

    final Color accentColor = isSuspended ? const Color(0xFFE53935) : const Color(0xFFFF8F00);
    final IconData statusIcon = isSuspended ? Icons.gavel_rounded : Icons.lock_clock_rounded;
    final String title = isSuspended ? 'Account Suspended' : 'Account Restricted';
    final String subtitle = isSuspended
        ? 'Your account has been permanently suspended by the moderation team due to violations of our community guidelines.'
        : 'Your account has been temporarily restricted by the moderation team.';

    return Positioned.fill(
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                AppConstants.inkColor,
                const Color(0xFF0D0D1A),
              ],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                children: [
                  const SizedBox(height: 24),

                  // App identity
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.auto_stories_rounded, color: Colors.white24, size: 18),
                      const SizedBox(width: 8),
                      Text(
                        AppConstants.appNameEnglish,
                        style: GoogleFonts.playfairDisplay(
                          fontSize: 16,
                          color: Colors.white38,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),

                  const Spacer(),

                  // Status icon
                  Container(
                    padding: const EdgeInsets.all(28),
                    decoration: BoxDecoration(
                      color: accentColor.withOpacity(0.12),
                      shape: BoxShape.circle,
                      border: Border.all(color: accentColor.withOpacity(0.25), width: 1.5),
                    ),
                    child: Icon(statusIcon, size: 60, color: accentColor),
                  ),
                  const SizedBox(height: 32),

                  // Title
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Subtitle
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(
                      fontSize: 14,
                      color: Colors.white60,
                      height: 1.65,
                    ),
                  ),

                  // Reason box
                  if (reason != null && reason.isNotEmpty) ...[
                    const SizedBox(height: 28),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.05),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: accentColor.withOpacity(0.2), width: 1),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.info_outline_rounded, size: 13, color: accentColor),
                              const SizedBox(width: 6),
                              Text(
                                'REASON FOR ACTION',
                                style: GoogleFonts.dmSans(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: accentColor,
                                  letterSpacing: 1.2,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            reason,
                            style: GoogleFonts.dmSans(fontSize: 14, color: Colors.white70, height: 1.55),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Expiry badge (temporary blocks only)
                  if (!isSuspended && expiry != null && expiry.isAfter(DateTime.now())) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.orange.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: Colors.orange.withOpacity(0.2)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.timer_outlined, size: 15, color: Colors.orange),
                          const SizedBox(width: 8),
                          Text(
                            'Access restores ${_formatBlockExpiry(expiry)}',
                            style: GoogleFonts.dmSans(fontSize: 13, color: Colors.orange, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const Spacer(),

                  // Contact line
                  Text(
                    'If you believe this is a mistake, contact us at:',
                    style: GoogleFonts.dmSans(fontSize: 12, color: Colors.white30),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'support@shabdka.com',
                    style: GoogleFonts.dmSans(fontSize: 13, color: Colors.white54, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 24),

                  // Sign out
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await AuthService.instance.signOut();
                        if (!mounted) return;
                        await SharedPreferences.getInstance()
                            .then((p) => p.remove('onboardingComplete'));
                        Navigator.of(context).pushNamedAndRemoveUntil('/auth', (r) => false);
                      },
                      icon: const Icon(Icons.logout_rounded, color: Colors.white54, size: 18),
                      label: Text('Sign Out', style: GoogleFonts.dmSans(color: Colors.white54, fontSize: 15, fontWeight: FontWeight.w600)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: Colors.white.withOpacity(0.18)),
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatBlockExpiry(DateTime expiry) {
    final diff = expiry.difference(DateTime.now());
    if (diff.inDays > 0) return 'in ${diff.inDays} day${diff.inDays > 1 ? 's' : ''}';
    if (diff.inHours > 0) return 'in ${diff.inHours} hour${diff.inHours > 1 ? 's' : ''}';
    if (diff.inMinutes > 0) return 'in ${diff.inMinutes} minute${diff.inMinutes > 1 ? 's' : ''}';
    return 'very soon';
  }

  // ── Revision 6 — glass bottom bar building blocks ──────────────────────────

  /// Animated tab item: the icon sits inside a pill that fades/scales in when
  /// the tab is selected (filled icon + ink-tinted pill). Fully theme-aware.
  Widget _glassNavItem(
      AppColors col, bool isDark, int index,
      IconData icon, IconData activeIcon, String label) {
    final selected = _selectedIndex == index;
    final accent = col.ink;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _onItemTapped(index),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.symmetric(
                  horizontal: selected ? 14 : 0,
                  vertical: selected ? 5 : 0,
                ),
                decoration: BoxDecoration(
                  color: selected
                      ? accent.withValues(alpha: isDark ? 0.22 : 0.12)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Icon(
                  selected ? activeIcon : icon,
                  size: selected ? 21 : 20,
                  color: selected ? accent : col.muted.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                  fontSize: 9,
                  letterSpacing: 0.5,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  color: selected ? accent : col.muted.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Center Create orb — ink gradient with a gold ring and a soft glow.
  Widget _glassCreateButton(AppColors col) {
    return Expanded(
      child: Center(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _onItemTapped(2),
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [AppConstants.ink2Color, AppConstants.inkColor],
              ),
              border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.85),
                width: 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: col.ink.withValues(alpha: 0.4),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: const Icon(Icons.add_rounded, color: Colors.white, size: 28),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final restricted = _isRestricted(_ownProfile);

    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        if (restricted) return; // back button does nothing when restricted
        if (_selectedIndex != 0) {
          setState(() => _selectedIndex = 0);
        } else {
          await SystemNavigator.pop();
        }
      },
      child: Stack(
        children: [
          // ── Main app (tap-blocked when restricted) ─────────────────────
          AbsorbPointer(
            absorbing: restricted,
            child: Scaffold(
              body: Stack(
                children: [0, 1, 3, 4].map((i) => Offstage(
                  offstage: _selectedIndex != i,
                  child: _visitedTabs.contains(i)
                      ? _getScreen(i)
                      : const SizedBox.shrink(),
                )).toList(),
              ),
              bottomNavigationBar: Builder(builder: (context) {
                final col = AppColors.of(context);
                final isDark = Theme.of(context).brightness == Brightness.dark;
                // Revision 6 — GLASS bottom bar: frosted translucent fill,
                // gold→ink hairline, soft top shadow and animated pill icons.
                // The center Create button is a floating ink-gradient orb with
                // a gold ring. Fully theme-aware (light + dark).
                return Container(
                  decoration: BoxDecoration(
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.08),
                        blurRadius: 26,
                        offset: const Offset(0, -8),
                      ),
                    ],
                  ),
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                      child: Container(
                        color: (isDark ? col.surface : Colors.white).withValues(alpha: isDark ? 0.84 : 0.80),
                        child: SafeArea(
                          top: false,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Gold → ink hairline on the top edge.
                              Container(
                                height: 1,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      Colors.transparent,
                                      AppConstants.goldColor.withValues(alpha: 0.55),
                                      col.ink.withValues(alpha: 0.45),
                                      Colors.transparent,
                                    ],
                                    stops: const [0.0, 0.35, 0.65, 1.0],
                                  ),
                                ),
                              ),
                              Container(
                                height: 66,
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                child: Row(
                                  children: [
                                    _glassNavItem(col, isDark, 0, Icons.home_outlined, Icons.home_rounded, 'HOME'),
                                    _glassNavItem(col, isDark, 1, Icons.mic_none_outlined, Icons.mic_rounded, 'AUDIO'),
                                    _glassCreateButton(col),
                                    _glassNavItem(col, isDark, 3, Icons.group_outlined, Icons.group_rounded, 'COMMUNITY'),
                                    _glassNavItem(col, isDark, 4, Icons.person_outline_rounded, Icons.person_rounded, 'PROFILE'),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),

          // ── Restriction overlay — appears/disappears in real-time ──────
          if (restricted && _ownProfile != null)
            _buildAccountRestrictedOverlay(_ownProfile!),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _systemAlertSubscription?.cancel();
    _ownProfileSubscription?.cancel();
    _announcementSubscription?.cancel();
    _announcementTimer?.cancel();
    AuthService.instance.profileNotifier.removeListener(_handleProfileLoaded);
    SupabaseService.newAnnouncementNotifier.removeListener(_onNewAnnouncement);
    SupabaseService.tabSwitchNotifier.removeListener(_onTabSwitch);
    super.dispose();
  }
}
