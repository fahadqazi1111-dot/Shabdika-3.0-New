import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 3.0 — Account restriction service (requirement #4/#5).
///
/// Thin client over the `get_my_restriction()` RPC (server-side, reads the
/// current user). The RPC returns:
///   { restricted: bool, reason?: String, expires_at?: String }
/// where `expires_at` is a UTC timestamptz for time-boxed restrictions
/// (null for indefinite moderation suspensions).
/// ─────────────────────────────────────────────────────────────────────────
class RestrictionService {
  RestrictionService._();
  static final RestrictionService instance = RestrictionService._();

  SupabaseClient get _sb => Supabase.instance.client;

  /// Fetches the current user's restriction state — the RAW normalized map
  /// returned by `get_my_restriction()`:
  ///   { restricted: bool, reason?: String, expires_at?: ISO String }
  /// Never throws: on any failure it returns `{restricted: false}` so a
  /// transient network error can never block a user from submitting.
  Future<Map<String, dynamic>> fetchMyRestriction() async {
    try {
      final res = await _sb.rpc('get_my_restriction');
      final map = _mapOf(res);
      if (map == null) return const {'restricted': false};
      return <String, dynamic>{
        'restricted': map['restricted'] == true,
        if (map['reason'] != null) 'reason': map['reason'].toString(),
        if (map['expires_at'] != null) 'expires_at': map['expires_at'].toString(),
      };
    } catch (e) {
      debugPrint('RestrictionService.fetchMyRestriction: $e');
      return const {'restricted': false};
    }
  }

  static Map<String, dynamic>? _mapOf(dynamic v) =>
      v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : null);
}
