// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LiveService
//
// The data + recording backbone of the LIVE feature. All writes go through
// SECURITY DEFINER RPCs (migrations 20261209000001 / 20261212000002); the
// service adds:
//   • session / hosts / comments / invites access + realtime channels
//   • the LOCAL recording pipeline: every host captures its own camera+mic
//     with Zego's captured-data recorder, uploads the clip, and the recording
//     processor merges all clips into the host grid with FFmpeg ON DEVICE —
//     clean A/V, perfect sync, zero UI, no external recording service.
//   • optional YouTube resumable upload of the full episode
//   • YouTube OAuth (code exchange + token refresh, secrets stay server-side)
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max, min;

import 'package:flutter/foundation.dart';
import 'package:functions_client/functions_client.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/commerce_models.dart';
import '../models/live_session_models.dart';
import 'email_service.dart';
import 'ffmpeg_service.dart';
import 'live_local_recorder.dart';
import 'supabase_service.dart';

class LiveService {
  LiveService._();
  static final LiveService instance = LiveService._();

  /// rev 23 — fires (incremented) whenever a recording reaches a state that
  /// changes what the Profile → Podcast tab must show: saved in-app, YouTube
  /// live finished, or deleted. The profile Podcast grid listens and
  /// re-fetches IMMEDIATELY — previously it kept a stale cached future, so a
  /// freshly saved podcast only appeared after a full app restart.
  static final ValueNotifier<int> recordingsChanged = ValueNotifier(0);

  final SupabaseClient _sb = Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  /// ZIM/Zego ids are capped at 32 chars — same convention as calls/rooms.
  static String zegoUid(String supabaseUid) => supabaseUid.replaceAll('-', '');

  static String roomForSession(String sessionId) => 'live_$sessionId';

  static String streamForUid(String supabaseUid) => 'zs_${zegoUid(supabaseUid)}';

  Future<String> _friendly(Object e) async {
    final msg = e.toString();
    // PostgrestException-style: "message: <text>" / {"message": "<text>"}
    final m = RegExp(r'message\D*:?\s*"?([^",}]+)').firstMatch(msg);
    if (m != null && m.group(1) != null) {
      final g = m.group(1)!.trim();
      if (g.isNotEmpty) return g;
    }
    // Postgres-style: "P0001: The human message"
    final code = RegExp(r'[A-Z]\d{4}:\s*(.+)$').firstMatch(msg);
    if (code != null && code.group(1) != null) {
      return code.group(1)!.trim();
    }
    final tail = msg.replaceFirst('Exception: ', '').trim();
    return tail.isEmpty ? 'Something went wrong — please try again' : tail;
  }

  // ── Public config ─────────────────────────────────────────────────────────

  Future<LiveConfig> loadConfig() async {
    try {
      final res = await _sb.rpc('live_public_config');
      if (res is Map) return LiveConfig.fromMap(Map<String, dynamic>.from(res));
    } catch (e) {
      debugPrint('LiveService.loadConfig: $e');
    }
    return LiveConfig.fallback;
  }

  /// Server clock in epoch milliseconds — anchors recording clip offsets
  /// without trusting device clocks.
  Future<int> serverTime() async {
    final res = await _sb.rpc('live_server_time');
    return (res as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
  }

  // ── Sessions ──────────────────────────────────────────────────────────────

  Future<LiveSession?> startSession(String title) async {
    try {
      final res = await _sb.rpc('live_start_session', params: {'p_title': title});
      if (res is Map) return LiveSession.fromMap(Map<String, dynamic>.from(res));
    } catch (e) {
      throw Exception(await _friendly(e));
    }
    return null;
  }

  Future<void> endSession(String sessionId) async {
    try {
      await _sb.rpc('live_end_session', params: {'p_session_id': sessionId});
    } catch (e) {
      throw Exception(await _friendly(e));
    }
  }

  Future<LiveSession?> getSession(String sessionId) async {
    try {
      final rows = await _sb.from('live_sessions').select().eq('id', sessionId).limit(1);
      final list = rows as List;
      if (list.isNotEmpty) {
        return LiveSession.fromMap(Map<String, dynamic>.from(list.first));
      }
    } catch (e) {
      debugPrint('LiveService.getSession: $e');
    }
    return null;
  }

  Future<List<LiveSession>> activeSessions({int limit = 30}) async {
    try {
      final rows = await _sb
          .from('live_sessions')
          .select()
          .eq('status', 'live')
          .order('started_at', ascending: false)
          .limit(limit);
      return (rows as List)
          .map((r) => LiveSession.fromMap(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('LiveService.activeSessions: $e');
      return [];
    }
  }

  /// Every watchable podcast video — shown in the app's Podcast sections.
  ///
  /// Revision 5 fix: this used to require recording_status == 'saved'
  /// exactly. A session whose recording pipeline stalled at 'ready_on_cloud'
  /// or 'processing' (or any legacy status) with an uploaded video_url was
  /// therefore INVISIBLE even though the video existed — the "podcast videos
  /// are not appearing in the Podcast section" report. Now any session with
  /// a recorded video OR a YouTube upload is listed; genuinely broken
  /// attempts (no video at all) still never appear.
  Future<List<LiveSession>> savedRecordings({int limit = 50}) async {
    try {
      final rows = await _sb
          .from('live_sessions')
          .select()
          .or('video_url.not.is.null,youtube_url.not.is.null')
          .order('ended_at', ascending: false, nullsFirst: false)
          .limit(limit);
      return (rows as List)
          .map((r) => LiveSession.fromMap(Map<String, dynamic>.from(r)))
          .where((s) => s.hasWatchableVideo)
          .toList();
    } catch (e) {
      debugPrint('LiveService.savedRecordings: $e');
      return [];
    }
  }

  /// Sessions whose recording is waiting to be turned into an in-app
  /// recording (main host view — used by the Recordings screen restore card).
  /// Attempts the host dismissed with the ✕ button stay hidden forever.
  Future<List<LiveSession>> myRecoverableRecordings() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('live_sessions')
          .select()
          .eq('host_uid', uid)
          .inFilter('recording_status', ['stopping', 'failed'])
          .eq('recording_dismissed', false)
          .order('ended_at', ascending: false, nullsFirst: false)
          .limit(10);
      return (rows as List)
          .map((r) => LiveSession.fromMap(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('LiveService.myRecoverableRecordings: $e');
      return [];
    }
  }

  /// Permanently dismiss a failed / waiting-to-be-saved recording attempt.
  /// The row stays in the database but never reappears on the Recordings
  /// screen (refresh, app restart, reinstall — server-side flag).
  Future<bool> dismissRecording(String sessionId) async {
    try {
      await _sb.rpc('live_recording_dismiss',
          params: {'p_session_id': sessionId});
      return true;
    } catch (e) {
      debugPrint('LiveService.dismissRecording: $e');
      return false;
    }
  }

  /// Delete a recording outright — the host can delete their own, an app
  /// admin any recording. Removes the video, thumbnail and chunk files from
  /// storage (server-side) and the session row itself.
  Future<bool> deleteRecording(String sessionId) async {
    try {
      await _sb.rpc('live_recording_delete',
          params: {'p_session_id': sessionId});
      LiveService.recordingsChanged.value++;
      return true;
    } catch (e) {
      debugPrint('LiveService.deleteRecording: $e');
      return false;
    }
  }

  /// Same as [deleteRecording] but returns the server's failure reason
  /// (null on success) so the UI can show WHY a deletion was refused —
  /// e.g. 'Only the host or an admin can delete this recording' when the
  /// signed-in identity does not match the stored host_uid.
  ///
  /// REV 18 — 'Recording not found' IS success. The recording the user is
  /// deleting was already gone (removed earlier from another screen, by the
  /// admin, or the card was rendered from a cached list) — the desired end
  /// state is already true, so the user must see "Podcast deleted" instead
  /// of a scary error for a row that does not exist anymore.
  Future<String?> deleteRecordingWithError(String sessionId) async {
    try {
      await _sb.rpc('live_recording_delete',
          params: {'p_session_id': sessionId});
      LiveService.recordingsChanged.value++;
      return null;
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '').trim();
      debugPrint('LiveService.deleteRecording: $e');
      if (msg.contains('Recording not found') ||
          msg.contains('Session not found')) {
        LiveService.recordingsChanged.value++;
        return null;
      }
      return msg;
    }
  }

  /// Persist a thumbnail for an older saved recording (client-side frame
  /// extraction backfill — the host or an admin may update their recording).
  Future<bool> setRecordingThumbnail(String sessionId, String thumbUrl) async {
    try {
      await _sb.rpc('live_recording_set_thumbnail', params: {
        'p_session_id': sessionId,
        'p_thumb_url': thumbUrl,
      });
      return true;
    } catch (e) {
      debugPrint('LiveService.setRecordingThumbnail: $e');
      return false;
    }
  }

  /// Saved recordings of one host — powers the profile "Podcast" tab.
  /// Revision 5 fix: same broadening as [savedRecordings] — every session
  /// with a watchable video (in-app upload or YouTube) appears, so podcast
  /// videos can no longer vanish because a status column got stuck.
  Future<List<LiveSession>> hostSavedRecordings(String hostUid,
      {int limit = 60}) async {
    try {
      final rows = await _sb
          .from('live_sessions')
          .select()
          .eq('host_uid', hostUid)
          .or('video_url.not.is.null,youtube_url.not.is.null')
          .order('ended_at', ascending: false, nullsFirst: false)
          .limit(limit);
      return (rows as List)
          .map((r) => LiveSession.fromMap(Map<String, dynamic>.from(r)))
          .where((s) => s.hasWatchableVideo)
          .toList();
    } catch (e) {
      debugPrint('LiveService.hostSavedRecordings: $e');
      return [];
    }
  }

  /// Polling stream of active sessions (the app's standard pattern for feeds).
  Stream<List<LiveSession>> activeSessionsStream({Duration interval = const Duration(seconds: 20)}) {
    late StreamController<List<LiveSession>> ctrl;
    Timer? timer;
    ctrl = StreamController<List<LiveSession>>(
      onListen: () async {
        ctrl.add(await activeSessions());
        timer = Timer.periodic(interval, (_) async {
          if (!ctrl.isClosed) ctrl.add(await activeSessions());
        });
      },
      onCancel: () => timer?.cancel(),
    );
    return ctrl.stream;
  }

  /// Realtime updates for one session row (status/viewers/counts).
  RealtimeChannel subscribeSession(
      String sessionId, void Function(LiveSession) onUpdate) {
    return _sb
        .channel('lsess_$sessionId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'live_sessions',
          filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq, column: 'id', value: sessionId),
          callback: (payload) {
            final rec = payload.newRecord;
            if (rec.isNotEmpty) onUpdate(LiveSession.fromMap(Map<String, dynamic>.from(rec)));
          },
        )
        .subscribe();
  }

  /// Realtime feed of ALL session-row changes (insert / update / delete).
  /// Powers the instant "Live now" removal — an ended session disappears the
  /// moment its row flips to `ended`, without waiting for the next poll.
  RealtimeChannel subscribeAllSessions(
      void Function(String eventType, LiveSession? session) onEvent) {
    return _sb
        .channel('lsess_all')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'live_sessions',
          callback: (payload) {
            final newRec = payload.newRecord;
            if (newRec.isNotEmpty) {
              onEvent(
                  payload.eventType.name,
                  LiveSession.fromMap(Map<String, dynamic>.from(newRec)));
              return;
            }
            // Delete: only the old row is present in the payload.
            final oldRec = payload.oldRecord;
            onEvent(
                payload.eventType.name,
                oldRec.isNotEmpty
                    ? LiveSession.fromMap(Map<String, dynamic>.from(oldRec))
                    : null);
          },
        )
        .subscribe();
  }

  // ── Hosts ─────────────────────────────────────────────────────────────────

  Future<List<LiveHost>> hosts(String sessionId) async {
    try {
      final rows = await _sb
          .from('live_session_hosts')
          .select()
          .eq('session_id', sessionId)
          .isFilter('left_at', null)
          .order('joined_at', ascending: true);
      return (rows as List)
          .map((r) => LiveHost.fromMap(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('LiveService.hosts: $e');
      return [];
    }
  }

  /// Realtime updates for the host roster of one session.
  RealtimeChannel subscribeHosts(
      String sessionId, void Function() onChanged) {
    return _sb
        .channel('lhosts_$sessionId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'live_session_hosts',
          filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'session_id',
              value: sessionId),
          callback: (payload) => onChanged(),
        )
        .subscribe();
  }

  // ── Invites ───────────────────────────────────────────────────────────────

  Future<LiveInvite?> inviteHost(String sessionId, String inviteeUid) async {
    try {
      final res = await _sb.rpc('live_invite_host',
          params: {'p_session_id': sessionId, 'p_invitee_uid': inviteeUid});
      if (res is Map) {
        final map = Map<String, dynamic>.from(res);
        final invite = LiveInvite.fromMap(map);
        // Notify + push (server RPC created only the invite row).
        final profile = await SupabaseService.instance.getUserProfile(inviteeUid);
        await SupabaseService.instance.triggerNotification(
          recipientUid: inviteeUid,
          type: 'live_invite',
          targetId: sessionId,
          content: 'invited you to co-host their podcast',
        );
        debugPrint('live invite pushed to ${profile?.name ?? inviteeUid}');
        // One branded EMAIL per created invitation. The RPC raises on a
        // duplicate pending invite, so this line is only reached for a
        // brand-new invitation — the email can never double-send. Best
        // effort: when the 20261215000001 migration is not applied yet the
        // RPC returns no invitee_email and this is a no-op.
        unawaited(_sendInviteEmail(
          inviteeEmail: (map['invitee_email'] ?? '').toString(),
          inviteeName: invite.inviteeName,
          inviterName:
              (map['inviter_name'] ?? profile?.name ?? 'A host').toString(),
          sessionTitle:
              (map['session_title'] ?? 'a live podcast').toString(),
        ));
        return invite;
      }
    } catch (e) {
      throw Exception(await _friendly(e));
    }
    return null;
  }

  /// Sends the co-host invitation email (best effort — a failed email never
  /// blocks the in-app invite, which has already been created).
  Future<void> _sendInviteEmail({
    required String inviteeEmail,
    required String inviteeName,
    required String inviterName,
    required String sessionTitle,
  }) async {
    final email = inviteeEmail.trim();
    if (email.isEmpty || !email.contains('@')) return;
    try {
      await EmailService.instance.sendCoHostInviteEmail(
        recipientEmail: email,
        inviteeName: inviteeName,
        inviterName: inviterName,
        sessionTitle: sessionTitle,
      );
    } catch (e) {
      debugPrint('co-host invite email: $e');
    }
  }

  /// Publishes this host's mic/camera state into the session roster
  /// (live_session_hosts) so every participant sees the real mic-off /
  /// camera-off badges in the grid. Best effort — no-op when the
  /// 20261215000001 migration has not been applied yet.
  Future<void> updateMyMediaState(
    String sessionId, {
    required bool cameraOn,
    required bool micOn,
  }) async {
    try {
      await _sb.rpc('live_host_media_state', params: {
        'p_session_id': sessionId,
        'p_camera_on': cameraOn,
        'p_mic_on': micOn,
      });
    } catch (e) {
      debugPrint('updateMyMediaState: $e');
    }
  }

  /// Accepts/declines. Returns the session id when accepted (null otherwise).
  Future<String?> respondInvite(String inviteId, bool accept) async {
    try {
      final res = await _sb.rpc('live_respond_invite',
          params: {'p_invite_id': inviteId, 'p_accept': accept});
      if (res is Map && res['accepted'] == true) {
        return res['session_id']?.toString();
      }
    } catch (e) {
      throw Exception(await _friendly(e));
    }
    return null;
  }

  Future<List<LiveInvite>> myPendingInvites() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('live_invites')
          .select()
          .eq('invitee_uid', uid)
          .eq('status', 'pending')
          .gt('created_at', DateTime.now().toUtc().subtract(const Duration(minutes: 30)).toIso8601String())
          .order('created_at', ascending: false)
          .limit(10);
      return (rows as List)
          .map((r) => LiveInvite.fromMap(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('LiveService.myPendingInvites: $e');
      return [];
    }
  }

  // ── Chat + gifts ──────────────────────────────────────────────────────────

  Future<void> sendChat(String sessionId, String text) async {
    try {
      await _sb.rpc('live_send_chat',
          params: {'p_session_id': sessionId, 'p_content': text});
    } catch (e) {
      throw Exception(await _friendly(e));
    }
  }

  Future<(String?, String?)> sendGift(
      String sessionId, GiftItem gift, String recipientUid) async {
    try {
      final res = await _sb.rpc('live_send_gift', params: {
        'p_session_id': sessionId,
        'p_gift_id': gift.id,
        'p_recipient_uid': recipientUid,
      });
      if (res is Map) return (res['points_awarded']?.toString(), null);
      return (null, 'Unexpected server response');
    } catch (e) {
      return (null, await _friendly(e));
    }
  }

  // ── Audio voice room: gifting + paid entry ────────────────────────────────

  /// Sends [gift] to [recipientUid] inside an AUDIO voice room. Runs the same
  /// deployed send_gift wallet path as post/podcast gifting, then inserts a
  /// room_gift_events row that realtime-broadcasts the animation to everyone.
  Future<(String?, String?)> sendRoomGift(
      String roomId, GiftItem gift, String recipientUid) async {
    try {
      final res = await _sb.rpc('voice_room_send_gift', params: {
        'p_room_id': roomId,
        'p_gift_id': gift.id,
        'p_recipient_uid': recipientUid,
      });
      if (res is Map) return (res['points_awarded']?.toString(), null);
      return (null, 'Unexpected server response');
    } catch (e) {
      return (null, await _friendly(e));
    }
  }

  /// Realtime stream of gift events for an audio voice room — every client
  /// in the room receives these and shows the gift animation.
  RealtimeChannel subscribeRoomGifts(
      String roomId, void Function(RoomGiftEvent) onGift) {
    return _sb
        .channel('rgift_$roomId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'room_gift_events',
          filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'room_id',
              value: roomId),
          callback: (payload) {
            final rec = payload.newRecord;
            if (rec.isNotEmpty) {
              onGift(RoomGiftEvent.fromMap(Map<String, dynamic>.from(rec)));
            }
          },
        )
        .subscribe();
  }

  /// Paid-entry gate: returns (chargedCoins|null, reason|error). Call once on
  /// entering the room — the server never double-charges (unique per room+user).
  Future<(int?, String?)> joinVoiceRoom(String roomId) async {
    try {
      final res =
          await _sb.rpc('voice_room_join', params: {'p_room_id': roomId});
      if (res is Map) {
        return (
          (res['charged'] as num?)?.toInt() ?? 0,
          (res['reason'] ?? '')?.toString()
        );
      }
      return (null, 'Unexpected server response');
    } catch (e) {
      return (null, await _friendly(e));
    }
  }

  /// Admin: reads the configured paid-room commission percentage.
  Future<int?> getRoomEntryCommission() async {
    try {
      final rows = await _sb
          .from('v3_settings')
          .select('value')
          .eq('key', 'room_entry_admin_pct')
          .maybeSingle();
      final v = rows?['value'];
      if (v == null) return null;
      return int.tryParse(v.toString());
    } catch (e) {
      debugPrint('LiveService.getRoomEntryCommission: $e');
      return null;
    }
  }

  /// Admin: sets the paid-room commission percentage (0–90).
  Future<(bool, String?)> setRoomEntryCommission(int pct) async {
    try {
      await _sb.rpc('admin_set_room_entry_commission', params: {'p_pct': pct});
      return (true, null);
    } catch (e) {
      return (false, await _friendly(e));
    }
  }

  /// Admin: recent paid-room entry payments (revenue records).
  Future<List<RoomEntryPayment>> loadRoomEntryPayments({int limit = 100}) async {
    try {
      final rows = await _sb
          .from('room_entry_payments')
          .select()
          .order('created_at', ascending: false)
          .limit(limit);
      return rows
          .map((r) => RoomEntryPayment.fromMap(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('LiveService.loadRoomEntryPayments: $e');
      return [];
    }
  }

  Future<List<LiveComment>> recentComments(String sessionId, {int limit = 60}) async {
    try {
      final rows = await _sb
          .from('live_comments')
          .select()
          .eq('session_id', sessionId)
          .order('id', ascending: false)
          .limit(limit);
      final list = (rows as List)
          .map((r) => LiveComment.fromMap(Map<String, dynamic>.from(r)))
          .toList();
      return list.reversed.toList();
    } catch (e) {
      debugPrint('LiveService.recentComments: $e');
      return [];
    }
  }

  /// Realtime chat + gift events for one session.
  RealtimeChannel subscribeComments(
      String sessionId, void Function(LiveComment) onComment) {
    return _sb
        .channel('lchat_$sessionId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'live_comments',
          filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'session_id',
              value: sessionId),
          callback: (payload) {
            final rec = payload.newRecord;
            if (rec.isNotEmpty) {
              onComment(LiveComment.fromMap(Map<String, dynamic>.from(rec)));
            }
          },
        )
        .subscribe();
  }

  // ── Viewer presence ───────────────────────────────────────────────────────

  Future<int> heartbeat(String sessionId) async {
    try {
      final res = await _sb.rpc('live_viewer_heartbeat',
          params: {'p_session_id': sessionId});
      if (res is Map) return (res['viewers'] as num?)?.toInt() ?? 0;
    } catch (e) {
      debugPrint('LiveService.heartbeat: $e');
    }
    return 0;
  }

  Future<void> leaveViewer(String sessionId) async {
    try {
      await _sb.rpc('live_leave_viewer', params: {'p_session_id': sessionId});
    } catch (_) {}
  }

  Future<void> leaveHost(String sessionId) async {
    try {
      await _sb.rpc('live_leave_host', params: {'p_session_id': sessionId});
    } catch (e) {
      debugPrint('LiveService.leaveHost: $e');
    }
  }

  // ── Recording likes ───────────────────────────────────────────────────────

  Future<bool> toggleRecordingLike(String sessionId) async {
    final res = await _sb.rpc('live_toggle_recording_like',
        params: {'p_session_id': sessionId});
    return res is Map && res['liked'] == true;
  }

  Future<bool> isLikedByMe(String sessionId) async {
    try {
      final res = await _sb.rpc('live_is_liked_by_me',
          params: {'p_session_id': sessionId});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<List<LiveComment>> recordingComments(String sessionId) async {
    try {
      final rows = await _sb.rpc('live_recording_comments', params: {
        'p_session_id': sessionId,
        'p_limit': 100,
      });
      final list = (rows as List)
          .map((r) => LiveComment.fromMap(Map<String, dynamic>.from(r)))
          .toList();
      return list.reversed.toList();
    } catch (e) {
      debugPrint('LiveService.recordingComments: $e');
      return [];
    }
  }

  Future<void> sendRecordingComment(String sessionId, String text) =>
      sendChat(sessionId, text);

  // ── Local recording control (no external service — on-device pipeline) ───

  /// Starts recording. [layout] selects what the saved video shows:
  /// 'grid' — every host merged into the host grid; 'main' — only the main
  /// host's video, full screen.
  Future<void> recordingStart(String sessionId, {String layout = 'grid'}) async {
    try {
      await _sb.rpc('live_recording_start',
          params: {'p_session_id': sessionId, 'p_layout': layout});
    } catch (e) {
      throw Exception(await _friendly(e));
    }
  }

  Future<void> recordingStop(String sessionId) async {
    try {
      await _sb.rpc('live_recording_stop', params: {'p_session_id': sessionId});
    } catch (e) {
      throw Exception(await _friendly(e));
    }
  }

  /// Raw recording state: status/error plus chunk readiness counters
  /// (chunks / chunks_full / expected) used by the waiting processor.
  Future<Map<String, dynamic>> recordingStatus(String sessionId) async {
    try {
      final res = await _sb
          .rpc('live_recording_poll', params: {'p_session_id': sessionId})
          .timeout(const Duration(seconds: 12));
      if (res is Map) return Map<String, dynamic>.from(res);
    } catch (e) {
      debugPrint('LiveService.recordingStatus: $e');
    }
    return {};
  }

  /// Registers this host's recorded clip (live_recording_chunks).
  Future<void> recordingChunkSubmit(
    String sessionId, {
    required int offsetMs,
    required int durationSeconds,
    required String fileUrl,
    required int fileSize,
    bool audioOnly = false,
    String? fullFileUrl,
    int? fullDurationSeconds,
  }) async {
    await _sb.rpc('live_recording_chunk_submit', params: {
      'p_session_id': sessionId,
      'p_offset_ms': offsetMs,
      'p_duration_seconds': durationSeconds,
      'p_file_url': fileUrl,
      'p_file_size': fileSize,
      'p_audio_only': audioOnly,
      'p_full_file_url': fullFileUrl,
      'p_full_duration_seconds': fullDurationSeconds,
    }).timeout(const Duration(seconds: 20));
  }

  Future<LiveRecordingClaim?> recordingClaim(String sessionId) async {
    try {
      final res = await _sb
          .rpc('live_recording_claim', params: {'p_session_id': sessionId})
          .timeout(const Duration(seconds: 20));
      if (res is Map && res['ok'] == true) {
        return LiveRecordingClaim.fromMap(Map<String, dynamic>.from(res));
      }
    } catch (e) {
      debugPrint('LiveService.recordingClaim: $e');
    }
    return null;
  }

  Future<void> recordingComplete(
    String sessionId, {
    required String videoUrl,
    String? thumbUrl,
    required int durationSeconds,
    required int fileSize,
    String? youtubeVideoId,
    String? youtubeUrl,
  }) async {
    await _sb.rpc('live_recording_complete', params: {
      'p_session_id': sessionId,
      'p_video_url': videoUrl,
      'p_thumb_url': thumbUrl,
      'p_duration_seconds': durationSeconds,
      'p_file_size': fileSize,
      'p_youtube_video_id': youtubeVideoId,
      'p_youtube_url': youtubeUrl,
    }).timeout(const Duration(seconds: 20));
    // rev 23 — the session is now a visible podcast recording: tell the
    // profile Podcast tab (and any other listener) to refresh at once.
    LiveService.recordingsChanged.value++;
  }

  Future<void> recordingFail(String sessionId, String error) async {
    try {
      await _sb
          .rpc('live_recording_fail',
              params: {'p_session_id': sessionId, 'p_error': error})
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      debugPrint('LiveService.recordingFail: $e');
    }
  }

  // ── YouTube OAuth ─────────────────────────────────────────────────────────

  /// Hosts the OAuth consent URL the admin browser flow opens.
  ///
  /// Rev 17 — the redirect now lands on the `youtube-callback` Edge Function
  /// instead of the custom `shabdika://` scheme. A "Web application" OAuth
  /// client (the type every setup guide tells the admin to create) rejects
  /// custom URI schemes at the consent page with redirect_uri_mismatch, so
  /// the deep-link flow could never complete. An https redirect is always
  /// accepted; the function exchanges the code server-side and flips
  /// `youtube_connected`, which the admin panel's status poll picks up.
  static const youtubeRedirectUri =
      'https://bgfkcspiofokvgkriptv.supabase.co/functions/v1/youtube-callback';

  /// Legacy custom-scheme redirect — kept only for OAuth clients that are
  /// explicitly created as iOS/Android types (unused by the default flow).
  static const youtubeLegacyRedirectUri = 'shabdika://youtube-oauth';

  // Rev 18 — youtube.force-ssl joins upload: the "0 minutes" mode streams
  // LIVE to YouTube (liveBroadcasts/liveStreams are force-ssl operations),
  // while youtube.upload keeps the VOD upload path working. The channel
  // owner re-runs the connect flow ONCE to grant the extra permission.
  static const youtubeScope =
      'https://www.googleapis.com/auth/youtube.upload '
      'https://www.googleapis.com/auth/youtube.force-ssl';

  String youtubeConsentUrl(String clientId) =>
      'https://accounts.google.com/o/oauth2/v2/auth'
      '?client_id=${Uri.encodeComponent(clientId)}'
      '&redirect_uri=${Uri.encodeComponent(youtubeRedirectUri)}'
      '&response_type=code'
      '&scope=${Uri.encodeComponent(youtubeScope)}'
      '&access_type=offline'
      '&prompt=consent';

  /// LEGACY deep-link path — only used when the redirect was
  /// `shabdika://youtube-oauth` (iOS/Android-type OAuth clients). The default
  /// flow never calls this anymore: the Edge Function performs the exchange
  /// itself. Kept so an alternate client type keeps working without changes.
  Future<String?> exchangeYouTubeCode(String code) async {
    try {
      final res = await _sb.rpc('youtube_oauth_exchange', params: {'p_code': code});
      if (res is Map) return res['req']?.toString();
    } catch (e) {
      debugPrint('LiveService.exchangeYouTubeCode: $e');
    }
    return null;
  }

  Future<(bool ok, String? error)> pollYouTubeExchange(String reqId) async {
    try {
      final res = await _sb.rpc('youtube_oauth_poll',
          params: {'p_req_id': int.tryParse(reqId) ?? 0});
      if (res is Map) {
        return (res['ok'] == true, res['error']?.toString());
      }
    } catch (e) {
      return (false, await _friendly(e));
    }
    return (false, 'Unexpected response');
  }

  /// Refreshes the stored token server-side and returns a short-lived access
  /// token for the resumable upload. Allowed for admins and the recording
  /// processor only.
  Future<String?> youtubeAccessToken() async {
    final resReq = await _sb.rpc('youtube_token_request');
    if (resReq is! Map) return null;
    final reqId = (resReq['req'] as num?)?.toInt();
    if (reqId == null) return null;

    for (int i = 0; i < 20; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      final res = await _sb.rpc('youtube_token_poll', params: {'p_req_id': reqId});
      if (res is Map) {
        if (res['ok'] == true) return res['access_token']?.toString();
        if (res['waiting'] != true) return null;
      }
    }
    return null;
  }

  // ── YouTube LIVE — the "0 minutes" mode (rev 18) ──────────────────────────
  //
  // When the admin sets the in-app recording duration to 0, a podcast
  // session stores NOTHING in-app. The main host's Zego stream is relayed
  // (RTMP) to a YouTube liveBroadcast created through the youtube-live edge
  // function — the episode streams LIVE on YouTube while the room is on
  // air, and YouTube auto-archives it on stream end. The app keeps only a
  // mid-stream thumbnail; the Recordings grid shows that thumbnail with the
  // "visit YouTube" action, exactly like uploaded episodes.
  //
  // All heavy lifting happens server-side (tokens never reach the client);
  // the room only orchestrates and feeds the thumbnail frames.

  /// Creates the YouTube liveBroadcast + RTMP ingest for this session.
  /// Returns (broadcastId, ingestUrl) where ingestUrl is
  /// `ingestionAddress/streamName` — the RTMP URL the Zego relay pushes to.
  /// Privacy is decided server-side (the admin's live_youtube_privacy).
  ///
  /// rev 19 — THROWS with the real, actionable reason. The edge function
  /// answers failures with HTTP 400 + {error, description}; supabase turns
  /// that into a FunctionException whose details used to be swallowed into
  /// a generic "broadcast could not be created", leaving the host blind to
  /// causes like `liveStreamingNotEnabled`.
  Future<(String broadcastId, String ingestUrl)> youtubeLiveCreate(
      String sessionId, {
        required String title,
      }) async {
    Object? err;
    try {
      final res = await _sb.functions.invoke('youtube-live', body: {
        'action': 'create',
        'sessionId': sessionId,
        'title': title,
      });
      final m = Map<String, dynamic>.from(res.data as Map);
      if (m['ok'] == true) {
        final addr = (m['ingestAddress'] ?? '').toString();
        final name = (m['streamName'] ?? '').toString();
        final broadcastId = (m['broadcastId'] ?? '').toString();
        if (broadcastId.isNotEmpty && addr.isNotEmpty && name.isNotEmpty) {
          final url = addr.endsWith('/') ? '$addr$name' : '$addr/$name';
          return (broadcastId, url);
        }
        err = 'incomplete live setup from YouTube '
            '(missing ${broadcastId.isEmpty ? 'broadcast id' : 'RTMP ingest'})';
      } else {
        err = '${m['error'] ?? ''} ${m['description'] ?? ''}';
      }
    } catch (e) {
      err = e;
    }
    debugPrint('youtubeLiveCreate: $err');
    throw Exception(_friendlyLiveError(err));
  }

  /// rev 19 — maps a failed youtube-live `create` to a sentence the host
  /// can act on: the channel's LIVE switch (youtube.com/features), a missing
  /// OAuth scope (re-connect), or YouTube's own message. The edge function
  /// answers with JSON; functions_client hands that over either already
  /// decoded (details is a Map) or as a raw body string.
  String _friendlyLiveError(Object? e) {
    String raw = '';
    if (e is FunctionException) {
      final d = e.details;
      if (d is Map) {
        raw = (d['description'] ?? d['error'] ?? '').toString();
      } else {
        raw = d?.toString() ?? '';
        try {
          final m = jsonDecode(raw);
          if (m is Map) {
            raw = (m['description'] ?? m['error'] ?? '').toString();
          }
        } catch (_) {
          // Not JSON — keep the raw text; the reason often rides in it.
        }
      }
      if (raw.isEmpty) raw = 'HTTP ${e.status}';
    } else {
      raw = e?.toString() ?? '';
    }
    final low = raw.toLowerCase();
    if (low.contains('not enabled for live streaming') ||
        low.contains('livestreamingnotenabled')) {
      return 'LIVE is not enabled on your YouTube channel yet. Enable it at '
          'youtube.com/features (phone verification — YouTube can take up to '
          '24 hours to switch it on), then start the podcast again. '
          'Recording in-app meanwhile.';
    }
    if (low.contains('scope')) {
      return 'the connected channel has not granted the live permission — '
          'reconnect YouTube in Admin → YouTube once, then try again';
    }
    if (low.contains('not_connected')) {
      return 'YouTube is not connected — connect the channel in '
          'Admin → YouTube first';
    }
    // rev 23 — an expired/revoked connection (Google answers the token
    // refresh with invalid_grant; Testing-mode consent screens expire the
    // refresh token every 7 days) used to surface as a blind "HTTP 400".
    if (low.contains('invalid_grant')) {
      return 'the YouTube connection expired — reconnect the channel in '
          'Admin → YouTube once, then start the podcast again';
    }
    if (low.contains('forbidden')) {
      return 'only the main host or an admin can manage the YouTube live';
    }
    raw = raw.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    if (raw.isEmpty) return 'broadcast could not be created';
    return raw.length > 240 ? '${raw.substring(0, 240)}…' : raw;
  }

  /// Sets the live broadcast thumbnail (JPEG bytes, ≤2 MB). Non-fatal.
  Future<void> youtubeLiveThumbnail(String broadcastId, List<int> jpeg) async {
    if (broadcastId.isEmpty || jpeg.isEmpty || jpeg.length > 2 * 1024 * 1024) {
      return;
    }
    try {
      final res = await _sb.functions.invoke('youtube-live', body: {
        'action': 'thumbnail',
        'broadcastId': broadcastId,
        'thumbBase64': base64Encode(jpeg),
      });
      final m = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : null;
      if (m == null || m['ok'] != true) {
        debugPrint('youtubeLiveThumbnail: ${m?['error'] ?? 'failed'}');
      }
    } catch (e) {
      debugPrint('youtubeLiveThumbnail: $e');
    }
  }

  /// Transitions the broadcast to complete (autoStop usually fires first —
  /// 403/409 responses are treated as already-complete). Non-fatal.
  Future<void> youtubeLiveComplete(String broadcastId) async {
    if (broadcastId.isEmpty) return;
    try {
      final res = await _sb.functions.invoke('youtube-live', body: {
        'action': 'complete',
        'broadcastId': broadcastId,
      });
      final m = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : null;
      debugPrint('youtubeLiveComplete: ${m?['ok'] == true ? 'ok' : m?['error']}');
    } catch (e) {
      debugPrint('youtubeLiveComplete: $e');
    }
  }

  /// Persists the live session's final YouTube state — the session then
  /// lists exactly like an uploaded recording (thumbnail + visit-YouTube).
  Future<void> youtubeLiveSaved(
      String sessionId, {
        required String broadcastId,
        required String url,
        String? thumbUrl,
        int? durationSeconds,
      }) async {
    try {
      await _sb.rpc('live_recording_youtube_live_set', params: {
        'p_session_id': sessionId,
        'p_broadcast_id': broadcastId,
        'p_state': 'done',
        'p_url': url,
        'p_thumb_url': thumbUrl,
        'p_duration_seconds': durationSeconds,
      });
      // rev 23 — YouTube live became a listed recording: refresh listeners.
      LiveService.recordingsChanged.value++;
    } catch (e) {
      debugPrint('youtubeLiveSaved: $e');
    }
  }

  /// Marks the broadcast id on the session while the live is running.
  Future<void> youtubeLiveMarkStarted(
      String sessionId, String broadcastId) async {
    try {
      await _sb.rpc('live_recording_youtube_live_set', params: {
        'p_session_id': sessionId,
        'p_broadcast_id': broadcastId,
        'p_state': 'live',
      });
    } catch (e) {
      debugPrint('youtubeLiveMarkStarted: $e');
    }
  }

  // ── Recording pipeline (device side) ──────────────────────────────────────
  //
  //
  // LOCAL pipeline — no external recording service. The processor's own clip
  // is collected FIRST and the pipeline ALWAYS saves something as long as one
  // usable clip exists — a single-host session never waits for anybody:
  //   0. the processor submits its own clip (awaiting the room-side upload
  //      job instead of racing it)
  //   1. a short grace window for the other hosts' clips (never a blocker)
  //   2. claim → download the clips that exist (with byte progress)
  //   3. one clip → fast stream-copy trim; several clips → grid merge,
  //      falling back to the main host's own clip if the merge fails
  //   4. thumbnail → Supabase upload → live_recording_complete
  //   5. optional full-episode merge → YouTube upload

  /// Chunk-upload jobs in flight, one per session: the recorder stop is
  /// idempotent and the job may be triggered from the room AND from the
  /// processor — the processor awaits the running job instead of racing it.
  final Map<String, Future<List<String>>> _chunkJobs = {};

  /// Stops the local recorder (if still running), uploads this device's clip
  /// and registers it as a recording chunk. When YouTube uploads are enabled
  /// the FULL clip is uploaded afterwards as well. Returns the storage paths
  /// that were created (used for best-effort cleanup later). When a job for
  /// this session is already running, its result is returned instead of
  /// starting a second one.
  Future<List<String>> submitMyChunk(
    String sessionId, {
    required int offsetMs,
    required bool cameraOn,
  }) {
    final inflight = _chunkJobs[sessionId];
    if (inflight != null) return inflight;
    final job = _doSubmitMyChunk(sessionId,
        offsetMs: offsetMs, cameraOn: cameraOn);
    _chunkJobs[sessionId] = job;
    return job.whenComplete(() => _chunkJobs.remove(sessionId));
  }

  Future<List<String>> _doSubmitMyChunk(
    String sessionId, {
    required int offsetMs,
    required bool cameraOn,
  }) async {
    final storagePaths = <String>[];
    try {
      final file = await LiveChunkRecorder.instance.stopAndCollect();
      if (file == null) {
        debugPrint('submitMyChunk: no usable clip on this device');
        return storagePaths;
      }
      // Shabdika 3.0 — probe the FILE for a real video stream instead of
      // trusting the camera toggle. A clip captured with the camera toggled
      // on mid-recording (or off) registers with the truth so the grid merge
      // always includes every host's video correctly.
      final probeHasVideo = await FFmpegService().hasVideoStream(file.path);
      final audioOnly = probeHasVideo == null ? !cameraOn : !probeHasVideo;
      final cfg = await loadConfig();
      final fullSeconds =
          await FFmpegService().probeDurationSeconds(file.path);
      debugPrint('submitMyChunk: clip ${fullSeconds}s, offset ${offsetMs}ms');

      final tmp = await getTemporaryDirectory();

      // Shabdika 3.0 rev 14 (green-line fix, layer 2) — FULL DECODE GATE.
      // Zego's chunk writer encodes inside its native layer and a class of
      // device hardware encoders (confirmed: Samsung Galaxy A52s 5G /
      // Android 14, One UI 6.1) produces damaged GOPs that later render as
      // green horizontal bands. A full decode test catches bitstream damage
      // BEFORE the chunk leaves this device; a damaged clip is re-encoded
      // with the software libx264 ladder so every byte that reaches the
      // merge — and every viewer's download — is a clean, decodable stream.
      // Audio-only chunks carry no video, so they skip the video gate.
      File source = file;
      if (!audioOnly) {
        // rev 15: 300 s bound — full-session chunks (up to an hour) must
        // still get the decode gate, not silently time out of it.
        final clean = await FFmpegService().validateVideo(file.path,
            timeout: const Duration(minutes: 5));
        if (clean == false) {
          debugPrint('submitMyChunk: chunk has decode errors — software '
              're-encode before upload');
          final cleaned =
              File('${tmp.path}/live_clean_${sessionId}_$offsetMs.mp4');
          // `-t` far beyond the clip length → re-encode the WHOLE chunk.
          final ok = await FFmpegService()
              .trimVideoReencode(file.path, cleaned.path, 0x100000);
          if (ok && await cleaned.exists() && await cleaned.length() > 0) {
            debugPrint('submitMyChunk: damaged chunk re-encoded clean');
            source = cleaned;
          }
        }
      }
      // rev 19 — the window STAMPED on the session at record start decides
      // (the admin may flip the setting mid-session; the live config is only
      // a fallback when the session row cannot be read).
      int stampedInApp = cfg.recordingInAppSeconds;
      try {
        final s = await getSession(sessionId);
        final v = s?.recordingInAppSeconds;
        if (v != null && v >= 0) stampedInApp = v;
      } catch (_) {}

      // rev 20 — CASE C (admin turned YouTube OFF): the in-app recording is
      // NEVER cut at the duration limit — the full span stays inside the app
      // and nothing goes to YouTube. (Case B — YouTube on — keeps the admin's
      // in-app window and registers the FULL clip for the YouTube upload.)
      final noYtCut = !cfg.youtubeEnabled;

      // How much of this clip falls inside the in-app window.
      int keepSeconds = 0;
      if (noYtCut) {
        keepSeconds = fullSeconds > 0 ? fullSeconds : 7200;
      } else if (stampedInApp <= 0) {
        // 0-minute YouTube-live session that FELL BACK to a local recording.
        // The in-app file IS the full span — the merge then saves the whole
        // episode (claim.inAppSeconds <= 0 → maxSpan) and the YouTube path
        // reuses the same bytes. With the old code nothing was registered
        // here and the recording always failed with "No host clips were
        // received for this recording".
        keepSeconds = fullSeconds > 0 ? fullSeconds : 7200;
      } else if (fullSeconds > 0) {
        if (fullSeconds <= stampedInApp) {
          keepSeconds = fullSeconds;
        } else {
          keepSeconds = stampedInApp - (offsetMs / 1000).floor();
        }
      } else {
        // The probe failed but the capture EXISTS — never drop the clip:
        // assume it covers its slice of the in-app window (the merge trims
        // and pads every clip to the window anyway). A silently dropped clip
        // used to fail the whole recording with "No host clips were
        // received" even though this device had captured everything.
        keepSeconds =
            (stampedInApp - (offsetMs / 1000).floor()).clamp(1, stampedInApp);
      }

      String? keepUrl;
      int keepSize = 0;
      if (keepSeconds > 0) {
        File keep = source;
        if (keepSeconds < fullSeconds) {
          final trimmed =
              File('${tmp.path}/live_keep_${sessionId}_$offsetMs.mp4');
          var ok = await FFmpegService()
              .trimVideoCopy(source.path, trimmed.path, keepSeconds);
          if (!ok) {
            ok = await FFmpegService()
                .trimVideoReencode(source.path, trimmed.path, keepSeconds);
          }
          if (ok && await trimmed.exists() && await trimmed.length() > 0) {
            keep = trimmed;
          }
        }
        try {
          keepUrl = await _uploadToStorage(
              keep, 'live_recordings/chunks/$sessionId');
          keepSize = keep.lengthSync();
          storagePaths.add(_storagePathOf(keepUrl));
          await recordingChunkSubmit(
            sessionId,
            offsetMs: offsetMs,
            durationSeconds: keepSeconds,
            fileUrl: keepUrl,
            fileSize: keepSize,
            audioOnly: audioOnly,
          );
          debugPrint('submitMyChunk: in-app clip registered ($keepSeconds s, '
              'video=${!audioOnly})');
        } catch (e) {
          debugPrint('submitMyChunk: in-app clip upload failed: $e');
        }
      }

      // Full clip — the source of the YouTube episode.
      // Shabdika 3.0 rev 16 (YouTube >1-min fix): the FULL clip is now
      // registered for EVERY duration whenever YouTube uploads are enabled.
      // The old gate `keepSeconds != fullSeconds` skipped the registration
      // whenever the clip fit inside the admin's in-app window — recordings
      // at or under that window (300 s by default) then had NO full-file URL,
      // so the YouTube merge silently had nothing to upload for exactly the
      // clips that were "not longer than expected". When the in-app file is
      // already the full clip (keepSeconds == fullSeconds) its URL is reused
      // — no second upload of the same bytes.
      if (cfg.youtubeEnabled) {
        try {
          final isAlreadyFull =
              keepSeconds > 0 && keepSeconds == fullSeconds && keepUrl != null;
          final fullUrl = isAlreadyFull
              ? keepUrl!
              : await _uploadToStorage(
                  source, 'live_recordings/full/$sessionId');
          storagePaths.add(_storagePathOf(fullUrl));
          await recordingChunkSubmit(
            sessionId,
            offsetMs: offsetMs,
            durationSeconds: keepSeconds > 0 ? keepSeconds : fullSeconds,
            fileUrl: keepUrl ?? '',
            fileSize: keepSize,
            audioOnly: audioOnly,
            fullFileUrl: fullUrl,
            fullDurationSeconds: fullSeconds,
          );
          debugPrint('submitMyChunk: full clip registered for YouTube');
        } catch (e) {
          debugPrint('submitMyChunk: full clip upload failed: $e');
        }
      }
    } catch (e) {
      debugPrint('submitMyChunk: $e');
    }
    return storagePaths;
  }

  /// `…/object/public/<bucket>/<path>` → `<path>` (for storage cleanup).
  String _storagePathOf(String publicUrl) {
    final m = RegExp(r'/object/public/[^/]+/(.+)').firstMatch(publicUrl);
    return m?.group(1) ?? publicUrl;
  }

  /// Uploads a file into [folder] of the app media bucket and returns its
  /// public URL (thumbnails, chunk clips and finished recordings).
  Future<String> _uploadToStorage(File file, String folder) =>
      SupabaseService.instance.uploadMedia(
        file: file,
        path: folder,
        bucket: 'post_media',
        onStatus: (_) {},
      );

  /// The full post-live processing. [ownChunk] makes the processor submit its
  /// own clip first (the main host usually is still recording when the
  /// pipeline starts). [onProgress] receives 0..100 plus a status line.

  Future<bool> processRecording(
    String sessionId, {
    void Function(int progress, String status)? onProgress,
    ({int offsetMs, bool cameraOn})? ownChunk,
  }) async {
    bool fail(String msg) {
      recordingFail(sessionId, msg);
      onProgress?.call(0, msg);
      return false;
    }

    try {
      final tmp = await getTemporaryDirectory();

      // 0) Make sure OUR clip is in (2). The room-side upload job (if it is
      //    already running) is awaited, not raced — the main host's clip is
      //    guaranteed to be registered before anything else is decided.
      if (ownChunk != null) {
        onProgress?.call(2, 'Collecting your clip…');
        final inflight = _chunkJobs[sessionId];
        if (inflight != null) {
          onProgress?.call(3, 'Uploading your clip…');
          try {
            await inflight.timeout(const Duration(minutes: 4),
                onTimeout: () => const <String>[]);
          } catch (_) {}
        } else {
          await submitMyChunk(sessionId,
                  offsetMs: ownChunk.offsetMs, cameraOn: ownChunk.cameraOn)
              .timeout(const Duration(minutes: 5), onTimeout: () => <String>[]);
        }
      }

      // 1) SHORT grace window for the other hosts' clips (4 → 9). The saved
      //    video never depends on them: hosts that crashed, left early or
      //    are on slow connections cannot block or stall the recording.
      onProgress?.call(4, 'Checking host clips…');
      final graceDeadline = DateTime.now().add(const Duration(seconds: 15));
      while (DateTime.now().isBefore(graceDeadline)) {
        final st = await recordingStatus(sessionId);
        final expected = max(((st['expected'] as num?)?.toInt() ?? 1), 1);
        final have = (st['chunks'] as num?)?.toInt() ?? 0;
        final status = (st['status'] ?? '').toString();
        if (have >= expected ||
            (have > 0 && status != 'recording') ||
            status == 'processing' ||
            status == 'failed') {
          break;
        }
        final left = graceDeadline.difference(DateTime.now()).inSeconds;
        onProgress?.call(min(9, 4 + ((15 - left) ~/ 3)),
            have > 0
                ? 'Waiting for host clips ($have of $expected received)…'
                : 'Waiting for host clips…');
        await Future.delayed(const Duration(seconds: 3));
      }

      // 2) Claim + download every clip that exists (10 → 40).
      var claim = await recordingClaim(sessionId);
      if (claim == null) {
        // A previous attempt may have marked the session 'failed' — the
        // upgraded claim RPC accepts a retry while nothing is saved yet.
        final st = await recordingStatus(sessionId);
        final status = (st['status'] ?? '').toString();
        if (status == 'saved') {
          onProgress?.call(100, 'This recording was already saved');
          return true;
        }
        claim = await recordingClaim(sessionId);
        if (claim == null) {
          return fail(status == 'saved'
              ? 'This recording was already saved'
              : 'Recording could not be claimed');
        }
      }
      var usableAll = claim.chunks.where((c) => c.fileUrl.isNotEmpty).toList();

      // Last resort: nothing registered yet but this device captured a clip —
      // hand it in right now (one more upload attempt) and re-claim.
      if (usableAll.isEmpty && ownChunk != null) {
        onProgress?.call(10, 'Retrying your clip upload…');
        await submitMyChunk(sessionId,
                offsetMs: ownChunk.offsetMs, cameraOn: ownChunk.cameraOn)
            .timeout(const Duration(minutes: 5), onTimeout: () => <String>[]);
        await recordingClaim(sessionId);
        claim = await recordingClaim(sessionId) ?? claim;
        usableAll = claim.chunks.where((c) => c.fileUrl.isNotEmpty).toList();
      }
      if (usableAll.isEmpty) {
        return fail('No host clips were received for this recording');
      }

      // Layout: 'main' saves ONLY the main host's video, full screen.
      // 'grid' (default) merges every host clip into the host grid.
      List<LiveRecordingChunk> usable = usableAll;
      if (claim.mainOnlyLayout) {
        final session = await getSession(sessionId);
        final hostUid = session?.hostUid ?? '';
        final hostChunk = usableAll.where((c) => c.uid == hostUid).toList();
        if (hostChunk.isEmpty) {
          // The main host never produced a clip — fall back to the grid merge
          // rather than saving nothing.
          debugPrint('processRecording: main layout without a main-host clip');
        } else {
          usable = hostChunk;
        }
      }

      final localPaths = <String>[];
      for (var i = 0; i < usable.length;) {
        final c = usable[i];
        onProgress?.call(
            10 + (i * 28 ~/ usable.length), 'Downloading ${c.name}…');
        final dest = File(
            '${tmp.path}/live_dl_${sessionId}_$i.${c.audioOnly ? "m4a" : "mp4"}');
        try {
          await _downloadTo(c.fileUrl, dest,
              onProgress: (frac) => onProgress?.call(
                  10 + ((i + frac) * 28 ~/ usable.length),
                  'Downloading ${c.name}…'));
          localPaths.add(dest.path);
          i++;
        } catch (e) {
          // A clip that fails to download is dropped, not fatal — as long as
          // one clip survives, the recording is still saved.
          usable.removeAt(i);
          debugPrint('processRecording: dropped ${c.name}: $e');
          if (usable.isEmpty) {
            return fail('Could not download a host clip: $e');
          }
        }
      }

      // The in-app window — never longer than what the hosts actually cover.
      // inAppSeconds == 0 is the YouTube-live mode; if the live relay failed
      // and the pipeline fell back to a LOCAL recording (see the room), the
      // fallback saves the full span rather than nothing.
      // rev 20 — CASE C: when YouTube uploads are disabled by the admin the
      // saved recording is NEVER cut at the duration limit (maxSpan wins).
      int maxSpan = 0;
      for (final c in usable) {
        final end = (c.offsetMs / 1000).floor() + c.durationSeconds;
        if (end > maxSpan) maxSpan = end;
      }
      int keepSeconds;
      try {
        keepSeconds = (await loadConfig()).youtubeEnabled
            ? claim.inAppSeconds
            : maxSpan;
      } catch (_) {
        keepSeconds = claim.inAppSeconds;
      }
      if (keepSeconds <= 0) keepSeconds = maxSpan;
      if (maxSpan > 0 && maxSpan < keepSeconds) keepSeconds = maxSpan;

      // Shabdika 3.0 — probe every downloaded clip for a REAL video stream so
      // the merge layout matches the files, not the registration flags. A
      // host whose camera came on mid-recording used to be dropped from the
      // grid (flag said audio-only), and a video-less "video" clip could
      // break the whole grid merge — both fixed by trusting the file.
      final clipHasVideo = <bool>[];
      for (var i = 0; i < usable.length; i++) {
        final probe = await FFmpegService().hasVideoStream(localPaths[i]);
        final truth = probe ?? !usable[i].audioOnly;
        clipHasVideo.add(truth);
        if (truth == usable[i].audioOnly) {
          debugPrint('processRecording: clip ${usable[i].name} audioOnly flag '
              'corrected to ${!truth}');
        }
      }

      // 3) Produce the final video (40 → 65). One A/V clip → fast stream-copy
      //    trim (no merge) — a single-host session always finishes. Several
      //    clips → grid merge; if that fails, fall back to the main host's
      //    own clip so the recording is ALWAYS saved.
      // Non-final: the raw-copy fallback is swapped for its compressed
      // re-encode below before upload.
      File merged = File('${tmp.path}/live_merged_$sessionId.mp4');
      // True when the merge fell back to a stream-copy trim — that keeps the
      // camera's raw bitrate (often 10–20 Mbps), so the file is re-encoded
      // below before upload (see the optimization step after the merge).
      bool mergedIsRawCopy = false;
      final avIdx = clipHasVideo.indexWhere((hasVideo) => hasVideo);
      LiveRecordingChunk fallbackClip =
          avIdx >= 0 ? usable[avIdx] : usable.first;

      if (usable.length == 1 && clipHasVideo.first) {
        onProgress?.call(40, 'Building your recording…');
        final copied =
            await FFmpegService()
                .trimVideoCopy(localPaths.first, merged.path, keepSeconds);
        final ok = copied ||
            await FFmpegService()
                .trimVideoReencode(localPaths.first, merged.path, keepSeconds);
        if (!ok) return fail('The recording could not be prepared');
        mergedIsRawCopy = copied;
      } else {
        onProgress?.call(40, 'Building your recording…');
        final inputs = <LiveChunkInput>[];
        for (var i = 0; i < usable.length; i++) {
          inputs.add(LiveChunkInput(
            path: localPaths[i],
            offsetSec: usable[i].offsetMs / 1000.0,
            audioOnly: !clipHasVideo[i],
          ));
        }
        final mergedOk = await FFmpegService().mergeLiveGrid(
            chunks: inputs,
            outputPath: merged.path,
            maxSeconds: keepSeconds,
            onProgress: (f) => onProgress
                ?.call(40 + (f * 25).round(), 'Building your recording…'));
        if (!mergedOk) {
          // Grid merge failed — save the main host's own video instead of
          // failing the recording outright.
          onProgress?.call(45, 'Merging failed — saving your camera…');
          final fbPath = localPaths[usable.indexOf(fallbackClip)];
          final copied =
              await FFmpegService()
                  .trimVideoCopy(fbPath, merged.path, keepSeconds);
          final ok = copied ||
              await FFmpegService()
                  .trimVideoReencode(fbPath, merged.path, keepSeconds);
          if (!ok) return fail('The recording could not be merged');
          mergedIsRawCopy = copied;
          debugPrint('processRecording: grid merge failed — saved the '
              'fallback clip from ${fallbackClip.name}');
        }
      }

      // Bandwidth: a stream-copy trim keeps the camera's raw bitrate, and
      // every viewer downloads the stored recording. Re-encode the raw-copy
      // fallback at CRF 26/720p so it matches the grid-merged output size
      // (typically 50–75% smaller). Failures keep the trimmed file — saving
      // the recording always wins over saving bytes.
      if (mergedIsRawCopy) {
        onProgress?.call(58, 'Optimizing recording…');
        final compPath = '${tmp.path}/live_merged_opt_$sessionId.mp4';
        final comp = await FFmpegService().compressVideo720(
            merged.path, compPath,
            durationSec: keepSeconds > 0 ? keepSeconds : null,
            onProgress: (f) => onProgress
                ?.call(58 + (f * 6).round(), 'Optimizing recording…'));
        if (comp != null &&
            await File(comp).exists() &&
            await File(comp).length() > 0) {
          try {
            await merged.delete();
          } catch (_) {}
          merged = File(comp);
        } else {
          // rev 20 — glitch-line hardening: the stream-copy trim is NOT a
          // normalized stream — it keeps whatever profile / color range the
          // camera encoder produced, and exactly that class of raw stream is
          // what the strict decoders on some devices render with lines. If
          // the compressor failed, re-encode through the baseline /
          // macroblock-aligned / limited-range ladder instead of shipping
          // raw bytes. Only if even that fails does the raw trim ship (the
          // recording must always survive).
          final safePath = '${tmp.path}/live_merged_safe_$sessionId.mp4';
          final safe = await FFmpegService()
              .trimVideoReencode(merged.path, safePath, 1 << 20);
          if (safe &&
              await File(safePath).exists() &&
              await File(safePath).length() > 0) {
            try {
              await merged.delete();
            } catch (_) {}
            merged = File(safePath);
            debugPrint('processRecording: compressor failed — saved the '
                'baseline-normalized re-encode instead of the raw copy');
          }
        }
      }

      // 4) Thumbnail + upload (65 → 92).
      // Shabdika 3.0 rev 16: the thumbnail is captured from the MIDDLE of
      // the recording (duration / 2), not second 1 — the client explicitly
      // wants a representative frame of the discussion, and the middle of
      // the episode is where the conversation is in full flow.
      onProgress?.call(65, 'Saving recording…');
      String? thumbUrl;
      try {
        final dur = await FFmpegService().probeDurationSeconds(merged.path);
        final midSec = dur > 2 ? (dur ~/ 2) : 1;
        final thumb = await FFmpegService().videoSnapshot(
            merged.path, '${tmp.path}/live_thumb_$sessionId.jpg',
            atSecond: midSec);
        if (thumb != null) {
          thumbUrl = await _uploadToStorage(File(thumb), 'covers');
        }
      } catch (e) {
        debugPrint('thumbnail: $e');
      }

      final uploadMb = (merged.lengthSync() / (1024 * 1024)).round();
      String? videoUrl;
      try {
        onProgress?.call(70,
            'Uploading recording ($uploadMb MB) — this can take a few minutes');
        videoUrl = await _uploadToStorage(merged, 'live_recordings');
      } catch (e) {
        return fail('Could not save the recording: $e');
      }
      onProgress?.call(80, 'Finishing up…');

      // 5) Full episode → YouTube (80 → 97).
      //
      // REV 18 — THE 86% FIX. The old path merged the FULL clips through
      // mergeLiveGrid with no progress callback and no single-clip shortcut:
      // every input first ran a silent full-decode sanitize pass, then the
      // whole episode was re-encoded, then the output was decode-validated —
      // minutes of work at a frozen "86%" (the bar even REGRESSED there,
      // because the in-app save had already shown 92). For a 1–4 minute
      // episode that stall could exceed ten minutes with zero feedback.
      //
      // Root-cause fixes:
      //   • ONE full clip (the single-host case — the overwhelming majority)
      //     is uploaded DIRECTLY: YouTube re-encodes every upload anyway,
      //     so the raw camera file is both faster AND better quality.
      //     No sanitize, no re-encode, no re-validation — zero ffmpeg.
      //   • Multi-host episodes keep the grid merge, now WITH live progress
      //     (84 → 90) driven from ffmpeg statistics.
      //   • The full scale is remapped so the bar never moves backwards:
      //     download 80 → 84, build 84 → 90, YouTube upload 90 → 97.
      String? ytVideoId;
      String? ytUrl;
      if (claim.youtubeUpload) {
        try {
          // Downloaded full-episode files, aligned with their `usable` index.
          final fullByIndex = <int, String>{};
          for (var i = 0; i < usable.length; i++) {
            final url = usable[i].fullFileUrl ?? usable[i].fileUrl;
            if (url.isEmpty) continue;
            final dest = File(
                '${tmp.path}/live_fulldl_${sessionId}_$i.${usable[i].audioOnly ? "m4a" : "mp4"}');
            final base = 80 + (i * 4 ~/ usable.length);
            await _downloadTo(url, dest,
                onProgress: (f) => onProgress?.call(base + (f * 4 ~/ usable.length),
                    'Downloading ${usable[i].name} (full)…'));
            fullByIndex[i] = dest.path;
          }
          if (fullByIndex.isNotEmpty) {
            File fullFile = File('${tmp.path}/live_full_$sessionId.mp4');
            final videoFulls = fullByIndex.entries
                .where((e) => !usable[e.key].audioOnly)
                .toList();
            if (videoFulls.length == 1 && fullByIndex.length == 1) {
              // FAST PATH — the single host's clip IS the episode. YouTube
              // re-encodes every upload anyway, so the raw camera file is
              // both FASTER (zero ffmpeg) and HIGHER QUALITY than the old
              // sanitize → re-encode → re-validate pipeline.
              onProgress?.call(84, 'Preparing the full episode…');
              await File(videoFulls.first.value).copy(fullFile.path);
              // rev 20 — glitch-line hardening: gate the raw clip before
              // YouTube gets it. A bitstream this phone decodes cleanly can
              // still damage YouTube's transcode (and every device that then
              // plays the video). Decode damage → re-encode through the
              // clean baseline ladder first (the gate is fast; the re-encode
              // only runs when damage was actually found).
              final clean = await FFmpegService().validateVideo(fullFile.path,
                  timeout: const Duration(minutes: 5));
              if (clean == false) {
                final cleaned =
                    File('${tmp.path}/live_full_clean_$sessionId.mp4');
                final ok = await FFmpegService().trimVideoReencode(
                    fullFile.path, cleaned.path, 1 << 20);
                if (ok &&
                    await cleaned.exists() &&
                    await cleaned.length() > 0) {
                  try {
                    await fullFile.delete();
                  } catch (_) {}
                  fullFile = cleaned;
                  debugPrint('processRecording: full clip had decode damage '
                      '— re-encoded clean for YouTube');
                }
              }
            } else {
              onProgress?.call(84, 'Building the full episode…');
              final inputs = <LiveChunkInput>[];
              for (final e in fullByIndex.entries) {
                inputs.add(LiveChunkInput(
                  path: e.value,
                  offsetSec: usable[e.key].offsetMs / 1000.0,
                  audioOnly: usable[e.key].audioOnly,
                ));
              }
              final mergedOk = await FFmpegService().mergeLiveGrid(
                chunks: inputs,
                outputPath: fullFile.path,
                onProgress: (f) => onProgress?.call(
                    84 + (f * 6).round(), 'Building the full episode…'),
              );
              if (!mergedOk || !await fullFile.exists()) {
                // Merge failed — fall back to the main host's clip so the
                // episode still reaches YouTube rather than nothing.
                debugPrint('processRecording: full merge failed — uploading '
                    'the main clip directly');
                final first = fullByIndex.entries
                    .where((e) => !usable[e.key].audioOnly)
                    .firstOrNull;
                if (first == null) {
                  fullByIndex.clear();
                } else {
                  await File(first.value).copy(fullFile.path);
                }
              }
            }
            if (await fullFile.exists()) {
              onProgress?.call(90, 'Uploading full episode to YouTube…');
              ytVideoId = await uploadToYouTube(
                file: fullFile,
                title: '${claim.hostName} — ${claim.title} (Shabdika Podcast)',
                description: 'Recorded live on Shabdika Podcast.',
                privacy: claim.youtubePrivacy,
                thumbnailFile: File('${tmp.path}/live_thumb_$sessionId.jpg'),
                onProgress: (p) => onProgress?.call(
                    90 + (p * 0.07).round(), 'Uploading full episode to YouTube…'),
              );
              if (ytVideoId != null) {
                ytUrl = 'https://youtube.com/watch?v=$ytVideoId';
              }
            }
          } else {
            debugPrint('processRecording: no full clips downloaded — '
                'skipping the YouTube upload');
          }
        } catch (e) {
          debugPrint('YouTube upload failed: $e');
          // The in-app recording is still saved — partial success.
        }
      }

      // 6) Finalize.
      await recordingComplete(
        sessionId,
        videoUrl: videoUrl,
        thumbUrl: thumbUrl,
        durationSeconds: keepSeconds,
        fileSize: merged.lengthSync(),
        youtubeVideoId: ytVideoId,
        youtubeUrl: ytUrl,
      );
      onProgress?.call(97, 'Wrapping up…');
      _cleanupLocalFiles(tmp, sessionId);
      onProgress?.call(100, 'Recording saved');
      return true;
    } catch (e) {
      return fail('Recording processing failed: $e');
    }
  }

  Future<void> _downloadTo(String url, File dest,
      {void Function(double fraction)? onProgress}) async {
    if (await dest.exists()) await dest.delete();
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url))..followRedirects = true;
      final res = await client.send(req).timeout(const Duration(minutes: 10));
      if (res.statusCode >= 300) {
        throw Exception('download failed (${res.statusCode})');
      }
      final total = res.contentLength;
      int received = 0;
      final sink = dest.openWrite();
      try {
        // A stalled connection used to hang the pipeline forever — no event
        // for 45 s aborts the download (the clip is dropped, not fatal).
        await for (final chunk
            in res.stream.timeout(const Duration(seconds: 45),
                onTimeout: (EventSink<List<int>> esink) {
          esink.addError(Exception('download stalled'));
          esink.close();
        })) {
          received += chunk.length;
          sink.add(chunk);
          if (onProgress != null && total != null && total > 0) {
            onProgress(received / total);
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
    } finally {
      client.close();
    }
    if (!await dest.exists() || await dest.length() == 0) {
      throw Exception('downloaded clip is empty');
    }
  }

  void _cleanupLocalFiles(Directory tmp, String sessionId) {
    try {
      for (final f in tmp.listSync()) {
        if (f.path.contains(sessionId) &&
            (f.path.contains('live_dl_') ||
                f.path.contains('live_fulldl_') ||
                f.path.contains('live_merged_') ||
                f.path.contains('live_full_') ||
                f.path.contains('live_keep_') ||
                f.path.contains('live_thumb_'))) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Resumable CHUNKED upload to the YouTube Data API v3. Returns the video
  /// id, or throws when the upload could not be completed.
  ///
  /// Shabdika 3.0 rev 16 (the ">1 minute" fix): the old implementation sent
  /// the whole file as ONE PUT with one 30-minute timeout — long podcast
  /// episodes (bigger files, slower mobile uplinks) failed outright, and
  /// any transient network error killed the entire episode upload. This
  /// implementation follows Google's resumable-upload protocol exactly:
  ///
  ///   1. initiate the resumable session (metadata only) → upload URL
  ///   2. PUT the file in 8 MB chunks, each with a Content-Range header
  ///   3. 308 Resume Incomplete → next chunk (honor the server's Range)
  ///   4. 200/201 on the final chunk → upload complete, video id returned
  ///   5. 401 → the access token expired mid-upload → refresh, retry the
  ///      SAME chunk (works for uploads of any length)
  ///   6. 5xx / network error → retry the SAME chunk with backoff — an
  ///      interrupted hour-long episode resumes instead of restarting
  ///
  /// A 1-minute clip and a 1-hour episode take the exact same path; there
  /// is no code path that treats long videos differently.
  Future<String?> uploadToYouTube({
    required File file,
    required String title,
    required String description,
    required String privacy,
    File? thumbnailFile,
    void Function(double progress)? onProgress,
  }) async {
    // `token` is assigned inside the onToken closure below, and Dart's flow
    // analysis refuses to promote a closure-assigned variable — so declare it
    // non-nullable up front (the fetch result is null-checked into it).
    final fetched = await youtubeAccessToken();
    if (fetched == null) throw Exception('Could not get a YouTube access token');
    String token = fetched;

    const chunkSize = 8 * 1024 * 1024; // 8 MB per PUT — memory-bounded.
    final total = file.lengthSync();
    if (total <= 0) throw Exception('The recording file is empty');

    final client = http.Client();
    try {
      final metadata = {
        'snippet': {
          'title': title.length > 100 ? title.substring(0, 100) : title,
          'description': description.length > 5000
              ? description.substring(0, 5000)
              : description,
          'categoryId': '22',
        },
        'status': {
          'privacyStatus': privacy,
          'selfDeclaredMadeForKids': false,
        },
      };

      // 1) Initiate the resumable session.
      final initReq = http.Request(
        'POST',
        Uri.parse(
            'https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status'),
      )
        ..headers['Authorization'] = 'Bearer $token'
        ..headers['Content-Type'] = 'application/json; charset=UTF-8'
        ..headers['X-Upload-Content-Length'] = '$total'
        ..headers['X-Upload-Content-Type'] = 'video/mp4'
        ..body = jsonEncode(metadata);

      final initRes = await client.send(initReq).timeout(const Duration(seconds: 30));
      final uploadUri = initRes.headers['location'] ??
          initRes.headers['Location'];
      if (initRes.statusCode != 200 || uploadUri == null) {
        final body = await http.Response.fromStream(initRes);
        throw Exception('YouTube init failed (${initRes.statusCode}): ${body.body.substring(0, body.body.length.clamp(0, 300))}');
      }

      // 2) Stream the file chunk by chunk.
      final raf = await file.open();
      try {
        var pos = 0;
        while (pos < total) {
          final remaining = total - pos;
          final len = remaining < chunkSize ? remaining : chunkSize;
          await raf.setPosition(pos);
          final data = await raf.read(len);
          if (data.isEmpty) {
            throw Exception('Recording file ended early at byte $pos');
          }
          final r = await _uploadYouTubeChunk(
            client: client,
            uploadUri: uploadUri,
            token: () => token,
            onToken: (t) => token = t,
            refresh: youtubeAccessToken,
            data: data,
            start: pos,
            total: total,
            onProgress: onProgress,
          );
          if (r.id != null) {
            // Rev 17 — brand the episode with its own middle-frame thumbnail
            // so YouTube's grid shows the real recording, not an auto frame.
            await _setYouTubeThumbnail(
              client: client,
              videoId: r.id!,
              token: () => token,
              onToken: (t) => token = t,
              refresh: youtubeAccessToken,
              thumb: thumbnailFile,
            );
            return r.id;
          }
          pos = r.next;
        }
        // Every byte acknowledged without a 2xx (rare 308-on-final-chunk) —
        // an empty PUT asks the server to process what it holds.
        for (var i = 0; i < 3; i++) {
          final id = await _finalizeYouTubeUpload(
            client: client,
            uploadUri: uploadUri,
            token: () => token,
            total: total,
          );
          if (id != null) {
            await _setYouTubeThumbnail(
              client: client,
              videoId: id,
              token: () => token,
              onToken: (t) => token = t,
              refresh: youtubeAccessToken,
              thumb: thumbnailFile,
            );
            return id;
          }
          await Future<void>.delayed(const Duration(seconds: 3));
        }
        throw Exception('YouTube upload did not finalize');
      } finally {
        await raf.close();
      }
    } finally {
      client.close();
    }
  }

  /// PUTs one 8 MB chunk of the resumable session and returns the NEXT
  /// confirmed byte position (plus the video id when the 2xx completion
  /// response carried it). Handles 308 (continue), 401/403 (token refresh),
  /// 5xx and network drops (same-chunk retry with backoff).
  Future<({int next, String? id})> _uploadYouTubeChunk({
    required http.Client client,
    required String uploadUri,
    required String Function() token,
    required void Function(String) onToken,
    required Future<String?> Function() refresh,
    required Uint8List data,
    required int start,
    required int total,
    required void Function(double)? onProgress,
  }) async {
    var pos = start;
    var attempt = 0;
    while (true) {
      try {
        final req = http.Request('PUT', Uri.parse(uploadUri))
          ..headers['Authorization'] = 'Bearer ${token()}'
          ..headers['Content-Type'] = 'application/octet-stream'
          ..headers['Content-Length'] = '${data.length}'
          ..headers['Content-Range'] =
              'bytes $pos-${pos + data.length - 1}/$total'
          ..bodyBytes = data;

        final res = await client
            .send(req)
            .timeout(const Duration(minutes: 10));

        if (res.statusCode == 308) {
          // Resume Incomplete — the server acknowledges this range. Honor
          // the confirmed byte from the Range header (normally the whole
          // chunk; a partial accept resumes from exactly there).
          final range = res.headers['range'] ?? res.headers['Range'];
          var confirmed = pos + data.length - 1;
          final m = RegExp(r'bytes=0-(\d+)').firstMatch(range ?? '');
          if (m != null) {
            confirmed = int.tryParse(m.group(1)!) ?? confirmed;
          }
          final next = confirmed + 1;
          onProgress?.call((next / total).clamp(0.0, 1.0));
          return (next: next, id: null);
        } else if (res.statusCode == 401 || res.statusCode == 403) {
          // The access token expired mid-upload (long episodes). Refresh
          // and retry the SAME chunk.
          attempt++;
          final t = await refresh();
          if (t == null) throw Exception('YouTube token expired mid-upload');
          onToken(t);
        } else if (res.statusCode >= 500) {
          // Transient server error — retry the same chunk.
          attempt++;
          await _ytBackoff(attempt);
        } else if (res.statusCode >= 200 && res.statusCode < 300) {
          // Upload complete — the body carries the video resource.
          final body = await http.Response.fromStream(res);
          final id =
              (jsonDecode(body.body) as Map<String, dynamic>)['id']?.toString();
          onProgress?.call(1.0);
          // No further chunks — signal completion.
          return (next: total, id: id);
        } else {
          final body = await http.Response.fromStream(res);
          throw Exception('YouTube upload failed (${res.statusCode}): '
              '${body.body.length > 200 ? body.body.substring(0, 200) : body.body}');
        }
      } on TimeoutException {
        attempt++;
        await _ytBackoff(attempt);
      } on http.ClientException {
        // Network dropped mid-chunk — the resumable session keeps the
        // already-uploaded bytes; retry the SAME chunk.
        attempt++;
        await _ytBackoff(attempt);
      }
      if (attempt > 5) {
        throw Exception('YouTube upload failed after repeated network '
            'errors');
      }
    }
  }

  /// Empty-PUT finalize probe for the rare case where every byte was
  /// acknowledged (308) but no 2xx arrived. Returns the video id, or null
  /// when the server still reports the upload incomplete.
  Future<String?> _finalizeYouTubeUpload({
    required http.Client client,
    required String uploadUri,
    required String Function() token,
    required int total,
  }) async {
    final req = http.Request('PUT', Uri.parse(uploadUri))
      ..headers['Authorization'] = 'Bearer ${token()}'
      ..headers['Content-Type'] = 'application/octet-stream'
      ..headers['Content-Length'] = '0'
      ..headers['Content-Range'] = 'bytes */$total';
    final res = await client.send(req).timeout(const Duration(minutes: 2));
    final body = await http.Response.fromStream(res);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return (jsonDecode(body.body) as Map<String, dynamic>)['id']
          ?.toString();
    }
    return null;
  }

  /// Rev 17 — pushes the episode's own middle-frame thumbnail onto the
  /// uploaded YouTube video via `thumbnails.set` (allowed by the
  /// youtube.upload scope). NON-FATAL by design: a failed thumbnail push
  /// never fails the upload — YouTube's auto frame stays in that case.
  Future<void> _setYouTubeThumbnail({
    required http.Client client,
    required String videoId,
    required String Function() token,
    required void Function(String) onToken,
    required Future<String?> Function() refresh,
    File? thumb,
  }) async {
    if (thumb == null) return;
    try {
      if (!await thumb.exists()) return;
      final bytes = await thumb.readAsBytes();
      if (bytes.isEmpty || bytes.lengthInBytes > 2 * 1024 * 1024) return;
      for (var attempt = 0; attempt < 2; attempt++) {
        final req = http.Request(
          'POST',
          Uri.parse('https://www.googleapis.com/upload/youtube/v3/thumbnails/'
              'set?videoId=$videoId'),
        )
          ..headers['Authorization'] = 'Bearer ${token()}'
          ..headers['Content-Type'] = 'image/jpeg'
          ..bodyBytes = bytes;
        final res = await client.send(req).timeout(const Duration(seconds: 60));
        if (res.statusCode >= 200 && res.statusCode < 300) return;
        if (res.statusCode == 401 || res.statusCode == 403) {
          final t = await refresh();
          if (t == null) return;
          onToken(t);
          continue;
        }
        return; // Other errors — keep YouTube's auto thumbnail.
      }
    } catch (e) {
      debugPrint('YouTube thumbnail set (non-fatal): $e');
    }
  }

  /// Backoff between chunk retries: 2, 4, 8, 16, 30 s (capped).
  Future<void> _ytBackoff(int attempt) async {
    final secs = const [2, 4, 8, 16, 30];
    final s = attempt <= secs.length ? secs[attempt - 1] : 30;
    debugPrint('YouTube upload: retrying chunk in ${s}s (attempt $attempt)');
    await Future<void>.delayed(Duration(seconds: s));
  }

  // ── Search (invite sheet) ─────────────────────────────────────────────────

  /// Smart host search: partial display-name + @username matching, exact
  /// username matches ranked first, with profile info (username, photo, Gold
  /// badge) so same-name users are distinguishable. Runs through the
  /// `live_search_users` SECURITY DEFINER RPC; falls back to a direct query
  /// when the RPC has not been applied yet.
  Future<List<Map<String, dynamic>>> searchUsers(String query,
      {int limit = 20}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    try {
      final res = await _sb.rpc('live_search_users',
          params: {'p_query': q, 'p_limit': limit});
      if (res is List) {
        return res
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
      }
    } catch (e) {
      debugPrint('LiveService.searchUsers(rpc): $e');
    }
    // Fallback — direct table query with the columns that actually exist.
    try {
      final rows = await _sb
          .from('users')
          .select('uid, username, display_name, photo_url')
          .or('display_name.ilike.%$q%,username.ilike.%$q%')
          .limit(limit);
      return (rows as List)
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
    } catch (e) {
      debugPrint('LiveService.searchUsers: $e');
      return [];
    }
  }
}
