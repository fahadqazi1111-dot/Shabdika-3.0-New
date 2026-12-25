// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../../services/gold_service.dart';
import '../../utils/constants.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika Gold — premium membership screen
//
// Dark-gold premium presentation on top of GoldService:
//   • Active        → MEMBERSHIP MANAGEMENT card (rev 22): plan bought,
//                     expiry date, days passed / days remaining, progress
//                     bar, benefits. The packages + Subscribe button are
//                     NEVER rendered while a membership is running — a
//                     member cannot double-buy.
//   • Expired/none  → plan cards (gold_plans) with COIN-ONLY pricing
//                     (revision 1: coin-only pricing, no fiat amounts)
//   • Admin         → info box instead of any purchase UI (admins already
//                     have every Gold privilege server-side)
// The "Everything in Gold" benefit sheet copy matches the design reference
// exactly (user-visible name is Bytes, not Reels).
// ═══════════════════════════════════════════════════════════════════════════

class GoldScreen extends StatefulWidget {
  const GoldScreen({super.key});

  static Future<void> show(BuildContext context) {
    return Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const GoldScreen()),
    );
  }

  @override
  State<GoldScreen> createState() => _GoldScreenState();
}

class _GoldScreenState extends State<GoldScreen> {
  // Near-black warm palette — the premium sheet always renders dark-gold.
  static const Color _bg = Color(0xFF12100B);
  static const Color _card = Color(0xFF1C1810);
  static const Color _goldBorder = Color(0xFFD4AF37);

  Map<String, dynamic>? _status;
  List<Map<String, dynamic>>? _plans;
  bool _loading = true;
  String? _busyPlanId; // plan currently being purchased

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      GoldService.instance.fetchStatus(),
      GoldService.instance.fetchPlans(),
    ]);
    if (!mounted) return;
    setState(() {
      _status = results[0] as Map<String, dynamic>;
      _plans = results[1] as List<Map<String, dynamic>>;
      _loading = false;
    });
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.redAccent : AppConstants.goldColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  String _fmtDate(DateTime? dt) =>
      dt == null ? '' : DateFormat('d MMM y').format(dt.toLocal());

  Future<void> _purchase(Map<String, dynamic> plan) async {
    final planId = plan['id'] as String? ?? '';
    if (planId.isEmpty || _busyPlanId != null) return;
    setState(() => _busyPlanId = planId);
    final res = await GoldService.instance.purchase(planId);
    if (!mounted) return;
    setState(() => _busyPlanId = null);
    if (res['ok'] == true) {
      final expiresAt = res['expiresAt'] as DateTime?;
      _toast(
        expiresAt != null
            ? 'Welcome to Shabdika Gold — active until ${_fmtDate(expiresAt)}'
            : 'Welcome to Shabdika Gold',
      );
      await _load();
    } else {
      _toast(res['error']?.toString() ?? 'Purchase failed', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: const IconThemeData(color: Colors.white),
        title: ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            colors: [Color(0xFFF9E27D), AppConstants.goldColor, Color(0xFFB8860B)],
          ).createShader(bounds),
          blendMode: BlendMode.srcIn,
          child: Text(
            'Shabdika Gold',
            style: GoogleFonts.playfairDisplay(
              fontSize: 21,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppConstants.goldColor))
          : SafeArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  _buildHeroHeader(),
                  const SizedBox(height: 18),
                  _buildStatusSection(),
                  const SizedBox(height: 18),
                  // Admins never see purchase UI — they already have every
                  // Gold privilege server-side. Active members see the
                  // management card above instead of the packages.
                  if (!_isAdmin && !_isActive) ...[
                    _buildPlansSection(),
                    const SizedBox(height: 18),
                  ],
                  _buildBenefitsSection(),
                  const SizedBox(height: 14),
                  const _Footnote(),
                ],
              ),
            ),
    );
  }

  // ── Hero header ───────────────────────────────────────────────────────────

  Widget _buildHeroHeader() {
    return Column(
      children: [
        Container(
          width: 74,
          height: 74,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFF9E27D), AppConstants.goldColor, Color(0xFF8A6D1B)],
            ),
            boxShadow: [
              BoxShadow(
                color: AppConstants.goldColor.withValues(alpha: 0.35),
                blurRadius: 22,
                spreadRadius: 2,
              ),
            ],
          ),
          child: const Icon(Icons.workspace_premium_rounded,
              size: 40, color: Colors.black),
        ),
        const SizedBox(height: 12),
        Text(
          'Shabdika Gold',
          style: GoogleFonts.playfairDisplay(
            fontSize: 26,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          'The premium membership for Shabdika writers',
          textAlign: TextAlign.center,
          style: GoogleFonts.dmSans(fontSize: 12.5, color: Colors.white60),
        ),
      ],
    );
  }

  // ── Status (active / expired / admin / none) ─────────────────────────────

  bool get _isActive => _status?['status'] == 'active';
  bool get _isAdmin => _status?['status'] == 'admin';
  bool get _isExpired => _status?['status'] == 'expired';

  Widget _buildStatusSection() {
    if (_isAdmin) {
      return Column(
        children: [
          _buildActiveStatusCard(isAdmin: true),
          const SizedBox(height: 14),
          _buildAdminInfoBox(),
        ],
      );
    }
    if (_isActive) {
      // rev 22 — the full membership management card. While a membership is
      // running the page NEVER shows the packages or a Subscribe button:
      // no plan list, no reveal CTA — nothing that can charge coins again.
      return _buildMembershipManagement();
    }
    if (_isExpired) {
      final lastExpiry = _status?['lastExpiresAt'] as DateTime?;
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _goldBorder.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            const Icon(Icons.history_rounded, color: Colors.white38, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                lastExpiry != null
                    ? 'Your Gold membership ended on ${_fmtDate(lastExpiry)}. Renew to unlock everything again.'
                    : 'Your Gold membership has ended. Renew to unlock everything again.',
                style: GoogleFonts.dmSans(
                    fontSize: 12.5, color: Colors.white70, height: 1.45),
              ),
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildActiveStatusCard({bool isAdmin = false}) {
    final expiresAt = _status?['expiresAt'] as DateTime?;
    final isPro = _status?['isPro'] == true && _status?['plan'] == 'pro';
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _goldBorder.withValues(alpha: 0.55), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: AppConstants.goldColor.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFF9E27D), AppConstants.goldColor, Color(0xFF8A6D1B)],
              ),
            ),
            child: const Icon(Icons.workspace_premium_rounded,
                size: 28, color: Colors.black),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        isAdmin ? 'Shabdika Gold — Admin' : 'Shabdika Gold',
                        style: GoogleFonts.playfairDisplay(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: AppConstants.gold2Color,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (isPro) ...[
                      const SizedBox(width: 8),
                      _planChip('PRO'),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  isAdmin
                      ? 'Full access — forever.'
                      : expiresAt != null
                          ? 'Your subscription expires on ${_fmtDate(expiresAt)}'
                          : 'Your subscription is active.',
                  style: GoogleFonts.dmSans(
                      fontSize: 12, color: Colors.white70, height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Membership management (rev 22) ─────────────────────────────────────
  // Rendered whenever the membership is ACTIVE. Shows the plan actually
  // bought, the expiry date, days passed / days remaining and a progress
  // bar across the membership window. No packages, no Subscribe button,
  // no renewal CTA — nothing here can charge coins again while Gold runs.

  Widget _buildMembershipManagement() {
    final startsAt = _status?['startsAt'] as DateTime?;
    final expiresAt = _status?['expiresAt'] as DateTime?;
    final monthsBought = (_status?['monthsBought'] as int?) ?? 0;
    final priceCoins = (_status?['priceCoins'] as int?) ?? 0;

    final now = DateTime.now();
    final totalDays = (startsAt != null && expiresAt != null)
        ? expiresAt.difference(startsAt).inDays
        : 0;
    final daysPassed = (startsAt != null)
        ? now.difference(startsAt).inDays.clamp(0, totalDays <= 0 ? 0 : totalDays)
        : 0;
    final daysLeft = (expiresAt != null)
        ? expiresAt.difference(now).inDays.clamp(0, 1 << 30)
        : null;
    final progress = (totalDays > 0 && startsAt != null)
        ? (daysPassed / totalDays).clamp(0.0, 1.0)
        : null;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _goldBorder.withValues(alpha: 0.55), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: AppConstants.goldColor.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFFF9E27D),
                      AppConstants.goldColor,
                      Color(0xFF8A6D1B)
                    ],
                  ),
                ),
                child: const Icon(Icons.workspace_premium_rounded,
                    size: 25, color: Colors.black),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'You are a Gold Member',
                      style: GoogleFonts.playfairDisplay(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: AppConstants.gold2Color,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Your membership is active — everything in Gold is unlocked.',
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5, color: Colors.white70, height: 1.35),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _managementRow(Icons.card_membership_rounded, 'Plan bought',
              monthsBought > 0 ? '$monthsBought months of Gold' : 'Shabdika Gold membership'),
          _managementRow(Icons.monetization_on_rounded, 'Paid with coins',
              priceCoins > 0 ? '$priceCoins coins' : '—'),
          _managementRow(Icons.event_available_rounded, 'Active since',
              startsAt != null ? _fmtDate(startsAt) : '—'),
          _managementRow(Icons.event_rounded, 'Expires on',
              expiresAt != null ? _fmtDate(expiresAt) : '—'),
          if (daysLeft != null)
            _managementRow(Icons.hourglass_bottom_rounded, 'Days remaining',
                daysLeft == 0 ? 'Last day' : '$daysLeft day${daysLeft == 1 ? '' : 's'} left'),
          if (totalDays > 0) ...[
            _managementRow(Icons.timeline_rounded, 'Days passed',
                '$daysPassed of $totalDays days'),
            const SizedBox(height: 12),
            // Progress bar across the membership window.
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      startsAt != null ? _fmtDate(startsAt) : '',
                      style: GoogleFonts.dmSans(
                          fontSize: 10, color: Colors.white38),
                    ),
                    Text(
                      'Gold active',
                      style: GoogleFonts.dmSans(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: AppConstants.gold2Color),
                    ),
                    Text(
                      expiresAt != null ? _fmtDate(expiresAt) : '',
                      style: GoogleFonts.dmSans(
                          fontSize: 10, color: Colors.white38),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    valueColor: const AlwaysStoppedAnimation<Color>(
                        AppConstants.goldColor),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: AppConstants.goldColor.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                const Icon(Icons.verified_user_rounded,
                    size: 17, color: AppConstants.gold2Color),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'You already have Gold — the plans and Subscribe button '
                    'are hidden while your membership is running.',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: Colors.white70, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _managementRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, size: 17, color: Colors.white38),
          const SizedBox(width: 9),
          Text(
            label,
            style: GoogleFonts.dmSans(fontSize: 12.5, color: Colors.white54),
          ),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: GoogleFonts.dmSans(
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminInfoBox() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(Icons.shield_rounded, color: Colors.white54, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'You are already an admin and have full access to all features.',
              style: GoogleFonts.dmSans(
                  fontSize: 12.5, color: Colors.white70, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  // ── Plans ────────────────────────────────────────────────────────────────

  Widget _buildPlansSection() {
    final plans = _plans ?? const <Map<String, dynamic>>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _isActive ? 'Choose an extension' : 'Choose your plan',
          style: GoogleFonts.playfairDisplay(
              fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white),
        ),
        const SizedBox(height: 10),
        if (plans.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(16),
              border:
                  Border.all(color: _goldBorder.withValues(alpha: 0.25)),
            ),
            child: Center(
              child: Text(
                'Plans are being set up — check back soon.',
                textAlign: TextAlign.center,
                style:
                    GoogleFonts.dmSans(fontSize: 12.5, color: Colors.white60),
              ),
            ),
          )
        else
          ...plans.map(_buildPlanCard),
      ],
    );
  }

  Widget _buildPlanCard(Map<String, dynamic> plan) {
    final title = plan['title']?.toString() ?? '';
    final months = plan['months'] as int? ?? 0;
    final priceCoins = plan['priceCoins'] as int? ?? 0;
    final badge = plan['badge']?.toString();
    final isBusy = _busyPlanId == plan['id'];
    final isHighlighted = badge != null && badge.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: _goldBorder.withValues(alpha: isHighlighted ? 0.75 : 0.3),
          width: isHighlighted ? 1.4 : 1,
        ),
        boxShadow: isHighlighted
            ? [
                BoxShadow(
                  color: AppConstants.goldColor.withValues(alpha: 0.12),
                  blurRadius: 16,
                  offset: const Offset(0, 5),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: GoogleFonts.dmSans(
                    fontSize: 15.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (badge != null && badge.isNotEmpty) _planChip(badge),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$months month${months == 1 ? '' : 's'} of Gold',
            style: GoogleFonts.dmSans(fontSize: 11.5, color: Colors.white54),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Icon(Icons.monetization_on_rounded,
                  color: AppConstants.gold2Color, size: 22),
              const SizedBox(width: 6),
              // Revision 1 — pricing is displayed in COINS ONLY.
              Text(
                '$priceCoins Coins',
                style: GoogleFonts.dmSans(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.gold2Color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.goldColor,
                foregroundColor: Colors.black,
                elevation: 0,
                disabledBackgroundColor:
                    AppConstants.goldColor.withValues(alpha: 0.5),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13)),
              ),
              onPressed: isBusy || _busyPlanId != null
                  ? null
                  : () => _purchase(plan),
              child: isBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: Colors.black),
                    )
                  : Text(
                      'Subscribe — $priceCoins Coins',
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5, fontWeight: FontWeight.bold),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _planChip(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
            colors: [Color(0xFFF9E27D), AppConstants.goldColor]),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label.toUpperCase(),
        style: GoogleFonts.dmSans(
          fontSize: 9.5,
          fontWeight: FontWeight.bold,
          color: Colors.black,
          letterSpacing: 0.6,
        ),
      ),
    );
  }

  // ── "Everything in Gold" benefits ────────────────────────────────────────

  Widget _buildBenefitsSection() {
    const benefits = [
      'Unlimited Bytes upload — no daily limit',
      'Unlimited DM messages — no 10-message cap, no 24-hour block',
      'Unlimited reposts & shares — no 15-per-day limits',
      'Exclusive Chat Rooms — join & create without restrictions',
      'Never auto-restricted for messaging, reposting or sharing',
      'Special Golden Badge on your profile',
      'Unlimited voice calls to your followers',
      'Unlimited Gold-to-Gold video calls',
      'Go live on Podcasts — host your own show',
      'Priority customer support',
    ];
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _goldBorder.withValues(alpha: 0.45), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Everything in Gold',
            style: GoogleFonts.dmSans(
              fontSize: 15.5,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 14),
          ...benefits.map(_buildBenefitRow),
        ],
      ),
    );
  }

  Widget _buildBenefitRow(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 19,
            height: 19,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppConstants.goldColor.withValues(alpha: 0.14),
              border: Border.all(
                  color: AppConstants.goldColor.withValues(alpha: 0.7),
                  width: 1.1),
            ),
            child: const Icon(Icons.check_rounded,
                size: 12, color: AppConstants.gold2Color),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              text,
              style: GoogleFonts.dmSans(
                  fontSize: 12.8, color: Colors.white, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

class _Footnote extends StatelessWidget {
  const _Footnote();

  @override
  Widget build(BuildContext context) {
    return Text(
      'Gold unlocks the Golden Badge, unlimited everything and Podcast hosting. Renew anytime — time always adds up in your favour.',
      textAlign: TextAlign.center,
      style: GoogleFonts.dmSans(fontSize: 11.5, color: Colors.white38, height: 1.5),
    );
  }
}
