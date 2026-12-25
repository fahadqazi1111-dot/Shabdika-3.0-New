// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/commerce_models.dart';
import '../models/post_model.dart';
import 'auth_service.dart';
import 'supabase_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Coin & Commerce Service
//
// Thin client over the DEPLOYED Shabdika 3.0 economy backend. Every money
// mutation goes through a SECURITY DEFINER RPC so balances can never be
// manipulated client-side:
//   • wallets / coin_ledger / coin_packs / coin_purchases   — the wallet
//   • send_gift(p_gift_id, p_target_type, p_target_id, …)    — gifting
//     (auto-dispatches to demo_send_gift while gateway_mode = demo)
//   • start_boost(p_package_id, p_target_type, p_target_id)  — boosting
//   • shop_list_product_wallet(…)                            — shop listing
//   • request_withdrawal(…) / withdrawals                    — payouts
//   • record_view(p_post_id)                                 — bite views
//   • get_daily_featured_post()                              — Post of the Day
//   • get_today_birthdays()                                  — birthday pills
//   • finance_public_config()                                — USD rate etc.
// ═══════════════════════════════════════════════════════════════════════════

class CoinService {
  CoinService._();
  static final CoinService instance = CoinService._();

  final SupabaseClient _sb = Supabase.instance.client;
  String? get currentUid => AuthService.instance.currentUid;

  // ── Public finance config (coin→USD rate, creator share, min withdrawal) ──
  double _coinToUsd = 0.0108;
  double get coinToUsd => _coinToUsd;
  double _minWithdrawalUsd = 10;
  double get minWithdrawalUsd => _minWithdrawalUsd;
  double _creatorSharePercent = 60;
  double get creatorSharePercent => _creatorSharePercent;
  bool _paymentsDemo = true;
  bool get paymentsDemo => _paymentsDemo;

  // ── USD → INR (rev 18): shown as "$X / ₹Y" everywhere money appears ──────
  // Seeded from the backend config, refreshed DAILY from Frankfurter's free
  // API. If a daily fetch fails, the last saved rate keeps being used — no
  // manual update is ever needed.
  double _usdInr = 88.0;
  double get usdInr => _usdInr;
  bool _fxRefreshedInFlight = false;

  /// "\$1.99 / ₹184.71" — the exact format every price in the coin store,
  /// wallet and earnings uses (USD first, INR after the slash).
  String usdTag(double usd, {int inrDecimals = 2}) {
    final inr = usd * _usdInr;
    return r'$' + '${usd.toStringAsFixed(2)} / ₹${inr.toStringAsFixed(inrDecimals)}';
  }

  /// Loads the public finance config so every price renders in USD / INR.
  Future<void> loadFinanceConfig() async {
    try {
      final res = await _sb.rpc('finance_public_config');
      if (res is Map) {
        _coinToUsd = _num(res['coin_to_usd'], fallback: 0.0108);
        _minWithdrawalUsd = _num(res['min_withdrawal_usd'], fallback: 10);
        _creatorSharePercent = _num(res['revenue_share_percent'], fallback: 60);
        _paymentsDemo = res['payments_demo_enabled'] == true;
        _usdInr = _num(res['usd_inr'], fallback: 88.0);
        _paymentMethods = res['payment_methods'] is Map
            ? Map<String, dynamic>.from(res['payment_methods'] as Map)
            : null;
      }
    } catch (e) {
      print('CoinService.loadFinanceConfig: $e');
    }
  }

  /// DAILY AUTO EXCHANGE RATE — fetches Frankfurter's USD→INR and pushes it
  /// to the backend. The server-side RPC throttles accepted updates to one
  /// per 20 hours and sanity-bounds the value; on ANY failure the last saved
  /// rate stays in place (both here and server-side). Fire-and-forget safe.
  Future<void> refreshFxRateIfStale() async {
    if (_fxRefreshedInFlight) return;
    _fxRefreshedInFlight = true;
    try {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 12);
      final req = await client
          .getUrl(Uri.parse('https://api.frankfurter.app/latest?from=USD&to=INR'))
          .timeout(const Duration(seconds: 15));
      final res = await req.close().timeout(const Duration(seconds: 15));
      final body = await res.transform(utf8.decoder).join();
      client.close();
      if (res.statusCode != 200) {
        print('CoinService.refreshFxRate: HTTP ${res.statusCode} — keeping '
            'the last saved rate ($_usdInr)');
        return;
      }
      final payload = jsonDecode(body) as Map<String, dynamic>;
      final rates = payload['rates'];
      if (rates is! Map || rates['INR'] is! num) {
        print('CoinService.refreshFxRate: unexpected payload — keeping the '
            'last saved rate ($_usdInr)');
        return;
      }
      final fetched = (rates['INR'] as num).toDouble();
      try {
        final rpc = await _sb.rpc('finance_refresh_fx_rate',
            params: {'p_payload': payload});
        if (rpc is Map && rpc['usd_inr'] != null) {
          _usdInr = _num(rpc['usd_inr'], fallback: fetched);
        } else {
          _usdInr = fetched; // server rejected oddly — trust the fresh fetch
        }
        print('CoinService.refreshFxRate: USD→INR = $_usdInr '
            '(as of ${payload['date']})');
      } catch (e) {
        // The RPC update failed (offline session etc.) — still use the
        // freshly fetched rate for THIS session; the saved one is untouched.
        _usdInr = fetched;
        print('CoinService.refreshFxRate: rpc failed, session-only rate '
            'applied: $e');
      }
    } catch (e) {
      // Network failed — keep the last saved rate, exactly as required.
      print('CoinService.refreshFxRate: fetch failed — keeping the last '
          'saved rate ($_usdInr): $e');
    } finally {
      _fxRefreshedInFlight = false;
    }
  }

  // Country → available payment methods from the finance config
  // (rendered by checkout surfaces once a real gateway is connected).
  Map<String, dynamic>? _paymentMethods;
  Map<String, dynamic>? get paymentMethods => _paymentMethods;

  // ─────────────────────────────────────────────────────────────────────────
  // WALLET
  // ─────────────────────────────────────────────────────────────────────────

  /// Loads the signed-in user's full economy snapshot
  /// (wallets + user_earnings + gifter_stats). Ensures the wallet row exists.
  Future<WalletSnapshot?> loadWallet() async {
    final uid = currentUid;
    if (uid == null) return null;
    try {
      await _sb.rpc('wallet_touch'); // ensure row + sweeps (best effort)
    } catch (_) {}
    try {
      final rows = await Future.wait([
        _sb.from('wallets').select().eq('uid', uid).maybeSingle(),
        _sb.from('user_earnings').select().eq('uid', uid).maybeSingle(),
        _sb.from('gifter_stats').select().eq('uid', uid).maybeSingle(),
      ]);
      final walletsRow = rows[0];
      if (walletsRow == null) return null;
      return WalletSnapshot.fromSupabase(
        Map<String, dynamic>.from(walletsRow as Map),
        rows[1] != null ? Map<String, dynamic>.from(rows[1] as Map) : null,
        gifterStatsRow:
            rows[2] != null ? Map<String, dynamic>.from(rows[2] as Map) : null,
      );
    } catch (e) {
      print('CoinService.loadWallet: $e');
      return null;
    }
  }

  /// Coin ledger for the signed-in user (newest first). rev 21: filtered by
  /// the CURRENT mode — demo mode shows only the is_demo rows, live mode
  /// shows only real rows, so demo and live histories never mix.
  Future<List<CoinTransactionItem>> loadCoinTransactions({int limit = 100}) async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('coin_ledger')
          .select()
          .eq('uid', uid)
          .eq('is_demo', _paymentsDemo)
          .order('created_at', ascending: false)
          .limit(limit);
      return rows.map(CoinTransactionItem.fromSupabase).toList();
    } catch (e) {
      print('CoinService.loadCoinTransactions: $e');
      return [];
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // COIN STORE — packs + purchase
  // ─────────────────────────────────────────────────────────────────────────

  /// Active coin packs, smallest first. Prices render in USD via
  /// [coinToUsd] (or the admin-set price_usd override).
  Future<List<CoinPackage>> loadCoinPackages() async {
    try {
      final rows = await _sb
          .from('coin_packs')
          .select()
          .eq('is_active', true)
          .order('sort', ascending: true);
      final list = rows
          .map((r) => CoinPackage.fromSupabase(r, coinToUsd: _coinToUsd))
          .toList();
      list.removeWhere((p) => p.coins <= 0);
      list.sort((a, b) => a.coins.compareTo(b.coins));
      return list;
    } catch (e) {
      print('CoinService.loadCoinPackages: $e');
      return [];
    }
  }

  /// Purchases a predefined pack. While the payment gateway runs in demo
  /// mode the server credits instantly (demo_purchase_coins_paid); with a
  /// real gateway the order lands in money_payments for admin settlement.
  /// Returns (balanceAfter, error) — error null on success. rev 21: the
  /// returned balance is the MODE-AWARE one (demo purchases credit
  /// demo_coins, so the demo wallet is what the user must see update).
  Future<(int?, String?)> purchaseCoins(String packId) async {
    try {
      await _sb.rpc('purchase_coins_paid', params: {
        'p_pack_id': packId,
        'p_pay_with': 'direct',
        'p_method': 'card',
        'p_country': null,
      });
      final wallet = await loadWallet();
      // Mode-aware: demo purchases credit demo_coins, so the demo wallet is
      // the number the user must see move after buying.
      return (wallet == null ? null : spendableBalanceOf(wallet), null);
    } catch (e) {
      return (null, _friendly(e, fallback: 'Could not complete the purchase'));
    }
  }

  // ───────────────────────────────────────────────────────────────────────
  // STORE PURCHASES (revision 1 — LIVE mode architecture)
  //
  // In LIVE mode coins are bought through Google Play Billing / Apple
  // StoreKit. The app records the intent server-side, then submits the
  // store purchase token for backend verification. Automated receipt
  // validation activates when the store credentials are configured; until
  // then verified purchases are credited by an admin.
  // ───────────────────────────────────────────────────────────────────────

  /// Records a store purchase intent. Returns
  /// {purchase_id, coins, platform, mode} or null on failure.
  Future<Map<String, dynamic>?> startStorePurchase(String packId,
      {String platform = 'android'}) async {
    try {
      final res = await _sb.rpc('coin_purchase_start', params: {
        'p_package_id': packId,
        'p_platform': platform,
      });
      return res is Map ? Map<String, dynamic>.from(res) : null;
    } catch (e) {
      print('CoinService.startStorePurchase: $e');
      return null;
    }
  }

  /// Submits the store purchase token (Play Billing / StoreKit receipt) for
  /// backend verification. Returns (ok, friendlyError).
  Future<(bool, String?)> submitStorePurchase(String purchaseId,
      String productId, String purchaseToken,
      {Map<String, dynamic>? raw}) async {
    try {
      await _sb.rpc('coin_purchase_submit', params: {
        'p_purchase_id': purchaseId,
        'p_product_id': productId,
        'p_purchase_token': purchaseToken,
        'p_raw': raw,
      });
      return (true, null);
    } catch (e) {
      return (false, _friendly(e, fallback: 'Could not submit the purchase'));
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // GIFTING
  // ─────────────────────────────────────────────────────────────────────────

  /// The wallet balance that server-side coin mutations ACTUALLY spend in
  /// the current gateway mode — demo payments debit `demo_coins`, a real
  /// gateway debits `coins`. Every client-side affordability gate must use
  /// this (raw `coinBalance` shows 0 for demo wallets and would block gifts
  /// the server would happily charge).
  int spendableBalanceOf(WalletSnapshot w) =>
      _paymentsDemo ? w.demoCoins : w.coinBalance;

  /// rev 21 — DISPLAY helpers. Every surface that renders a balance, an
  /// earnings figure or gifter progress must go through these so demo and
  /// live data can never bleed into each other's views.
  bool get isDemoMode => _paymentsDemo;

  /// The balance the user should SEE right now (mode-aware).
  int displayBalanceOf(WalletSnapshot? w) =>
      w == null ? 0 : (_paymentsDemo ? w.demoCoins : w.coinBalance);

  /// Mode-aware earnings figures (demo mode reads the demo_* aggregates).
  double displayEarningsUsd(WalletSnapshot? w) => w == null
      ? 0
      : (_paymentsDemo ? w.demoEarningsBalanceUsd : w.earningsBalanceUsd);
  double displayTotalEarningsUsd(WalletSnapshot? w) => w == null
      ? 0
      : (_paymentsDemo ? w.demoTotalEarningsUsd : w.totalEarningsUsd);
  int displayGiftsReceived(WalletSnapshot? w) => w == null
      ? 0
      : (_paymentsDemo ? w.demoGiftsReceived : w.totalGiftsReceived);
  int displayGifterPoints(WalletSnapshot? w) => w == null
      ? 0
      : (_paymentsDemo ? w.demoGifterPoints : w.gifterPoints);
  int displayGifterLevel(WalletSnapshot? w) => w == null
      ? 0
      : (_paymentsDemo ? w.demoGifterLevel : w.gifterLevel);

  /// Wallet + finance config in one call — gifting surfaces use this so the
  /// affordability gate always matches the server's gateway mode.
  Future<(WalletSnapshot?, int)> loadSpendableWallet() async {
    await loadFinanceConfig();
    final wallet = await loadWallet();
    if (wallet == null) return (null, 0);
    return (wallet, spendableBalanceOf(wallet));
  }

  /// Active gifts sorted for the picker (public.gifts, coin_price).
  Future<List<GiftItem>> loadGifts() async {
    try {
      final rows = await _sb
          .from('gifts')
          .select()
          .eq('is_active', true)
          .order('sort', ascending: true);
      final list = rows.map(GiftItem.fromSupabase).toList();
      list.sort((a, b) => a.coinCost.compareTo(b.coinCost));
      return list;
    } catch (e) {
      print('CoinService.loadGifts: $e');
      return [];
    }
  }

  /// Sends [gift] on a post/reel. The server handles the demo/real gateway
  /// split, the commission split, gifter points and the notification.
  /// Returns (creatorEarnedUsd, pointsAwarded, error).
  Future<(double?, int?, String?)> sendGift(
      String postId, GiftItem gift, {required bool isReel}) async {
    try {
      final res = await _sb.rpc('send_gift', params: {
        'p_gift_id': gift.id,
        'p_target_type': isReel ? 'reel' : 'post',
        'p_target_id': postId,
        'p_recipient_uid': null,
      });
      if (res is! Map) return (null, null, 'Unexpected server response');
      final earned = _num(res['recipient_share_usd']);
      final points = (res['points_awarded'] as num?)?.toInt() ?? 0;
      return (earned, points, null);
    } catch (e) {
      return (null, null, _friendly(e, fallback: 'Could not send the gift right now'));
    }
  }

  /// Gifts the user has RECEIVED (creator history, gift info embedded).
  /// rev 21: filtered by the CURRENT mode — demo gifts (is_demo=true) are
  /// only visible in demo mode and vice versa.
  Future<List<GiftReceivedItem>> loadReceivedGifts({int limit = 100}) async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('gift_events')
          .select('*, gifts(name, emoji)')
          .eq('recipient_uid', uid)
          .eq('is_demo', _paymentsDemo)
          .order('created_at', ascending: false)
          .limit(limit);
      return rows.map(GiftReceivedItem.fromSupabase).toList();
    } catch (e) {
      print('CoinService.loadReceivedGifts: $e');
      return [];
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // BOOSTING
  // ─────────────────────────────────────────────────────────────────────────

  /// Active boost plans (public.boost_packages: views + likes + days).
  Future<List<BoostPlan>> loadBoostPlans() async {
    try {
      final rows = await _sb
          .from('boost_packages')
          .select()
          .eq('is_active', true)
          .order('sort', ascending: true);
      final list = rows.map(BoostPlan.fromSupabase).toList();
      list.sort((a, b) => a.coinCost.compareTo(b.coinCost));
      return list;
    } catch (e) {
      print('CoinService.loadBoostPlans: $e');
      return [];
    }
  }

  /// Boosts [postId] with [plan] using wallet coins. The order is queued
  /// (status pending → admin activates → runs for the package's days).
  /// Returns (remainingBalance, error). rev 21: the remaining balance is
  /// mode-aware (a demo boost debits demo_coins).
  Future<(int?, String?)> boostPost(
      String postId, BoostPlan plan, {required bool isReel}) async {
    try {
      await _sb.rpc('start_boost', params: {
        'p_package_id': plan.id,
        'p_target_type': isReel ? 'reel' : 'post',
        'p_target_id': postId,
      });
      final wallet = await loadWallet();
      return (wallet == null ? null : spendableBalanceOf(wallet), null);
    } catch (e) {
      return (null, _friendly(e, fallback: 'Could not start the boost'));
    }
  }

  /// The boost campaign currently running for a post (null when none).
  Future<Map<String, dynamic>?> loadBoostCampaign(String postId) async {
    try {
      final res = await _sb.rpc('get_my_boost_campaign',
          params: {'p_post_id': postId});
      if (res is Map && (res['found'] == true || res.isNotEmpty)) {
        return Map<String, dynamic>.from(res);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // CREATOR EARNINGS + WITHDRAWALS
  // ─────────────────────────────────────────────────────────────────────────

  Future<List<WithdrawalRequest>> loadMyWithdrawals() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('withdrawals')
          .select()
          .eq('uid', uid)
          .order('created_at', ascending: false)
          .limit(50);
      return rows.map(WithdrawalRequest.fromSupabase).toList();
    } catch (e) {
      print('CoinService.loadMyWithdrawals: $e');
      return [];
    }
  }

  /// Requests a withdrawal (bank transfer — server-validated against the
  /// finance settings). The amount moves to pending immediately.
  /// Returns error (null = success).
  Future<String?> requestWithdrawal(
      double amountUsd, String method, String accountDetails,
      {String country = 'IN'}) async {
    try {
      await _sb.rpc('request_withdrawal', params: {
        'p_amount_usd': amountUsd,
        'p_method': method,
        'p_account_details': accountDetails,
        'p_country': country,
      });
      return null;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('Minimum withdrawal')) return msg;
      if (msg.contains('bank transfer')) {
        return 'Withdrawals are paid via bank transfer only';
      }
      if (msg.contains('Not enough available balance')) {
        return 'Not enough available balance for this amount';
      }
      return _friendly(e, fallback: 'Could not submit the withdrawal request');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHABDIKA SHOP
  // ─────────────────────────────────────────────────────────────────────────

  Future<List<ShopProduct>> loadShopProducts() async {
    try {
      final rows = await _sb
          .from('shop_products')
          .select()
          .eq('is_active', true)
          .order('created_at', ascending: false)
          .limit(200);
      return rows.map(ShopProduct.fromSupabase).toList();
    } catch (e) {
      print('CoinService.loadShopProducts: $e');
      return [];
    }
  }

  /// My own listings (including ones awaiting the listing window).
  Future<List<ShopProduct>> loadMyShopProducts() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('shop_products')
          .select()
          .eq('listed_by', uid)
          .order('created_at', ascending: false)
          .limit(100);
      return rows.map(ShopProduct.fromSupabase).toList();
    } catch (e) {
      print('CoinService.loadMyShopProducts: $e');
      return [];
    }
  }

  /// Uploads the product image and lists it. Charges the coin listing fee
  /// server-side (v3_settings.shop_listing_coins, default 100).
  /// Returns error (null = success).
  Future<String?> createShopProduct({
    required String title,
    required String storeName,
    String? description,
    required File image,
    required double price,
    required String currency,
    required String buyUrl,
  }) async {
    final uid = currentUid;
    if (uid == null) return 'Not signed in';
    try {
      String imageUrl = '';
      try {
        imageUrl = await SupabaseService.instance.uploadMedia(
          file: image,
          path: 'shop/products/$uid',
          bucket: 'post_media',
        );
      } catch (e) {
        print('CoinService.createShopProduct upload: $e');
      }
      final priceLabel =
          currency == 'USD' ? '\$${price.toStringAsFixed(2)}' : '₹${price.toStringAsFixed(0)}';
      await _sb.rpc('shop_list_product_wallet', params: {
        'p_title': title,
        'p_description': description,
        'p_price_label': priceLabel,
        'p_price_value': price,
        'p_image_url': imageUrl,
        'p_buy_url': buyUrl,
        'p_store_name': storeName,
        'p_currency': currency,
      });
      return null;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('Not enough coins') || msg.contains('coin')) {
        return 'Not enough coins for the listing fee';
      }
      if (msg.contains('Product link required')) {
        return 'Purchase link is required';
      }
      return _friendly(e, fallback: 'Could not list the product');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // FEED HELPERS — Post of the Day, birthdays, views, gifter levels
  // ─────────────────────────────────────────────────────────────────────────

  /// The Post of the Day (server-computed; pinned override respected).
  /// Returns (post, likesToday) or null when nothing is featured today.
  Future<(PostModel, int)?> getPostOfTheDay() async {
    try {
      final res = await _sb.rpc('get_daily_featured_post');
      if (res is! Map) return null;
      if (res['found'] != true) return null;
      final post = res['post'];
      if (post is Map && post.isNotEmpty) {
        final postMap = Map<String, dynamic>.from(post);
        final model = PostModel.fromSupabase(postMap);
        // The RPC exposes the featured-window like count as `likes_count`
        // (the post map itself repeats it as `day_likes`). Reading only the
        // top-level `day_likes` always yielded null, which pinned the card
        // at "0 likes today" even when likes existed.
        final likes = (res['likes_count'] as num?)?.toInt() ??
            (postMap['day_likes'] as num?)?.toInt() ??
            0;
        return (model, likes);
      }
      return null;
    } catch (e) {
      print('CoinService.getPostOfTheDay: $e');
      return null;
    }
  }

  /// Target ids of boost campaigns that are ACTIVE right now (admin-activated
  /// and not yet expired). The feed floats these to the top and tags them
  /// with the premium Sponsored badge.
  Future<Set<String>> getActiveBoostTargets() async {
    try {
      final res = await _sb.rpc('get_active_boost_targets');
      if (res is List) return res.map((e) => e.toString()).toSet();
      return <String>{};
    } catch (_) {
      return <String>{};
    }
  }

  /// UIDs celebrating a birthday today — feed pills + profile balloons
  /// (privacy-safe: only uids, never the raw date).
  Future<Set<String>> getBirthdayUids() async {
    try {
      final res = await _sb.rpc('get_today_birthdays');
      if (res is List) return res.map((e) => e.toString()).toSet();
      return <String>{};
    } catch (e) {
      print('CoinService.getBirthdayUids: $e');
      return <String>{};
    }
  }

  /// Records one view for [postId] (server-side daily per-viewer dedupe;
  /// also drives boost delivery goals).
  Future<void> recordPostView(String postId) async {
    try {
      await _sb.rpc('record_view', params: {'p_post_id': postId});
    } catch (_) {/* views are best-effort */}
  }

  /// The full gifter-level catalog (public.gifter_levels).
  Future<List<GifterLevel>> loadGifterLevels() async {
    try {
      final rows = await _sb.from('gifter_levels').select().order('level');
      return rows.map(GifterLevel.fromSupabase).toList();
    } catch (e) {
      print('CoinService.loadGifterLevels: $e');
      return [];
    }
  }

  /// The coin listing fee for the Shabdika Shop
  /// (v3_settings.shop_listing_coins, default 100).
  Future<int> loadShopListingFee() async {
    try {
      final row = await _sb
          .from('v3_settings')
          .select('value')
          .eq('key', 'shop_listing_coins')
          .maybeSingle();
      return int.tryParse(row?['value']?.toString() ?? '') ?? 100;
    } catch (_) {
      return 100;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // INTERNALS
  // ─────────────────────────────────────────────────────────────────────────

  static double _num(dynamic v, {double fallback = 0}) {
    if (v == null) return fallback;
    if (v is num) return v.toDouble();
    final parsed = double.tryParse(v.toString());
    return parsed ?? fallback;
  }

  String _friendly(Object e, {required String fallback}) {
    final msg = e.toString();
    if (msg.contains('Not enough coins') || msg.contains('demo coins')) {
      return 'Not enough coins in your wallet';
    }
    if (msg.contains('gift your own')) {
      return 'You cannot gift your own post';
    }
    if (msg.contains('own content') || msg.contains('promote your own')) {
      return 'You can only boost your own content';
    }
    if (msg.contains('active promotion')) {
      return 'This content already has an active promotion';
    }
    if (msg.contains('Content not found') || msg.contains('Gift not available') ||
        msg.contains('Package not available')) {
      return 'This content or item is no longer available';
    }
    return fallback;
  }
}
