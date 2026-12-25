// ignore_for_file: avoid_print

import '../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — commerce models
//
// These models map EXACTLY onto the deployed Shabdika 3.0 economy backend
// (wallets / coin_ledger / coin_packs / gifts / gift_events / boost_packages /
// boost_orders / shop_products / user_earnings / withdrawals / gifter_stats).
// All money mutations run through SECURITY DEFINER RPCs (send_gift,
// start_boost, purchase_coins_paid, shop_list_product_wallet,
// request_withdrawal, …) — the client never writes balances directly.
// ═══════════════════════════════════════════════════════════════════════════

/// A gift that can be sent on any post or bite (public.gifts).
class GiftItem {
  final String id;
  final String name;
  final String emoji;
  final int coinCost; // gifts.coin_price
  final String? animation;
  final bool isActive;
  final int sortOrder;

  const GiftItem({
    required this.id,
    required this.name,
    required this.emoji,
    required this.coinCost,
    this.animation,
    this.isActive = true,
    this.sortOrder = 0,
  });

  factory GiftItem.fromSupabase(Map<String, dynamic> d) => GiftItem(
        id: d['id'].toString(),
        name: d['name'] ?? 'Gift',
        emoji: d['emoji'] ?? '🎁',
        coinCost: d['coin_price'] as int? ?? 0,
        animation: d['animation']?.toString(),
        isActive: d['is_active'] as bool? ?? true,
        sortOrder: d['sort'] as int? ?? 0,
      );

  GiftItem copyWith({
    String? id,
    String? name,
    String? emoji,
    int? coinCost,
    String? animation,
    bool? isActive,
    int? sortOrder,
  }) =>
      GiftItem(
        id: id ?? this.id,
        name: name ?? this.name,
        emoji: emoji ?? this.emoji,
        coinCost: coinCost ?? this.coinCost,
        animation: animation ?? this.animation,
        isActive: isActive ?? this.isActive,
        sortOrder: sortOrder ?? this.sortOrder,
      );
}

/// A predefined coin pack (public.coin_packs — id is a text key like
/// 'coins_100'). Users can ONLY buy these — custom amounts are impossible.
/// Prices are always displayed in USD: either the admin-set price_usd or the
/// pack's coin value converted through the finance_coin_to_usd rate.
class CoinPackage {
  final String id;
  final int coins;
  final double inrPrice;
  final double priceUsd; // admin override; 0 = derive from coin rate
  final bool isActive;
  final int sortOrder;

  /// The coin→USD rate used when no explicit USD price is set.
  final double coinToUsd;

  const CoinPackage({
    required this.id,
    required this.coins,
    required this.inrPrice,
    required this.priceUsd,
    this.isActive = true,
    this.sortOrder = 0,
    this.coinToUsd = 0.0108,
  });

  /// Display price in USD (never INR): admin override wins, otherwise the
  /// pack is priced at coins × coin_to_usd.
  double get displayPriceUsd =>
      priceUsd > 0 ? priceUsd : (coins * coinToUsd);

  factory CoinPackage.fromSupabase(Map<String, dynamic> d,
      {double coinToUsd = 0.0108}) =>
      CoinPackage(
        id: d['id']?.toString() ?? '',
        coins: d['coins'] as int? ?? 0,
        inrPrice: _num(d['inr_price']),
        priceUsd: _num(d['price_usd']),
        isActive: d['is_active'] as bool? ?? true,
        sortOrder: d['sort'] as int? ?? 0,
        coinToUsd: coinToUsd,
      );

  static double _num(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }
}

/// A boosting plan (public.boost_packages — views + likes + days for coins).
class BoostPlan {
  final String id;
  final String name;
  final int viewsTarget; // boost_packages.views
  final int likesTarget; // boost_packages.likes
  final int durationDays; // boost_packages.days
  final int coinCost;
  final bool isActive;
  final int sortOrder;

  const BoostPlan({
    required this.id,
    required this.name,
    required this.viewsTarget,
    required this.likesTarget,
    required this.durationDays,
    required this.coinCost,
    this.isActive = true,
    this.sortOrder = 0,
  });

  factory BoostPlan.fromSupabase(Map<String, dynamic> d) {
    final views = d['views'] as int? ?? 0;
    final days = d['days'] as int? ?? 1;
    return BoostPlan(
      id: d['id'].toString(),
      name: d['name']?.toString() ?? 'Boost $views views · $days days',
      viewsTarget: views,
      likesTarget: d['likes'] as int? ?? 0,
      durationDays: days,
      coinCost: d['coins'] as int? ?? 0,
      isActive: d['is_active'] as bool? ?? true,
      sortOrder: d['sort'] as int? ?? 0,
    );
  }
}

/// The signed-in user's full economy snapshot
/// (public.wallets + public.user_earnings + public.gifter_stats).
///
/// rev 21 — DEMO/LIVE SEPARATION: every aggregate exists twice. The `coin*`
/// and `gifter*` fields are the LIVE columns; the `demo*` fields mirror the
/// same numbers for demo mode (user_earnings.demo_*, wallets.demo_coins).
/// Surfaces render whichever side matches the CURRENT payments mode (see
/// CoinService.displayBalanceOf / displayEarningsOf) — demo data can never
/// show up in live mode and vice versa.
class WalletSnapshot {
  final int coinBalance; // wallets.coins (LIVE)
  final int demoCoins; // wallets.demo_coins (DEMO)
  final int lifetimePurchased;
  final int lifetimeEarned;
  final double earningsBalanceUsd; // user_earnings.available_balance_usd (LIVE)
  final double totalEarningsUsd; // user_earnings.total_earned_usd (LIVE)
  final int totalGiftsReceived; // user_earnings.total_gifts_received (LIVE)
  // rev 21 — demo aggregates (user_earnings.demo_*)
  final double demoEarningsBalanceUsd;
  final double demoTotalEarningsUsd;
  final int demoGiftsReceived;
  final double revenueSharePercent; // creator share of gift USD value
  final int gifterLevel; // gifter_stats.gifter_level (LIVE)
  final String? gifterLevelName;
  final int gifterPoints; // gifter_stats.gifter_points (LIVE)
  final int demoGifterLevel;
  final int demoGifterPoints;

  const WalletSnapshot({
    required this.coinBalance,
    this.demoCoins = 0,
    this.lifetimePurchased = 0,
    this.lifetimeEarned = 0,
    required this.earningsBalanceUsd,
    required this.totalEarningsUsd,
    required this.totalGiftsReceived,
    this.demoEarningsBalanceUsd = 0,
    this.demoTotalEarningsUsd = 0,
    this.demoGiftsReceived = 0,
    this.revenueSharePercent = 60,
    this.gifterLevel = 0,
    this.gifterLevelName,
    this.gifterPoints = 0,
    this.demoGifterLevel = 0,
    this.demoGifterPoints = 0,
  });

  factory WalletSnapshot.fromSupabase(
      Map<String, dynamic> walletsRow, Map<String, dynamic>? earningsRow,
      {Map<String, dynamic>? gifterStatsRow}) {
    return WalletSnapshot(
      coinBalance: walletsRow['coins'] as int? ?? 0,
      demoCoins: walletsRow['demo_coins'] as int? ?? 0,
      lifetimePurchased: walletsRow['lifetime_purchased'] as int? ?? 0,
      lifetimeEarned: walletsRow['lifetime_earned'] as int? ?? 0,
      earningsBalanceUsd:
          _num(earningsRow?['available_balance_usd']),
      totalEarningsUsd: _num(earningsRow?['total_earned_usd']),
      totalGiftsReceived: earningsRow?['total_gifts_received'] as int? ?? 0,
      demoEarningsBalanceUsd:
          _num(earningsRow?['demo_available_balance_usd']),
      demoTotalEarningsUsd: _num(earningsRow?['demo_total_earned_usd']),
      demoGiftsReceived:
          earningsRow?['demo_total_gifts_received'] as int? ?? 0,
      revenueSharePercent:
          _num(earningsRow?['revenue_share_percent']) == 0
              ? 60
              : _num(earningsRow?['revenue_share_percent']),
      gifterLevel: gifterStatsRow?['gifter_level'] as int? ?? 0,
      gifterLevelName: gifterStatsRow?['level_name']?.toString(),
      gifterPoints: gifterStatsRow?['gifter_points'] as int? ?? 0,
      demoGifterLevel: gifterStatsRow?['demo_gifter_level'] as int? ?? 0,
      demoGifterPoints: gifterStatsRow?['demo_gifter_points'] as int? ?? 0,
    );
  }

  static double _num(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }
}

/// One row of the coin ledger (public.coin_ledger — every coin movement).
class CoinTransactionItem {
  final String id;
  final int amount; // + credit / − debit (coin_ledger.delta)
  final String kind;
  final String? note;
  final bool isDemo;
  final DateTime createdAt;

  const CoinTransactionItem({
    required this.id,
    required this.amount,
    required this.kind,
    this.note,
    this.isDemo = false,
    required this.createdAt,
  });

  factory CoinTransactionItem.fromSupabase(Map<String, dynamic> d) =>
      CoinTransactionItem(
        id: d['id'].toString(),
        amount: d['delta'] as int? ?? 0,
        kind: d['kind'] ?? 'unknown',
        note: d['note']?.toString(),
        isDemo: d['is_demo'] == true,
        createdAt: TimeUtil.parseSupabaseTs(d['created_at']),
      );
}

/// A gift the user RECEIVED (public.gift_events joined with public.gifts).
class GiftReceivedItem {
  final String id;
  final String giftName;
  final String giftEmoji;
  final int coinCost;
  final String senderUid;
  final String? senderName;
  final String? postId;
  final double creatorEarnedUsd; // gift_events.recipient_share_usd
  final DateTime createdAt;

  const GiftReceivedItem({
    required this.id,
    required this.giftName,
    required this.giftEmoji,
    required this.coinCost,
    required this.senderUid,
    this.senderName,
    this.postId,
    required this.creatorEarnedUsd,
    required this.createdAt,
  });

  factory GiftReceivedItem.fromSupabase(Map<String, dynamic> d) {
    final gift = d['gifts'] is Map ? d['gifts'] as Map<String, dynamic> : null;
    return GiftReceivedItem(
      id: d['id'].toString(),
      giftName: gift?['name']?.toString() ?? 'Gift',
      giftEmoji: gift?['emoji']?.toString() ?? '🎁',
      coinCost: d['coins'] as int? ?? 0,
      senderUid: d['sender_uid'] ?? '',
      senderName: d['sender_name']?.toString(),
      postId: d['target_id']?.toString(),
      creatorEarnedUsd: WalletSnapshot._num(d['recipient_share_usd']),
      createdAt: TimeUtil.parseSupabaseTs(d['created_at']),
    );
  }
}

/// A creator withdrawal request (public.withdrawals).
class WithdrawalRequest {
  final String id;
  final String userUid;
  final double amountUsd;
  final String currency;
  final double localAmount;
  final String method; // bank_transfer
  final String accountDetails;
  final String status; // pending | paid | rejected
  final String? adminNote;
  final DateTime createdAt;
  final DateTime? processedAt;

  const WithdrawalRequest({
    required this.id,
    required this.userUid,
    required this.amountUsd,
    required this.currency,
    required this.localAmount,
    required this.method,
    required this.accountDetails,
    required this.status,
    this.adminNote,
    required this.createdAt,
    this.processedAt,
  });

  factory WithdrawalRequest.fromSupabase(Map<String, dynamic> d) =>
      WithdrawalRequest(
        id: d['id'].toString(),
        userUid: d['uid'] ?? '',
        amountUsd: WalletSnapshot._num(d['amount_usd']),
        currency: d['currency']?.toString() ?? 'USD',
        localAmount: WalletSnapshot._num(d['local_amount']),
        method: d['method']?.toString() ?? 'bank_transfer',
        accountDetails: d['account_details']?.toString() ?? '',
        status: d['status']?.toString() ?? 'pending',
        adminNote: d['admin_note']?.toString(),
        createdAt: TimeUtil.parseSupabaseTs(d['created_at']),
        processedAt: d['processed_at'] != null
            ? TimeUtil.parseSupabaseTs(d['processed_at'])
            : null,
      );
}

/// A product listed in the Shabdika Shop (public.shop_products).
class ShopProduct {
  final String id;
  final String? listedBy;
  final String storeName;
  final String title;
  final String? description;
  final String? imageUrl;
  final String? priceLabel;
  final double priceValue;
  final String currency; // USD | INR
  final String buyUrl;
  final bool isSoldOut;
  final bool isActive;
  final DateTime createdAt;

  const ShopProduct({
    required this.id,
    this.listedBy,
    required this.storeName,
    required this.title,
    this.description,
    this.imageUrl,
    this.priceLabel,
    required this.priceValue,
    required this.currency,
    required this.buyUrl,
    this.isSoldOut = false,
    this.isActive = true,
    required this.createdAt,
  });

  factory ShopProduct.fromSupabase(Map<String, dynamic> d) => ShopProduct(
        id: d['id'].toString(),
        listedBy: d['listed_by']?.toString(),
        storeName: d['store_name']?.toString() ?? '',
        title: d['title']?.toString() ?? 'Product',
        description: d['description']?.toString(),
        imageUrl: (d['image_url'] ?? '').toString().isEmpty
            ? null
            : d['image_url'].toString(),
        priceLabel: d['price_label']?.toString(),
        priceValue: WalletSnapshot._num(d['price_value']),
        currency: d['currency']?.toString() ?? 'INR',
        buyUrl: d['buy_url']?.toString() ?? '',
        isSoldOut: d['is_sold_out'] == true,
        isActive: d['is_active'] == true,
        createdAt: TimeUtil.parseSupabaseTs(d['created_at']),
      );

  /// Price shown on the card: the seller's label when present (e.g. "₹1,299"),
  /// otherwise a formatted value with the currency symbol.
  String get priceText {
    if (priceLabel != null && priceLabel!.trim().isNotEmpty) return priceLabel!;
    final symbol = currency == 'USD' ? '\$' : '₹';
    final v = priceValue.toStringAsFixed(
        priceValue.truncateToDouble() == priceValue ? 0 : 2);
    return '$symbol$v';
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Gifter levels (public.gifter_levels + public.gifter_stats).
// Levels are maintained server-side by finance_award_gifter_points — the
// client only renders what the server computes.
// ═══════════════════════════════════════════════════════════════════════════

class GifterLevel {
  final int level;
  final String name;
  final String emoji;
  final int minPoints;
  final String colorHex;

  const GifterLevel({
    required this.level,
    required this.name,
    required this.emoji,
    required this.minPoints,
    required this.colorHex,
  });

  factory GifterLevel.fromSupabase(Map<String, dynamic> d) => GifterLevel(
        level: d['level'] as int? ?? 0,
        name: d['name']?.toString() ?? 'Gifter',
        emoji: d['emoji']?.toString() ?? '🎁',
        minPoints: d['min_points'] as int? ?? 0,
        colorHex: d['color']?.toString() ?? '#D4AF37',
      );

  /// The next level the user is climbing towards (null at max level).
  GifterLevel? nextOf(List<GifterLevel> all) {
    for (final l in all) {
      if (l.level == level + 1) return l;
    }
    return null;
  }
}
