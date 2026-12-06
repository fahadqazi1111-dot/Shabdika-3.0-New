import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/auth_service.dart';
import '../../services/rewards_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';
import 'competitions_tab.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Rewards destination.
///
/// Top-level "Rewards" screen with two tabs:
///   1. Monthly Points & Gifts — points dashboard, streak, leaderboard
///   2. Competitions & Certificates — competition browser + My Certificates
/// ─────────────────────────────────────────────────────────────────────────

class RewardsDashboardScreen extends StatefulWidget {
  const RewardsDashboardScreen({super.key});

  @override
  State<RewardsDashboardScreen> createState() => _RewardsDashboardScreenState();
}

class _RewardsDashboardScreenState extends State<RewardsDashboardScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          'Rewards',
          style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.white),
        ),
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: AppConstants.goldColor,
          indicatorWeight: 3,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white60,
          labelStyle: GoogleFonts.dmSans(fontWeight: FontWeight.w700, fontSize: 14),
          tabs: const [
            Tab(text: 'Points & Streak'),
            Tab(text: 'Competitions & Certificates'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: const [
          _PointsTab(),
          CompetitionsTab(),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TAB 1 — Monthly Points & Gifts
// ═══════════════════════════════════════════════════════════════════════════

class _PointsTab extends StatefulWidget {
  const _PointsTab();

  @override
  State<_PointsTab> createState() => _PointsTabState();
}

class _PointsTabState extends State<_PointsTab> with AutomaticKeepAliveClientMixin {
  final RewardsService _rewards = RewardsService.instance;
  PointsSummary? _summary;
  List<LeaderboardEntry> _leaderboard = [];
  List<LedgerEntry> _history = [];
  Future<List<MonthlyAward>>? _monthlyAwardsFuture;
  bool _loading = true;
  bool _historyExpanded = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final uid = AuthService.instance.currentUid;
    if (uid == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final results = await Future.wait([
      _rewards.getPointsSummary(uid),
      _rewards.getMonthlyLeaderboard(limit: 20),
      _rewards.getPointsHistory(uid, limit: 30),
    ]);
    if (!mounted) return;
    setState(() {
      _summary = results[0] as PointsSummary?;
      _leaderboard = results[1] as List<LeaderboardEntry>;
      _history = results[2] as List<LedgerEntry>;
      _loading = false;
    });
  }

  Future<void> _refresh() async {
    // Re-fetch the Monthly Awards badge too — it used to be cached forever,
    // so a removed award kept showing until a full app restart.
    final uid = AuthService.instance.currentUid;
    if (uid != null) _monthlyAwardsFuture = _rewards.getMonthlyAwards(uid);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final col = AppColors.of(context);

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      color: AppConstants.inkColor,
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          _buildPointsHero(col),
          _buildMonthlyAwardsBadge(col),
          const SizedBox(height: 16),
          _buildStreakCard(col),
          const SizedBox(height: 16),
          _buildBreakdownCard(col),
          const SizedBox(height: 16),
          _buildLeaderboardCard(col),
          const SizedBox(height: 16),
          _buildHistoryCard(col),
          const SizedBox(height: 24),
          _buildEarnMoreCard(col),
        ],
      ),
    );
  }

  // ── Hero: total + monthly points ─────────────────────────────────────────

  Widget _buildPointsHero(AppColors col) {
    final s = _summary;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(color: AppConstants.inkColor.withValues(alpha: 0.25), blurRadius: 18, offset: const Offset(0, 8)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.stars_rounded, color: AppConstants.goldColor, size: 28),
              const SizedBox(width: 8),
              Text('Shabdika Rewards',
                  style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  s == null ? '—' : (s.rank != null ? 'Rank #${s.rank}' : 'Unranked'),
                  style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w700, color: AppConstants.goldColor),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${s?.monthlyPoints ?? 0}',
                style: GoogleFonts.dmSans(fontSize: 44, fontWeight: FontWeight.w800, color: Colors.white, height: 1),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('points this month',
                    style: GoogleFonts.dmSans(fontSize: 14, color: Colors.white70)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('Lifetime: ${s?.totalPoints ?? 0} points',
              style: GoogleFonts.dmSans(fontSize: 13, color: Colors.white60)),
        ],
      ),
    );
  }

  // ── Monthly Awards badge (lazy, once — silent fail) ─────────────────────

  Widget _buildMonthlyAwardsBadge(AppColors col) {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return const SizedBox.shrink();
    _monthlyAwardsFuture ??= _rewards.getMonthlyAwards(uid);
    return FutureBuilder<List<MonthlyAward>>(
      future: _monthlyAwardsFuture,
      builder: (context, snap) {
        if (!snap.hasData || snap.data!.isEmpty) return const SizedBox.shrink();
        final awards = snap.data!;
        return Column(
          children: [
            const SizedBox(height: 16),
            _card(
              col,
              title: 'Monthly Awards 🏆',
              icon: Icons.military_tech_rounded,
              child: Column(
                children: awards.map((a) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          const Icon(Icons.emoji_events_rounded, size: 18, color: AppConstants.goldColor),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(a.categoryLabel,
                                style: GoogleFonts.dmSans(fontSize: 13.5, fontWeight: FontWeight.w700, color: col.text)),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppConstants.goldColor.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(a.monthLabel,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11, fontWeight: FontWeight.w700, color: const Color(0xFF8A6D1B))),
                          ),
                          const SizedBox(width: 8),
                          Text('+${a.points} pts',
                              style: GoogleFonts.dmSans(
                                  fontSize: 13, fontWeight: FontWeight.w800, color: const Color(0xFF2E7D32))),
                        ],
                      ),
                    )).toList(),
              ),
            ),
          ],
        );
      },
    );
  }

  // ── Streak card with 30-day progress ─────────────────────────────────────

  Widget _buildStreakCard(AppColors col) {
    final streak = _summary?.streakDays ?? 0;
    final cycles = _summary?.streakCyclesCompleted ?? 0;
    final cycleProgress = streak % 30;
    final progress = (cycleProgress / 30).clamp(0.0, 1.0);

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('🔥', style: TextStyle(fontSize: 22)),
              const SizedBox(width: 8),
              Text('$streak-Day Streak',
                  style: GoogleFonts.dmSans(fontSize: 17, fontWeight: FontWeight.w800, color: col.text)),
              const Spacer(),
              if (cycles > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('$cycles cycle${cycles == 1 ? '' : 's'} done ✅',
                      style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.w700, color: const Color(0xFF8A6D1B))),
                ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 10,
              backgroundColor: col.border.withValues(alpha: 0.5),
              valueColor: const AlwaysStoppedAnimation(AppConstants.goldColor),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            streak >= 30
                ? 'Cycle complete! The next 30-day cycle has begun — you can win another +100 points.'
                : '$cycleProgress / 30 days — publish one post daily. Complete the cycle for +100 points! 🎯',
            style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted, height: 1.4),
          ),
        ],
      ),
    );
  }

  // ── Breakdown by activity ────────────────────────────────────────────────

  static const Map<String, IconData> _breakdownIcons = {
    'post': Icons.edit_note_rounded,
    'like': Icons.favorite_rounded,
    'comment': Icons.chat_bubble_rounded,
    'shares_batch': Icons.share_rounded,
    'streak_bonus_30': Icons.local_fire_department_rounded,
    'first_publication': Icons.celebration_rounded,
    'profile_complete': Icons.badge_rounded,
    'contest_participation': Icons.emoji_events_rounded,
    'monthly_award': Icons.military_tech_rounded,
  };

  Widget _buildBreakdownCard(AppColors col) {
    final breakdown = _summary?.breakdown ?? const <PointsBreakdown>[];
    return _card(
      col,
      title: 'Points Breakdown',
      icon: Icons.donut_small_rounded,
      child: breakdown.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('No points yet. Publish your first post! +5',
                  style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
            )
          : Column(
              children: breakdown.map((b) {
                final icon = _breakdownIcons[b.eventType] ?? Icons.star_outline_rounded;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(icon, size: 20, color: AppConstants.inkColor),
                      const SizedBox(width: 10),
                      Expanded(child: Text(b.label, style: GoogleFonts.dmSans(fontSize: 14, color: col.text))),
                      Text('${b.events}×',
                          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                      const SizedBox(width: 10),
                      Text('+${b.points}',
                          style: GoogleFonts.dmSans(
                              fontSize: 14, fontWeight: FontWeight.w800, color: const Color(0xFF2E7D32))),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }

  // ── Monthly leaderboard ──────────────────────────────────────────────────

  Widget _buildLeaderboardCard(AppColors col) {
    final entries = _leaderboard;
    return _card(
      col,
      title: 'Monthly Leaderboard',
      icon: Icons.leaderboard_rounded,
      child: entries.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('No score this month yet. You can still reach the top!',
                  style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
            )
          : Column(
              children: [
                for (int i = 0; i < entries.length; i++)
                  _buildLeaderboardRow(col, entries[i], i),
              ],
            ),
    );
  }

  Widget _buildLeaderboardRow(AppColors col, LeaderboardEntry e, int index) {
    final isMe = e.uid == AuthService.instance.currentUid;
    Widget rankBadge;
    if (e.rank == 1) {
      rankBadge = const Text('🥇', style: TextStyle(fontSize: 20));
    } else if (e.rank == 2) {
      rankBadge = const Text('🥈', style: TextStyle(fontSize: 20));
    } else if (e.rank == 3) {
      rankBadge = const Text('🥉', style: TextStyle(fontSize: 20));
    } else {
      rankBadge = Text('#${e.rank}',
          style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w700, color: col.muted));
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isMe ? AppConstants.goldColor.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: isMe ? Border.all(color: AppConstants.goldColor.withValues(alpha: 0.4)) : null,
      ),
      child: Row(
        children: [
          SizedBox(width: 34, child: Center(child: rankBadge)),
          UserAvatar(name: e.displayName ?? 'Writer', imageUrl: e.photoUrl, radius: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        e.displayName ?? 'Writer',
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 14, fontWeight: FontWeight.w700, color: col.text),
                      ),
                    ),
                    if (e.isVerified) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.verified_rounded, size: 14, color: AppConstants.inkColor),
                    ],
                  ],
                ),
                if (e.username != null && e.username!.isNotEmpty)
                  Text(e.username!, style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
              ],
            ),
          ),
          Text('${e.monthlyPoints} pts',
              style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w800, color: AppConstants.inkColor)),
        ],
      ),
    );
  }

  // ── Reward history ───────────────────────────────────────────────────────

  Widget _buildHistoryCard(AppColors col) {
    final visible = _historyExpanded ? _history : _history.take(5).toList();
    return _card(
      col,
      title: 'Reward History',
      icon: Icons.receipt_long_rounded,
      child: _history.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('Your history will appear here once you earn points.',
                  style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
            )
          : Column(
              children: [
                ...visible.map((h) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            h.points >= 0 ? Icons.add_circle_outline : Icons.remove_circle_outline,
                            size: 18,
                            color: h.points >= 0 ? const Color(0xFF2E7D32) : const Color(0xFFC62828),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(h.label,
                                    style: GoogleFonts.dmSans(fontSize: 13.5, color: col.text),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                                Text(
                                  _formatLedgerTime(h.createdAt),
                                  style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text('${h.points >= 0 ? '+' : ''}${h.points}',
                              style: GoogleFonts.dmSans(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: h.points >= 0 ? const Color(0xFF2E7D32) : const Color(0xFFC62828))),
                        ],
                      ),
                    )),
                if (_history.length > 5)
                  TextButton(
                    onPressed: () => setState(() => _historyExpanded = !_historyExpanded),
                    child: Text(_historyExpanded ? 'Show less' : 'Show all (${_history.length})',
                        style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w700, color: AppConstants.inkColor)),
                  ),
              ],
            ),
    );
  }

  String _formatLedgerTime(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }

  // ── How to earn more ─────────────────────────────────────────────────────

  Widget _buildEarnMoreCard(AppColors col) {
    const rows = [
      (Icons.edit_note_rounded, 'Publish a text or voice post', '+5'),
      (Icons.favorite_rounded, "Like another writer's post", '+2'),
      (Icons.chat_bubble_rounded, 'Write a meaningful comment', '+3'),
      (Icons.share_rounded, 'Every 3 unique shares', '+1'),
      (Icons.celebration_rounded, 'First publication bonus', '+10'),
      (Icons.badge_rounded, 'Complete your profile', '+10'),
      (Icons.local_fire_department_rounded, '30-day posting streak', '+100'),
    ];
    return _card(
      col,
      title: 'How to Earn Points',
      icon: Icons.tips_and_updates_rounded,
      child: Column(
        children: rows
            .map((r) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Icon(r.$1, size: 18, color: AppConstants.goldColor),
                      const SizedBox(width: 10),
                      Expanded(child: Text(r.$2, style: GoogleFonts.dmSans(fontSize: 13.5, color: col.text))),
                      Text(r.$3,
                          style: GoogleFonts.dmSans(
                              fontSize: 13.5, fontWeight: FontWeight.w800, color: const Color(0xFF2E7D32))),
                    ],
                  ),
                ))
            .toList(),
      ),
    );
  }

  Widget _card(AppColors col,
      {required String title, required IconData icon, required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppConstants.inkColor),
              const SizedBox(width: 8),
              Text(title,
                  style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w800, color: col.text)),
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}
