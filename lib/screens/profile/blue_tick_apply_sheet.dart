// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/auth_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Blue Tick application sheet (user side)
//
// Lets a user apply for the blue verification tick with wallet coins:
//   • blue_tick_status_me()   — current verification state (verified /
//                               pending application / nothing yet)
//   • blue_tick_tier(p_tier)  — {tier, coins, months} for tier 1 and 2
//   • blue_tick_price()       — the CURRENT price (coins) shown before apply
//   • blue_tick_apply_wallet(p_tier) — debits coins, creates the application
//                               → {ok, status:'pending', price_coins, …}
//   • finance_public_config() — coin→USD→PKR rates for the local-currency hint
//
// The sheet is opened from the feed suggestion card and the profile via
// BlueTickApplySheet.show(context).
// ═══════════════════════════════════════════════════════════════════════════

/// The blue used by every verified tick in the app (BadgeIcon/feed/detail).
const Color kShabdikaVerifiedBlue = Color(0xFF1D9BF0);

/// One Blue Tick purchase tier returned by the `blue_tick_tier` RPC.
class _BlueTickTier {
  final int tier;
  final int coins;
  final int months;

  const _BlueTickTier({required this.tier, required this.coins, required this.months});

  factory _BlueTickTier.fromJson(Map<String, dynamic> json, int fallbackTier) =>
      _BlueTickTier(
        tier: (json['tier'] as num?)?.toInt() ?? fallbackTier,
        coins: (json['coins'] as num?)?.toInt() ?? 0,
        months: (json['months'] as num?)?.toInt() ?? 0,
      );
}

class BlueTickApplySheet extends StatefulWidget {
  const BlueTickApplySheet({super.key});

  /// Opens the application sheet (cross-contract entry point).
  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const BlueTickApplySheet(),
    );
  }

  @override
  State<BlueTickApplySheet> createState() => _BlueTickApplySheetState();
}

class _BlueTickApplySheetState extends State<BlueTickApplySheet> {
  final SupabaseClient _sb = Supabase.instance.client;

  bool _loading = true;

  // ── Current verification state (blue_tick_status_me) ──
  bool _hasTick = false;
  bool _pendingApplication = false;
  String? _statusNote;

  // ── Catalog (blue_tick_tier 1/2, blue_tick_price, blue_tick_enabled) ──
  _BlueTickTier? _tier1;
  _BlueTickTier? _tier2;
  int? _currentPrice;
  bool? _applicationsEnabled;

  // ── PKR hint (finance_public_config: finance_coin_to_usd × finance_usd_pkr)
  double? _pkrPerCoin;

  // ── Form state ──
  int _selectedTier = 1;
  bool _submitting = false;
  String? _error;
  bool _justApplied = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<String, dynamic>?> _rpcMap(String fn, {Map<String, dynamic>? params}) async {
    final res = await _rpcRaw(fn, params: params);
    if (res is Map) return Map<String, dynamic>.from(res);
    if (res is List && res.isNotEmpty && res.first is Map) {
      return Map<String, dynamic>.from(res.first as Map);
    }
    return null;
  }

  Future<dynamic> _rpcRaw(String fn, {Map<String, dynamic>? params}) async {
    try {
      final res = params == null ? await _sb.rpc(fn) : await _sb.rpc(fn, params: params);
      return res;
    } catch (e) {
      debugPrint('BlueTickApplySheet.$fn: $e');
      return null;
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);

    // Status — decides whether the form or a state view is shown.
    final status = await _rpcMap('blue_tick_status_me');
    final rawStatus = status?['status']?.toString();
    final app = status?['application'];
    bool pending = rawStatus == 'pending' || status?['has_pending'] == true;
    if (!pending && app is Map) {
      final appStatus = (app as Map)['status']?.toString();
      pending = appStatus == 'pending';
    }
    bool hasTick = status?['has_tick'] == true || status?['verified'] == true;
    if (rawStatus == 'verified' ||
        rawStatus == 'approved' ||
        rawStatus == 'active') {
      hasTick = true;
    }

    // Tiers + current price + enabled flag + finance rates (all best-effort).
    final t1 = await _rpcMap('blue_tick_tier', params: {'p_tier': 1});
    final t2 = await _rpcMap('blue_tick_tier', params: {'p_tier': 2});
    final priceRes = await _rpcRaw('blue_tick_price');
    final enabledRes = await _rpcRaw('blue_tick_enabled');
    final config = await _rpcMap('finance_public_config');

    double? pkrPerCoin;
    if (config != null) {
      final coinToUsd = _num(
          config['finance_coin_to_usd'] ?? config['coin_to_usd']);
      final usdToPkr = _num(config['finance_usd_pkr'] ?? config['usd_pkr']);
      if (coinToUsd > 0 && usdToPkr > 0) pkrPerCoin = coinToUsd * usdToPkr;
    }

    if (!mounted) return;
    setState(() {
      _hasTick = hasTick;
      _pendingApplication = pending;
      _statusNote = status?['note']?.toString() ??
          (app is Map ? (app['admin_note'] ?? app['note'])?.toString() : null);
      _tier1 = t1 != null ? _BlueTickTier.fromJson(t1, 1) : null;
      _tier2 = t2 != null ? _BlueTickTier.fromJson(t2, 2) : null;
      // blue_tick_price() may return a bare int or a jsonb object.
      _currentPrice = priceRes is num
          ? priceRes.toInt()
          : _intOrNull(priceRes is String ? num.tryParse(priceRes) : null);
      if (_currentPrice == null && priceRes is Map) {
        final m = Map<String, dynamic>.from(priceRes);
        _currentPrice = (m['price_coins'] as num?)?.toInt() ??
            _intOrNull(m['price']) ??
            _intOrNull(m['value']);
      }
      // blue_tick_enabled() may return a bare bool or a jsonb object.
      if (enabledRes is bool) {
        _applicationsEnabled = enabledRes;
      } else if (enabledRes is Map) {
        final m = Map<String, dynamic>.from(enabledRes);
        // Only treat the sheet as disabled when an explicit false came back.
        _applicationsEnabled = m['enabled'] is bool
            ? m['enabled'] as bool
            : (m.containsKey('value') ? m['value'] == true : null);
      } else {
        _applicationsEnabled = null; // unknown — keep the form available
      }
      _pkrPerCoin = pkrPerCoin;
      _selectedTier = _tier1?.tier ?? 1;
      _loading = false;
    });
  }

  Future<void> _apply() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final res = await _sb.rpc('blue_tick_apply_wallet',
          params: {'p_tier': _selectedTier});
      if (res is Map && res['ok'] == true) {
        if (!mounted) return;
        setState(() {
          _justApplied = true;
          _pendingApplication = true;
          _submitting = false;
        });
        return;
      }
      // Unexpected shape — treat as an unknown failure.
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
    if (msg.contains('disabled') || msg.contains('not enabled')) {
      return 'Blue Tick applications are paused right now. Please try later.';
    }
    return 'Could not submit the application — please try again.';
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.92),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: _loading
            ? const Padding(
                padding: EdgeInsets.all(48),
                child: Center(
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5, color: AppConstants.goldColor)),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                            color: col.border,
                            borderRadius: BorderRadius.circular(2)),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text('Blue Tick Verification',
                        style: GoogleFonts.playfairDisplay(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: col.text)),
                    const SizedBox(height: 16),
                    _buildPreviewCard(col),
                    const SizedBox(height: 16),
                    if (_hasTick)
                      _buildVerifiedState(col)
                    else if (_pendingApplication)
                      _buildPendingState(col)
                    else if (_applicationsEnabled == false)
                      _buildDisabledState(col)
                    else ...[
                      _buildMeaningCard(col),
                      const SizedBox(height: 14),
                      _buildTierCards(col),
                      const SizedBox(height: 14),
                      _buildCurrentPriceLine(col),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(_error!,
                            style: GoogleFonts.dmSans(
                                fontSize: 12.5, color: Colors.redAccent)),
                      ],
                      const SizedBox(height: 14),
                      _buildApplyButton(col),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  /// Profile-style preview — the exact way the badge will look on the
  /// user's profile and posts: avatar circle + display name + blue tick.
  Widget _buildPreviewCard(AppColors col) {
    final profile = AuthService.instance.currentProfile;
    final name =
        (profile?.name.isNotEmpty ?? false) ? profile!.name : 'Shabdika Writer';
    final username = (profile?.username.isNotEmpty ?? false)
        ? '@${profile!.username}'
        : null;
    final avatarUrl = profile?.profileImageUrl;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        // Dark premium card with a thin gold border — matches the Gold sheet.
        color: const Color(0xFF14121C),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppConstants.goldColor.withOpacity(0.45)),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.25),
              blurRadius: 16,
              offset: const Offset(0, 6)),
        ],
      ),
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                radius: 34,
                backgroundColor: Colors.white.withOpacity(0.08),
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
                  decoration: const BoxDecoration(
                      color: Color(0xFF14121C), shape: BoxShape.circle),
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
                        color: Colors.white)),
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
                    fontSize: 11.5, color: Colors.white54)),
          ],
        ],
      ),
    );
  }

  /// What verification means — short benefit rows with blue check icons.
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
                        fontSize: 12.5,
                        height: 1.45,
                        color: col.text)),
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

  /// Tier selection cards (tier 1 = 3 months, tier 2 = 10 months by default;
  /// actual prices/durations always come from the blue_tick_tier RPCs).
  Widget _buildTierCards(AppColors col) {
    final tiers = [_tier1, _tier2].whereType<_BlueTickTier>().toList();
    if (tiers.isEmpty) {
      return Text(
        'Verification plans are unavailable right now — please try again later.',
        style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Choose your plan',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold, fontSize: 13.5, color: col.text)),
        const SizedBox(height: 10),
        ...tiers.map((t) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _tierCard(col, t),
            )),
      ],
    );
  }

  Widget _tierCard(AppColors col, _BlueTickTier tier) {
    final selected = _selectedTier == tier.tier;
    final borderColor = selected
        ? kShabdikaVerifiedBlue
        : col.border;
    return GestureDetector(
      onTap: () => setState(() => _selectedTier = tier.tier),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? kShabdikaVerifiedBlue.withValues(alpha: 0.07)
              : col.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: borderColor, width: selected ? 1.6 : 1),
        ),
        child: Row(
          children: [
            Radio<int>(
              value: tier.tier,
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
                    'Tier ${tier.tier} — ${tier.months} month${tier.months == 1 ? '' : 's'} verification',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                        color: col.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'One-time fee • tick active for ${tier.months} month${tier.months == 1 ? '' : 's'}',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: col.muted),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.monetization_on_rounded,
                        size: 14, color: AppConstants.goldColor),
                    const SizedBox(width: 4),
                    Text('${tier.coins}',
                        style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: col.text)),
                  ],
                ),
                if (_pkrPerCoin != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    '≈ PKR ${(tier.coins * _pkrPerCoin!).round()}',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5, color: col.muted),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The CURRENT price from `blue_tick_price()` — shown before submitting so
  /// the user always sees the live admin-configured fee for their tier.
  Widget _buildCurrentPriceLine(AppColors col) {
    final tier = _selectedTier == 2 ? _tier2 : _tier1;
    final coins = tier?.coins ?? _currentPrice ?? 0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppConstants.goldColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded,
              size: 16, color: AppConstants.goldColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Current price: $coins coins'
              '${_currentPrice != null && _currentPrice != coins ? ' (list price $_currentPrice coins)' : ''}'
              ' — charged from your wallet when you apply.',
              style: GoogleFonts.dmSans(fontSize: 11.5, color: col.text),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildApplyButton(AppColors col) {
    return SizedBox(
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
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // State views (verified / pending / disabled)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildVerifiedState(AppColors col) {
    return _stateCard(
      col,
      icon: Icons.verified_rounded,
      iconColor: kShabdikaVerifiedBlue,
      title: 'You are verified!',
      message:
          'The blue tick is live on your profile and every post you publish. '
          'Thank you for keeping Shabdika authentic.',
    );
  }

  Widget _buildPendingState(AppColors col) {
    return _stateCard(
      col,
      icon: Icons.hourglass_top_rounded,
      iconColor: AppConstants.goldColor,
      title: _justApplied ? 'Application submitted!' : 'Application under review',
      message: _justApplied
          ? 'Your application was received and the tier fee was charged from '
              'your wallet. Our team reviews every request — you will be '
              'notified once your blue tick is approved.'
          : 'You already have an application in the review queue. '
              'You will be notified as soon as the team makes a decision.',
      note: _statusNote,
    );
  }

  Widget _buildDisabledState(AppColors col) {
    return _stateCard(
      col,
      icon: Icons.pause_circle_outline_rounded,
      iconColor: col.muted,
      title: 'Applications are paused',
      message:
          'Blue Tick applications are temporarily closed. '
          'Please check back soon.',
    );
  }

  Widget _stateCard(AppColors col,
      {required IconData icon,
      required Color iconColor,
      required String title,
      required String message,
      String? note}) {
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
          Icon(icon, size: 40, color: iconColor),
          const SizedBox(height: 10),
          Text(title,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold,
                  fontSize: 15.5,
                  color: col.text)),
          const SizedBox(height: 6),
          Text(message,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 12.5, height: 1.5, color: col.muted)),
          if (note != null && note.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Team note: $note',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, fontStyle: FontStyle.italic,
                    color: col.subtext)),
          ],
        ],
      ),
    );
  }

  // ── Helpers ──

  static double _num(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }

  static int? _intOrNull(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString());
  }
}
