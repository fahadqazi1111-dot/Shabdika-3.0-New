// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import 'gold_admin_page.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Subscription Management (Gold + Pro overview)
//
// Mirrors GoldAdminPage conventions. Wired to the deployed subscription RPCs:
//   • Stats       — admin_gold_overview() jsonb (rendered defensively) plus
//                   client-side grouping of admin_list_gold_members(p_query:
//                   null, p_status: 'all') rows by plan (gold / pro) and
//                   status (active / expired).
//   • Pro members — plan='pro' rows highlighted with a purple accent.
//   • Quick actions — the full GoldAdminPage is embedded as a second section
//                   (it is self-contained: overview, plan editor,
//                   subscribers, settings).
//   • Settings    — gold_price_coins / gold_duration_months read from
//                   v3_settings and edited via admin_finance_settings_set.
// ═══════════════════════════════════════════════════════════════════════════

class SubscriptionsAdminPage extends StatefulWidget {
  const SubscriptionsAdminPage({super.key});

  @override
  State<SubscriptionsAdminPage> createState() => _SubscriptionsAdminPageState();
}

class _SubscriptionsAdminPageState extends State<SubscriptionsAdminPage> {
  final _sb = Supabase.instance.client;

  Map<String, dynamic>? _overview;
  List<Map<String, dynamic>>? _members;
  Map<String, String> _settings = {};
  bool _loading = true;
  bool _showGoldManagement = false; // quick-action section toggle

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<List<Map<String, dynamic>>> _loadMembers() async {
    try {
      final res = await _sb.rpc('admin_list_gold_members', params: {
        'p_query': null,
        'p_status': 'all',
        'p_limit': 300,
      });
      if (res is List) {
        return res
            .whereType<Map>()
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
      }
      return [];
    } catch (e) {
      debugPrint('SubscriptionsAdmin members: $e');
      return [];
    }
  }

  Future<void> _load() async {
    Map<String, dynamic>? overview;
    final settingsMap = <String, String>{};
    try {
      final res = await _sb.rpc('admin_gold_overview');
      if (res is Map) overview = Map<String, dynamic>.from(res);
    } catch (e) {
      debugPrint('SubscriptionsAdmin overview: $e');
    }
    try {
      final rows = await _sb.from('v3_settings').select('key,value');
      for (final r in (rows as List).cast<Map<String, dynamic>>()) {
        settingsMap[r['key'].toString()] = r['value']?.toString() ?? '';
      }
    } catch (e) {
      debugPrint('SubscriptionsAdmin settings: $e');
    }
    final members = await _loadMembers();

    if (!mounted) return;
    setState(() {
      _overview = overview;
      _settings = settingsMap;
      _members = members;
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

  // Client-side grouping of the members list by plan / status.
  List<Map<String, dynamic>> get _membersList =>
      _members ?? const <Map<String, dynamic>>[];

  bool _isActive(Map<String, dynamic> m) {
    final status = m['status']?.toString();
    if (status == 'active') return true;
    if (status == 'expired') return false;
    final expires = DateTime.tryParse(m['expires_at']?.toString() ?? '');
    return expires != null && expires.isAfter(DateTime.now());
  }

  List<Map<String, dynamic>> get _activeGold => _membersList
      .where((m) =>
          (m['plan']?.toString() ?? 'gold') == 'gold' && _isActive(m))
      .toList();

  List<Map<String, dynamic>> get _activePro => _membersList
      .where((m) =>
          (m['plan']?.toString() ?? 'gold') == 'pro' && _isActive(m))
      .toList();

  List<Map<String, dynamic>> get _expiredMembers =>
      _membersList.where((m) => !_isActive(m)).toList();

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Subscription Management',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Shabdika Gold + Pro — plans, members and pricing',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          const SizedBox(height: 10),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(
                  value: false,
                  label: Text('Overview'),
                  icon: Icon(Icons.donut_small_rounded, size: 15)),
              ButtonSegment(
                  value: true,
                  label: Text('Gold Management'),
                  icon: Icon(Icons.workspace_premium_rounded, size: 15)),
            ],
            selected: {_showGoldManagement},
            onSelectionChanged: (s) =>
                setState(() => _showGoldManagement = s.first),
            style: ButtonStyle(
              textStyle: WidgetStatePropertyAll(
                  GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
            ),
          ),
        ]),
      ),
      Expanded(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: _showGoldManagement
              // GoldAdminPage is fully self-contained — overview, plan
              // editor, subscribers and settings.
              ? const GoldAdminPage(key: ValueKey('gold-admin'))
              : _loading
                  ? const Center(
                      key: ValueKey('loading'),
                      child: CircularProgressIndicator(
                          color: AppConstants.goldColor))
                  : _buildOverviewBody(col, key: const ValueKey('overview')),
        ),
      ),
    ]);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // OVERVIEW BODY
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildOverviewBody(AppColors col, {Key? key}) {
    final overview = _overview;
    return ListView(
      key: key,
      padding: const EdgeInsets.all(16),
      children: [
        // ── Stats from admin_gold_overview() (defensive) ──────────────
        Text('Platform stats',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        if (overview == null || overview.isEmpty)
          _emptyBox(col, 'admin_gold_overview() returned no data')
        else
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: overview.entries
                .where((e) =>
                    e.value is num || e.value is bool || e.value is String)
                .map((e) => _statChip(col, e.key, e.value,
                    accent: AppConstants.goldColor))
                .toList(),
          ),
        const SizedBox(height: 18),

        // ── Membership counts grouped client-side by plan / status ────
        Text('Membership counts',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: _bigCountCard(
              col,
              icon: Icons.workspace_premium_rounded,
              accent: AppConstants.goldColor,
              title: 'Gold members',
              value: '${_activeGold.length}',
              subtitle:
                  'plan = gold · active of ${_membersList.where((m) => (m['plan']?.toString() ?? 'gold') == 'gold').length} total',
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _bigCountCard(
              col,
              icon: Icons.diamond_rounded,
              accent: Colors.deepPurple,
              title: 'Pro members',
              value: '${_activePro.length}',
              subtitle:
                  'plan = pro · active of ${_membersList.where((m) => (m['plan']?.toString() ?? 'gold') == 'pro').length} total',
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: _bigCountCard(
              col,
              icon: Icons.history_rounded,
              accent: Colors.blueGrey,
              title: 'Expired / ended',
              value: '${_expiredMembers.length}',
              subtitle: 'past memberships in the ledger',
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _bigCountCard(
              col,
              icon: Icons.groups_rounded,
              accent: AppConstants.inkColor,
              title: 'All records',
              value: '${_membersList.length}',
              subtitle: 'gold + pro membership rows',
            ),
          ),
        ]),
        const SizedBox(height: 18),

        // ── Pro members (highlighted) ─────────────────────────────────
        Text('Pro members',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 4),
        Text('plan = pro rows from admin_list_gold_members — highlighted',
            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        const SizedBox(height: 10),
        if (_activePro.isEmpty)
          _emptyBox(col, 'No active Pro members yet')
        else
          ..._activePro
              .take(20)
              .map((m) => _buildMemberRow(col, m, isPro: true)),
        const SizedBox(height: 18),

        // ── Subscription settings summary ─────────────────────────────
        Text('Subscription settings',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        _settingRow(
          col,
          icon: Icons.currency_exchange_rounded,
          title: 'Gold price (coins)',
          value: _settings['gold_price_coins']?.isNotEmpty == true
              ? '${_settings['gold_price_coins']} coins'
              : '200 coins',
          keyName: 'gold_price_coins',
        ),
        const SizedBox(height: 10),
        _settingRow(
          col,
          icon: Icons.repeat_rounded,
          title: 'Gold duration (months)',
          value: _settings['gold_duration_months']?.isNotEmpty == true
              ? '${_settings['gold_duration_months']} months'
              : '3 months',
          keyName: 'gold_duration_months',
        ),
        const SizedBox(height: 4),
        Text(
          'Plan cards (title / months / price / badge) live inside Gold Management → Plans.',
          style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
        ),
        const SizedBox(height: 18),

        // ── Quick actions ─────────────────────────────────────────────
        Text('Quick actions',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: col.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: col.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _quickAction(
                col,
                icon: Icons.workspace_premium_rounded,
                title: 'Open Gold Management',
                subtitle:
                    'Overview stats, plan editor, subscribers, grant & revoke',
                onTap: () => setState(() => _showGoldManagement = true),
              ),
              const SizedBox(height: 10),
              _quickAction(
                col,
                icon: Icons.tune_rounded,
                title: 'Edit pricing settings',
                subtitle:
                    'gold_price_coins / gold_duration_months via admin_finance_settings_set',
                onTap: () => _editSetting('gold_price_coins',
                    'Gold price (coins)', 'e.g. 200'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SETTINGS EDIT — admin_finance_settings_set
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _editSetting(String key, String title, String hint) async {
    final ctrl = TextEditingController(text: _settings[key] ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: hint),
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
    final value = ctrl.text.trim();
    if (value.isEmpty || int.tryParse(value) == null) {
      _toast('Enter a valid whole number', error: true);
      return;
    }
    try {
      await _sb.rpc('admin_finance_settings_set',
          params: {'p_settings': {key: value}});
      _toast('Saved');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHARED WIDGETS
  // ─────────────────────────────────────────────────────────────────────────

  Widget _statChip(AppColors col, String key, dynamic value,
      {Color accent = AppConstants.goldColor}) {
    final valueText =
        value is bool ? (value ? 'Yes' : 'No') : value.toString();
    return Container(
      constraints: const BoxConstraints(minWidth: 130),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(valueText,
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19, fontWeight: FontWeight.bold, color: accent)),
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

  Widget _bigCountCard(AppColors col,
      {required IconData icon,
      required Color accent,
      required String title,
      required String value,
      required String subtitle}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: accent, size: 19),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(value,
                style: GoogleFonts.playfairDisplay(
                    fontSize: 21, fontWeight: FontWeight.bold, color: accent)),
          ),
        ]),
        const SizedBox(height: 8),
        Text(title,
            style: GoogleFonts.dmSans(
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
                color: col.text)),
        Text(subtitle,
            style: GoogleFonts.dmSans(fontSize: 10, color: col.muted),
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
      ]),
    );
  }

  Widget _buildMemberRow(AppColors col, Map<String, dynamic> m,
      {required bool isPro}) {
    final name = _memberName(m);
    final username = m['username']?.toString() ?? '';
    final email = m['email']?.toString() ?? '';
    final expires = DateTime.tryParse(m['expires_at']?.toString() ?? '');
    final active = _isActive(m);
    final accent = isPro ? Colors.deepPurple : AppConstants.goldColor;
    final detail = [
      if (username.isNotEmpty) '@$username',
      if (email.isNotEmpty) email,
    ].join(' · ');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: active ? accent.withValues(alpha: 0.45) : col.border,
            width: active ? 1.3 : 1),
      ),
      child: Row(children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: accent.withValues(alpha: 0.14),
          ),
          child: Icon(
            isPro ? Icons.diamond_rounded : Icons.workspace_premium_rounded,
            color: active ? accent : Colors.grey,
            size: 19,
          ),
        ),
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
                if (detail.isNotEmpty)
                  Text(detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: col.muted)),
                if (expires != null)
                  Text(
                    active
                        ? 'Active until ${DateFormat('d MMM y').format(expires.toLocal())}'
                        : 'Ended ${DateFormat('d MMM y').format(expires.toLocal())}',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: active ? accent : col.muted),
                  ),
              ]),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text('PRO',
              style: GoogleFonts.dmSans(
                  fontSize: 9.5,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.6,
                  color: accent)),
        ),
      ]),
    );
  }

  String _memberName(Map<String, dynamic> m) {
    for (final k in const ['display_name', 'name', 'username', 'email']) {
      final v = m[k]?.toString();
      if (v != null && v.isNotEmpty) return v;
    }
    return m['uid']?.toString() ?? 'Unknown member';
  }

  Widget _settingRow(AppColors col,
      {required IconData icon,
      required String title,
      required String value,
      required String keyName}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppConstants.goldColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: AppConstants.goldColor, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                Text(value,
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5, color: col.muted)),
              ]),
        ),
        IconButton(
          icon: const Icon(Icons.edit_rounded, size: 19),
          color: col.subtext,
          tooltip: 'Edit via admin_finance_settings_set',
          onPressed: () => _editSetting(keyName, title, 'e.g. 200'),
        ),
      ]),
    );
  }

  Widget _quickAction(AppColors col,
      {required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, color: AppConstants.goldColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                          color: col.text)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: GoogleFonts.dmSans(
                          fontSize: 11, color: col.muted)),
                ]),
          ),
          const Icon(Icons.arrow_forward_ios_rounded,
              size: 13, color: Colors.grey),
        ],
      ),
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
