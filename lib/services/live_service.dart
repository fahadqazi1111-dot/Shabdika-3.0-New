// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LiveService
//
// The data + recording backbone of the LIVE feature. All writes go through
// SECURITY DEFINER RPCs (migration 20261209000001_shabdika_30_live.sql); the
// service adds:
//   • session / hosts / comments / invites access + realtime channels
//   • Zego Cloud Recording control (server-side mixed recording of all hosts)
//   • the device-side recording pipeline: download → trim → Supabase upload
//     → optional YouTube resumable upload
//   • YouTube OAuth (code exchange + token refresh, secrets stay server-side)
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/commerce_models.dart';
import '../models/live_session_models.dart';
import 'ffmpeg_service.dart';
import 'supabase_service.dart';

class LiveService {
  LiveService._();
  static final LiveService instance = LiveService._();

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

  Future<List<LiveSession>> savedRecordings({int limit = 50}) async {
    try {
      final rows = await _sb
          .from('live_sessions')
          .select()
          .eq('recording_status', 'saved')
          .not('video_url', 'is', null)
          .order('ended_at', ascending: false, nullsFirst: false)
          .limit(limit);
      return (rows as List)
          .map((r) => LiveSession.fromMap(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('LiveService.savedRecordings: $e');
      return [];
    }
  }

  /// Sessions whose cloud recording is waiting to be turned into an in-app
  /// recording (main host view — used by the Recordings screen restore card).
  Future<List<LiveSession>> myRecoverableRecordings() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final rows = await _sb
          .from('live_sessions')
          .select()
          .eq('host_uid', uid)
          .inFilter('recording_status', ['ready_on_cloud', 'failed'])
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
        final invite = LiveInvite.fromMap(Map<String, dynamic>.from(res));
        // Notify + push (server RPC created only the invite row).
        final profile = await SupabaseService.instance.getUserProfile(inviteeUid);
        await SupabaseService.instance.triggerNotification(
          recipientUid: inviteeUid,
          type: 'live_invite',
          targetId: sessionId,
          content: 'invited you to join their live: $sessionId',
        );
        debugPrint('live invite pushed to ${profile?.name ?? inviteeUid}');
        return invite;
      }
    } catch (e) {
      throw Exception(await _friendly(e));
    }
    return null;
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

  // ── Zego Cloud Recording control ──────────────────────────────────────────

  Future<void> recordingStart(String sessionId) async {
    try {
      await _sb.rpc('live_recording_start', params: {'p_session_id': sessionId});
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

  /// Drives the recording state machine server-side; safe to call on a timer.
  Future<LiveSession?> recordingPoll(String sessionId) async {
    try {
      await _sb.rpc('live_recording_poll', params: {'p_session_id': sessionId});
    } catch (e) {
      debugPrint('LiveService.recordingPoll: $e');
    }
    return getSession(sessionId);
  }

  Future<LiveRecordingClaim?> recordingClaim(String sessionId) async {
    try {
      final res = await _sb.rpc('live_recording_claim',
          params: {'p_session_id': sessionId});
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
    });
  }

  Future<void> recordingFail(String sessionId, String error) async {
    try {
      await _sb.rpc('live_recording_fail',
          params: {'p_session_id': sessionId, 'p_error': error});
    } catch (e) {
      debugPrint('LiveService.recordingFail: $e');
    }
  }

  // ── YouTube OAuth ─────────────────────────────────────────────────────────

  /// Hosts the OAuth consent URL the admin browser flow opens.
  static const youtubeRedirectUri = 'shabdika://youtube-oauth';
  static const youtubeScope = 'https://www.googleapis.com/auth/youtube.upload';

  String youtubeConsentUrl(String clientId) =>
      'https://accounts.google.com/o/oauth2/v2/auth'
      '?client_id=${Uri.encodeComponent(clientId)}'
      '&redirect_uri=${Uri.encodeComponent(youtubeRedirectUri)}'
      '&response_type=code'
      '&scope=${Uri.encodeComponent(youtubeScope)}'
      '&access_type=offline'
      '&prompt=consent';

  /// Called from the app deep-link handler when Google redirects back with
  /// ?code=... — exchanges the code server-side (client secret never leaves
  /// the database) and returns whether it is still pending.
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

  // ── Recording pipeline (device side) ──────────────────────────────────────

  /// The full post-live processing:
  ///   claim → download cloud MP4 → trim to the admin-configured in-app
  ///   seconds → thumbnail → Supabase upload → optional YouTube upload.
  /// [onProgress] receives 0..100 plus a status line for the UI.
  Future<bool> processRecording(
    String sessionId, {
    void Function(int progress, String status)? onProgress,
  }) async {
    bool fail(String msg) {
      recordingFail(sessionId, msg);
      onProgress?.call(0, msg);
      return false;
    }

    try {
      onProgress?.call(2, 'Preparing recording…');
      final claim = await recordingClaim(sessionId);
      if (claim == null) return fail('Recording could not be claimed');
      if (claim.fileUrl.isEmpty) return fail('Cloud file URL missing');

      final tmp = await getTemporaryDirectory();
      final raw = File('${tmp.path}/live_raw_$sessionId.mp4');
      if (await raw.exists()) await raw.delete();

      // 1) Download the mixed cloud recording (2 → 40).
      onProgress?.call(4, 'Downloading recording…');
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(claim.fileUrl))
          ..followRedirects = true;
        final res = await client.send(req).timeout(const Duration(minutes: 10));
        if (res.statusCode >= 300) return fail('Cloud download failed (${res.statusCode})');
        final total = res.contentLength ?? 0;
        final sink = raw.openWrite();
        int received = 0;
        await for (final chunk in res.stream) {
          received += chunk.length;
          sink.add(chunk);
          if (total > 0) {
            onProgress?.call(4 + (received / total * 36).round(), 'Downloading recording…');
          }
        }
        await sink.flush();
        await sink.close();
      } finally {
        client.close();
      }
      if (!await raw.exists() || await raw.length() == 0) {
        return fail('Downloaded recording is empty');
      }

      final fullSeconds = claim.fullDurationSeconds;
      final keepSeconds = (fullSeconds <= claim.inAppSeconds)
          ? fullSeconds
          : claim.inAppSeconds;

      // 2) Trim to the configured in-app duration (40 → 60). Stream copy first
      //    (instant), re-encode as a fallback if the container refuses.
      onProgress?.call(40, 'Preparing in-app portion…');
      File keep = raw;
      if (keepSeconds > 0 && fullSeconds > claim.inAppSeconds) {
        final trimmed = File('${tmp.path}/live_keep_$sessionId.mp4');
        var ok = await FFmpegService().trimVideoCopy(
            raw.path, trimmed.path, keepSeconds);
        if (!ok) {
          ok = await FFmpegService().trimVideoReencode(
              raw.path, trimmed.path, keepSeconds);
        }
        if (ok && await trimmed.exists() && await trimmed.length() > 0) {
          keep = trimmed;
        }
      }

      // 3) Upload the in-app portion (60 → 80).
      onProgress?.call(62, 'Saving recording…');
      String? videoUrl;
      try {
        videoUrl = await SupabaseService.instance.uploadMedia(
          file: keep,
          path: 'live_recordings',
          bucket: 'post_media',
          onStatus: (_) {},
        );
      } catch (e) {
        return fail('Could not save the recording: $e');
      }

      // 4) Thumbnail (80 → 85).
      String? thumbUrl;
      try {
        final thumb = await FFmpegService().videoSnapshot(keep.path,
            '${tmp.path}/live_thumb_$sessionId.jpg');
        if (thumb != null) {
          thumbUrl = await SupabaseService.instance.uploadMedia(
            file: File(thumb),
            path: 'covers',
            bucket: 'post_media',
            onStatus: (_) {},
          );
        }
      } catch (e) {
        debugPrint('thumbnail: $e');
      }

      // 5) Full episode → YouTube (85 → 98).
      String? ytVideoId;
      String? ytUrl;
      if (claim.youtubeUpload) {
        onProgress?.call(85, 'Uploading full episode to YouTube…');
        try {
          ytVideoId = await uploadToYouTube(
            file: raw,
            title: '${claim.hostName} — ${claim.title} (Shabdika Live)',
            description: 'Recorded live on Shabdika.',
            privacy: claim.youtubePrivacy,
            onProgress: (p) => onProgress?.call(85 + (p * 0.13).round(), 'Uploading full episode to YouTube…'),
          );
          if (ytVideoId != null) ytUrl = 'https://youtube.com/watch?v=$ytVideoId';
        } catch (e) {
          debugPrint('YouTube upload failed: $e');
          // The in-app recording is still saved — surface the partial success.
        }
      }

      // 6) Finalize.
      await recordingComplete(
        sessionId,
        videoUrl: videoUrl,
        thumbUrl: thumbUrl,
        durationSeconds: keepSeconds > 0 ? keepSeconds : fullSeconds,
        fileSize: keep.lengthSync(),
        youtubeVideoId: ytVideoId,
        youtubeUrl: ytUrl,
      );
      onProgress?.call(100, 'Recording saved');
      return true;
    } catch (e) {
      return fail('Recording processing failed: $e');
    }
  }

  /// Resumable upload to the YouTube Data API v3. Returns the video id.
  Future<String?> uploadToYouTube({
    required File file,
    required String title,
    required String description,
    required String privacy,
    void Function(double progress)? onProgress,
  }) async {
    final token = await youtubeAccessToken();
    if (token == null) throw Exception('Could not get a YouTube access token');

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
        ..headers['X-Upload-Content-Length'] = '${file.lengthSync()}'
        ..headers['X-Upload-Content-Type'] = 'video/mp4'
        ..body = jsonEncode(metadata);

      final initRes = await client.send(initReq).timeout(const Duration(seconds: 30));
      final uploadUri = initRes.headers['location'] ??
          initRes.headers['Location'];
      if (initRes.statusCode != 200 || uploadUri == null) {
        final body = await http.Response.fromStream(initRes);
        throw Exception('YouTube init failed (${initRes.statusCode}): ${body.body.substring(0, body.body.length.clamp(0, 300))}');
      }

      // 2) Stream the file through a StreamedRequest (constant memory).
      final length = file.lengthSync();
      final req = http.StreamedRequest('PUT', Uri.parse(uploadUri))
        ..headers['Authorization'] = 'Bearer $token'
        ..headers['Content-Type'] = 'video/mp4'
        ..headers['Content-Length'] = '$length'
        ..contentLength = length;

      int sent = 0;
      // Fire-and-forget piping: the sink feeds the request as the client
      // drains it (StreamedRequest).
      file.openRead().listen(
        (chunk) {
          sent += chunk.length;
          onProgress?.call(length > 0 ? sent / length : 0);
          req.sink.add(chunk);
        },
        onDone: () => req.sink.close(),
        onError: (e) => req.sink.addError(e),
        cancelOnError: true,
      );

      final res = await client.send(req).timeout(const Duration(minutes: 30));
      final body = await http.Response.fromStream(res);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('YouTube upload failed (${res.statusCode})');
      }
      final decoded = jsonDecode(body.body) as Map<String, dynamic>;
      return decoded['id']?.toString();
    } finally {
      client.close();
    }
  }

  // ── Search (invite sheet) ─────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> searchUsers(String query,
      {int limit = 20}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    try {
      final rows = await _sb
          .from('users')
          .select('uid, username, display_name, name, photo_url, profile_image_url, is_gold')
          .or('display_name.ilike.%$q%,username.ilike.%$q%,name.ilike.%$q%')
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
