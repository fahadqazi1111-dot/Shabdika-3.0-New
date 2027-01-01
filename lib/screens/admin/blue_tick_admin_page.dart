// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../../services/email_service.dart'; // rev 22 — approval / rejection emails

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Blue Tick Verification
//
// Mirrors GoldAdminPage conventions. Wired to the deployed blue-tick RPCs:
//   • Overview      — blue_tick_admin_overview() jsonb, rendered defensively
//                     (scalars → stat chips; nested maps/sections expanded;
//                     the applications queue is taken from the overview
//                     shape, which was built for this page).
//   • Applications  — Approve / Reject per application via
//                     blue_tick_decide(p_application_id, p_approve, p_note)
//                     with an optional note dialog.
//   • Verified      — revoke the tick per user via blue_tick_revoke(p_uid)
//                     (falls back to a users query when the overview jsonb
//                     has no verified list).
//   • Settings      — blue_tick_settings_set(p_price?, p_enabled?) for the
//                     application price + enabled toggle; tier pricing via
//                     admin_finance_settings_set (blue_tick_tier1_coins /
//                     _months, blue_tick_tier2_coins / _months).
// ═══════════════════════════════════════════════════════════════════════════

class BlueTickAdminPage extends StatefulWidget {
  const BlueTickAdminPage({super.key});

  @override
  State<BlueTickAdminPage> createState() => _BlueTickAdminPageState();
}

class _BlueTickAdminPageState extends State<BlueTickAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);

  final _sb = Supabase.instance.client;

  Map<String, dynamic>? _overview;
  List<Map<String, dynamic>>? _applications;
  List<Map<String, dynamic>>? _verified;
  bool _verifiedFromFallback = false;
  Map<String, String> _settings = {};
  bool _loading = true;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<Map<String, List<Map<String, dynamic>>>> _loadVerified(
      Map<String, dynamic> overview) async {
    // Prefer the list inside the overview jsonb (built for this page).
    for (final key in const ['verified', 'verified_users', 'verified_list']) {
      final v = overview[key];
      if (v is List && v.isNotEmpty) {
        return {
          key: v
              .whereType<Map>()
              .map((r) => Map<String, dynamic>.from(r))
              .toList()
        };
      }
    }
    // Fallback — users where is_verified (RLS may block; handled quietly).
    try {
      final rows = await _sb
          .from('users')
          .select('uid,display_name,username,email,photo_url,is_verified,verification_status,verified_until')
          .eq('is_verified', true)
          .order('display_name', ascending: true)
          .limit(300);
      return {
        'users': (rows as List)
            .whereType<Map>()
            .map((r) => Map<String, dynamic>.from(r))
            .toList()
      };
    } catch (e) {
      debugPrint('BlueTickAdmin verified fallback: $e');
      return {'users': []};
    }
  }

  Future<void> _load() async {
    Map<String, dynamic>? overview;
    List<Map<String, dynamic>>? applications;
    List<Map<String, dynamic>>? verified;
    bool fromFallback = false;
    final settingsMap = <String, String>{};

    try {
      final res = await _sb.rpc('blue_tick_admin_overview');
      if (res is Map) overview = Map<String, dynamic>.from(res);
    } catch (e) {
      debugPrint('BlueTickAdmin overview: $e');
    }

    // Applications — from the overview jsonb shape (list under any of the
    // usual keys). blue_tick_admin_overview was built to carry this.
    if (overview != null) {
      for (final key in const ['applications', 'pending', 'queue']) {
        final v = overview[key];
        if (v is List) {
          applications = v
              .whereType<Map>()
              .map((r) => Map<String, dynamic>.from(r))
              .toList();
          break;
        }
      }
    }

    try {
      final rows =
          await _sb.from('v3_settings').select('key,value');
      for (final r in (rows as List).cast<Map<String, dynamic>>()) {
        settingsMap[r['key'].toString()] = r['value']?.toString() ?? '';
      }
    } catch (e) {
      debugPrint('BlueTickAdmin settings: $e');
    }

    if (overview != null) {
      final res = await _loadVerified(overview);
      final entry = res.entries.first;
      verified = entry.value;
      fromFallback = entry.key == 'users';
    }

    if (!mounted) return;
    setState(() {
      _overview = overview;
      _applications = applications ?? const [];
      _verified = verified ?? const [];
      _verifiedFromFallback = fromFallback;
      _settings = settingsMap;
      _loading = false;
    });
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ACTIONS
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _decide(Map<String, dynamic> app, bool approve) async {
    final appId = _field(app, ['id', 'application_id', 'app_id']) ?? '';
    final name = _appName(app);
    if (appId.isEmpty) {
      _toast('Application has no id — cannot decide', error: true);
      return;
    }

    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(approve ? 'Approve verification?' : 'Reject application?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              approve
                  ? '$name will receive the blue verified tick immediately.'
                  : '$name will be notified that the application was not approved.',
              style: GoogleFonts.dmSans(fontSize: 13, height: 1.45)),
          const SizedBox(height: 12),
          TextField(
            controller: noteCtrl,
            maxLines: 2,
            decoration: const InputDecoration(
                labelText: 'Note (optional — sent with the decision)'),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor:
                    approve ? Colors.blue : Colors.redAccent,
                foregroundColor: Colors.white,
                elevation: 0),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(approve ? 'Approve' : 'Reject'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busyId = appId);
    try {
      await _sb.rpc('blue_tick_decide', params: {
        'p_application_id': appId,
        'p_approve': approve,
        'p_note': noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
      });
      _toast(approve
          ? 'Approved — $name is now verified'
          : 'Application rejected');
      // rev 22 — decision email to the applicant (best effort, sent from the
      // admin's device via the app's Gmail SMTP pipeline).
      _sendDecisionEmail(app: app, approve: approve, note: noteCtrl.text.trim());
      await _load();
    } catch (e) {
      _toast('Decision failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// rev 22 — blue tick decision email. The overview now carries the
  /// applicant's email + tier months, so the admin device can send the
  /// branded approval / rejection email right after the RPC succeeds.
  void _sendDecisionEmail({
    required Map<String, dynamic> app,
    required bool approve,
    required String note,
  }) {
    final email = _field(app, ['email']) ?? '';
    if (email.isEmpty || !email.contains('@')) return;
    final name = _appName(app);
    if (approve) {
      EmailService.instance
          .sendBlueTickApprovedEmail(
            recipientEmail: email,
            applicantName: name,
            months: int.tryParse(_field(app, ['months']) ?? '3') ?? 3,
          )
          .catchError((_) => false);
    } else {
      final refunded = (_field(app, ['paid_with']) ?? '') == 'wallet' &&
          (int.tryParse(_field(app, ['price']) ?? '0') ?? 0) > 0;
      EmailService.instance
          .sendBlueTickRejectedEmail(
            recipientEmail: email,
            applicantName: name,
            adminNote: note.isEmpty ? null : note,
            refunded: refunded,
          )
          .catchError((_) => false);
    }
  }

  Future<void> _revoke(Map<String, dynamic> user) async {
    final uid = _field(user, ['uid', 'user_uid', 'id']) ?? '';
    final name = _userName(user);
    if (uid.isEmpty) {
      _toast('User has no id — cannot revoke', error: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Revoke $name\'s blue tick?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text(
            'The verified badge is removed immediately and the user is notified.',
            style: GoogleFonts.dmSans(fontSize: 13)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
              child: const Text('Revoke')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busyId = uid);
    try {
      await _sb.rpc('blue_tick_revoke', params: {'p_uid': uid});
      _toast('Blue tick revoked — $name');
      await _load();
    } catch (e) {
      _toast('Revoke failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // FIELD HELPERS — the overview jsonb shape is inspected at runtime, so all
  // fields are read defensively with key fallbacks.
  // ─────────────────────────────────────────────────────────────────────────

  String? _field(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v != null && v.toString().isNotEmpty) return v.toString();
    }
    return null;
  }

  String _appName(Map<String, dynamic> app) =>
      _field(app, ['display_name', 'name', 'username', 'email']) ?? 'User';

  String _userName(Map<String, dynamic> user) =>
      _field(user, ['display_name', 'name', 'username', 'email']) ?? 'User';

  // ─────────────────────────────────────────────────────────────────────────
  // BUILD
  // ─────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Blue Tick Verification',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Applications queue • verified users • pricing & availability',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        ]),
      ),
      TabBar(
        controller: _tabs,
        isScrollable: true,
        labelColor: col.text,
        unselectedLabelColor: col.muted,
        indicatorColor: AppConstants.goldColor,
        labelStyle:
            GoogleFonts.dmSans(fontSize: 12.5, fontWeight: FontWeight.bold),
        tabs: const [
          Tab(text: 'Applications'),
          Tab(text: 'Verified Users'),
          Tab(text: 'Settings'),
        ],
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : TabBarView(
                controller: _tabs,
                children: [
                  _buildApplicationsTab(col),
                  _buildVerifiedTab(col),
                  _buildSettingsTab(col),
                ],
              ),
      ),
    ]);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 1 — applications queue
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildApplicationsTab(AppColors col) {
    final overview = _overview;
    final apps = _applications ?? const <Map<String, dynamic>>[];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (overview == null)
          _emptyBox(col,
              'blue_tick_admin_overview() returned no data — stats unavailable')
        else if (overview.isNotEmpty) ...[
          Text('Overview',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: overview.entries
                .where((e) =>
                    e.value is num || e.value is bool || e.value is String)
                .map((e) => _statChip(col, e.key, e.value))
                .toList(),
          ),
        ],
        const SizedBox(height: 18),
        Text('Applications',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 4),
        Text('${apps.length} application${apps.length == 1 ? '' : 's'} in the queue',
            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        const SizedBox(height: 10),
        if (apps.isEmpty)
          _emptyBox(col, 'No verification applications right now')
        else
          ...apps.map((a) => _buildApplicationRow(col, a)),
      ],
    );
  }

  Widget _buildApplicationRow(AppColors col, Map<String, dynamic> app) {
    final appId = _field(app, ['id', 'application_id', 'app_id']) ?? '';
    final name = _appName(app);
    final username = _field(app, ['username']) ?? '';
    final photo = _field(app, ['photo_url', 'avatar_url', 'avatar']) ?? '';
    final email = _field(app, ['email']) ?? '';
    final uid = _field(app, ['uid', 'user_uid']) ?? '';
    final tier = _field(app, ['tier']) ?? '';
    final months = _field(app, ['months']);
    final priceCoins = _field(app, ['price_coins', 'price']) ?? '';
    final appliedRaw =
        _field(app, ['created_at', 'applied_at', 'applied_date']);
    final applied = DateTime.tryParse(appliedRaw ?? '');
    final status = (_field(app, ['status']) ?? 'pending').toLowerCase();
    final df = DateFormat('d MMM y, HH:mm');

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: Colors.blue.withValues(alpha: 0.1),
            backgroundImage: photo.isNotEmpty ? NetworkImage(photo) : null,
            child: photo.isEmpty
                ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.blue))
                : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(name,
                          style: GoogleFonts.dmSans(
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                              color: col.text),
                          overflow: TextOverflow.ellipsis),
                    ),
                    if (username.isNotEmpty) ...[
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text('@$username',
                            style: GoogleFonts.dmSans(
                                fontSize: 10.5, color: col.muted),
                            overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ]),
                  if (email.isNotEmpty)
                    Text(email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, color: col.muted)),
                ]),
          ),
          _statusPill(col, status),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (tier.isNotEmpty) _metaPill(col, 'Tier $tier', Colors.blue),
          if (months != null) _metaPill(col, '$months months', Colors.blue),
          if (priceCoins.isNotEmpty)
            _metaPill(col, '$priceCoins coins', AppConstants.goldColor),
          if (uid.isNotEmpty)
            _metaPill(
                col,
                uid.length > 10 ? 'uid …${uid.substring(uid.length - 6)}' : uid,
                Colors.blueGrey),
        ]),
        const SizedBox(height: 8),
        Text(
            applied != null
                ? 'Applied ${df.format(applied.toLocal())} · ${TimeUtil.formatRelative(applied)}'
                : 'Applied date not reported',
            style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.redAccent,
                side:
                    BorderSide(color: Colors.redAccent.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: (_busyId == appId || status == 'approved' || status == 'rejected')
                  ? null
                  : () => _decide(app, false),
              icon: const Icon(Icons.close_rounded, size: 16),
              label: const Text('Reject'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: (_busyId == appId || status == 'approved' || status == 'rejected')
                  ? null
                  : () => _decide(app, true),
              icon: _busyId == appId
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.verified_rounded, size: 16),
              label: const Text('Approve'),
            ),
          ),
        ]),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 2 — verified users
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildVerifiedTab(AppColors col) {
    final verified = _verified ?? const <Map<String, dynamic>>[];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Verified users',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 2),
        Text(
            _verifiedFromFallback
                ? 'Source: users.is_verified — ${verified.length} account${verified.length == 1 ? '' : 's'}'
                : 'Source: blue_tick_admin_overview() — ${verified.length} account${verified.length == 1 ? '' : 's'}',
            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        const SizedBox(height: 12),
        if (verified.isEmpty)
          _emptyBox(col, 'No verified users yet')
        else
          ...verified.map((u) => _buildVerifiedRow(col, u)),
      ],
    );
  }

  Widget _buildVerifiedRow(AppColors col, Map<String, dynamic> u) {
    final uid = _field(u, ['uid', 'user_uid', 'id']) ?? '';
    final name = _userName(u);
    final username = _field(u, ['username']) ?? '';
    final photo = _field(u, ['photo_url', 'avatar_url', 'avatar']) ?? '';
    final verifiedUntil = DateTime.tryParse(
        _field(u, ['verified_until', 'expires_at', 'until']) ?? '');

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Stack(children: [
          CircleAvatar(
            radius: 21,
            backgroundColor: Colors.blue.withValues(alpha: 0.1),
            backgroundImage: photo.isNotEmpty ? NetworkImage(photo) : null,
            child: photo.isEmpty
                ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.blue))
                : null,
          ),
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: const BoxDecoration(
                  shape: BoxShape.circle, color: Colors.blue),
              child: const Icon(Icons.check_rounded,
                  size: 11, color: Colors.white),
            ),
          ),
        ]),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                        color: col.text),
                    overflow: TextOverflow.ellipsis),
                if (username.isNotEmpty)
                  Text('@$username',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: col.muted)),
                if (verifiedUntil != null)
                  Text(
                      'Until ${DateFormat('d MMM y').format(verifiedUntil.toLocal())}',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: col.muted)),
              ]),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.redAccent,
            side: BorderSide(color: Colors.redAccent.withValues(alpha: 0.5)),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          onPressed:
              (_busyId == uid || uid.isEmpty) ? null : () => _revoke(u),
          icon: _busyId == uid
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.gpp_bad_rounded, size: 16),
          label: const Text('Revoke'),
        ),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 3 — settings
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildSettingsTab(AppColors col) {
    String s(String key, String fallback) =>
        (_settings[key]?.isNotEmpty == true) ? _settings[key]! : fallback;
    final enabled = (_settings['blue_tick_enabled'] ?? 'true').toLowerCase() != 'false';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _settingCard(
          col,
          icon: Icons.toggle_on_rounded,
          title: 'Applications enabled',
          subtitle: enabled
              ? 'Users can apply for the blue tick from their profile'
              : 'Applications are paused — the apply entry point is hidden for users',
          trailing: Switch(
            value: enabled,
            activeColor: AppConstants.goldColor,
            onChanged: (v) => _saveBlueTickSettings(pEnabled: v),
          ),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.currency_exchange_rounded,
          title: 'Application price (coins)',
          subtitle:
              'Legacy single-tier price charged from the wallet.\nCurrent: ${s('blue_tick_price_coins', '50')} coins',
          onTap: () => _editBlueTickPrice(),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.looks_one_rounded,
          title: 'Tier 1 pricing — 3 months package',
          subtitle:
              'blue_tick_tier1_coins / blue_tick_tier1_months\nCurrent: ${s('blue_tick_tier1_coins', '50')} coins · ${s('blue_tick_tier1_months', '3')} months',
          onTap: () => _editTierSetting(
              coinsKey: 'blue_tick_tier1_coins',
              monthsKey: 'blue_tick_tier1_months',
              defaultCoins: '50',
              defaultMonths: '3'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.looks_two_rounded,
          title: 'Tier 2 pricing — 9 months package',
          subtitle:
              'blue_tick_tier2_coins / blue_tick_tier2_months\nCurrent: ${s('blue_tick_tier2_coins', '75')} coins · ${s('blue_tick_tier2_months', '9')} months',
          onTap: () => _editTierSetting(
              coinsKey: 'blue_tick_tier2_coins',
              monthsKey: 'blue_tick_tier2_months',
              defaultCoins: '75',
              defaultMonths: '9'),
        ),
      ],
    );
  }

  Future<void> _saveBlueTickSettings({int? pPrice, bool? pEnabled}) async {
    setState(() => _busyId = 'settings');
    try {
      await _sb.rpc('blue_tick_settings_set', params: {
        'p_price': pPrice,
        'p_enabled': pEnabled,
      });
      _toast('Blue tick settings saved');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _editBlueTickPrice() async {
    final ctrl =
        TextEditingController(text: _settings['blue_tick_price_coins'] ?? '50');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Application price (coins)',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: 'e.g. 50'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.goldColor,
                  foregroundColor: Colors.black),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final price = int.tryParse(ctrl.text.trim());
    if (price == null || price < 0) {
      _toast('Enter a valid coin price (0 or more)', error: true);
      return;
    }
    await _saveBlueTickSettings(pPrice: price);
  }

  Future<void> _editTierSetting(
      {required String coinsKey,
      required String monthsKey,
      required String defaultCoins,
      required String defaultMonths}) async {
    final coinsCtrl =
        TextEditingController(text: _settings[coinsKey] ?? defaultCoins);
    final monthsCtrl =
        TextEditingController(text: _settings[monthsKey] ?? defaultMonths);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('$coinsKey / $monthsKey',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: coinsCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Price (coins)'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: monthsCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Months'),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.goldColor,
                  foregroundColor: Colors.black),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final coins = int.tryParse(coinsCtrl.text.trim());
    final months = int.tryParse(monthsCtrl.text.trim());
    if (coins == null || coins < 0 || months == null || months < 1) {
      _toast('Enter a coin price of 0+ and months of 1+', error: true);
      return;
    }
    setState(() => _busyId = coinsKey);
    try {
      await _sb.rpc('admin_finance_settings_set', params: {
        'p_settings': {coinsKey: '$coins', monthsKey: '$months'},
      });
      _toast('Tier pricing saved');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHARED
  // ─────────────────────────────────────────────────────────────────────────

  Widget _statChip(AppColors col, String key, dynamic value) {
    final valueText =
        value is bool ? (value ? 'Yes' : 'No') : value.toString();
    return Container(
      constraints: const BoxConstraints(minWidth: 130),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border:
            Border.all(color: Colors.blue.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(valueText,
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: Colors.blue)),
          const SizedBox(height: 2),
          Text(_prettyKey(key),
              style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
        ],
      ),
    );
  }

  String _prettyKey(String key) {
    final withSpaces = key.replaceAll('_', ' ').trim();
    return withSpaces.isEmpty
        ? key
        : withSpaces[0].toUpperCase() + withSpaces.substring(1);
  }

  Widget _settingCard(AppColors col,
      {required IconData icon,
      required String title,
      required String subtitle,
      VoidCallback? onTap,
      Widget? trailing}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: Colors.blue.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: Colors.blue, size: 21),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(subtitle,
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5, color: col.muted, height: 1.4)),
              ]),
        ),
        if (trailing != null)
          trailing
        else
          IconButton(
            icon: const Icon(Icons.edit_rounded, size: 20),
            color: col.subtext,
            onPressed: onTap,
          ),
      ]),
    );
  }

  Widget _statusPill(AppColors col, String status) {
    final color = switch (status) {
      'pending' => Colors.orange,
      'approved' => Colors.green,
      'rejected' => Colors.redAccent,
      _ => Colors.blueGrey,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(status.toUpperCase(),
          style: GoogleFonts.dmSans(
              fontSize: 9.5, fontWeight: FontWeight.bold, color: color)),
    );
  }

  Widget _metaPill(AppColors col, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: color)),
    );
  }

  Widget _emptyBox(AppColors col, String msg) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: col.border)),
      child: Center(
          child: Text(msg,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted))),
    );
  }
}
