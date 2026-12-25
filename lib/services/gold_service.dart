// ignore_for_file: avoid_print

import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika Gold — premium subscription service
//
// Thin client over the deployed Gold backend (PHASE2 spec):
//   • my_gold_status()            → jsonb membership snapshot for the caller
//   • gold_plans (table, RLS)     → purchasable plans (is_active, ordered by sort)
//   • gold_purchase_plan(p_plan_id) → wallet-coin purchase. Admin accounts are
//     blocked server-side with the `ADMIN_GOLD_BLOCK::` prefix whose suffix is
//     the exact user-facing message.
//
// Status values returned by my_gold_status(): none | active | expired | admin.
// rev 22 — active snapshots also carry starts_at, months_bought (the plan
// actually bought) and the price actually paid, so the Gold page can render
// a full membership management card (plan, expiry, days passed/remaining,
// progress bar) instead of the packages — a member is never asked to buy
// again while their membership is running.
// ═══════════════════════════════════════════════════════════════════════════

class GoldService {
  GoldService._();
  static final GoldService instance = GoldService._();

  final SupabaseClient _sb = Supabase.instance.client;

  // ─────────────────────────────────────────────────────────────────────────
  // STATUS
  // ─────────────────────────────────────────────────────────────────────────

  /// The caller's membership snapshot from `my_gold_status()`, normalized:
  ///   isGold / isPro        — bools
  ///   status                — 'none' | 'active' | 'expired' | 'admin'
  ///   expiresAt             — DateTime? (null for admins / no membership)
  ///   lastExpiresAt         — DateTime? (when status == 'expired')
  ///   startsAt              — DateTime? (active membership start; rev 22)
  ///   monthsBought          — int (plan months actually bought; rev 22)
  ///   plan                  — 'gold' | 'pro' | null
  ///   priceCoins / durationMonths / podcastQuota / podcastUsedThisMonth — ints
  Future<Map<String, dynamic>> fetchStatus() async {
    try {
      final res = await _sb.rpc('my_gold_status');
      if (res is! Map) return _emptyStatus();
      final raw = Map<String, dynamic>.from(res);
      return {
        'isGold': raw['is_gold'] == true,
        'isPro': raw['is_pro'] == true,
        'plan': raw['plan']?.toString(),
        'status': raw['status']?.toString() ?? 'none',
        'expiresAt': _date(raw['expires_at']),
        'lastExpiresAt': _date(raw['last_expires_at']),
        'startsAt': _date(raw['starts_at']),
        'monthsBought': _int(raw['months_bought']),
        'priceCoins': _int(raw['price_coins']),
        'durationMonths': _int(raw['duration_months']),
        'podcastQuota': raw['podcast_quota'] == null
            ? null
            : _int(raw['podcast_quota']),
        'podcastUsedThisMonth': raw['podcast_used_this_month'] == null
            ? null
            : _int(raw['podcast_used_this_month']),
      };
    } catch (e) {
      print('GoldService.fetchStatus: $e');
      return _emptyStatus();
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PLANS
  // ─────────────────────────────────────────────────────────────────────────

  /// Active plans from the `gold_plans` table, ordered by sort. Each entry is
  /// normalized: {id, title, months, priceCoins, badge?, isActive, sort}.
  Future<List<Map<String, dynamic>>> fetchPlans() async {
    try {
      final rows = await _sb
          .from('gold_plans')
          .select()
          .eq('is_active', true)
          .order('sort', ascending: true);
      return (rows as List).map((r) {
        final m = Map<String, dynamic>.from(r);
        final badge = m['badge']?.toString() ?? '';
        return {
          'id': m['id']?.toString() ?? '',
          'title': m['title']?.toString() ?? '',
          'months': _int(m['months']),
          'priceCoins': _int(m['price_coins']),
          'badge': badge.isEmpty ? null : badge,
          'isActive': m['is_active'] == true,
          'sort': _int(m['sort']),
        };
      }).toList();
    } catch (e) {
      print('GoldService.fetchPlans: $e');
      return [];
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PURCHASE
  // ─────────────────────────────────────────────────────────────────────────

  /// Buys [planId] with wallet coins via `gold_purchase_plan`. Time always
  /// adds up server-side (renewal extends from the current expiry).
  /// Returns:
  ///   success → {ok: true, expiresAt: DateTime, months: int, priceCoins: int}
  ///   failure → {ok: false, error: String} — user-facing message. The
  ///   `ADMIN_GOLD_BLOCK::` prefix is mapped to its exact user message.
  Future<Map<String, dynamic>> purchase(String planId) async {
    try {
      final res =
          await _sb.rpc('gold_purchase_plan', params: {'p_plan_id': planId});
      if (res is! Map) {
        return {'ok': false, 'error': 'Unexpected server response'};
      }
      final raw = Map<String, dynamic>.from(res);
      return {
        'ok': raw['ok'] == true,
        'expiresAt': _date(raw['expires_at']),
        'months': _int(raw['months']),
        'priceCoins': _int(raw['price_coins']),
        if (raw['ok'] != true) 'error': 'Purchase was not completed',
      };
    } on PostgrestException catch (e) {
      return {'ok': false, 'error': _friendlyPurchaseError(e.message)};
    } catch (e) {
      print('GoldService.purchase: $e');
      return {'ok': false, 'error': _friendlyPurchaseError(e.toString())};
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // INTERNALS
  // ─────────────────────────────────────────────────────────────────────────

  Map<String, dynamic> _emptyStatus() => {
        'isGold': false,
        'isPro': false,
        'plan': null,
        'status': 'none',
        'expiresAt': null,
        'lastExpiresAt': null,
        'startsAt': null,
        'monthsBought': 0,
        'priceCoins': 0,
        'durationMonths': 0,
        'podcastQuota': null,
        'podcastUsedThisMonth': null,
      };

  /// Maps server errors to user-facing copy. The special admin prefix
  /// `ADMIN_GOLD_BLOCK::` carries the exact message to display.
  String _friendlyPurchaseError(String raw) {
    const prefix = 'ADMIN_GOLD_BLOCK::';
    final msg = raw.trim();
    if (msg.contains(prefix)) {
      return _stripExceptionWrap(
          msg.substring(msg.indexOf(prefix) + prefix.length));
    }
    if (msg.contains('Not enough coins') || msg.contains('wallet_spend')) {
      return 'Not enough coins in your wallet';
    }
    if (msg.contains('Plan not available') || msg.contains('Plan not found')) {
      return 'This plan is no longer available';
    }
    if (msg.contains('Not authenticated')) {
      return 'Please sign in first';
    }
    return 'Could not complete the purchase. Please try again.';
  }

  /// Postgres messages arrive wrapped like "Exception(message)" — unwrap so
  /// the sentence reads cleanly in snackbars.
  String _stripExceptionWrap(String msg) {
    var s = msg.trim();
    const wrapStart = 'Exception(';
    if (s.startsWith(wrapStart) && s.endsWith(')')) {
      s = s.substring(wrapStart.length, s.length - 1);
    }
    if (s.endsWith('.')) return s;
    return '$s.';
  }

  static DateTime? _date(dynamic v) {
    if (v == null) return null;
    return TimeUtil.parseSupabaseTs(v);
  }

  static int _int(dynamic v) => (v is num) ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;
}
