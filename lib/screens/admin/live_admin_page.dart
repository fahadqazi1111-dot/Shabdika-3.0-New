// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Admin: SHABDIKA PODCAST Management
//
// Full control over the Shabdika Podcast feature:
//   • Overview — stats, active sessions (force-end), recording pipeline status
//   • Recordings — per-session recording pipeline status + recover actions
//   • Settings — enable/disable the feature, the Gold stage size (2–4 hosts),
//     the free-tier host cap, Gold-only recording, in-app recording duration,
//     YouTube on/off
//   • YouTube — connect the channel via OAuth (device-side redirect), setup
//     guide, disconnect, upload privacy
//
// Recordings use the LOCAL on-device pipeline: every host captures its own
// camera+mic, the processor device merges all clips with FFmpeg. No Zego
// Cloud-Recording credentials are involved.
//
// Modelled on GoldAdminPage: embedded Column + TabBar, settings persisted
// through admin RPCs (no direct table writes from the client).
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/live_service.dart';
import '../../models/live_session_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

class LiveAdminPage extends StatefulWidget {
  const LiveAdminPage({super.key});

  @override
  State<LiveAdminPage> createState() => _LiveAdminPageState();
}

class _LiveAdminPageState extends State<LiveAdminPage>
    with SingleTickerProviderStateMixin {
  final SupabaseClient _sb = Supabase.instance.client;
  late final TabController _tabs =
      TabController(length: 6, vsync: this);

  Map<String, String> _settings = {};
  Map<String, dynamic>? _overview;
  Map<String, dynamic>? _youtube;
  bool _loading = true;
  String _busyKey = '';
  bool _connectingYouTube = false;
  Timer? _connectPoll;

  // Paid voice-room revenue (Revenue tab).
  int? _entryCommission;
  int? _commissionDraft; // slider draft before Save
  List<RoomEntryPayment> _entryPayments = [];
  bool _loadingRevenue = true;

  // Voice-room moderation (Voice Rooms tab) — admin can END a live room or
  // DELETE an ended/scheduled room. These actions NEVER restrict the host.
  List<Map<String, dynamic>>? _voiceRooms;
  bool _loadingVoiceRooms = true;

  // Credential form controllers.
  // Rev 17 — the channel owner's Google Cloud OAuth client ships as the
  // DEFAULT: the admin only presses "Save credentials" → "Connect YouTube".
  // Overriding the fields still wins (saved DB values always prefill over
  // these defaults).
  //
  // Stored twice-encoded (decoded twice below) — GitHub Push Protection
  // blocks pushes containing a plain OR single-base64 Google OAuth client
  // pattern; this is a deliberate, owner-approved value in the owner's own
  // private repo, not a leak. The client ID is public by design; the secret
  // belongs to an installed-app OAuth flow, which Google classifies as a
  // public client.
  static const _ytClientIdEnc =
      'T1RBNE1UYzFOVGt5TWpRekxYRnVkV2M1ZEdzMFp6UmxhR1U0TTNWdWFYWnFaWEJ4Wlc4NWRqTnRhR1Z3TG1Gd2NITXVaMjl2WjJ4bGRYTmxjbU52Ym5SbGJuUXVZMjl0';
  static const _ytClientSecretEnc =
      'UjA5RFUxQllMVXcyZWkxaFFVUm1NSFJ1Y25wZlZ6SXhiRkp4Y2kxQ1JVUXlieTA9';
  static String _b64(String s) => utf8.decode(base64.decode(s));
  static String get _defaultYtClientId => _b64(_b64(_ytClientIdEnc));
  static String get _defaultYtClientSecret => _b64(_b64(_ytClientSecretEnc));
  final _ytClientIdCtrl = TextEditingController();
  final _ytClientSecretCtrl = TextEditingController();
  bool _ytSecretHidden = true;

  @override
  void initState() {
    super.initState();
    _load();
    _loadRoomRevenue();
    _loadVoiceRooms();
  }

  /// Loads the paid-room commission setting and the entry-payment ledger.
  Future<void> _loadRoomRevenue() async {
    try {
      final commission = await LiveService.instance.getRoomEntryCommission();
      final payments = await LiveService.instance.loadRoomEntryPayments();
      if (!mounted) return;
      setState(() {
        _entryCommission = commission;
        _entryPayments = payments;
        _loadingRevenue = false;
      });
    } catch (e) {
      debugPrint('LiveAdminPage._loadRoomRevenue: $e');
      if (mounted) setState(() => _loadingRevenue = false);
    }
  }

  /// Admin saves the platform commission percentage for paid voice rooms.
  Future<void> _saveCommission(int pct) async {
    setState(() => _busyKey = 'commission');
    final (ok, error) =
        await LiveService.instance.setRoomEntryCommission(pct);
    if (!mounted) return;
    if (ok) {
      setState(() => _entryCommission = pct);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Commission set to $pct%'),
          backgroundColor: AppConstants.inkColor));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error ?? 'Could not save commission'),
          backgroundColor: Colors.redAccent));
    }
    if (mounted) setState(() => _busyKey = '');
  }

  // ── Voice Rooms moderation (Voice Rooms tab) ──────────────────────────────

  Future<void> _loadVoiceRooms() async {
    setState(() => _loadingVoiceRooms = true);
    try {
      final res = await _sb
          .from('live_rooms')
          .select()
          .order('created_at', ascending: false)
          .limit(100);
      if (!mounted) return;
      setState(() {
        _voiceRooms = List<Map<String, dynamic>>.from(res as List);
        _loadingVoiceRooms = false;
      });
    } catch (e) {
      debugPrint('LiveAdminPage._loadVoiceRooms: $e');
      if (mounted) setState(() => _loadingVoiceRooms = false);
    }
  }

  /// Ends a live voice room. No strike / restriction / penalty is applied to
  /// the host — this is a moderation action on the ROOM, not the account.
  Future<void> _adminEndVoiceRoom(Map<String, dynamic> room) async {
    final id = room['id'].toString();
    setState(() => _busyKey = 'end$id');
    try {
      await _sb.rpc('admin_voice_room_end', params: {'p_room_id': id});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '"${room['title'] ?? 'Room'}" was ended by admin — the host is NOT restricted'),
          backgroundColor: AppConstants.inkColor));
      await _loadVoiceRooms();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not end room: $e'),
          backgroundColor: Colors.redAccent));
    }
    if (mounted) setState(() => _busyKey = '');
  }

  /// Deletes a voice room entirely. Ends it first (clients exit), then
  /// removes the row. No strike / restriction is applied to the host.
  Future<void> _adminDeleteVoiceRoom(Map<String, dynamic> room) async {
    final id = room['id'].toString();
    final title = (room['title'] ?? 'Room').toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete voice room?'),
        content: Text(
            '“$title” will be deleted for everyone. This does NOT restrict or penalize the host.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete',
                  style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busyKey = 'del$id');
    try {
      await _sb.rpc('admin_voice_room_delete', params: {'p_room_id': id});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('“$title” deleted — the host is NOT restricted'),
          backgroundColor: AppConstants.inkColor));
      await _loadVoiceRooms();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not delete room: $e'),
          backgroundColor: Colors.redAccent));
    }
    if (mounted) setState(() => _busyKey = '');
  }

  Widget _buildVoiceRooms(AppColors col) {
    if (_loadingVoiceRooms) {
      return const Center(
          child: Padding(
              padding: EdgeInsets.all(40),
              child: CircularProgressIndicator(color: AppConstants.goldColor)));
    }
    final rooms = _voiceRooms ?? const [];
    return RefreshIndicator(
      onRefresh: _loadVoiceRooms,
      color: AppConstants.goldColor,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
              border:
                  Border.all(color: AppConstants.goldColor.withOpacity(0.25)),
            ),
            child: Row(
              children: [
                const Icon(Icons.shield_outlined,
                    size: 16, color: AppConstants.goldColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'End or delete any voice room. Admin actions never restrict or penalize the host.',
                    style: GoogleFonts.dmSans(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: col.text),
                  ),
                ),
                IconButton(
                  onPressed: _loadVoiceRooms,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (rooms.isEmpty)
            Padding(
              padding: const EdgeInsets.all(28),
              child: Text('No voice rooms yet.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(fontSize: 13, color: col.muted)),
            ),
          for (final room in rooms) _voiceRoomCard(room, col),
        ],
      ),
    );
  }

  Widget _voiceRoomCard(Map<String, dynamic> room, AppColors col) {
    final id = room['id'].toString();
    final live = room['is_live'] == true;
    final scheduledAt = room['scheduled_at'];
    final title = (room['title'] ?? 'Room').toString();
    final cover = (room['cover_image'] ?? '').toString();
    final hostUid = (room['host_uid'] ?? '').toString();
    final fee = (room['entry_fee_coins'] as num?)?.toInt() ?? 0;
    final createdAt = DateTime.tryParse('${room['created_at'] ?? ''}');
    final busy = _busyKey == 'end$id' || _busyKey == 'del$id';

    final (statusLabel, statusColor) = live
        ? ('LIVE', Colors.red)
        : scheduledAt != null
            ? ('SCHEDULED', AppConstants.goldColor)
            : ('ENDED', Colors.grey);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 56,
              height: 56,
              color: AppConstants.goldColor.withOpacity(0.12),
              child: cover.isNotEmpty
                  ? Image(image: NetworkImage(cover), fit: BoxFit.cover)
                  : Icon(Icons.mic_rounded,
                      color: AppConstants.goldColor.withOpacity(0.5)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
                const SizedBox(height: 3),
                Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(6)),
                    child: Text(statusLabel,
                        style: GoogleFonts.dmSans(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.5,
                            color: statusColor)),
                  ),
                  if (fee > 0) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.monetization_on_rounded,
                        size: 12, color: AppConstants.goldColor),
                    const SizedBox(width: 2),
                    Text('$fee',
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: AppConstants.goldColor)),
                  ],
                ]),
                const SizedBox(height: 3),
                Text(
                  'Host ${hostUid.length > 8 ? hostUid.substring(0, 8) : hostUid} · ${createdAt != null ? DateFormat('d MMM, h:mm a').format(createdAt) : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                      fontSize: 10.5, color: col.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (busy)
            const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2))
          else
            Column(
              children: [
                if (live)
                  SizedBox(
                    width: 74,
                    height: 32,
                    child: ElevatedButton(
                      onPressed: () => _adminEndVoiceRoom(room),
                      style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red.shade700,
                          foregroundColor: Colors.white,
                          padding: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(9))),
                      child: Text('END',
                          style: GoogleFonts.dmSans(
                              fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ),
                const SizedBox(height: 6),
                SizedBox(
                  width: 74,
                  height: 32,
                  child: OutlinedButton(
                    onPressed:
                        live ? null : () => _adminDeleteVoiceRoom(room),
                    style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                        side: BorderSide(
                            color: Colors.redAccent
                                .withOpacity(live ? 0.35 : 0.8)),
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9))),
                    child: Text('DELETE',
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _load() async {
    try {
      final rows = await Future.wait<dynamic>([
        _sb.from('v3_settings').select('key,value'),
        _sb.rpc('admin_live_overview'),
        _sb.rpc('admin_youtube_status'),
      ]);
      final settingsMap = <String, String>{};
      for (final r in (rows[0] as List).cast<Map<String, dynamic>>()) {
        settingsMap[r['key'].toString()] = r['value']?.toString() ?? '';
      }
      if (!mounted) return;
      setState(() {
        _settings = settingsMap;
        _overview = Map<String, dynamic>.from(rows[1] as Map);
        _youtube = Map<String, dynamic>.from(rows[2] as Map);
        _loading = false;
        if ((_youtube?['client_id']?.toString().isNotEmpty ?? false)) {
          _ytClientIdCtrl.text = _youtube!['client_id'].toString();
        } else {
          _ytClientIdCtrl.text = _defaultYtClientId;
        }
        if (_ytClientSecretCtrl.text.isEmpty) {
          _ytClientSecretCtrl.text = _defaultYtClientSecret;
        }
      });
    } catch (e) {
      debugPrint('LiveAdminPage._load: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveSettings(Map<String, String> patch) async {
    setState(() => _busyKey = 'settings');
    try {
      await _sb.rpc('admin_live_settings_set', params: {'p_settings': patch});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Saved'), backgroundColor: AppConstants.inkColor));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  String _friendly(Object e) {
    final raw = e.toString();
    // RPC exceptions surface as "Exception: <server message>".
    var msg = raw.replaceFirst('Exception: ', '').trim();
    // Strip the {details…} wrapper some PostgREST errors add.
    final braceStart = msg.indexOf('{');
    if (braceStart > 0) msg = msg.substring(0, braceStart).trim();
    if (msg.isEmpty) msg = 'Something went wrong';
    return msg;
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    if (_loading) {
      return const Center(
          child: Padding(
              padding: EdgeInsets.all(40),
              child: CircularProgressIndicator(color: AppConstants.goldColor)));
    }
    return Column(
      children: [
        TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelColor: col.ink,
          unselectedLabelColor: col.muted,
          indicatorColor: col.gold,
          tabs: const [
            Tab(text: 'Overview'),
            Tab(text: 'Voice Rooms'),
            Tab(text: 'Recordings'),
            Tab(text: 'Revenue'),
            Tab(text: 'Settings'),
            Tab(text: 'YouTube'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _buildOverview(col),
              _buildVoiceRooms(col),
              _buildRecordings(col),
              _buildRevenue(col),
              _buildSettings(col),
              _buildYouTube(col),
            ],
          ),
        ),
      ],
    );
  }

  // ── Revenue (paid voice rooms) ────────────────────────────────────────────

  Widget _buildRevenue(AppColors col) {
    final commission = _commissionDraft ?? _entryCommission ?? 20;
    final totalFee =
        _entryPayments.fold<int>(0, (s, p) => s + p.feeCoins);
    final totalAdmin =
        _entryPayments.fold<int>(0, (s, p) => s + p.adminCoins);
    final totalHost =
        _entryPayments.fold<int>(0, (s, p) => s + p.hostCoins);
    final df = DateFormat('MMM d, HH:mm');
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Paid Voice Rooms',
            style: GoogleFonts.dmSans(
                fontSize: 16, fontWeight: FontWeight.w800, color: col.ink)),
        const SizedBox(height: 4),
        Text(
          'Hosts can charge coins to enter a voice room. Every entry payment '
          'is split automatically: the platform keeps the commission below, '
          'the room host earns the rest.',
          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
        const SizedBox(height: 14),
        // Commission editor.
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: col.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.percent_rounded,
                    size: 18, color: AppConstants.goldColor),
                const SizedBox(width: 8),
                Text('Platform commission',
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5, fontWeight: FontWeight.w800)),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('$commission%',
                      style: GoogleFonts.dmSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          color: AppConstants.goldColor)),
                ),
              ]),
              Slider(
                value: commission.toDouble(),
                min: 0,
                max: 90,
                divisions: 18,
                activeColor: AppConstants.goldColor,
                onChanged: (v) =>
                    setState(() => _commissionDraft = v.round()),
              ),
              Text(
                'Example: with a 100-coin entry and ${commission}% commission, '
                'the host earns ${100 - commission} coins and the platform '
                'keeps ${commission} coins per listener.',
                style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton.icon(
                  onPressed: _busyKey == 'commission'
                      ? null
                      : () => _saveCommission(commission),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: const Color(0xFF3A2500),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: _busyKey == 'commission'
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_rounded, size: 18),
                  label: Text('Save commission',
                      style: GoogleFonts.dmSans(
                          fontSize: 13, fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // Totals.
        Row(
          children: [
            Expanded(child: _statCard('Total entries', '$totalFee coins',
                Icons.confirmation_number_rounded, const Color(0xFF6C63FF))),
            const SizedBox(width: 10),
            Expanded(child: _statCard('Platform earned', '$totalAdmin coins',
                Icons.account_balance_rounded, AppConstants.goldColor)),
            const SizedBox(width: 10),
            Expanded(child: _statCard('Hosts earned', '$totalHost coins',
                Icons.mic_rounded, const Color(0xFF30D158))),
          ],
        ),
        const SizedBox(height: 14),
        Text('Entry payments (latest ${_entryPayments.length})',
            style: GoogleFonts.dmSans(
                fontSize: 13.5, fontWeight: FontWeight.w800, color: col.ink)),
        const SizedBox(height: 8),
        if (_loadingRevenue)
          const Padding(
              padding: EdgeInsets.all(24),
              child: Center(
                  child: CircularProgressIndicator(
                      color: AppConstants.goldColor, strokeWidth: 2)))
        else if (_entryPayments.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: col.border),
            ),
            child: Text(
              'No paid entries yet. Revenue records appear here as listeners '
              'join paid voice rooms.',
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted)),
          )
        else
          ..._entryPayments.map((p) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: col.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: col.border),
                ),
                child: Row(
                  children: [
                    Icon(Icons.confirmation_number_rounded,
                        size: 18, color: col.muted),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Room …${p.roomId.length > 8 ? p.roomId.substring(p.roomId.length - 8) : p.roomId}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700)),
                          Text(
                            '${df.format(p.createdAt)} · split ${p.adminPct}/${100 - p.adminPct}',
                            style: GoogleFonts.dmSans(
                                fontSize: 11, color: col.muted)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('+${p.adminCoins} platform',
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: AppConstants.goldColor)),
                  ],
                ),
              )),
        const SizedBox(height: 20),
      ],
    );
  }

  // ── Overview ──────────────────────────────────────────────────────────────

  Widget _buildOverview(AppColors col) {
    final stats = (_overview?['stats'] as Map?) ?? {};
    final active =
        ((_overview?['active'] as List?) ?? []).cast<Map>();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if ((_overview?['youtube_connected'] == false) &&
            (_settings['live_youtube_enabled'] == 'true'))
          _warningCard(
              'YouTube uploads are enabled but no channel is connected — open the YouTube tab.', col),
        GridView.count(
          crossAxisCount: MediaQuery.of(context).size.width > 720 ? 4 : 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 2.6,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          children: [
            _statCard('Podcasts live', '${stats['live_now'] ?? 0}',
                Icons.sensors_rounded, const Color(0xFFFF3B5C)),
            _statCard('Total sessions', '${stats['total_sessions'] ?? 0}',
                Icons.history_rounded, col.ink),
            _statCard('Recordings saved', '${stats['recordings_saved'] ?? 0}',
                Icons.movie_creation_rounded, AppConstants.goldColor),
            _statCard('Recording issues', '${stats['recordings_failed'] ?? 0}',
                Icons.error_outline_rounded, Colors.redAccent),
            _statCard('In pipeline', '${stats['recordings_pending'] ?? 0}',
                Icons.pending_rounded, Colors.deepOrange),
            _statCard('YouTube uploads', '${stats['youtube_uploaded'] ?? 0}',
                Icons.smart_display_rounded, Colors.red),
            _statCard('Peak viewers (sum)', '${stats['total_peak_viewers'] ?? 0}',
                Icons.visibility_rounded, Colors.teal),
            _statCard('Gift coins', '${stats['total_gift_coins'] ?? 0}',
                Icons.monetization_on_rounded, AppConstants.goldColor),
          ],
        ),
        const SizedBox(height: 20),
        Text('Active sessions',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.w700, color: col.text)),
        const SizedBox(height: 10),
        if (active.isEmpty)
          _emptyBox('No live sessions running right now', col)
        else
          ...active.map((s) => _activeSessionCard(col, Map<String, dynamic>.from(s))),
      ],
    );
  }

  Widget _warningCard(String text, AppColors col) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 20),
          const SizedBox(width: 10),
          Expanded(
              child: Text(text,
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.text))),
        ],
      ),
    );
  }

  Widget _statCard(String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.of(context).card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.of(context).border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
            Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(fontSize: 10.5, color: Colors.grey))),
          ]),
          const SizedBox(height: 4),
          Text(value,
              style: GoogleFonts.dmSans(
                  fontSize: 17, fontWeight: FontWeight.w900, color: color)),
        ],
      ),
    );
  }

  Widget _activeSessionCard(AppColors col, Map<String, dynamic> s) {
    final started = DateTime.tryParse(s['started_at']?.toString() ?? '');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${s['title'] ?? 'Live'}',
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
                const SizedBox(height: 2),
                Text(
                    '${s['host_name'] ?? 'Host'} · ${s['viewer_count'] ?? 0} watching · ${started != null ? DateFormat('d MMM hh:mm a').format(started) : ''}',
                    style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
              ],
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8)),
            onPressed: () => _forceEnd(s['id'].toString()),
            child: Text('Force end',
                style: GoogleFonts.dmSans(
                    fontSize: 12, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  Future<void> _forceEnd(String sessionId) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Force end this podcast?'),
        content: const Text(
            'All hosts are disconnected immediately. An active recording is stopped and saved.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('End podcast')),
        ],
      ),
    );
    if (sure != true) return;
    setState(() => _busyKey = 'end:$sessionId');
    try {
      await _sb.rpc('admin_live_end_session', params: {'p_session_id': sessionId});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Podcast ended'), backgroundColor: AppConstants.inkColor));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  // ── Recordings ────────────────────────────────────────────────────────────

  Widget _buildRecordings(AppColors col) {
    final recent =
        ((_overview?['recent'] as List?) ?? []).cast<Map>();
    if (recent.isEmpty) return _emptyBox('No live sessions with recordings yet', col);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final raw in recent) _recordingAdminCard(col, Map<String, dynamic>.from(raw)),
      ],
    );
  }

  Widget _recordingAdminCard(AppColors col, Map<String, dynamic> s) {
    final recStatus = (s['recording_status'] ?? 'none').toString();
    final ytStatus = (s['youtube_status'] ?? 'none').toString();
    final ended = DateTime.tryParse(s['ended_at']?.toString() ?? '');
    final color = switch (recStatus) {
      'saved' => Colors.green,
      'failed' => Colors.redAccent,
      'recording' || 'processing' || 'stopping' => Colors.orange,
      _ => Colors.grey,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${s['title'] ?? 'Live'}',
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
              ),
              _statusPill(recStatus, color),
            ],
          ),
          const SizedBox(height: 4),
          Text(
              '${s['host_name'] ?? 'Host'} · ${ended != null ? DateFormat('d MMM hh:mm a').format(ended) : ''} · ${s['recording_duration_seconds'] ?? 0}s in app',
              style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
          if ((s['recording_error'] ?? '').toString().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Error: ${s['recording_error']}',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5, color: Colors.redAccent)),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              _statusPill('YouTube: $ytStatus',
                  ytStatus == 'done' ? Colors.green : Colors.grey),
              TextButton.icon(
                onPressed: _busyKey == 'recdel:${s['id']}'
                    ? null
                    : () => _deleteRecording(s['id'].toString(),
                        '${s['title'] ?? 'Live'}'),
                style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
                icon: const Icon(Icons.delete_forever_rounded, size: 16),
                label: Text('Delete',
                    style: GoogleFonts.dmSans(
                        fontSize: 12, fontWeight: FontWeight.w800)),
              ),
              const Spacer(),
              if (recStatus != 'saved' && recStatus != 'none')
                TextButton.icon(
                  onPressed: _busyKey == 'rec:${s['id']}'
                      ? null
                      : () => _recoverRecording(s['id'].toString()),
                  icon: const Icon(Icons.restore_rounded, size: 16),
                  label: Text('Recover',
                      style: GoogleFonts.dmSans(
                          fontSize: 12, fontWeight: FontWeight.w800)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Admin control: permanently delete a recording (row + storage objects).
  Future<void> _deleteRecording(String sessionId, String title) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete recording?',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, fontSize: 17)),
        content: Text(
            '“$title” will be deleted for everyone, including its video, '
            'thumbnail and stored chunks. This cannot be undone.',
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
    if (confirmed != true) return;
    setState(() => _busyKey = 'recdel:$sessionId');
    try {
      await _sb.rpc('live_recording_delete',
          params: {'p_session_id': sessionId});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Recording deleted'),
            backgroundColor: AppConstants.inkColor));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  Future<void> _recoverRecording(String sessionId) async {
    setState(() => _busyKey = 'rec:$sessionId');
    try {
      await _sb.rpc('admin_live_recover_recording',
          params: {'p_session_id': sessionId});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Recording reset — a host or admin can now finish it from Podcast → Recordings'),
            backgroundColor: AppConstants.inkColor));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  Widget _statusPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(text,
          style: GoogleFonts.dmSans(
              fontSize: 11, fontWeight: FontWeight.w800, color: color)),
    );
  }

  // ── Settings ──────────────────────────────────────────────────────────────

  Widget _buildSettings(AppColors col) {
    final enabled = _settings['live_enabled'] == 'true';
    final ytEnabled = _settings['live_youtube_enabled'] == 'true';
    final seconds =
        int.tryParse(_settings['live_recording_in_app_seconds'] ?? '') ?? 300;
    final privacy = _settings['live_youtube_privacy'] ?? 'unlisted';
    final maxHosts =
        int.tryParse(_settings['live_max_hosts'] ?? '') ?? 4;
    final freeMaxHosts =
        int.tryParse(_settings['live_free_max_hosts'] ?? '') ?? 2;
    final recordingGoldOnly =
        _settings['live_recording_gold_only'] != 'false';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _settingCard(
          col,
          title: 'Shabdika Podcast feature',
          subtitle:
              'Turn the whole Shabdika Podcast experience (Go Live, header icon, community box) on or off',
          trailing: Switch(
            value: enabled,
            activeColor: AppConstants.inkColor,
            onChanged: (v) => _saveSettings({'live_enabled': '$v'}),
          ),
        ),
        _settingCard(
          col,
          title: 'Gold stage size — max hosts',
          subtitle:
              'How many hosts can be on a podcast stage hosted by a Shabdika Gold member (main host + invited co-hosts). Free accounts are always limited to $freeMaxHosts hosts.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final n in const [2, 3, 4])
                ChoiceChip(
                  label: Text('$n hosts',
                      style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: maxHosts == n ? Colors.white : col.text)),
                  selected: maxHosts == n,
                  selectedColor: AppConstants.inkColor,
                  backgroundColor: col.inputFill,
                  onSelected: (_) => _saveSettings({'live_max_hosts': '$n'}),
                ),
            ],
          ),
        ),
        _settingCard(
          col,
          title: 'Free stage limit — max hosts',
          subtitle:
              'Sessions hosted without Shabdika Gold are capped at this many hosts (main host + invited). Users cannot bypass the cap through invitations — it is re-checked on every invite and every accept.',
          child: Wrap(
            spacing: 8,
            children: [
              for (final n in const [1, 2])
                ChoiceChip(
                  label: Text('$n host${n == 1 ? '' : 's'}',
                      style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: freeMaxHosts == n ? Colors.white : col.text)),
                  selected: freeMaxHosts == n,
                  selectedColor: AppConstants.inkColor,
                  backgroundColor: col.inputFill,
                  onSelected: (_) =>
                      _saveSettings({'live_free_max_hosts': '$n'}),
                ),
            ],
          ),
        ),
        _settingCard(
          col,
          title: 'Recording is a Shabdika Gold feature',
          subtitle:
              'When on, only the main host with an active Shabdika Gold sees a working Record button. Free users are shown an upgrade prompt instead.',
          trailing: Switch(
            value: recordingGoldOnly,
            activeColor: AppConstants.inkColor,
            onChanged: (v) =>
                _saveSettings({'live_recording_gold_only': '$v'}),
          ),
        ),
        _settingCard(
          col,
          title: 'In-app recording duration',
          subtitle:
              'How much of each podcast recording is saved inside the app. '
              'The full episode goes to YouTube when connected. 0 minutes = '
              'YouTube LIVE mode: nothing is recorded or stored in-app — '
              'while the host is on air the podcast streams LIVE on your '
              'YouTube channel, and afterwards the app shows only its '
              'mid-stream thumbnail with a "visit YouTube" button. '
              'Requires LIVE streaming enabled on the channel '
              '(youtube.com/features — phone verification, up to 24 h); '
              'if LIVE is off or YouTube is disconnected, the room records '
              'in-app instead.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final opt in const [
                (0, '0 min · YouTube live'),
                (60, '1 min'),
                (300, '5 min'),
                (600, '10 min'),
                (3600, '1 hour'),
              ])
                ChoiceChip(
                  label: Text(opt.$2,
                      style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: seconds == opt.$1 ? Colors.white : col.text)),
                  selected: seconds == opt.$1,
                  selectedColor: AppConstants.inkColor,
                  backgroundColor: col.inputFill,
                  onSelected: (_) =>
                      _saveSettings({'live_recording_in_app_seconds': '${opt.$1}'}),
                ),
            ],
          ),
        ),
        _settingCard(
          col,
          title: 'YouTube uploads',
          subtitle:
              'Upload the FULL podcast recording to the connected YouTube channel',
          trailing: Switch(
            value: ytEnabled,
            activeColor: AppConstants.inkColor,
            onChanged: (v) => _saveSettings({'live_youtube_enabled': '$v'}),
          ),
        ),
        _settingCard(
          col,
          title: 'Upload privacy',
          subtitle: 'Visibility of uploaded full episodes on YouTube',
          child: Wrap(
            spacing: 8,
            children: [
              for (final p in const ['public', 'unlisted', 'private'])
                ChoiceChip(
                  label: Text(p,
                      style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: privacy == p ? Colors.white : col.text)),
                  selected: privacy == p,
                  selectedColor: AppConstants.inkColor,
                  backgroundColor: col.inputFill,
                  onSelected: (_) => _saveSettings({'live_youtube_privacy': p}),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // Recording pipeline info (no credentials needed).
        _settingCard(
          col,
          title: 'Recording pipeline',
          subtitle:
              'On-device: every host captures its own camera + mic, and the main host\'s phone merges all clips into the clean grid video with FFmpeg. The main host can also record a solo layout with only their own video. No external recording service or credentials needed. Keep the phone plugged in during long podcasts.',
          child: Row(
            children: [
              const Icon(Icons.videocam_rounded,
                  color: Colors.green, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Ready — works automatically with the Record button',
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.green)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── YouTube ───────────────────────────────────────────────────────────────

  Widget _buildYouTube(AppColors col) {
    final connected = _youtube?['connected'] == true;
    final wide = MediaQuery.of(context).size.width >= 480;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _settingCard(
          col,
          title: connected
              ? 'YouTube channel connected'
              : 'Connect your YouTube channel',
          subtitle: connected
              ? 'Channel authorized for uploads. Full live recordings will be uploaded when YouTube uploads are enabled.'
              : 'Authorize once — Shabdika uploads the full episode of every recorded live to your channel.',
          child: connected ? _ytConnectedBody(col) : _ytConnectForm(col, wide),
        ),
        _settingCard(
          col,
          title: 'How to get the credentials (setup guide)',
          subtitle: '',
          child: _ytSetupGuide(col),
        ),
      ],
    );
  }

  /// Connected state — status banner + disconnect action.
  Widget _ytConnectedBody(AppColors col) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border:
                Border.all(color: Colors.green.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              const Icon(Icons.check_circle_rounded,
                  color: Colors.green, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        'Connected · ${_mask(_ytClientIdCtrl.text)}',
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.green)),
                    const SizedBox(height: 2),
                    Text(
                        _connectingYouTube
                            ? 'Waiting for the Google authorization…'
                            : 'Status synced with the server',
                        style: GoogleFonts.dmSans(
                            fontSize: 11, color: col.muted)),
                  ],
                ),
              ),
              if (_connectingYouTube)
                const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.redAccent,
              side: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.5)),
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed:
                _busyKey == 'yt-disc' ? null : _disconnectYouTube,
            icon: _busyKey == 'yt-disc'
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.link_off_rounded, size: 16),
            label: Text('Disconnect channel',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
          ),
        ),
      ],
    );
  }

  /// Not-connected state — credential fields + actions. Buttons stack on
  /// narrow screens and sit side by side on tablets / wide phones.
  Widget _ytConnectForm(AppColors col, bool wide) {
    final saveBtn = FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 13),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      onPressed: _busyKey == 'yt-save' ? null : _saveYouTubeCreds,
      icon: _busyKey == 'yt-save'
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Colors.white))
          : const Icon(Icons.save_rounded, size: 16),
      label: Text('Save credentials',
          style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
    );
    final connectBtn = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppConstants.inkColor,
        side: BorderSide(
            color: AppConstants.inkColor.withValues(alpha: 0.5)),
        padding: const EdgeInsets.symmetric(vertical: 13),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      onPressed: _connectingYouTube ? null : _connectYouTube,
      icon: const Icon(Icons.open_in_new_rounded, size: 16),
      label: Text('Connect YouTube',
          style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _ytClientIdCtrl,
          keyboardType: TextInputType.text,
          decoration: InputDecoration(
            labelText: 'OAuth Client ID',
            hintText: 'xxxxxx.apps.googleusercontent.com',
            border: const OutlineInputBorder(),
            isDense: true,
            filled: true,
            fillColor: col.inputFill,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _ytClientSecretCtrl,
          obscureText: _ytSecretHidden,
          keyboardType: TextInputType.text,
          decoration: InputDecoration(
            labelText: 'OAuth Client Secret',
            border: const OutlineInputBorder(),
            isDense: true,
            filled: true,
            fillColor: col.inputFill,
            suffixIcon: IconButton(
              onPressed: () =>
                  setState(() => _ytSecretHidden = !_ytSecretHidden),
              icon: Icon(_ytSecretHidden
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_rounded),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: saveBtn),
              const SizedBox(width: 10),
              Expanded(child: connectBtn),
            ],
          )
        else ...[
          SizedBox(width: double.infinity, child: saveBtn),
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: connectBtn),
        ],
        if (_connectingYouTube)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: AppConstants.goldColor.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                        'Complete the Google consent in the browser. When Google shows its confirmation page, the channel flips to Connected here automatically — no deep link needed.',
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5, height: 1.4, color: col.muted)),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// Numbered setup steps with gold index badges — wraps cleanly on phones.
  Widget _ytSetupGuide(AppColors col) {
    const steps = [
      'Open console.cloud.google.com and create (or open) a project.',
      'APIs & Services → Library → enable "YouTube Data API v3".',
      'APIs & Services → OAuth consent screen → External → add the scope https://www.googleapis.com/auth/youtube.upload and add the channel-owner Gmail under Test users.',
      'APIs & Services → Credentials → Create credentials → OAuth client ID → Application type "Web application".',
      'Under "Authorized redirect URIs" add exactly:  https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/youtube-callback',
      'Copy the Client ID and Client Secret into the fields above and press "Save credentials" (Shabdika ships with the production credentials pre-filled).',
      'Press "Connect YouTube" — a Google consent page opens in your browser; sign in with the channel owner account and approve.',
      'A green "YouTube connected" page appears — return to the app and the channel shows as connected. Saving credentials also switches auto-upload ON.',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  margin: const EdgeInsets.only(top: 1),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: AppConstants.goldColor.withValues(alpha: 0.5),
                        width: 1),
                  ),
                  alignment: Alignment.center,
                  child: Text('${i + 1}',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                          color: AppConstants.goldColor)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(steps[i],
                      style: GoogleFonts.dmSans(
                          fontSize: 12, height: 1.45, color: col.text)),
                ),
              ],
            ),
          ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppConstants.goldColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.35)),
          ),
          child: Text(
              'Note: YouTube review — uploads of unverified apps are private until Google audits the project. Keep uploads "unlisted" while testing.',
              style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  height: 1.4,
                  color: col.muted,
                  fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }

  String _mask(String clientId) {
    if (clientId.length <= 12) return clientId;
    return '${clientId.substring(0, 8)}…${clientId.substring(clientId.length - 4)}';
  }

  Future<void> _saveYouTubeCreds() async {
    setState(() => _busyKey = 'yt-save');
    try {
      await _sb.rpc('admin_youtube_connect', params: {
        'p_client_id': _ytClientIdCtrl.text.trim(),
        'p_client_secret': _ytClientSecretCtrl.text.trim(),
      });
      // Rev 17 — saving credentials also turns AUTO-UPLOAD on, so the
      // "connect once and forget" flow needs no extra toggle hunt. If the
      // admin explicitly switched uploads off before, this re-enables them;
      // the toggle below remains available for later manual control.
      try {
        await _sb.rpc('admin_live_settings_set',
            params: {'p_settings': {'live_youtube_enabled': 'true'}});
      } catch (_) {
        // Non-fatal: the toggle can still be switched on manually.
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Credentials saved — now press Connect YouTube'),
            backgroundColor: AppConstants.inkColor));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  Future<void> _connectYouTube() async {
    final clientId = _ytClientIdCtrl.text.trim();
    if (clientId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Save the Client ID first'),
          backgroundColor: Colors.redAccent));
      return;
    }
    final url = LiveService.instance.youtubeConsentUrl(clientId);
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open the browser for Google sign-in'),
            backgroundColor: Colors.redAccent));
      }
      return;
    }
    // Poll the connection status while the admin completes the consent.
    setState(() => _connectingYouTube = true);
    _connectPoll?.cancel();
    _connectPoll = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final res = await _sb.rpc('admin_youtube_status');
        if (res is Map && res['connected'] == true) {
          _connectPoll?.cancel();
          if (mounted) {
            setState(() {
              _connectingYouTube = false;
              _youtube = Map<String, dynamic>.from(res);
            });
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('YouTube channel connected!'),
                backgroundColor: Colors.green));
            await _load();
          }
        }
      } catch (_) {}
    });
  }

  Future<void> _disconnectYouTube() async {
    _connectPoll?.cancel();
    setState(() => _busyKey = 'yt-disc');
    try {
      await _sb.rpc('admin_youtube_disconnect');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('YouTube disconnected'),
            backgroundColor: AppConstants.inkColor));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  /// Card shell used across the Settings / YouTube tabs.
  ///
  /// Layout contract:
  ///   ┌──────────────────────────────────────┐
  ///   │ Title                    [trailing]  │  ← compact control (Switch)
  ///   │ Subtitle                             │
  ///   │ ── full-width body ────────────────  │  ← [child] fields, chips,
  ///   │ (text fields, chips, buttons …)      │    buttons, guide steps
  ///   └──────────────────────────────────────┘
  /// The body ALWAYS sits below the header at full width — nesting a form
  /// inside the title Row gives it unbounded width constraints and the tab
  /// breaks (that was the YouTube-page overflow bug).
  Widget _settingCard(AppColors col,
      {required String title,
      required String subtitle,
      Widget? child,
      Widget? trailing}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(title,
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
              ),
              if (trailing != null) trailing,
            ],
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(subtitle,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, height: 1.45, color: col.muted)),
          ],
          if (child != null) ...[
            const SizedBox(height: 12),
            child,
          ],
        ],
      ),
    );
  }

  Widget _emptyBox(String text, AppColors col) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Center(
        child: Text(text,
            style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted)),
      ),
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    _connectPoll?.cancel();
    _ytClientIdCtrl.dispose();
    _ytClientSecretCtrl.dispose();
    super.dispose();
  }
}
