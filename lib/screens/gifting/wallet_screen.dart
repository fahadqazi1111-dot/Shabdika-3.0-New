// ignore_for_file: use_build_context_synchronously

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../../models/commerce_models.dart';
import '../../services/coin_service.dart';
import '../../services/store_iap_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/format_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Wallet & Earnings
//
// Two tabs, backed by the deployed economy tables:
//   • Wallet   — wallets.coins balance, buy coins (predefined coin_packs,
//                USD prices), the coin_ledger history and the gifter-level
//                card (gifter_stats + gifter_levels).
//   • Earnings — user_earnings (USD): gifts received (gift_events), lifetime
//                totals, available withdrawal balance, withdrawal history
//                and the bank-transfer request form.
// ═══════════════════════════════════════════════════════════════════════════

class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);

  double _minWithdrawalUsd = 10; // refreshed from the finance config
  double _creatorSharePercent = 60;

  WalletSnapshot? _wallet;
  List<CoinTransactionItem>? _coinTx;
  List<GiftReceivedItem>? _receivedGifts;
  List<WithdrawalRequest>? _withdrawals;
  List<CoinPackage>? _packages;
  List<GifterLevel> _gifterLevels = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await CoinService.instance.loadFinanceConfig();
    // Rev 18 — the wallet opening is a second daily-refresh trigger: if the
    // rate has not been refreshed in the last 20h, fetch it in the background
    // (failures keep the last saved rate) and re-render with fresh INR.
    unawaited(CoinService.instance
        .refreshFxRateIfStale()
        .then((_) {
          if (mounted) setState(() {});
        }));
    final results = await Future.wait([
      CoinService.instance.loadWallet(),
      CoinService.instance.loadCoinTransactions(),
      CoinService.instance.loadReceivedGifts(),
      CoinService.instance.loadMyWithdrawals(),
      CoinService.instance.loadCoinPackages(),
      CoinService.instance.loadGifterLevels(),
    ]);
    if (!mounted) return;
    setState(() {
      _wallet = results[0] as WalletSnapshot?;
      _coinTx = results[1] as List<CoinTransactionItem>;
      _receivedGifts = results[2] as List<GiftReceivedItem>;
      _withdrawals = results[3] as List<WithdrawalRequest>;
      _packages = results[4] as List<CoinPackage>;
      _gifterLevels = results[5] as List<GifterLevel>;
      _minWithdrawalUsd = CoinService.instance.minWithdrawalUsd;
      _creatorSharePercent = CoinService.instance.creatorSharePercent;
      _loading = false;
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

  // ── BUY COINS ──────────────────────────────────────────────────────────────

  void _openBuySheet() {
    if (_packages == null || _packages!.isEmpty) {
      _toast('Coin packages are being set up — check back soon.', error: true);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BuyCoinsSheet(
        packages: _packages!,
        onPurchased: _load,
      ),
    );
  }

  // ── WITHDRAW ───────────────────────────────────────────────────────────────

  void _openWithdrawSheet() {
    // rev 21 — demo mode: the earnings shown are DEMO earnings; real payouts
    // are impossible from test data, so the sheet is never opened in demo.
    if (CoinService.instance.isDemoMode) return;
    final available = CoinService.instance.displayEarningsUsd(_wallet);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _WithdrawSheet(
        availableUsd: available,
        minUsd: _minWithdrawalUsd,
        onRequested: _load,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: col.bg,
        appBar: AppBar(
          backgroundColor: col.bg,
          elevation: 0,
          title: Text('Wallet & Earnings',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 21, fontWeight: FontWeight.bold, color: col.text)),
          bottom: TabBar(
            controller: _tabs,
            labelColor: col.text,
            unselectedLabelColor: col.muted,
            indicatorColor: AppConstants.goldColor,
            labelStyle:
                GoogleFonts.dmSans(fontSize: 13.5, fontWeight: FontWeight.bold),
            tabs: const [Tab(text: 'Wallet'), Tab(text: 'Earnings')],
          ),
        ),
        body: _loading
            ? const Center(
                child: CircularProgressIndicator(color: AppConstants.goldColor))
            : RefreshIndicator(
                color: AppConstants.goldColor,
                onRefresh: _load,
                child: TabBarView(
                  controller: _tabs,
                  children: [_buildWalletTab(col), _buildEarningsTab(col)],
                ),
              ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // WALLET TAB
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildWalletTab(AppColors col) {
    final w = _wallet;
    final cs = CoinService.instance;
    final isDemo = cs.isDemoMode;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        // rev 21 — DEMO banner: this wallet shows TEST data while the admin
        // runs the payment gateway in demo mode. Never shown in live mode.
        if (isDemo)
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFF6A0DAD).withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: const Color(0xFF6A0DAD).withValues(alpha: 0.45)),
            ),
            child: Row(children: [
              const Icon(Icons.science_rounded,
                  color: Color(0xFF6A0DAD), size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                    'Demo mode — coins and earnings here are test data and reset when the app goes live.',
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5,
                        height: 1.35,
                        color: const Color(0xFF6A0DAD))),
              ),
            ]),
          ),
        // Balance card
        Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(
                  color: AppConstants.inkColor.withOpacity(0.25),
                  blurRadius: 16,
                  offset: const Offset(0, 6)),
            ],
          ),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Icon(Icons.account_balance_wallet_rounded,
                      color: Colors.white70, size: 18),
                  const SizedBox(width: 8),
                  Text(isDemo ? 'SHABDIKA COINS · DEMO' : 'SHABDIKA COINS',
                      style: GoogleFonts.dmSans(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.white70,
                          letterSpacing: 2)),
                ]),
                const SizedBox(height: 10),
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  const Icon(Icons.monetization_on_rounded,
                      color: AppConstants.gold2Color, size: 34),
                  const SizedBox(width: 10),
                  // rev 21 — mode-aware: demo purchases credit the DEMO
                  // wallet, so demo mode must render demo_coins (the number
                  // that actually moves when the user buys).
                  Text('${cs.displayBalanceOf(w)}',
                      style: GoogleFonts.playfairDisplay(
                          fontSize: 40,
                          fontWeight: FontWeight.bold,
                          color: Colors.white)),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('coins',
                        style: GoogleFonts.dmSans(
                            fontSize: 14, color: Colors.white70)),
                  ),
                ]),
                const SizedBox(height: 4),
                Text(
                    '1 coin ≈ \$${CoinService.instance.coinToUsd.toStringAsFixed(4)} '
                        '/ ₹${(CoinService.instance.coinToUsd * CoinService.instance.usdInr).toStringAsFixed(4)} '
                        '— all prices shown in USD / INR',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: Colors.white60)),
              ]),
        ),
        const SizedBox(height: 14),

        // Buy coins CTA
        SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.goldColor,
              foregroundColor: Colors.black,
              elevation: 3,
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            onPressed: _openBuySheet,
            icon: const Icon(Icons.add_shopping_cart_rounded, size: 20),
            label: Text('Buy Coins',
                style:
                    GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.bold)),
          ),
        ),
        const SizedBox(height: 18),

        // Gifter level card
        _buildGifterLevelCard(col),
        const SizedBox(height: 18),

        // Transactions
        Text('Coin Activity',
            style: GoogleFonts.playfairDisplay(
                fontSize: 17, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        if (_coinTx == null)
          const Center(child: CircularProgressIndicator(color: AppConstants.goldColor))
        else if (_coinTx!.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
                color: col.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: col.border)),
            child: Center(
                child: Text('No coin activity yet — buy coins or receive gifts to get started',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted))),
          )
        else
          ..._coinTx!.map((tx) => _buildCoinTxRow(col, tx)),
      ],
    );
  }

  Widget _buildGifterLevelCard(AppColors col) {
    final cs = CoinService.instance;
    // rev 21 — demo mode tracks gifter progress separately (demo_gifter_*),
    // so the card renders whichever side matches the current mode.
    final level = cs.displayGifterLevel(_wallet);
    final points = cs.displayGifterPoints(_wallet);
    GifterLevel? current;
    GifterLevel? next;
    for (final l in _gifterLevels) {
      if (l.level == level) current = l;
      if (l.level == level + 1) next = l;
    }
    final progress = current == null
        ? (next == null || next.minPoints <= 0)
            ? 0.0
            : (points / next.minPoints).clamp(0.0, 1.0)
        : (next == null)
            ? 1.0
            : (points / next.minPoints).clamp(0.0, 1.0);

    final Color levelColor = () {
      final hex = current?.colorHex.replaceAll('#', '');
      if (hex == null || hex.length != 6) return AppConstants.goldColor;
      try {
        return Color(int.parse('FF$hex', radix: 16));
      } catch (_) {
        return AppConstants.goldColor;
      }
    }();

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: levelColor.withOpacity(0.55), width: 1.2),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(current?.emoji ?? '🎁', style: const TextStyle(fontSize: 30)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(current?.name ?? 'New Gifter',
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
              const SizedBox(height: 2),
              Text('$points gifter points so far',
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [levelColor, levelColor.withOpacity(0.75)]),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text('LVL $level',
                style: GoogleFonts.dmSans(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.black)),
          ),
        ]),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 7,
            backgroundColor: col.border,
            valueColor: AlwaysStoppedAnimation(levelColor),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          next == null
              ? (current == null
                  ? 'Send gifts to start climbing the gifter levels'
                  : 'Maximum level reached — you are a Shabdika legend!')
              : '${(next.minPoints - points).clamp(0, 1 << 31)} more points to ${next.emoji} ${next.name}',
          style: GoogleFonts.dmSans(fontSize: 11, color: col.subtext),
        ),
      ]),
    );
  }

  Widget _buildCoinTxRow(AppColors col, CoinTransactionItem tx) {
    final credit = tx.amount >= 0;
    final (icon, title) = switch (tx.kind) {
      'purchase' => (Icons.add_shopping_cart_rounded, 'Purchased coins'),
      'gift_sent' => (Icons.card_giftcard_rounded, 'Gift sent'),
      'gift_received' => (Icons.redeem_rounded, 'Gift received'),
      'boost_spent' => (Icons.rocket_launch_rounded, 'Boost'),
      'shop_listing' => (Icons.storefront_rounded, 'Shop listing fee'),
      'admin_grant' => (Icons.admin_panel_settings_rounded, 'Admin grant'),
      'gold' => (Icons.workspace_premium_rounded, 'Gold membership'),
      _ => (Icons.circle, 'Coins'),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: credit
                ? Colors.green.withOpacity(0.12)
                : Colors.redAccent.withOpacity(0.10),
            shape: BoxShape.circle,
          ),
          child: Icon(icon,
              size: 17, color: credit ? Colors.green : Colors.redAccent),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: GoogleFonts.dmSans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            if (tx.note != null && tx.note!.isNotEmpty)
              Text(tx.note!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          ]),
        ),
        Text('${credit ? '+' : ''}${tx.amount}',
            style: GoogleFonts.dmSans(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: credit ? Colors.green : Colors.redAccent)),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // EARNINGS TAB
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildEarningsTab(AppColors col) {
    final w = _wallet;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        // Earnings hero
        Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF2E7D32), Color(0xFF43A047)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(
                  color: Colors.green.withOpacity(0.25),
                  blurRadius: 16,
                  offset: const Offset(0, 6)),
            ],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.paid_rounded, color: Colors.white70, size: 18),
              const SizedBox(width: 8),
              Text('CREATOR EARNINGS',
                  style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.white70,
                      letterSpacing: 2)),
            ]),
            const SizedBox(height: 10),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                  CoinService.instance
                      .usdTag(CoinService.instance.displayEarningsUsd(w)),
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 34,
                      fontWeight: FontWeight.bold,
                      color: Colors.white)),
            ),
            const SizedBox(height: 2),
            Text(
                CoinService.instance.isDemoMode
                    ? 'demo earnings • test data — withdrawals unlock in LIVE mode'
                    : 'available to withdraw • you keep ${_creatorSharePercent.toStringAsFixed(0)}% of every gift',
                style: GoogleFonts.dmSans(fontSize: 12, color: Colors.white70)),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                  child: _earnStat('Total Gifts',
                      '${CoinService.instance.displayGiftsReceived(w)}')),
              const SizedBox(width: 10),
              Expanded(
                  child: _earnStat('Lifetime',
                      CoinService.instance
                          .usdTag(CoinService.instance.displayTotalEarningsUsd(w)))),
            ]),
          ]),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              elevation: 3,
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            // rev 21 — withdrawals only in LIVE mode; demo earnings are test
            // data and can never be paid out.
            onPressed: !CoinService.instance.isDemoMode &&
                    CoinService.instance.displayEarningsUsd(w) >=
                        _minWithdrawalUsd
                ? _openWithdrawSheet
                : null,
            icon: const Icon(Icons.request_quote_rounded, size: 20),
            label: Text('Request Withdrawal',
                style:
                    GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.bold)),
          ),
        ),
        if (CoinService.instance.isDemoMode)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'Demo mode — withdrawals unlock once the app goes live.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          )
        else if (CoinService.instance.displayEarningsUsd(w) <
            _minWithdrawalUsd)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'Minimum withdrawal is ${CoinService.instance.usdTag(_minWithdrawalUsd)} — keep earning!',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          ),
        const SizedBox(height: 18),

        // Gifts received
        Text('Gifts Received',
            style: GoogleFonts.playfairDisplay(
                fontSize: 17, fontWeight: FontWeight.bold, color: col.text)),
        const SizedBox(height: 10),
        if (_receivedGifts == null)
          const Center(child: CircularProgressIndicator(color: AppConstants.goldColor))
        else if (_receivedGifts!.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
                color: col.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: col.border)),
            child: Center(
                child: Text(
                    'No gifts yet — keep publishing and your audience will shower you with love!',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted))),
          )
        else
          ..._receivedGifts!.take(30).map((g) => _buildGiftRow(col, g)),
        const SizedBox(height: 18),

        // Withdrawal history
        if (_withdrawals != null && _withdrawals!.isNotEmpty) ...[
          Text('Withdrawal Requests',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 17, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 10),
          ..._withdrawals!.map((wd) => _buildWithdrawalRow(col, wd)),
          const SizedBox(height: 18),
        ],
      ],
    );
  }

  Widget _earnStat(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.14),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: GoogleFonts.dmSans(fontSize: 10.5, color: Colors.white70)),
        const SizedBox(height: 2),
        Text(value,
            style: GoogleFonts.dmSans(
                fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white)),
      ]),
    );
  }

  Widget _buildGiftRow(AppColors col, GiftReceivedItem g) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Text(g.giftEmoji, style: const TextStyle(fontSize: 24)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${g.giftName} from ${g.senderName ?? 'a reader'}',
                style: GoogleFonts.dmSans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            Text('${g.coinCost} coins',
                style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          ]),
        ),
        Text('+${CoinService.instance.usdTag(g.creatorEarnedUsd)}',
            style: GoogleFonts.dmSans(
                fontSize: 13, fontWeight: FontWeight.bold, color: Colors.green)),
      ]),
    );
  }

  Widget _buildWithdrawalRow(AppColors col, WithdrawalRequest wd) {
    Color statusColor;
    String statusLabel;
    switch (wd.status) {
      case 'pending':
        statusColor = Colors.orange;
        statusLabel = 'Pending review';
      case 'paid':
        statusColor = Colors.green;
        statusLabel = 'Paid';
      case 'rejected':
        statusColor = Colors.redAccent;
        statusLabel = 'Rejected';
      default:
        statusColor = Colors.blueGrey;
        statusLabel = wd.status;
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: statusColor.withOpacity(0.12),
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.request_quote_rounded, size: 17, color: statusColor),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                '\$${wd.amountUsd.toStringAsFixed(2)}${wd.localAmount > 0 ? ' (${wd.currency} ${wd.localAmount.toStringAsFixed(0)})' : ''}',
                style: GoogleFonts.dmSans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            Text(statusLabel,
                style: GoogleFonts.dmSans(fontSize: 11, color: statusColor)),
            if (wd.adminNote != null && wd.adminNote!.isNotEmpty)
              Text('Note: ${wd.adminNote}',
                  style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
          ]),
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BUY COINS SHEET — predefined packs only (USD prices)
// ═══════════════════════════════════════════════════════════════════════════

class _BuyCoinsSheet extends StatefulWidget {
  final List<CoinPackage> packages;
  final VoidCallback onPurchased;

  const _BuyCoinsSheet({required this.packages, required this.onPurchased});

  @override
  State<_BuyCoinsSheet> createState() => _BuyCoinsSheetState();
}

class _BuyCoinsSheetState extends State<_BuyCoinsSheet> {
  CoinPackage? _selected;
  bool _purchasing = false;
  String? _error;

  // Revision 11 — REAL in-app purchases. Live mode queries the actual store
  // (Google Play Billing / App Store) for every pack; only packs the store
  // sells are shown, at the store's OWN localized price.
  final Map<String, ProductDetails> _storeProducts = {};
  bool _iapLoading = false;
  bool _iapAvailable = false;

  bool get _demoMode => CoinService.instance.paymentsDemo;

  /// Buy button enabled when: not mid-purchase AND a pack is selected AND
  /// (demo mode OR the store sells the selected pack).
  bool get _canPressBuy =>
      !_purchasing &&
      _selected != null &&
      (_demoMode || _storeProducts.containsKey(_selected!.id));

  @override
  void initState() {
    super.initState();
    _selected =
        widget.packages.length > 1 ? widget.packages[1] : widget.packages.first;
    if (!_demoMode) _initStore();
  }

  Future<void> _initStore() async {
    setState(() => _iapLoading = true);
    final ids = widget.packages.map((p) => p.id).toSet();
    final products = await StoreIapService.instance.loadStoreProducts(ids);
    if (!mounted) return;
    setState(() {
      _storeProducts.addAll(products);
      _iapAvailable =
          StoreIapService.instance.available && products.isNotEmpty;
      _iapLoading = false;
      // Keep the selection when the store sells it; else fall back to the
      // first store product (or none when the store is empty).
      if (_selected != null && !_storeProducts.containsKey(_selected!.id)) {
        final available = widget.packages
            .where((p) => _storeProducts.containsKey(p.id))
            .toList();
        _selected = available.isNotEmpty ? available.first : null;
      }
    });
  }

  Future<void> _purchase() async {
    final pkg = _selected;
    if (pkg == null || _purchasing) return;
    setState(() {
      _purchasing = true;
      _error = null;
    });
    final (balance, error) = await CoinService.instance.purchaseCoins(pkg.id);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _purchasing = false;
        _error = error;
      });
      return;
    }
    Navigator.of(context).pop();
    widget.onPurchased();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          '${pkg.coins} coins added to your wallet${balance != null ? ' — balance $balance' : ''}!'),
      backgroundColor: Colors.green,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  /// Revision 11 — REAL store checkout (Google Play Billing / App Store).
  /// The token is verified server-side (coin-iap-verify Edge Function) and
  /// coins are credited only after the store confirms the payment.
  Future<void> _purchaseStore() async {
    final pkg = _selected;
    final product = _storeProducts[pkg?.id];
    if (pkg == null || product == null || _purchasing) return;
    setState(() {
      _purchasing = true;
      _error = null;
    });
    final result = await StoreIapService.instance.buyPack(product, pkg.id);
    if (!mounted) return;
    if (result.ok) {
      Navigator.of(context).pop();
      widget.onPurchased();
      final msg = result.pendingVerification
          ? '${pkg.coins} coins purchased — they will be credited after '
              'store verification.'
          : '${pkg.coins} coins added to your wallet${result.balance != null ? ' — balance ${result.balance}' : ''}!';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor: Colors.green,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
    } else if (result.canceled) {
      setState(() => _purchasing = false);
    } else {
      setState(() {
        _purchasing = false;
        _error = result.error ?? 'Purchase failed';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    // Shabdika 3.0 revision 1 — the coin store runs in DEMO or LIVE mode.
    // Demo: instant demo credit, no real money. LIVE (revision 11): REAL
    // Google Play Billing / App Store checkout — the store decides the
    // localized price and the receipt is verified server-side before coins
    // are credited.
    final demoMode = _demoMode;
    // Live mode shows ONLY packs the store actually sells.
    final visiblePackages = demoMode
        ? widget.packages
        : widget.packages.where((p) => _storeProducts.containsKey(p.id)).toList();
    return Container(
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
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
                      borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 14),
            Text('Buy Coins',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            Text(
                demoMode
                    ? 'Choose a pack — coin amounts are fixed, prices shown in USD'
                    : 'Real ${Platform.isIOS ? 'App Store' : 'Google Play'} payment — prices from the store',
                style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
            const SizedBox(height: 16),
            if (!demoMode && _iapLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (!demoMode && !_iapAvailable)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Row(children: [
                  Icon(Icons.storefront_rounded, size: 22, color: col.muted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Store products are being set up — coin packs will '
                      'appear here as soon as they are live on '
                      '${Platform.isIOS ? 'the App Store' : 'Google Play'}.',
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5, color: col.muted, height: 1.45),
                    ),
                  ),
                ]),
              )
            else
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.42),
              child: ListView(
                shrinkWrap: true,
                children: [
                  ...visiblePackages.map((p) {
                    final sel = _selected?.id == p.id;
                    final storeProduct = _storeProducts[p.id];
                    return GestureDetector(
                      onTap: () => setState(() => _selected = p),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 14),
                        decoration: BoxDecoration(
                          color: sel
                              ? AppConstants.goldColor.withOpacity(0.12)
                              : col.inputFill,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: sel ? AppConstants.goldColor : col.border,
                              width: sel ? 1.6 : 1),
                        ),
                        child: Row(children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(colors: [
                                AppConstants.goldColor,
                                AppConstants.gold2Color
                              ]),
                            ),
                            child: const Icon(Icons.monetization_on_rounded,
                                color: Colors.white, size: 24),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${p.coins} Coins',
                                      style: GoogleFonts.dmSans(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.bold,
                                          color: col.text)),
                                  Text(
                                      '≈ ${CoinService.instance.usdTag(p.coins * CoinService.instance.coinToUsd)} value',
                                      style: GoogleFonts.dmSans(
                                          fontSize: 10.5, color: col.muted)),
                                ]),
                          ),
                          Text(
                              demoMode
                                  ? CoinService.instance
                                      .usdTag(p.displayPriceUsd)
                                  : (storeProduct?.price ?? '—'),
                              style: GoogleFonts.playfairDisplay(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: sel
                                      ? AppConstants.goldColor
                                      : col.text)),
                          const SizedBox(width: 8),
                          Icon(
                            sel
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: sel
                                ? AppConstants.goldColor
                                : col.border,
                            size: 22,
                          ),
                        ]),
                      ),
                    );
                  }),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!,
                    style: GoogleFonts.dmSans(
                        fontSize: 12, color: Colors.redAccent)),
              ),
            if (!demoMode && _iapAvailable)
              // LIVE mode — REAL store billing is wired (revision 11).
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: AppConstants.goldColor.withValues(alpha: 0.45)),
                ),
                child: Row(children: [
                  const Icon(Icons.verified_user_rounded,
                      size: 20, color: AppConstants.goldColor),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Secure ${Platform.isIOS ? 'App Store' : 'Google Play'} '
                      'payment — coins are credited automatically after the '
                      'store confirms your purchase.',
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5,
                          color: col.text,
                          height: 1.4,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ]),
              ),
            if (demoMode)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Icon(Icons.science_outlined,
                      size: 14, color: col.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Demo purchase — no real money is charged while the store is in demo mode.',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: col.muted),
                    ),
                  ),
                ]),
              ),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: demoMode || _iapAvailable
                      ? AppConstants.goldColor
                      : AppConstants.goldColor.withValues(alpha: 0.45),
                  foregroundColor: Colors.black,
                  elevation: 3,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: _canPressBuy
                    ? (demoMode ? _purchase : _purchaseStore)
                    : null,
                icon: _purchasing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.black))
                    : Icon(demoMode
                        ? Icons.payment_rounded
                        : Icons.storefront_rounded,
                        size: 20),
                label: Text(
                  !demoMode && !_iapAvailable
                      ? 'Store products being set up'
                      : _selected == null
                          ? 'Select a pack'
                          : demoMode
                              ? 'Pay ${CoinService.instance.usdTag(_selected!.displayPriceUsd)} — get ${_selected!.coins} coins'
                              : 'Pay ${_storeProducts[_selected!.id]?.price ?? '—'} — get ${_selected!.coins} coins',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ),
          ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// WITHDRAW SHEET — bank transfer (server-validated), country-aware payout
// ═══════════════════════════════════════════════════════════════════════════

class _WithdrawSheet extends StatefulWidget {
  final double availableUsd;
  final double minUsd;
  final VoidCallback onRequested;

  const _WithdrawSheet(
      {required this.availableUsd,
      required this.minUsd,
      required this.onRequested});

  @override
  State<_WithdrawSheet> createState() => _WithdrawSheetState();
}

class _WithdrawSheetState extends State<_WithdrawSheet> {
  final _amountCtrl = TextEditingController();
  final _detailsCtrl = TextEditingController();
  String _country = 'IN'; // PK | IN | BD
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _detailsCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = double.tryParse(_amountCtrl.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter a valid amount');
      return;
    }
    if (_detailsCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Enter your bank account details');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final error = await CoinService.instance.requestWithdrawal(
        amount, 'bank_transfer', _detailsCtrl.text.trim(),
        country: _country);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _submitting = false;
        _error = error;
      });
      return;
    }
    Navigator.of(context).pop();
    widget.onRequested();
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text(
          'Withdrawal request submitted — the team will review it shortly.'),
      backgroundColor: Colors.green,
      behavior: SnackBarBehavior.floating,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.fromLTRB(24, 14, 24, 28),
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
                        borderRadius: BorderRadius.circular(2))),
              ),
              const SizedBox(height: 14),
              Text('Request Withdrawal',
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
              Text(
                  'Available: ${CoinService.instance.usdTag(widget.availableUsd)} '
                  '(minimum ${CoinService.instance.usdTag(widget.minUsd)})',
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
              const SizedBox(height: 16),
              TextField(
                controller: _amountCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                style: GoogleFonts.dmSans(color: col.text),
                decoration: InputDecoration(
                  labelText: 'Amount (USD)',
                  prefixText: '\$ ',
                  labelStyle: GoogleFonts.dmSans(color: col.muted),
                ),
              ),
              const SizedBox(height: 6),
              Text('Payout country',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: col.subtext)),
              const SizedBox(height: 4),
              Row(children: [
                for (final c in const [('IN', 'India ₹'), ('PK', 'Pakistan ₨'), ('BD', 'Bangladesh ৳')])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(c.$2),
                      selected: _country == c.$1,
                      onSelected: (_) => setState(() => _country = c.$1),
                    ),
                  ),
              ]),
              const SizedBox(height: 10),
              TextField(
                controller: _detailsCtrl,
                maxLines: 2,
                style: GoogleFonts.dmSans(color: col.text),
                decoration: InputDecoration(
                  labelText: 'Bank account details',
                  hintText: 'Account holder, account number, bank, IFSC/IBAN',
                  labelStyle: GoogleFonts.dmSans(color: col.muted),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!,
                      style: GoogleFonts.dmSans(
                          fontSize: 12, color: Colors.redAccent)),
                ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                  ),
                  onPressed: _submitting ? null : _submit,
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.send_rounded, size: 18),
                  label: Text('Submit Request',
                      style:
                          GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Payouts are made via bank transfer. Your balance moves to "pending" while the team processes the request and is refunded automatically if rejected.',
                style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
              ),
            ]),
      ),
    );
  }
}
