// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/image_util.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import '../../models/user_model.dart';
import '../home_screen.dart';
import '../../widgets/badge_icon.dart';
import '../rewards/rewards_dashboard_screen.dart';
import '../chat/chat_rooms_screen.dart';
import '../live/live_explore_screen.dart';
import '../../models/live_session_models.dart';
import '../../services/live_service.dart';
import 'challenge_detail_screen.dart';

class CommunityScreen extends StatefulWidget {
  const CommunityScreen({super.key});

  @override
  State<CommunityScreen> createState() => _CommunityScreenState();
}

class _CommunityScreenState extends State<CommunityScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  // Shabdika 3.0 — Live box hides when the admin disables the feature.
  late final Future<LiveConfig> _liveConfigFuture =
      LiveService.instance.loadConfig();

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverAppBar(
            floating: true,
            pinned: true,
            backgroundColor: col.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            title: Text(
              "Gatherings",
              style: GoogleFonts.playfairDisplay(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: col.text),
            ),
          ),
        ],
        body: SingleChildScrollView(
          // Shabdika 3.0 — floating glass dock clearance
          padding: EdgeInsets.fromLTRB(
              20, 0, 20, MediaQuery.of(context).padding.bottom + 100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 16),
              _buildChatEntry(col),
              const SizedBox(height: 14),
              _buildRewardsEntry(col),
              const SizedBox(height: 14),
              _buildLiveEntry(col),
              const SizedBox(height: 24),
              _buildSectionTitle("Challenges & Contests",
                  Icons.emoji_events_rounded, col),
              const SizedBox(height: 14),
              _buildChallengesSection(col),
              const SizedBox(height: 28),
              _buildSectionTitle(
                  "Top Voices", Icons.workspace_premium_rounded, col),
              const SizedBox(height: 14),
              _buildLeaderboard(col),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title, IconData icon, AppColors col) {
    return Row(
      children: [
        Icon(icon, size: 18, color: col.gold),
        const SizedBox(width: 8),
        Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: col.text)),
      ],
    );
  }

  /// Shabdika 2.0 Phase 2 — Chat rooms & messages entry.
  Widget _buildChatEntry(AppColors col) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const ChatRoomsScreen()),
      ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF2C1338), Color(0xFF4A145C)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: AppConstants.inkColor.withValues(alpha: 0.2),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.forum_rounded,
                  color: AppConstants.goldColor, size: 25),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Chat Rooms & Messages',
                    style: GoogleFonts.dmSans(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Join rooms and talk with fellow writers',
                    style: GoogleFonts.dmSans(
                        fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded,
                color: Colors.white70),
          ],
        ),
      ),
    );
  }

  /// Shabdika 2.0 — Rewards destination entry (points, streak, leaderboard,
  /// competitions & certificates).
  Widget _buildRewardsEntry(AppColors col) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const RewardsDashboardScreen()),
      ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: AppConstants.inkColor.withValues(alpha: 0.25),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.stars_rounded,
                  color: AppConstants.goldColor, size: 26),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Rewards & Certificates',
                    style: GoogleFonts.dmSans(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Earn points, build streaks, view certificates',
                    style: GoogleFonts.dmSans(
                        fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded,
                color: Colors.white70),
          ],
        ),
      ),
    );
  }

  /// Shabdika 3.0 — SHABDIKA PODCAST entry (multi-host live podcast).
  /// Hidden when the admin disables the feature (v3_settings.live_enabled).
  Widget _buildLiveEntry(AppColors col) {
    return FutureBuilder<LiveConfig>(
      future: _liveConfigFuture,
      builder: (context, snap) {
        final cfg = snap.data;
        if (cfg != null && !cfg.enabled) return const SizedBox.shrink();
        return GestureDetector(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const LiveExploreScreen()),
          ),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF6A0DAD), Color(0xFFFF3B5C)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFFF3B5C).withValues(alpha: 0.22),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.sensors_rounded,
                      color: Colors.white, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'Shabdika Podcast',
                            style: GoogleFonts.dmSans(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 5,
                                  height: 5,
                                  decoration: const BoxDecoration(
                                      color: Colors.white,
                                      shape: BoxShape.circle),
                                ),
                                const SizedBox(width: 4),
                                Text('LIVE',
                                    style: GoogleFonts.dmSans(
                                        fontSize: 9,
                                        fontWeight: FontWeight.w900,
                                        color: Colors.white,
                                        letterSpacing: 0.5)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Host podcasts · co-hosts · chat · gifts · recordings',
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: Colors.white70),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded,
                    color: Colors.white70),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildChallengesSection(AppColors col) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _supabaseService.getPublicChallengesStream(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(
              child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: CircularProgressIndicator(color: col.gold)));
        }
        final challenges = snapshot.data ?? [];
        if (challenges.isEmpty) {
          return Container(
            width: double.infinity,
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: col.border),
            ),
            child: Column(
              children: [
                Icon(Icons.emoji_events_outlined,
                    size: 48, color: col.gold.withOpacity(0.4)),
                const SizedBox(height: 12),
                Text("No Active Challenges",
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const SizedBox(height: 6),
                Text("New writing challenges coming soon!",
                    style: GoogleFonts.dmSans(
                        fontSize: 13, color: col.muted),
                    textAlign: TextAlign.center),
              ],
            ),
          );
        }
        return Column(
          children: challenges
              .map((c) => _ChallengeCard(
                  challenge: c, service: _supabaseService))
              .toList(),
        );
      },
    );
  }

  Widget _buildLeaderboard(AppColors col) {
    return StreamBuilder<List<UserModel>>(
      stream: _supabaseService.getTopVoicesStream(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(
              child: CircularProgressIndicator(color: col.gold));
        }
        final users = snapshot.data ?? [];
        if (users.isEmpty) {
          return Center(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text("No top voices yet.",
                      style: GoogleFonts.dmSans(color: col.muted))));
        }
        return Column(
          children: List.generate(users.length, (index) {
            final user = users[index];
            final rank = index + 1;
            Color rankColor = col.muted;
            IconData? rankIcon;
            if (rank == 1) {
              rankColor = const Color(0xFFFFD700);
              rankIcon = Icons.emoji_events_rounded;
            } else if (rank == 2) {
              rankColor = const Color(0xFFC0C0C0);
              rankIcon = Icons.emoji_events_rounded;
            } else if (rank == 3) {
              rankColor = const Color(0xFFCD7F32);
              rankIcon = Icons.emoji_events_rounded;
            }

            return GestureDetector(
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => ProfileScreen(uid: user.uid))),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: rank <= 3
                      ? rankColor.withOpacity(0.06)
                      : col.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: rank <= 3
                          ? rankColor.withOpacity(0.3)
                          : col.border),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 32,
                      child: rankIcon != null
                          ? Icon(rankIcon, color: rankColor, size: 20)
                          : Text("#$rank",
                              style: GoogleFonts.dmSans(
                                  fontWeight: FontWeight.bold,
                                  color: rankColor,
                                  fontSize: 13)),
                    ),
                    const SizedBox(width: 10),
                    UserAvatar(
                        name: user.name,
                        imageUrl: user.profileImageUrl,
                        radius: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                              child: Text(user.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      color: col.text))),
                          if (user.badges.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            // Limit to 2 badges to prevent overflow
                            ...user.badges
                                .take(2)
                                .map((b) => BadgeIcon(badgeId: b, size: 14)),
                          ],
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text("${user.publicPostsCount}",
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: col.text)),
                        Text("posts",
                            style: GoogleFonts.dmSans(
                                fontSize: 10, color: col.muted)),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  ChallengeCard
// ─────────────────────────────────────────────────────────────────────────────
class _ChallengeCard extends StatefulWidget {
  final Map<String, dynamic> challenge;
  final SupabaseService service;
  const _ChallengeCard(
      {required this.challenge, required this.service});

  @override
  State<_ChallengeCard> createState() => _ChallengeCardState();
}

class _ChallengeCardState extends State<_ChallengeCard> {
  Timer? _timer;
  Duration _remaining = Duration.zero;
  late DateTime _startDate;
  late DateTime _endDate;
  late String _phase;

  @override
  void initState() {
    super.initState();
    _parse();
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _parse() {
    final now = DateTime.now();
    final statusField = widget.challenge['status']?.toString() ?? 'upcoming';
    _startDate = widget.challenge['start_date'] != null ? DateTime.parse(widget.challenge['start_date']) : now;
    _endDate = widget.challenge['end_date'] != null ? DateTime.parse(widget.challenge['end_date']) : now.add(const Duration(days: 7));

    // Admin's status field is authoritative
    if (statusField == 'ended' || statusField == 'results_announced') {
      _phase = 'ended';
      _remaining = Duration.zero;
    } else if (statusField == 'active') {
      _phase = 'active';
      _remaining = _endDate.difference(now);
      if (_remaining.isNegative) _remaining = Duration.zero;
    } else {
      _phase = 'upcoming';
      _remaining = _startDate.difference(now);
      if (_remaining.isNegative) _remaining = Duration.zero;
    }
  }

  void _tick() {
    if (!mounted) return;
    _parse();
    setState(() {});
    if (_phase == 'ended') _timer?.cancel();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatCountdown(Duration d) {
    if (d.inDays > 0) {
      return '${d.inDays}d ${d.inHours.remainder(24).toString().padLeft(2, '0')}:${d.inMinutes.remainder(60).toString().padLeft(2, '0')}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
    }
    return '${d.inHours.toString().padLeft(2, '0')}:${d.inMinutes.remainder(60).toString().padLeft(2, '0')}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final c = widget.challenge;
    final title = c['title']?.toString() ?? "Untitled Challenge";
    final description = c['description']?.toString() ?? "";
    final prize = c['prize']?.toString() ?? "";
    final rewardDescription = c['rewardDescription']?.toString() ?? "";
    final bannerUrl = c['bannerUrl']?.toString();
    final participants = (c['participants'] as List?)?.length ?? 0;
    final winnerUids = List<String>.from(c['winner_uids'] ?? []);
    final cid = c['id']?.toString() ?? '';
    final category = c['category']?.toString() ?? '';

    Color phaseColor;
    String phaseLabel;
    switch (_phase) {
      case 'upcoming':
        phaseColor = Colors.blue;
        phaseLabel = "STARTS IN";
        break;
      case 'active':
        phaseColor = Colors.green;
        phaseLabel = "ENDS IN";
        break;
      default:
        phaseColor = Colors.grey;
        phaseLabel = "ENDED";
    }

    return GestureDetector(
      onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) =>
                  ChallengeDetailScreen(challenge: c))),
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: phaseColor.withOpacity(0.2)),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.04),
                blurRadius: 12,
                offset: const Offset(0, 4))
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Banner
            ClipRRect(
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(22)),
              child: Container(
                height: 120,
                width: double.infinity,
                color: AppConstants.inkColor,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (bannerUrl != null && bannerUrl.isNotEmpty)
                      Image(
                          image: ImageUtil.getImageProvider(bannerUrl),
                          fit: BoxFit.cover),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black.withOpacity(0.6)
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 12,
                      left: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                            color: phaseColor,
                            borderRadius: BorderRadius.circular(8)),
                        child: Text(phaseLabel,
                            style: GoogleFonts.dmSans(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                                letterSpacing: 1)),
                      ),
                    ),
                    if (_phase != 'ended')
                      Positioned(
                        top: 10,
                        right: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.6),
                              borderRadius: BorderRadius.circular(8)),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.timer_outlined,
                                  color: Colors.white, size: 13),
                              const SizedBox(width: 4),
                              Text(
                                _formatCountdown(_remaining),
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'monospace'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Positioned(
                      bottom: 12,
                      left: 14,
                      right: 14,
                      child: Text(
                        title,
                        style: GoogleFonts.playfairDisplay(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.bold),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (description.isNotEmpty) ...[
                    Text(description,
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            color: col.muted,
                            height: 1.5),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 12),
                  ],
                  // Stats row — use Wrap to prevent overflow
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (category.isNotEmpty)
                        _statChip(Icons.category_outlined, category, col.ink, col),
                      _statChip(Icons.people_outline_rounded,
                          "$participants joined", col.muted, col),
                      if (prize.isNotEmpty)
                        _statChip(Icons.emoji_events_outlined, prize,
                            col.gold, col),
                    ],
                  ),
                  if (rewardDescription.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(Icons.workspace_premium_outlined,
                            size: 13, color: col.gold),
                        const SizedBox(width: 5),
                        Expanded(
                            child: Text(rewardDescription,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11,
                                    color: col.gold,
                                    fontWeight: FontWeight.w600))),
                      ],
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (_phase != 'ended')
                    StreamBuilder<bool>(
                      stream: widget.service.isUserJoinedChallengeStream(cid),
                      builder: (context, joinedSnap) {
                        final uid = widget.service.currentUid;
                        final hasJoined = (joinedSnap.data ?? false) || 
                                          (uid != null && (c['participants'] as List?)?.contains(uid) == true);
                        if (hasJoined) {
                          return Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            decoration: BoxDecoration(
                              color: Colors.green.withOpacity(0.08),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.green.withOpacity(0.2)),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.check_circle_rounded, color: Colors.green, size: 18),
                                const SizedBox(width: 8),
                                Text(
                                  "Joined",
                                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.green),
                                ),
                              ],
                            ),
                          );
                        }
                        return SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: () async {
                              await widget.service.joinChallenge(cid);
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: col.ink,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              elevation: 0,
                            ),
                            child: Text(
                              "Join Challenge",
                              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                          ),
                        );
                      },
                    ),
                  if (winnerUids.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    _buildWinners(winnerUids, col),
                  ] else if (_phase != 'upcoming' && participants > 0) ...[
                    const SizedBox(height: 14),
                    _buildTop5(c, col),
                  ],
                  const SizedBox(height: 6),
                  // "Tap to view details" hint
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text("View Details",
                          style: GoogleFonts.dmSans(
                              fontSize: 12,
                              color: col.ink,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(width: 4),
                      Icon(Icons.arrow_forward_ios_rounded,
                          size: 11, color: col.ink),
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

  Widget _statChip(
      IconData icon, String label, Color color, AppColors col) {
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.15)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(label,
              style: GoogleFonts.dmSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: color)),
        ],
      ),
    );
  }

  Widget _buildWinners(List<String> winnerUids, AppColors col) {
    final medals = [
      const Color(0xFFFFD700),
      const Color(0xFFC0C0C0),
      const Color(0xFFCD7F32),
    ];
    final labels = ['1st Place', '2nd Place', '3rd Place'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.emoji_events_rounded,
                size: 15, color: col.gold),
            const SizedBox(width: 6),
            Text("Winners",
                style: GoogleFonts.dmSans(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
          ],
        ),
        const SizedBox(height: 8),
        ...winnerUids.asMap().entries.take(3).map((e) {
          final color = medals[e.key < 3 ? e.key : 2];
          final label = labels[e.key < 3 ? e.key : 2];
          return _WinnerTile(
              uid: e.value,
              rank: e.key + 1,
              color: color,
              label: label,
              service: widget.service,
              col: col);
        }),
      ],
    );
  }

  Widget _buildTop5(Map<String, dynamic> challenge, AppColors col) {
    final uids = ((challenge['participantUids'] as List?) ?? [])
        .take(5)
        .cast<String>()
        .toList();
    if (uids.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text("Top Participants",
            style: GoogleFonts.dmSans(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: col.text)),
        const SizedBox(height: 8),
        ...uids.asMap().entries.map((e) => _Top5UserTile(
            uid: e.value,
            rank: e.key + 1,
            service: widget.service,
            col: col)),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Sub-widgets
// ─────────────────────────────────────────────────────────────────────────────
class _Top5UserTile extends StatelessWidget {
  final String uid;
  final int rank;
  final SupabaseService service;
  final AppColors col;
  const _Top5UserTile(
      {required this.uid,
      required this.rank,
      required this.service,
      required this.col});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<UserModel?>(
      future: service.getUser(uid),
      builder: (context, snap) {
        final user = snap.data;
        if (user == null) return const SizedBox.shrink();
        return GestureDetector(
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => ProfileScreen(uid: uid))),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 22,
                  child: Text("#$rank",
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                          color: rank == 1
                              ? col.gold
                              : col.muted)),
                ),
                UserAvatar(
                    name: user.name,
                    imageUrl: user.profileImageUrl,
                    radius: 14),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(user.name,
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: col.text),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _WinnerTile extends StatelessWidget {
  final String uid;
  final int rank;
  final Color color;
  final String label;
  final SupabaseService service;
  final AppColors col;

  const _WinnerTile({
    required this.uid,
    required this.rank,
    required this.color,
    required this.label,
    required this.service,
    required this.col,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<UserModel?>(
      future: service.getUser(uid),
      builder: (context, snap) {
        final user = snap.data;
        if (user == null) return const SizedBox.shrink();
        return GestureDetector(
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => ProfileScreen(uid: uid))),
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: color.withOpacity(0.07),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: color.withOpacity(0.25)),
            ),
            child: Row(
              children: [
                Icon(Icons.emoji_events_rounded, color: color, size: 18),
                const SizedBox(width: 8),
                UserAvatar(
                    name: user.name,
                    imageUrl: user.profileImageUrl,
                    radius: 14),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(user.name,
                          style: GoogleFonts.dmSans(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: col.text),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      Text(label,
                          style: GoogleFonts.dmSans(
                              fontSize: 10,
                              color: color,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
                ...user.badges
                    .take(2)
                    .map((b) => BadgeIcon(badgeId: b, size: 16)),
              ],
            ),
          ),
        );
      },
    );
  }
}
