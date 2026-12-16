// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — SHABDIKA PODCAST hub
//
// Opened from the Community "Shabdika Podcast" box and the home header icon:
//   • Go Live hero (title → permission gate → session → room as main host)
//   • pending co-host invitations with one-tap accept/decline
//   • live now list (join as viewer) — realtime: an ended session is
//     removed the moment its row flips to `ended`, no refresh needed
//   • Recordings entry (saved podcast replays)
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;

import '../../models/live_session_models.dart';
import '../../services/auth_service.dart';
import '../../services/live_service.dart';
import '../gifting/gold_screen.dart';
import '../../utils/app_theme.dart';
import '../../utils/camera_permission.dart';
import '../../utils/constants.dart';
import '../../utils/mic_permission.dart';
import '../../widgets/skeleton_loading.dart';
import '../../widgets/user_avatar.dart';
import 'live_recordings_screen.dart';
import 'live_room_screen.dart';

class LiveExploreScreen extends StatefulWidget {
  const LiveExploreScreen({super.key});

  @override
  State<LiveExploreScreen> createState() => _LiveExploreScreenState();
}

class _LiveExploreScreenState extends State<LiveExploreScreen> {
  StreamSubscription? _sessionsSub;
  RealtimeChannel? _allSessionsCh;
  Timer? _inviteTimer;
  List<LiveSession>? _sessions;
  List<LiveInvite> _invites = [];
  LiveConfig _config = LiveConfig.fallback;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _loadConfig();
    _sessionsSub = LiveService.instance
        .activeSessionsStream(interval: const Duration(seconds: 15))
        .listen((list) {
      if (mounted) setState(() => _sessions = list);
    }, onError: (_) {
      if (mounted) setState(() => _sessions = []);
    });
    // Realtime session events — instant removal when a host ends their
    // podcast (the 15 s poll above is only the fallback).
    _allSessionsCh =
        LiveService.instance.subscribeAllSessions(_onSessionEvent);
    _loadInvites();
    _inviteTimer = Timer.periodic(
        const Duration(seconds: 12), (_) => _loadInvites());
  }

  /// Applies a live_sessions realtime event to the visible list immediately:
  /// inserts new live sessions, removes ended/deleted ones in place.
  void _onSessionEvent(String eventType, LiveSession? session) {
    if (!mounted) return;
    setState(() {
      final list = _sessions;
      if (list == null) return; // first poll hasn't landed yet
      if (session == null) {
        // Unknown delete — resync from the poll stream instead of guessing.
        return;
      }
      list.removeWhere((s) => s.id == session.id);
      if (session.isLive) list.insert(0, session);
    });
  }

  Future<void> _loadConfig() async {
    final cfg = await LiveService.instance.loadConfig();
    if (mounted) setState(() => _config = cfg);
  }

  Future<void> _loadInvites() async {
    final invites = await LiveService.instance.myPendingInvites();
    if (mounted) setState(() => _invites = invites);
  }

  @override
  void dispose() {
    _sessionsSub?.cancel();
    _allSessionsCh?.unsubscribe();
    _inviteTimer?.cancel();
    super.dispose();
  }

  // ── Go live ───────────────────────────────────────────────────────────────

  /// Podcast hosting gate — REVISION 10: going live on a podcast is a
  /// Shabdika Gold / staff-admin privilege. Everyone else keeps FULL browsing
  /// access (live list, join as viewer, recordings); only the START button is
  /// gated and offers the Gold upgrade.
  bool get _canHostPodcast {
    final p = AuthService.instance.currentProfile;
    if (p == null) return false;
    if (p.role == 'admin' || p.role == 'superadmin') return true;
    return p.isGold;
  }

  /// Premium upgrade sheet shown when a non-Gold user taps Go Live.
  Future<void> _showGoldGate() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFF1C1810),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(
            22, 22, 22, 22 + MediaQuery.of(ctx).padding.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Center(
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                      colors: [Color(0xFFFF3B5C), Color(0xFF6A0DAD)]),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: const Icon(Icons.podcasts_rounded,
                    size: 34, color: Colors.white),
              ),
            ),
            const SizedBox(height: 14),
            Text('Podcast hosting is a Gold feature',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: Colors.white)),
            const SizedBox(height: 8),
            Text(
              'You can watch every live podcast and replay recordings for free. To start your own podcast and go live, upgrade to Shabdika Gold.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 12.5,
                  color: Colors.white70,
                  height: 1.45),
            ),
            const SizedBox(height: 20),
            Material(
              color: const Color(0xFFD4AF37),
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () {
                  Navigator.pop(ctx);
                  GoldScreen.show(context);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.workspace_premium_rounded,
                          size: 20, color: Color(0xFF3A2500)),
                      const SizedBox(width: 8),
                      Text('Upgrade to Shabdika Gold',
                          style: GoogleFonts.dmSans(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: const Color(0xFF3A2500))),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Maybe later',
                  style: GoogleFonts.dmSans(
                      fontSize: 13, color: Colors.white38)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _startGoLiveFlow() async {
    if (_starting) return;
    if (!_config.enabled) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Shabdika Podcast is currently disabled by the admin'),
        backgroundColor: Colors.redAccent,
      ));
      return;
    }
    // REVISION 10 — hosting gate: Shabdika Gold / staff admin only.
    if (!_canHostPodcast) {
      await _showGoldGate();
      return;
    }
    final title = await _askTitle();
    if (title == null || !mounted) return;

    setState(() => _starting = true);
    try {
      final micOk = await ensureMicPermission(context: context, feature: 'live');
      if (!micOk || !mounted) {
        setState(() => _starting = false);
        return;
      }
      final cam = await ensureCameraPermission(context: context, feature: 'live');
      if (!mounted) {
        setState(() => _starting = false);
        return;
      }
      if (cam != CameraPermissionResult.granted) {
        setState(() => _starting = false);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Camera permission is off — you can still go live audio-only, or enable the camera in Settings.'),
          backgroundColor: AppConstants.inkColor,
        ));
      }

      final session = await LiveService.instance.startSession(title);
      if (!mounted) {
        setState(() => _starting = false);
        return;
      }
      if (session == null) {
        setState(() => _starting = false);
        return;
      }
      final uid = AuthService.instance.currentUid;
      if (uid == null) {
        setState(() => _starting = false);
        return;
      }
      final pushed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => LiveRoomScreen(session: session, myUid: uid),
        ),
      );
      setState(() => _starting = false);
      if (pushed == false) {
        // Left the room without ending: release the session server-side.
        try {
          await LiveService.instance.endSession(session.id);
        } catch (_) {}
      }
    } catch (e) {
      if (mounted) {
        setState(() => _starting = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    }
  }

  Future<String?> _askTitle() {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF2C1338),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('What is your podcast about?',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, color: Colors.white)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 60,
          style: GoogleFonts.dmSans(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'e.g. Evening poetry discussion',
            counterStyle: GoogleFonts.dmSans(color: Colors.white38),
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.08),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancel',
                  style: GoogleFonts.dmSans(color: Colors.white54))),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: AppConstants.goldColor,
                foregroundColor: const Color(0xFF3A2500)),
            onPressed: () =>
                Navigator.pop(ctx, ctrl.text.trim().isEmpty ? 'Podcast' : ctrl.text.trim()),
            child: Text('Go Live',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  // ── Invites ───────────────────────────────────────────────────────────────

  Future<void> _respondInvite(LiveInvite invite, bool accept) async {
    try {
      final sessionId = await LiveService.instance.respondInvite(invite.id, accept);
      if (!mounted) return;
      setState(() => _invites.removeWhere((i) => i.id == invite.id));
      if (accept && sessionId != null) {
        final session = await LiveService.instance.getSession(sessionId);
        final uid = AuthService.instance.currentUid;
        if (session != null && uid != null && mounted) {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => LiveRoomScreen(session: session, myUid: uid),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _invites.removeWhere((i) => i.id == invite.id));
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    }
  }

  // ── Join as viewer ────────────────────────────────────────────────────────

  Future<void> _joinSession(LiveSession session) async {
    final uid = AuthService.instance.currentUid;
    if (uid == null || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LiveRoomScreen(session: session, myUid: uid),
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [Color(0xFFFF3B5C), Color(0xFFFF7A3D)]),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.sensors_rounded, size: 15, color: Colors.white),
                  const SizedBox(width: 5),
                  Text('LIVE',
                      style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          letterSpacing: 1)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text('Shabdika Podcast',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19, fontWeight: FontWeight.bold, color: col.text)),
          ],
        ),
      ),
      body: !_config.enabled
          ? _buildDisabled(col)
          : RefreshIndicator(
              color: col.ink,
              onRefresh: () async {
                _loadInvites();
                _loadConfig();
                await Future.delayed(const Duration(milliseconds: 400));
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
                children: [
                  if (_invites.isNotEmpty) ..._inviteCards(),
                  _buildGoLiveHero(col),
                  const SizedBox(height: 20),
                  _buildRecordingsEntry(col),
                  const SizedBox(height: 24),
                  _buildSectionTitle('Live now', Icons.sensors_rounded, col),
                  const SizedBox(height: 12),
                  _buildLiveNowList(col),
                ],
              ),
            ),
    );
  }

  Widget _buildDisabled(AppColors col) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.videocam_off_rounded,
                size: 56, color: col.ink.withValues(alpha: 0.3)),
            const SizedBox(height: 16),
            Text('Shabdika Podcast is unavailable',
                style: GoogleFonts.dmSans(
                    fontSize: 16, fontWeight: FontWeight.w800, color: col.text)),
            const SizedBox(height: 6),
            Text('The admin has disabled the Shabdika Podcast feature for now.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
          ],
        ),
      ),
    );
  }

  List<Widget> _inviteCards() {
    return [
      for (final inv in _invites)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xFF2C1338), Color(0xFF4A145C)]),
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                  color: AppConstants.inkColor.withValues(alpha: 0.3),
                  blurRadius: 14,
                  offset: const Offset(0, 6)),
            ],
          ),
          child: Row(
            children: [
              UserAvatar(name: inv.inviteeName, imageUrl: inv.inviteeImage, radius: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('You are invited to join a podcast stage',
                        style: GoogleFonts.dmSans(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white)),
                    const SizedBox(height: 2),
                    Text('Tap accept to go on camera with the host',
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5, color: Colors.white70)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _inviteAction(
                label: 'Accept',
                color: AppConstants.goldColor,
                fg: const Color(0xFF3A2500),
                onTap: () => _respondInvite(inv, true),
              ),
              const SizedBox(width: 6),
              _inviteAction(
                label: 'No',
                color: Colors.white.withValues(alpha: 0.14),
                fg: Colors.white,
                onTap: () => _respondInvite(inv, false),
              ),
            ],
          ),
        ),
      ...[
        const SizedBox(height: 4),
      ],
    ];
  }

  Widget _inviteAction({
    required String label,
    required Color color,
    required Color fg,
    required VoidCallback onTap,
  }) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(label,
              style: GoogleFonts.dmSans(
                  fontSize: 12, fontWeight: FontWeight.w800, color: fg)),
        ),
      ),
    );
  }

  Widget _buildGoLiveHero(AppColors col) {
    return GestureDetector(
      onTap: _startGoLiveFlow,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFFF3B5C), Color(0xFF6A0DAD)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
                color: const Color(0xFFFF3B5C).withValues(alpha: 0.25),
                blurRadius: 18,
                offset: const Offset(0, 8)),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Icon(Icons.podcasts_rounded,
                  color: Colors.white, size: 28),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Start a Podcast',
                      style: GoogleFonts.dmSans(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          color: Colors.white)),
                  const SizedBox(height: 3),
                  Text(
                      'Host a live podcast — invite co-hosts, chat, gift and record',
                      style: GoogleFonts.dmSans(
                          fontSize: 12, color: Colors.white.withValues(alpha: 0.9))),
                ],
              ),
            ),
            _starting
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.arrow_forward_rounded, color: Colors.white),
          ],
        ),
      ),
    );
  }

  Widget _buildRecordingsEntry(AppColors col) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const LiveRecordingsScreen()),
      ),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: col.border),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.movie_creation_rounded,
                  color: AppConstants.goldColor, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Recordings',
                      style: GoogleFonts.dmSans(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: col.text)),
                  const SizedBox(height: 2),
                  Text('Watch saved podcast episodes like Bytes',
                      style: GoogleFonts.dmSans(
                          fontSize: 12, color: col.muted)),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: col.muted),
          ],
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
                fontSize: 18, fontWeight: FontWeight.w600, color: col.text)),
      ],
    );
  }

  Widget _buildLiveNowList(AppColors col) {
    final sessions = _sessions;
    if (sessions == null) {
      return SkeletonLoading(height: 200, width: double.infinity);
    }
    if (sessions.isEmpty) {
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
            Icon(Icons.sensors_off_rounded,
                size: 44, color: col.ink.withValues(alpha: 0.25)),
            const SizedBox(height: 10),
            Text('No podcast is live right now',
                style: GoogleFonts.dmSans(
                    fontSize: 14, fontWeight: FontWeight.w700, color: col.text)),
            const SizedBox(height: 4),
            Text('Be the first — start your own podcast above!',
                style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted)),
          ],
        ),
      );
    }
    return Column(
      children: [
        for (final s in sessions)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: GestureDetector(
              onTap: () => _joinSession(s),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: col.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: col.border),
                ),
                child: Row(
                  children: [
                    Stack(
                      children: [
                        UserAvatar(
                            name: s.hostName, imageUrl: s.hostImage, radius: 26),
                        Positioned(
                          bottom: -2,
                          right: -2,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF3B5C),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                  color: col.surface, width: 1.6),
                            ),
                            child: Text('LIVE',
                                style: GoogleFonts.dmSans(
                                    fontSize: 8,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(s.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: col.text)),
                          const SizedBox(height: 2),
                          Text('by ${s.hostName}',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12, color: col.muted)),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              Icon(Icons.visibility_rounded,
                                  size: 13, color: col.muted),
                              const SizedBox(width: 3),
                              Text('${s.viewerCount} watching',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11.5, color: col.muted)),
                              const SizedBox(width: 10),
                              Icon(Icons.card_giftcard_rounded,
                                  size: 13, color: AppConstants.goldColor),
                              const SizedBox(width: 3),
                              Text('${s.giftCoins} coins gifted',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11.5, color: col.muted)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppConstants.inkColor,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text('Watch',
                          style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: Colors.white)),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
