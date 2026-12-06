// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE gift sheet (voice rooms + podcast stages)
//
// Same coin economy as post/reel gifting (CoinService catalog + wallet) but
// targeted at the people on stage. The sheet ALWAYS shows every host on
// stage as a pickable card (avatar + role badge) so the sender chooses
// exactly who receives the gift. After a successful send the sheet closes
// itself — the room-wide realtime stream plays the burst animation for
// everyone.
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
  String? _giftsError;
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
    try {
      final (wallet, spendable) =
          await CoinService.instance.loadSpendableWallet();
      final gifts = await CoinService.instance.loadGifts();
      if (!mounted) return;
      setState(() {
        _gifts = gifts;
        _giftsError = gifts.isEmpty
            ? 'No gifts are available right now — pull down to retry.'
            : null;
        if (wallet != null) _balance = spendable;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _giftsError =
          'Could not load the gift catalog. Check your connection and retry.');
    }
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
    // ── Success: refresh the balance, confirm, and close the sheet.
    final (wallet, spendable) =
        await CoinService.instance.loadSpendableWallet();
    if (!mounted) return;
    if (wallet != null) _balance = spendable;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          'Gift sent! ${gift.emoji} ${gift.name} → ${recipient.name}'),
      backgroundColor: AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.78),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(col),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 14),
                    _buildHostPicker(col),
                    const SizedBox(height: 14),
                    _buildGiftGrid(col),
                    if (_error != null) _buildErrorLine(col),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            _buildSendButton(col),
          ],
        ),
      ),
    );
  }

  // ── Header: gradient title + live coin balance ──────────────────────────
  Widget _buildHeader(AppColors col) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppConstants.inkColor.withValues(alpha: 0.9),
            const Color(0xFF8B1FC7).withValues(alpha: 0.85),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.card_giftcard_rounded,
                    color: AppConstants.goldColor, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Send a gift',
                  style: GoogleFonts.dmSans(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w900,
                      color: Colors.white),
                ),
              ),
              // Live coin balance chip.
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: AppConstants.goldColor,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.monetization_on_rounded,
                        size: 15, color: Color(0xFF3A2500)),
                    const SizedBox(width: 4),
                    Text('$_balance',
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF3A2500))),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            widget.voiceRoomId != null
                ? 'Pick who receives it — everyone on stage can be gifted.'
                : 'Pick a gift for the host.',
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.white.withValues(alpha: 0.78)),
          ),
        ],
      ),
    );
  }

  // ── Host picker: always visible, every host is selectable ───────────────
  Widget _buildHostPicker(AppColors col) {
    final single = widget.recipients.length == 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
              single ? 'GIFT RECEIVER' : 'WHO SHOULD RECEIVE THE GIFT?',
              style: GoogleFonts.dmSans(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                  color: col.muted)),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 102,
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
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: single ? 200 : 116,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: sel
                        ? AppConstants.goldColor.withValues(alpha: 0.15)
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
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: sel
                                      ? AppConstants.goldColor
                                      : Colors.transparent,
                                  width: 1.8),
                            ),
                            child: UserAvatar(
                                name: h.name, imageUrl: h.image, radius: 17),
                          ),
                          if (sel)
                            Positioned(
                              right: -3,
                              bottom: -3,
                              child: Container(
                                padding: const EdgeInsets.all(2.5),
                                decoration: const BoxDecoration(
                                  color: AppConstants.goldColor,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.check_rounded,
                                    size: 10, color: Color(0xFF3A2500)),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(h.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 11.5,
                              fontWeight:
                                  sel ? FontWeight.w900 : FontWeight.w700,
                              color: sel
                                  ? AppConstants.inkColor
                                  : col.text)),
                      const SizedBox(height: 3),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: h.isMain
                              ? AppConstants.goldColor.withValues(alpha: 0.2)
                              : col.inputFill,
                          borderRadius: BorderRadius.circular(8),
                          border: h.isMain
                              ? Border.all(
                                  color: AppConstants.goldColor
                                      .withValues(alpha: 0.5),
                                  width: 0.8)
                              : Border.all(color: col.border, width: 0.8),
                        ),
                        child: Text(
                          h.isMain
                              ? (h.roleLabel ?? 'Host')
                              : (h.roleLabel ?? 'Guest'),
                          style: GoogleFonts.dmSans(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: h.isMain
                                  ? AppConstants.goldColor
                                  : col.muted),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ── Gift grid ────────────────────────────────────────────────────────────
  Widget _buildGiftGrid(AppColors col) {
    if (_gifts == null && _giftsError == null) {
      return const Padding(
        padding: EdgeInsets.all(36),
        child: Center(
            child: CircularProgressIndicator(color: AppConstants.goldColor)),
      );
    }
    if (_giftsError != null && (_gifts == null || _gifts!.isEmpty)) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(Icons.card_giftcard_rounded,
                size: 34, color: col.muted.withValues(alpha: 0.6)),
            const SizedBox(height: 10),
            Text(_giftsError!,
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 12.5, fontWeight: FontWeight.w600,
                    color: col.muted)),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () {
                setState(() {
                  _gifts = null;
                  _giftsError = null;
                });
                _load();
              },
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text('Retry',
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    }
    final gifts = _gifts!;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 4, childAspectRatio: 0.78),
      itemCount: gifts.length,
      itemBuilder: (context, i) {
        final g = gifts[i];
        final sel = _selected?.id == g.id;
        final affordable = _balance >= g.coinCost;
        return GestureDetector(
          onTap: () => setState(() => _selected = g),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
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
              boxShadow: sel
                  ? [
                      BoxShadow(
                          color: AppConstants.goldColor.withValues(alpha: 0.3),
                          blurRadius: 10,
                          spreadRadius: 1)
                    ]
                  : null,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(g.emoji,
                    style: TextStyle(
                        fontSize: sel ? 32 : 30)),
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
                            color: affordable
                                ? AppConstants.goldColor
                                : Colors.redAccent)),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildErrorLine(AppColors col) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.redAccent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.redAccent.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded,
                size: 15, color: Colors.redAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_error!,
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.redAccent)),
            ),
          ],
        ),
      ),
    );
  }

  // ── Send button ──────────────────────────────────────────────────────────
  Widget _buildSendButton(AppColors col) {
    final canSend = _selected != null && _recipient != null && !_sending;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
        child: SizedBox(
          width: double.infinity,
          height: 50,
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: canSend
                  ? AppConstants.goldColor
                  : col.inputFill,
              foregroundColor: canSend
                  ? const Color(0xFF3A2500)
                  : col.muted,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(15)),
            ),
            onPressed: canSend ? _send : null,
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
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 14, fontWeight: FontWeight.w900),
                  ),
          ),
        ),
      ),
    );
  }
}
