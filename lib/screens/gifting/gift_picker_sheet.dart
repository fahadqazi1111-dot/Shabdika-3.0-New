// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/commerce_models.dart';
import '../../services/coin_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import 'not_enough_coins_dialog.dart';
import 'wallet_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Gift picker sheet
//
// Opened from the Gift button on every post / bite. Shows the coin balance,
// a premium grid of gifts and a one-tap send flow. After sending, the new
// balance + creator earnings + gifter level-up celebration are surfaced.
// ═══════════════════════════════════════════════════════════════════════════

class GiftPickerSheet extends StatefulWidget {
  final String postId;
  final String authorName;
  final bool isReel; // Shabdika 3.0 — reel gifts route as target_type 'reel'
  final int initialBalance;

  const GiftPickerSheet({
    super.key,
    required this.postId,
    required this.authorName,
    this.isReel = false,
    this.initialBalance = 0,
  });

  /// Opens the sheet and returns true when a gift was actually sent.
  static Future<bool> show(BuildContext context, String postId,
      {String authorName = 'this creator',
      bool isReel = false,
      int initialBalance = 0}) async {
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GiftPickerSheet(
        postId: postId,
        authorName: authorName,
        isReel: isReel,
        initialBalance: initialBalance,
      ),
    );
    return sent == true;
  }

  @override
  State<GiftPickerSheet> createState() => _GiftPickerSheetState();
}

class _GiftPickerSheetState extends State<GiftPickerSheet> {
  List<GiftItem>? _gifts;
  late int _balance;
  int _preSendLevel = 0;
  GiftItem? _selected;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _balance = widget.initialBalance;
    _load();
  }

  Future<void> _load() async {
    final gifts = await CoinService.instance.loadGifts();
    final (wallet, spendable) =
        await CoinService.instance.loadSpendableWallet();
    if (!mounted) return;
    setState(() {
      _gifts = gifts;
      if (wallet != null) {
        _balance = spendable;
        // rev 21 — demo mode tracks gifter progress in demo_gifter_*.
        _preSendLevel = CoinService.instance.displayGifterLevel(wallet);
      }
    });
  }

  /// Jump to the Coin Store, then refresh the balance when the user returns.
  Future<void> _openCoinStore() async {
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => const WalletScreen()));
    if (!mounted) return;
    final (wallet, spendable) =
        await CoinService.instance.loadSpendableWallet();
    if (!mounted) return;
    if (wallet != null) setState(() => _balance = spendable);
  }

  /// True when [error] is a server-side insufficient-balance rejection.
  bool _isInsufficientError(String error) =>
      error.toLowerCase().contains('not enough');

  Future<void> _send() async {
    final gift = _selected;
    if (gift == null || _sending) return;
    // Client-side affordability gate — never let a zero-balance wallet try
    // to send; offer the Coin Store straight away instead.
    if (_balance < gift.coinCost) {
      final go = await showNotEnoughCoinsDialog(context,
          balance: _balance,
          needed: gift.coinCost,
          giftLabel: '${gift.emoji} ${gift.name}');
      if (!mounted) return;
      if (go) await _openCoinStore();
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    final (_, _, error) = await CoinService.instance
        .sendGift(widget.postId, gift, isReel: widget.isReel);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _sending = false;
        _error = _isInsufficientError(error) ? null : error;
      });
      // Balance went stale between load and send — the server refused the
      // spend, so surface the Coin Store dialog.
      if (_isInsufficientError(error)) {
        final go = await showNotEnoughCoinsDialog(context,
            balance: _balance,
            needed: gift.coinCost,
            giftLabel: '${gift.emoji} ${gift.name}');
        if (!mounted) return;
        if (go) await _openCoinStore();
      }
      return;
    }
    // Refresh wallet — detect a gifter level-up for the celebration.
    final wallet = await CoinService.instance.loadWallet();
    // rev 21 — mode-aware level (demo mode reads demo_gifter_level).
    final newLevel = wallet == null
        ? _preSendLevel
        : CoinService.instance.displayGifterLevel(wallet);
    Navigator.of(context).pop(true);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          'Gift sent! ${gift.emoji} ${gift.name} → ${widget.authorName}'),
      backgroundColor: AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
    if (newLevel > _preSendLevel) _showLevelUp(newLevel);
  }

  Future<void> _showLevelUp(int level) async {
    // Fetch the deployed gifter-level catalog for the official name/emoji.
    final levels = await CoinService.instance.loadGifterLevels();
    GifterLevel? lvl;
    for (final l in levels) {
      if (l.level == level) lvl = l;
    }
    final name = lvl?.name ?? 'Level $level Gifter';
    final emoji = lvl?.emoji ?? '🏅';
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: AppConstants.goldColor, width: 1.5),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(emoji, style: const TextStyle(fontSize: 52)),
            const SizedBox(height: 12),
            Text('LEVEL UP!',
                style: GoogleFonts.dmSans(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppConstants.goldColor,
                    letterSpacing: 3)),
            const SizedBox(height: 6),
            Text('You are now a $name',
                textAlign: TextAlign.center,
                style: GoogleFonts.playfairDisplay(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
            const SizedBox(height: 18),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Keep spreading joy ✨',
                  style: GoogleFonts.dmSans(
                      color: AppConstants.goldColor,
                      fontWeight: FontWeight.bold)),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final mq = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(maxHeight: mq.size.height * 0.78),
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
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
            child: Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Send a Gift',
                          style: GoogleFonts.playfairDisplay(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: col.text)),
                      const SizedBox(height: 2),
                      Text('Appreciate ${widget.authorName} with a token of love',
                          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                    ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: AppConstants.goldColor.withOpacity(0.4)),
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
          const SizedBox(height: 8),
          Flexible(
            child: _gifts == null
                ? const Center(
                    child: Padding(
                        padding: EdgeInsets.all(32),
                        child: CircularProgressIndicator(color: AppConstants.goldColor)))
                : _gifts!.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text('Gifts are coming soon — stay tuned!',
                            style: GoogleFonts.dmSans(color: col.muted)))
                    : GridView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3, childAspectRatio: 0.92, crossAxisSpacing: 8, mainAxisSpacing: 8),
                        itemCount: _gifts!.length,
                        itemBuilder: (ctx, i) {
                          final g = _gifts![i];
                          final sel = _selected?.id == g.id;
                          final affordable = _balance >= g.coinCost;
                          return GestureDetector(
                            onTap: () => setState(() => _selected = g),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              decoration: BoxDecoration(
                                color: sel
                                    ? AppConstants.goldColor.withOpacity(0.14)
                                    : col.inputFill,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                    color: sel
                                        ? AppConstants.goldColor
                                        : col.border,
                                    width: sel ? 1.6 : 1),
                              ),
                              child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(g.emoji,
                                        style: TextStyle(
                                            fontSize: 30,
                                            color: affordable
                                                ? null
                                                : Colors.grey)),
                                    const SizedBox(height: 6),
                                    Text(g.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.dmSans(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: sel
                                                ? col.text
                                                : col.subtext)),
                                    const SizedBox(height: 3),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: AppConstants.goldColor
                                            .withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                        const Icon(Icons.monetization_on_rounded,
                                            size: 11, color: AppConstants.goldColor),
                                        const SizedBox(width: 3),
                                        Text('${g.coinCost}',
                                            style: GoogleFonts.dmSans(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.bold,
                                                color: col.text)),
                                      ]),
                                    ),
                                  ]),
                            ),
                          );
                        },
                      ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
              child: Text(_error!,
                  style: GoogleFonts.dmSans(fontSize: 12, color: Colors.redAccent)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
            child: SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _selected != null
                      ? AppConstants.goldColor
                      : col.inputFill,
                  foregroundColor:
                      _selected != null ? Colors.black : col.muted,
                  elevation: _selected != null ? 3 : 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: (_selected != null && !_sending) ? _send : null,
                icon: _sending
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.black))
                    : const Icon(Icons.card_giftcard_rounded, size: 20),
                label: Text(
                  _selected == null
                      ? 'Select a gift'
                      : 'Send ${_selected!.emoji} ${_selected!.name} — ${_selected!.coinCost} coins',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
