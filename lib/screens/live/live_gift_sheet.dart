// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE gift sheet
//
// Same coin economy as post/reel gifting (CoinService catalog + wallet) but
// targeted at a live host. After sending, the room's realtime comment stream
// picks the gift event up and plays the animation for everyone.
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/commerce_models.dart';
import '../../models/live_session_models.dart';
import '../../services/coin_service.dart';
import '../../services/live_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';
import '../gifting/not_enough_coins_dialog.dart';
import '../gifting/wallet_screen.dart';

class LiveGiftSheet extends StatefulWidget {
  final List<LiveHost> recipients;
  final int initialBalance;

  /// Podcast rooms pass [sessionId] (a live_sessions id). AUDIO voice rooms
  /// pass [voiceRoomId] (a live_rooms id) instead — the send goes through the
  /// voice-room RPC and the gift event broadcasts to the whole room.
  final String? sessionId;
  final String? voiceRoomId;

  const LiveGiftSheet({
    super.key,
    required this.recipients,
    this.sessionId,
    this.voiceRoomId,
    this.initialBalance = 0,
  });

  @override
  State<LiveGiftSheet> createState() => _LiveGiftSheetState();
}

class _LiveGiftSheetState extends State<LiveGiftSheet> {
  List<GiftItem>? _gifts;
  late int _balance;
  LiveHost? _recipient;
  GiftItem? _selected;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _balance = widget.initialBalance;
    _recipient = widget.recipients.isNotEmpty ? widget.recipients.first : null;
    _load();
  }

  Future<void> _load() async {
    final gifts = await CoinService.instance.loadGifts();
    final wallet = await CoinService.instance.loadWallet();
    if (!mounted) return;
    setState(() {
      _gifts = gifts;
      if (wallet != null) _balance = wallet.coinBalance;
    });
  }

  /// Jump to the Coin Store, then refresh the balance when the user returns.
  Future<void> _openCoinStore() async {
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => const WalletScreen()));
    if (!mounted) return;
    final wallet = await CoinService.instance.loadWallet();
    if (!mounted) return;
    if (wallet != null) setState(() => _balance = wallet.coinBalance);
  }

  /// True when [error] is a server-side insufficient-balance rejection.
  bool _isInsufficientError(String error) =>
      error.toLowerCase().contains('not enough');

  Future<void> _send() async {
    final gift = _selected;
    final recipient = _recipient;
    if (gift == null || recipient == null || _sending) return;
    // Client-side affordability gate — a zero-balance wallet never reaches
    // the server; the Coin Store is offered straight away instead.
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
    final (_, error) = widget.voiceRoomId != null
        ? await LiveService.instance
            .sendRoomGift(widget.voiceRoomId!, gift, recipient.uid)
        : await LiveService.instance
            .sendGift(widget.sessionId ?? '', gift, recipient.uid);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _sending = false;
        _error = _isInsufficientError(error) ? null : error;
      });
      // Balance went stale between load and send — offer the Coin Store.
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
    final wallet = await CoinService.instance.loadWallet();
    if (!mounted) return;
    if (wallet != null) setState(() => _balance = wallet.coinBalance);
    setState(() => _sending = false);
    _selected = null;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          'Gift sent! ${gift.emoji} ${gift.name} → ${recipient.name}'),
      backgroundColor: AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.72),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(width: 16),
                Icon(Icons.card_giftcard_rounded,
                    color: AppConstants.goldColor, size: 20),
                const SizedBox(width: 8),
                Text('Send a gift to the hosts',
                    style: GoogleFonts.dmSans(
                        fontSize: 15, fontWeight: FontWeight.w800)),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.monetization_on_rounded,
                          size: 14, color: AppConstants.goldColor),
                      const SizedBox(width: 4),
                      Text('$_balance',
                          style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: AppConstants.goldColor)),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
              ],
            ),
            const SizedBox(height: 10),
            // Recipient chips.
            if (widget.recipients.length > 1)
              SizedBox(
                height: 56,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: widget.recipients.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, i) {
                    final h = widget.recipients[i];
                    final sel = _recipient?.uid == h.uid;
                    return GestureDetector(
                      onTap: () => setState(() => _recipient = h),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 6),
                        decoration: BoxDecoration(
                          color: sel
                              ? AppConstants.inkColor.withValues(alpha: 0.14)
                              : col.inputFill,
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(
                              color: sel
                                  ? AppConstants.inkColor
                                  : col.border,
                              width: 1.2),
                        ),
                        child: Row(
                          children: [
                            UserAvatar(name: h.name, imageUrl: h.image, radius: 15),
                            const SizedBox(width: 7),
                            Text(h.name,
                                style: GoogleFonts.dmSans(
                                    fontSize: 12.5,
                                    fontWeight: sel
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: sel ? AppConstants.inkColor : col.text)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            const SizedBox(height: 8),
            // Gift grid.
            Flexible(
              child: _gifts == null
                  ? const Center(
                      child: CircularProgressIndicator(
                          color: AppConstants.goldColor))
                  : GridView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 4, childAspectRatio: 0.82),
                      itemCount: _gifts!.length,
                      itemBuilder: (context, i) {
                        final g = _gifts![i];
                        final sel = _selected?.id == g.id;
                        return GestureDetector(
                          onTap: () => setState(() => _selected = g),
                          child: Container(
                            margin: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: sel
                                  ? AppConstants.goldColor.withValues(alpha: 0.16)
                                  : col.inputFill,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                  color: sel
                                      ? AppConstants.goldColor
                                      : Colors.transparent,
                                  width: 1.4),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(g.emoji,
                                    style: const TextStyle(fontSize: 30)),
                                const SizedBox(height: 4),
                                Text(g.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.dmSans(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700)),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.monetization_on_rounded,
                                        size: 11, color: AppConstants.goldColor),
                                    const SizedBox(width: 2),
                                    Text('${g.coinCost}',
                                        style: GoogleFonts.dmSans(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: AppConstants.goldColor)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(_error!,
                    style:
                        GoogleFonts.dmSans(fontSize: 12, color: Colors.redAccent)),
              ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: const Color(0xFF3A2500),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed:
                        (_sending || _selected == null || _recipient == null)
                            ? null
                            : _send,
                    child: _sending
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Color(0xFF3A2500)))
                        : Text(
                            _selected == null
                                ? 'Choose a gift'
                                : 'Send ${_selected!.emoji} ${_selected!.name} to ${_recipient!.name}',
                            style: GoogleFonts.dmSans(
                                fontSize: 14, fontWeight: FontWeight.w800),
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
