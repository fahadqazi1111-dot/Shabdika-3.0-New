// ignore_for_file: use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Coin Store Management → "Users" tab (rev 27)
//
// Admin-side user search + full coin-economy detail for one user:
//   • Search by uid / username / display name / email — EXACT matches rank
//     first (server-side ranking inside admin_search_store_users), so the
//     suggestions show the exact user with no mistakes.
//   • Result rows show: wallet balance, lifetime purchased, total spent,
//     purchases count and last credit time.
//   • Detail sheet: user info, wallet, stats, last 60 ledger entries
//     (credits green / spends red) and last 30 purchase attempts with
//     Google order IDs + status.
//
// Server side (applied to Supabase 2027-01-01, see migration
// 20270101000001_coin_store_users_admin.sql):
//   admin_search_store_users(p_query, p_limit)  → List<Map>
//   admin_user_store_detail(p_uid)              → Map
// Both RPCs are admin-only and NEVER credit coins.
//
// WIRING (coin_store_admin_page.dart — 4 small edits):
//   1. import 'coin_store_users_admin.dart';
//   2. TabController(length: 4)  →  TabController(length: 5)
//   3. tabs:    add  const Tab(text: 'Users'),  after the 'Purchases' tab
//   4. views:   add  CoinStoreUsersTab(col: col),  after _buildPurchasesTab(col)
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';

class CoinStoreUsersTab extends StatefulWidget {
  const CoinStoreUsersTab({super.key, required this.col});
  final AppColors col;

  @override
  State<CoinStoreUsersTab> createState() => _CoinStoreUsersTabState();
}

class _CoinStoreUsersTabState extends State<CoinStoreUsersTab> {
  final _searchCtrl = TextEditingController();
  List<Map<String, dynamic>>? _results;
  bool _loading = false;
  String? _error;
  String _lastQuery = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String v) {
    final q = v.trim();
    if (q == _lastQuery) return;
    _lastQuery = q;
    if (q.length < 2) {
      setState(() {
        _results = null;
        _error = null;
        _loading = false;
      });
      return;
    }
    _search(q);
  }

  Future<void> _search(String q) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await Supabase.instance.client.rpc(
        'admin_search_store_users',
        params: {'p_query': q, 'p_limit': 25},
      );
      if (!mounted) return;
      setState(() {
        _results = (res as List?)?.cast<Map<String, dynamic>>() ?? [];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = widget.col;
    return RefreshIndicator(
      onRefresh: () async {
        final q = _searchCtrl.text.trim();
        if (q.length >= 2) await _search(q);
      },
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Users — coin economy overview',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 16, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 10),
          TextField(
            controller: _searchCtrl,
            onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            onSubmitted: (v) {
              final q = v.trim();
              if (q.length >= 2) _search(q);
            },
            decoration: InputDecoration(
              hintText:
                  'Search by user ID, @username, name or email (min 2 chars)',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _searchCtrl.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        _lastQuery = '';
                        setState(() => _results = null);
                      },
                    ),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12)),
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          if (_loading) const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          if (!_loading && _error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text(_error!,
                  style: TextStyle(color: Colors.redAccent, fontSize: 13)),
            ),
          if (!_loading && _error == null && _results != null)
            if (_results!.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text('No user matches "$_lastQuery"',
                      style: TextStyle(color: col.subtext, fontSize: 13)),
                ),
              )
            else
              ..._results!.map((u) => _userCard(col, u)),
          if (!_loading && _results == null && _error == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                    'Type at least 2 characters to search a user — by user ID, '
                    '@username, name or email.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: col.muted, fontSize: 13)),
              ),
            ),
        ],
      ),
    );
  }

  // ── Result card ────────────────────────────────────────────────────────────

  Widget _userCard(AppColors col, Map<String, dynamic> u) {
    final coins = (u['coins'] as num?)?.toInt() ?? 0;
    final spent = (u['spent_total'] as num?)?.toInt() ?? 0;
    final purchased = (u['lifetime_purchased'] as num?)?.toInt() ?? 0;
    final lastCredit = u['last_credit_at']?.toString();
    return Card(
      color: col.card,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: col.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openDetail(u['uid']?.toString() ?? ''),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(
                    (u['display_name']?.toString().isNotEmpty ?? false)
                        ? u['display_name'].toString()
                        : (u['username']?.toString() ?? u['uid'].toString()),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: col.text,
                        fontWeight: FontWeight.w600,
                        fontSize: 14),
                  ),
                ),
                if (u['is_gold'] == true)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(Icons.workspace_premium_rounded,
                        size: 16, color: col.gold),
                  ),
                if (u['is_verified'] == true)
                  const Icon(Icons.verified_rounded, size: 15, color: Colors.lightBlue),
              ]),
              const SizedBox(height: 2),
              Text(
                '${u['username']?.toString() ?? ''}  •  ${_shortUid(u['uid']?.toString() ?? '')}'
                '${(u['email']?.toString().isNotEmpty ?? false) ? '  •  ${u['email']}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: col.subtext, fontSize: 11.5),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 6, children: [
                _chip(col, Icons.account_balance_wallet_rounded,
                    '$coins coins'),
                _chip(col, Icons.shopping_bag_rounded, 'bought $purchased'),
                _chip(col, Icons.local_fire_department_rounded,
                    'spent $spent'),
                _chip(col, Icons.receipt_long_rounded,
                    '${(u['purchases_count'] as num?)?.toInt() ?? 0} purchases'),
              ]),
              if (lastCredit != null && lastCredit.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                      'Last coins credited: ${_fmtDate(lastCredit)}',
                      style: TextStyle(color: col.muted, fontSize: 11)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(AppColors col, IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: col.muted.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: col.subtext),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(color: col.subtext, fontSize: 11)),
      ]),
    );
  }

  // ── Detail sheet ───────────────────────────────────────────────────────────

  Future<void> _openDetail(String uid) async {
    if (uid.isEmpty) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Loading user detail…'),
          duration: Duration(seconds: 1)),
    );
    try {
      final res = await Supabase.instance.client
          .rpc('admin_user_store_detail', params: {'p_uid': uid});
      if (!mounted) return;
      final data = (res as Map?)?.cast<String, dynamic>();
      if (data == null) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('User not found.')),
        );
        return;
      }
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
        builder: (_) => _UserDetailSheet(col: widget.col, data: data),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load detail: $e'),
            backgroundColor: Colors.redAccent),
      );
    }
  }

  // ── Small helpers ──────────────────────────────────────────────────────────

  String _shortUid(String uid) => uid.length <= 8 ? uid : uid.substring(0, 8);

  String _fmtDate(String iso) {
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso;
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Detail bottom sheet
// ═══════════════════════════════════════════════════════════════════════════

class _UserDetailSheet extends StatelessWidget {
  const _UserDetailSheet({required this.col, required this.data});
  final AppColors col;
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final user = (data['user'] as Map?)?.cast<String, dynamic>() ?? {};
    final wallet = (data['wallet'] as Map?)?.cast<String, dynamic>() ?? {};
    final stats = (data['stats'] as Map?)?.cast<String, dynamic>() ?? {};
    final ledger = (data['ledger'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final purchases =
        (data['purchases'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final spendBreakdown =
        (data['spend_breakdown'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    String fmt(String? iso) {
      if (iso == null || iso.isEmpty) return '—';
      final dt = DateTime.tryParse(iso);
      if (dt == null) return iso;
      final local = dt.toLocal();
      String two(int n) => n.toString().padLeft(2, '0');
      return '${local.year}-${two(local.month)}-${two(local.day)} '
          '${two(local.hour)}:${two(local.minute)}';
    }

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.9,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, scrollCtrl) => Container(
        color: col.card,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Column(children: [
          Container(
            width: 42,
            height: 4,
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
                color: col.border,
                borderRadius: BorderRadius.circular(4)),
          ),
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              children: [
                // ── Header ──
                Text(
                  (user['display_name']?.toString().isNotEmpty ?? false)
                      ? user['display_name'].toString()
                      : (user['username']?.toString() ?? ''),
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: col.text),
                ),
                const SizedBox(height: 4),
                Text(
                  '${user['username']?.toString() ?? ''}\n'
                  'uid: ${user['uid']?.toString() ?? ''}\n'
                  'email: ${user['email']?.toString() ?? '—'}\n'
                  'phone: ${user['phone']?.toString() ?? '—'}'
                  '${(user['country']?.toString().isNotEmpty ?? false) ? '\ncountry: ${user['country']}' : ''}\n'
                  'joined: ${fmt(user['created_at']?.toString())}',
                  style: TextStyle(color: col.subtext, fontSize: 12, height: 1.5),
                ),
                const Divider(height: 24),

                // ── Active balance ──
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 6),
                  decoration: BoxDecoration(
                    color: col.gold.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: col.gold.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('ACTIVE BALANCE',
                            style: TextStyle(
                                color: col.muted,
                                fontSize: 10,
                                letterSpacing: 1)),
                        const SizedBox(height: 4),
                        Text(
                            '${(wallet['coins'] as num?)?.toInt() ?? 0} coins',
                            style: GoogleFonts.playfairDisplay(
                                fontSize: 26,
                                fontWeight: FontWeight.bold,
                                color: col.text)),
                        if (((wallet['demo_coins'] as num?)?.toInt() ?? 0) > 0)
                          Text(
                              'Demo coins: ${(wallet['demo_coins'] as num?)?.toInt() ?? 0}',
                              style: TextStyle(
                                  color: col.subtext, fontSize: 11)),
                      ]),
                ),
                const Divider(height: 24),

                // ── Wallet ──
                _sectionTitle('Wallet'),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  _stat(col, 'Balance',
                      '${(wallet['coins'] as num?)?.toInt() ?? 0} coins'),
                  _stat(col, 'Demo coins',
                      '${(wallet['demo_coins'] as num?)?.toInt() ?? 0}'),
                  _stat(col, 'Lifetime bought',
                      '${(wallet['lifetime_purchased'] as num?)?.toInt() ?? 0}'),
                  _stat(col, 'Lifetime earned',
                      '${(wallet['lifetime_earned'] as num?)?.toInt() ?? 0}'),
                  _stat(col, 'Received as gifts',
                      '${(wallet['received_coins'] as num?)?.toInt() ?? 0}'),
                ]),
                const SizedBox(height: 8),
                Text('Wallet updated: ${fmt(wallet['updated_at']?.toString())}',
                    style: TextStyle(color: col.muted, fontSize: 11)),
                const Divider(height: 24),

                // ── Stats ──
                _sectionTitle('Coin activity'),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  _stat(col, 'Total spent',
                      '${(stats['spent_total'] as num?)?.toInt() ?? 0} coins'),
                  _stat(col, 'Total credited',
                      '${(stats['credits_total'] as num?)?.toInt() ?? 0} coins'),
                  _stat(col, 'Purchase attempts',
                      '${(stats['purchases_count'] as num?)?.toInt() ?? 0}'),
                  _stat(col, 'Verified (real) payments',
                      '${(stats['paid_purchases_count'] as num?)?.toInt() ?? 0}'),
                ]),
                const Divider(height: 24),

                // ── Spending breakdown ──
                _sectionTitle(
                    'Spending breakdown — total ${(stats['spent_total'] as num?)?.toInt() ?? 0} coins'),
                if (spendBreakdown.isEmpty)
                  Text('No spending yet.',
                      style: TextStyle(color: col.muted, fontSize: 12))
                else
                  ...spendBreakdown.map((b) {
                    final total = (b['total'] as num?)?.toInt() ?? 0;
                    final lastAt = b['last_at']?.toString();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: col.muted.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(children: [
                          const Icon(Icons.south_west_rounded,
                              size: 14, color: Colors.redAccent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${_kindLabel(b['kind']?.toString() ?? '')}'
                              '  •  ${(b['count'] as num?)?.toInt() ?? 0} transactions'
                              '${lastAt != null && lastAt.isNotEmpty ? '  •  last: ${fmt(lastAt)}' : ''}',
                              style: TextStyle(
                                  color: col.subtext, fontSize: 11.5),
                            ),
                          ),
                          Text('-$total',
                              style: const TextStyle(
                                  color: Colors.redAccent,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12.5)),
                        ]),
                      ),
                    );
                  }),
                const Divider(height: 24),

                // ── Purchases ──
                _sectionTitle('Purchases (${purchases.length})'),
                if (purchases.isEmpty)
                  Text('No purchase attempts.',
                      style: TextStyle(color: col.muted, fontSize: 12))
                else
                  ...purchases.map((p) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: col.muted.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Expanded(
                                  child: Text(
                                      '${p['product_id'] ?? '—'}  •  ${p['coins'] ?? 0} coins',
                                      style: TextStyle(
                                          color: col.text,
                                          fontWeight: FontWeight.w600,
                                          fontSize: 12.5)),
                                ),
                                _statusPill(p['status']?.toString() ?? ''),
                              ]),
                              const SizedBox(height: 4),
                              Text(
                                'Placed: ${fmt(p['created_at']?.toString())}\n'
                                'Verified: ${fmt(p['verified_at']?.toString())}   '
                                'Credited: ${fmt(p['credited_at']?.toString())}\n'
                                'Google order: ${p['order_id']?.toString() ?? '—'}\n'
                                'Approved by: ${p['approved_by']?.toString() ?? '—'}'
                                '${(p['credit_error']?.toString().isNotEmpty ?? false) ? '\nNote: ${p['credit_error']}' : ''}',
                                style: TextStyle(
                                    color: col.subtext,
                                    fontSize: 11,
                                    height: 1.4),
                              ),
                            ],
                          ),
                        ),
                      )),
                const Divider(height: 24),

                // ── Ledger ──
                _sectionTitle('Coin history — last ${ledger.length} entries'),
                if (ledger.isEmpty)
                  Text('No coin transactions.',
                      style: TextStyle(color: col.muted, fontSize: 12))
                else
                  ...ledger.map((l) {
                    final delta = (l['delta'] as num?)?.toInt() ?? 0;
                    final credit = delta > 0;
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(children: [
                        Icon(
                          credit
                              ? Icons.add_circle_rounded
                              : Icons.remove_circle_rounded,
                          size: 14,
                          color: credit ? Colors.green : Colors.redAccent,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${credit ? '+' : ''}$delta',
                          style: TextStyle(
                              color: credit ? Colors.green : Colors.redAccent,
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${l['kind'] ?? ''}'
                            '${(l['note']?.toString().isNotEmpty ?? false) ? ' — ${l['note']}' : ''}'
                            '  •  ${fmt(l['created_at']?.toString())}'
                            '${l['is_demo'] == true ? '  •  demo' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: col.subtext, fontSize: 11),
                          ),
                        ),
                      ]),
                    );
                  }),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(t,
            style: GoogleFonts.playfairDisplay(
                fontSize: 14, fontWeight: FontWeight.w700, color: col.text)),
      );

  Widget _stat(AppColors col, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: col.muted.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(color: col.muted, fontSize: 10)),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(
                  color: col.text,
                  fontWeight: FontWeight.w600,
                  fontSize: 12.5)),
        ],
      ),
    );
  }

  String _kindLabel(String k) {
    switch (k) {
      case 'gift_sent':
        return 'Gifts (live)';
      case 'gift_received':
        return 'Gifts received';
      case 'blue_tick':
        return 'Blue Tick';
      case 'boost':
        return 'Boosts';
      case 'boost_ads':
        return 'Boost ads';
      case 'shop_purchase':
        return 'Shop';
      case 'room_entry':
      case 'live_entry':
        return 'Live room entry';
      case 'purchase':
        return 'Store purchase';
      case 'admin_credit':
        return 'Admin credit';
      case 'recharge':
        return 'Recharge';
      default:
        return k.isEmpty ? 'Other' : k;
    }
  }

  Widget _statusPill(String status) {
    final Color c;
    switch (status) {
      case 'verified':
      case 'approved':
        c = Colors.green;
        break;
      case 'pending':
        c = Colors.orange;
        break;
      case 'verifying':
        c = Colors.blueAccent;
        break;
      case 'paid_not_credited':
        c = Colors.deepOrange;
        break;
      case 'rejected':
      case 'failed':
        c = Colors.redAccent;
        break;
      default:
        c = Colors.grey;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(status,
          style: TextStyle(color: c, fontSize: 10.5,
              fontWeight: FontWeight.w600)),
    );
  }
}
