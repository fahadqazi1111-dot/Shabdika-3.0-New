// ignore_for_file: use_build_context_synchronously

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Shabdika Gold Management
//
// Mirrors CoinStoreAdminPage conventions. Wired to the deployed gold RPCs:
//   • Overview  — admin_gold_overview() jsonb stats (rendered defensively —
//                 unknown keys still appear as stat chips)
//   • Plans     — gold_plans editor via admin_upsert_gold_plan /
//                 admin_delete_gold_plan (title, months, price, badge, sort)
//   • Members   — admin_list_gold_members(p_query, p_status, p_limit) with
//                 search + status filters; per-member actions via
//                 admin_set_membership (extend / gold⇄pro / deactivate) and
//                 admin_grant_gold for granting Gold to any user
//   • Settings  — gold_price_coins / gold_duration_months /
//                 gold_podcast_quota via admin_finance_settings_set
// ═══════════════════════════════════════════════════════════════════════════

class GoldAdminPage extends StatefulWidget {
  const GoldAdminPage({super.key});

  @override
  State<GoldAdminPage> createState() => _GoldAdminPageState();
}

class _GoldAdminPageState extends State<GoldAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 4, vsync: this);

  final _sb = Supabase.instance.client;

  List<Map<String, dynamic>>? _plans;
  List<Map<String, dynamic>>? _members;
  Map<String, dynamic>? _overview;
  Map<String, String> _settings = {};
  bool _loading = true;
  String? _busyKey; // plan id / member uid / grant being mutated

  // Members search + filter (debounced)
  final TextEditingController _memberSearchCtrl = TextEditingController();
  Timer? _memberSearchDebounce;
  String _memberStatusFilter = 'all';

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
    _memberSearchDebounce?.cancel();
    _memberSearchCtrl.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rows = await Future.wait<dynamic>([
        _sb.from('gold_plans').select().order('sort', ascending: true),
        _sb.from('v3_settings').select('key,value'),
        _sb.rpc('admin_gold_overview'),
        _loadMembers(),
      ]);
      final settingsMap = <String, String>{};
      for (final r in (rows[1] as List).cast<Map<String, dynamic>>()) {
        settingsMap[r['key'].toString()] = r['value']?.toString() ?? '';
      }
      if (!mounted) return;
      setState(() {
        _plans = (rows[0] as List)
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
        _settings = settingsMap;
        _overview = rows[2] is Map ? Map<String, dynamic>.from(rows[2]) : null;
        _members = (rows[3] as List)
            .whereType<Map>()
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
        _loading = false;
      });
    } catch (e) {
      debugPrint('GoldAdminPage load: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<List<Map<String, dynamic>>> _loadMembers() async {
    final q = _memberSearchCtrl.text.trim();
    try {
      final res = await _sb.rpc('admin_list_gold_members', params: {
        'p_query': q.isEmpty ? null : q,
        'p_status': _memberStatusFilter,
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
      debugPrint('GoldAdminPage members: $e');
      return [];
    }
  }

  Future<void> _reloadMembers() async {
    final members = await _loadMembers();
    if (!mounted) return;
    setState(() => _members = members);
  }

  void _onMemberSearchChanged(String value) {
    _memberSearchDebounce?.cancel();
    _memberSearchDebounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _reloadMembers();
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

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Shabdika Gold Management',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Stats • plans • subscribers • pricing settings',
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
          Tab(text: 'Overview'),
          Tab(text: 'Plans'),
          Tab(text: 'Subscribers'),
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
                  _buildOverviewTab(col),
                  _buildPlansTab(col),
                  _buildMembersTab(col),
                  _buildSettingsTab(col),
                ],
              ),
      ),
    ]);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // OVERVIEW — admin_gold_overview() stats, rendered defensively
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildOverviewTab(AppColors col) {
    final overview = _overview;
    if (overview == null || overview.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _emptyBox(col, 'Gold stats unavailable — admin_gold_overview() returned no data'),
        ],
      );
    }

    // The RPC returns a jsonb stats object; unknown keys must still render.
    final entries = overview.entries.toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Gold at a glance',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: entries.map((e) => _statChip(col, e.key, e.value)).toList(),
        ),
        const SizedBox(height: 18),
        Text('Actions',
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
              _overviewAction(
                col,
                icon: Icons.workspace_premium_rounded,
                title: 'Manage plans',
                subtitle: 'Edit months, coin pricing, badges and ordering',
                onTap: () => _tabs.animateTo(1),
              ),
              const SizedBox(height: 10),
              _overviewAction(
                col,
                icon: Icons.people_alt_rounded,
                title: 'Manage subscribers',
                subtitle: 'Search members, extend, switch plan, grant Gold',
                onTap: () => _tabs.animateTo(2),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Renders one stats key defensively — scalar values become chips, lists
  /// become counts, maps/unknown types are skipped.
  Widget _statChip(AppColors col, String key, dynamic value) {
    String label;
    String valueText;
    if (value is List) {
      label = _prettyKey(key);
      valueText = '${value.length}';
    } else if (value is num || value is bool || value is String) {
      label = _prettyKey(key);
      valueText = value is bool ? (value ? 'Yes' : 'No') : value.toString();
    } else {
      return const SizedBox.shrink();
    }
    return Container(
      constraints: const BoxConstraints(minWidth: 130),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(valueText,
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.goldColor)),
          const SizedBox(height: 2),
          Text(label,
              style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
        ],
      ),
    );
  }

  String _prettyKey(String key) {
    final withSpaces =
        key.replaceAll('_', ' ').trim();
    return withSpaces.isEmpty
        ? key
        : withSpaces[0].toUpperCase() + withSpaces.substring(1);
  }

  Widget _overviewAction(AppColors col,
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
                      style:
                          GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                ]),
          ),
          const Icon(Icons.arrow_forward_ios_rounded,
              size: 13, color: Colors.grey),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PLANS — gold_plans editor
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildPlansTab(AppColors col) {
    final plans = _plans ?? const <Map<String, dynamic>>[];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _GoldAddButton(label: 'Add Plan', onTap: () => _editPlan(null)),
        const SizedBox(height: 12),
        if (plans.isEmpty)
          _emptyBox(col, 'No plans yet — users cannot subscribe until one exists')
        else
          ...plans.map((p) => _buildPlanRow(col, p)),
      ],
    );
  }

  Widget _buildPlanRow(AppColors col, Map<String, dynamic> p) {
    final id = p['id']?.toString() ?? '';
    final title = p['title']?.toString() ?? '';
    final months = (p['months'] as num?)?.toInt() ?? 0;
    final priceCoins = (p['price_coins'] as num?)?.toInt() ?? 0;
    final badge = p['badge']?.toString() ?? '';
    final isActive = p['is_active'] == true;
    final sort = (p['sort'] as num?)?.toInt() ?? 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 42,
          height: 42,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
                colors: [AppConstants.goldColor, AppConstants.gold2Color]),
          ),
          child: const Icon(Icons.workspace_premium_rounded,
              color: Colors.black, size: 22),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$title — $months month${months == 1 ? '' : 's'}',
                style: GoogleFonts.dmSans(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 2),
            Row(children: [
              const Icon(Icons.monetization_on_rounded,
                  size: 13, color: AppConstants.goldColor),
              const SizedBox(width: 4),
              Text('$priceCoins coins',
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
              if (badge.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text('• $badge',
                    style:
                        GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
              ],
              const SizedBox(width: 8),
              Text('• sort $sort',
                  style:
                      GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
            ]),
          ]),
        ),
        _statusPill(col, isActive ? 'Active' : 'Hidden',
            isActive ? Colors.green : Colors.orange),
        IconButton(
          icon: _busyKey == id
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: _busyKey == id ? null : () => _editPlan(p),
        ),
        IconButton(
          icon: const Icon(Icons.delete_rounded, size: 20),
          color: Colors.red.shade400,
          onPressed: () => _deletePlan(id, title),
        ),
      ]),
    );
  }

  Future<void> _editPlan(Map<String, dynamic>? existing) async {
    final titleCtrl =
        TextEditingController(text: existing?['title']?.toString() ?? '');
    final monthsCtrl = TextEditingController(
        text: existing?['months']?.toString() ?? '3');
    final priceCtrl = TextEditingController(
        text: existing?['price_coins']?.toString() ?? '200');
    final badgeCtrl =
        TextEditingController(text: existing?['badge']?.toString() ?? '');
    final sortCtrl =
        TextEditingController(text: existing?['sort']?.toString() ?? '0');
    bool active = existing?['is_active'] != false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(existing == null ? 'Add Gold Plan' : 'Edit Gold Plan',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(
                    labelText: 'Plan title — e.g. 3 Months'),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: monthsCtrl,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: 'Months'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Price (coins)'),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              TextField(
                controller: badgeCtrl,
                decoration: const InputDecoration(
                    labelText: 'Badge (optional) — e.g. Most Popular'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: sortCtrl,
                keyboardType: TextInputType.number,
                decoration:
                    const InputDecoration(labelText: 'Sort order'),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title:
                    Text('Active', style: GoogleFonts.dmSans(fontSize: 14)),
                value: active,
                activeColor: AppConstants.goldColor,
                onChanged: (v) => setD(() => active = v),
              ),
            ]),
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
      ),
    );
    if (ok != true) return;

    final title = titleCtrl.text.trim();
    final months = int.tryParse(monthsCtrl.text.trim());
    final price = int.tryParse(priceCtrl.text.trim());
    if (title.isEmpty || months == null || months < 1 || price == null || price < 0) {
      _toast('Title, months (1+) and a coin price of 0+ are required',
          error: true);
      return;
    }

    final busyId = existing?['id']?.toString() ?? 'new';
    setState(() => _busyKey = busyId);
    try {
      await _sb.rpc('admin_upsert_gold_plan', params: {
        'p_id': existing?['id']?.toString(),
        'p_title': title,
        'p_months': months,
        'p_price_coins': price,
        'p_badge': badgeCtrl.text.trim(),
        'p_is_active': active,
        'p_sort': int.tryParse(sortCtrl.text.trim()) ?? 0,
      });
      _toast(existing == null ? 'Plan added' : 'Plan updated');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  Future<void> _deletePlan(String id, String title) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete $title?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text('Existing members keep their membership — only the '
            'plan disappears from the purchase screen.',
            style: GoogleFonts.dmSans(fontSize: 13)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busyKey = id);
    try {
      await _sb.rpc('admin_delete_gold_plan', params: {'p_id': id});
      _toast('Plan deleted');
      await _load();
    } catch (e) {
      _toast('Delete failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SUBSCRIBERS — admin_list_gold_members + admin_set_membership + grant
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildMembersTab(AppColors col) {
    final members = _members;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _memberSearchCtrl,
                  onChanged: _onMemberSearchChanged,
                  decoration: InputDecoration(
                    hintText: 'Search username, email or name…',
                    hintStyle: GoogleFonts.dmSans(
                        color: col.muted, fontSize: 13),
                    prefixIcon: Icon(Icons.search_rounded,
                        color: col.muted, size: 20),
                    filled: true,
                    fillColor: col.card,
                    contentPadding: const EdgeInsets.symmetric(vertical: 0),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: col.border)),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: col.border)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 46,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _grantGold,
                  icon: const Icon(Icons.person_add_rounded, size: 18),
                  label: Text('Grant',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 13)),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Row(
            children: [
              _statusChip(col, 'all', 'All'),
              const SizedBox(width: 8),
              _statusChip(col, 'active', 'Active'),
              const SizedBox(width: 8),
              _statusChip(col, 'expired', 'Expired'),
            ],
          ),
        ),
        Expanded(
          child: members == null
              ? const Center(
                  child: CircularProgressIndicator(
                      color: AppConstants.goldColor))
              : RefreshIndicator(
                  color: AppConstants.goldColor,
                  onRefresh: _reloadMembers,
                  child: members.isEmpty
                      ? ListView(
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(24),
                              child: _emptyBox(col,
                                  'No Gold members match this search / filter'),
                            ),
                          ],
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: members.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (ctx, i) =>
                              _buildMemberRow(col, members[i]),
                        ),
                ),
        ),
      ],
    );
  }

  Widget _statusChip(AppColors col, String value, String label) {
    final selected = _memberStatusFilter == value;
    return InkWell(
      onTap: () {
        if (_memberStatusFilter == value) return;
        setState(() {
          _memberStatusFilter = value;
          _members = null;
        });
        _reloadMembers();
      },
      borderRadius: BorderRadius.circular(99),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? AppConstants.goldColor.withValues(alpha: 0.18)
              : col.card,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
              color: selected
                  ? AppConstants.goldColor
                  : col.border),
        ),
        child: Text(label,
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: selected ? AppConstants.goldColor : col.muted)),
      ),
    );
  }

  String _memberName(Map<String, dynamic> m) {
    for (final k in const ['display_name', 'name', 'username', 'email']) {
      final v = m[k]?.toString();
      if (v != null && v.isNotEmpty) return v;
    }
    return m['uid']?.toString() ?? 'Unknown member';
  }

  bool _memberActive(Map<String, dynamic> m) {
    final status = m['status']?.toString();
    if (status == 'active') return true;
    if (status == 'expired') return false;
    final expires = DateTime.tryParse(m['expires_at']?.toString() ?? '');
    return expires != null && expires.isAfter(DateTime.now());
  }

  Widget _buildMemberRow(AppColors col, Map<String, dynamic> m) {
    final uid = m['uid']?.toString() ?? '';
    final name = _memberName(m);
    final username = m['username']?.toString() ?? '';
    final email = m['email']?.toString() ?? '';
    final plan = (m['plan']?.toString().isNotEmpty == true)
        ? m['plan'].toString()
        : 'gold';
    final expires = DateTime.tryParse(m['expires_at']?.toString() ?? '');
    final active = _memberActive(m);
    final detail = [
      if (username.isNotEmpty) '@$username',
      if (email.isNotEmpty) email,
    ].join(' · ');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: active
                ? AppConstants.goldColor.withValues(alpha: 0.4)
                : col.border),
      ),
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: AppConstants.goldColor.withValues(alpha: 0.14),
          ),
          child: Icon(
            active ? Icons.workspace_premium_rounded : Icons.history_rounded,
            color: active ? AppConstants.goldColor : Colors.grey,
            size: 20,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(name,
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                        color: col.text),
                    overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: 8),
              _statusPill(col, plan.toUpperCase(),
                  plan == 'pro' ? Colors.deepPurple : AppConstants.goldColor),
            ]),
            const SizedBox(height: 2),
            if (detail.isNotEmpty)
              Text(detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
            const SizedBox(height: 2),
            Text(
              expires != null
                  ? (active
                      ? 'Expires ${DateFormat('d MMM y').format(expires.toLocal())}'
                      : 'Ended ${DateFormat('d MMM y').format(expires.toLocal())}')
                  : 'No expiry recorded',
              style: GoogleFonts.dmSans(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: active ? Colors.green : col.muted),
            ),
          ]),
        ),
        IconButton(
          icon: _busyKey == uid
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.more_vert_rounded, size: 20),
          color: col.subtext,
          onPressed: uid.isEmpty || _busyKey == uid
              ? null
              : () => _memberActions(m),
        ),
      ]),
    );
  }

  /// Bottom sheet with the per-member actions: extend (+1/+3/+6 months),
  /// switch plan (gold ⇄ pro), deactivate. All go through
  /// admin_set_membership (months 0 = deactivate).
  void _memberActions(Map<String, dynamic> m) {
    final uid = m['uid']?.toString() ?? '';
    final name = _memberName(m);
    final plan = (m['plan']?.toString().isNotEmpty == true)
        ? m['plan'].toString()
        : 'gold';
    final otherPlan = plan == 'pro' ? 'gold' : 'pro';

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
              child: Text(name,
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: AppColors.of(ctx).text)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Shabdika Gold membership actions',
                  style: GoogleFonts.dmSans(
                      fontSize: 12, color: AppColors.of(ctx).muted)),
            ),
            const Divider(height: 1),
            _memberActionTile(
              ctx,
              icon: Icons.add_rounded,
              title: 'Extend +1 month',
              subtitle: "admin_set_membership — plan 'gold'",
              onTap: () {
                Navigator.pop(ctx);
                _setMembership(uid, 'gold', 1);
              },
            ),
            _memberActionTile(
              ctx,
              icon: Icons.add_rounded,
              title: 'Extend +3 months',
              subtitle: "admin_set_membership — plan 'gold'",
              onTap: () {
                Navigator.pop(ctx);
                _setMembership(uid, 'gold', 3);
              },
            ),
            _memberActionTile(
              ctx,
              icon: Icons.add_rounded,
              title: 'Extend +6 months',
              subtitle: "admin_set_membership — plan 'gold'",
              onTap: () {
                Navigator.pop(ctx);
                _setMembership(uid, 'gold', 6);
              },
            ),
            _memberActionTile(
              ctx,
              icon: Icons.repeat_rounded,
              title: 'Switch plan to ${otherPlan.toUpperCase()}',
              subtitle: "admin_set_membership — plan '$otherPlan'",
              onTap: () {
                Navigator.pop(ctx);
                _setMembership(uid, otherPlan, 3);
              },
            ),
            _memberActionTile(
              ctx,
              icon: Icons.block_rounded,
              title: 'Deactivate membership',
              subtitle: 'admin_set_membership — months 0',
              titleColor: Colors.redAccent,
              onTap: () {
                Navigator.pop(ctx);
                _setMembership(uid, plan, 0);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _memberActionTile(BuildContext ctx,
      {required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
      Color? titleColor}) {
    return ListTile(
      leading: Icon(icon,
          color: titleColor ?? AppConstants.goldColor, size: 22),
      title: Text(title,
          style: GoogleFonts.dmSans(
              fontSize: 13.5,
              fontWeight: FontWeight.bold,
              color: titleColor ?? AppColors.of(ctx).text)),
      subtitle: Text(subtitle,
          style: GoogleFonts.dmSans(
              fontSize: 10.5, color: AppColors.of(ctx).muted)),
      onTap: onTap,
    );
  }

  /// Runs admin_set_membership for a member (extend / switch plan /
  /// deactivate with months 0), refreshes overview + members on success.
  Future<void> _setMembership(String uid, String plan, int months) async {
    setState(() => _busyKey = uid);
    try {
      await _sb.rpc('admin_set_membership', params: {
        'p_uid': uid,
        'p_plan': plan,
        'p_months': months,
      });
      _toast(months == 0
          ? 'Membership deactivated'
          : 'Membership updated — $plan, +$months month${months == 1 ? '' : 's'}');
      await _load();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  /// Grant Gold to any user: search by username / email / name, pick a
  /// result, choose the duration → admin_grant_gold(p_uid, p_months, p_note).
  Future<void> _grantGold() async {
    final qCtrl = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? error;
    Map<String, dynamic>? picked;
    int months = 3;
    final noteCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> search() async {
            final q = qCtrl.text.trim().replaceAll(',', ' ').trim();
            if (q.length < 2) {
              setD(() => error = 'Type at least 2 characters');
              return;
            }
            setD(() {
              searching = true;
              error = null;
            });
            try {
              final rows = await _sb
                  .from('users')
                  .select('uid,display_name,username,email,photo_url')
                  .or('username.ilike.%$q%,email.ilike.%$q%,display_name.ilike.%$q%')
                  .limit(10);
              setD(() {
                results =
                    (rows as List).map((r) => Map<String, dynamic>.from(r)).toList();
                searching = false;
                if (results.isEmpty) error = 'No users matched';
              });
            } catch (e) {
              setD(() {
                searching = false;
                error = 'Search failed: $e';
              });
            }
          }

          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text('Grant Shabdika Gold',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19, fontWeight: FontWeight.bold)),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(
                    controller: qCtrl,
                    decoration: InputDecoration(
                      labelText: 'Find user — username / email / name',
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.search_rounded),
                        onPressed: search,
                      ),
                    ),
                    onSubmitted: (_) => search(),
                  ),
                  const SizedBox(height: 8),
                  if (searching)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else if (error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(error!,
                          style: GoogleFonts.dmSans(
                              fontSize: 12, color: Colors.redAccent)),
                    )
                  else if (picked != null) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color:
                                AppConstants.goldColor.withValues(alpha: 0.4)),
                      ),
                      child: Row(children: [
                        const Icon(Icons.workspace_premium_rounded,
                            color: AppConstants.goldColor, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  picked!['display_name']?.toString() ??
                                      picked!['username']?.toString() ??
                                      picked!['email']?.toString() ??
                                      'User',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  '@${picked!['username'] ?? ''} · ${picked!['email'] ?? ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11, color: Colors.grey),
                                ),
                              ]),
                        ),
                        TextButton(
                          onPressed: () => setD(() => picked = null),
                          child: const Text('Change'),
                        ),
                      ]),
                    ),
                  ] else
                    ...results.map((r) => ListTile(
                          dense: true,
                          leading: const Icon(Icons.person_rounded, size: 20),
                          title: Text(
                              r['display_name']?.toString() ??
                                  r['username']?.toString() ??
                                  'User',
                              style: GoogleFonts.dmSans(
                                  fontSize: 13, fontWeight: FontWeight.bold)),
                          subtitle: Text(
                              '@${r['username'] ?? ''} · ${r['email'] ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 11, color: Colors.grey)),
                          onTap: () => setD(() => picked = r),
                        )),
                  if (picked != null) ...[
                    const SizedBox(height: 12),
                    Text('Duration',
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.of(ctx).muted)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: [1, 3, 6, 12]
                          .map((m) => ChoiceChip(
                                label: Text('$m mo'),
                                selected: months == m,
                                selectedColor:
                                    AppConstants.goldColor.withValues(alpha: 0.35),
                                onSelected: (_) => setD(() => months = m),
                              ))
                          .toList(),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Note (optional) — e.g. goodwill credit'),
                    ),
                  ],
                ]),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.black),
                onPressed: picked == null
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text('Grant $months month${months == 1 ? '' : 's'}'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true) return;
    final uid = picked?['uid']?.toString() ?? '';
    if (uid.isEmpty) return;

    setState(() => _busyKey = 'grant');
    try {
      await _sb.rpc('admin_grant_gold', params: {
        'p_uid': uid,
        'p_months': months,
        'p_note': noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
      });
      _toast('Gold granted — +$months month${months == 1 ? '' : 's'}');
      await _load();
    } catch (e) {
      _toast('Grant failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SETTINGS — gold_price_coins / gold_duration_months / gold_podcast_quota
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildSettingsTab(AppColors col) {
    String s(String key, String fallback) =>
        (_settings[key]?.isNotEmpty == true) ? _settings[key]! : fallback;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _settingCard(
          col,
          icon: Icons.currency_exchange_rounded,
          title: 'Gold price (coins)',
          subtitle:
              'Legacy single-plan price — new purchases use the plan cards.\nCurrent: ${s('gold_price_coins', '200')} coins',
          onTap: () => _editGoldSetting(
              'gold_price_coins', 'Gold price (coins)', 'e.g. 200'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.repeat_rounded,
          title: 'Gold duration (months)',
          subtitle:
              'Default membership length for legacy grants.\nCurrent: ${s('gold_duration_months', '3')} months',
          onTap: () => _editGoldSetting(
              'gold_duration_months', 'Gold duration (months)', 'e.g. 3'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.podcasts_rounded,
          title: 'Gold podcast quota',
          subtitle:
              'Podcast rooms a Gold member may host per month.\nCurrent: ${s('gold_podcast_quota', '4')} rooms',
          onTap: () => _editGoldSetting(
              'gold_podcast_quota', 'Gold podcast quota', 'e.g. 4'),
        ),
      ],
    );
  }

  Future<void> _editGoldSetting(String key, String title, String hint) async {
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
      _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHARED
  // ─────────────────────────────────────────────────────────────────────────

  Widget _settingCard(AppColors col,
      {required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap}) {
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
            color: AppConstants.goldColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: AppConstants.goldColor, size: 21),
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
        IconButton(
          icon: const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: onTap,
        ),
      ]),
    );
  }

  Widget _statusPill(AppColors col, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontSize: 10.5, fontWeight: FontWeight.bold, color: color)),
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

class _GoldAddButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _GoldAddButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 46,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppConstants.goldColor,
          foregroundColor: Colors.black,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: onTap,
        icon: const Icon(Icons.add_rounded, size: 20),
        label: Text(label,
            style:
                GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
      ),
    );
  }
}
