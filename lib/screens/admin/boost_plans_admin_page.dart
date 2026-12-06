// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/commerce_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/format_util.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Boost Plans & Campaigns
//
// Wired to the deployed boost backend:
//   • Plans tab    — boost_packages (views + likes + duration + coin price),
//                    managed through admin_upsert_boost_package /
//                    admin_delete_boost_package
//   • Campaigns tab — the boost_orders queue: users' paid boosts waiting for
//                    activation, approved via admin_set_boost_order
//                    ('active' → runs for the package's days; 'rejected').
// ═══════════════════════════════════════════════════════════════════════════

class BoostPlansAdminPage extends StatefulWidget {
  const BoostPlansAdminPage({super.key});

  @override
  State<BoostPlansAdminPage> createState() => _BoostPlansAdminPageState();
}

class _BoostPlansAdminPageState extends State<BoostPlansAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  List<BoostPlan>? _plans;
  List<Map<String, dynamic>>? _orders;
  bool _loading = true;
  String? _busyId;
  final _sb = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await Future.wait([
        _sb.from('boost_packages').select().order('sort', ascending: true),
        _sb.from('boost_orders').select().order('created_at', ascending: false).limit(100),
      ]);
      if (!mounted) return;
      setState(() {
        _plans = (rows[0] as List)
            .map((r) => BoostPlan.fromSupabase(Map<String, dynamic>.from(r)))
            .toList();
        _orders = (rows[1] as List)
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
        _loading = false;
      });
    } catch (e) {
      debugPrint('BoostPlansAdmin load: $e');
      if (mounted) setState(() => _loading = false);
    }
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
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Boost Plans & Campaigns',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Promotion packages and the paid-boost activation queue',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        ]),
      ),
      TabBar(
        controller: _tabs,
        labelColor: col.text,
        unselectedLabelColor: col.muted,
        indicatorColor: AppConstants.goldColor,
        labelStyle:
            GoogleFonts.dmSans(fontSize: 12.5, fontWeight: FontWeight.bold),
        tabs: const [Tab(text: 'Plans'), Tab(text: 'Campaigns')],
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : TabBarView(controller: _tabs, children: [
                _buildPlansTab(col),
                _buildOrdersTab(col),
              ]),
      ),
    ]);
  }

  // ── PLANS ─────────────────────────────────────────────────────────────────

  Widget _buildPlansTab(AppColors col) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _AddButton(label: 'Add Boost Plan', onTap: () => _editPlan()),
        const SizedBox(height: 12),
        if (_plans!.isEmpty)
          _empty(col, 'No boost plans yet — users cannot boost until one exists')
        else
          ..._plans!.map(_buildPlanRow),
      ],
    );
  }

  Widget _buildPlanRow(BoostPlan p) {
    final col = AppColors.of(context);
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
          decoration: BoxDecoration(
            color: const Color(0xFF6A0DAD).withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(Icons.rocket_launch_rounded,
              color: Color(0xFF6A0DAD), size: 21),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                '${FormatUtil.formatCount(p.viewsTarget)} views • ${FormatUtil.formatCount(p.likesTarget)} likes • ${p.durationDays} days',
                style: GoogleFonts.dmSans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 2),
            Text('${p.coinCost} coins',
                style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
          ]),
        ),
        _statusPill(col, p.isActive ? 'Active' : 'Hidden',
            p.isActive ? Colors.green : Colors.orange),
        IconButton(
          icon: _busyId == p.id
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: _busyId == p.id ? null : () => _editPlan(existing: p),
        ),
        IconButton(
          icon: const Icon(Icons.delete_rounded, size: 20),
          color: Colors.red.shade400,
          onPressed: () => _deletePlan(p),
        ),
      ]),
    );
  }

  Future<void> _editPlan({BoostPlan? existing}) async {
    final viewsCtrl =
        TextEditingController(text: existing != null ? '${existing.viewsTarget}' : '1000');
    final likesCtrl =
        TextEditingController(text: existing != null ? '${existing.likesTarget}' : '500');
    final daysCtrl =
        TextEditingController(text: existing != null ? '${existing.durationDays}' : '3');
    final costCtrl =
        TextEditingController(text: existing != null ? '${existing.coinCost}' : '100');
    final orderCtrl =
        TextEditingController(text: existing != null ? '${existing.sortOrder}' : '0');
    bool active = existing?.isActive ?? true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(existing == null ? 'Add Boost Plan' : 'Edit Boost Plan',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: viewsCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                      labelText: 'Estimated views',
                      helperText: 'Delivery goal shown to the user')),
              const SizedBox(height: 10),
              TextField(
                  controller: likesCtrl,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Estimated likes')),
              const SizedBox(height: 10),
              TextField(
                  controller: daysCtrl,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Duration (days)')),
              const SizedBox(height: 10),
              TextField(
                  controller: costCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Coin cost')),
              const SizedBox(height: 10),
              TextField(
                  controller: orderCtrl,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Sort order')),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Active', style: GoogleFonts.dmSans(fontSize: 14)),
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

    final views = int.tryParse(viewsCtrl.text.trim());
    final likes = int.tryParse(likesCtrl.text.trim());
    final days = int.tryParse(daysCtrl.text.trim());
    final cost = int.tryParse(costCtrl.text.trim());
    if (views == null ||
        views < 1 ||
        likes == null ||
        likes < 0 ||
        days == null ||
        days < 1 ||
        cost == null ||
        cost < 1) {
      _toast('Views, days and coin cost are required (min 1)', error: true);
      return;
    }
    setState(() => _busyId = existing?.id ?? 'new');
    try {
      await _sb.rpc('admin_upsert_boost_package', params: {
        'p_id': existing?.id,
        'p_coins': cost,
        'p_views': views,
        'p_likes': likes,
        'p_days': days,
        'p_is_active': active,
        'p_sort': int.tryParse(orderCtrl.text.trim()) ?? 0,
      });
      _toast(existing == null ? 'Plan added' : 'Plan updated');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _deletePlan(BoostPlan p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete this boost plan?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text('Running campaigns keep their schedule.',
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
    try {
      await _sb.rpc('admin_delete_boost_package', params: {'p_id': p.id});
      _toast('Plan deleted');
      _load();
    } catch (e) {
      _toast('Delete failed: $e', error: true);
    }
  }

  // ── CAMPAIGNS (boost_orders queue) ────────────────────────────────────────

  Widget _buildOrdersTab(AppColors col) {
    final pending =
        _orders?.where((o) => o['status'] == 'pending').toList() ?? [];
    final others =
        _orders?.where((o) => o['status'] != 'pending').toList() ?? [];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Pending activation',
            style: GoogleFonts.playfairDisplay(
                fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 4),
        Text('Paid boosts waiting for approval — activating runs the promotion for the plan\'s duration.',
            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        const SizedBox(height: 10),
        if (pending.isEmpty)
          _empty(col, 'No pending boost campaigns')
        else
          ...pending.map((o) => _buildOrderRow(col, o, pendingRow: true)),
        const SizedBox(height: 18),
        if (others.isNotEmpty) ...[
          Text('Recent campaigns',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 10),
          ...others.take(20).map((o) => _buildOrderRow(col, o)),
        ],
      ],
    );
  }

  Widget _buildOrderRow(AppColors col, Map<String, dynamic> o,
      {bool pendingRow = false}) {
    final status = o['status']?.toString() ?? '';
    final statusColor = switch (status) {
      'active' => Colors.green,
      'completed' => Colors.blueGrey,
      'rejected' => Colors.redAccent,
      'pending' => Colors.orange,
      _ => Colors.blueGrey,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: pendingRow ? Colors.orange.withOpacity(0.5) : col.border,
            width: pendingRow ? 1.3 : 1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '${o['target_type'] ?? 'post'} • ${FormatUtil.formatCount(o['views_goal'] as int? ?? 0)} views • ${o['coins'] ?? 0} coins',
                  style: GoogleFonts.dmSans(
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
              const SizedBox(height: 2),
              Text(
                  '${o['uid'] ?? ''} • ${TimeUtil.formatRelative(TimeUtil.parseSupabaseTs(o['created_at']))}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
              Text(
                  'target: ${o['target_id'] ?? ''} • delivered: ${o['views_delivered'] ?? 0}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 10, color: col.muted)),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(status.toUpperCase(),
                style: GoogleFonts.dmSans(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: statusColor)),
          ),
        ]),
        if (pendingRow)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: BorderSide(color: Colors.redAccent.withOpacity(0.5)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => _setOrderStatus(o['id'].toString(), 'rejected'),
                  icon: const Icon(Icons.close_rounded, size: 17),
                  label: const Text('Reject'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => _setOrderStatus(o['id'].toString(), 'active'),
                  icon: const Icon(Icons.check_rounded, size: 17),
                  label: const Text('Activate'),
                ),
              ),
            ]),
          ),
      ]),
    );
  }

  Future<void> _setOrderStatus(String orderId, String status) async {
    setState(() => _busyId = orderId);
    try {
      await _sb.rpc('admin_set_boost_order',
          params: {'p_order_id': orderId, 'p_status': status});
      _toast(status == 'active'
          ? 'Boost activated — it now runs for the plan duration'
          : 'Boost rejected');
      await _load();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  // ── SHARED ────────────────────────────────────────────────────────────────

  Widget _statusPill(AppColors col, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontSize: 10.5, fontWeight: FontWeight.bold, color: color)),
    );
  }

  Widget _empty(AppColors col, String msg) {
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

class _AddButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _AddButton({required this.label, required this.onTap});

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
