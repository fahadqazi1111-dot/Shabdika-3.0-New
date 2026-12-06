// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../services/supabase_service.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  WritingStatsWidget — full ERP-level analytics dashboard.
//  Shown in the "stats" tab of the profile screen.
//  Four inner tabs: Overview · Badges · Activity · Growth
// ─────────────────────────────────────────────────────────────────────────────
class WritingStatsWidget extends StatefulWidget {
  final String uid;
  const WritingStatsWidget({super.key, required this.uid});

  @override
  State<WritingStatsWidget> createState() => _WritingStatsWidgetState();
}

class _WritingStatsWidgetState extends State<WritingStatsWidget>
    with SingleTickerProviderStateMixin {
  Map<String, dynamic>? _stats;
  List<String> _badges = [];
  bool _loading = true;
  late final TabController _tab;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 4, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      SupabaseService.instance.getWritingStats(widget.uid),
      SupabaseService.instance.getUserProfile(widget.uid),
    ]);
    final stats   = results[0] as Map<String, dynamic>;
    final profile = results[1];
    if (mounted) {
      setState(() {
        _stats   = stats;
        _badges  = (profile as dynamic)?.badges as List<String>? ?? [];
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    if (_loading) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: CircularProgressIndicator(color: col.gold, strokeWidth: 2),
        ),
      );
    }
    if (_stats == null) return const SizedBox.shrink();

    final currentStreak  = _stats!['currentStreak']    as int;
    final longestStreak  = _stats!['longestStreak']     as int;
    final totalLast30    = _stats!['totalLast30']       as int;
    final weeklyAvg      = (_stats!['weeklyAverage']    as double);
    final dailyCounts    = Map<String, int>.from(_stats!['dailyCounts'] as Map);
    final commentsWeek   = _stats!['commentsThisWeek']  as int? ?? 0;
    final repostsWeek    = _stats!['repostsThisWeek']   as int? ?? 0;
    final followersWeek  = _stats!['followersThisWeek'] as int? ?? 0;

    return Column(
      children: [
        // ── Inner tab bar ──────────────────────────────────────────────────
        Container(
          color: col.surface,
          child: TabBar(
            controller: _tab,
            indicatorColor: col.gold,
            indicatorWeight: 2,
            labelColor: col.gold,
            unselectedLabelColor: col.muted,
            labelStyle: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold),
            unselectedLabelStyle: GoogleFonts.dmSans(fontSize: 11),
            tabs: const [
              Tab(text: 'Overview'),
              Tab(text: 'Badges'),
              Tab(text: 'Activity'),
              Tab(text: 'Growth'),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tab,
            children: [
              _OverviewTab(
                currentStreak: currentStreak,
                longestStreak: longestStreak,
                totalLast30: totalLast30,
                weeklyAvg: weeklyAvg,
                followersWeek: followersWeek,
                badges: _badges,
              ),
              _BadgesTab(badges: _badges),
              _ActivityTab(
                dailyCounts: dailyCounts,
                commentsWeek: commentsWeek,
                repostsWeek: repostsWeek,
                totalLast30: totalLast30,
              ),
              _GrowthTab(
                followersWeek: followersWeek,
                commentsWeek: commentsWeek,
                repostsWeek: repostsWeek,
                weeklyAvg: weeklyAvg,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Tab 1 — Overview
// ─────────────────────────────────────────────────────────────────────────────
class _OverviewTab extends StatelessWidget {
  final int currentStreak, longestStreak, totalLast30, followersWeek;
  final double weeklyAvg;
  final List<String> badges;

  const _OverviewTab({
    required this.currentStreak,
    required this.longestStreak,
    required this.totalLast30,
    required this.weeklyAvg,
    required this.followersWeek,
    required this.badges,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final isOwner = AuthService.instance.currentUid != null;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      children: [
        // ── Streak hero card ──────────────────────────────────────────────
        _StreakHeroCard(currentStreak: currentStreak, longestStreak: longestStreak),
        const SizedBox(height: 16),

        // ── 2×2 stat grid ─────────────────────────────────────────────────
        Row(children: [
          _StatTile(label: 'Posts (30 days)', value: '$totalLast30',
              icon: Icons.edit_note_rounded, color: col.ink),
          const SizedBox(width: 12),
          _StatTile(label: 'Weekly Avg', value: weeklyAvg.toStringAsFixed(1),
              icon: Icons.trending_up_rounded, color: const Color(0xFF00BA7C)),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _StatTile(label: 'New Followers', value: '+$followersWeek',
              icon: Icons.person_add_rounded, color: col.gold),
          const SizedBox(width: 12),
          _StatTile(label: 'Total Badges', value: '${badges.length}',
              icon: Icons.workspace_premium_rounded, color: const Color(0xFF9B30D0)),
        ]),
        const SizedBox(height: 24),

        // ── Badge highlights (3 most recent) ──────────────────────────────
        if (badges.isNotEmpty) ...[
          Text('Recent Badges',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8, runSpacing: 8,
            children: badges
                .take(3)
                .map((b) => _BadgeChip(badgeId: b, earned: true))
                .toList(),
          ),
          const SizedBox(height: 8),
          if (isOwner)
            GestureDetector(
              onTap: () {},
              child: Text('View all badges →',
                  style: GoogleFonts.dmSans(
                      fontSize: 13, color: col.ink, fontWeight: FontWeight.w600)),
            ),
        ] else ...[
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: col.gold.withOpacity(0.07),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: col.gold.withOpacity(0.2)),
            ),
            child: Row(children: [
              Icon(Icons.emoji_events_outlined, color: col.gold, size: 28),
              const SizedBox(width: 14),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('No badges yet',
                    style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: col.text)),
                Text('Post 5 times this week to earn your first badge!',
                    style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
              ])),
            ]),
          ),
        ],
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Tab 2 — Badges
// ─────────────────────────────────────────────────────────────────────────────
class _BadgesTab extends StatelessWidget {
  final List<String> badges;
  const _BadgesTab({required this.badges});

  static const _weeklyBadges = [
    {'id': 'hot_writer',       'label': 'Hot Writer',       'desc': '5+ posts in a week',    'icon': '✍️'},
    {'id': 'beloved',          'label': 'Beloved',          'desc': '20+ likes in a week',   'icon': '❤️'},
    {'id': 'spark',            'label': 'Spark',            'desc': '10+ comments received', 'icon': '💬'},
    {'id': 'active_commenter', 'label': 'Active Commenter', 'desc': '5+ comments made',      'icon': '🗣️'},
    {'id': 'connector',        'label': 'Connector',        'desc': '3+ reposts in a week',  'icon': '🔁'},
  ];

  static const _milestoneBadges = [
    // Shabdika 3.0 — the "Verified Creator — 100+ published posts" milestone
    // badge was REMOVED along with the automatic blue-tick rule. Verification
    // is manual (admin-granted) only, so it is no longer listed as a
    // publishing milestone.
    {'id': 'top_voice',      'label': 'Top Voice',        'desc': 'Community recognition',  'icon': '🎙️'},
    {'id': 'contest_winner', 'label': 'Contest Winner',   'desc': 'Won a writing challenge', 'icon': '🏆'},
    {'id': 'rising',         'label': 'Rising Star',      'desc': 'Trending writer',         'icon': '⭐'},
  ];

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      children: [
        _SectionHeader(title: 'Weekly Badges', subtitle: 'Reset every Monday'),
        const SizedBox(height: 12),
        ..._weeklyBadges.map((b) => _BadgeRow(
              badgeId: b['id']!,
              label: b['label']!,
              desc: b['desc']!,
              emoji: b['icon']!,
              earned: badges.contains(b['id']),
            )),
        const SizedBox(height: 24),
        _SectionHeader(title: 'Milestone Badges', subtitle: 'Permanent achievements'),
        const SizedBox(height: 12),
        ..._milestoneBadges.map((b) => _BadgeRow(
              badgeId: b['id']!,
              label: b['label']!,
              desc: b['desc']!,
              emoji: b['icon']!,
              earned: badges.contains(b['id']),
            )),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: col.ink.withOpacity(0.05),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: col.ink.withOpacity(0.1)),
          ),
          child: Row(children: [
            Icon(Icons.info_outline_rounded, color: col.ink, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Weekly badges refresh every Monday. Keep writing, commenting, and reposting to maintain them!',
                style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, height: 1.5),
              ),
            ),
          ]),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Tab 3 — Activity
// ─────────────────────────────────────────────────────────────────────────────
class _ActivityTab extends StatelessWidget {
  final Map<String, int> dailyCounts;
  final int commentsWeek, repostsWeek, totalLast30;

  const _ActivityTab({
    required this.dailyCounts,
    required this.commentsWeek,
    required this.repostsWeek,
    required this.totalLast30,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final counts  = dailyCounts.values.toList();
    final maxCnt  = counts.fold(0, (a, b) => a > b ? a : b);
    final todayKey = _todayKey();

    // Split last 30 days into 4 ISO weeks for the weekly breakdown table.
    final weeks = <String, int>{};
    dailyCounts.forEach((date, cnt) {
      final d  = DateTime.tryParse(date);
      if (d == null) return;
      final monday = d.subtract(Duration(days: d.weekday - 1));
      final wk = '${monday.month}/${monday.day}';
      weeks[wk] = (weeks[wk] ?? 0) + cnt;
    });

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      children: [
        // ── This week summary ─────────────────────────────────────────────
        _SectionHeader(title: 'This Week', subtitle: 'Mon → today'),
        const SizedBox(height: 12),
        Row(children: [
          _StatTile(label: 'Posts', value: _postsThisWeek(dailyCounts).toString(),
              icon: Icons.edit_rounded, color: col.ink),
          const SizedBox(width: 10),
          _StatTile(label: 'Comments', value: '$commentsWeek',
              icon: Icons.chat_bubble_outline_rounded, color: const Color(0xFF00BA7C)),
          const SizedBox(width: 10),
          _StatTile(label: 'Reposts', value: '$repostsWeek',
              icon: Icons.repeat_rounded, color: col.gold),
        ]),
        const SizedBox(height: 24),

        // ── 30-day bar chart ──────────────────────────────────────────────
        _SectionHeader(title: 'Writing Activity', subtitle: 'Last 30 days'),
        const SizedBox(height: 12),
        SizedBox(
          height: 120,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: dailyCounts.entries.map((e) {
              final frac   = maxCnt == 0 ? 0.0 : (e.value / maxCnt).clamp(0.0, 1.0);
              final isToday = e.key == todayKey;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Tooltip(
                    message: '${e.key}\n${e.value} post${e.value == 1 ? '' : 's'}',
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 400),
                      height: frac == 0 ? 4 : (frac * 100).clamp(4.0, 100.0),
                      decoration: BoxDecoration(
                        color: frac == 0
                            ? col.shimmer
                            : isToday
                                ? col.gold
                                : col.ink.withOpacity(0.75),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: List.generate(dailyCounts.length, (i) {
            if (i % 7 != 0 && i != dailyCounts.length - 1) {
              return const Expanded(child: SizedBox.shrink());
            }
            final key = dailyCounts.keys.elementAt(i);
            final parts = key.split('-');
            final label = '${int.parse(parts[1])}/${int.parse(parts[2])}';
            return Expanded(
              child: Text(label,
                  style: GoogleFonts.dmSans(fontSize: 9, color: col.muted),
                  textAlign: TextAlign.center),
            );
          }),
        ),
        const SizedBox(height: 24),

        // ── Weekly breakdown table ─────────────────────────────────────────
        _SectionHeader(title: 'Weekly Breakdown', subtitle: '4-week history'),
        const SizedBox(height: 12),
        ...weeks.entries.map((e) => _WeekRow(weekLabel: 'Week of ${e.key}', postCount: e.value)),
      ],
    );
  }

  int _postsThisWeek(Map<String, int> counts) {
    final now = DateTime.now();
    final monday = now.subtract(Duration(days: now.weekday - 1));
    int total = 0;
    for (int i = 0; i <= now.weekday - 1; i++) {
      final d = monday.add(Duration(days: i));
      final key = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      total += counts[key] ?? 0;
    }
    return total;
  }

  String _todayKey() {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Tab 4 — Growth
// ─────────────────────────────────────────────────────────────────────────────
class _GrowthTab extends StatelessWidget {
  final int followersWeek, commentsWeek, repostsWeek;
  final double weeklyAvg;

  const _GrowthTab({
    required this.followersWeek,
    required this.commentsWeek,
    required this.repostsWeek,
    required this.weeklyAvg,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      children: [
        _SectionHeader(title: "This Week's Growth", subtitle: 'Last 7 days'),
        const SizedBox(height: 16),
        _GrowthCard(
          icon: Icons.people_rounded,
          label: 'New Followers',
          value: followersWeek,
          color: col.gold,
          description: followersWeek == 0
              ? 'No new followers this week yet.'
              : 'You gained $followersWeek new follower${followersWeek == 1 ? '' : 's'} this week!',
        ),
        const SizedBox(height: 12),
        _GrowthCard(
          icon: Icons.chat_bubble_rounded,
          label: 'Comments Made',
          value: commentsWeek,
          color: const Color(0xFF00BA7C),
          description: commentsWeek == 0
              ? 'Start engaging with the community!'
              : 'You wrote $commentsWeek comment${commentsWeek == 1 ? '' : 's'} this week.',
        ),
        const SizedBox(height: 12),
        _GrowthCard(
          icon: Icons.repeat_rounded,
          label: 'Reposts Made',
          value: repostsWeek,
          color: col.ink,
          description: repostsWeek == 0
              ? 'Repost great content to share it with your followers.'
              : 'You reposted $repostsWeek piece${repostsWeek == 1 ? '' : 's'} of content this week.',
        ),
        const SizedBox(height: 24),
        _SectionHeader(title: 'Pace', subtitle: 'Publishing cadence'),
        const SizedBox(height: 12),
        _PaceCard(weeklyAvg: weeklyAvg),
        const SizedBox(height: 24),
        // ── Tips ──────────────────────────────────────────────────────────
        _SectionHeader(title: 'Tips to Grow', subtitle: ''),
        const SizedBox(height: 12),
        _TipCard(
          icon: Icons.wb_sunny_rounded,
          color: col.gold,
          tip: 'Post at least once a day to maintain your streak and earn the Hot Writer badge.',
        ),
        const SizedBox(height: 8),
        _TipCard(
          icon: Icons.chat_bubble_outline_rounded,
          color: const Color(0xFF00BA7C),
          tip: 'Comment on 5 posts this week to earn the Active Commenter badge.',
        ),
        const SizedBox(height: 8),
        _TipCard(
          icon: Icons.repeat_rounded,
          color: col.ink,
          tip: 'Repost 3 pieces of content to earn the Connector badge.',
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Sub-widgets
// ─────────────────────────────────────────────────────────────────────────────

class _StreakHeroCard extends StatelessWidget {
  final int currentStreak, longestStreak;
  const _StreakHeroCard({required this.currentStreak, required this.longestStreak});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [col.gold.withOpacity(0.18), col.ink.withOpacity(0.08)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.gold.withOpacity(0.35)),
      ),
      child: Row(children: [
        Text(currentStreak > 0 ? '🔥' : '✍️',
            style: const TextStyle(fontSize: 44)),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              currentStreak > 0 ? '$currentStreak-Day Streak' : 'Start your streak!',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 22, fontWeight: FontWeight.bold, color: col.text),
            ),
            const SizedBox(height: 4),
            Text(
              currentStreak > 0
                  ? 'Keep writing daily to maintain it.'
                  : 'Post once a day to build your streak.',
              style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
            ),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('🏆', style: const TextStyle(fontSize: 20)),
          const SizedBox(height: 2),
          Text('Best: $longestStreak',
              style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: col.gold)),
        ]),
      ]),
    );
  }
}

class _StatTile extends StatelessWidget {
  final String label, value;
  final IconData icon;
  final Color color;
  const _StatTile({required this.label, required this.value, required this.icon, required this.color});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: color.withOpacity(0.07),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withOpacity(0.2)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(label,
                  style: GoogleFonts.dmSans(fontSize: 11, color: col.muted, fontWeight: FontWeight.w500),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ]),
          const SizedBox(height: 6),
          Text(value,
              style: GoogleFonts.dmSans(fontSize: 22, fontWeight: FontWeight.bold, color: color)),
        ]),
      ),
    );
  }
}

class _BadgeRow extends StatelessWidget {
  final String badgeId, label, desc, emoji;
  final bool earned;
  const _BadgeRow({required this.badgeId, required this.label, required this.desc, required this.emoji, required this.earned});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final earnedColor = AppConstants.goldColor;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: earned ? earnedColor.withOpacity(0.08) : col.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: earned ? earnedColor.withOpacity(0.4) : col.border,
          width: earned ? 1.5 : 1,
        ),
      ),
      child: Row(children: [
        Container(
          width: 44, height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: earned ? earnedColor.withOpacity(0.15) : col.shimmer,
          ),
          child: Center(
            child: Text(emoji,
                style: TextStyle(fontSize: 20, color: earned ? null : null)
                    .merge(earned ? const TextStyle() : const TextStyle()),
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(label,
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: earned ? col.text : col.muted)),
            if (earned) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: earnedColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('Earned',
                    style: GoogleFonts.dmSans(
                        fontSize: 10, color: earnedColor, fontWeight: FontWeight.bold)),
              ),
            ],
          ]),
          const SizedBox(height: 2),
          Text(desc,
              style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
        ])),
        Icon(
          earned ? Icons.check_circle_rounded : Icons.lock_outline_rounded,
          size: 20,
          color: earned ? earnedColor : col.muted.withOpacity(0.5),
        ),
      ]),
    );
  }
}

class _BadgeChip extends StatelessWidget {
  final String badgeId;
  final bool earned;
  const _BadgeChip({required this.badgeId, required this.earned});

  static const _labels = {
    'hot_writer': 'Hot Writer ✍️',
    'beloved': 'Beloved ❤️',
    'spark': 'Spark 💬',
    'active_commenter': 'Active Commenter 🗣️',
    'connector': 'Connector 🔁',
    'verified': 'Verified ✅',
    'top_voice': 'Top Voice 🎙️',
    'contest_winner': 'Contest Winner 🏆',
    'rising': 'Rising Star ⭐',
  };

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final label = _labels[badgeId] ?? badgeId;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: col.gold.withOpacity(0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.gold.withOpacity(0.35)),
      ),
      child: Text(label, style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w600, color: col.text)),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title, subtitle;
  const _SectionHeader({required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        if (subtitle.isNotEmpty)
          Text(subtitle,
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
      ],
    );
  }
}

class _WeekRow extends StatelessWidget {
  final String weekLabel;
  final int postCount;
  const _WeekRow({required this.weekLabel, required this.postCount});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    const maxExpected = 14;
    final frac = (postCount / maxExpected).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(children: [
        SizedBox(
          width: 80,
          child: Text(weekLabel,
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: frac,
              minHeight: 8,
              backgroundColor: col.shimmer,
              valueColor: AlwaysStoppedAnimation<Color>(col.ink.withOpacity(0.7)),
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 24,
          child: Text('$postCount',
              style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: col.text),
              textAlign: TextAlign.end),
        ),
      ]),
    );
  }
}

class _GrowthCard extends StatelessWidget {
  final IconData icon;
  final String label, description;
  final int value;
  final Color color;
  const _GrowthCard({required this.icon, required this.label, required this.value, required this.color, required this.description});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withOpacity(0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(children: [
        Container(
          width: 48, height: 48,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color.withOpacity(0.15)),
          child: Icon(icon, color: color, size: 22),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: col.text)),
          const SizedBox(height: 2),
          Text(description, style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, height: 1.4)),
        ])),
        Text(
          value >= 0 ? '+$value' : '$value',
          style: GoogleFonts.dmSans(fontSize: 24, fontWeight: FontWeight.bold, color: color),
        ),
      ]),
    );
  }
}

class _PaceCard extends StatelessWidget {
  final double weeklyAvg;
  const _PaceCard({required this.weeklyAvg});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    String pace;
    Color paceColor;
    if (weeklyAvg >= 7)      { pace = 'Daily Writer 🔥';  paceColor = col.gold; }
    else if (weeklyAvg >= 3) { pace = 'Active Writer ✍️'; paceColor = const Color(0xFF00BA7C); }
    else if (weeklyAvg >= 1) { pace = 'Casual Writer 📝'; paceColor = col.ink; }
    else                     { pace = 'Getting Started 🌱'; paceColor = col.muted; }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: paceColor.withOpacity(0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: paceColor.withOpacity(0.2)),
      ),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Publishing Pace', style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
          const SizedBox(height: 4),
          Text(pace, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text)),
        ])),
        Text(
          '${weeklyAvg.toStringAsFixed(1)}/wk',
          style: GoogleFonts.dmSans(fontSize: 20, fontWeight: FontWeight.bold, color: paceColor),
        ),
      ]),
    );
  }
}

class _TipCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tip;
  const _TipCard({required this.icon, required this.color, required this.tip});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.12)),
      ),
      child: Row(children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Text(tip, style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, height: 1.4)),
        ),
      ]),
    );
  }
}
