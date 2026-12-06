import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wallpapers_admin_page.dart';
import '../../models/user_model.dart';
import '../../services/auth_service.dart';
import '../../models/post_model.dart';
import '../../models/admin_models.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/time_util.dart';
import '../../utils/image_util.dart';
import '../../screens/post_detail_screen.dart';
import '../../screens/admin/competitions_admin_page.dart';
import '../../screens/admin/monthly_awards_admin_page.dart';
import '../../screens/admin/certificates_admin_page.dart';
import '../../screens/admin/age_review_admin_page.dart'; // Task 54
import '../../screens/admin/bgm_admin_page.dart'; // Task 55 — admin-managed BGM
// Shabdika 3.0 — coin economy admin sections
import '../../screens/admin/coin_store_admin_page.dart';
import '../../screens/admin/boost_plans_admin_page.dart';
import '../../screens/admin/withdrawals_admin_page.dart';
import '../../screens/admin/shop_products_admin_page.dart';
// Shabdika 3.0 phase 2 — premium admin sections (wave 2)
import '../../screens/admin/gold_admin_page.dart';
import '../../screens/admin/subscriptions_admin_page.dart';
import '../../screens/admin/restriction_admin_page.dart';
import '../../screens/admin/support_admin_page.dart';
import '../../screens/admin/growth_admin_page.dart';
import '../../screens/admin/blue_tick_admin_page.dart';
import '../../screens/admin/live_admin_page.dart';

class AdminDashboardScreen extends StatefulWidget {
  final bool isSuperAdmin;
  final List<String> roles;
  final String? adminName;

  /// Task 64 — 'admin' (blue tick + Shabdika logo) or 'moderator'
  /// (green tick). Moderators get a green-accented session limited to the
  /// access boxes ticked at creation time.
  final String staffKind;

  const AdminDashboardScreen({
    super.key,
    this.isSuperAdmin = true,
    this.roles = const [],
    this.adminName,
    this.staffKind = 'admin',
  });

  @override
  State<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

enum AdminPage { overview, reports, users, challenges, adminManagement, evergreen, content, announcements, sendNotification, topUsers, competitions, monthlyAwards, certificates, ageReview, bgm, wallpapers, coinStore, boostPlans, withdrawals, shopProducts, goldAdmin, subscriptions, restrictions, support, blueTick, growth, liveAdmin }

/// Task 64 — human-readable labels for the staff access grid. Whatever is
/// ticked is exactly what that admin/moderator can open in the dashboard.
const Map<String, String> kStaffRoleLabels = {
  'overview': 'Overview & Stats',
  'reports': 'Reports',
  'verifications': 'Verifications',
  'users': 'Manage Users',
  'challenges': 'Challenges',
  'evergreen': 'Evergreen Posts',
  'announcements': 'Announcements',
};

class _AdminDashboardScreenState extends State<AdminDashboardScreen> {
  final _supabaseService = SupabaseService.instance;
  // Session guard — without a live Supabase session every admin RPC/RLS call
  // runs as anon and fails with misleading "Not authenticated" /
  // "Only platform admins" / RLS errors. Show a clear recovery screen instead.
  bool _sessionMissing = false;
  AdminPage _currentPage = AdminPage.overview;
  // Task 67 — back button must go BACK through opened pages, never exit the
  // app. Every page opened from the drawer/quick-actions lands here.
  final List<AdminPage> _pageHistory = [];
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _userSearchController = TextEditingController();
  String _userFilter = 'All';
  // Task 41 — Reels & Photos page filter (All / Reels / Photos).
  String _contentFilter = 'All';

  // Pre-loaded data — all streams subscribed at initState so every tab is instant
  Map<String, dynamic> _stats = const {'totalUsers': 0, 'totalPosts': 0, 'pendingReports': 0, 'verifiedUsers': 0};
  List<PostReport> _reports = const [];
  List<Map<String, dynamic>> _staffAdmins = const [];
  List<PostModel> _evergreenPosts = const [];
  List<CommunityChallenge> _challenges = const [];
  List<Announcement> _announcements = const [];
  List<PostModel> _allPosts = const [];
  final Set<String> _selectedPostIds = {};
  final Map<String, UserModel> _localUserUpdates = {};
  final List<StreamSubscription<dynamic>> _subs = [];
  Stream<List<UserModel>>? _userStream;

  // Send Notification feature
  final TextEditingController _notifUserSearchCtrl = TextEditingController();
  Stream<List<UserModel>>? _notifUserStream;
  List<Map<String, dynamic>> _notifTemplates = [];

  // Top Users feature
  String _topUsersFilter = 'week';
  String _topUsersMetric = 'posts'; // 'posts' | 'likes' | 'comments'
  DateTimeRange? _topUsersCustomRange;
  List<Map<String, dynamic>> _topUsers = [];
  bool _topUsersLoading = false;

  bool get _isSuperAdmin => widget.isSuperAdmin;
  // Task 64 — moderators get a green-accented session.
  bool get _isModeratorSession => !_isSuperAdmin && widget.staffKind == 'moderator';
  Color get _staffAccent => _isModeratorSession ? Colors.green.shade600 : AppConstants.goldColor;
  bool _hasRole(String role) => _isSuperAdmin || widget.roles.contains(role);

  @override
  void initState() {
    super.initState();
    if (Supabase.instance.client.auth.currentSession == null) {
      // Task 68 — zombie-admin protection: the boot flow can keep the UI
      // reachable even when the stored session died (e.g. a refresh failure
      // on an older build). Block the dashboard instead of letting every
      // admin action fail as anon.
      _sessionMissing = true;
      return;
    }
    _subs.add(_supabaseService.getAdminStatsStream().listen((d) { if (mounted) setState(() => _stats = d); }));
    _subs.add(_supabaseService.getPendingReportsStream().listen((d) { if (mounted) setState(() => _reports = d); }));
    _subs.add(_supabaseService.getStaffAdminsStream().listen((d) { if (mounted) setState(() => _staffAdmins = d); }));
    _subs.add(_supabaseService.getEvergreenPostsStream().listen((d) { if (mounted) setState(() => _evergreenPosts = d); }));
    _subs.add(_supabaseService.getChallengesStream()
        .map((list) => list.map((m) => CommunityChallenge.fromSupabase(m)).toList())
        .listen((d) { if (mounted) setState(() => _challenges = d); }));
    _subs.add(_supabaseService.getAnnouncementsStream()
        .map((list) => list.map((m) => Announcement.fromMap(m)).toList())
        .listen((d) { if (mounted) setState(() => _announcements = d); }));
    _subs.add(_supabaseService.getAllPostsForAdminStream()
        .listen((d) { if (mounted) setState(() => _allPosts = d); }));
    _refreshUserStream();
    _refreshNotifUserStream();
    _loadNotificationTemplates();
  }

  void _refreshNotifUserStream() {
    setState(() {
      _notifUserStream = _supabaseService.getUsersStream(
        searchQuery: _notifUserSearchCtrl.text,
        filter: 'All',
      );
    });
  }

  Future<void> _loadNotificationTemplates() async {
    final templates = await _supabaseService.getNotificationTemplates();
    if (mounted) setState(() => _notifTemplates = templates);
  }

  void _refreshUserStream() {
    setState(() {
      _userStream = _supabaseService.getUsersStream(
        searchQuery: _userSearchController.text,
        filter: _userFilter,
      );
    });
  }

  @override
  void dispose() {
    for (final s in _subs) { s.cancel(); }
    _userSearchController.dispose();
    _notifUserSearchCtrl.dispose();
    _sectionSearchCtrl.dispose();
    super.dispose();
  }

  /// Task 67 — smart back: drawer open → close it; a sub-page is open →
  /// return to the previous page; at the dashboard root → leave the admin
  /// screen (normal navigation). NEVER kills the app (the old
  /// SystemNavigator.pop() behaviour).
  void _handleAdminBack() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return;
    }
    if (_pageHistory.isNotEmpty && mounted) {
      setState(() => _currentPage = _pageHistory.removeLast());
      return;
    }
    Navigator.of(context).pop();
  }

  /// Task 67 — central page opener so every entry point records history.
  void _openAdminPage(AdminPage page) {
    if (page == _currentPage) return;
    setState(() {
      _pageHistory.add(_currentPage);
      _currentPage = page;
    });
  }

  Future<void> _relogin() async {
    // Clean any dead state, then land the user on the login screen.
    try { await AuthService.instance.signOut(); } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('isLoggedIn', false);
    } catch (_) {}
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/auth', (route) => false);
  }

  Widget _sessionExpiredScreen() {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.lock_clock_rounded, size: 72, color: AppConstants.goldColor),
                const SizedBox(height: 20),
                Text(
                  'Session expired',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: col.text),
                ),
                const SizedBox(height: 10),
                Text(
                  'Your login session is no longer active, so admin actions cannot be verified.\n\nPlease log in again with your admin account to continue.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(fontSize: 14.5, height: 1.5, color: col.subtext),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _relogin,
                    icon: const Icon(Icons.login_rounded, size: 20),
                    label: Text('Log in again', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_sessionMissing) return _sessionExpiredScreen();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleAdminBack();
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: AppColors.of(context).bg,
        appBar: AppBar(
          // Task 67 — a real back arrow while a sub-page is open; the
          // hamburger returns at the dashboard root.
          leading: _pageHistory.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                  tooltip: 'Back',
                  onPressed: _handleAdminBack,
                )
              : null,
          title: Text(
            _getPageTitle(),
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 0.3),
          ),
          // Task 64 — premium slate header: ink gradient with a staff hairline.
          flexibleSpace: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: _isModeratorSession
                    ? [const Color(0xFF12261B), AppConstants.inkColor]
                    : [AppConstants.inkColor, const Color(0xFF321B49)],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              ),
            ),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: Container(height: 2, color: _staffAccent.withValues(alpha: 0.85)),
          ),
          elevation: 0,
          actions: [
            if (_isSuperAdmin)
              IconButton(
                icon: const Icon(Icons.pin_rounded, color: Colors.white),
                tooltip: 'Change PIN',
                onPressed: _showChangeSuperAdminPin,
              ),
            // Task 48: share-landing download-button links (Play/App Store).
            if (_isSuperAdmin)
              IconButton(
                icon: const Icon(Icons.storefront_rounded, color: Colors.white),
                tooltip: 'Store Links',
                onPressed: _showStoreLinks,
              ),
          ],
        ),
        drawer: _buildAdminDrawer(),
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: _buildCurrentPage(),
        ),
      ),
    );
  }

  void _handleLogout() async {
    await AuthService.instance.signOut();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/auth', (route) => false);
  }

  String _getPageTitle() {
    switch (_currentPage) {
      case AdminPage.overview: return "Dashboard";
      case AdminPage.reports: return "Reports";
      case AdminPage.users: return "Users";
      case AdminPage.challenges: return "Challenges";
      case AdminPage.adminManagement: return "Admin Management";
      case AdminPage.evergreen: return "Evergreen Posts";
      case AdminPage.content: return "Bytes & Photos";
      case AdminPage.announcements: return "Announcements";
      case AdminPage.sendNotification: return "Send Notification";
      case AdminPage.topUsers: return "Top Users";
      case AdminPage.competitions: return "Competitions & Certificates";
      case AdminPage.monthlyAwards: return "Monthly Awards";
      case AdminPage.certificates: return "Certificates";
      case AdminPage.ageReview: return "Age-Restricted Review";
      case AdminPage.bgm: return "Background Music";
      case AdminPage.wallpapers: return "Mood Wallpapers";
      case AdminPage.coinStore: return "Coin Store Management";
      case AdminPage.boostPlans: return "Boost Plans";
      case AdminPage.withdrawals: return "Withdrawals & Earnings";
      case AdminPage.shopProducts: return "Shop Products";
      case AdminPage.goldAdmin: return "Shabdika Gold";
      case AdminPage.subscriptions: return "Subscription Management";
      case AdminPage.restrictions: return "Restriction Management";
      case AdminPage.support: return "Customer Support";
      case AdminPage.blueTick: return "Blue Tick Verification";
      case AdminPage.growth: return "Growth & Earnings";
      case AdminPage.liveAdmin: return "Shabdika Podcast";
    }
  }

  Widget _buildAdminDrawer() {
    final label = _isSuperAdmin
        ? "Super Admin"
        : (widget.adminName ?? (_isModeratorSession ? "Moderator" : "Staff Admin"));
    final subtitle = _isSuperAdmin
        ? "Full Access"
        : (_isModeratorSession ? "Moderator · " : "") + "Access: ${widget.roles.isEmpty ? 'None' : widget.roles.join(', ')}";
    return Drawer(
      backgroundColor: AppColors.of(context).surface,
      child: Material(
        color: AppColors.of(context).surface,
        child: Column(
        children: [
          UserAccountsDrawerHeader(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: _isModeratorSession
                    ? [const Color(0xFF12261B), const Color(0xFF1E4D33)]
                    : [AppConstants.inkColor, const Color(0xFF3A2150)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            accountName: Text(label, style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 18)),
            accountEmail: Text(subtitle, style: GoogleFonts.dmSans(fontSize: 11.5)),
            currentAccountPicture: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: _staffAccent, width: 2),
              ),
              child: CircleAvatar(
                backgroundColor: AppConstants.inkColor,
                child: Icon(
                  _isSuperAdmin
                      ? Icons.security_rounded
                      : (_isModeratorSession ? Icons.verified_user_rounded : Icons.badge_rounded),
                  color: _staffAccent,
                  size: 32,
                ),
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  _buildDrawerItem(AdminPage.overview, Icons.dashboard_rounded, "Overview"),
                  if (_hasRole('reports'))
                    _buildDrawerItem(AdminPage.reports, Icons.flag_rounded, "Reports"),
                  if (_hasRole('users'))
                    _buildDrawerItem(AdminPage.users, Icons.people_alt_rounded, "User Management"),
                  if (_hasRole('challenges'))
                    _buildDrawerItem(AdminPage.challenges, Icons.emoji_events_rounded, "Challenges"),
                  if (_isSuperAdmin)
                    _buildDrawerItem(AdminPage.adminManagement, Icons.manage_accounts_rounded, "Admin Management"),
                  _buildDrawerItem(AdminPage.evergreen, Icons.auto_awesome_rounded, "Evergreen Posts"),
                  _buildDrawerItem(AdminPage.content, Icons.movie_filter_rounded, "Bytes & Photos"),
                  _buildDrawerItem(AdminPage.announcements, Icons.campaign_rounded, "Announcements"),
                  if (_isSuperAdmin || _hasRole('users'))
                    _buildDrawerItem(AdminPage.sendNotification, Icons.notifications_active_rounded, "Send Notification"),
                  if (_isSuperAdmin || _hasRole('users'))
                    _buildDrawerItem(AdminPage.topUsers, Icons.leaderboard_rounded, "Top Users"),
                    _buildDrawerSectionHeader("Subscriptions"),
                    // Shabdika 3.0 phase 2 — subscriptions
                    _buildDrawerItem(AdminPage.goldAdmin, Icons.workspace_premium_rounded, "Shabdika Gold"),
                    _buildDrawerItem(AdminPage.subscriptions, Icons.card_giftcard_rounded, "Subscription Management"),
                    _buildDrawerSectionHeader("Economy"),
                    // Shabdika 3.0 — coin economy management
                    _buildDrawerItem(AdminPage.coinStore, Icons.monetization_on_rounded, "Coin Store Management"),
                    _buildDrawerItem(AdminPage.boostPlans, Icons.rocket_launch_rounded, "Boost Plans"),
                    _buildDrawerItem(AdminPage.withdrawals, Icons.request_quote_rounded, "Withdrawals & Earnings"),
                    _buildDrawerItem(AdminPage.shopProducts, Icons.storefront_rounded, "Shop Products"),
                    _buildDrawerSectionHeader("Growth"),
                    _buildDrawerItem(AdminPage.growth, Icons.trending_up_rounded, "Growth & Earnings"),
                    // Shabdika 3.0 — Live management
                    _buildDrawerItem(AdminPage.liveAdmin, Icons.sensors_rounded, "Shabdika Podcast"),
                    _buildDrawerSectionHeader("Verification & Safety"),
                    _buildDrawerItem(AdminPage.blueTick, Icons.verified_rounded, "Blue Tick Verification"),
                    // Task 54 — age-restricted post review queue (all admins)
                    _buildDrawerItem(AdminPage.ageReview, Icons.no_adult_content_outlined, "Age-Restricted Review"),
                    _buildDrawerItem(AdminPage.restrictions, Icons.block_rounded, "Restriction Management"),
                    _buildDrawerItem(AdminPage.certificates, Icons.card_membership_rounded, "Certificates"),
                    _buildDrawerItem(AdminPage.monthlyAwards, Icons.emoji_events_rounded, "Monthly Awards"),
                    _buildDrawerSectionHeader("Community"),
                    _buildDrawerItem(AdminPage.support, Icons.support_agent_rounded, "Customer Support"),
                    _buildDrawerItem(AdminPage.competitions, Icons.workspace_premium_rounded, "Competitions & Certificates"),
                    // Task 55 — admin-managed background music library
                    _buildDrawerItem(AdminPage.bgm, Icons.library_music_rounded, "Background Music"),
                    // Task 66 — admin-managed mood wallpapers (poetry editor)
                    _buildDrawerItem(AdminPage.wallpapers, Icons.wallpaper_rounded, "Mood Wallpapers"),
                ],
              ),
            ),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout_rounded, color: Colors.red),
            title: Text("Logout", style: GoogleFonts.dmSans(color: Colors.red, fontWeight: FontWeight.bold)),
            onTap: () async {
              if (_isSuperAdmin) {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text('Confirm Logout', style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
                    content: const Text('Are you sure you want to log out of the super admin panel?'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Logout', style: TextStyle(color: Colors.red)),
                      ),
                    ],
                  ),
                );
                if (confirmed != true) return;
              }
              _handleLogout();
            },
          ),
          const SizedBox(height: 16),
        ],
      ),
    ));
  }

  Widget _buildDrawerItem(AdminPage page, IconData icon, String label) {
    final isSelected = _currentPage == page;
    int? count;
    if (page == AdminPage.reports) count = _stats['pendingReports'] as int?;

    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: isSelected ? _staffAccent.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, color: isSelected ? _staffAccent : AppColors.of(context).muted, size: 20),
      ),
      title: Row(
        children: [
          Text(label, style: GoogleFonts.dmSans(
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? _staffAccent : AppColors.of(context).text,
          )),
          if (count != null && count > 0) ...[
            const SizedBox(width: 8),

            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(10)),
              child: Text("$count", style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
            ),
          ],
        ],
      ),
      selected: isSelected,
      onTap: () {
        _openAdminPage(page); // Task 67 — records back history
        Navigator.pop(context);
      },
    );
  }

  /// Phase 2 — small uppercase group label inside the drawer.
  Widget _buildDrawerSectionHeader(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
      child: Text(
        label.toUpperCase(),
        style: GoogleFonts.dmSans(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.2,
          color: AppColors.of(context).muted.withValues(alpha: 0.75),
        ),
      ),
    );
  }

  Widget _buildCurrentPage() {
    switch (_currentPage) {
      case AdminPage.overview: return _buildOverviewTab();
      case AdminPage.reports: return _buildReportsTab();
      case AdminPage.users: return _buildUsersTab();
      case AdminPage.challenges: return _buildChallengesTab();
      case AdminPage.adminManagement: return _buildAdminManagementTab();
      case AdminPage.evergreen: return _buildEvergreenTab();
      case AdminPage.content: return _buildContentTab();
      case AdminPage.announcements: return _buildAnnouncementsTab();
      case AdminPage.sendNotification: return _buildSendNotificationPage();
      case AdminPage.topUsers:
        if (_topUsers.isEmpty && !_topUsersLoading) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _loadTopUsers());
        }
        return _buildTopUsersPage();
      case AdminPage.competitions:
        return const CompetitionsAdminPage();
      case AdminPage.monthlyAwards:
        return const MonthlyAwardsAdminPage();
      case AdminPage.certificates:
        return const CertificatesAdminPage();
      case AdminPage.ageReview:
        return const AgeReviewAdminPage();
      case AdminPage.bgm:
        return const BgmAdminPage();
      case AdminPage.wallpapers:
        return const WallpapersAdminPage();
      case AdminPage.coinStore:
        return const CoinStoreAdminPage();
      case AdminPage.boostPlans:
        return const BoostPlansAdminPage();
      case AdminPage.withdrawals:
        return const WithdrawalsAdminPage();
      case AdminPage.shopProducts:
        return const ShopProductsAdminPage();
      // Shabdika 3.0 phase 2 — premium admin sections
      case AdminPage.goldAdmin:
        return const GoldAdminPage();
      case AdminPage.subscriptions:
        return const SubscriptionsAdminPage();
      case AdminPage.restrictions:
        return const RestrictionAdminPage();
      case AdminPage.support:
        return const SupportAdminPage();
      case AdminPage.blueTick:
        return const BlueTickAdminPage();
      case AdminPage.growth:
        return const GrowthAdminPage();
      // Shabdika 3.0 — Live management (sessions, recordings, YouTube)
      case AdminPage.liveAdmin:
        return const LiveAdminPage();
    }
  }

  // ── Task 64 — premium staff management (admins + moderators) ──────────────
  Widget _buildAdminManagementTab() {
    final col = AppColors.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Staff Team', style: GoogleFonts.playfairDisplay(fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
                    Text('Admins wear the blue tick + Shabdika logo, moderators the green tick.',
                        style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: _buildStaffCreateButton(
                  label: 'Add Admin',
                  icon: Icons.admin_panel_settings_rounded,
                  color: AppConstants.inkColor,
                  onTap: () => _showAddStaffDialog('admin'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildStaffCreateButton(
                  label: 'Create Moderator',
                  icon: Icons.verified_user_rounded,
                  color: Colors.green.shade700,
                  onTap: () => _showAddStaffDialog('moderator'),
                ),
              ),
            ],
          ),
        ),
        // Task 69 — promote someone who ALREADY has an app account. The admin
        // searches registered users by name/username/email and grants the
        // admin or moderator role; that person then logs into the staff
        // dashboard with Google or their normal app email + password.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: SizedBox(
            width: double.infinity,
            child: _buildStaffCreateButton(
              label: 'Promote Registered User',
              icon: Icons.person_search_rounded,
              color: AppConstants.goldColor,
              onTap: _showPromoteUserDialog,
            ),
          ),
        ),
        if (_isSuperAdmin)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _showChangeSuperAdminPin,
                icon: const Icon(Icons.pin_rounded, size: 18),
                label: const Text('Change Super Admin PIN'),
                style: OutlinedButton.styleFrom(foregroundColor: AppConstants.inkColor, side: BorderSide(color: col.border)),
              ),
            ),
          ),
        Expanded(
          child: _staffAdmins.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.manage_accounts_rounded, size: 56, color: col.muted.withValues(alpha: 0.35)),
                      const SizedBox(height: 12),
                      Text('No staff members yet.', style: GoogleFonts.dmSans(color: col.muted)),
                      const SizedBox(height: 4),
                      Text('Add an admin or create a moderator to get started.',
                          style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted.withValues(alpha: 0.7))),
                    ],
                  ),
                )
              : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                itemCount: _staffAdmins.length,
                itemBuilder: (ctx, i) {
                  final a = _staffAdmins[i];
                  final roles = List<String>.from(a['roles'] ?? []);
                  final isActive = a['is_active'] == true;
                  // Task 64 — kind-aware chips: admin → ink/blue, moderator → green.
                  final kind = (a['kind'] as String?) ?? 'admin';
                  final isMod = kind == 'moderator';
                  final accent = isMod ? Colors.green.shade600 : AppConstants.inkColor;
                  final roleNames = roles
                      .map((r) => kStaffRoleLabels[r] ?? r)
                      .join(', ');
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: col.card,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: col.border, width: 0.8),
                      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 4))],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          CircleAvatar(
                            radius: 22,
                            backgroundColor: isActive ? accent.withValues(alpha: 0.14) : Colors.grey.withValues(alpha: 0.2),
                            child: Icon(
                              isMod ? Icons.verified_user_rounded : Icons.admin_panel_settings_rounded,
                              color: isActive ? accent : Colors.grey,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(a['name'] ?? '', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14.5, color: col.text), overflow: TextOverflow.ellipsis),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(Icons.verified, color: isMod ? Colors.green.shade600 : Colors.blue, size: 16),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: Text(
                                        isMod ? 'MODERATOR' : 'ADMIN',
                                        style: GoogleFonts.dmSans(fontSize: 8.5, fontWeight: FontWeight.bold, letterSpacing: 0.8, color: accent),
                                      ),
                                    ),
                                    if (!isActive) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(color: Colors.grey.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(20)),
                                        child: Text('INACTIVE', style: GoogleFonts.dmSans(fontSize: 8.5, fontWeight: FontWeight.bold, letterSpacing: 0.8, color: Colors.grey.shade600)),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(a['email'] ?? '', style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted), overflow: TextOverflow.ellipsis),
                                const SizedBox(height: 3),
                                Text(
                                  'Access: ${roleNames.isEmpty ? 'None' : roleNames}',
                                  style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted.withValues(alpha: 0.85)),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          PopupMenuButton<String>(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            onSelected: (value) async {
                              if (value == 'edit') _showEditRolesDialog(a);
                              if (value == 'toggle') {
                                // Task 68 — RPC-backed so it works from ANY
                                // signed-in account + instant badge sync.
                                try {
                                  await _supabaseService.toggleStaffAdminActive(a['id'], !isActive);
                                  if (mounted) {
                                    _snack(isActive
                                        ? '${a['name'] ?? 'Staff'} deactivated — their tick is removed.'
                                        : '${a['name'] ?? 'Staff'} activated — their tick is back.');
                                  }
                                } catch (_) {
                                  if (mounted) _snack('Could not update this staff member. Please try again.');
                                }
                              }
                              if (value == 'delete') {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                                    title: Text(isMod ? 'Remove Moderator' : 'Delete Admin', style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
                                    content: Text('Remove ${a['name']} as a ${isMod ? 'moderator' : 'staff admin'}? Their green/blue tick will be removed from the app.'),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                                      TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove', style: TextStyle(color: Colors.red))),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  // Task 68 — RPC-backed removal works no matter
                                  // which account is signed in on this device.
                                  try {
                                    await _supabaseService.deleteStaffAdmin(a['id']);
                                    if (mounted) _snack('${a['name'] ?? 'Staff'} removed — their tick is gone from the app.');
                                  } catch (_) {
                                    if (mounted) _snack('Could not remove this staff member. Please try again.');
                                  }
                                }
                              }
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(value: 'edit', child: Text('Edit Access')),
                              PopupMenuItem(value: 'toggle', child: Text(isActive ? 'Deactivate' : 'Activate')),
                              const PopupMenuItem(value: 'delete', child: Text('Remove', style: TextStyle(color: Colors.red))),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
        ),
      ],
    );
  }

  Widget _buildStaffCreateButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return ElevatedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(label, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        elevation: 0,
      ),
    );
  }

  /// Task 64 — one premium dialog for BOTH kinds: admins (blue tick + Shabdika
  /// logo) and moderators (green tick). Ticked access = exactly what the
  /// staff member can open in the dashboard.
  void _showAddStaffDialog(String kind) {
    final isMod = kind == 'moderator';
    final accent = isMod ? Colors.green.shade700 : AppConstants.inkColor;
    final nameCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final selectedRoles = <String>{};
    bool isAdding = false;
    bool obscure = true;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Row(
            children: [
              Icon(isMod ? Icons.verified_user_rounded : Icons.admin_panel_settings_rounded, color: accent, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isMod ? 'Create Moderator' : 'Add Staff Admin',
                  style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 18),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMod
                      ? 'Moderators get the GREEN tick on their profile and can only use the access you tick below.'
                      : 'Admins get the blue tick + Shabdika logo on their profile and can only use the access you tick below.',
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: AppColors.of(context).muted, height: 1.4),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: 'Name',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    prefixIcon: const Icon(Icons.person_outline),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(
                    labelText: 'Email',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    prefixIcon: const Icon(Icons.email_outlined),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: passCtrl,
                  obscureText: obscure,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                      onPressed: () => setDlgState(() => obscure = !obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Assign Access', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
                    GestureDetector(
                      onTap: () => setDlgState(() {
                        if (selectedRoles.length == kStaffRoleLabels.length) {
                          selectedRoles.clear();
                        } else {
                          selectedRoles.addAll(kStaffRoleLabels.keys);
                        }
                      }),
                      child: Text(
                        selectedRoles.length == kStaffRoleLabels.length ? 'Clear all' : 'Select all',
                        style: GoogleFonts.dmSans(fontSize: 11.5, fontWeight: FontWeight.bold, color: accent),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...kStaffRoleLabels.entries.map((entry) => CheckboxListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      activeColor: accent,
                      value: selectedRoles.contains(entry.key),
                      title: Text(entry.value, style: GoogleFonts.dmSans(fontSize: 13)),
                      subtitle: Text('/${entry.key}', style: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(context).muted)),
                      onChanged: (v) => setDlgState(() => v! ? selectedRoles.add(entry.key) : selectedRoles.remove(entry.key)),
                    )),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: accent,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: isAdding ? null : () async {
                if (nameCtrl.text.trim().isEmpty || emailCtrl.text.trim().isEmpty || passCtrl.text.isEmpty) {
                  _snack("Please fill all fields.");
                  return;
                }
                setDlgState(() => isAdding = true);
                try {
                  await _supabaseService.createStaffAdmin(
                    name: nameCtrl.text.trim(),
                    email: emailCtrl.text.trim(),
                    password: passCtrl.text,
                    roles: selectedRoles.toList(),
                    kind: kind,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  _snack(isMod
                      ? 'Moderator created — they now wear the green tick.'
                      : 'Admin created — they now wear the blue tick + Shabdika logo.');
                } catch (e) {
                  setDlgState(() => isAdding = false);
                  if (!ctx.mounted) return;
                  final msg = e.toString();
                  final isSchemaIssue = (msg.contains('PGRST204') || msg.contains('column') ||
                      msg.contains('null value') || msg.contains('foreign key') ||
                      msg.contains('does not exist')) && !msg.contains('row-level security');

                  if (isSchemaIssue) {
                    showDialog(
                      context: ctx,
                      builder: (c) => AlertDialog(
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                        title: Row(
                          children: [
                            const Icon(Icons.terminal_rounded, color: AppConstants.inkColor),
                            const SizedBox(width: 10),
                            Text("DB Setup Required", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 17)),
                          ],
                        ),
                        content: SizedBox(
                          width: 420,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text("Run this complete SQL once in your Supabase SQL Editor:", style: GoogleFonts.dmSans(fontSize: 13)),
                              const SizedBox(height: 10),
                              SizedBox(
                                height: 200,
                                child: SingleChildScrollView(
                                  child: Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(color: AppColors.of(context).card, borderRadius: BorderRadius.circular(10)),
                                    child: const SelectableText(
                                      'CREATE TABLE IF NOT EXISTS staff_admins (\n'
                                      '  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),\n'
                                      '  created_at timestamptz DEFAULT now(),\n'
                                      '  email text UNIQUE,\n'
                                      '  password text,\n'
                                      '  name text,\n'
                                      "  roles text[] DEFAULT '{}',\n"
                                      '  is_active boolean DEFAULT true\n'
                                      ');\n\n'
                                      'ALTER TABLE staff_admins ADD COLUMN IF NOT EXISTS email text;\n'
                                      'ALTER TABLE staff_admins ADD COLUMN IF NOT EXISTS password text;\n'
                                      'ALTER TABLE staff_admins ADD COLUMN IF NOT EXISTS name text;\n'
                                      "ALTER TABLE staff_admins ADD COLUMN IF NOT EXISTS roles text[] DEFAULT '{}';\n"
                                      'ALTER TABLE staff_admins ADD COLUMN IF NOT EXISTS is_active boolean DEFAULT true;\n'
                                      'ALTER TABLE staff_admins ALTER COLUMN email SET DATA TYPE text;\n'
                                      'ALTER TABLE staff_admins ALTER COLUMN password SET DATA TYPE text;',
                                      style: TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.55),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text("Then try adding the staff member again.", style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor)),
                            ],
                          ),
                        ),
                        actions: [
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(backgroundColor: AppConstants.inkColor, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                            onPressed: () => Navigator.pop(c),
                            child: const Text("Got It", style: TextStyle(color: Colors.white)),
                          ),
                        ],
                      ),
                    );
                  } else {
                    _snack("Error: ${msg.split('Exception:').last.trim()}");
                  }
                }
              },
              child: isAdding
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : Text(isMod ? 'Create Moderator' : 'Add Admin', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  /// Task 69 — random placeholder password for promoted registered users.
  /// They never use it: they open the staff dashboard with Google or with
  /// their normal app email + password. The column is NOT NULL-friendly, so
  /// we still store something unguessable.
  String _generateStaffPassword() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789';
    final rnd = math.Random.secure();
    return List.generate(16, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  /// Task 69 — promote an ALREADY REGISTERED app user to admin or moderator
  /// by searching them (name, username or email). Their existing email
  /// becomes the staff identity, so:
  ///   - their app account gets the tick instantly (syncAdminStatusForEmail
  ///     runs inside createStaffAdmin),
  ///   - they sign into the staff dashboard with "Continue with Google" or
  ///     with their app email + password.
  void _showPromoteUserDialog() {
    final col = AppColors.of(context);
    final searchCtrl = TextEditingController();
    Timer? debounce;
    List<UserModel> results = [];
    bool searching = false;
    bool searched = false;
    UserModel? selected;
    String kind = 'admin';
    final selectedRoles = <String>{};
    bool promoting = false;

    // Anyone already on the team (active OR deactivated) is excluded here —
    // re-adding them would hit the UNIQUE(email) constraint; re-activate
    // them from the staff list instead.
    final staffEmails = _staffAdmins
        .map((s) => (s['email'] as String?)?.trim().toLowerCase() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet();

    void runSearch(void Function(void Function()) setDlg, String q) async {
      setDlg(() { searching = true; });
      final res = await _supabaseService.searchRegisteredUsers(q);
      setDlg(() {
        searching = false;
        searched = true;
        // Email is mandatory — it is the link to their app account.
        results = res.where((u) => u.email.trim().isNotEmpty).toList();
      });
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final accent = kind == 'moderator' ? Colors.green.shade700 : AppConstants.inkColor;

          Widget searchStep() => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Search any registered user by name, @username or email, then grant the admin or moderator role. They keep using their own app account.',
                style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted, height: 1.4),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Search users',
                  hintText: 'Name, username or email…',
                  prefixIcon: const Icon(Icons.search_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onChanged: (v) {
                  debounce?.cancel();
                  final q = v.trim();
                  if (q.isEmpty) {
                    setDlgState(() { results = []; searched = false; searching = false; });
                    return;
                  }
                  debounce = Timer(const Duration(milliseconds: 400), () => runSearch(setDlgState, q));
                },
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 280,
                child: searching
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                    : !searched
                        ? Center(
                            child: Text(
                              'Type at least 1 character to search.',
                              style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                            ),
                          )
                        : results.isEmpty
                            ? Center(
                                child: Text(
                                  'No registered users matched.',
                                  style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                                ),
                              )
                            : ListView.separated(
                                itemCount: results.length,
                                separatorBuilder: (_, __) => const SizedBox(height: 6),
                                itemBuilder: (c, i) {
                                  final u = results[i];
                                  final isStaff = staffEmails.contains(u.email.trim().toLowerCase());
                                  return Opacity(
                                    opacity: isStaff ? 0.55 : 1,
                                    child: ListTile(
                                      dense: true,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: col.border, width: 0.8)),
                                      leading: CircleAvatar(
                                        radius: 18,
                                        backgroundColor: col.card,
                                        backgroundImage: (u.profileImageUrl?.isNotEmpty == true)
                                            ? CachedNetworkImageProvider(u.profileImageUrl!)
                                            : null,
                                        child: (u.profileImageUrl?.isNotEmpty == true)
                                            ? null
                                            : Text(
                                                u.name.isNotEmpty ? u.name[0].toUpperCase() : '?',
                                                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text),
                                              ),
                                      ),
                                      title: Text(
                                        u.name.isNotEmpty ? u.name : u.username,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13.5, color: col.text),
                                      ),
                                      subtitle: Text(
                                        '${u.formattedUsername}  ·  ${u.email}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
                                      ),
                                      trailing: isStaff
                                          ? Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: Colors.grey.withValues(alpha: 0.15),
                                                borderRadius: BorderRadius.circular(20),
                                              ),
                                              child: Text('Already staff', style: GoogleFonts.dmSans(fontSize: 10, color: col.muted)),
                                            )
                                          : const Icon(Icons.add_circle_outline_rounded, size: 20),
                                      onTap: isStaff ? null : () => setDlgState(() => selected = u),
                                    ),
                                  );
                                },
                              ),
              ),
            ],
          );

          Widget assignStep() => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: col.card, borderRadius: BorderRadius.circular(12), border: Border.all(color: col.border, width: 0.8)),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: col.card,
                      backgroundImage: (selected!.profileImageUrl?.isNotEmpty == true)
                          ? CachedNetworkImageProvider(selected!.profileImageUrl!)
                          : null,
                      child: (selected!.profileImageUrl?.isNotEmpty == true)
                          ? null
                          : Text(
                              selected!.name.isNotEmpty ? selected!.name[0].toUpperCase() : '?',
                              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text),
                            ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(selected!.name.isNotEmpty ? selected!.name : selected!.username,
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13.5, color: col.text)),
                          Text(selected!.email, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () => setDlgState(() => selected = null),
                      child: const Text('Change'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text('Grant Role', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: Text('Admin  ·  blue tick', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: kind == 'admin' ? AppConstants.inkColor : col.text)),
                      selected: kind == 'admin',
                      selectedColor: AppConstants.inkColor.withValues(alpha: 0.12),
                      checkmarkColor: AppConstants.inkColor,
                      avatar: const Icon(Icons.admin_panel_settings_rounded, size: 15, color: AppConstants.inkColor),
                      onSelected: (_) => setDlgState(() => kind = 'admin'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      label: Text('Moderator  ·  green tick', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: kind == 'moderator' ? Colors.green.shade700 : col.text)),
                      selected: kind == 'moderator',
                      selectedColor: Colors.green.shade700.withValues(alpha: 0.12),
                      checkmarkColor: Colors.green.shade700,
                      avatar: Icon(Icons.verified_user_rounded, size: 15, color: Colors.green.shade700),
                      onSelected: (_) => setDlgState(() => kind = 'moderator'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Assign Access', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
                  GestureDetector(
                    onTap: () => setDlgState(() {
                      if (selectedRoles.length == kStaffRoleLabels.length) {
                        selectedRoles.clear();
                      } else {
                        selectedRoles.addAll(kStaffRoleLabels.keys);
                      }
                    }),
                    child: Text(
                      selectedRoles.length == kStaffRoleLabels.length ? 'Clear all' : 'Select all',
                      style: GoogleFonts.dmSans(fontSize: 11.5, fontWeight: FontWeight.bold, color: accent),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              ...kStaffRoleLabels.entries.map((entry) => CheckboxListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: accent,
                    value: selectedRoles.contains(entry.key),
                    title: Text(entry.value, style: GoogleFonts.dmSans(fontSize: 13)),
                    subtitle: Text('/${entry.key}', style: GoogleFonts.dmSans(fontSize: 10, color: col.muted)),
                    onChanged: (v) => setDlgState(() => v! ? selectedRoles.add(entry.key) : selectedRoles.remove(entry.key)),
                  )),
              const SizedBox(height: 6),
              Text(
                'They will sign into this dashboard with Continue with Google or with their app email + password.',
                style: GoogleFonts.dmSans(fontSize: 11, color: col.muted, height: 1.4),
              ),
            ],
          );

          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
            title: Row(
              children: [
                Icon(Icons.person_search_rounded, color: AppConstants.goldColor, size: 24),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    selected == null ? 'Promote Registered User' : 'Grant Staff Access',
                    style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 18),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: selected == null ? searchStep() : assignStep(),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              if (selected != null)
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accent,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: promoting ? null : () async {
                    setDlgState(() => promoting = true);
                    final user = selected!;
                    try {
                      await _supabaseService.createStaffAdmin(
                        name: user.name.trim().isNotEmpty ? user.name.trim() : user.username.trim(),
                        email: user.email.trim(),
                        password: _generateStaffPassword(),
                        roles: selectedRoles.toList(),
                        kind: kind,
                      );
                      if (ctx.mounted) Navigator.pop(ctx);
                      _snack(kind == 'moderator'
                          ? '${user.name.isNotEmpty ? user.name : user.username} is now a moderator — green tick applied, they log in with Google or their app password.'
                          : '${user.name.isNotEmpty ? user.name : user.username} is now an admin — blue tick applied, they log in with Google or their app password.');
                    } catch (e) {
                      setDlgState(() => promoting = false);
                      if (!ctx.mounted) return;
                      _snack('Could not promote: ${e.toString().split('Exception:').last.trim()}');
                    }
                  },
                  child: promoting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : Text(kind == 'moderator' ? 'Promote as Moderator' : 'Promote as Admin', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      debounce?.cancel();
      searchCtrl.dispose();
    });
  }

  void _showEditRolesDialog(Map<String, dynamic> admin) {
    final isMod = ((admin['kind'] as String?) ?? 'admin') == 'moderator';
    final accent = isMod ? Colors.green.shade700 : AppConstants.inkColor;
    final selectedRoles = <String>{...List<String>.from(admin['roles'] ?? [])};
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Row(
            children: [
              Icon(isMod ? Icons.verified_user_rounded : Icons.admin_panel_settings_rounded, color: accent, size: 22),
              const SizedBox(width: 10),
              Expanded(child: Text('Edit Access — ${admin['name']}', style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 16))),
            ],
          ),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: kStaffRoleLabels.entries.map((entry) => CheckboxListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: accent,
                value: selectedRoles.contains(entry.key),
                title: Text(entry.value, style: GoogleFonts.dmSans(fontSize: 13)),
                onChanged: (v) => setDlgState(() => v! ? selectedRoles.add(entry.key) : selectedRoles.remove(entry.key)),
              )).toList(),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: accent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
              onPressed: () async {
                await _supabaseService.updateStaffAdminRoles(admin['id'], selectedRoles.toList());
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Save', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  /// Task 48 — admin sets the Play Store / App Store links shown as the
  /// "Download app" buttons on the share-landing page (edge function reads
  /// admin_config keys 'playstore_url' / 'appstore_url').
  Future<void> _showStoreLinks() async {
    final playCtrl = TextEditingController();
    final appCtrl = TextEditingController();
    try {
      final links = await _supabaseService.getStoreLinks();
      playCtrl.text = links['playstore_url'] ?? '';
      appCtrl.text = links['appstore_url'] ?? '';
    } catch (_) {}
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Store Links', style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: playCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Play Store URL (Android)',
                hintText: 'https://play.google.com/store/apps/details?id=...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: appCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'App Store URL (iOS)',
                hintText: 'https://apps.apple.com/app/id...',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppConstants.inkColor),
            onPressed: () async {
              try {
                await _supabaseService.setAdminConfigValue('playstore_url', playCtrl.text.trim());
                await _supabaseService.setAdminConfigValue('appstore_url', appCtrl.text.trim());
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Store links updated')));
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Failed to save store links: $e')));
                }
              }
            },
            child: const Text('Save', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _showChangeSuperAdminPin() {
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Change Super Admin PIN', style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: pinCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'New PIN', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: confirmCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'Confirm PIN', border: OutlineInputBorder()),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppConstants.inkColor),
            onPressed: () async {
              if (pinCtrl.text.isEmpty || pinCtrl.text != confirmCtrl.text) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PINs do not match')));
                return;
              }
              try {
                await _supabaseService.setSuperAdminPin(pinCtrl.text);
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PIN updated successfully')));
              } catch (e) {
                if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to update PIN: $e')));
              }
            },
            child: const Text('Save', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }


  // ─────────────────────────────────────────────────────────────
  //  TAB: USERS (New Advanced Module)
  // ─────────────────────────────────────────────────────────────
  Widget _buildUsersTab() {
    return Column(
      children: [
        _buildSearchAndFilterHeader(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text("User Management", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
              TextButton.icon(
                onPressed: _refreshUserStream,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text("Refresh List"),
                style: TextButton.styleFrom(foregroundColor: AppConstants.inkColor),
              ),
            ],
          ),
        ),
        Expanded(
          child: StreamBuilder<List<UserModel>>(
            stream: _userStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator());
              final users = snapshot.data ?? [];
              if (users.isEmpty) return _buildEmptyState(Icons.person_search_rounded, "No users found matching criteria");

              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: users.length,
                itemBuilder: (context, index) => _buildUserManageCard(users[index]),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSearchAndFilterHeader() {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      color: col.surface,
      child: Column(
        children: [
          TextField(
            controller: _userSearchController,
            style: GoogleFonts.dmSans(color: col.text),
            decoration: InputDecoration(
              hintText: "Search by name or @username...",
              hintStyle: GoogleFonts.dmSans(color: col.muted),
              prefixIcon: Icon(Icons.search, color: col.muted),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              filled: true,
              fillColor: col.card,
            ),
            onChanged: (val) => _refreshUserStream(),
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: ['All', 'Verified', 'Pending', 'Blocked'].map((filter) => Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(filter),
                  selected: _userFilter == filter,
                  selectedColor: AppConstants.goldColor,
                  labelStyle: TextStyle(color: _userFilter == filter ? Colors.white : AppColors.of(context).text),
                  onSelected: (selected) {
                    if (selected) {
                      _userFilter = filter;
                      _refreshUserStream();
                    }
                  },
                ),
              )).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUserManageCard(UserModel rawUser) {
    final user = _localUserUpdates[rawUser.uid] ?? rawUser;
    final isSuspended = user.status == 'suspended';
    final isBlocked = user.isBlocked && !isSuspended;
    final col = AppColors.of(context);
    Color statusColor = isSuspended ? Colors.red : (isBlocked ? Colors.orange : Colors.green);
    String statusLabel = isSuspended ? "SUSPENDED" : (isBlocked ? "BLOCKED" : "ACTIVE");

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: col.border, width: 0.8),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14),
        childrenPadding: EdgeInsets.zero,
        leading: UserAvatar(name: user.name, imageUrl: user.profileImageUrl, radius: 20),
        title: Row(
          children: [
            Flexible(child: Text(user.name, style: const TextStyle(fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis)),
            if (user.isVerified) const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.verified, color: Colors.blue, size: 16),
            ),
            // Task 64 — moderators wear the green tick in user lists too.
            if (user.role == 'moderator') const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.verified, color: Colors.green, size: 16),
            ),
          ],
        ),
        subtitle: Text("${user.formattedUsername} • ${user.publicPostsCount} posts"),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(statusLabel, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: statusColor)),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _buildStatMiniItem("Suspends", "${user.strikes}"),
                    _buildStatMiniItem("Blocks", "${user.blockCount}"),
                    _buildStatMiniItem("Reports", "${user.reportCount}"),
                  ],
                ),
                const SizedBox(height: 16),
                if (isSuspended) ...[
                  _buildActionButton(Icons.lock_open_rounded, "Unsuspend", Colors.green, () async {
                    try {
                      await _supabaseService.unsuspendUser(user.uid);
                      if (mounted) setState(() => _localUserUpdates.remove(user.uid));
                      _snack("User unsuspended successfully");
                    } catch (e) {
                      _snack("Failed to unsuspend: ${e.toString()}");
                    }
                  }),
                ] else if (isBlocked) ...[
                  Row(children: [
                    Expanded(child: _buildActionButton(Icons.lock_open_rounded, "Unblock", Colors.green, () async {
                      try {
                        await _supabaseService.unblockUser(user.uid);
                        if (mounted) setState(() => _localUserUpdates.remove(user.uid));
                        _snack("User unblocked successfully");
                      } catch (e) {
                        _snack("Failed to unblock: ${e.toString()}");
                      }
                    })),
                    const SizedBox(width: 8),
                    Expanded(child: _buildActionButton(Icons.delete_forever, "Suspend", Colors.red, () => _showSuspendConfirm(user))),
                  ]),
                  const SizedBox(height: 8),
                  _buildActionButton(Icons.person_remove_rounded, "Delete Account Permanently", Colors.red.shade900, () => _showDeleteUserConfirm(user)),
                ] else ...[
                  Row(children: [
                    Expanded(child: _buildActionButton(Icons.block_flipped, "Block", Colors.orange, () => _showBlockOptions(user))),
                    const SizedBox(width: 8),
                    Expanded(child: _buildActionButton(Icons.delete_forever, "Suspend", Colors.red, () => _showSuspendConfirm(user))),
                  ]),
                  const SizedBox(height: 8),
                  _buildActionButton(Icons.person_remove_rounded, "Delete Account Permanently", Colors.red.shade900, () => _showDeleteUserConfirm(user)),
                ],
              ],
            ),
          ),
        ],
        ),
      ),
    );
  }

  Widget _buildStatMiniItem(String label, String val) {
    return Column(
      children: [
        Text(val, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: AppColors.of(context).text)),
        Text(label, style: TextStyle(fontSize: 10, color: AppColors.of(context).muted)),
      ],
    );
  }

  Widget _buildActionButton(IconData icon, String label, Color color, VoidCallback onTap) {
    return ElevatedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 0,
      ),
    );
  }

  void _showBlockOptions(UserModel user) {
    final reasonController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text("Restrict Access: ${user.name}"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: reasonController, decoration: const InputDecoration(hintText: "Reason for block...")),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [
                _buildDurationButton(user, reasonController, "3 Days", const Duration(days: 3)),
                _buildDurationButton(user, reasonController, "1 Week", const Duration(days: 7)),
                _buildDurationButton(user, reasonController, "1 Month", const Duration(days: 30)),
              ],
            )
          ],
        ),
      ),
    );
  }

  Widget _buildDurationButton(UserModel user, TextEditingController reason, String label, Duration dur) {
    return OutlinedButton(
        onPressed: () async {
          if (reason.text.isEmpty) {
            _snack("Please provide a reason");
            return;
          }
          final nav = Navigator.of(context);
          try {
            await _supabaseService.blockUser(user.uid, duration: dur, reason: reason.text);
            if (!mounted) return;
            setState(() => _localUserUpdates[user.uid] = user.copyWith(
              isBlockedByAdmin: true,
              blockedUntil: DateTime.now().add(dur),
              blockReason: reason.text,
              blockCount: user.blockCount + 1,
            ));
            nav.pop();
            _snack("User blocked for $label");
          } catch (e) {
            _snack("Block failed: ${e.toString()}");
          }
        },
        child: Text(label),
      );
  }

  void _showSuspendConfirm(UserModel user) {
    final reasonController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Permanent Suspension"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text("This action cannot be undone. User will lose all access."),
            const SizedBox(height: 16),
            TextField(controller: reasonController, decoration: const InputDecoration(hintText: "Reason for suspension...")),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("CANCEL")),
          TextButton(
            onPressed: () async {
              if (reasonController.text.isEmpty) {
                _snack("Please provide a reason");
                return;
              }
              final nav = Navigator.of(context);
              try {
                await _supabaseService.suspendUser(user.uid, reason: reasonController.text);
                if (!mounted) return;
                setState(() => _localUserUpdates[user.uid] = user.copyWith(
                  status: 'suspended',
                  isBlockedByAdmin: true,
                  blockReason: reasonController.text,
                ));
                nav.pop();
                _snack("User suspended permanently");
              } catch (e) {
                _snack("Suspension failed: ${e.toString()}");
              }
            },
            child: const Text("SUSPEND", style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold))
          ),
        ],
      ),
    );
  }

  void _showDeleteUserConfirm(UserModel user) {
    final reasonController = TextEditingController();
    final confirmController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.warning_rounded, color: Colors.red, size: 20),
              const SizedBox(width: 8),
              Text("Delete ${user.name}?", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "This permanently deletes ALL posts, likes, comments, follows and the account. The email will be blacklisted. THIS CANNOT BE UNDONE.",
                style: GoogleFonts.dmSans(fontSize: 13, color: Colors.red.shade700, height: 1.4),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: reasonController,
                decoration: InputDecoration(
                  hintText: "Reason for deletion...",
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: confirmController,
                decoration: InputDecoration(
                  hintText: "Type DELETE to confirm",
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  fillColor: Colors.red.shade50,
                  filled: true,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("CANCEL")),
            TextButton(
              onPressed: () async {
                if (confirmController.text.trim() != 'DELETE') {
                  _snack("Type DELETE to confirm");
                  return;
                }
                if (reasonController.text.trim().isEmpty) {
                  _snack("Please provide a reason");
                  return;
                }
                final nav = Navigator.of(ctx);
                try {
                  nav.pop();
                  await _supabaseService.deleteUserPermanently(user.uid, reason: reasonController.text.trim());
                  if (mounted) setState(() => _localUserUpdates.remove(user.uid));
                  _snack("User permanently deleted and email blacklisted.");
                } catch (e) {
                  _snack("Deletion failed: ${e.toString()}");
                }
              },
              child: const Text("DELETE PERMANENTLY", style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  //  REMAINING TABS (Reports, Verifications, Challenges - updated for standard UX)
  // ─────────────────────────────────────────────────────────────

  // ── Phase 2 — dashboard home: searchable section grid ────────────────────
  final TextEditingController _sectionSearchCtrl = TextEditingController();

  /// All management sections, grouped logically for the dashboard home grid.
  /// The staff-access rules are unchanged — every capability stays reachable
  /// and the drawer remains the master navigation with the same _hasRole
  /// gating it had before this redesign.
  List<_AdminSectionGroup> get _sectionGroups => [
        _AdminSectionGroup(
          title: 'Subscriptions',
          icon: Icons.workspace_premium_rounded,
          sections: [
            _AdminSection(AdminPage.goldAdmin, Icons.workspace_premium_rounded, 'Shabdika Gold',
                'Overview stats · plan editor · subscribers · grant & revoke', AppConstants.goldColor),
            _AdminSection(AdminPage.subscriptions, Icons.card_giftcard_rounded, 'Subscription Management',
                'Gold + Pro overview · plan editor link · pricing settings', Colors.deepPurple),
          ],
        ),
        _AdminSectionGroup(
          title: 'Economy',
          icon: Icons.currency_exchange_rounded,
          sections: [
            _AdminSection(AdminPage.coinStore, Icons.monetization_on_rounded, 'Coin Store',
                'Gifts · coin packs · purchases · fees & commission', AppConstants.goldColor),
            _AdminSection(AdminPage.boostPlans, Icons.rocket_launch_rounded, 'Boost Plans',
                'Promotion packages · paid-boost activation queue', AppConstants.inkColor),
            _AdminSection(AdminPage.withdrawals, Icons.request_quote_rounded, 'Withdrawals & Earnings',
                'Payout requests · creator earnings · gifts finance', Colors.green),
            _AdminSection(AdminPage.shopProducts, Icons.storefront_rounded, 'Shop Products',
                'Add admin products · moderate listings · listing fee', Colors.teal),
          ],
        ),
        _AdminSectionGroup(
          title: 'Verification & Safety',
          icon: Icons.verified_user_rounded,
          sections: [
            _AdminSection(AdminPage.blueTick, Icons.verified_rounded, 'Blue Tick',
                'Applications queue · verified users · tier pricing', Colors.blue),
            _AdminSection(AdminPage.restrictions, Icons.block_rounded, 'Restrictions',
                'Restrict users · lift / extend · automatic history', Colors.redAccent),
            _AdminSection(AdminPage.ageReview, Icons.no_adult_content_outlined, 'Age Review',
                'Review 18+ flagged posts before they go public', Colors.deepOrange),
            _AdminSection(AdminPage.certificates, Icons.card_membership_rounded, 'Certificates',
                'Issue and manage member certificates', AppConstants.inkColor),
            _AdminSection(AdminPage.monthlyAwards, Icons.emoji_events_rounded, 'Awards',
                'Monthly award winners, certificates & payouts', AppConstants.goldColor),
          ],
        ),
        _AdminSectionGroup(
          title: 'Community',
          icon: Icons.diversity_3_rounded,
          sections: [
            _AdminSection(AdminPage.support, Icons.support_agent_rounded, 'Support',
                'Answer tickets · set status · Gold members flagged', AppConstants.goldColor),
            _AdminSection(AdminPage.competitions, Icons.workspace_premium_rounded, 'Competitions',
                'Contests, entries, winners & certificates', Colors.purple),
            _AdminSection(AdminPage.wallpapers, Icons.wallpaper_rounded, 'Wallpapers',
                'Mood wallpapers for the poetry editor', Colors.pink),
            _AdminSection(AdminPage.bgm, Icons.library_music_rounded, 'BGM',
                'Admin-managed background music library', AppConstants.inkColor),
          ],
        ),
        _AdminSectionGroup(
          title: 'Growth',
          icon: Icons.trending_up_rounded,
          sections: [
            _AdminSection(AdminPage.growth, Icons.trending_up_rounded, 'Growth & Earnings',
                'Manage followers, likes, views & comments · finance analytics', Colors.orange),
            // Shabdika 3.0 — Live feature management
            _AdminSection(AdminPage.liveAdmin, Icons.sensors_rounded, 'Shabdika Podcast',
                'Enable/disable live · sessions · recordings · YouTube uploads', const Color(0xFFFF3B5C)),
          ],
        ),
        _AdminSectionGroup(
          title: 'Content & Moderation',
          icon: Icons.tune_rounded,
          sections: [
            _AdminSection(AdminPage.reports, Icons.flag_rounded, 'Reports',
                'Review flagged posts · warn or remove', Colors.red),
            _AdminSection(AdminPage.users, Icons.people_alt_rounded, 'User Management',
                'Search users · verify · suspend · delete', Colors.blue),
            _AdminSection(AdminPage.challenges, Icons.emoji_events_rounded, 'Challenges',
                'Community challenges & countdowns', Colors.amber),
            _AdminSection(AdminPage.evergreen, Icons.auto_awesome_rounded, 'Evergreen Posts',
                'Curate the 100-post evergreen feed', Colors.green),
            _AdminSection(AdminPage.content, Icons.movie_filter_rounded, 'Bytes & Photos',
                'Media control over every Byte and photo post', Colors.deepPurple),
            _AdminSection(AdminPage.announcements, Icons.campaign_rounded, 'Announcements',
                'Publish in-app announcements', AppConstants.inkColor),
            _AdminSection(AdminPage.sendNotification, Icons.notifications_active_rounded, 'Send Notification',
                'Push notifications to users with templates', Colors.indigo),
            _AdminSection(AdminPage.topUsers, Icons.leaderboard_rounded, 'Top Users',
                'Leaderboards by posts, likes, comments', AppConstants.goldColor),
            if (_isSuperAdmin)
              _AdminSection(AdminPage.adminManagement, Icons.manage_accounts_rounded, 'Admin Management',
                  'Staff team · admins & moderators · access grid', AppConstants.inkColor),
          ],
        ),
      ];

  /// Mirrors the drawer's staff-access gating so the dashboard grid never
  /// offers a moderator a section their access box does not cover.
  bool _sectionAllowed(AdminPage page) {
    switch (page) {
      case AdminPage.reports:
        return _hasRole('reports');
      case AdminPage.users:
        return _hasRole('users');
      case AdminPage.challenges:
        return _hasRole('challenges');
      case AdminPage.adminManagement:
        return _isSuperAdmin;
      case AdminPage.sendNotification:
      case AdminPage.topUsers:
        return _isSuperAdmin || _hasRole('users');
      default:
        return true;
    }
  }

  Widget _buildOverviewTab() {
    final evCount = _evergreenPosts.length;
    final evAtGoal = evCount >= 100;
    final query = _sectionSearchCtrl.text.trim().toLowerCase();
    final groups = _sectionGroups
        .map((g) => _AdminSectionGroup(
              title: g.title,
              icon: g.icon,
              sections: g.sections
                  .where((s) =>
                      _sectionAllowed(s.page) &&
                      (query.isEmpty ||
                      s.title.toLowerCase().contains(query) ||
                      s.subtitle.toLowerCase().contains(query) ||
                      g.title.toLowerCase().contains(query)))
                  .toList(),
            ))
        .where((g) => g.sections.isNotEmpty)
        .toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Greeting ─────────────────────────────────────────────────
          Text(
            "Welcome back${widget.adminName != null ? ', ${widget.adminName}' : ''}",
            style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
          ),
          const SizedBox(height: 3),
          Text(
            "Every Shabdika management section, one tap away.",
            style: GoogleFonts.dmSans(fontSize: 12.5, color: AppColors.of(context).muted),
          ),
          const SizedBox(height: 14),
          // ── Section search ───────────────────────────────────────────
          TextField(
            controller: _sectionSearchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: "Search sections — gold, shop, support, restrictions…",
              hintStyle: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 13),
              prefixIcon: Icon(Icons.search_rounded, color: AppColors.of(context).muted, size: 20),
              filled: true,
              fillColor: AppColors.of(context).card,
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: AppColors.of(context).border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: AppColors.of(context).border),
              ),
            ),
          ),
          const SizedBox(height: 16),
          // ── Platform stat cards (existing) ───────────────────────────
          Row(
            children: [
              Expanded(child: _buildStatCard("Active Users", "${_stats['totalUsers'] ?? 0}", Icons.person, Colors.blue)),
              const SizedBox(width: 12),
              Expanded(child: _buildStatCard("Verified", "${_stats['verifiedUsers'] ?? 0}", Icons.verified, Colors.green)),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: _buildStatCard("Pending", "${_stats['pendingReports'] ?? 0}", Icons.flag, Colors.red)),
              const SizedBox(width: 12),
              Expanded(child: _buildStatCard("Growth", "+12%", Icons.trending_up, Colors.purple)),
            ],
          ),
          const SizedBox(height: 12),
          // Evergreen content health card — uses pre-loaded state
          GestureDetector(
            onTap: () => _openAdminPage(AdminPage.evergreen),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: evAtGoal ? Colors.green.withValues(alpha: 0.08) : AppConstants.goldColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: evAtGoal ? Colors.green.withValues(alpha: 0.3) : AppConstants.goldColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome_rounded, color: evAtGoal ? Colors.green : AppConstants.goldColor, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text("Evergreen Posts", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
                        Text(
                          evAtGoal ? "Feed quality goal met ✓" : "${100 - evCount} more needed to reach 100-post goal",
                          style: GoogleFonts.dmSans(fontSize: 11, color: evAtGoal ? Colors.green.shade700 : AppConstants.mutedColor),
                        ),
                      ],
                    ),
                  ),
                  Text("$evCount / 100", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: evAtGoal ? Colors.green : AppConstants.goldColor)),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, color: AppColors.of(context).muted, size: 18),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          // ── Section grid — grouped, premium cards ────────────────────
          for (final group in groups) ...[
            Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(group.icon, size: 16, color: AppConstants.goldColor),
                ),
                const SizedBox(width: 9),
                Text(
                  group.title,
                  style: GoogleFonts.playfairDisplay(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(builder: (context, constraints) {
              // 2 columns on phones, 3 on wide tablets / desktop.
              final crossAxisCount = constraints.maxWidth > 720 ? 3 : 2;
              return GridView.count(
                crossAxisCount: crossAxisCount,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: constraints.maxWidth > 720 ? 2.4 : 1.55,
                children: [for (final s in group.sections) _buildSectionCard(s)],
              );
            }),
            const SizedBox(height: 18),
          ],
          if (groups.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: AppColors.of(context).card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.of(context).border),
              ),
              child: Center(
                child: Text("No sections match “${_sectionSearchCtrl.text}”.",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 12.5, color: AppColors.of(context).muted)),
              ),
            ),
          const SizedBox(height: 6),
          _buildActivityChart(),
          const SizedBox(height: 24),
          _buildCategoryDistribution(),
          const SizedBox(height: 24),
          _buildEngagementBarChart(),
          const SizedBox(height: 24),
          _buildRecentActivity(),
        ],
      ),
    );
  }

  /// One grid tile on the dashboard home: icon + title + subtitle, tapping
  /// opens the page through the existing history-aware navigation.
  Widget _buildSectionCard(_AdminSection section) {
    final col = AppColors.of(context);
    return InkWell(
      onTap: () => _openAdminPage(section.page),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: col.border, width: 0.8),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 10, offset: const Offset(0, 3))],
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: section.accent.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(section.icon, color: section.accent, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    section.title,
                    style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 12.5, color: col.text),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    section.subtitle,
                    style: GoogleFonts.dmSans(fontSize: 9.5, color: col.muted, height: 1.25),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios_rounded, size: 12, color: col.muted.withValues(alpha: 0.6)),
          ],
        ),
      ),
    );
  }


  Widget _buildEngagementBarChart() {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: col.border, width: 0.8),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 14, offset: const Offset(0, 5))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Engagement Metrics", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
          const SizedBox(height: 32),
          SizedBox(
            height: 200,
            child: BarChart(
              BarChartData(
                barGroups: [
                  BarChartGroupData(x: 0, barRods: [BarChartRodData(toY: 8, color: Colors.blue, width: 16)]),
                  BarChartGroupData(x: 1, barRods: [BarChartRodData(toY: 12, color: Colors.green, width: 16)]),
                  BarChartGroupData(x: 2, barRods: [BarChartRodData(toY: 5, color: Colors.orange, width: 16)]),
                  BarChartGroupData(x: 3, barRods: [BarChartRodData(toY: 10, color: Colors.purple, width: 16)]),
                ],
                titlesData: FlTitlesData(
                  bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, getTitlesWidget: (val, _) {
                    switch (val.toInt()) {
                      case 0: return const Text("L", style: TextStyle(fontSize: 10));
                      case 1: return const Text("C", style: TextStyle(fontSize: 10));
                      case 2: return const Text("R", style: TextStyle(fontSize: 10));
                      case 3: return const Text("S", style: TextStyle(fontSize: 10));
                      default: return const Text("");
                    }
                  }))
                ),
                borderData: FlBorderData(show: false),
                gridData: FlGridData(show: false),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentActivity() {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: col.border, width: 0.8),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 14, offset: const Offset(0, 5))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Recent Activity", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
          const SizedBox(height: 16),
          if (_reports.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text("No recent activity.", style: GoogleFonts.dmSans(color: col.muted, fontSize: 13)),
              ),
            )
          else ...[
            ..._reports.take(5).map((report) => Column(
              children: [
                _buildActivityItem("Report filed: ${report.reason}"),
                const Divider(),
              ],
            )),
          ],
        ],
      ),
    );
  }

  Widget _buildActivityItem(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          const Icon(Icons.flash_on_rounded, color: AppConstants.goldColor, size: 16),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.of(context).text))),
        ],
      ),
    );
  }

  Widget _buildCategoryDistribution() {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: col.border, width: 0.8),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 14, offset: const Offset(0, 5))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Content Distribution", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
          const SizedBox(height: 24),
          SizedBox(
            height: 200,
            child: PieChart(
              PieChartData(
                sectionsSpace: 0,
                centerSpaceRadius: 40,
                sections: [
                  PieChartSectionData(value: 40, color: Colors.blue, radius: 50, title: 'Poetry'),
                  PieChartSectionData(value: 30, color: Colors.orange, radius: 50, title: 'Audio'),
                  PieChartSectionData(value: 15, color: Colors.green, radius: 50, title: 'Ghazal'),
                  PieChartSectionData(value: 15, color: Colors.purple, radius: 50, title: 'Story'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

   Widget _buildStatCard(String title, String value, IconData icon, Color color) {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.border, width: 0.8),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 14, offset: const Offset(0, 5))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [color.withValues(alpha: 0.16), color.withValues(alpha: 0.06)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(height: 14),
          Text(value, style: GoogleFonts.dmSans(fontSize: 26, fontWeight: FontWeight.bold, color: col.text)),
          Text(title.toUpperCase(), style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 1.1, color: col.muted)),
        ],
      ),
    );
  }

  Widget _buildActivityChart() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.of(context).surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.of(context).border, width: 0.8),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 14, offset: const Offset(0, 5))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Engagement Growth", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 32),
          SizedBox(
            height: 200,
            child: LineChart(
              LineChartData(
                gridData: FlGridData(show: false),
                titlesData: FlTitlesData(show: false),
                borderData: FlBorderData(show: false),
                lineBarsData: [
                  LineChartBarData(
                    spots: [const FlSpot(0, 3), const FlSpot(2, 5), const FlSpot(4, 4), const FlSpot(6, 6), const FlSpot(8, 8), const FlSpot(10, 7), const FlSpot(12, 10)],
                    isCurved: true,
                    color: AppConstants.inkColor,
                    barWidth: 4,
                    dotData: FlDotData(show: false),
                    belowBarData: BarAreaData(show: true, color: AppConstants.inkColor.withValues(alpha: 0.1)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReportsTab() => _buildReportsListView();
  Widget _buildChallengesTab() => _buildChallengesListView();

  // ── Evergreen Posts tab ────────────────────────────────────────────────────
  bool _evergreenViewAll = false;

  // ── Task 41 — Reels & Photos: full admin control over media posts ──────
  void _adminDeletePostConfirm(PostModel post) {
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Remove this ${post.type == 'reel' ? 'Byte' : 'photo'}?',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          'It will be removed from the app for everyone. The author '
          '${post.authorName} can be warned separately from the Reports tab.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('REMOVE', style: TextStyle(color: Colors.red))),
        ],
      ),
    ).then((ok) async {
      if (ok != true) return;
      // Optimistic removal from the admin list.
      setState(() => _allPosts = _allPosts.where((p) => p.id != post.id).toList());
      try {
        await _supabaseService.adminDeletePost(post.id);
        if (mounted) {
          _snack('Removed. The author will no longer see this ${post.type == 'reel' ? 'Byte' : post.type}.');
        }
      } catch (e) {
        if (mounted) _snack('Remove failed: $e');
      }
    });
  }

  Widget _buildContentTab() {
    final reels = _allPosts.where((p) => p.type == 'reel').toList();
    final photos = _allPosts.where((p) => p.type == 'photo').toList();
    final List<PostModel> display;
    switch (_contentFilter) {
      case 'Reels':
        display = reels;
        break;
      case 'Photos':
        display = photos;
        break;
      default:
        display = _allPosts
            .where((p) => p.type == 'reel' || p.type == 'photo')
            .toList();
    }

    return Column(
      children: [
        Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.of(context).surface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 8, offset: const Offset(0, 2))],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.perm_media_rounded, size: 20, color: AppConstants.goldColor),
                  const SizedBox(width: 8),
                  Text("Media Control", style: GoogleFonts.playfairDisplay(fontSize: 17, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  Text("${reels.length} Bytes · ${photos.length} photos",
                      style: GoogleFonts.dmSans(fontSize: 11.5, color: AppColors.of(context).muted)),
                ],
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'All', label: Text("All")),
                  ButtonSegment(value: 'Reels', label: Text("Bytes"), icon: Icon(Icons.movie_rounded, size: 14)),
                  ButtonSegment(value: 'Photos', label: Text("Photos"), icon: Icon(Icons.image_rounded, size: 14)),
                ],
                selected: {_contentFilter},
                onSelectionChanged: (s) => setState(() => _contentFilter = s.first),
                style: ButtonStyle(
                  textStyle: WidgetStatePropertyAll(GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: display.isEmpty
              ? _buildEmptyState(Icons.movie_filter_outlined, "No ${_contentFilter == 'All' ? 'media posts' : _contentFilter == 'Reels' ? 'Bytes' : 'photos'} yet.")
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: display.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _buildContentCard(display[i]),
                ),
        ),
      ],
    );
  }

  Widget _buildContentCard(PostModel post) {
    final isReel = post.type == 'reel';
    final hasCover = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.of(context).surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 8, offset: const Offset(0, 2))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Thumbnail (reel cover / photo) with a play badge for reels.
          SizedBox(
            width: 96,
            height: 96,
            child: hasCover
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      CachedNetworkImage(
                        imageUrl: post.coverImageUrl!,
                        fit: BoxFit.cover,
                        placeholder: (_, __) => Container(color: const Color(0xFFF3F4F6)),
                        errorWidget: (_, __, ___) => Container(color: const Color(0xFFF3F4F6)),
                      ),
                      if (isReel)
                        const Center(
                          child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 30),
                        ),
                    ],
                  )
                : Container(
                    color: AppConstants.goldColor.withValues(alpha: 0.08),
                    child: Icon(
                      isReel ? Icons.movie_rounded : Icons.image_outlined,
                      color: AppConstants.goldColor,
                      size: 28,
                    ),
                  ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: isReel
                              ? Colors.deepPurple.withValues(alpha: 0.1)
                              : Colors.teal.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          isReel ? 'BYTE' : 'PHOTO',
                          style: GoogleFonts.dmSans(
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                              color: isReel ? Colors.deepPurple : Colors.teal),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(post.authorName,
                            style: GoogleFonts.dmSans(fontWeight: FontWeight.w700, fontSize: 13),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      Text(TimeUtil.formatRelative(post.createdAt),
                          style: GoogleFonts.dmSans(fontSize: 10, color: AppConstants.mutedColor)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    (post.title?.isNotEmpty == true ? post.title! : (post.content ?? 'Untitled')),
                    style: GoogleFonts.dmSans(fontSize: 12.5, color: AppColors.of(context).text),
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.favorite_rounded, size: 12, color: AppConstants.mutedColor),
                      const SizedBox(width: 3),
                      Text('${post.likesCount}', style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor)),
                      const SizedBox(width: 10),
                      Icon(Icons.chat_bubble_outline_rounded, size: 12, color: AppConstants.mutedColor),
                      const SizedBox(width: 3),
                      Text('${post.commentsCount}', style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor)),
                      const Spacer(),
                      TextButton(
                        onPressed: () => Navigator.push(context,
                            MaterialPageRoute(builder: (_) => PostDetailScreen(post: post))),
                        style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8)),
                        child: Text("PREVIEW",
                            style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold, color: AppConstants.inkColor)),
                      ),
                      TextButton(
                        onPressed: () => _adminDeletePostConfirm(post),
                        style: TextButton.styleFrom(
                            foregroundColor: Colors.red,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8)),
                        child: Text("REMOVE",
                            style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEvergreenTab() {
    final evCount = _evergreenPosts.length;
    final atGoal = evCount >= 100;
    final displayPosts = _evergreenViewAll ? _allPosts : _evergreenPosts;
    final hasSelection = _selectedPostIds.isNotEmpty;

    return Column(
      children: [
        // ── Header / progress + toggle ─────────────────────────────────
        Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.of(context).surface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 8, offset: const Offset(0, 2))],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.auto_awesome_rounded, color: atGoal ? Colors.green : AppConstants.goldColor, size: 20),
                  const SizedBox(width: 8),
                  Text("Suggested Posts", style: GoogleFonts.playfairDisplay(fontSize: 17, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: atGoal ? Colors.green.withValues(alpha: 0.1) : AppConstants.goldColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text("$evCount / 100", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: atGoal ? Colors.green : AppConstants.goldColor)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (evCount / 100).clamp(0.0, 1.0),
                  minHeight: 5,
                  backgroundColor: AppColors.of(context).border,
                  valueColor: AlwaysStoppedAnimation<Color>(atGoal ? Colors.green : AppConstants.goldColor),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text("Marked"), icon: Icon(Icons.auto_awesome_rounded, size: 14)),
                        ButtonSegment(value: true, label: Text("All Posts"), icon: Icon(Icons.list_alt_rounded, size: 14)),
                      ],
                      selected: {_evergreenViewAll},
                      onSelectionChanged: (s) => setState(() { _evergreenViewAll = s.first; _selectedPostIds.clear(); }),
                      style: ButtonStyle(
                        textStyle: WidgetStatePropertyAll(GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ),
                ],
              ),
              if (_evergreenViewAll && hasSelection) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      final ids = List<String>.from(_selectedPostIds);
                      // Optimistic update: show count immediately before DB round-trip
                      setState(() {
                        _selectedPostIds.clear();
                        final newIds = ids.toSet();
                        final existing = _evergreenPosts.map((p) => p.id).toSet();
                        final toAdd = _allPosts.where((p) => newIds.contains(p.id) && !existing.contains(p.id)).toList();
                        _evergreenPosts = [..._evergreenPosts, ...toAdd];
                      });
                      for (final id in ids) {
                        await _supabaseService.toggleEvergreen(id, value: true);
                      }
                      if (mounted) _snack("${ids.length} post${ids.length > 1 ? 's' : ''} marked as Suggested.");
                    },
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: Text("Mark ${_selectedPostIds.length} as Suggested", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(backgroundColor: AppConstants.goldColor, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                  ),
                ),
              ],
            ],
          ),
        ),

        // ── Post list ─────────────────────────────────────────────────
        Expanded(
          child: displayPosts.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.auto_awesome_outlined, size: 56, color: AppColors.of(context).muted),
                      const SizedBox(height: 16),
                      Text(_evergreenViewAll ? "No posts found." : "No suggested posts yet.",
                          style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 15)),
                      if (!_evergreenViewAll) ...[
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () => setState(() => _evergreenViewAll = true),
                          child: Text("Browse all posts to select", style: GoogleFonts.dmSans(color: AppConstants.goldColor)),
                        ),
                      ],
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: displayPosts.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _buildEvergreenPostCard(displayPosts[i]),
                ),
        ),
      ],
    );
  }

  Widget _buildEvergreenPostCard(PostModel post) {
    final isMarked = post.isEvergreen;
    final isSelected = _selectedPostIds.contains(post.id);
    final isAudio = post.type == 'audio';
    final hasContent = post.content != null && post.content!.isNotEmpty;
    final hasCover = post.coverImageUrl != null && post.coverImageUrl!.isNotEmpty;

    return GestureDetector(
      onTap: _evergreenViewAll
          ? () => setState(() {
                isSelected
                    ? _selectedPostIds.remove(post.id)
                    : _selectedPostIds.add(post.id);
              })
          : () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post))),
      child: Container(
        decoration: BoxDecoration(
          color: isSelected ? AppConstants.goldColor.withValues(alpha: 0.06) : AppColors.of(context).surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected
                ? AppConstants.goldColor
                : isMarked
                    ? AppConstants.goldColor.withValues(alpha: 0.35)
                    : Colors.transparent,
            width: isSelected ? 2 : 1,
          ),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 8, offset: const Offset(0, 2)),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Cover image
            if (hasCover)
              CachedNetworkImage(
                imageUrl: post.coverImageUrl!,
                height: 140,
                width: double.infinity,
                fit: BoxFit.cover,
                placeholder: (_, __) => Container(height: 140, color: const Color(0xFFF3F4F6)),
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),

            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Author row + checkbox + remove btn
                  Row(
                    children: [
                      if (_evergreenViewAll) ...[
                        Checkbox(
                          value: isSelected,
                          activeColor: AppConstants.goldColor,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                          onChanged: (_) => setState(() {
                            isSelected
                                ? _selectedPostIds.remove(post.id)
                                : _selectedPostIds.add(post.id);
                          }),
                        ),
                        const SizedBox(width: 6),
                      ],
                      CircleAvatar(
                        radius: 14,
                        backgroundImage: post.authorImage != null && post.authorImage!.isNotEmpty
                            ? NetworkImage(post.authorImage!)
                            : null,
                        backgroundColor: AppConstants.goldColor.withValues(alpha: 0.1),
                        child: post.authorImage == null || post.authorImage!.isEmpty
                            ? Text(
                                post.authorName.isNotEmpty ? post.authorName[0].toUpperCase() : '?',
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppConstants.goldColor),
                              )
                            : null,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(post.authorName,
                                style: GoogleFonts.dmSans(fontWeight: FontWeight.w600, fontSize: 12),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            Text(post.category,
                                style: GoogleFonts.dmSans(fontSize: 10, color: AppConstants.mutedColor)),
                          ],
                        ),
                      ),
                      if (isMarked && !_evergreenViewAll)
                        GestureDetector(
                          onTap: () async {
                            // Optimistic removal so count drops immediately
                            setState(() => _evergreenPosts = _evergreenPosts.where((p) => p.id != post.id).toList());
                            await _supabaseService.toggleEvergreen(post.id, value: false);
                            if (mounted) _snack("Removed from Suggested Posts.");
                          },
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.08), shape: BoxShape.circle),
                            child: const Icon(Icons.remove_circle_rounded, color: Colors.red, size: 18),
                          ),
                        ),
                      if (isMarked && _evergreenViewAll)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppConstants.goldColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.auto_awesome_rounded, size: 10, color: AppConstants.goldColor),
                              const SizedBox(width: 3),
                              Text("Suggested", style: GoogleFonts.dmSans(fontSize: 9, fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
                            ],
                          ),
                        ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // Title
                  if (post.title != null && post.title!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        post.title!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 14, height: 1.3),
                      ),
                    ),

                  // Content preview or audio badge
                  if (isAudio)
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF3F4F6),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.headphones_rounded, size: 12, color: AppConstants.inkColor),
                              const SizedBox(width: 4),
                              Text("Audio Post", style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.inkColor, fontWeight: FontWeight.w600)),
                              if (post.audioDurationSeconds != null) ...[
                                Text(
                                  "  ·  ${post.audioDurationSeconds! ~/ 60}:${(post.audioDurationSeconds! % 60).toString().padLeft(2, '0')}",
                                  style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    )
                  else if (hasContent)
                    Text(
                      post.content!,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.mutedColor, height: 1.55),
                    ),

                  const SizedBox(height: 10),

                  // Footer: stats
                  Row(
                    children: [
                      const Icon(Icons.favorite_rounded, size: 13, color: Color(0xFFE05D5D)),
                      const SizedBox(width: 3),
                      Text("${post.likesCount}", style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor)),
                      const SizedBox(width: 12),
                      Icon(Icons.comment_outlined, size: 13, color: AppColors.of(context).muted),
                      const SizedBox(width: 3),
                      Text("${post.commentsCount}", style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.of(context).muted)),
                      const SizedBox(width: 12),
                      Icon(Icons.repeat_rounded, size: 13, color: AppColors.of(context).muted),
                      const SizedBox(width: 3),
                      Text("${post.repostsCount}", style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.of(context).muted)),
                      const Spacer(),
                      Text(TimeUtil.formatRelative(post.createdAt),
                          style: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(context).muted)),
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

  Widget _buildReportsListView() {
    if (_reports.isEmpty) return _buildEmptyState(Icons.check_circle_outline, "No pending reports");
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _reports.length,
      itemBuilder: (context, index) => _buildReportCard(_reports[index]),
    );
  }

  Widget _buildReportCard(PostReport report) {
     return FutureBuilder<PostModel?>(
      future: _supabaseService.getPost(report.postId),
      builder: (context, postSnap) {
        final post = postSnap.data;
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppColors.of(context).surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 20),
                  const SizedBox(width: 8),
                  Text(report.reason.toUpperCase(), style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.red, fontSize: 12)),
                  const Spacer(),
                  Text(TimeUtil.formatRelative(report.createdAt), style: TextStyle(fontSize: 10, color: AppColors.of(context).muted)),
                ],
              ),
              const Divider(height: 24),
              if (post != null) ...[
                Text(post.title ?? "Untitled", style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.of(context).text)),
                Text(post.content ?? "", maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: AppColors.of(context).muted)),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post))),
                      child: const Text("PREVIEW"),
                    ),
                    if (!post.isFeatured)
                      TextButton.icon(
                        onPressed: () async {
                          await _supabaseService.toggleEvergreen(post.id, value: true);
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Added to Evergreen Posts.")));
                        },
                        icon: const Icon(Icons.auto_awesome_rounded, size: 14),
                        label: const Text("PIN"),
                        style: TextButton.styleFrom(foregroundColor: AppConstants.goldColor),
                      ),
                    _buildSmallActionButton("IGNORE", Colors.grey, () => _handleAdminAction(report, 'ignore')),
                    _buildSmallActionButton("WARN", Colors.orange, () => _handleAdminAction(report, 'warn_user')),
                    _buildSmallActionButton("DELETE", Colors.red, () => _handleAdminAction(report, 'delete_post')),
                  ],
                ),
              ] else if (postSnap.connectionState == ConnectionState.waiting)
                const LinearProgressIndicator()
              else ...[
                // Post has been deleted but the report still needs resolution.
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.of(context).card,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.of(context).border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.hide_source_rounded, color: AppColors.of(context).muted, size: 16),
                      const SizedBox(width: 8),
                      Text(
                        'Content no longer available',
                        style: TextStyle(color: AppColors.of(context).muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Reported by user — you can still warn or dismiss.',
                  style: TextStyle(color: AppColors.of(context).muted, fontSize: 11),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildSmallActionButton("DISMISS", Colors.grey, () => _handleAdminAction(report, 'ignore')),
                    _buildSmallActionButton("WARN USER", Colors.orange, () => _handleAdminAction(report, 'warn_user')),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _handleAdminAction(PostReport report, String action) async {
    // Optimistic removal so the card disappears instantly
    setState(() => _reports = _reports.where((r) => r.id != report.id).toList());
    try {
      await _supabaseService.resolveReport(
        report.id,
        action,
        authorUid: report.authorUid,
        postId: report.postId,
      );
      if (!mounted) return;
      final label = action == 'warn_user' ? 'Warning sent' : 'Post removed';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text("$label. User notified."),
        backgroundColor: AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
      ));
    } catch (e) {
      // Restore on failure
      if (mounted) _snack("Error: ${e.toString().split('\n').first}");
    }
  }



  Widget _buildSmallActionButton(String label, Color color, VoidCallback onTap) {
    return ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: color, 
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(60, 32),
        elevation: 0,
      ),
      child: Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
    );
  }


  Widget _buildChallengesListView() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: ElevatedButton.icon(
            onPressed: () => _showCreateChallengeDialog(context),
            icon: const Icon(Icons.add),
            label: Text("New Challenge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.goldColor,
              foregroundColor: Colors.white,
              minimumSize: const Size(double.infinity, 50),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        Expanded(
          child: _challenges.isEmpty
              ? _buildEmptyState(Icons.emoji_events_outlined, "No challenges yet")
              : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                itemCount: _challenges.length,
                itemBuilder: (context, index) {
                  final c = _challenges[index];
                  final statusColor = _challengeStatusColor(c.status);
                  final statusLabel = _challengeStatusLabel(c.status);
                  return Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.emoji_events_rounded, color: AppConstants.goldColor, size: 20),
                              const SizedBox(width: 8),
                              Expanded(child: Text(c.title, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15))),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                                child: Text(statusLabel, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: statusColor)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(children: [
                            Icon(Icons.category_outlined, size: 12, color: AppConstants.mutedColor),
                            const SizedBox(width: 4),
                            Text(c.category, style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor, fontWeight: FontWeight.w600)),
                          ]),
                          if (c.description.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(c.description, style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor), maxLines: 2, overflow: TextOverflow.ellipsis),
                          ],
                          const SizedBox(height: 10),
                          Wrap(spacing: 6, runSpacing: 4, children: [
                            _miniChip(Icons.people_outline, "${c.participants.length} joined"),
                            _miniChip(Icons.how_to_vote_outlined, "Votes"),
                            _miniChip(Icons.workspace_premium_outlined, c.rewardBadge.replaceAll('_', ' ')),
                            if (c.startDate != null) _miniChip(Icons.calendar_today_outlined,
                              "${c.startDate!.day}/${c.startDate!.month} – ${c.endDate?.day ?? '?'}/${c.endDate?.month ?? '?'}"),
                          ]),
                          if (c.winnerUids.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text("🏆 Winners announced", style: GoogleFonts.dmSans(fontSize: 11, color: Colors.green, fontWeight: FontWeight.bold)),
                          ],
                          const SizedBox(height: 12),
                          // Status action buttons
                          if (c.status == 'upcoming') ...[
                            _actionBtn("▶ Start Challenge", Colors.green, () async {
                              await _supabaseService.startChallenge(c.id);
                              if (mounted) _snack("Challenge started & all users notified! 🚀");
                            }),
                          ] else if (c.status == 'active') ...[
                            Row(children: [
                              Expanded(child: _actionBtn("📊 Daily Update", AppConstants.inkColor, () async {
                                await _supabaseService.sendDailyLeaderboardNotification(c.id);
                                if (mounted) _snack("Daily leaderboard notification sent!");
                              })),
                              const SizedBox(width: 8),
                              Expanded(child: _actionBtn("⏰ Countdown Alert", Colors.orange, () => _showCountdownPicker(c.id))),
                            ]),
                            const SizedBox(height: 8),
                            _actionBtn("⏹ End Challenge", Colors.red, () async {
                              await _supabaseService.endChallenge(c.id);
                              if (mounted) _snack("Challenge ended & users notified.");
                            }),
                          ] else if (c.status == 'ended') ...[
                            _actionBtn("🏆 Announce Results & Award Badges", AppConstants.goldColor, () async {
                              await _supabaseService.announceResults(c.id);
                              if (mounted) _snack("Results announced & badges awarded! 🎉");
                            }),
                          ],
                          // Delete is always available to super admins regardless of status
                          if (_isSuperAdmin) ...[
                            const SizedBox(height: 8),
                            _actionBtn("🗑 Delete Challenge", Colors.red.shade700, () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('Delete Challenge'),
                                  content: Text('Delete "${c.title}"? Winners keep their badges but challenge is removed from everywhere.'),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                                    TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete', style: TextStyle(color: Colors.red))),
                                  ],
                                ),
                              );
                              if (confirmed == true) {
                                await _supabaseService.deleteChallenge(c.id);
                                if (mounted) _snack("Challenge deleted. Badge history preserved for winners.");
                              }
                            }),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
        ),
      ],
    );
  }

  Widget _miniChip(IconData icon, String label) {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: col.card, borderRadius: BorderRadius.circular(8)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: col.muted),
          const SizedBox(width: 4),
          Text(label, style: GoogleFonts.dmSans(fontSize: 11, color: col.muted, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Color _challengeStatusColor(String status) {
    switch (status) {
      case 'active': return Colors.green;
      case 'ended': return Colors.orange;
      case 'results_announced': return AppConstants.goldColor;
      default: return Colors.blueGrey;
    }
  }

  String _challengeStatusLabel(String status) {
    switch (status) {
      case 'active': return 'Active';
      case 'ended': return 'Ended';
      case 'results_announced': return 'Results Out';
      default: return 'Upcoming';
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: AppConstants.inkColor, behavior: SnackBarBehavior.floating),
    );
  }

  Widget _actionBtn(String label, Color color, VoidCallback onTap) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 12),
        ),
        child: Text(label),
      ),
    );
  }

  void _showCountdownPicker(String challengeId) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text("Send Countdown Alert", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final opt in ['7 days', '3 days', '1 day', '12 hours', '1 hour'])
              ListTile(
                title: Text(opt, style: GoogleFonts.dmSans()),
                leading: const Icon(Icons.timer_outlined, color: AppConstants.inkColor),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _supabaseService.sendCountdownNotification(challengeId, opt);
                  if (mounted) _snack("Countdown alert sent: $opt remaining!");
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showCreateChallengeDialog(BuildContext context) {
    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final prizeCtrl = TextEditingController();
    final rewardDescCtrl = TextEditingController(text: 'Top 3 participants earn exclusive badges');
    String category = 'Poetry & Ghazal';
    String badge1st = 'contest_winner_gold';
    String badge2nd = 'contest_winner_silver';
    String badge3rd = 'contest_winner_bronze';
    DateTime startDate = DateTime.now().add(const Duration(days: 1));
    DateTime endDate = DateTime.now().add(const Duration(days: 8));
    bool isCreating = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.of(context).surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.of(ctx).border, borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 20),
                Text("New Challenge", style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(ctx).text)),
                const SizedBox(height: 20),

                _adminField(titleCtrl, "Challenge Title", "e.g. Best Ghazal of the Week"),
                const SizedBox(height: 12),
                _adminField(descCtrl, "Description", "What participants need to do", maxLines: 3),
                const SizedBox(height: 12),
                _adminField(prizeCtrl, "Prize / Reward Label", "e.g. Gold Badge + Feature on Home"),
                const SizedBox(height: 20),

                Text("Category", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8, runSpacing: 8,
                  children: [
                    for (final cat in ['Poetry & Ghazal', 'Audio', 'Story', 'Shayari'])
                      ChoiceChip(
                        label: Text(cat),
                        selected: category == cat,
                        selectedColor: AppConstants.inkColor,
                        labelStyle: TextStyle(color: category == cat ? Colors.white : AppColors.of(context).text, fontWeight: FontWeight.w600),
                        onSelected: (_) => setSheet(() => category = cat),
                      ),
                  ],
                ),
                const SizedBox(height: 20),

                Text("🥇 1st Place Badge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8, runSpacing: 8,
                  children: [
                    for (final b in kPredefinedBadges)
                      ChoiceChip(
                        label: Text("${b.emoji} ${b.label}"),
                        selected: badge1st == b.id,
                        selectedColor: AppConstants.goldColor,
                        labelStyle: TextStyle(color: badge1st == b.id ? Colors.white : AppColors.of(context).text, fontWeight: FontWeight.w500, fontSize: 12),
                        onSelected: (_) => setSheet(() => badge1st = b.id),
                      ),
                  ],
                ),
                const SizedBox(height: 16),

                Text("🥈 2nd Place Badge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8, runSpacing: 8,
                  children: [
                    for (final b in kPredefinedBadges)
                      ChoiceChip(
                        label: Text("${b.emoji} ${b.label}"),
                        selected: badge2nd == b.id,
                        selectedColor: Colors.blueGrey.shade400,
                        labelStyle: TextStyle(color: badge2nd == b.id ? Colors.white : AppColors.of(context).text, fontWeight: FontWeight.w500, fontSize: 12),
                        onSelected: (_) => setSheet(() => badge2nd = b.id),
                      ),
                  ],
                ),
                const SizedBox(height: 16),

                Text("🥉 3rd Place Badge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8, runSpacing: 8,
                  children: [
                    for (final b in kPredefinedBadges)
                      ChoiceChip(
                        label: Text("${b.emoji} ${b.label}"),
                        selected: badge3rd == b.id,
                        selectedColor: Colors.brown.shade400,
                        labelStyle: TextStyle(color: badge3rd == b.id ? Colors.white : AppColors.of(context).text, fontWeight: FontWeight.w500, fontSize: 12),
                        onSelected: (_) => setSheet(() => badge3rd = b.id),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                _adminField(rewardDescCtrl, "Reward Description", "Shown to users on the challenge card"),
                const SizedBox(height: 20),

                Text("Challenge Duration", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _dateTile("Start", startDate, () async {
                      final d = await showDatePicker(context: ctx, initialDate: startDate, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
                      if (d != null) setSheet(() => startDate = d);
                    })),
                    const SizedBox(width: 12),
                    Expanded(child: _dateTile("End", endDate, () async {
                      final d = await showDatePicker(context: ctx, initialDate: endDate, firstDate: startDate, lastDate: DateTime.now().add(const Duration(days: 365)));
                      if (d != null) setSheet(() => endDate = d);
                    })),
                  ],
                ),
                const SizedBox(height: 28),

                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: isCreating ? null : () async {
                      if (titleCtrl.text.trim().isEmpty) return;
                      setSheet(() => isCreating = true);
                      await _supabaseService.createDetailedChallenge(
                        title: titleCtrl.text.trim(),
                        description: descCtrl.text.trim(),
                        category: category,
                        evaluationCriteria: 'votes',
                        rewardBadge: badge1st,
                        rewardBadge2nd: badge2nd,
                        rewardBadge3rd: badge3rd,
                        rewardDescription: rewardDescCtrl.text.trim(),
                        startDate: startDate,
                        endDate: endDate,
                        prize: prizeCtrl.text.trim(),
                      );
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: isCreating
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : Text("Create Challenge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _adminField(TextEditingController ctrl, String label, String hint, {int maxLines = 1}) {
    return TextField(
      controller: ctrl,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: GoogleFonts.dmSans(fontSize: 13, color: AppColors.of(context).muted),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: AppColors.of(context).border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: AppColors.of(context).border)),
        filled: true,
        fillColor: AppColors.of(context).card,
      ),
    );
  }

  Widget _dateTile(String label, DateTime date, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.of(context).border),
          borderRadius: BorderRadius.circular(12),
          color: AppColors.of(context).card,
        ),
        child: Row(
          children: [
            const Icon(Icons.calendar_today_outlined, size: 16, color: AppConstants.inkColor),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: GoogleFonts.dmSans(fontSize: 10, color: AppConstants.mutedColor)),
                  Text("${date.day}/${date.month}/${date.year}", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.of(context).text)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }


  Widget _buildEmptyState(IconData icon, String msg) {
    final col = AppColors.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 64, color: col.muted.withValues(alpha: 0.4)),
          const SizedBox(height: 16),
          Text(msg, style: GoogleFonts.dmSans(color: col.muted)),
        ],
      ),
    );
  }

  // ── Announcements tab ──────────────────────────────────────────────────────
  Widget _buildAnnouncementsTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: ElevatedButton.icon(
            onPressed: _showCreateAnnouncementDialog,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text("New Announcement", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.inkColor,
              foregroundColor: Colors.white,
              minimumSize: const Size(double.infinity, 50),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        Expanded(
          child: _announcements.isEmpty
              ? _buildEmptyState(Icons.campaign_outlined, "No announcements yet")
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _announcements.length,
                  itemBuilder: (ctx, i) {
                    final a = _announcements[i];
                    final typeIcon = a.type == 'photo'
                        ? Icons.image_rounded
                        : a.type == 'both'
                            ? Icons.perm_media_rounded
                            : Icons.text_fields_rounded;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(typeIcon, size: 18, color: AppConstants.inkColor),
                                const SizedBox(width: 8),
                                Expanded(child: Text(a.title ?? a.body ?? "(No title)", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14), maxLines: 1, overflow: TextOverflow.ellipsis)),
                                Switch(
                                  value: a.isActive,
                                  activeThumbColor: AppConstants.goldColor,
                                  onChanged: (v) => _supabaseService.toggleAnnouncementActive(a.id, v),
                                ),
                              ],
                            ),
                            if (a.body != null && a.body!.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(a.body!, style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor), maxLines: 2, overflow: TextOverflow.ellipsis),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              children: [
                                for (final t in a.triggerModes)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(color: AppConstants.inkColor.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(8)),
                                    child: Text(_triggerLabel(t), style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.w600, color: AppConstants.inkColor)),
                                  ),
                                if (a.customIntervalMinutes != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(color: AppConstants.goldColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
                                    child: Text("Every ${a.customIntervalMinutes} min", style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.w600, color: AppConstants.goldColor)),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: () async {
                                  final ok = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      title: const Text("Delete Announcement"),
                                      content: const Text("This will permanently remove the announcement."),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("Cancel")),
                                        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text("Delete", style: TextStyle(color: Colors.red))),
                                      ],
                                    ),
                                  );
                                  if (ok == true) await _supabaseService.deleteAnnouncement(a.id);
                                },
                                icon: const Icon(Icons.delete_outline_rounded, size: 16, color: Colors.red),
                                label: const Text("Delete", style: TextStyle(color: Colors.red, fontSize: 12)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _triggerLabel(String t) {
    switch (t) {
      case 'on_signin': return 'On Sign In';
      case 'on_signup': return 'On Sign Up';
      case 'hourly': return 'Every Hour';
      case 'custom': return 'Custom Interval';
      default: return t;
    }
  }

  void _showCreateAnnouncementDialog() {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    final customMinCtrl = TextEditingController();
    String type = 'text';
    final Set<String> triggers = {'on_signin'};
    bool isCreating = false;
    File? pickedImage;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.of(context).surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.of(ctx).border, borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 20),
                Text("New Announcement", style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(ctx).text)),
                const SizedBox(height: 4),
                Text("Appears as a popup to users based on selected triggers.", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(ctx).muted)),
                const SizedBox(height: 20),

                // ── Content type selector ──────────────────────────────
                Text("Content Type", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'text', label: Text("Text"), icon: Icon(Icons.text_fields_rounded, size: 14)),
                      ButtonSegment(value: 'photo', label: Text("Photo"), icon: Icon(Icons.image_rounded, size: 14)),
                      ButtonSegment(value: 'both', label: Text("Both"), icon: Icon(Icons.perm_media_rounded, size: 14)),
                    ],
                    selected: {type},
                    onSelectionChanged: (s) => setSheet(() { type = s.first; pickedImage = null; }),
                  ),
                ),
                const SizedBox(height: 16),

                // ── Text fields ────────────────────────────────────────
                if (type != 'photo') ...[
                  _adminField(titleCtrl, "Title", "e.g. Special Offer — Ramadan Edition"),
                  const SizedBox(height: 10),
                  _adminField(bodyCtrl, "Message", "What you want to announce...", maxLines: 4),
                  const SizedBox(height: 16),
                ],

                // ── Image picker ───────────────────────────────────────
                if (type == 'photo' || type == 'both') ...[
                  Text("Announcement Image", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: () async {
                      final picker = ImagePicker();
                      final picked = await picker.pickImage(
                        source: ImageSource.gallery,
                        maxWidth: 1200,
                        imageQuality: 85,
                      );
                      if (picked != null) setSheet(() => pickedImage = File(picked.path));
                    },
                    child: pickedImage != null
                        ? Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Image.file(
                                  pickedImage!,
                                  width: double.infinity,
                                  height: 190,
                                  fit: BoxFit.cover,
                                ),
                              ),
                              Positioned(
                                top: 8,
                                right: 8,
                                child: GestureDetector(
                                  onTap: () => setSheet(() => pickedImage = null),
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                                    child: const Icon(Icons.close_rounded, size: 16, color: Colors.white),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : Container(
                            height: 140,
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: AppColors.of(ctx).card,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.4), width: 1.5, style: BorderStyle.solid),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.add_photo_alternate_rounded, size: 38, color: AppConstants.goldColor),
                                const SizedBox(height: 8),
                                Text("Tap to select image", style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w600, color: AppConstants.goldColor)),
                                const SizedBox(height: 2),
                                Text("JPG, PNG up to 10 MB", style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor)),
                              ],
                            ),
                          ),
                  ),
                  const SizedBox(height: 16),
                ],

                // ── Trigger options ────────────────────────────────────
                Text("Show Announcement When", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.mutedColor)),
                const SizedBox(height: 4),
                for (final opt in [
                  ('on_signin', 'After every Sign In', Icons.login_rounded),
                  ('on_signup', 'On Sign Up (new users only)', Icons.person_add_rounded),
                  ('hourly', 'Every hour while in-app', Icons.timer_rounded),
                  ('custom', 'Custom interval', Icons.tune_rounded),
                ]) ...[
                  CheckboxListTile(
                    value: triggers.contains(opt.$1),
                    onChanged: (v) => setSheet(() { v! ? triggers.add(opt.$1) : triggers.remove(opt.$1); }),
                    title: Row(
                      children: [
                        Icon(opt.$3, size: 15, color: triggers.contains(opt.$1) ? AppConstants.goldColor : AppConstants.mutedColor),
                        const SizedBox(width: 8),
                        Text(opt.$2, style: GoogleFonts.dmSans(fontSize: 13)),
                      ],
                    ),
                    activeColor: AppConstants.goldColor,
                    checkColor: Colors.white,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ],
                if (triggers.contains('custom')) ...[
                  const SizedBox(height: 6),
                  _adminField(customMinCtrl, "Interval (minutes)", "e.g. 90 for every 90 minutes"),
                ],
                const SizedBox(height: 24),

                // ── Publish button ─────────────────────────────────────
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: isCreating || triggers.isEmpty ? null : () async {
                      // Validate: photo type must have an image
                      if ((type == 'photo' || type == 'both') && pickedImage == null) {
                        _snack("Please select an image for this announcement.");
                        return;
                      }
                      setSheet(() => isCreating = true);
                      try {
                        String? imageUrl;
                        if (pickedImage != null) {
                          // Path must start with uid to satisfy post_media bucket RLS
                          final uid = _supabaseService.currentUid ?? 'admin';
                          imageUrl = await _supabaseService.uploadMedia(
                            file: pickedImage!,
                            path: '$uid/announcements',
                            bucket: 'post_media',
                          );
                        }
                        await _supabaseService.createAnnouncement(
                          title: titleCtrl.text.trim().isEmpty ? null : titleCtrl.text.trim(),
                          body: bodyCtrl.text.trim().isEmpty ? null : bodyCtrl.text.trim(),
                          imageUrl: imageUrl,
                          type: type,
                          triggerModes: triggers.toList(),
                          customIntervalMinutes: triggers.contains('custom')
                              ? int.tryParse(customMinCtrl.text.trim())
                              : null,
                        );
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                          _snack("Announcement published! Users will see it based on trigger settings.");
                        }
                      } catch (e) {
                        if (ctx.mounted) setSheet(() => isCreating = false);
                        if (mounted) _snack("Error: ${e.toString().split('Exception:').last.trim()}");
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      disabledBackgroundColor: AppConstants.inkColor.withValues(alpha: 0.4),
                    ),
                    child: isCreating
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : Text("Publish Announcement", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ─── Send Notification Page ─────────────────────────────────────────────────

  Widget _buildSendNotificationPage() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            controller: _notifUserSearchCtrl,
            onChanged: (_) => _refreshNotifUserStream(),
            decoration: InputDecoration(
              hintText: 'Search users…',
              hintStyle: GoogleFonts.dmSans(color: AppColors.of(context).muted),
              prefixIcon: Icon(Icons.search, color: AppColors.of(context).muted),
              filled: true,
              fillColor: AppColors.of(context).card,
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<UserModel>>(
            stream: _notifUserStream,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              final users = snap.data ?? [];
              if (users.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.person_search, size: 64, color: AppColors.of(context).muted),
                      const SizedBox(height: 12),
                      Text('No users found', style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 16)),
                    ],
                  ),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                itemCount: users.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (ctx, i) {
                  final user = users[i];
                  return Material(
                    color: AppColors.of(ctx).surface,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _showComposeNotificationSheet(user),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 22,
                              backgroundColor: AppConstants.goldColor.withValues(alpha: 0.15),
                              backgroundImage: user.profileImageUrl != null
                                  ? ImageUtil.getImageProvider(user.profileImageUrl!)
                                  : null,
                              child: user.profileImageUrl == null
                                  ? Text(
                                      (user.name.isNotEmpty ? user.name[0] : '?').toUpperCase(),
                                      style: const TextStyle(color: AppConstants.goldColor, fontWeight: FontWeight.bold),
                                    )
                                  : null,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(user.name, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.of(ctx).text)),
                                      // Task 71 fix — moderators wear the GREEN
                                      // tick everywhere; blue stays for writers.
                                      if (user.isModerator) ...[
                                        const SizedBox(width: 4),
                                        const Icon(Icons.verified, color: Colors.green, size: 14),
                                      ] else if (user.isVerified) ...[
                                        const SizedBox(width: 4),
                                        const Icon(Icons.verified, color: Colors.blue, size: 14),
                                      ],
                                    ],
                                  ),
                                  if (user.username.isNotEmpty)
                                    Text(user.formattedUsername, style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(ctx).muted)),
                                ],
                              ),
                            ),
                            Icon(Icons.send_rounded, color: AppConstants.goldColor.withValues(alpha: 0.7), size: 20),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  void _showComposeNotificationSheet(UserModel user) {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    final templateNameCtrl = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        bool showSaveTemplate = false;
        bool isSending = false;
        return StatefulBuilder(
          builder: (sCtx, setSt) {
            return Container(
              margin: const EdgeInsets.only(top: 60),
              decoration: BoxDecoration(
                color: AppColors.of(context).surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              padding: EdgeInsets.only(bottom: MediaQuery.of(sCtx).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      margin: const EdgeInsets.only(top: 12),
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(color: AppColors.of(context).border, borderRadius: BorderRadius.circular(2)),
                    ),
                    const SizedBox(height: 16),
                    // Recipient header
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 24,
                            backgroundColor: AppConstants.goldColor.withValues(alpha: 0.15),
                            backgroundImage: user.profileImageUrl != null
                                ? ImageUtil.getImageProvider(user.profileImageUrl!)
                                : null,
                            child: user.profileImageUrl == null
                                ? Text(
                                    (user.name.isNotEmpty ? user.name[0] : '?').toUpperCase(),
                                    style: const TextStyle(color: AppConstants.goldColor, fontWeight: FontWeight.bold, fontSize: 18),
                                  )
                                : null,
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Notify', style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted)),
                              Text(user.name, style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.of(context).text)),
                              if (user.username.isNotEmpty)
                                Text(user.formattedUsername, style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.goldColor)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Divider(height: 1),
                    const SizedBox(height: 12),
                    // Saved templates
                    if (_notifTemplates.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(left: 20, bottom: 8),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Saved templates', style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted, fontWeight: FontWeight.w600)),
                        ),
                      ),
                      SizedBox(
                        height: 36,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          itemCount: _notifTemplates.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                          itemBuilder: (_, i) {
                            final t = _notifTemplates[i];
                            return GestureDetector(
                              onTap: () {
                                setSt(() {
                                  titleCtrl.text = t['title'] as String? ?? '';
                                  bodyCtrl.text = t['body'] as String? ?? '';
                                });
                              },
                              onLongPress: () async {
                                final confirm = await showDialog<bool>(
                                  context: context,
                                  builder: (d) => AlertDialog(
                                    title: Text('Delete Template', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                                    content: Text('Delete "${t['name']}"?'),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                                      TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete', style: TextStyle(color: Colors.red))),
                                    ],
                                  ),
                                );
                                if (confirm == true) {
                                  try {
                                    await _supabaseService.deleteNotificationTemplate(t['id'] as String);
                                    await _loadNotificationTemplates();
                                    setSt(() {});
                                  } catch (_) {
                                    if (!mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('Could not delete template'), backgroundColor: Colors.red),
                                    );
                                  }
                                }
                              },
                              child: Chip(
                                label: Text(t['name'] as String? ?? '', style: GoogleFonts.dmSans(fontSize: 12)),
                                backgroundColor: AppConstants.goldColor.withValues(alpha: 0.1),
                                side: BorderSide(color: AppConstants.goldColor.withValues(alpha: 0.4)),
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    // Compose fields
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: titleCtrl,
                            decoration: InputDecoration(
                              labelText: 'Notification Title',
                              labelStyle: GoogleFonts.dmSans(fontSize: 13),
                              filled: true,
                              fillColor: AppColors.of(context).card,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppConstants.goldColor)),
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: bodyCtrl,
                            maxLines: 3,
                            decoration: InputDecoration(
                              labelText: 'Message',
                              labelStyle: GoogleFonts.dmSans(fontSize: 13),
                              alignLabelWithHint: true,
                              filled: true,
                              fillColor: AppColors.of(context).card,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppConstants.goldColor)),
                            ),
                          ),
                          const SizedBox(height: 12),
                          // Save as template toggle
                          GestureDetector(
                            onTap: () => setSt(() => showSaveTemplate = !showSaveTemplate),
                            child: Row(
                              children: [
                                Icon(
                                  showSaveTemplate ? Icons.expand_less : Icons.bookmark_add_outlined,
                                  size: 18,
                                  color: AppConstants.goldColor,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  showSaveTemplate ? 'Cancel' : 'Save as template',
                                  style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.goldColor, fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          if (showSaveTemplate) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: templateNameCtrl,
                                    decoration: InputDecoration(
                                      hintText: 'Template name…',
                                      hintStyle: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted),
                                      filled: true,
                                      fillColor: AppColors.of(context).card,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ElevatedButton(
                                  onPressed: () async {
                                    final name = templateNameCtrl.text.trim();
                                    final title = titleCtrl.text.trim();
                                    if (name.isEmpty || title.isEmpty) return;
                                    try {
                                      await _supabaseService.saveNotificationTemplate(
                                        name: name,
                                        title: title,
                                        body: bodyCtrl.text.trim(),
                                      );
                                      await _loadNotificationTemplates();
                                      setSt(() {
                                        showSaveTemplate = false;
                                        templateNameCtrl.clear();
                                      });
                                      if (!mounted) return;
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(content: Text('Template saved'), backgroundColor: Colors.green),
                                      );
                                    } catch (e) {
                                      if (!mounted) return;
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('Could not save template: ${e.toString().split(')').first.split('(').last}'), backgroundColor: Colors.red),
                                      );
                                    }
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppConstants.goldColor,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                                  ),
                                  child: Text('Save', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 16),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: isSending
                                  ? null
                                  : () async {
                                      final title = titleCtrl.text.trim();
                                      final body = bodyCtrl.text.trim();
                                      if (title.isEmpty || body.isEmpty) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(content: Text('Please fill in both title and message')),
                                        );
                                        return;
                                      }
                                      setSt(() => isSending = true);
                                      await _supabaseService.sendAdminNotificationToUser(
                                        recipientUid: user.uid,
                                        title: title,
                                        body: body,
                                      );
                                      if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                                      if (!mounted) return;
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('Notification sent to ${user.name}'),
                                          backgroundColor: Colors.green,
                                        ),
                                      );
                                    },
                              icon: isSending
                                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                  : const Icon(Icons.send_rounded),
                              label: Text(
                                isSending ? 'Sending…' : 'SEND NOTIFICATION',
                                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, letterSpacing: 1),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppConstants.inkColor,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                disabledBackgroundColor: AppConstants.inkColor.withValues(alpha: 0.4),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      // Defer disposal until after Flutter has finished tearing down the sheet's
      // widget tree — disposing synchronously here causes "used after disposed" errors.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        titleCtrl.dispose();
        bodyCtrl.dispose();
        templateNameCtrl.dispose();
      });
    });
  }

  // ─── Top Users Page ──────────────────────────────────────────────────────────

  Future<void> _loadTopUsers() async {
    if (!mounted) return;
    setState(() => _topUsersLoading = true);
    final now = DateTime.now();
    DateTime start;
    DateTime end = now;
    switch (_topUsersFilter) {
      case 'month':
        start = DateTime(now.year, now.month - 1, now.day);
        break;
      case 'custom':
        if (_topUsersCustomRange == null) {
          setState(() => _topUsersLoading = false);
          return;
        }
        start = _topUsersCustomRange!.start;
        end = _topUsersCustomRange!.end.add(const Duration(hours: 23, minutes: 59, seconds: 59));
        break;
      default: // 'week'
        start = now.subtract(const Duration(days: 7));
    }
    final users = await _supabaseService.getTopUsers(
      start: start,
      end: end,
      metric: _topUsersMetric,
    );
    if (mounted) setState(() { _topUsers = users; _topUsersLoading = false; });
  }

  Widget _buildTopUsersPage() {
    // Metric definitions
    final metrics = [
      {'key': 'posts',    'label': 'Top Posts',    'icon': Icons.article_outlined},
      {'key': 'likes',    'label': 'Top Likes',    'icon': Icons.favorite_border_rounded},
      {'key': 'comments', 'label': 'Top Comments', 'icon': Icons.chat_bubble_outline_rounded},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── Metric selector ──────────────────────────────────────────────────
        Container(
          color: AppColors.of(context).surface,
          child: Row(
            children: metrics.map((m) {
              final isActive = _topUsersMetric == m['key'];
              return Expanded(
                child: GestureDetector(
                  onTap: () {
                    if (_topUsersMetric == m['key'] as String) return;
                    setState(() => _topUsersMetric = m['key'] as String);
                    _loadTopUsers();
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isActive ? AppConstants.goldColor : Colors.transparent,
                          width: 3,
                        ),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(m['icon'] as IconData,
                            size: 20,
                            color: isActive ? AppConstants.goldColor : AppColors.of(context).muted),
                        const SizedBox(height: 4),
                        Text(m['label'] as String,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
                              color: isActive ? AppColors.of(context).ink : AppColors.of(context).muted,
                            )),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        // ── Time filter bar ──────────────────────────────────────────────────
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _topUsersFilterChip('This Week', 'week'),
                const SizedBox(width: 8),
                _topUsersFilterChip('This Month', 'month'),
                const SizedBox(width: 8),
                _topUsersFilterChip('Custom Range', 'custom'),
                if (_topUsersFilter == 'custom' && _topUsersCustomRange != null) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppConstants.goldColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.date_range_rounded, size: 12, color: AppConstants.goldColor),
                        const SizedBox(width: 4),
                        Text(
                          '${_fmtDate(_topUsersCustomRange!.start)} – ${_fmtDate(_topUsersCustomRange!.end)}',
                          style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        // ── List ─────────────────────────────────────────────────────────────
        Expanded(
          child: _topUsersLoading
              ? const Center(child: CircularProgressIndicator())
              : _topUsers.isEmpty
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.leaderboard_outlined, size: 64, color: AppColors.of(context).muted),
                        const SizedBox(height: 12),
                        Text('No activity in this period',
                            style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 16)),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: _loadTopUsers,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Refresh'),
                        ),
                      ]),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadTopUsers,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        itemCount: _topUsers.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (ctx, i) => _buildTopUserTile(i, _topUsers[i]),
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _topUsersFilterChip(String label, String value) {
    final isSelected = _topUsersFilter == value;
    return GestureDetector(
      onTap: () async {
        if (value == 'custom') {
          final range = await showDateRangePicker(
            context: context,
            firstDate: DateTime(2024),
            lastDate: DateTime.now(),
            initialDateRange: _topUsersCustomRange ??
                DateTimeRange(
                  start: DateTime.now().subtract(const Duration(days: 7)),
                  end: DateTime.now(),
                ),
            builder: (ctx, child) => Theme(
              data: Theme.of(ctx).copyWith(
                colorScheme: const ColorScheme.light(
                  primary: AppConstants.inkColor,
                  onPrimary: Colors.white,
                  secondary: AppConstants.goldColor,
                  onSecondary: Colors.white,
                ),
              ),
              child: child!,
            ),
          );
          if (range == null) return;
          setState(() { _topUsersFilter = 'custom'; _topUsersCustomRange = range; });
        } else {
          setState(() => _topUsersFilter = value);
        }
        _loadTopUsers();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.of(context).ink : AppColors.of(context).surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? AppColors.of(context).ink : AppColors.of(context).border,
          ),
          boxShadow: isSelected
              ? [BoxShadow(color: AppConstants.inkColor.withValues(alpha: 0.2), blurRadius: 6, offset: const Offset(0, 2))]
              : [],
        ),
        child: Text(
          label,
          style: GoogleFonts.dmSans(
            color: isSelected ? Colors.white : AppColors.of(context).text,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  Widget _buildTopUserTile(int index, Map<String, dynamic> user) {
    final rank = index + 1;
    final score = (user['score'] as num?)?.toInt() ?? 0;
    final avatarUrl = user['avatar_url'] as String?;
    final name = (user['name'] as String?)?.isNotEmpty == true ? user['name'] as String : 'Unknown';
    final rawUsername = user['username'] as String? ?? '';
    final uid = user['uid'] as String? ?? '';

    // Rank colours
    Color rankBg;
    Color rankText;
    if (rank == 1) { rankBg = const Color(0xFFFFD700); rankText = Colors.white; }
    else if (rank == 2) { rankBg = const Color(0xFFC0C0C0); rankText = Colors.white; }
    else if (rank == 3) { rankBg = const Color(0xFFCD7F32); rankText = Colors.white; }
    else { rankBg = AppColors.of(context).card; rankText = AppColors.of(context).muted; }

    // Metric label / icon based on current filter
    final IconData metricIcon;
    final String metricLabel;
    switch (_topUsersMetric) {
      case 'likes':
        metricIcon = Icons.favorite_rounded;
        metricLabel = score == 1 ? '1 like' : '$score likes';
        break;
      case 'comments':
        metricIcon = Icons.chat_bubble_rounded;
        metricLabel = score == 1 ? '1 comment' : '$score comments';
        break;
      default: // 'posts'
        metricIcon = Icons.article_rounded;
        metricLabel = score == 1 ? '1 post' : '$score posts';
    }

    return Material(
      color: AppColors.of(context).surface,
      borderRadius: BorderRadius.circular(12),
      elevation: rank <= 3 ? 1.5 : 0,
      shadowColor: rank <= 3 ? AppConstants.goldColor.withValues(alpha: 0.25) : Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          final userModel = UserModel(
            uid: uid,
            name: name,
            username: rawUsername.startsWith('@') ? rawUsername.substring(1) : rawUsername,
            email: '',
            categories: [],
            profileImageUrl: avatarUrl,
            createdAt: DateTime.now(),
          );
          _showComposeNotificationSheet(userModel);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              // Rank badge
              Container(
                width: 34, height: 34,
                decoration: BoxDecoration(shape: BoxShape.circle, color: rankBg),
                child: Center(
                  child: Text('$rank',
                      style: TextStyle(color: rankText, fontWeight: FontWeight.bold, fontSize: 14)),
                ),
              ),
              const SizedBox(width: 12),
              // Avatar
              CircleAvatar(
                radius: 22,
                backgroundColor: AppConstants.goldColor.withValues(alpha: 0.15),
                backgroundImage: avatarUrl != null ? ImageUtil.getImageProvider(avatarUrl) : null,
                child: avatarUrl == null
                    ? Text(name[0].toUpperCase(),
                        style: const TextStyle(color: AppConstants.goldColor, fontWeight: FontWeight.bold))
                    : null,
              ),
              const SizedBox(width: 12),
              // Name + username + metric badge
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: AppColors.of(context).text),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text(rawUsername.startsWith('@') ? rawUsername : '@$rawUsername',
                        style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 12)),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(metricIcon, size: 13, color: AppConstants.goldColor),
                        const SizedBox(width: 4),
                        Text(metricLabel,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              color: AppConstants.inkColor,
                              fontWeight: FontWeight.w600,
                            )),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Send button
              Container(
                width: 36, height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppConstants.goldColor.withValues(alpha: 0.1),
                ),
                child: const Icon(Icons.send_rounded, color: AppConstants.goldColor, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtDate(DateTime d) => '${d.day}/${d.month}/${d.year}';
}

// ═══════════════════════════════════════════════════════════════════════════
// Phase 2 — dashboard-home section grid models
// ═══════════════════════════════════════════════════════════════════════════

class _AdminSection {
  final AdminPage page;
  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;

  const _AdminSection(this.page, this.icon, this.title, this.subtitle, this.accent);
}

class _AdminSectionGroup {
  final String title;
  final IconData icon;
  final List<_AdminSection> sections;

  const _AdminSectionGroup({required this.title, required this.icon, required this.sections});
}
