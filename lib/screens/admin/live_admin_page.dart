// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Admin: Live Management
//
// Full control over the LIVE feature:
//   • Overview — stats, active sessions (force-end), Zego recording status
//   • Recordings — per-session recording pipeline status + recover actions
//   • Settings — enable/disable live, in-app recording duration, YouTube on/off
//   • YouTube — connect the channel via OAuth (device-side redirect), setup
//     guide, disconnect, upload privacy
//
// Modelled on GoldAdminPage: embedded Column + TabBar, settings persisted
// through admin RPCs (no direct table writes from the client).
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/live_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../audio/live_room_screen.dart' show ZegoConfig;

class LiveAdminPage extends StatefulWidget {
  const LiveAdminPage({super.key});

  @override
  State<LiveAdminPage> createState() => _LiveAdminPageState();
}

class _LiveAdminPageState extends State<LiveAdminPage>
    with SingleTickerProviderStateMixin {
  final SupabaseClient _sb = Supabase.instance.client;
  late final TabController _tabs =
      TabController(length: 4, vsync: this);

  Map<String, String> _settings = {};
  Map<String, dynamic>? _overview;
  Map<String, dynamic>? _zego;
  Map<String, dynamic>? _youtube;
  bool _loading = true;
  String _busyKey = '';
  bool _connectingYouTube = false;
  Timer? _connectPoll;

  // Credential form controllers.
  final _zegoAppIdCtrl = TextEditingController();
  final _zegoSecretCtrl = TextEditingController();
  final _ytClientIdCtrl = TextEditingController();
  final _ytClientSecretCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await Future.wait<dynamic>([
        _sb.from('v3_settings').select('key,value'),
        _sb.rpc('admin_live_overview'),
        _sb.rpc('admin_zego_credentials_status'),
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
        _zego = Map<String, dynamic>.from(rows[2] as Map);
        _youtube = Map<String, dynamic>.from(rows[3] as Map);
        _loading = false;
        if (_zego?['app_id']?.toString().isNotEmpty ?? false) {
          _zegoAppIdCtrl.text = _zego!['app_id'].toString();
        } else {
          _zegoAppIdCtrl.text = ZegoConfig.appId.toString();
        }
        if ((_youtube?['client_id']?.toString().isNotEmpty ?? false)) {
          _ytClientIdCtrl.text = _youtube!['client_id'].toString();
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
            Tab(text: 'Recordings'),
            Tab(text: 'Settings'),
            Tab(text: 'YouTube'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _buildOverview(col),
              _buildRecordings(col),
              _buildSettings(col),
              _buildYouTube(col),
            ],
          ),
        ),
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
        if (_overview?['zego_configured'] != true)
          _warningCard(
              'Cloud recording is not configured. Add the Zego App ID + Server Secret below (Recording tab lives in Settings).',
              col),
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
            _statCard('Live now', '${stats['live_now'] ?? 0}',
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
        title: const Text('Force end this live?'),
        content: const Text(
            'All hosts are disconnected immediately. An active recording is stopped and saved.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('End live')),
        ],
      ),
    );
    if (sure != true) return;
    setState(() => _busyKey = 'end:$sessionId');
    try {
      await _sb.rpc('admin_live_end_session', params: {'p_session_id': sessionId});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Live ended'), backgroundColor: AppConstants.inkColor));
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
      'ready_on_cloud' || 'processing' || 'stopping' => Colors.orange,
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

  Future<void> _recoverRecording(String sessionId) async {
    setState(() => _busyKey = 'rec:$sessionId');
    try {
      await _sb.rpc('admin_live_recover_recording',
          params: {'p_session_id': sessionId});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Recording reset — a host or admin can now finish it from Live → Recordings'),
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

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _settingCard(
          col,
          title: 'Live feature',
          subtitle:
              'Turn the whole LIVE experience (Go Live, header icon, community box) on or off',
          child: Switch(
            value: enabled,
            activeColor: AppConstants.inkColor,
            onChanged: (v) => _saveSettings({'live_enabled': '$v'}),
          ),
        ),
        _settingCard(
          col,
          title: 'In-app recording duration',
          subtitle:
              'How much of each live recording is saved inside the app. The full episode goes to YouTube when connected.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final opt in const [(60, '1 min'), (300, '5 min'), (600, '10 min'), (3600, '1 hour')])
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
              'Upload the FULL live recording to the connected YouTube channel',
          child: Switch(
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
        // Zego cloud recording credentials.
        _settingCard(
          col,
          title: 'Zego Cloud Recording credentials',
          subtitle:
              'Required for the Record button. ZEGOCLOUD Console → your project → Server API → copy the App ID and Server Secret here.',
          child: Column(
            children: [
              TextField(
                controller: _zegoAppIdCtrl,
                decoration: const InputDecoration(
                    labelText: 'Zego App ID', border: OutlineInputBorder()),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _zegoSecretCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'Zego Server Secret', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _busyKey == 'zego' ? null : _saveZego,
                  child: Text(_busyKey == 'zego' ? 'Saving…' : 'Save credentials',
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _saveZego() async {
    setState(() => _busyKey = 'zego');
    try {
      await _sb.rpc('admin_zego_credentials_set', params: {
        'p_app_id': _zegoAppIdCtrl.text.trim(),
        'p_server_secret': _zegoSecretCtrl.text.trim(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Zego credentials saved'),
            backgroundColor: AppConstants.inkColor));
      }
      _zegoSecretCtrl.clear();
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_friendly(e)), backgroundColor: Colors.redAccent));
      }
    }
    if (mounted) setState(() => _busyKey = '');
  }

  // ── YouTube ───────────────────────────────────────────────────────────────

  Widget _buildYouTube(AppColors col) {
    final connected = _youtube?['connected'] == true;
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (connected) ...[
                Row(
                  children: [
                    const Icon(Icons.check_circle_rounded,
                        color: Colors.green, size: 20),
                    const SizedBox(width: 8),
                    Text('Connected · ${_mask(_ytClientIdCtrl.text)}',
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.green)),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    if (_connectingYouTube)
                      const SizedBox(
                          width: 18,
                          height: 18,
                          child:
                              CircularProgressIndicator(strokeWidth: 2)),
                    if (_connectingYouTube) const SizedBox(width: 8),
                    Text(
                        _connectingYouTube
                            ? 'Waiting for the Google authorization…'
                            : 'Status synced with the server',
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: col.muted)),
                  ],
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _busyKey == 'yt-disc' ? null : _disconnectYouTube,
                  icon: const Icon(Icons.link_off_rounded, size: 16),
                  label: Text('Disconnect channel',
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
                ),
              ] else ...[
                TextField(
                  controller: _ytClientIdCtrl,
                  decoration: const InputDecoration(
                      labelText: 'OAuth Client ID', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _ytClientSecretCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                      labelText: 'OAuth Client Secret',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppConstants.inkColor),
                        onPressed:
                            _busyKey == 'yt-save' ? null : _saveYouTubeCreds,
                        icon: const Icon(Icons.save_rounded, size: 16),
                        label: Text('Save credentials',
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.w800)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _connectingYouTube ? null : _connectYouTube,
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: Text('Connect YouTube',
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
                if (_connectingYouTube)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                              'Complete the Google consent in the browser. Shabdika catches the shabdika://youtube-oauth redirect automatically.',
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5, color: col.muted)),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        _settingCard(
          col,
          title: 'How to get the credentials (setup guide)',
          subtitle: '',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final step in const [
                '1. Open console.cloud.google.com and create (or open) a project.',
                '2. APIs & Services → Library → enable "YouTube Data API v3".',
                '3. APIs & Services → OAuth consent screen → External → add the scope https://www.googleapis.com/auth/youtube.upload.',
                '4. APIs & Services → Credentials → Create credentials → OAuth client ID → Application type "Web application".',
                '5. Under "Authorized redirect URIs" add exactly:  shabdika://youtube-oauth',
                '6. Copy the Client ID and Client Secret into the fields above and press "Save credentials".',
                '7. Press "Connect YouTube" — a Google consent page opens in your browser; sign in with the channel owner account and approve.',
                '8. Shabdika returns to the app automatically and the channel shows as connected.',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: Text(step,
                      style: GoogleFonts.dmSans(
                          fontSize: 12, height: 1.45, color: col.text)),
                ),
              const SizedBox(height: 4),
              Text(
                  'Note: YouTube review — uploads of unverified apps are private until Google audits the project. Keep uploads "unlisted" while testing.',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5, color: col.muted, height: 1.4)),
            ],
          ),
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

  Widget _settingCard(AppColors col,
      {required String title,
      required String subtitle,
      required Widget child}) {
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
            children: [
              Expanded(
                child: Text(title,
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
              ),
              child,
            ],
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(subtitle,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, height: 1.45, color: col.muted)),
          ],
          if (subtitle.isEmpty) const SizedBox(height: 8),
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
    _zegoAppIdCtrl.dispose();
    _zegoSecretCtrl.dispose();
    _ytClientIdCtrl.dispose();
    _ytClientSecretCtrl.dispose();
    super.dispose();
  }
}
