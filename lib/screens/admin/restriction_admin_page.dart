// ignore_for_file: use_build_context_synchronously

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Restriction Management
//
// Mirrors WithdrawalsAdminPage / GoldAdminPage conventions. Wired to the
// deployed restriction RPCs:
//   • Restricted tab — admin_active_restrictions() list (user_uid, username,
//     display_name, email, photo_url, reason, expires_at, indefinite) with a
//     live countdown; per-user actions admin_unrestrict_user(p_uid) and
//     admin_extend_restriction(p_uid, p_hours).
//   • Restrict flow  — user search (users ilike username / display_name /
//     email, same as the Gold grant dialog) + reason + duration choice chips
//     (24 hours / 7 days / custom hours) → admin_restrict_user(p_uid, p_hours,
//     p_reason).
//   • History tab    — admin_restriction_history(p_query, p_limit) listing
//     reason, restricted_by ('system' = automatic), start / expiration /
//     lifted dates and the still_active flag, with a search box.
// ═══════════════════════════════════════════════════════════════════════════

class RestrictionAdminPage extends StatefulWidget {
  const RestrictionAdminPage({super.key});

  @override
  State<RestrictionAdminPage> createState() => _RestrictionAdminPageState();
}

class _RestrictionAdminPageState extends State<RestrictionAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);

  final _sb = Supabase.instance.client;

  List<Map<String, dynamic>>? _active;
  List<Map<String, dynamic>>? _history;
  bool _loading = true;
  String? _busyUid;
  Timer? _ticker; // re-renders the live countdowns once a minute

  // History search (debounced)
  final TextEditingController _historySearchCtrl = TextEditingController();
  Timer? _historyDebounce;
  String _historyQuery = '';

  @override
  void initState() {
    super.initState();
    _load();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {}); // refresh countdowns
    });
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _historyDebounce?.cancel();
    _historySearchCtrl.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _loadActive() async {
    try {
      final res = await _sb.rpc('admin_active_restrictions');
      if (res is List) {
        return res
            .whereType<Map>()
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
      }
      return [];
    } catch (e) {
      debugPrint('RestrictionAdmin active: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> _loadHistory([String? query]) async {
    try {
      final res = await _sb.rpc('admin_restriction_history', params: {
        'p_query': (query == null || query.isEmpty) ? null : query,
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
      debugPrint('RestrictionAdmin history: $e');
      return [];
    }
  }

  Future<void> _load() async {
    final active = await _loadActive();
    final history = await _loadHistory();
    if (!mounted) return;
    setState(() {
      _active = active;
      _history = history;
      _loading = false;
    });
  }

  Future<void> _reloadActive() async {
    final active = await _loadActive();
    if (!mounted) return;
    setState(() => _active = active);
  }

  Future<void> _reloadHistory() async {
    final history = await _loadHistory(_historyQuery);
    if (!mounted) return;
    setState(() => _history = history);
  }

  void _onHistorySearchChanged(String value) {
    _historyDebounce?.cancel();
    _historyDebounce = Timer(const Duration(milliseconds: 400), () {
      _historyQuery = value.trim();
      if (mounted) _reloadHistory();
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
  // STATS — active count (live list) + expired count (history roll-up)
  // ─────────────────────────────────────────────────────────────────────────

  int get _activeCount => _active?.length ?? 0;

  int get _expiredCount {
    final history = _history;
    if (history == null) return 0;
    final now = DateTime.now();
    return history.where((h) {
      final stillActive = h['still_active'] == true;
      if (stillActive) return false;
      final lifted = DateTime.tryParse(h['lifted_at']?.toString() ?? '');
      if (lifted != null) return false; // manually lifted — not "expired"
      final expires =
          DateTime.tryParse(h['expires_at']?.toString() ?? '') ?? now;
      return expires.isBefore(now);
    }).length;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ACTIONS
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _unrestrict(String uid, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Lift restriction?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text(
            '$name will be able to post, upload Bytes, like, share and gift again immediately.',
            style: GoogleFonts.dmSans(fontSize: 13)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green,
                foregroundColor: Colors.white,
                elevation: 0),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Unrestrict'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _busyUid = uid);
    try {
      await _sb.rpc('admin_unrestrict_user', params: {'p_uid': uid});
      _toast('Restriction lifted — $name restored');
      await _load();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyUid = null);
    }
  }

  Future<void> _extend(String uid, int hours, String name) async {
    setState(() => _busyUid = uid);
    try {
      await _sb.rpc('admin_extend_restriction',
          params: {'p_uid': uid, 'p_hours': hours});
      _toast('Restriction extended by ${hours >= 24 ? '${hours ~/ 24} day${hours >= 48 ? 's' : ''}' : '$hours hour${hours == 1 ? '' : 's'}'}');
      await _reloadActive();
    } catch (e) {
      _toast('Extend failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyUid = null);
    }
  }

  /// Restrict a user: search (username / name / email), reason, duration
  /// choice chips 24 hours / 7 days / custom hours → admin_restrict_user.
  Future<void> _restrictUser() async {
    final qCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final customHoursCtrl = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? error;
    Map<String, dynamic>? picked;
    int hours = 24; // 24 | 168 | 0 (= custom)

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
                results = (rows as List)
                    .map((r) => Map<String, dynamic>.from(r))
                    .toList();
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
            title: Text('Restrict User',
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
                        color: Colors.redAccent.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: Colors.redAccent.withValues(alpha: 0.4)),
                      ),
                      child: Row(children: [
                        const Icon(Icons.block_rounded,
                            color: Colors.redAccent, size: 20),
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
                    TextField(
                      controller: reasonCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                          labelText:
                              'Reason — e.g. spam, harassment (optional)'),
                    ),
                    const SizedBox(height: 12),
                    Text('Duration',
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.of(ctx).muted)),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      ChoiceChip(
                        label: const Text('24 hours'),
                        selected: hours == 24,
                        selectedColor:
                            Colors.redAccent.withValues(alpha: 0.25),
                        onSelected: (_) => setD(() => hours = 24),
                      ),
                      ChoiceChip(
                        label: const Text('7 days'),
                        selected: hours == 168,
                        selectedColor:
                            Colors.redAccent.withValues(alpha: 0.25),
                        onSelected: (_) => setD(() => hours = 168),
                      ),
                      ChoiceChip(
                        label: const Text('Custom'),
                        selected: hours == 0,
                        selectedColor:
                            Colors.redAccent.withValues(alpha: 0.25),
                        onSelected: (_) => setD(() => hours = 0),
                      ),
                    ]),
                    if (hours == 0) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: customHoursCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                            labelText: 'Custom hours (1 – 8760)'),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      'The user cannot post, upload Bytes, like, share or repost during this period. Comments stay available.',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: AppColors.of(ctx).muted),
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
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white),
                onPressed: picked == null
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text(hours == 0
                    ? 'Restrict (custom)'
                    : 'Restrict ${hours == 24 ? '24h' : '7 days'}'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true) return;

    final uid = picked?['uid']?.toString() ?? '';
    if (uid.isEmpty) return;
    final finalHours =
        hours == 0 ? int.tryParse(customHoursCtrl.text.trim()) ?? 0 : hours;
    if (finalHours < 1 || finalHours > 8760) {
      _toast('Duration must be between 1 hour and 1 year', error: true);
      return;
    }
    final reason = reasonCtrl.text.trim().isEmpty
        ? 'Community guidelines violation'
        : reasonCtrl.text.trim();

    setState(() => _busyUid = 'restrict');
    try {
      await _sb.rpc('admin_restrict_user', params: {
        'p_uid': uid,
        'p_hours': finalHours,
        'p_reason': reason,
      });
      _toast(
          'User restricted for ${finalHours % 24 == 0 ? '${finalHours ~/ 24} day${finalHours == 24 ? '' : 's'}' : '$finalHours hour${finalHours == 1 ? '' : 's'}'}');
      await _load();
    } catch (e) {
      _toast('Restrict failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyUid = null);
    }
  }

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
          Text('Restriction Management',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Restrict accounts • lift or extend • automatic + manual history',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          if (!_loading) ...[
            const SizedBox(height: 10),
            Row(children: [
              _statChip(col, 'Active restrictions', '$_activeCount',
                  Colors.redAccent),
              const SizedBox(width: 8),
              _statChip(col, 'Expired (auto-lifted)', '$_expiredCount',
                  Colors.blueGrey),
            ]),
          ],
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
        tabs: const [Tab(text: 'Currently Restricted'), Tab(text: 'History')],
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : TabBarView(
                controller: _tabs,
                children: [
                  _buildActiveTab(col),
                  _buildHistoryTab(col),
                ],
              ),
      ),
    ]);
  }

  Widget _statChip(AppColors col, String label, String value, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: col.border),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(value,
            style: GoogleFonts.dmSans(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: accent)),
        const SizedBox(width: 8),
        Text(label, style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 1 — currently restricted (admin_active_restrictions)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildActiveTab(AppColors col) {
    final active = _active ?? const <Map<String, dynamic>>[];
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Row(children: [
          Expanded(
            child: Text(
                '${active.length} account${active.length == 1 ? '' : 's'} currently restricted',
                style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted)),
          ),
          SizedBox(
            height: 42,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _busyUid == 'restrict' ? null : _restrictUser,
              icon: _busyUid == 'restrict'
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.block_rounded, size: 17),
              label: Text('Restrict User',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold, fontSize: 12.5)),
            ),
          ),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          color: AppConstants.goldColor,
          onRefresh: _reloadActive,
          child: active.isEmpty
              ? ListView(children: [
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: _emptyBox(
                        col, 'No accounts are restricted right now'),
                  ),
                ])
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: active.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) =>
                      _buildActiveRow(col, active[i]),
                ),
        ),
      ),
    ]);
  }

  Widget _buildActiveRow(AppColors col, Map<String, dynamic> r) {
    final uid = r['user_uid']?.toString() ?? '';
    final name = (r['display_name']?.toString().isNotEmpty == true)
        ? r['display_name'].toString()
        : (r['username']?.toString().isNotEmpty == true)
            ? r['username'].toString()
            : uid;
    final username = r['username']?.toString() ?? '';
    final email = r['email']?.toString() ?? '';
    final photo = r['photo_url']?.toString() ?? '';
    final reason = r['reason']?.toString() ?? '';
    final indefinite = r['indefinite'] == true ||
        (r['indefinite'] == null && r['expires_at'] == null);
    final expires = DateTime.tryParse(r['expires_at']?.toString() ?? '');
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
            color: Colors.redAccent.withValues(alpha: 0.4), width: 1.2),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: Colors.redAccent.withValues(alpha: 0.1),
            backgroundImage:
                photo.isNotEmpty ? NetworkImage(photo) : null,
            child: photo.isEmpty
                ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.redAccent))
                : null,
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
                ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            _pill(indefinite ? 'INDEFINITE' : 'ACTIVE', Colors.redAccent),
            const SizedBox(height: 4),
            Text(
              indefinite
                  ? 'No expiry set'
                  : _countdown(expires!),
              style: GoogleFonts.dmSans(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.redAccent),
            ),
          ]),
        ]),
        if (reason.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(reason,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: col.subtext, height: 1.4)),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.green,
                  side: BorderSide(color: Colors.green.withValues(alpha: 0.5)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _busyUid == uid || uid.isEmpty
                    ? null
                    : () => _unrestrict(uid, name),
                icon: _busyUid == uid
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.lock_open_rounded, size: 16),
                label: const Text('Unrestrict'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  side: BorderSide(
                      color: Colors.redAccent.withValues(alpha: 0.5)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _busyUid == uid || uid.isEmpty || indefinite
                    ? null
                    : () => _extend(uid, 24, name),
                icon: const Icon(Icons.schedule_rounded, size: 16),
                label: const Text('+24h'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  side: BorderSide(
                      color: Colors.redAccent.withValues(alpha: 0.5)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _busyUid == uid || uid.isEmpty || indefinite
                    ? null
                    : () => _extend(uid, 24 * 7, name),
                icon: const Icon(Icons.date_range_rounded, size: 16),
                label: const Text('+7 days'),
              ),
            ),
          ]),
        ),
      ]),
    );
  }

  String _countdown(DateTime expires) {
    final remaining = expires.difference(DateTime.now());
    if (remaining.isNegative) return 'Lifting…';
    final d = remaining.inDays;
    final h = remaining.inHours % 24;
    final m = remaining.inMinutes % 60;
    if (d > 0) return '${d}d ${h}h left';
    if (h > 0) return '${h}h ${m}m left';
    return '${m}m left';
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 2 — history (admin_restriction_history)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildHistoryTab(AppColors col) {
    final history = _history ?? const <Map<String, dynamic>>[];
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: TextField(
          controller: _historySearchCtrl,
          onChanged: _onHistorySearchChanged,
          decoration: InputDecoration(
            hintText: 'Search username, email or name…',
            hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 13),
            prefixIcon:
                Icon(Icons.search_rounded, color: col.muted, size: 20),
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
      Expanded(
        child: history.isEmpty
            ? ListView(children: [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: _emptyBox(
                      col, _historyQuery.isEmpty
                          ? 'No restrictions have been issued yet'
                          : 'No history matches “$_historyQuery”'),
                ),
              ])
            : RefreshIndicator(
                color: AppConstants.goldColor,
                onRefresh: _reloadHistory,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: history.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) => _buildHistoryRow(col, history[i]),
                ),
              ),
      ),
    ]);
  }

  Widget _buildHistoryRow(AppColors col, Map<String, dynamic> h) {
    final name = (h['display_name']?.toString().isNotEmpty == true)
        ? h['display_name'].toString()
        : (h['username']?.toString().isNotEmpty == true)
            ? h['username'].toString()
            : (h['user_uid']?.toString() ?? 'Unknown');
    final username = h['username']?.toString() ?? '';
    final reason = h['reason']?.toString() ?? '';
    final restrictedBy = h['restricted_by']?.toString() ?? '';
    // 'system' (or a uid-less entry) = the automatic daily-limit enforcement.
    final automatic = restrictedBy.isEmpty ||
        restrictedBy.toLowerCase() == 'system' ||
        reason.toLowerCase().startsWith('auto');
    final restrictedAt =
        DateTime.tryParse(h['restricted_at']?.toString() ?? '');
    final expiresAt = DateTime.tryParse(h['expires_at']?.toString() ?? '');
    final liftedAt = DateTime.tryParse(h['lifted_at']?.toString() ?? '');
    final stillActive = h['still_active'] == true;
    final durationHours = (h['duration_hours'] as num?)?.toInt() ?? 0;

    final df = DateFormat('d MMM y, HH:mm');
    final statusColor = stillActive ? Colors.redAccent : Colors.blueGrey;
    final statusLabel = stillActive
        ? 'ACTIVE'
        : (liftedAt != null ? 'LIFTED' : 'EXPIRED');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: stillActive
                ? Colors.redAccent.withValues(alpha: 0.35)
                : col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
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
                ]),
          ),
          _pill(statusLabel, statusColor),
        ]),
        const SizedBox(height: 6),
        if (reason.isNotEmpty)
          Text(reason,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(
                  fontSize: 11.5, color: col.subtext, height: 1.4)),
        const SizedBox(height: 6),
        Row(children: [
          Icon(
              automatic
                  ? Icons.smart_toy_rounded
                  : Icons.admin_panel_settings_rounded,
              size: 13,
              color: automatic ? Colors.orange : col.muted),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              automatic
                  ? 'Automatic (system)'
                  : 'By admin · ${restrictedBy.length > 12 ? '${restrictedBy.substring(0, 8)}…' : restrictedBy}',
              style: GoogleFonts.dmSans(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: automatic ? Colors.orange : col.muted),
            ),
          ),
          if (durationHours > 0)
            Text(
                durationHours % 24 == 0
                    ? '${durationHours ~/ 24}d'
                    : '${durationHours}h',
                style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
        ]),
        const SizedBox(height: 6),
        Text(
          'Start: ${restrictedAt != null ? df.format(restrictedAt.toLocal()) : '—'}'
          '  •  Expiry: ${expiresAt != null ? df.format(expiresAt.toLocal()) : '—'}'
          '${liftedAt != null ? '  •  Lifted: ${df.format(liftedAt.toLocal())}' : ''}',
          style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
        ),
        if (stillActive && expiresAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
                'Auto-restores in ${_countdown(expiresAt)} · ${TimeUtil.formatExact(expiresAt)}',
                style: GoogleFonts.dmSans(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.redAccent)),
          ),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHARED
  // ─────────────────────────────────────────────────────────────────────────

  Widget _pill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontSize: 10,
              fontWeight: FontWeight.bold,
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
