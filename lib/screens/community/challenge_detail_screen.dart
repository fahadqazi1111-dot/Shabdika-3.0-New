// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../utils/time_util.dart';
import '../../services/supabase_service.dart';
import '../../models/user_model.dart';
import '../../models/post_model.dart';
import '../../models/admin_models.dart';
import '../../widgets/badge_icon.dart';
import '../home_screen.dart';
import '../post_detail_screen.dart';
import '../profile_screen.dart';

class ChallengeDetailScreen extends StatefulWidget {
  final Map<String, dynamic> challenge;
  const ChallengeDetailScreen({super.key, required this.challenge});

  @override
  State<ChallengeDetailScreen> createState() => _ChallengeDetailScreenState();
}

class _ChallengeDetailScreenState extends State<ChallengeDetailScreen>
    with SingleTickerProviderStateMixin {
  final SupabaseService _service = SupabaseService.instance;

  late TabController _tabController;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  String _formatCountdown(Duration d) {
    if (d.inDays > 0) {
      return '${d.inDays}d ${d.inHours.remainder(24).toString().padLeft(2, '0')}h ${d.inMinutes.remainder(60).toString().padLeft(2, '0')}m';
    }
    return '${d.inHours.toString().padLeft(2, '0')}:${d.inMinutes.remainder(60).toString().padLeft(2, '0')}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
  }

  String _formatDate(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  CommunityChallenge _fallback() {
    final c = widget.challenge;
    return CommunityChallenge(
      id: c['id']?.toString() ?? '',
      title: c['title']?.toString() ?? 'Challenge',
      description: c['description']?.toString() ?? '',
      badgeIcon: c['badgeIcon']?.toString() ?? 'stars',
      createdAt: DateTime.now(),
      status: c['status']?.toString() ?? 'upcoming',
      category: c['category']?.toString() ?? 'Poetry & Ghazal',
    );
  }

  @override
  Widget build(BuildContext context) {
    final challengeId = widget.challenge['id']?.toString() ?? '';
    final col = AppColors.of(context);

    return StreamBuilder<CommunityChallenge?>(
      stream: _service.getChallengeStream(challengeId),
      builder: (context, snap) {
        final challenge = snap.data ?? _fallback();
        final status = challenge.challengeStatus;
        final now = DateTime.now();

        Duration remaining = Duration.zero;
        if (status == ChallengeStatus.upcoming && challenge.startDate != null) {
          remaining = challenge.startDate!.difference(now);
          if (remaining.isNegative) remaining = Duration.zero;
        } else if (status == ChallengeStatus.active && challenge.endDate != null) {
          remaining = challenge.endDate!.difference(now);
          if (remaining.isNegative) remaining = Duration.zero;
        }

        return Scaffold(
          backgroundColor: col.bg,
          body: status == ChallengeStatus.upcoming
              ? _buildUpcomingView(challenge, remaining, col)
              : _buildLiveView(challenge, remaining, col, status),
        );
      },
    );
  }

  // ─── Header sliver (shared) ──────────────────────────────────────────────

  Widget _headerSliver(CommunityChallenge c, Duration remaining, Color phaseColor, String phaseLabel, AppColors col) {
    return SliverAppBar(
      expandedHeight: 200,
      pinned: true,
      backgroundColor: col.surface,
      foregroundColor: col.text,
      surfaceTintColor: Colors.transparent,
      flexibleSpace: FlexibleSpaceBar(
        background: Stack(
          fit: StackFit.expand,
          children: [
            if (c.bannerUrl != null && c.bannerUrl!.isNotEmpty)
              Image(image: ImageUtil.getImageProvider(c.bannerUrl!), fit: BoxFit.cover)
            else
              Container(color: col.ink),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black.withOpacity(0.7)],
                ),
              ),
            ),
            Positioned(
              top: 12, right: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: phaseColor, borderRadius: BorderRadius.circular(8)),
                child: Text(phaseLabel, style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 1)),
              ),
            ),
            if (remaining > Duration.zero)
              Positioned(
                bottom: 48, right: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: Colors.black.withOpacity(0.6), borderRadius: BorderRadius.circular(8)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.timer_outlined, color: Colors.white, size: 13),
                      const SizedBox(width: 4),
                      Text(_formatCountdown(remaining), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold, fontFamily: 'monospace')),
                    ],
                  ),
                ),
              ),
            Positioned(
              bottom: 12, left: 16, right: 16,
              child: Text(c.title, style: GoogleFonts.playfairDisplay(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold), maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }

  // ─── UPCOMING view ───────────────────────────────────────────────────────

  Widget _buildUpcomingView(CommunityChallenge c, Duration remaining, AppColors col) {
    return NestedScrollView(
      headerSliverBuilder: (_, __) => [_headerSliver(c, remaining, Colors.blue, 'UPCOMING', col)],
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 80),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Category chip
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(color: col.ink.withOpacity(0.1), borderRadius: BorderRadius.circular(8)),
              child: Text(c.category, style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: col.ink)),
            ),
            const SizedBox(height: 20),

            // Countdown card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.blue.withOpacity(0.06),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.blue.withOpacity(0.2)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.hourglass_top_rounded, size: 40, color: Colors.blue),
                  const SizedBox(height: 12),
                  Text("Challenge Starts In", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
                  const SizedBox(height: 10),
                  if (remaining > Duration.zero)
                    Text(_formatCountdown(remaining), style: GoogleFonts.dmSans(fontSize: 30, fontWeight: FontWeight.bold, color: Colors.blue))
                  else
                    Text("Starting soon...", style: GoogleFonts.dmSans(fontSize: 16, color: Colors.blue)),
                  const SizedBox(height: 8),
                  if (c.startDate != null)
                    Text("Starts: ${_formatDate(c.startDate!)}", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                  if (c.endDate != null)
                    Text("Ends: ${_formatDate(c.endDate!)}", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                ],
              ),
            ),
            const SizedBox(height: 20),

            if (c.description.isNotEmpty) ...[
              Text("About This Challenge", style: GoogleFonts.playfairDisplay(fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
              const SizedBox(height: 8),
              Text(c.description, style: GoogleFonts.dmSans(fontSize: 14, color: col.subtext, height: 1.6)),
              const SizedBox(height: 20),
            ],

            // Rewards card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: col.gold.withOpacity(0.06),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: col.gold.withOpacity(0.2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(Icons.emoji_events_rounded, color: col.gold, size: 18),
                    const SizedBox(width: 8),
                    Text("Rewards", style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: col.gold)),
                  ]),
                  const SizedBox(height: 12),
                  _rewardRow('🥇', '1st Place', c.rewardBadge, col),
                  _rewardRow('🥈', '2nd Place', c.rewardBadge2nd, col),
                  _rewardRow('🥉', '3rd Place', c.rewardBadge3rd, col),
                  if (c.rewardDescription.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(c.rewardDescription, style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rewardRow(String medal, String place, String badgeId, AppColors col) {
    final badge = kPredefinedBadges.where((b) => b.id == badgeId).firstOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text(medal, style: const TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Text(place, style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w600, color: col.text)),
          if (badge != null) ...[
            const SizedBox(width: 8),
            Text(badge.emoji, style: const TextStyle(fontSize: 14)),
            const SizedBox(width: 4),
            Text(badge.label, style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
          ],
        ],
      ),
    );
  }

  // ─── ACTIVE / ENDED view ─────────────────────────────────────────────────

  Widget _buildLiveView(CommunityChallenge c, Duration remaining, AppColors col, ChallengeStatus status) {
    final isActive = status == ChallengeStatus.active;
    final phaseColor = isActive ? Colors.green : Colors.grey.shade600;
    final phaseLabel = isActive ? 'ACTIVE' : (status == ChallengeStatus.resultsAnnounced ? 'RESULTS' : 'ENDED');
    final tabLabels = isActive ? ['Submissions', 'Leaderboard'] : ['Winners', 'All Submissions'];

    return NestedScrollView(
      headerSliverBuilder: (_, __) => [
        _headerSliver(c, remaining, phaseColor, phaseLabel, col),
        SliverToBoxAdapter(
          child: Container(
            color: col.surface,
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (c.description.isNotEmpty) ...[
                  Text(c.description, style: GoogleFonts.dmSans(fontSize: 13, color: col.subtext, height: 1.5), maxLines: 3, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 10),
                ],
                Wrap(spacing: 8, runSpacing: 6, children: [
                  _chip(Icons.category_rounded, c.category, col.ink, col),
                  _chip(Icons.people_outline_rounded, "${c.participants.length} joined", col.muted, col),
                  if (isActive) _chip(Icons.how_to_vote_outlined, "Vote for the best", Colors.green, col),
                ]),
              ],
            ),
          ),
        ),
        SliverPersistentHeader(
          pinned: true,
          delegate: _StickyTabBar(
            tabBar: TabBar(
              controller: _tabController,
              labelColor: col.ink,
              unselectedLabelColor: col.muted,
              indicatorColor: col.ink,
              indicatorWeight: 2,
              labelStyle: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold),
              unselectedLabelStyle: GoogleFonts.dmSans(fontSize: 13),
              tabs: tabLabels.map((t) => Tab(text: t)).toList(),
            ),
            color: col.surface,
            borderColor: col.border,
          ),
        ),
      ],
      body: TabBarView(
        controller: _tabController,
        children: isActive ? [
          _SubmissionsTab(key: ValueKey('sub_${c.id}'), challengeId: c.id, category: c.category, startTime: c.startDate, service: _service, col: col, canVote: true),
          _VoteLeaderboardTab(key: ValueKey('lb_${c.id}'), challengeId: c.id, service: _service, col: col),
        ] : [
          _WinnersTab(challenge: c, service: _service, col: col),
          _SubmissionsTab(key: ValueKey('sub_ro_${c.id}'), challengeId: c.id, category: c.category, startTime: c.startDate, service: _service, col: col, canVote: false),
        ],
      ),
    );
  }

  Widget _chip(IconData icon, String label, Color color, AppColors col) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: color.withOpacity(0.08), borderRadius: BorderRadius.circular(8), border: Border.all(color: color.withOpacity(0.2))),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(label, style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Submissions tab — with optional vote button
// ─────────────────────────────────────────────────────────────────────────────
class _SubmissionsTab extends StatefulWidget {
  final String challengeId;
  final String category;
  final DateTime? startTime;
  final SupabaseService service;
  final AppColors col;
  final bool canVote;

  const _SubmissionsTab({
    super.key,
    required this.challengeId,
    required this.category,
    required this.startTime,
    required this.service,
    required this.col,
    required this.canVote,
  });

  @override
  State<_SubmissionsTab> createState() => _SubmissionsTabState();
}

class _SubmissionsTabState extends State<_SubmissionsTab> {
  late final Stream<List<PostModel>> _postsStream;
  late final Stream<List<Map<String, dynamic>>> _leaderboardStream;
  late final Stream<String?> _voteStream;

  @override
  void initState() {
    super.initState();
    _postsStream = widget.service.getChallengePosts(widget.challengeId, category: widget.category, startTime: widget.startTime);
    _leaderboardStream = widget.service.getChallengeLeaderboard(widget.challengeId);
    _voteStream = widget.service.getUserVoteStream(widget.challengeId);
  }

  @override
  Widget build(BuildContext context) {
    final col = widget.col;
    return StreamBuilder<List<PostModel>>(
      stream: _postsStream,
      builder: (context, postsSnap) {
        if (postsSnap.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator(color: col.gold));
        }
        final posts = postsSnap.data ?? [];
        if (posts.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.article_outlined, size: 48, color: col.muted.withOpacity(0.4)),
                const SizedBox(height: 12),
                Text("No submissions yet", style: GoogleFonts.playfairDisplay(fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
                const SizedBox(height: 6),
                Text("Be the first to submit!", style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
              ],
            ),
          );
        }

        if (!widget.canVote) {
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
            itemCount: posts.length,
            itemBuilder: (_, i) => _PostCard(post: posts[i], col: col, voteCount: 0, isMyVote: false, canVote: false, onVote: null),
          );
        }

        return StreamBuilder<List<Map<String, dynamic>>>(
          stream: _leaderboardStream,
          builder: (context, lbSnap) {
            final voteCounts = <String, int>{
              for (final v in lbSnap.data ?? [])
                v['postId'] as String: (v['count'] as num? ?? 0).toInt()
            };
            final sorted = [...posts]..sort((a, b) => (voteCounts[b.id] ?? 0).compareTo(voteCounts[a.id] ?? 0));

            return StreamBuilder<String?>(
              stream: _voteStream,
              builder: (context, voteSnap) {
                final myVotedPostId = voteSnap.data;
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                  itemCount: sorted.length,
                  itemBuilder: (_, i) {
                    final post = sorted[i];
                    return _PostCard(
                      key: ValueKey(post.id),
                      post: post,
                      col: col,
                      rank: i + 1,
                      voteCount: voteCounts[post.id] ?? 0,
                      isMyVote: myVotedPostId == post.id,
                      canVote: true,
                      onVote: () => widget.service.voteForPost(
                        challengeId: widget.challengeId,
                        postId: post.id,
                        authorUid: post.authorUid,
                        authorName: post.authorName,
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Real-time vote leaderboard (active phase)
// ─────────────────────────────────────────────────────────────────────────────
class _VoteLeaderboardTab extends StatefulWidget {
  final String challengeId;
  final SupabaseService service;
  final AppColors col;

  const _VoteLeaderboardTab({super.key, required this.challengeId, required this.service, required this.col});

  @override
  State<_VoteLeaderboardTab> createState() => _VoteLeaderboardTabState();
}

class _VoteLeaderboardTabState extends State<_VoteLeaderboardTab> {
  late final Stream<List<Map<String, dynamic>>> _leaderboardStream;

  @override
  void initState() {
    super.initState();
    _leaderboardStream = widget.service.getChallengeLeaderboard(widget.challengeId);
  }

  @override
  Widget build(BuildContext context) {
    const medals = [Color(0xFFFFD700), Color(0xFFC0C0C0), Color(0xFFCD7F32)];
    final col = widget.col;

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _leaderboardStream,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator(color: col.gold));
        }
        final entries = snap.data ?? [];
        if (entries.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(40),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.leaderboard_outlined, size: 48, color: col.muted.withOpacity(0.4)),
                  const SizedBox(height: 12),
                  Text("No votes yet", style: GoogleFonts.playfairDisplay(fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
                  const SizedBox(height: 6),
                  Text("Vote for the best submission!", style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
                ],
              ),
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
          itemCount: entries.length,
          itemBuilder: (context, i) {
            final entry = entries[i];
            final authorName = entry['authorName']?.toString() ?? 'Unknown';
            final authorUid = entry['authorUid']?.toString() ?? '';
            final count = (entry['count'] as num? ?? 0).toInt();
            final color = i < 3 ? medals[i] : col.muted;

            return GestureDetector(
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: authorUid))),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: i < 3 ? color.withOpacity(0.06) : col.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: i < 3 ? color.withOpacity(0.25) : col.border),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: i < 3
                          ? Icon(Icons.emoji_events_rounded, color: color, size: 18)
                          : Text("#${i + 1}", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: color, fontSize: 13)),
                    ),
                    const SizedBox(width: 8),
                    FutureBuilder<UserModel?>(
                      future: widget.service.getUserProfile(authorUid),
                      builder: (_, userSnap) {
                        final user = userSnap.data;
                        return UserAvatar(
                          name: authorName,
                          imageUrl: user?.profileImageUrl,
                          radius: 16,
                        );
                      },
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(authorName, style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: col.text), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), borderRadius: BorderRadius.circular(8)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.how_to_vote_rounded, size: 13, color: Colors.blue),
                          const SizedBox(width: 4),
                          Text("$count", style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.blue)),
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
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Winners tab (ended / results_announced)
// ─────────────────────────────────────────────────────────────────────────────
class _WinnersTab extends StatelessWidget {
  final CommunityChallenge challenge;
  final SupabaseService service;
  final AppColors col;

  const _WinnersTab({required this.challenge, required this.service, required this.col});

  @override
  Widget build(BuildContext context) {
    const medals = [Color(0xFFFFD700), Color(0xFFC0C0C0), Color(0xFFCD7F32)];
    const positions = ['1st Place', '2nd Place', '3rd Place'];
    final badgeIds = [challenge.rewardBadge, challenge.rewardBadge2nd, challenge.rewardBadge3rd];

    if (challenge.winnerUids.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.emoji_events_outlined, size: 56, color: col.gold.withOpacity(0.4)),
              const SizedBox(height: 12),
              Text("Results Pending", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
              const SizedBox(height: 6),
              Text("Winners will be announced soon", style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 100),
      children: [
        Text("🏆 Final Results", style: GoogleFonts.playfairDisplay(fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 16),
        ...challenge.winnerUids.asMap().entries.take(3).map((e) {
          final i = e.key;
          final uid = e.value;
          final color = medals[i < 3 ? i : 2];
          final position = positions[i < 3 ? i : 2];
          final badgeId = badgeIds[i < 3 ? i : 2];
          final badge = kPredefinedBadges.where((b) => b.id == badgeId).firstOrNull;

          return FutureBuilder<UserModel?>(
            future: service.getUserProfile(uid),
            builder: (context, snap) {
              if (snap.data == null && snap.connectionState == ConnectionState.waiting) {
                return Container(height: 72, margin: const EdgeInsets.only(bottom: 12), decoration: BoxDecoration(color: col.surface, borderRadius: BorderRadius.circular(16)));
              }
              final user = snap.data;
              if (user == null) return const SizedBox.shrink();
              return GestureDetector(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: uid))),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.07),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: color.withOpacity(0.3)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.emoji_events_rounded, color: color, size: 28),
                      const SizedBox(width: 12),
                      CircleAvatar(radius: 22, backgroundImage: ImageUtil.getImageProvider(user.profileImageUrl)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(user.name, style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.bold, color: col.text), maxLines: 1, overflow: TextOverflow.ellipsis),
                            Row(
                              children: [
                                Text(position, style: GoogleFonts.dmSans(fontSize: 12, color: color, fontWeight: FontWeight.w600)),
                                if (badge != null) ...[
                                  const SizedBox(width: 6),
                                  Text("${badge.emoji} ${badge.label}", style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                      ...user.badges.take(2).map((b) => BadgeIcon(badgeId: b, size: 18)),
                    ],
                  ),
                ),
              );
            },
          );
        }),

        if (challenge.rewardDescription.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.workspace_premium_outlined, size: 14, color: col.gold),
              const SizedBox(width: 6),
              Expanded(child: Text(challenge.rewardDescription, style: GoogleFonts.dmSans(fontSize: 12, color: col.muted))),
            ],
          ),
        ],
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Post card (with optional vote button)
// ─────────────────────────────────────────────────────────────────────────────
class _PostCard extends StatelessWidget {
  final PostModel post;
  final AppColors col;
  final int voteCount;
  final bool isMyVote;
  final bool canVote;
  final int? rank;
  final VoidCallback? onVote;

  const _PostCard({
    super.key,
    required this.post,
    required this.col,
    required this.voteCount,
    required this.isMyVote,
    required this.canVote,
    this.rank,
    this.onVote,
  });

  Color _rankColor(int r) {
    if (r == 1) return const Color(0xFFFFD700);
    if (r == 2) return const Color(0xFFC0C0C0);
    if (r == 3) return const Color(0xFFCD7F32);
    return Colors.grey.shade400;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post))),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isMyVote ? Colors.blue.withOpacity(0.04) : col.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: isMyVote ? Colors.blue.withOpacity(0.3) : col.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (rank != null) ...[
                  Container(
                    width: 26, height: 26,
                    decoration: BoxDecoration(
                      color: rank! <= 3 ? _rankColor(rank!).withOpacity(0.15) : col.bg,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Text("#$rank", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 10, color: _rankColor(rank!))),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                CircleAvatar(radius: 15, backgroundImage: ImageUtil.getImageProvider(post.authorImage)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(post.authorName, style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: col.text), maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text(TimeUtil.formatRelative(post.createdAt), style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                    ],
                  ),
                ),
                // Vote button
                if (canVote)
                  GestureDetector(
                    onTap: onVote,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: isMyVote ? Colors.blue : Colors.blue.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.blue.withOpacity(isMyVote ? 0 : 0.2)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(isMyVote ? Icons.how_to_vote_rounded : Icons.how_to_vote_outlined, size: 14, color: isMyVote ? Colors.white : Colors.blue),
                          const SizedBox(width: 5),
                          Text("$voteCount", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: isMyVote ? Colors.white : Colors.blue)),
                        ],
                      ),
                    ),
                  )
                else if (voteCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: Colors.blue.withOpacity(0.08), borderRadius: BorderRadius.circular(8)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.how_to_vote_outlined, size: 13, color: Colors.blue),
                        const SizedBox(width: 4),
                        Text("$voteCount", style: GoogleFonts.dmSans(fontSize: 12, color: Colors.blue, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
              ],
            ),
            if (post.title != null && post.title!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(post.title!, style: GoogleFonts.playfairDisplay(fontSize: 15, fontWeight: FontWeight.bold, color: col.text), maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
            if (post.content != null && post.content!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(post.content!, style: GoogleFonts.dmSans(fontSize: 13, color: col.subtext, height: 1.5), maxLines: 3, overflow: TextOverflow.ellipsis),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                _stat(Icons.favorite_border_rounded, post.likesCount, col),
                const SizedBox(width: 14),
                _stat(Icons.chat_bubble_outline_rounded, post.commentsCount, col),
                const SizedBox(width: 14),
                _stat(Icons.repeat_rounded, post.repostsCount, col),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _stat(IconData icon, int count, AppColors col) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: col.muted),
        const SizedBox(width: 4),
        Text("$count", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Sticky tab bar delegate
// ─────────────────────────────────────────────────────────────────────────────
class _StickyTabBar extends SliverPersistentHeaderDelegate {
  final TabBar tabBar;
  final Color color;
  final Color borderColor;

  const _StickyTabBar({required this.tabBar, required this.color, required this.borderColor});

  @override
  double get minExtent => tabBar.preferredSize.height + 1;
  @override
  double get maxExtent => tabBar.preferredSize.height + 1;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      Container(
        color: color,
        child: Column(children: [tabBar, Divider(height: 1, color: borderColor)]),
      );

  @override
  bool shouldRebuild(_StickyTabBar old) => old.color != color || old.borderColor != borderColor;
}
