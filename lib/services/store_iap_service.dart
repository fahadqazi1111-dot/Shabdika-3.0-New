// ignore_for_file: use_build_context_synchronously

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'coin_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — StoreIapService (revision 11 — REAL in-app purchases)
//
// The client engine that turns a coin pack into a REAL Google Play Billing /
// Apple StoreKit checkout:
//
//   1. coin_purchase_start (pack → server intent row, coins locked server-side)
//   2. buyConsumable → the OS store sheet (real money, real localized price)
//   3. purchaseStream delivers the store token / App Store receipt
//   4. coin_purchase_submit stores the token
//   5. coin-iap-verify Edge Function VERIFIES the receipt against the store
//      (Apple verifyReceipt / Google Play Developer API) and credits coins
//      via the service-role-only coin_iap_credit RPC — idempotent, so a
//      tampered client can never self-credit and a retried call can never
//      double-credit.
//
// Android note: verification needs the GOOGLE_SERVICE_ACCOUNT_JSON Edge
// Function secret (Play Console service account). Until it is configured the
// purchase stays `verifying` and is credited by an admin — the result is
// reported with [IapResult.pendingVerification] = true.
// ═══════════════════════════════════════════════════════════════════════════

class IapResult {
  final bool ok;
  final String? error;
  final int? coinsCredited;
  final int? balance;

  /// True when the store purchase SUCCEEDED but automatic verification is
  /// not wired yet (Android service account missing) — coins land after the
  /// admin verifies, so the message should be reassuring, not an error.
  final bool pendingVerification;

  /// True when the user dismissed the store sheet.
  final bool canceled;

  const IapResult({
    required this.ok,
    this.error,
    this.coinsCredited,
    this.balance,
    this.pendingVerification = false,
    this.canceled = false,
  });

  static const IapResult canceledResult =
      IapResult(ok: false, canceled: true);
}

class StoreIapService {
  StoreIapService._();
  static final StoreIapService instance = StoreIapService._();

  final InAppPurchase _iap = InAppPurchase.instance;
  final SupabaseClient _sb = Supabase.instance.client;

  StreamSubscription<List<PurchaseDetails>>? _sub;
  bool _inited = false;
  bool _available = false;

  // purchase intent (server row) per product currently being bought
  final Map<String, Map<String, dynamic>> _intentByProduct = {};
  // completer per product — the buyPack() future completes on stream events
  final Map<String, Completer<IapResult>> _buyers = {};

  bool get available => _available;

  /// Idempotent init: store availability check + purchase stream listener.
  /// After init, retries any purchases that were verified-but-never-credited
  /// (e.g. the app was killed before the server answered) — issue #2.
  Future<bool> ensureInit() async {
    if (_inited) return _available;
    _inited = true;
    try {
      _available = await _iap.isAvailable();
      if (_available) {
        _sub = _iap.purchaseStream.listen(
          _onPurchaseUpdates,
          onDone: () => _sub = null,
          onError: (e) => debugPrint('StoreIapService stream error: $e'),
        );
      }
    } catch (e) {
      debugPrint('StoreIapService.init: $e');
      _available = false;
    }
    // fire-and-forget: re-run server verification for unfinished purchases
    retryUnfinishedPurchases();
    return _available;
  }

  /// Asks the server to re-verify purchases stuck in 'verifying' (token
  /// submitted but the verify call never completed). Safe to call often —
  /// the server side is idempotent and already-credited rows short-circuit.
  Future<void> retryUnfinishedPurchases() async {
    try {
      final rows = await _sb
          .from('coin_purchases')
          .select('id,product_id,purchase_token')
          .eq('status', 'verifying')
          .order('created_at', ascending: false)
          .limit(10);
      for (final r in rows.cast<Map<String, dynamic>>()) {
        final id = r['id']?.toString() ?? '';
        final token = r['purchase_token']?.toString() ?? '';
        final productId = r['product_id']?.toString() ?? '';
        if (id.isEmpty || token.isEmpty || productId.isEmpty) continue;
        debugPrint('StoreIapService.retry: re-verifying $id ($productId)');
        try {
          final res = await _sb.functions.invoke('coin-iap-verify', body: {
            'purchaseId': id,
            'purchaseToken': token,
            'productId': productId,
            'platform': Platform.isIOS ? 'ios' : 'android',
          });
          final ok = (res.data is Map) && (res.data as Map)['ok'] == true;
          debugPrint('StoreIapService.retry $id -> '
              '${ok ? 'credited' : (res.data as Map)['error']}');
        } catch (e) {
          debugPrint('StoreIapService.retry $id failed: $e');
        }
      }
    } catch (e) {
      debugPrint('StoreIapService.retryUnfinished: $e');
    }
  }

  /// Queries the store for [productIds] and returns the ones the store
  /// actually sells (id → ProductDetails with the localized real price).
  Future<Map<String, ProductDetails>> loadStoreProducts(
      Set<String> productIds) async {
    if (productIds.isEmpty) return {};
    if (!await ensureInit()) return {};
    try {
      final resp = await _iap.queryProductDetails(productIds);
      final map = <String, ProductDetails>{};
      for (final p in resp.productDetails) {
        map[p.id] = p;
      }
      if (resp.notFoundIDs.isNotEmpty) {
        debugPrint('StoreIapService: store has no products for '
            '${resp.notFoundIDs.toList().join(', ')}');
      }
      return map;
    } catch (e) {
      debugPrint('StoreIapService.loadStoreProducts: $e');
      return {};
    }
  }

  /// Full purchase flow for one coin pack. Resolves when the store reaches a
  /// terminal state AND the server side (submit + verify) has been attempted.
  Future<IapResult> buyPack(ProductDetails product, String packId) async {
    if (!await ensureInit()) {
      return const IapResult(ok: false, error: 'Store is not available');
    }
    if (_buyers.containsKey(product.id)) {
      return const IapResult(ok: false, error: 'A purchase is already running');
    }

    final platform = Platform.isIOS ? 'ios' : 'android';

    // 1) server intent — locks the pack's coin amount server-side BEFORE any
    //    money moves, so the credit can never be inflated by the client.
    final intent =
        await CoinService.instance.startStorePurchase(packId, platform: platform);
    if (intent == null || intent['purchase_id'] == null) {
      return const IapResult(
          ok: false, error: 'Could not start the purchase — try again');
    }
    _intentByProduct[product.id] = intent;

    final completer = Completer<IapResult>();
    _buyers[product.id] = completer;

    // 2) real store checkout (consumable; auto-consumed after delivery so
    //    the same pack can be bought again immediately)
    try {
      final started = await _iap.buyConsumable(
        purchaseParam: PurchaseParam(
          productDetails: product,
          // Bind the purchase to the Shabdika uid — Google stores it as
          // obfuscatedExternalAccountId, so a re-delivered purchase can
          // never be settled against another user's account.
          applicationUserName: _sb.auth.currentUser?.id,
        ),
        autoConsume: true,
      );
      if (!started) {
        _buyers.remove(product.id);
        _intentByProduct.remove(product.id);
        return const IapResult(
            ok: false, error: 'The store could not start the purchase');
      }
    } catch (e) {
      _buyers.remove(product.id);
      _intentByProduct.remove(product.id);
      debugPrint('StoreIapService.buyPack: $e');
      return const IapResult(
          ok: false, error: 'The store could not start the purchase');
    }

    return completer.future.timeout(const Duration(minutes: 10), onTimeout: () {
      _buyers.remove(product.id);
      _intentByProduct.remove(product.id);
      return const IapResult(ok: false, error: 'Purchase timed out');
    });
  }

  // ── Purchase stream ───────────────────────────────────────────────────────

  Future<void> _onPurchaseUpdates(List<PurchaseDetails> updates) async {
    for (final p in updates) {
      final completer = _buyers.remove(p.productID);
      final intent = _intentByProduct.remove(p.productID);

      switch (p.status) {
        case PurchaseStatus.purchased:
          final result = await _settlePurchased(p, intent);
          completer?.complete(result);
          break;

        case PurchaseStatus.error:
          // rev 2 — log the REAL billing error (code + message) so support
          // can diagnose 'Could not start the purchase' reports.
          debugPrint('StoreIapService billing error: '
              'code=${p.error?.code} message=${p.error?.message} '
              'details=${p.error?.details}');
          completer?.complete(IapResult(
            ok: false,
            error: _friendlyStoreError(p.error?.message),
          ));
          break;

        case PurchaseStatus.canceled:
          completer?.complete(IapResult.canceledResult);
          break;

        case PurchaseStatus.pending:
          // Keep the server intent around — when the payment clears, a
          // subsequent `purchased` event for the same product settles it.
          if (intent != null) _intentByProduct[p.productID] = intent;
          completer?.complete(const IapResult(
            ok: false,
            pendingVerification: true,
            error:
                'Your payment is pending approval at the store — coins will '
                'appear once it is approved.',
          ));
          break;

        case PurchaseStatus.restored:
          // Consumables are never restored; settle defensively.
          try {
            await _iap.completePurchase(p);
          } catch (_) {}
          break;
      }
    }
  }

  /// 3) + 4) + 5) — token → submit → verify → credit.
  Future<IapResult> _settlePurchased(
    PurchaseDetails p,
    Map<String, dynamic>? intent,
  ) async {
    final token = p.verificationData.serverVerificationData;
    final platform = Platform.isIOS ? 'ios' : 'android';

    // Always settle the store transaction first (finish/consume) so nothing
    // is stuck in a pending state — crediting is server-side and idempotent.
    try {
      await _iap.completePurchase(p);
    } catch (e) {
      debugPrint('StoreIapService.completePurchase: $e');
    }

    if (intent == null || intent['purchase_id'] == null) {
      // Unknown purchase (e.g. app restart mid-flow) — nothing to attach it
      // to server-side. Keep the token in the log for manual crediting.
      debugPrint('StoreIapService: purchased ${p.productID} without intent — '
          'token ${token.length} chars');
      return const IapResult(
        ok: false,
        error: 'Purchase recorded — coins will be credited after verification.',
        pendingVerification: true,
      );
    }

    final purchaseId = intent['purchase_id'].toString();
    final coins = (intent['coins'] as num?)?.toInt();

    // 4) store the token on the intent row
    final (submitted, submitError) = await CoinService.instance
        .submitStorePurchase(purchaseId, p.productID, token);
    if (!submitted) {
      return IapResult(
        ok: false,
        error: submitError ?? 'Could not record the purchase — contact support',
      );
    }

    // 5) verify + credit via the Edge Function
    try {
      final res = await _sb.functions.invoke(
        'coin-iap-verify',
        body: {
          'purchaseId': purchaseId,
          'purchaseToken': token,
          'productId': p.productID,
          'platform': platform,
        },
      );
      final data = res.data;
      if (data is Map) {
        final map = Map<String, dynamic>.from(data);
        if (map['ok'] == true) {
          return IapResult(
            ok: true,
            coinsCredited: coins,
            balance: (map['balance'] as num?)?.toInt(),
          );
        }
        final err = map['error']?.toString() ?? '';
        if (err.contains('ANDROID_SETUP_REQUIRED')) {
          // Store purchase is REAL and recorded; automatic verification is
          // not wired yet — admin credits from coin_purchases.
          return IapResult(
            ok: true,
            coinsCredited: coins,
            pendingVerification: true,
          );
        }
        if (err.contains('PAYMENT_PENDING')) {
          return const IapResult(
            ok: false,
            pendingVerification: true,
            error: 'Your payment is pending at the store — coins will '
                'appear once it is approved.',
          );
        }
        return IapResult(ok: false, error: _friendlyVerifyError(err));
      }
      // Non-JSON response — treat as submitted-but-unverified.
      return const IapResult(
        ok: true,
        pendingVerification: true,
      );
    } catch (e) {
      debugPrint('StoreIapService.verify: $e');
      return const IapResult(
        ok: true,
        pendingVerification: true,
      );
    }
  }

  // ── Error copy ────────────────────────────────────────────────────────────

  String _friendlyStoreError(String? raw) {
    final msg = raw ?? '';
    if (msg.contains('cancel')) return 'Purchase canceled';
    if (msg.contains('unavailable') || msg.contains('BILLING')) {
      return 'Google Play Billing is not available on this device';
    }
    return 'The purchase could not be completed — please try again';
  }

  String _friendlyVerifyError(String raw) {
    if (raw.contains('PURCHASE_CANCELED')) return 'Purchase canceled';
    if (raw.contains('PURCHASE_INVALID')) {
      return 'The purchase could not be verified — contact support';
    }
    if (raw.contains('PRODUCT_MISMATCH')) {
      return 'The receipt did not match this pack — contact support';
    }
    if (raw.contains('CREDIT_FAILED')) {
      return 'Payment verified — coins will be credited shortly';
    }
    if (raw.contains('Receipt does not contain')) {
      return 'The receipt did not match this pack — contact support';
    }
    if (raw.contains('bundle ID')) {
      return 'The receipt did not match this app — contact support';
    }
    if (raw.contains('not complete')) {
      return 'Your payment is not complete yet';
    }
    return 'Purchase received — coins will be credited after verification';
  }
}
