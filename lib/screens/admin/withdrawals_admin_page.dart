// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/commerce_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Withdrawals & Earnings
//
// Wired to the deployed payouts backend:
//   • withdrawals table + admin_process_withdrawal(p_id, 'paid'|'rejected')
//     — approving marks the payout settled; rejecting refunds the held
//     amount back to the creator automatically (server-side).
//   • admin_finance_overview() — platform revenue roll-up.
// ═══════════════════════════════════════════════════════════════════════════

class WithdrawalsAdminPage extends StatefulWidget {
  const WithdrawalsAdminPage({super.key});

  @override
  State<WithdrawalsAdminPage> createState() => _WithdrawalsAdminPageState();
}

class _WithdrawalsAdminPageState extends State<WithdrawalsAdminPage> {
  List<WithdrawalRequest>? _requests;
  String _filter = 'pending';
  Map<String, dynamic>? _overview;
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
      final rows = await Future.wait<dynamic>([
        _sb
            .from('withdrawals')
            .select()
            .order('created_at', ascending: false)
            .limit(200),
        _sb.rpc('admin_finance_overview'),
      ]);
      if (!mounted) return;
      setState(() {
        _requests = (rows[0] as List)
            .map((r) =>
                WithdrawalRequest.fromSupabase(Map<String, dynamic>.from(r)))
            .toList();
        _overview = rows[1] is Map ? Map<String, dynamic>.from(rows[1] as Map) : null;
        _loading = false;
      });
    } catch (e) {
      debugPrint('WithdrawalsAdmin load: $e');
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

  Future<void> _process(WithdrawalRequest r, String action) async {
    String? note;
    if (action == 'rejected') {
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('Reject withdrawal?',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.bold)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                'The held \$${r.amountUsd.toStringAsFixed(2)} will be refunded to the creator automatically.',
                style: GoogleFonts.dmSans(fontSize: 13)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                  labelText: 'Reason (optional, sent to creator)'),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style:
                    TextButton.styleFrom(foregroundColor: Colors.redAccent),
                child: const Text('Reject')),
          ],
        ),
      );
      if (ok != true) return;
      note = ctrl.text.trim().isEmpty ? null : ctrl.text.trim();
    } else {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('Mark \$${r.amountUsd.toStringAsFixed(2)} as paid?',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.bold)),
          content: Text(
              'After paying outside the app (${r.method}, ${r.currency} ${r.localAmount.toStringAsFixed(0)}), mark this request as paid. The held amount settles permanently.',
              style: GoogleFonts.dmSans(fontSize: 13)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Mark as Paid')),
          ],
        ),
      );
      if (ok != true) return;
    }

    setState(() => _busyId = r.id);
    try {
      await _sb.rpc('admin_process_withdrawal', params: {
        'p_id': r.id,
        'p_action': action,
        'p_note': note,
      });
      _toast(action == 'rejected'
          ? 'Rejected — balance refunded to the creator'
          : 'Marked as paid — creator notified');
      await _load();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final filtered =
        _requests?.where((r) => _filter == 'all' || r.status == _filter).toList();
    final gifts = _overview?['gifts'] is Map
        ? Map<String, dynamic>.from(_overview!['gifts'] as Map)
        : null;
    final commission = gifts?['commission_total'];
    final recipientTotal = gifts?['recipient_total'];
    final giftCount = gifts?['count'];

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Withdrawals & Earnings',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Approve or reject creator payout requests',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          if (gifts != null) ...[
            const SizedBox(height: 10),
            Row(children: [
              _revenueChip(col, 'Gifts sent', '$giftCount'),
              const SizedBox(width: 8),
              _revenueChip(col, 'Creator earnings',
                  '\$${_fmtUsd(recipientTotal)}'),
              const SizedBox(width: 8),
              _revenueChip(
                  col, 'Admin commission', '\$${_fmtUsd(commission)}'),
            ]),
          ],
        ]),
      ),
      // Filter chips
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Wrap(spacing: 8, children: [
          for (final f in const ['pending', 'paid', 'rejected', 'all'])
            GestureDetector(
              onTap: () => setState(() => _filter = f),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: _filter == f
                      ? AppConstants.goldColor.withOpacity(0.15)
                      : col.surface,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                      color: _filter == f ? AppConstants.goldColor : col.border),
                ),
                child: Text(_capitalize(f),
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight:
                            _filter == f ? FontWeight.bold : FontWeight.w500,
                        color: _filter == f ? col.text : col.muted)),
              ),
            ),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : filtered == null || filtered.isEmpty
                ? Center(
                    child: Text(
                        'No ${_filter == 'all' ? '' : '$_filter '}requests',
                        style: GoogleFonts.dmSans(color: col.muted)))
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) =>
                        _buildRequestRow(col, filtered[i]),
                  ),
      ),
    ]);
  }

  Widget _revenueChip(AppColors col, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: GoogleFonts.dmSans(fontSize: 9.5, color: col.muted)),
        Text(value,
            style: GoogleFonts.dmSans(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: AppConstants.goldColor)),
      ]),
    );
  }

  Widget _buildRequestRow(AppColors col, WithdrawalRequest r) {
    final statusColor = switch (r.status) {
      'pending' => Colors.orange,
      'paid' => Colors.green,
      'rejected' => Colors.redAccent,
      _ => Colors.blueGrey,
    };
    final isPending = r.status == 'pending';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: isPending ? statusColor.withOpacity(0.5) : col.border,
            width: isPending ? 1.3 : 1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '${r.userUid} — \$${r.amountUsd.toStringAsFixed(2)}',
                  style: GoogleFonts.dmSans(
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
              const SizedBox(height: 2),
              Text(
                  '${r.method.toUpperCase()} • ${r.currency} ${r.localAmount.toStringAsFixed(0)} • ${TimeUtil.formatRelative(r.createdAt)}',
                  style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(r.status.toUpperCase(),
                style: GoogleFonts.dmSans(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: statusColor)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(r.accountDetails,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(fontSize: 11, color: col.subtext)),
        if (r.adminNote != null && r.adminNote!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Note: ${r.adminNote}',
                style: GoogleFonts.dmSans(
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                    color: col.muted)),
          ),
        if (isPending)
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
                  onPressed: _busyId == r.id
                      ? null
                      : () => _process(r, 'rejected'),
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
                  onPressed: _busyId == r.id
                      ? null
                      : () => _process(r, 'paid'),
                  icon: const Icon(Icons.check_rounded, size: 17),
                  label: const Text('Mark as Paid'),
                ),
              ),
            ]),
          ),
      ]),
    );
  }

  String _fmtUsd(dynamic v) {
    final d = v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return d.toStringAsFixed(2);
  }

  String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
}
