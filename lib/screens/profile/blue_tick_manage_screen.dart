// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/auth_service.dart';
import '../../services/email_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import 'blue_tick_apply_sheet.dart' show kShabdikaVerifiedBlue;

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Blue Tick management page (rev 22, Profile → Settings)
//
// One page for the whole verification lifecycle, powered by the upgraded
// blue_tick_status_me() RPC:
//   • Admins        → "You are already a Shabdika Admin — you don't need
//                     this." (admins carry the tick by default)
//   • Verified      → management card: expiry date, days remaining,
//                     days passed, progress bar, benefits. Sends the
//                     "expiring soon" email once per cycle when ≤ 7 days
//                     remain (expiry_email_due from the RPC).
//   • Pending       → application-under-review card.
//   • Rejected      → decision card (+ team note, refund info) and re-apply.
//   • None          → apply form: 3 & 9 month tiers (50 / 75 coins per the
//                     client spec — admin-tunable via the admin Blue Tick
//                     page) + confirmation email.
//   • Expired       → the tick lapsed (verified_until passed): renew by
//                     paying again — the wallet payment re-grants instantly.
//
// rev 28 — a VERIFIED WALLET PAYMENT grants the tick INSTANTLY
// (blue_tick_apply_wallet auto-approves, decided_by = 'auto_verified_payment'),
// so the apply result renders the "You are verified" state — no review queue.
// ═══════════════════════════════════════════════════════════════════════════

class BlueTickManageScreen extends StatefulWidget {
  const BlueTickManageScreen({super.key});

  static Future<void> push(BuildContext context) {
    return Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const BlueTickManageScreen()),
    );
  }

  @override
  State<BlueTickManageScreen> createState() => _BlueTickManageScreenState();
}

class _BlueTickManageScreenState extends State<BlueTickManageScreen> {
  final SupabaseClient _sb = Supabase.instance.client;
  static final DateFormat _fmt = DateFormat('d MMM y');

  bool _loading = true;
  bool _refreshing = false;

  // ── Snapshot (blue_tick_status_me) ──
  String _statusKind = 'none'; // admin | verified | pending | none
  bool _isAdmin = false;
  bool _isModerator = false;
  DateTime? _verifiedUntil;
  DateTime? _verifiedStartedAt;
  int _daysLeft = 0;
  int _totalDays = 0;
  bool _expiryEmailDue = false;
  Map<String, dynamic>? _application;
  // rev 28 — package defaults: 3 months @ 50 coins, 9 months @ 75 coins.
  // Live values always come from the blue_tick_tier RPCs.
  int _tier1Coins = 50, _tier1Months = 3;
  int _tier2Coins = 75, _tier2Months = 9;
  int _priceCoins = 50;
  bool _enabled = true;
  int _walletCoins = 0;
  String _email = '';
  String _displayName = '';

  // ── Form state ──
  int _selectedTier = 1;
  bool _submitting = false;
  String? _error;
  bool _justApplied = false;
  bool _emailNoteShown = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<String, dynamic>?> _rpcMap(String fn,
      {Map<String, dynamic>? params}) async {
    try {
      final res =
          params == null ? await _sb.rpc(fn) : await _sb.rpc(fn, params: params);
      if (res is Map) return Map<String, dynamic>.from(res);
      if (res is List && res.isNotEmpty && res.first is Map) {
        return Map<String, dynamic>.from(res.first as Map);
      }
    } catch (e) {
      debugPrint('BlueTickManageScreen.$fn: $e');
    }
    return null;
  }

  Future<void> _load() async {
    if (mounted && !_loading) setState(() => _refreshing = true);
    final status = await _rpcMap('blue_tick_status_me');
    if (!mounted) return;

    if (status == null || status['ok'] != true) {
      setState(() {
        _loading = false;
        _refreshing = false;
      });
      return;
    }

    final profile = AuthService.instance.currentProfile;
    setState(() {
      _statusKind = status['status_kind']?.toString() ?? 'none';
      _isAdmin = status['is_admin'] == true;
      _isModerator = status['is_moderator'] == true;
      _verifiedUntil = _date(status['verified_until']);
      _verifiedStartedAt = _date(status['verified_started_at']);
      _daysLeft = _int(status['days_left']);
      _totalDays = _int(status['total_days']);
      _expiryEmailDue = status['expiry_email_due'] == true;
      _application = status['application'] is Map
          ? Map<String, dynamic>.from(status['application'] as Map)
          : null;
      final t1 = status['tier1'] is Map
          ? Map<String, dynamic>.from(status['tier1'] as Map)
          : null;
      final t2 = status['tier2'] is Map
          ? Map<String, dynamic>.from(status['tier2'] as Map)
          : null;
      _tier1Coins = _int(t1?['coins'], fallback: 50);
      _tier1Months = _int(t1?['months'], fallback: 3);
      _tier2Coins = _int(t2?['coins'], fallback: 75);
      _tier2Months = _int(t2?['months'], fallback: 9);
      _priceCoins = _int(status['price_coins'], fallback: 50);
      _enabled = status['enabled'] != false;
      _walletCoins = _int(status['wallet_coins']);
      _email = status['email']?.toString() ?? '';
      _displayName = (status['display_name']?.toString() ?? '').isNotEmpty
          ? status['display_name'].toString()
          : (profile?.name ?? 'Writer');
      _loading = false;
      _refreshing = false;
    });

    // Fire the "expiring soon" email once per cycle.
    if (_expiryEmailDue && _email.isNotEmpty) {
      _sendExpiryReminder();
    }
  }

  Future<void> _sendExpiryReminder() async {
    if (_emailNoteShown) return;
    _emailNoteShown = true;
    try {
      await EmailService.instance.sendBlueTickExpiringEmail(
        recipientEmail: _email,
        userName: _displayName,
        expiresOn: _verifiedUntil ?? DateTime.now(),
        daysLeft: _daysLeft,
      );
      await _rpcMap('blue_tick_mark_expiry_email_sent');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('A reminder email was sent to $_email',
            style: GoogleFonts.dmSans()),
        backgroundColor: AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
    } catch (_) {
      // Best effort — the sweep queues the same email server-side.
    }
  }

  Future<void> _apply() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final tierMonths = _selectedTier == 2 ? _tier2Months : _tier1Months;
    final tierCoins = _selectedTier == 2 ? _tier2Coins : _tier1Coins;
    try {
      final res = await _sb.rpc('blue_tick_apply_wallet',
          params: {'p_tier': _selectedTier});
      if (res is Map && res['ok'] == true) {
        final status = res['status']?.toString() ?? '';
        final until = _date(res['verified_until']);
        if (!mounted) return;
        // rev 28 — a verified wallet payment AUTO-APPROVES the application
        // (status 'approved'): the tick is live immediately. Anything else
        // (demo mode) still lands in the review queue.
        if (status == 'approved') {
          _toast(until != null
              ? 'Payment verified — your Blue Tick is active until '
                  '${DateFormat('d MMM y').format(until)}'
              : 'Payment verified — your Blue Tick is active!');
        } else {
          _toast('Application submitted — you will be notified once reviewed');
        }
        setState(() {
          _justApplied = true;
          _submitting = false;
        });
        // Confirmation email (best effort).
        if (_email.isNotEmpty) {
          try {
            if (status == 'approved') {
              await EmailService.instance.sendBlueTickApprovedEmail(
                recipientEmail: _email,
                applicantName: _displayName,
                months: tierMonths,
              );
            } else {
              await EmailService.instance.sendBlueTickAppliedEmail(
                recipientEmail: _email,
                applicantName: _displayName,
                tierMonths: tierMonths,
                tierCoins: tierCoins,
              );
            }
          } catch (_) {}
        }
        await _load();
        return;
      }
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Could not submit the application — please try again';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _friendlyError(e);
      });
    }
  }

  String _friendlyError(Object e) {
    final msg = e.toString();
    if (msg.contains('Not enough coins') || msg.contains('demo coins')) {
      return 'Not enough coins in your wallet — top up in the Coin Wallet and try again.';
    }
    if (msg.contains('already') && msg.contains('verified')) {
      return 'You are already verified — the blue tick is on your profile.';
    }
    if (msg.toLowerCase().contains('pending')) {
      return 'You already have an application under review.';
    }
    if (msg.contains('closed') || msg.contains('not enabled')) {
      return 'Blue Tick applications are paused right now. Please try later.';
    }
    return 'Could not submit the application — please try again.';
  }

  static DateTime? _date(dynamic v) =>
      v == null ? null : TimeUtil.parseSupabaseTs(v);

  static int _int(dynamic v, {int fallback = 0}) {
    if (v is num) return v.toInt();
    final parsed = int.tryParse(v?.toString() ?? '');
    return parsed ?? fallback;
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: GoogleFonts.dmSans()),
      backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.bg,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: col.text),
        title: Row(
          children: [
            const Icon(Icons.verified_rounded,
                color: kShabdikaVerifiedBlue, size: 21),
            const SizedBox(width: 8),
            Text('Blue Tick',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
          ],
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(
                  strokeWidth: 2.5, color: kShabdikaVerifiedBlue))
          : RefreshIndicator(
              color: kShabdikaVerifiedBlue,
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  _buildPreviewCard(col),
                  const SizedBox(height: 16),
                  if (_isAdmin)
                    _buildAdminMessage(col)
                  else if (_statusKind == 'verified')
                    _buildVerifiedManagement(col)
                  else if (_statusKind == 'pending')
                    _buildPendingCard(col)
                  else if (_statusKind == 'expired')
                    ..._buildExpiredSection(col)
                  else if (_statusKind == 'none' && _hasRejectedApplication)
                    _buildRejectedCard(col)
                  else ...[
                    _buildMeaningCard(col),
                    const SizedBox(height: 14),
                    _buildApplySection(col),
                  ],
                  if (_refreshing)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Center(
                          child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2))),
                    ),
                ],
              ),
            ),
    );
  }

  bool get _hasRejectedApplication =>
      _application != null &&
      (_application!['status']?.toString() ?? '') == 'rejected';

  // ── EXPIRED state — the paid term ended; renew by paying again (the
  //    wallet payment re-grants the tick instantly). ────────────────────────
  List<Widget> _buildExpiredSection(AppColors col) {
    return [
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
        ),
        child: Column(
          children: [
            const Icon(Icons.history_rounded,
                size: 38, color: Colors.orange),
            const SizedBox(height: 10),
            Text('Your Blue Tick has expired',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 15.5,
                    color: col.text)),
            const SizedBox(height: 6),
            Text(
              _verifiedUntil != null
                  ? 'The verification period ended on '
                      '${_fmt.format(_verifiedUntil!)}. Renew below — the tick '
                      'is re-activated the moment your payment is verified.'
                  : 'The verification period ended. Renew below — the tick '
                      'is re-activated the moment your payment is verified.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 12.5, height: 1.5, color: col.muted),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      _buildApplySection(col, compact: true),
    ];
  }

  // ── Preview card (profile look with the tick) ────────────────────────────

  Widget _buildPreviewCard(AppColors col) {
    final profile = AuthService.instance.currentProfile;
    final name = (profile?.name.isNotEmpty ?? false)
        ? profile!.name
        : 'Shabdika Writer';
    final username = (profile?.username.isNotEmpty ?? false)
        ? '@${profile!.username.startsWith('@') ? profile.username.substring(1) : profile.username}'
        : null;
    final avatarUrl = profile?.profileImageUrl;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.border),
      ),
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                radius: 34,
                backgroundColor: col.ink.withValues(alpha: 0.08),
                backgroundImage: (avatarUrl ?? '').isNotEmpty
                    ? NetworkImage(avatarUrl!)
                    : null,
                child: (avatarUrl ?? '').isEmpty
                    ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                        style: GoogleFonts.dmSans(
                            fontSize: 26,
                            fontWeight: FontWeight.bold,
                            color: AppConstants.goldColor))
                    : null,
              ),
              Positioned(
                right: -2,
                bottom: -2,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration:
                      BoxDecoration(color: col.card, shape: BoxShape.circle),
                  child: const Icon(Icons.verified_rounded,
                      color: kShabdikaVerifiedBlue, size: 22),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
              ),
              const SizedBox(width: 5),
              const Icon(Icons.verified_rounded,
                  color: kShabdikaVerifiedBlue, size: 17),
            ],
          ),
          if (username != null) ...[
            const SizedBox(height: 3),
            Text(username,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5,
                    color: col.muted,
                    fontWeight: FontWeight.w600)),
          ],
        ],
      ),
    );
  }

  // ── ADMIN message (exact copy the user asked for) ────────────────────────

  Widget _buildAdminMessage(AppColors col) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: kShabdikaVerifiedBlue.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: kShabdikaVerifiedBlue.withValues(alpha: 0.45), width: 1.2),
      ),
      child: Column(
        children: [
          const Icon(Icons.shield_rounded,
              color: kShabdikaVerifiedBlue, size: 38),
          const SizedBox(height: 10),
          Text('You are already a Shabdika Admin',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold,
                  fontSize: 15.5,
                  color: col.text)),
          const SizedBox(height: 6),
          Text(
            "You don't need this — every Shabdika Admin carries the blue "
            "verified tick by default, on your profile and every post.",
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
                fontSize: 12.5, height: 1.5, color: col.muted),
          ),
        ],
      ),
    );
  }

  // ── VERIFIED management card ────────────────────────────────────────────

  Widget _buildVerifiedManagement(AppColors col) {
    final now = DateTime.now();
    final total = _totalDays > 0 ? _totalDays : 0;
    final passed = (_verifiedStartedAt != null && total > 0)
        ? now.difference(_verifiedStartedAt!).inDays.clamp(0, total)
        : 0;
    final progress = total > 0 ? (passed / total).clamp(0.0, 1.0) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: kShabdikaVerifiedBlue.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
                color: kShabdikaVerifiedBlue.withValues(alpha: 0.5),
                width: 1.2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.verified_rounded,
                      color: kShabdikaVerifiedBlue, size: 26),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _isModerator
                          ? 'You are verified (Moderator)'
                          : 'You are verified!',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: col.text),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'The blue tick is live on your profile and every post you publish.',
                style: GoogleFonts.dmSans(
                    fontSize: 12, height: 1.4, color: col.muted),
              ),
              const SizedBox(height: 14),
              _managementRow(col, Icons.event_rounded, 'Verification expires on',
                  _verifiedUntil != null ? _fmt.format(_verifiedUntil!) : '—'),
              _managementRow(col, Icons.hourglass_bottom_rounded, 'Days remaining',
                  _daysLeft == 0
                      ? 'Last day'
                      : '$_daysLeft day${_daysLeft == 1 ? '' : 's'} left'),
              if (total > 0)
                _managementRow(col, Icons.timeline_rounded, 'Days passed',
                    '$passed of $total days'),
              if (_verifiedStartedAt != null)
                _managementRow(col, Icons.history_rounded, 'Verified since',
                    _fmt.format(_verifiedStartedAt!)),
              if (progress != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: col.ink.withValues(alpha: 0.08),
                    valueColor: const AlwaysStoppedAnimation<Color>(
                        kShabdikaVerifiedBlue),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Verification period',
                        style: GoogleFonts.dmSans(
                            fontSize: 10, color: col.muted)),
                    Text(
                      _daysLeft <= 7
                          ? 'Expiring soon'
                          : '${(progress * 100).toStringAsFixed(0)}% complete',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: _daysLeft <= 7
                              ? Colors.orange
                              : kShabdikaVerifiedBlue),
                    ),
                  ],
                ),
              ],
              if (_emailNoteShown && _expiryEmailDue) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.mail_outline_rounded,
                          size: 15, color: Colors.orange),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'A reminder email was sent to $_email — your tick expires in $_daysLeft day${_daysLeft == 1 ? '' : 's'}.',
                          style: GoogleFonts.dmSans(
                              fontSize: 11, color: col.subtext, height: 1.35),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        _buildBenefitsCard(col),
      ],
    );
  }

  Widget _managementRow(AppColors col, IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(
        children: [
          Icon(icon, size: 16, color: col.muted),
          const SizedBox(width: 9),
          Expanded(
            child: Text(label,
                style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted)),
          ),
          Text(
            value,
            style: GoogleFonts.dmSans(
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
                color: col.text),
          ),
        ],
      ),
    );
  }

  Widget _buildBenefitsCard(AppColors col) {
    Widget row(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.check_circle_rounded,
                  color: kShabdikaVerifiedBlue, size: 15),
              const SizedBox(width: 8),
              Expanded(
                child: Text(text,
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5, height: 1.45, color: col.text)),
              ),
            ],
          ),
        );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Your verification benefits',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: col.text)),
          const SizedBox(height: 10),
          row('The blue badge on your profile, posts and Bytes.'),
          row('Authenticity confirmed by the Shabdika team — protected from impersonation.'),
          row('More trust, more follows and more reach.'),
        ],
      ),
    );
  }

  // ── PENDING card ────────────────────────────────────────────────────────

  Widget _buildPendingCard(AppColors col) {
    final app = _application;
    final months = _int(app?['months']);
    final coins = _int(app?['price_coins'], fallback: _priceCoins);
    final createdAt = _date(app?['created_at']);
    final isDemo = (app?['paid_with']?.toString() ?? '') == 'demo' ||
        app?['is_demo'] == true;
    return _stateCard(
      col,
      icon: Icons.hourglass_top_rounded,
      iconColor: AppConstants.goldColor,
      title: _justApplied ? 'Application submitted!' : 'Application under review',
      children: [
        if (months > 0)
          _infoLine(col, Icons.schedule_rounded,
              '$months month${months == 1 ? '' : 's'} verification plan'),
        _infoLine(col, Icons.monetization_on_rounded, '$coins coins paid'),
        if (createdAt != null)
          _infoLine(col, Icons.calendar_today_rounded,
              'Submitted on ${_fmt.format(createdAt)}'),
        if (isDemo)
          _infoLine(col, Icons.science_rounded,
              'Demo mode — payment is simulated'),
        const SizedBox(height: 8),
        Text(
          _justApplied
              ? 'Your application was received and the fee was charged from your wallet. Our team reviews every request — you will be notified (and emailed) as soon as your blue tick is approved.'
              : 'You already have an application in the review queue. You will be notified (and emailed) as soon as the team makes a decision.',
          style: GoogleFonts.dmSans(
              fontSize: 12.5, height: 1.5, color: col.muted),
        ),
      ],
    );
  }

  // ── REJECTED card (with re-apply) ───────────────────────────────────────

  Widget _buildRejectedCard(AppColors col) {
    final app = _application;
    final note = app?['admin_note']?.toString();
    final refunded = (app?['paid_with']?.toString() ?? '') == 'wallet' &&
        _int(app?['price_coins']) > 0;
    return _stateCard(
      col,
      icon: Icons.info_outline_rounded,
      iconColor: Colors.redAccent,
      title: 'Application not approved',
      children: [
        Text(
          'Your last Blue Tick application was not approved by the team.'
          '${refunded ? ' Your coins were refunded to your wallet.' : ''}',
          style: GoogleFonts.dmSans(
              fontSize: 12.5, height: 1.5, color: col.muted),
        ),
        if (note != null && note.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Team note: $note',
              style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  fontStyle: FontStyle.italic,
                  color: col.subtext)),
        ],
        const SizedBox(height: 14),
        _buildApplySection(col, compact: true),
      ],
    );
  }

  Widget _infoLine(AppColors col, IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          Icon(icon, size: 15, color: col.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: GoogleFonts.dmSans(fontSize: 12.5, color: col.text)),
          ),
        ],
      ),
    );
  }

  Widget _stateCard(AppColors col,
      {required IconData icon,
      required Color iconColor,
      required String title,
      required List<Widget> children}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: col.border),
      ),
      child: Column(
        children: [
          Icon(icon, size: 38, color: iconColor),
          const SizedBox(height: 10),
          Text(title,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold,
                  fontSize: 15.5,
                  color: col.text)),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }

  // ── APPLY section (meaning + tiers + submit) ────────────────────────────

  Widget _buildMeaningCard(AppColors col) {
    Widget row(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.check_circle_rounded,
                  color: kShabdikaVerifiedBlue, size: 15),
              const SizedBox(width: 8),
              Expanded(
                child: Text(text,
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5, height: 1.45, color: col.text)),
              ),
            ],
          ),
        );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('What it means',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: col.text)),
          const SizedBox(height: 10),
          row('A blue verified badge on your profile, posts and Bytes — '
              'readers instantly know it is really you.'),
          row('Your authenticity is confirmed by the Shabdika team — '
              'protected from impersonation.'),
          row('Verified writers get more trust, more follows and more reach.'),
        ],
      ),
    );
  }

  Widget _buildApplySection(AppColors col, {bool compact = false}) {
    if (!_enabled) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: col.border),
        ),
        child: Column(
          children: [
            Icon(Icons.pause_circle_outline_rounded,
                size: 36, color: col.muted),
            const SizedBox(height: 8),
            Text('Applications are paused',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 14.5,
                    color: col.text)),
            const SizedBox(height: 6),
            Text('Blue Tick applications are temporarily closed. '
                'Please check back soon.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 12.5, height: 1.45, color: col.muted)),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!compact) ...[
          Text('Choose your plan',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: col.text)),
          const SizedBox(height: 10),
        ],
        _tierCard(col,
            tier: 1, months: _tier1Months, coins: _tier1Coins),
        const SizedBox(height: 10),
        _tierCard(col,
            tier: 2, months: _tier2Months, coins: _tier2Coins),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppConstants.goldColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded,
                  size: 16, color: AppConstants.goldColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'A confirmation email will be sent to '
                  '${_email.isNotEmpty ? _email : 'your inbox'} when you apply.'
                  '\nWallet balance: $_walletCoins coins.',
                  style:
                      GoogleFonts.dmSans(fontSize: 11.5, color: col.text),
                ),
              ),
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(_error!,
              style: GoogleFonts.dmSans(
                  fontSize: 12.5, color: Colors.redAccent)),
        ],
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 50,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: kShabdikaVerifiedBlue,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            onPressed: _submitting ? null : _apply,
            icon: _submitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.verified_rounded, size: 19),
            label: Text(
              _submitting ? 'Submitting…' : 'Apply for Blue Tick',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold, fontSize: 14.5),
            ),
          ),
        ),
      ],
    );
  }

  Widget _tierCard(AppColors col,
      {required int tier, required int months, required int coins}) {
    final selected = _selectedTier == tier;
    final borderColor = selected ? kShabdikaVerifiedBlue : col.border;
    return GestureDetector(
      onTap: () => setState(() => _selectedTier = tier),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? kShabdikaVerifiedBlue.withValues(alpha: 0.07)
              : col.card,
          borderRadius: BorderRadius.circular(16),
          border:
              Border.all(color: borderColor, width: selected ? 1.6 : 1),
        ),
        child: Row(
          children: [
            Radio<int>(
              value: tier,
              groupValue: _selectedTier,
              onChanged: (v) =>
                  setState(() => _selectedTier = v ?? _selectedTier),
              activeColor: kShabdikaVerifiedBlue,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$months month${months == 1 ? '' : 's'} verification',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                        color: col.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'One-time fee • tick active for $months month${months == 1 ? '' : 's'}',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: col.muted),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.monetization_on_rounded,
                    size: 14, color: AppConstants.goldColor),
                const SizedBox(width: 4),
                Text('$coins Coins',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: col.text)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
