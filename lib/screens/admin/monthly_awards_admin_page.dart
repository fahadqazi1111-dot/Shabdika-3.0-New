import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/user_model.dart';
import '../../services/rewards_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Admin "Monthly Awards" manager (PRD §3.2).
///
/// Workflow:
///   • Pick a month (last 6 months + current).
///   • Search a writer by name/@username, pick a PRD category, set points
///     (default 50) and an optional note → "Award".
///   • Confirm dialog → award_monthly_award RPC: the award goes public
///     immediately, points land in the ledger and the winner is notified.
///   • Below: all awards of the selected month (idempotent per
///     user+category+month — repeats are server-side no-ops).
/// ─────────────────────────────────────────────────────────────────────────

class MonthlyAwardsAdminPage extends StatefulWidget {
  const MonthlyAwardsAdminPage({super.key});

  @override
  State<MonthlyAwardsAdminPage> createState() => _MonthlyAwardsAdminPageState();
}

class _MonthlyAwardsAdminPageState extends State<MonthlyAwardsAdminPage> {
  final RewardsService _rewards = RewardsService.instance;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _pointsCtrl = TextEditingController(text: '50');
  final TextEditingController _noteCtrl = TextEditingController();

  static const List<(String, String)> _categories = [
    ('writer_of_the_month', 'Writer of the Month'),
    ('consistent_writer', 'Consistent Writer'),
    ('community_champion', 'Community Champion'),
    ('rising_writer', 'Rising Writer'),
    ('best_voice_creator', 'Best Voice Creator'),
  ];

  static const List<String> _monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  final DateTime _now = DateTime.now();
  late DateTime _selectedMonth;
  String _category = 'writer_of_the_month';
  UserModel? _selectedUser;
  List<UserModel> _results = [];
  bool _searching = false;
  Timer? _searchDebounce;

  List<MonthlyAward> _awards = [];
  bool _loadingAwards = true;
  bool _awarding = false;

  @override
  void initState() {
    super.initState();
    _selectedMonth = DateTime(_now.year, _now.month);
    _loadAwards();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _pointsCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Colors.red.shade700 : AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ── Data ─────────────────────────────────────────────────────────────────

  /// True when the device has a live Supabase session. Admin RPCs run with
  /// the caller's JWT — without a session they fail with misleading
  /// "Not authenticated" / "Only platform admins" errors.
  bool get _hasSession => Supabase.instance.client.auth.currentSession != null;

  Future<void> _loadAwards() async {
    if (!_hasSession) {
      if (!mounted) return;
      setState(() => _loadingAwards = false);
      _snack('Your session expired. Please log out and sign in again with your admin account.',
          error: true);
      return;
    }
    setState(() => _loadingAwards = true);
    final (list, err) =
        await _rewards.adminListMonthlyAwards(_selectedMonth.year, _selectedMonth.month);
    if (!mounted) return;
    if (list == null) {
      _snack("Couldn't load awards" + (err == null || err.isEmpty ? '' : ' — $err'),
          error: true);
    }
    setState(() {
      _awards = list ?? _awards;
      _loadingAwards = false;
    });
  }

  void _onSearchChanged(String q) {
    _searchDebounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() => _results = []);
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() => _searching = true);
      final users = await SupabaseService.instance.searchUsers(q.trim());
      if (!mounted) return;
      setState(() {
        _results = users;
        _searching = false;
      });
    });
  }

  // ── Remove award ───────────────────────────────────────────────────────

  Future<void> _removeAward(MonthlyAward a) async {
    if (!_hasSession) {
      _snack('Your session expired. Please log out and sign in again with your admin account.',
          error: true);
      return;
    }
    final id = a.id;
    if (id == null || id.isEmpty) {
      _snack('Award id missing — cannot remove.', error: true);
      return;
    }
    // Confirm — this reverses the points and deletes the certificate too.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove award?', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Text(
          'This removes ${a.bestName}\u2019s "${a.categoryLabel}" award completely \u2014 '
          'the award, its certificate, the +${a.points} points and the notification.',
          style: GoogleFonts.dmSans(fontSize: 13.5, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final (done, err) = await _rewards.adminDeleteMonthlyAward(id);
    if (!mounted) return;
    if (done) {
      _snack('Award removed — points and certificate reversed too.');
      await _loadAwards();
    } else {
      _snack("Couldn't remove award" + (err == null || err.isEmpty ? '' : ' — $err'),
          error: true);
    }
  }

  void _pickUser(UserModel u) {
    _searchDebounce?.cancel();
    setState(() {
      _selectedUser = u;
      _results = [];
      _searchCtrl.clear();
    });
  }

  // ── Award action ─────────────────────────────────────────────────────────

  String _monthLabel(DateTime m) => '${_monthNames[m.month - 1]} ${m.year}';

  List<DateTime> get _recentMonths => List.generate(7, (i) => DateTime(_now.year, _now.month - (6 - i)));

  Future<void> _award() async {
    if (!_hasSession) {
      _snack('Your session expired. Please log out and sign in again with your admin account.',
          error: true);
      return;
    }
    final user = _selectedUser;
    if (user == null) {
      _snack('Select a writer first');
      return;
    }
    final points = int.tryParse(_pointsCtrl.text.trim());
    if (points == null || points < 1 || points > 10000) {
      _snack('Points must be between 1 and 10,000');
      return;
    }

    final label = _categories.firstWhere((c) => c.$1 == _category).$2;
    final already = _awards.any((a) => a.userUid == user.uid && a.category == _category);
    if (already) {
      _snack('${user.name} has already received this award this month');
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Give this award?', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Text(
          '"$label" for ${user.name} — ${_monthLabel(_selectedMonth)} • +$points points.\n\nThe award goes public instantly, points are added to the ledger, the user is notified, and a certificate is auto-issued with the default template.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppConstants.inkColor),
            child: const Text('Award'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _awarding = true);
    final (done, err) = await _rewards.awardMonthlyAward(
      userUid: user.uid,
      category: _category,
      year: _selectedMonth.year,
      month: _selectedMonth.month,
      points: points,
      note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() => _awarding = false);
    if (done) {
      _snack('Monthly award granted ✅ — certificate auto-issued');
      setState(() {
        _selectedUser = null;
        _results = [];
        _searchCtrl.clear();
        _pointsCtrl.text = '50';
        _noteCtrl.clear();
      });
    } else {
      _snack('Award failed' + (err == null || err.isEmpty ? '' : ' — $err'), error: true);
    }
    _loadAwards();
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _buildMonthSelector(col),
          const SizedBox(height: 12),
          _buildAwardForm(col),
          const SizedBox(height: 16),
          _buildAwardsHeader(col),
          const SizedBox(height: 8),
          _buildAwardsList(col),
        ],
      ),
    );
  }

  Widget _buildMonthSelector(AppColors col) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: _recentMonths.map((m) {
          final selected = m.year == _selectedMonth.year && m.month == _selectedMonth.month;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(_monthLabel(m)),
              selected: selected,
              selectedColor: AppConstants.goldColor,
              labelStyle: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: selected ? Colors.white : col.text,
              ),
              onSelected: (_) {
                setState(() => _selectedMonth = DateTime(m.year, m.month));
                _loadAwards();
              },
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildAwardForm(AppColors col) {
    return Container(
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
              const Icon(Icons.military_tech_rounded, size: 18, color: AppConstants.inkColor),
              const SizedBox(width: 8),
              Text('Award a Writer',
                  style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w800, color: col.text)),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _searchCtrl,
            onChanged: _onSearchChanged,
            style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
            decoration: InputDecoration(
              hintText: 'Search by name or @username…',
              hintStyle: GoogleFonts.dmSans(fontSize: 13, color: col.muted),
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _searching
                  ? const SizedBox(width: 20, height: 20, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                  : null,
              filled: true,
              fillColor: col.inputFill,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
            ),
          ),
          if (_results.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final u in _results.take(5))
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _pickUser(u),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Row(
                    children: [
                      UserAvatar(name: u.name, imageUrl: u.profileImageUrl, radius: 16),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(u.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(fontSize: 13.5, fontWeight: FontWeight.w700, color: col.text)),
                      ),
                      Text(u.formattedUsername, style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                    ],
                  ),
                ),
              ),
          ] else if (_searchCtrl.text.trim().isNotEmpty && !_searching) ...[
            const SizedBox(height: 8),
            Text('No user found — try another name or @username.',
                style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
          ],
          if (_selectedUser != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: col.inputFill,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  UserAvatar(name: _selectedUser!.name, imageUrl: _selectedUser!.profileImageUrl, radius: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_selectedUser!.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(fontSize: 13.5, fontWeight: FontWeight.w800, color: col.text)),
                        Text(_selectedUser!.formattedUsername,
                            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Change writer',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _selectedUser = null),
                    icon: const Icon(Icons.close_rounded, size: 18, color: Colors.red),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _category,
            items: _categories
                .map((c) => DropdownMenuItem(value: c.$1, child: Text(c.$2, style: GoogleFonts.dmSans(fontSize: 13))))
                .toList(),
            onChanged: (v) => setState(() => _category = v ?? 'writer_of_the_month'),
            decoration: InputDecoration(
              labelText: 'Award category',
              labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
              filled: true,
              fillColor: col.inputFill,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _pointsCtrl,
            keyboardType: TextInputType.number,
            style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
            decoration: InputDecoration(
              labelText: 'Points (default 50)',
              labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
              filled: true,
              fillColor: col.inputFill,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _noteCtrl,
            maxLines: 2,
            style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
            decoration: InputDecoration(
              labelText: 'Note (optional)',
              labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
              filled: true,
              fillColor: col.inputFill,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 46,
            child: ElevatedButton(
              onPressed: _awarding ? null : _award,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.inkColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: _awarding
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text('Award',
                      style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAwardsHeader(AppColors col) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text('Awards — ${_monthLabel(_selectedMonth)}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w800, color: col.text)),
        ),
        TextButton.icon(
          onPressed: _loadingAwards ? null : _loadAwards,
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Refresh'),
          style: TextButton.styleFrom(foregroundColor: AppConstants.inkColor),
        ),
      ],
    );
  }

  Widget _buildAwardsList(AppColors col) {
    if (_loadingAwards) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_awards.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Column(
          children: [
            Icon(Icons.emoji_events_outlined, size: 56, color: col.muted.withValues(alpha: 0.4)),
            const SizedBox(height: 12),
            Center(
              child: Text('No awards this month.\nAward a writer using the control above.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(color: col.muted, fontSize: 13, height: 1.5)),
            ),
          ],
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 360),
      child: ListView.builder(
        primary: false,
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 4),
        itemCount: _awards.length,
        itemBuilder: (_, i) => _AwardCard(award: _awards[i], onRemove: _removeAward),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Award card
// ═══════════════════════════════════════════════════════════════════════════

class _AwardCard extends StatelessWidget {
  final MonthlyAward award;
  final void Function(MonthlyAward)? onRemove;

  const _AwardCard({required this.award, this.onRemove});

  String _fmtDate(DateTime? d) {
    if (d == null) return '—';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final a = award;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: AppConstants.goldColor.withValues(alpha: 0.15), shape: BoxShape.circle),
            child: const Center(
              child: Icon(Icons.military_tech_rounded, size: 20, color: Color(0xFF8A6D1B)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(a.bestName,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800, color: col.text)),
                const SizedBox(height: 2),
                Text(
                  a.username != null && a.username!.isNotEmpty
                      ? '${a.categoryLabel} • ${a.username!.startsWith('@') ? a.username! : '@${a.username}'}'
                      : a.categoryLabel,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
                ),
                if (a.note != null && a.note!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text('"${a.note}"',
                      maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(fontSize: 11.5, color: col.subtext)),
                ],
                const SizedBox(height: 3),
                Text('Awarded: ${_fmtDate(a.awardedAt)}',
                    style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('+${a.points} pts',
                  style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w800, color: const Color(0xFF2E7D32))),
              if (onRemove != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Remove award',
                  onPressed: () => onRemove!(a),
                  icon: const Icon(Icons.delete_outline_rounded, size: 20, color: Colors.red),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
