// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/commerce_models.dart';
import '../../services/coin_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/format_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Boost sheet (Meta-Ads-style promotion)
//
// Opened from the Boost button on your own posts / bites. Shows promotion
// plans (views + duration + coin cost), the estimated reach and a confirm
// flow that debits the wallet server-side. Boosted content is pinned towards
// the top of the feed and wears a premium "Sponsored" tag.
// ═══════════════════════════════════════════════════════════════════════════

class BoostSheet extends StatefulWidget {
  final String postId;
  final bool isReel;
  final int initialBalance;

  const BoostSheet({
    super.key,
    required this.postId,
    this.isReel = false,
    this.initialBalance = 0,
  });

  /// Returns true when the boost was started successfully.
  static Future<bool> show(BuildContext context, String postId,
      {bool isReel = false, int initialBalance = 0}) async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => BoostSheet(
        postId: postId,
        isReel: isReel,
        initialBalance: initialBalance,
      ),
    );
    return ok == true;
  }

  @override
  State<BoostSheet> createState() => _BoostSheetState();
}

class _BoostSheetState extends State<BoostSheet> {
  List<BoostPlan>? _plans;
  int _balance = 0;
  BoostPlan? _selected;
  bool _starting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _balance = widget.initialBalance;
    _load();
  }

  Future<void> _load() async {
    final plans = await CoinService.instance.loadBoostPlans();
    final wallet = await CoinService.instance.loadWallet();
    if (!mounted) return;
    setState(() {
      _plans = plans;
      _selected = plans.isNotEmpty ? plans.first : null;
      // rev 21 — mode-aware: a demo boost debits demo_coins.
      if (wallet != null) {
        _balance = CoinService.instance.spendableBalanceOf(wallet);
      }
    });
  }

  Future<void> _startBoost() async {
    final plan = _selected;
    if (plan == null || _starting) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    final (_, error) = await CoinService.instance
        .boostPost(widget.postId, plan, isReel: widget.isReel);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _starting = false;
        _error = error;
      });
      return;
    }
    Navigator.of(context).pop(true);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          '🚀 Boost submitted — ${plan.viewsTarget} views over ${plan.durationDays} ${plan.durationDays == 1 ? 'day' : 'days'}. It goes live once approved!'),
      backgroundColor: AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final kindLabel = widget.isReel ? 'Byte' : 'Post';
    return Container(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.82),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(height: 14),
        Container(
            width: 40,
            height: 4,
            decoration:
                BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2))),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
          child: Row(children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)]),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.rocket_launch_rounded,
                  color: Colors.white, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Boost $kindLabel',
                        style: GoogleFonts.playfairDisplay(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: col.text)),
                    Text('Promote to more readers — pay with coins',
                        style:
                            GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                  ]),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(99),
                border:
                    Border.all(color: AppConstants.goldColor.withOpacity(0.4)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.monetization_on_rounded,
                    size: 16, color: AppConstants.goldColor),
                const SizedBox(width: 5),
                Text('$_balance',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: col.text)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 14),
        Flexible(
          child: _plans == null
              ? const Center(
                  child: Padding(
                      padding: EdgeInsets.all(32),
                      child: CircularProgressIndicator(
                          color: AppConstants.goldColor)))
              : _plans!.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text('Boost plans are being set up — check back soon.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.dmSans(color: col.muted)))
                  : ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                      itemCount: _plans!.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (ctx, i) {
                        final p = _plans![i];
                        final sel = _selected?.id == p.id;
                        final affordable = _balance >= p.coinCost;
                        return GestureDetector(
                          onTap: () => setState(() => _selected = p),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: sel
                                  ? const Color(0xFF6A0DAD).withOpacity(0.07)
                                  : col.inputFill,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                  color: sel
                                      ? const Color(0xFF6A0DAD)
                                      : col.border,
                                  width: sel ? 1.6 : 1),
                            ),
                            child: Row(children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: sel
                                      ? const Color(0xFF6A0DAD)
                                      : col.border.withOpacity(0.5),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  Icons.visibility_rounded,
                                  color: sel ? Colors.white : col.muted,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(p.name,
                                          style: GoogleFonts.dmSans(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.bold,
                                              color: col.text)),
                                      const SizedBox(height: 3),
                                      Text(
                                          '${FormatUtil.formatCount(p.viewsTarget)} views${p.likesTarget > 0 ? ' • ${FormatUtil.formatCount(p.likesTarget)} likes' : ''} • ${p.durationDays} ${p.durationDays == 1 ? 'day' : 'days'}',
                                          style: GoogleFonts.dmSans(
                                              fontSize: 12, color: col.muted)),
                                    ]),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Row(children: [
                                    const Icon(Icons.monetization_on_rounded,
                                        size: 14, color: AppConstants.goldColor),
                                    const SizedBox(width: 3),
                                    Text('${p.coinCost}',
                                        style: GoogleFonts.dmSans(
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                            color: affordable
                                                ? col.text
                                                : Colors.redAccent)),
                                  ]),
                                  if (!affordable)
                                    Text('Not enough coins',
                                        style: GoogleFonts.dmSans(
                                            fontSize: 9.5,
                                            color: Colors.redAccent)),
                                ],
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                sel
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: sel
                                    ? const Color(0xFF6A0DAD)
                                    : col.border,
                                size: 22,
                              ),
                            ]),
                          ),
                        );
                      },
                    ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
            child: Text(_error!,
                style: GoogleFonts.dmSans(fontSize: 12, color: Colors.redAccent)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          child: Column(children: [
            Text(
              'Boosted ${widget.isReel ? 'bites' : 'posts'} are promoted for extra reach — the team activates your boost right after submission and it runs for the full duration.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: (_selected != null &&
                          _balance >= (_selected?.coinCost ?? 1 << 31))
                      ? const Color(0xFF6A0DAD)
                      : col.inputFill,
                  foregroundColor: (_selected != null &&
                          _balance >= (_selected?.coinCost ?? 1 << 31))
                      ? Colors.white
                      : col.muted,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: (_selected != null &&
                        !_starting &&
                        _balance >= (_selected?.coinCost ?? 1 << 31))
                    ? _startBoost
                    : null,
                icon: _starting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.rocket_launch_rounded, size: 20),
                label: Text(
                  _selected == null
                      ? 'Select a plan'
                      : 'Boost with ${_selected!.coinCost} coins',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}
