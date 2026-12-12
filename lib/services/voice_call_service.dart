import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/time_util.dart';
import 'auth_service.dart'; // Shabdika 2.0: call-invite push
import 'supabase_service.dart'; // Shabdika 2.0: call-invite push

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — 1:1 voice call service (Phase 4, PRD §10).
///
///   • Mutual-follow audio calls with a server-enforced duration quota
///   • Signaling via Supabase Realtime postgres_changes on voice_calls
///   • Media (audio) via ZEGOCLOUD — handled in the call screen, not here
///
/// All authorization lives SERVER-SIDE (see migration
/// 20261027000003_shabdika_20_phase4_voice_calls.sql). This service is a
/// thin client over audited RPCs; never writes to voice_calls directly,
/// so RLS + SECURITY DEFINER rules stay in charge.
/// ─────────────────────────────────────────────────────────────────────────

/// Clean, user-presentable error for failed RPC calls.
class VoiceCallException implements Exception {
  final String message;
  VoiceCallException(this.message);
  @override
  String toString() => message;
}

class VoiceCallService {
  VoiceCallService._();
  static final VoiceCallService instance = VoiceCallService._();

  SupabaseClient get _sb => Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  /// Call end reasons accepted by end_voice_call (server whitelist).
  static const String reasonDeclined = 'declined';
  static const String reasonCancelled = 'cancelled';
  static const String reasonMissed = 'missed';
  static const String reasonEnded = 'ended';

  /// Ring timeout: the caller auto-ends with reason 'missed' after this
  /// many seconds of no answer (client-driven, no pg_cron server-side).
  static const int ringingTimeoutSeconds = 45;

  static Map<String, dynamic>? _mapOf(dynamic v) =>
      v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : null);

  /// Wrap RPC calls → surface Postgrest message as VoiceCallException.
  /// Returns dynamic (void RPCs come back null; json RPCs come back
  /// Map/List), so callers never need risky casts.
  Future<dynamic> _rpc(String fn, Map<String, dynamic> params) async {
    try {
      return params.isEmpty
          ? await _sb.rpc(fn)
          : await _sb.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      throw VoiceCallException(_friendly(e.message));
    } catch (e) {
      debugPrint('VoiceCallService.$fn: $e');
      throw VoiceCallException('Something went wrong. Please try again.');
    }
  }

  String _friendly(String? raw) {
    final m = (raw ?? '').trim();
    if (m.isEmpty) return 'Something went wrong. Please try again.';
    // Postgres raises as 'Call is no longer available' etc. — strip noise.
    final clean =
        m.replaceFirst(RegExp(r'^exception:\s*', caseSensitive: false), '');
    final lower = clean.toLowerCase();
    if (lower.contains('permission denied')) {
      return 'You do not have permission to do that.';
    }
    if (lower.contains('not authenticated') || lower.contains('jwt')) {
      return 'Please sign in to continue.';
    }
    if (lower.contains('could not find the function') ||
        lower.contains('does not exist') ||
        lower.contains('schema cache')) {
      return 'Calls are not available yet. Please try again later.';
    }
    return clean;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // CALLS
  // ═════════════════════════════════════════════════════════════════════════

  /// Start a call to a mutual follower. Returns the fresh ringing row
  /// (call id + ZEGO room id + quota). Throws [VoiceCallException] with a
  /// user-presentable message on any server-side guard.
  ///
  /// Shabdika 3.0 — [kind] 'voice' (default) or 'video'. Video calls carry
  /// kind='video' on the voice_calls row (the gold trigger trg_voice_calls_gold
  /// enforces Gold/Pro on BOTH sides and grants unlimited duration —
  /// max_seconds NULL — to premium callers, which [VoiceCallModel.maxSeconds]
  /// now represents as null). The p_kind param is only sent for video so the
  /// existing voice path keeps hitting the exact same RPC shape as before.
  Future<VoiceCallModel> startCall(String calleeUid, {String kind = 'voice'}) async {
    final res = await _rpc('start_voice_call', {
      'p_callee_uid': calleeUid,
      if (kind == 'video') 'p_kind': 'video',
    });
    final map = _mapOf(res) ?? const {};
    final myUid = currentUid;
    final me = AuthService.instance.currentProfile;
    // start_voice_call returns {call_id, room_id, max_seconds, callee_*,
    // status} — it does NOT echo the caller fields. Fill caller_uid/name/
    // image from the local session, otherwise iAmCaller() is false on the
    // caller's own device and the screen renders the CALLEE UI ("Incoming
    // call" + Accept/Decline) instead of "Calling…" + Cancel.
    final call = VoiceCallModel.fromMap(<String, dynamic>{
      ...map,
      'id': map['call_id'] ?? map['id'],
      'caller_uid': myUid ?? '',
      'caller_name': (me?.name.isNotEmpty == true) ? me!.name : 'Writer',
      'caller_image': me?.profileImageUrl,
      'kind': kind, // the ringing RPC response has no kind column yet
    });

    // Shabdika 2.0: wake the callee's device. The server RPC only inserts a
    // notifications row — FCM push is client-dispatched in this app (same
    // pattern as likes/comments). Without this, a backgrounded/killed
    // callee never sees the call, and even a foreground callee gets no ring.
    // Revision 5: the payload carries the caller's name, avatar and kind so
    // the background isolate can render the NATIVE incoming-call screen
    // (CallKit / full-screen intent) without another DB round-trip.
    if (myUid != null) {
      SupabaseService.instance.dispatchCallPush(
        recipientUid: calleeUid,
        senderName: AuthService.instance.currentProfile?.name ?? 'Someone',
        callId: call.id,
        senderUid: myUid,
        senderImage: AuthService.instance.currentProfile?.profileImageUrl,
        kind: kind,
      );
    }
    return call;
  }

  /// Callee accepts a ringing call (status → accepted, started_at set).
  Future<void> answerCall(String callId) =>
      _rpc('answer_voice_call', {'p_call_id': callId});

  /// End a call. [reason] is one of declined / cancelled / missed / ended.
  Future<void> endCall(String callId, {required String reason}) =>
      _rpc('end_voice_call', {'p_call_id': callId, 'p_reason': reason});

  /// One call row (participants only). Null when not a participant,
  /// not found, or the backend isn't deployed yet.
  Future<VoiceCallModel?> getCall(String callId) async {
    try {
      final res = await _rpc('get_voice_call', {'p_call_id': callId});
      final map = _mapOf(res);
      if (map == null) return null;
      return VoiceCallModel.fromMap(map);
    } on VoiceCallException {
      rethrow;
    } catch (e) {
      debugPrint('VoiceCallService.getCall: $e');
      return null;
    }
  }

  /// My most recent live (ringing/accepted) call as caller OR callee.
  /// Null when nothing is live — used for busy checks and restoring an
  /// incoming-call UI.
  Future<VoiceCallModel?> getActiveCall() async {
    try {
      final res = await _rpc('get_active_voice_call', const <String, dynamic>{});
      final map = _mapOf(res);
      if (map == null) return null;
      return VoiceCallModel.fromMap(map);
    } catch (e) {
      debugPrint('VoiceCallService.getActiveCall: $e');
      return null;
    }
  }

  /// Singleton config {free_seconds, premium_seconds, enabled}. Null on
  /// failure — callers treat null as "calls are off".
  Future<Map<String, dynamic>?> getLimits() async {
    try {
      final res = await _rpc('get_voice_call_limits', const <String, dynamic>{});
      return _mapOf(res);
    } catch (e) {
      debugPrint('VoiceCallService.getLimits: $e');
      return null;
    }
  }

  // ── Realtime: call status transitions ───────────────────────────────────

  /// Live UPDATE feed for one call row (status transitions are the signal).
  /// Returns the channel — remove it with [unsubscribe] (typically dispose).
  RealtimeChannel subscribeCallChanges({
    required String callId,
    required void Function(Map<String, dynamic> row) onUpdated,
    required void Function() onError,
  }) {
    final channel = _sb.channel('call_$callId').onPostgresChanges(
      event: PostgresChangeEvent.update,
      schema: 'public',
      table: 'voice_calls',
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'id',
        value: callId,
      ),
      callback: (payload) {
        try {
          onUpdated(payload.newRecord);
        } catch (e) {
          debugPrint('subscribeCallChanges($callId): $e');
          onError();
        }
      },
    )..subscribe();
    return channel;
  }

  /// Remove a previously subscribed call channel.
  static Future<void> unsubscribe(RealtimeChannel channel) async {
    try {
      await Supabase.instance.client.removeChannel(channel);
    } catch (e) {
      debugPrint('VoiceCallService.unsubscribe: $e');
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MODELS
// ═══════════════════════════════════════════════════════════════════════════

/// One voice_calls row (or the start_voice_call response subset).
/// Defensive fromMap — every field is null-safe, because rows arrive both
/// from RPC json and realtime payloads.
///
/// Shabdika 3.0 — [maxSeconds] is nullable: NULL means UNLIMITED (the gold
/// trigger grants premium callers max_seconds = null), and [kind] carries
/// 'voice' | 'video' so the call screen renders the matching stage.
class VoiceCallModel {
  final String id;
  final String callerUid;
  final String callerName;
  final String? callerImage;
  final String calleeUid;
  final String calleeName;
  final String? calleeImage;
  final String status; // ringing | accepted | declined | cancelled | missed | ended
  final String roomId;
  final int? maxSeconds; // null = unlimited (premium/video calls)
  final String kind;     // 'voice' | 'video'
  final DateTime? startedAt;
  final DateTime? endedAt;
  final int? durationSeconds;
  final DateTime? createdAt;

  const VoiceCallModel({
    required this.id,
    required this.callerUid,
    required this.callerName,
    this.callerImage,
    required this.calleeUid,
    required this.calleeName,
    this.calleeImage,
    required this.status,
    required this.roomId,
    required this.maxSeconds,
    this.kind = 'voice',
    this.startedAt,
    this.endedAt,
    this.durationSeconds,
    this.createdAt,
  });

  bool get isActive => status == 'ringing' || status == 'accepted';
  bool get isRinging => status == 'ringing';
  bool get isAccepted => status == 'accepted';
  bool get isVideo => kind == 'video';
  bool get isUnlimited => maxSeconds == null;

  String otherUid(String myUid) => callerUid == myUid ? calleeUid : callerUid;
  String otherName(String myUid) =>
      callerUid == myUid ? calleeName : callerName;
  String? otherImage(String myUid) =>
      callerUid == myUid ? calleeImage : callerImage;
  bool iAmCaller(String myUid) => callerUid == myUid;

  factory VoiceCallModel.fromMap(Map<String, dynamic> map) {
    return VoiceCallModel(
      id: (map['id'] ?? map['call_id'])?.toString() ?? '',
      callerUid: map['caller_uid']?.toString() ?? '',
      callerName: map['caller_name']?.toString() ?? '',
      callerImage: map['caller_image']?.toString(),
      calleeUid: map['callee_uid']?.toString() ?? '',
      calleeName: map['callee_name']?.toString() ?? '',
      calleeImage: map['callee_image']?.toString(),
      status: map['status']?.toString() ?? 'ringing',
      roomId: map['room_id']?.toString() ?? '',
      // NULL max_seconds = UNLIMITED (gold trigger sets it for premium
      // callers) — never fall back to a hard 300 cap anymore.
      maxSeconds: (map['max_seconds'] as num?)?.toInt(),
      kind: (map['kind']?.toString().isEmpty ?? true)
          ? 'voice'
          : map['kind'].toString(),
      // TimeUtil handles tz-less Supabase stamps (stamps them as UTC) —
      // the quota ring compares these against DateTime.now().toUtc().
      startedAt: map['started_at'] == null
          ? null
          : TimeUtil.parseSupabaseTs(map['started_at']),
      endedAt: map['ended_at'] == null
          ? null
          : TimeUtil.parseSupabaseTs(map['ended_at']),
      durationSeconds: (map['duration_seconds'] as num?)?.toInt(),
      createdAt: map['created_at'] == null
          ? null
          : TimeUtil.parseSupabaseTs(map['created_at']),
    );
  }

  /// Copy with a new status (realtime transitions mutate the local row).
  VoiceCallModel copyWith({String? status}) => VoiceCallModel(
        id: id,
        callerUid: callerUid,
        callerName: callerName,
        callerImage: callerImage,
        calleeUid: calleeUid,
        calleeName: calleeName,
        calleeImage: calleeImage,
        status: status ?? this.status,
        roomId: roomId,
        maxSeconds: maxSeconds,
        kind: kind,
        startedAt: startedAt,
        endedAt: endedAt,
        durationSeconds: durationSeconds,
        createdAt: createdAt,
      );
}
