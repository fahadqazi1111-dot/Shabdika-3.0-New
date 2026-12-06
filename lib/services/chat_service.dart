import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Community chat service (Phase 2).
///
///   • Public chat rooms — text + emoji only, owner/admin moderation
///   • Direct messages — mutual follow + acceptance gate, read receipts
///   • Safety — block / unblock / report
///
/// All authorization lives SERVER-SIDE (see migration
/// 20261026000001_shabdika_20_phase2_community.sql). This service is a thin
/// client over audited RPCs; never writes to chat tables directly except
/// through RPCs, so RLS + SECURITY DEFINER rules stay in charge.
///
/// Realtime: postgres_changes channels per open room / conversation,
/// mirroring the pattern used in live rooms & notifications.
/// ─────────────────────────────────────────────────────────────────────────

/// Clean, user-presentable error for failed RPC calls.
class ChatException implements Exception {
  final String message;
  ChatException(this.message);
  @override
  String toString() => message;
}

class ChatService {
  ChatService._();
  static final ChatService instance = ChatService._();

  SupabaseClient get _sb => Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  static Map<String, dynamic>? _mapOf(dynamic v) =>
      v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : null);

  /// Wrap RPC calls → surface Postgrest message as ChatException.
  /// Returns dynamic (void RPCs come back null; scalar RPCs come back
  /// String/int/etc.), so callers never need risky casts.
  Future<dynamic> _rpc(String fn, Map<String, dynamic> params) async {
    try {
      return await _sb.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      throw ChatException(_friendly(e.message));
    } catch (e) {
      debugPrint('ChatService.$fn: $e');
      throw ChatException('Something went wrong. Please try again.');
    }
  }

  String _friendly(String? raw) {
    final m = (raw ?? '').trim();
    if (m.isEmpty) return 'Something went wrong. Please try again.';
    // Postgres raises as 'Message cannot be empty' etc. — strip prefix noise.
    return m.replaceFirst(RegExp(r'^exception:\s*', caseSensitive: false), '');
  }

  // ── Public profile cache (enriches realtime message payloads) ───────────

  final Map<String, Map<String, String?>> _profileCache = {};
  final Map<String, Completer<Map<String, String?>>> _profileInFlight = {};

  Future<Map<String, String?>> getPublicProfile(String uid) async {
    final cached = _profileCache[uid];
    if (cached != null) return cached;

    final inFlight = _profileInFlight[uid];
    if (inFlight != null) return inFlight.future;

    final c = Completer<Map<String, String?>>();
    _profileInFlight[uid] = c;
    try {
      final res = await _sb
          .from('users')
          .select('display_name, username, photo_url')
          .eq('uid', uid)
          .maybeSingle();
      final map = _mapOf(res) ?? const {};
      final profile = <String, String?>{
        'display_name': map['display_name'] as String?,
        'username': map['username'] as String?,
        'photo_url': map['photo_url'] as String?,
      };
      _profileCache[uid] = profile;
      c.complete(profile);
    } catch (e) {
      debugPrint('ChatService.getPublicProfile($uid): $e');
      c.complete(const {});
    } finally {
      _profileInFlight.remove(uid);
    }
    return c.future;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // PUBLIC CHAT ROOMS
  // ═════════════════════════════════════════════════════════════════════════

  /// All active rooms, most populated first. [query] filters by name.
  Future<List<ChatRoom>> getRooms({String? query, int limit = 60, int offset = 0}) async {
    try {
      var q = _sb
          .from('chat_rooms')
          .select('*, creator:users!chat_rooms_created_by_fkey(uid, display_name, username, photo_url)')
          .eq('is_active', true);
      if (query != null && query.trim().isNotEmpty) {
        q = q.ilike('name', '%${query.trim()}%');
      }
      final res = await q
          .order('member_count', ascending: false)
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map((r) => ChatRoom.fromMap(r, _mapOf(r['creator']))).toList();
    } catch (e) {
      debugPrint('ChatService.getRooms: $e');
      return [];
    }
  }

  /// Rooms where the caller is an unbanned member (from own membership rows).
  Future<List<ChatRoom>> getMyRooms() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final res = await _sb
          .from('chat_room_members')
          .select('role, chat_rooms(*, creator:users!chat_rooms_created_by_fkey(uid, display_name, username, photo_url))')
          .eq('user_uid', uid)
          .eq('is_banned', false)
          .order('joined_at', ascending: false);
      final rows = (res as List).cast<Map<String, dynamic>>();
      final out = <ChatRoom>[];
      for (final row in rows) {
        final roomMap = _mapOf(row['chat_rooms']);
        if (roomMap == null) continue;
        final room = ChatRoom.fromMap(roomMap, _mapOf(roomMap['creator']));
        out.add(room);
      }
      return out;
    } catch (e) {
      debugPrint('ChatService.getMyRooms: $e');
      return [];
    }
  }

  Future<String> createRoom({required String name, String description = ''}) async {
    final id = await _rpc('create_chat_room', {
      'p_name': name,
      'p_description': description,
    });
    return id.toString();
  }

  Future<void> joinRoom(String roomId) =>
      _rpc('join_chat_room', {'p_room_id': roomId});

  Future<void> leaveRoom(String roomId) =>
      _rpc('leave_chat_room', {'p_room_id': roomId});

  Future<void> deleteRoom(String roomId) =>
      _rpc('delete_chat_room', {'p_room_id': roomId});

  Future<void> appointAdmin(String roomId, String userUid) =>
      _rpc('appoint_room_admin', {'p_room_id': roomId, 'p_user_uid': userUid});

  Future<void> removeAdmin(String roomId, String userUid) =>
      _rpc('remove_room_admin', {'p_room_id': roomId, 'p_user_uid': userUid});

  Future<void> banMember(String roomId, String userUid) =>
      _rpc('ban_room_member', {'p_room_id': roomId, 'p_user_uid': userUid});

  Future<void> unbanMember(String roomId, String userUid) =>
      _rpc('unban_room_member', {'p_room_id': roomId, 'p_user_uid': userUid});

  Future<String> sendRoomMessage(String roomId, String content) async {
    final id = await _rpc(
        'send_room_message', {'p_room_id': roomId, 'p_content': content});
    return id.toString();
  }

  /// Shabdika 2.0 — voice note in a public chat room (same guards as
  /// send_room_message on the server: member + not banned + active room).
  Future<String> sendRoomVoice(
      String roomId, String mediaUrl, int durationSeconds) async {
    final id = await _rpc('send_room_voice', {
      'p_room_id': roomId,
      'p_media_url': mediaUrl,
      'p_duration_seconds': durationSeconds,
    });
    return id.toString();
  }

  Future<void> deleteRoomMessage(String messageId) =>
      _rpc('delete_room_message', {'p_message_id': messageId});

  /// Newest window first (cursor = oldest message createdAt in the window).
  Future<List<ChatRoomMessage>> getRoomMessages(
    String roomId, {
    int limit = 50,
    DateTime? before,
  }) async {
    try {
      final params = <String, dynamic>{
        'p_room_id': roomId,
        'p_limit': limit,
      };
      if (before != null) params['p_before'] = before.toUtc().toIso8601String();
      final res = await _sb.rpc('get_room_messages', params: params);
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(ChatRoomMessage.fromMap).toList(); // newest → oldest
    } catch (e) {
      debugPrint('ChatService.getRoomMessages: $e');
      return [];
    }
  }

  Future<List<ChatRoomMember>> getRoomMembers(
    String roomId, {
    int limit = 200,
    int offset = 0,
  }) async {
    try {
      final res = await _sb.rpc('get_room_members', params: {
        'p_room_id': roomId,
        'p_limit': limit,
        'p_offset': offset,
      });
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(ChatRoomMember.fromMap).toList();
    } catch (e) {
      debugPrint('ChatService.getRoomMembers: $e');
      return [];
    }
  }

  /// 'owner' | 'admin' | 'member' | 'banned' | null (not a member).
  Future<String?> myRoomRole(String roomId) async {
    try {
      final res = await _sb.rpc('my_room_role', params: {'p_room_id': roomId});
      final role = res?.toString();
      if (role == null || role.isEmpty) return null;
      return role;
    } catch (e) {
      debugPrint('ChatService.myRoomRole: $e');
      return null;
    }
  }

  // ── Realtime: room messages ──────────────────────────────────────────────

  final Map<String, RealtimeChannel> _roomChannels = {};
  final Map<String, StreamController<ChatRoomMessage>> _roomStreams = {};

  /// Live INSERT feed for a room (initial history loads via [getRoomMessages]).
  Stream<ChatRoomMessage> watchRoomMessages(String roomId) {
    if (_roomStreams.containsKey(roomId)) return _roomStreams[roomId]!.stream;

    final controller = StreamController<ChatRoomMessage>.broadcast();
    _roomStreams[roomId] = controller;

    final channel = _sb.channel('chat_room_$roomId').onPostgresChanges(
      event: PostgresChangeEvent.insert,
      schema: 'public',
      table: 'chat_room_messages',
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'room_id',
        value: roomId,
      ),
      callback: (payload) async {
        try {
          final row = payload.newRecord;
          final msg = ChatRoomMessage.fromMap(row);
          final profile = await getPublicProfile(msg.senderUid);
          controller.add(ChatRoomMessage.fromMap(row, profile));
        } catch (e) {
          debugPrint('watchRoomMessages($roomId): $e');
        }
      },
    )..subscribe();

    _roomChannels[roomId] = channel;

    controller.onCancel = () {
      final ch = _roomChannels.remove(roomId);
      _roomStreams.remove(roomId);
      if (ch != null) _sb.removeChannel(ch);
    };
    return controller.stream;
  }

  /// Live feed for room metadata (member_count, is_active, deletes).
  Stream<ChatRoom> watchRoom(String roomId) {
    StreamController<ChatRoom>? controller;
    RealtimeChannel? channel;

    controller = StreamController<ChatRoom>(
      onListen: () async {
        try {
          final res = await _sb
              .from('chat_rooms')
              .select('*, creator:users!chat_rooms_created_by_fkey(uid, display_name, username, photo_url)')
              .eq('id', roomId)
              .maybeSingle();
          final map = _mapOf(res);
          if (map != null && !controller!.isClosed) {
            controller.add(ChatRoom.fromMap(map, _mapOf(map['creator'])));
          }
        } catch (_) {}

        channel = _sb.channel('chat_meta_$roomId').onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_rooms',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: roomId,
          ),
          callback: (payload) {
            if (controller == null || controller.isClosed) return;
            if (payload.eventType == PostgresChangeEvent.delete) return;
            final map = payload.newRecord;
            controller.add(ChatRoom.fromMap(map, null));
          },
        )..subscribe();
      },
      onCancel: () {
        final ch = channel;
        if (ch != null) _sb.removeChannel(ch);
      },
    );
    return controller.stream;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // DIRECT MESSAGES
  // ═════════════════════════════════════════════════════════════════════════

  Future<bool> areMutualFollows(String uid) async {
    try {
      final res = await _sb.rpc('are_mutual_follows', params: {
        'p_a': currentUid,
        'p_b': uid,
      });
      return res == true;
    } catch (e) {
      debugPrint('ChatService.areMutualFollows: $e');
      return false;
    }
  }

  /// Creates (or re-opens) a pending request. Returns conversation id.
  Future<String> requestDm(String targetUid, {String intro = ''}) async {
    final id = await _rpc(
        'request_dm', {'p_target_uid': targetUid, 'p_intro': intro});
    return id.toString();
  }

  /// Task 66 — send a story reply to [ownerUid]. ALWAYS delivers:
  ///   • mutual follows → lands straight in the active chat ('sent')
  ///   • otherwise      → lands in the owner's DM Requests folder ('request')
  /// [storyId] — Task 68: snapshots the story into the message so the DM
  /// renders the Instagram-style quoted story card (even after the 24h
  /// expiry). Returns the delivery kind for accurate sender feedback.
  Future<String> requestStoryReply(String ownerUid, String text,
      {String? storyId}) async {
    final res = await _rpc('request_story_reply', {
      'p_owner_uid': ownerUid,
      'p_text': text,
      if (storyId != null && storyId.isNotEmpty) 'p_story_id': storyId,
    });
    final map = _mapOf(res);
    return (map?['kind'] as String?) ?? 'sent';
  }

  Future<void> acceptDm(String conversationId) =>
      _rpc('accept_dm', {'p_conversation_id': conversationId});

  Future<void> declineDm(String conversationId) =>
      _rpc('decline_dm', {'p_conversation_id': conversationId});

  Future<String> sendDm(String conversationId, String content) async {
    final id = await _rpc(
        'send_dm', {'p_conversation_id': conversationId, 'p_content': content});
    return id.toString();
  }

  /// Shabdika 2.0 — send a voice note (m4a already uploaded to post_media
  /// by the chat screen). Guards live in the send_dm_voice RPC.
  Future<String> sendDmVoice(
      String conversationId, String mediaUrl, int durationSeconds) async {
    final id = await _rpc('send_dm_voice', {
      'p_conversation_id': conversationId,
      'p_media_url': mediaUrl,
      'p_duration_seconds': durationSeconds,
    });
    return id.toString();
  }

  Future<List<DmConversation>> getConversations() async {
    try {
      final res = await _sb.rpc('get_dm_conversations');
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(DmConversation.fromMap).toList();
    } catch (e) {
      debugPrint('ChatService.getConversations: $e');
      return [];
    }
  }

  /// FIX — fetch ONE conversation by id, even when it is hidden for me.
  ///
  /// "Delete chat" puts my uid in dm_conversations.hidden_for and
  /// get_dm_conversations() filters those rows out. request_dm still returns
  /// the (existing) conversation id afterwards, so opening a deleted chat
  /// from a profile used to find nothing and silently do nothing.
  ///
  /// Reads the row directly via the participant-read RLS policy
  /// ("dm_conversations_participant_read") + a peer profile lookup, so the
  /// chat screen can open immediately. Sending the first message unhides
  /// the conversation for both sides (send_dm clears hidden_for).
  Future<DmConversation?> getConversationById(String conversationId) async {
    try {
      final rows = await _sb
          .from('dm_conversations')
          .select('id, status, requested_by, created_at, last_message_at, '
              'last_message_preview, last_sender_uid, user_a, user_b, vanish_mode')
          .eq('id', conversationId)
          .limit(1);
      final list = (rows as List).cast<Map<String, dynamic>>();
      if (list.isEmpty) return null;
      final c = list.first;
      final me = currentUid;
      final userA = c['user_a']?.toString() ?? '';
      final userB = c['user_b']?.toString() ?? '';
      final otherUid = (me != null && userA == me) ? userB : userA;

      Map<String, dynamic>? peer;
      try {
        final pr = await _sb
            .from('users')
            .select('uid, display_name, username, photo_url, last_seen_at')
            .eq('uid', otherUid)
            .limit(1);
        final pl = (pr as List).cast<Map<String, dynamic>>();
        if (pl.isNotEmpty) peer = pl.first;
      } catch (_) {}

      return DmConversation(
        id: c['id'].toString(),
        status: c['status']?.toString() ?? 'pending',
        requestedBy: c['requested_by']?.toString() ?? '',
        createdAt: DateTime.tryParse(c['created_at']?.toString() ?? '') ??
            DateTime.now(),
        lastMessageAt:
            DateTime.tryParse(c['last_message_at']?.toString() ?? ''),
        lastMessagePreview: c['last_message_preview']?.toString(),
        lastSenderUid: c['last_sender_uid']?.toString(),
        otherUid: otherUid,
        otherName: peer?['display_name']?.toString(),
        otherUsername: peer?['username']?.toString(),
        otherPhoto: peer?['photo_url']?.toString(),
        unreadCount: 0,
        vanishMode: c['vanish_mode'] == true,
        otherLastSeen: peer?['last_seen_at'] == null
            ? null
            : DateTime.tryParse(peer!['last_seen_at'].toString())?.toUtc(),
      );
    } catch (e) {
      debugPrint('ChatService.getConversationById: $e');
      return null;
    }
  }

  Future<List<DmMessage>> getDmMessages(
    String conversationId, {
    int limit = 50,
    DateTime? before,
  }) async {
    try {
      final params = <String, dynamic>{
        'p_conversation_id': conversationId,
        'p_limit': limit,
      };
      if (before != null) params['p_before'] = before.toUtc().toIso8601String();
      final res = await _sb.rpc('get_dm_messages', params: params);
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(DmMessage.fromMap).toList(); // newest → oldest
    } catch (e) {
      debugPrint('ChatService.getDmMessages: $e');
      return [];
    }
  }

  Future<void> markDmRead(String conversationId) =>
      _rpc('mark_dm_read', {'p_conversation_id': conversationId});

  // ── Task 58 — vanish mode + presence ─────────────────────────────────────

  /// Shabdika 3.0 — sets the disappearing-messages mode for a conversation
  /// via the deployed `set_dm_disappear_mode` RPC:
  ///   'off'  → permanent messages
  ///   '24h'  → messages auto-delete 24 hours after sending (expires_at)
  ///   'once' → view-once (vanish) messages that burn after being read
  /// The server keeps the legacy vanish_mode boolean in sync and posts a
  /// system notice bubble both sides can see. Returns null on success.
  Future<String?> setDmDisappearMode(String conversationId, String mode) async {
    try {
      await _rpc('set_dm_disappear_mode', {
        'p_conversation_id': conversationId,
        'p_mode': mode,
      });
      return null;
    } catch (e) {
      debugPrint('ChatService.setDmDisappearMode: $e');
      return 'Could not change disappearing mode';
    }
  }

  /// Toggles vanish mode for the conversation (both sides see it).
  ///
  /// FIX: the SQL function RETURNS THE NEW MODE STATE (true = on, false =
  /// off), NOT a success flag. Turning vanish mode OFF used to return false,
  /// which was misread here as a failure — so the UI showed "Could not
  /// change vanish mode" even though the DB HAD updated (system bubble
  /// appeared, state changed after reopening). A call that doesn't throw IS
  /// a success; the new state is applied locally by the caller.
  Future<bool> setDmVanishMode(String conversationId, bool enabled) async {
    try {
      await _rpc('set_dm_vanish_mode', {
        'p_conversation_id': conversationId,
        'p_enabled': enabled,
      });
      return true;
    } catch (e) {
      debugPrint('ChatService.setDmVanishMode: $e');
      return false;
    }
  }

  /// Called when leaving a chat: deletes vanish messages that were seen.
  Future<void> cleanupVanishMessages(String conversationId) async {
    try {
      await _rpc('cleanup_vanish_messages', {'p_conversation_id': conversationId});
    } catch (e) {
      debugPrint('ChatService.cleanupVanishMessages: $e');
    }
  }

  /// Immediate presence ping (in addition to the app-level heartbeat) so the
  /// peer's "Active now" turns on the moment a conversation is opened.
  Future<void> touchLastSeen() async {
    try {
      await _sb.rpc('touch_last_seen');
    } catch (_) {}
  }

  // ── Task 41 — delete / unsend ──────────────────────────────────────────────

  /// Sender-only: take back a message for BOTH sides (bubble becomes
  /// "message unsent"). Voice notes lose their media too.
  Future<void> unsendDmMessage(String messageId) =>
      _rpc('unsend_dm_message', {'p_message_id': messageId});

  /// Remove one message from MY view only — the peer still sees it.
  Future<void> deleteDmMessageForMe(String messageId) =>
      _rpc('delete_dm_message_for_me', {'p_message_id': messageId});

  /// Hide a whole conversation from MY chat list AND clear its history from
  /// my view. It reappears for both sides when either person sends a new
  /// message — but whoever deleted it only sees what arrives AFTER the
  /// delete, never the old history.
  ///
  /// FIX: "Delete chat" used to only add my uid to hidden_for; the messages
  /// stayed in the database, so reopening the chat from the peer's profile
  /// brought ALL old messages back. Two-layer fix:
  ///   1. Server-side (migration 20261112000001): the RPC stamps
  ///      dm_conversations.cleared_for[uid] = now() and get_dm_messages hides
  ///      everything at/before that timestamp.
  ///   2. Client-side (below): after hiding, mark every still-visible
  ///      message as deleted_for me in the background — so the history stays
  ///      empty even if the SQL migration has not been applied yet.
  /// The peer's copy is untouched (WhatsApp-style "delete for me").
  Future<void> deleteDmConversationForMe(String conversationId) async {
    await _rpc('delete_dm_conversation_for_me',
        {'p_conversation_id': conversationId});
    // Background best-effort purge — never blocks or breaks the delete UX.
    unawaited(_purgeDmHistoryForMe(conversationId));
  }

  /// Marks every message still visible to me as deleted_for me so a
  /// deleted-then-reopened chat comes back EMPTY. The RPC caps batches at
  /// 100; each batch leaves my view once marked, so re-fetching returns the
  /// next-older batch until nothing is left. When the SQL migration IS
  /// applied, the cleared_for filter already hides everything and this
  /// becomes an instant no-op.
  Future<void> _purgeDmHistoryForMe(String conversationId) async {
    try {
      for (var round = 0; round < 200; round++) {
        final batch = await getDmMessages(conversationId, limit: 100);
        if (batch.isEmpty) return;
        for (final m in batch) {
          await deleteDmMessageForMe(m.id);
        }
      }
    } catch (e) {
      debugPrint('ChatService._purgeDmHistoryForMe: $e');
    }
  }

  Future<int> pendingDmRequestCount() async {
    try {
      final res = await _sb.rpc('dm_pending_request_count');
      return (res is int) ? res : int.tryParse('$res') ?? 0;
    } catch (e) {
      debugPrint('ChatService.pendingDmRequestCount: $e');
      return 0;
    }
  }

  /// Task 48 — total unread DM messages across every conversation, for the
  /// home-header inbox badge. Sum of each conversation's unread_count from
  /// get_dm_conversations; 9+ capping happens at the UI layer.
  Future<int> totalUnreadDmCount() async {
    try {
      final convos = await getConversations();
      var total = 0;
      for (final c in convos) {
        total += c.unreadCount;
      }
      return total;
    } catch (e) {
      debugPrint('ChatService.totalUnreadDmCount: $e');
      return 0;
    }
  }

  // ── Realtime: DMs ────────────────────────────────────────────────────────

  final Map<String, RealtimeChannel> _dmChannels = {};
  final Map<String, StreamController<DmMessage>> _dmStreams = {};

  /// Live INSERT feed for one conversation.
  ///
  /// Shabdika 3.0 — also subscribes to DELETE events so view-once burns and
  /// 24-hour expiry sweep rows disappear from the open chat immediately,
  /// instead of lingering until the next reload.
  Stream<DmMessage> watchDmMessages(String conversationId) {
    if (_dmStreams.containsKey(conversationId)) {
      return _dmStreams[conversationId]!.stream;
    }

    final controller = StreamController<DmMessage>.broadcast();
    final deleteController = StreamController<String>.broadcast();
    _dmStreams[conversationId] = controller;
    _dmDeleteStreams[conversationId] = deleteController;

    final channel = _sb.channel('dm_conv_$conversationId')
        .onPostgresChanges(
      event: PostgresChangeEvent.insert,
      schema: 'public',
      table: 'dm_messages',
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'conversation_id',
        value: conversationId,
      ),
      callback: (payload) {
        try {
          controller.add(DmMessage.fromMap(payload.newRecord));
        } catch (e) {
          debugPrint('watchDmMessages($conversationId): $e');
        }
      },
    )
        .onPostgresChanges(
      event: PostgresChangeEvent.delete,
      schema: 'public',
      table: 'dm_messages',
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'conversation_id',
        value: conversationId,
      ),
      callback: (payload) {
        final old = payload.oldRecord;
        final id = old['id']?.toString();
        if (id != null && id.isNotEmpty) {
          deleteController.add(id);
        }
      },
    )
        .subscribe();

    _dmChannels[conversationId] = channel;

    controller.onCancel = () {
      final ch = _dmChannels.remove(conversationId);
      final del = _dmDeleteStreams.remove(conversationId);
      del?.close();
      _dmStreams.remove(conversationId);
      if (ch != null) _sb.removeChannel(ch);
    };
    return controller.stream;
  }

  /// Shabdika 3.0 — fires with a message id when that row was hard-deleted
  /// server-side (view-once burn / 24h expiry sweep / admin cleanup).
  Stream<String> watchDmMessageDeletes(String conversationId) {
    // Ensure the shared channel exists (watchDmMessages creates both).
    if (!_dmDeleteStreams.containsKey(conversationId)) {
      watchDmMessages(conversationId);
    }
    return _dmDeleteStreams[conversationId]!.stream;
  }

  final Map<String, StreamController<String>> _dmDeleteStreams = {};

  /// Conversation-list live feed: fires whenever any of the caller's
  /// conversations change (new message, accepted, etc.). Two filters because
  /// either side of the pair can match.
  Stream<void> watchConversations() {
    final uid = currentUid;
    if (uid == null) return const Stream.empty();

    final controller = StreamController<void>.broadcast();
    final channel = _sb
        .channel('dm_list_$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'dm_conversations',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_a',
            value: uid,
          ),
          callback: (_) => controller.add(null),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'dm_conversations',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_b',
            value: uid,
          ),
          callback: (_) => controller.add(null),
        )
        .subscribe();

    controller.onCancel = () => _sb.removeChannel(channel);
    return controller.stream;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // BLOCKS & REPORTS
  // ═════════════════════════════════════════════════════════════════════════

  Future<void> blockUser(String uid) =>
      _rpc('block_user', {'p_uid': uid});

  Future<void> unblockUser(String uid) =>
      _rpc('unblock_user', {'p_uid': uid});

  Future<BlockState> getBlockState(String uid) async {
    try {
      final res = await _sb.rpc('get_block_state', params: {'p_uid': uid});
      final map = _mapOf(res) ?? const {};
      return BlockState(
        iBlockedThem: map['i_blocked_them'] == true,
        theyBlockedMe: map['they_blocked_me'] == true,
      );
    } catch (e) {
      debugPrint('ChatService.getBlockState: $e');
      return const BlockState(iBlockedThem: false, theyBlockedMe: false);
    }
  }

  Future<List<BlockedUser>> getMyBlockedUsers() async {
    try {
      final res = await _sb.rpc('get_my_blocked_users');
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(BlockedUser.fromMap).toList();
    } catch (e) {
      debugPrint('ChatService.getMyBlockedUsers: $e');
      return [];
    }
  }

  Future<void> reportContent({
    required String targetType, // user | room | room_message | dm_message
    required String targetId,
    required String reason,    // spam | abuse | harassment | sexual | violence | other
    String? details,
  }) =>
      _rpc('report_content', {
        'p_target_type': targetType,
        'p_target_id': targetId,
        'p_reason': reason,
        'p_details': details,
      });

  // ═════════════════════════════════════════════════════════════════════════
  // GOLD GATES (Shabdika 3.0 Phase 2)
  // ═════════════════════════════════════════════════════════════════════════

  /// Does [uid] hold a premium tier (Gold OR Pro) or is a platform admin?
  /// Drives the DM video-call dialog logic: an admin peer can always be
  /// video-called, and Pro users have every Gold privilege. The
  /// authoritative enforcement stays SERVER-SIDE (trg_voice_calls_gold on
  /// voice_calls) — this only drives the UI.
  Future<bool> peerIsGold(String uid) async {
    try {
      final res = await _sb.rpc('is_premium_member', params: {'p_uid': uid});
      if (res == true) return true;
      final admin = await _sb.rpc('is_platform_admin_uid', params: {'p_uid': uid});
      return admin == true;
    } catch (e) {
      debugPrint('ChatService.peerIsGold($uid): $e');
      return false;
    }
  }

  /// Am I on Gold (or an admin — status 'admin' counts as Gold)? Reads the
  /// `my_gold_status()` RPC: {is_gold, is_pro, status: none|active|expired|admin, …}.
  Future<bool> currentUserIsGold() async {
    try {
      final res = await _sb.rpc('my_gold_status');
      final map = _mapOf(res) ?? const {};
      if (map['status']?.toString() == 'admin') return true;
      return map['is_gold'] == true;
    } catch (e) {
      debugPrint('ChatService.currentUserIsGold: $e');
      return false;
    }
  }

  /// Am I a platform admin? (status == 'admin' on my_gold_status). Admins
  /// bypass the both-sides-Gold requirement for video calls.
  Future<bool> currentUserIsAdmin() async {
    try {
      final res = await _sb.rpc('my_gold_status');
      final map = _mapOf(res) ?? const {};
      return map['status']?.toString() == 'admin';
    } catch (e) {
      debugPrint('ChatService.currentUserIsAdmin: $e');
      return false;
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MODELS
// ═══════════════════════════════════════════════════════════════════════════

class ChatRoom {
  final String id;
  final String name;
  final String description;
  final String createdBy;
  final int memberCount;
  final bool isActive;
  final DateTime createdAt;
  final String? creatorName;
  final String? creatorUsername;
  final String? creatorPhoto;

  const ChatRoom({
    required this.id,
    required this.name,
    required this.description,
    required this.createdBy,
    required this.memberCount,
    required this.isActive,
    required this.createdAt,
    this.creatorName,
    this.creatorUsername,
    this.creatorPhoto,
  });

  factory ChatRoom.fromMap(Map<String, dynamic> map, Map<String, dynamic>? creator) {
    return ChatRoom(
      id: map['id'].toString(),
      name: map['name']?.toString() ?? '',
      description: map['description']?.toString() ?? '',
      createdBy: map['created_by']?.toString() ?? '',
      memberCount: (map['member_count'] as num?)?.toInt() ?? 0,
      isActive: map['is_active'] != false,
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ??
          DateTime.now(),
      creatorName: creator?['display_name']?.toString(),
      creatorUsername: creator?['username']?.toString(),
      creatorPhoto: creator?['photo_url']?.toString(),
    );
  }
}

class ChatRoomMember {
  final String userUid;
  final String role; // owner | admin | member
  final bool isBanned;
  final DateTime joinedAt;
  final String? name;
  final String? username;
  final String? photoUrl;

  const ChatRoomMember({
    required this.userUid,
    required this.role,
    required this.isBanned,
    required this.joinedAt,
    this.name,
    this.username,
    this.photoUrl,
  });

  factory ChatRoomMember.fromMap(Map<String, dynamic> map) {
    return ChatRoomMember(
      userUid: map['user_uid']?.toString() ?? '',
      role: map['role']?.toString() ?? 'member',
      isBanned: map['is_banned'] == true,
      joinedAt: DateTime.tryParse(map['joined_at']?.toString() ?? '') ??
          DateTime.now(),
      name: map['name']?.toString(),
      username: map['username']?.toString(),
      photoUrl: map['photo_url']?.toString(),
    );
  }
}

class ChatRoomMessage {
  final String id;
  final String roomId;
  final String senderUid;
  final String content;
  final DateTime createdAt;
  final bool isDeleted;
  final String? senderName;
  final String? senderUsername;
  final String? senderPhoto;
  final String messageType; // 'text' | 'voice'
  final String? mediaUrl;
  final int? mediaDurationSeconds;

  const ChatRoomMessage({
    required this.id,
    required this.roomId,
    required this.senderUid,
    required this.content,
    required this.createdAt,
    required this.isDeleted,
    this.senderName,
    this.senderUsername,
    this.senderPhoto,
    this.messageType = 'text',
    this.mediaUrl,
    this.mediaDurationSeconds,
  });

  bool get isVoice => messageType == 'voice' && (mediaUrl ?? '').isNotEmpty;

  factory ChatRoomMessage.fromMap(Map<String, dynamic> map,
      [Map<String, String?>? profile]) {
    final mediaUrl = map['media_url']?.toString();
    return ChatRoomMessage(
      id: map['id'].toString(),
      roomId: map['room_id']?.toString() ?? '',
      senderUid: map['sender_uid']?.toString() ?? '',
      content: map['content']?.toString() ?? '',
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ??
          DateTime.now(),
      isDeleted: map['is_deleted'] == true,
      senderName: map['sender_name']?.toString() ??
          profile?['display_name'],
      senderUsername: map['sender_username']?.toString() ??
          profile?['username'],
      senderPhoto: map['sender_photo']?.toString() ?? profile?['photo_url'],
      messageType: map['message_type']?.toString() ?? 'text',
      mediaUrl: (mediaUrl == null || mediaUrl.isEmpty) ? null : mediaUrl,
      mediaDurationSeconds: map['media_duration_seconds'] == null
          ? null
          : int.tryParse(map['media_duration_seconds'].toString()),
    );
  }
}

class DmConversation {
  final String id;
  final String status; // pending | active | declined
  final String requestedBy;
  final DateTime createdAt;
  final DateTime? lastMessageAt;
  final String? lastMessagePreview;
  final String? lastSenderUid;
  final String otherUid;
  final String? otherName;
  final String? otherUsername;
  final String? otherPhoto;
  final int unreadCount;

  // Task 58 — vanish mode + peer presence (from get_dm_conversations).
  final bool vanishMode;
  final DateTime? otherLastSeen;

  // Shabdika 3.0 — disappearing modes from the deployed backend:
  // 'off' | 'once' (view once, vanish after read) | '24h' (expires_at).
  // The legacy vanish_mode boolean stays in sync server-side.
  final String disappearMode;

  const DmConversation({
    required this.id,
    required this.status,
    required this.requestedBy,
    required this.createdAt,
    this.lastMessageAt,
    this.lastMessagePreview,
    this.lastSenderUid,
    required this.otherUid,
    this.otherName,
    this.otherUsername,
    this.otherPhoto,
    this.unreadCount = 0,
    this.vanishMode = false,
    this.otherLastSeen,
    this.disappearMode = 'off',
  });

  bool get isPending => status == 'pending';
  bool get isActive => status == 'active';
  bool get incomingPending => isPending && requestedBy != otherUid;

  /// Peer seen in the last 2 minutes → "Active now".
  bool get isOtherActiveNow {
    final ls = otherLastSeen;
    if (ls == null) return false;
    final last = ls.isUtc ? ls : ls.toUtc();
    return DateTime.now().toUtc().difference(last).inMinutes < 2;
  }

  DmConversation copyWith({bool? vanishMode, DateTime? otherLastSeen, int? unreadCount, String? disappearMode}) {
    return DmConversation(
      id: id,
      status: status,
      requestedBy: requestedBy,
      createdAt: createdAt,
      lastMessageAt: lastMessageAt,
      lastMessagePreview: lastMessagePreview,
      lastSenderUid: lastSenderUid,
      otherUid: otherUid,
      otherName: otherName,
      otherUsername: otherUsername,
      otherPhoto: otherPhoto,
      unreadCount: unreadCount ?? this.unreadCount,
      vanishMode: vanishMode ?? this.vanishMode,
      otherLastSeen: otherLastSeen ?? this.otherLastSeen,
      disappearMode: disappearMode ?? this.disappearMode,
    );
  }

  factory DmConversation.fromMap(Map<String, dynamic> map) {
    return DmConversation(
      id: map['id'].toString(),
      status: map['status']?.toString() ?? 'pending',
      requestedBy: map['requested_by']?.toString() ?? '',
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ??
          DateTime.now(),
      lastMessageAt: DateTime.tryParse(map['last_message_at']?.toString() ?? ''),
      lastMessagePreview: map['last_message_preview']?.toString(),
      lastSenderUid: map['last_sender_uid']?.toString(),
      otherUid: map['other_uid']?.toString() ?? '',
      otherName: map['other_name']?.toString(),
      otherUsername: map['other_username']?.toString(),
      otherPhoto: map['other_photo']?.toString(),
      unreadCount: (map['unread_count'] as num?)?.toInt() ?? 0,
      vanishMode: map['vanish_mode'] == true,
      otherLastSeen: map['other_last_seen'] == null
          ? null
          : DateTime.tryParse(map['other_last_seen'].toString())?.toUtc(),
      disappearMode: (map['disappear_mode']?.toString() ??
              (map['vanish_mode'] == true ? 'once' : 'off')),
    );
  }
}

class DmMessage {
  final String id;
  final String conversationId;
  final String senderUid;
  final String content;
  final DateTime createdAt;
  final bool isRead;
  final bool isDeleted;

  // Shabdika 2.0 — voice notes ('text' | 'voice').
  final String messageType;
  final String? mediaUrl;
  final int? mediaDurationSeconds;

  // Task 58 — vanish mode: this message disappears once seen.
  final bool vanish;
  final bool isSystemNotice;

  // Shabdika 3.0 — disappearing modes. 'once' messages burn after being
  // read (vanish pipeline + sweep_disappeared_messages cron); '24h' rows
  // carry an expires_at timestamp the server sweeps every 10 minutes.
  final DateTime? expiresAt;
  final String disappearMode;

  /// One-time view message (rendered behind a tap-to-reveal cover).
  bool get viewOnce => disappearMode == 'once' ||
      (disappearMode.isEmpty && vanish);

  // Task 68 — Instagram-style story reply: the story the reply is about,
  // snapshotted server-side so the quoted card renders even after the
  // 24-hour story expires.
  final Map<String, dynamic>? storySnapshot;

  const DmMessage({
    required this.id,
    required this.conversationId,
    required this.senderUid,
    required this.content,
    required this.createdAt,
    required this.isRead,
    required this.isDeleted,
    this.messageType = 'text',
    this.mediaUrl,
    this.mediaDurationSeconds,
    this.vanish = false,
    this.isSystemNotice = false,
    this.storySnapshot,
    this.expiresAt,
    this.disappearMode = '',
  });

  bool get isVoice => messageType == 'voice' && (mediaUrl ?? '').isNotEmpty;

  /// Task 68 — this message quotes a story (render the card above the text).
  bool get hasStory =>
      messageType == 'text' && (storySnapshot?['story_id'] ?? '').toString().isNotEmpty;

  String get storyId => (storySnapshot?['story_id'] ?? '').toString();
  String get storyContent => (storySnapshot?['content'] ?? '').toString();
  String get storyBackgroundKey =>
      (storySnapshot?['background_key'] ?? 'midnight').toString();
  String get storyAuthorUid => (storySnapshot?['author_uid'] ?? '').toString();
  String get storyAuthorName => (storySnapshot?['author_name'] ?? '').toString();
  String? get storyAuthorImage {
    final v = (storySnapshot?['author_image'] ?? '').toString();
    return v.isEmpty ? null : v;
  }

  factory DmMessage.fromMap(Map<String, dynamic> map) {
    final mediaUrl = map['media_url']?.toString();
    // story_snapshot arrives as a jsonb object (or an encoded string on some
    // realtime payloads) — normalise to a Map.
    Map<String, dynamic>? storySnapshot;
    final raw = map['story_snapshot'];
    if (raw is Map) {
      storySnapshot = Map<String, dynamic>.from(raw);
    } else if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) storySnapshot = Map<String, dynamic>.from(decoded);
      } catch (_) {
        storySnapshot = null;
      }
    }
    return DmMessage(
      id: map['id'].toString(),
      conversationId: map['conversation_id']?.toString() ?? '',
      senderUid: map['sender_uid']?.toString() ?? '',
      content: map['content']?.toString() ?? '',
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ??
          DateTime.now(),
      isRead: map['is_read'] == true,
      isDeleted: map['is_deleted'] == true,
      messageType: map['message_type']?.toString() ?? 'text',
      mediaUrl: (mediaUrl == null || mediaUrl.isEmpty) ? null : mediaUrl,
      mediaDurationSeconds:
          (map['media_duration_seconds'] as num?)?.toInt(),
      vanish: map['vanish'] == true,
      isSystemNotice: map['message_type']?.toString() == 'system',
      storySnapshot: storySnapshot,
      expiresAt: map['expires_at'] == null
          ? null
          : DateTime.tryParse(map['expires_at'].toString())?.toUtc(),
      disappearMode: map['disappear_mode']?.toString() ?? '',
    );
  }
}

class BlockState {
  final bool iBlockedThem;
  final bool theyBlockedMe;
  const BlockState({required this.iBlockedThem, required this.theyBlockedMe});
}

class BlockedUser {
  final String userUid;
  final String? name;
  final String? username;
  final String? photoUrl;
  final DateTime blockedAt;

  const BlockedUser({
    required this.userUid,
    this.name,
    this.username,
    this.photoUrl,
    required this.blockedAt,
  });

  factory BlockedUser.fromMap(Map<String, dynamic> map) {
    return BlockedUser(
      userUid: map['user_uid']?.toString() ?? '',
      name: map['name']?.toString(),
      username: map['username']?.toString(),
      photoUrl: map['photo_url']?.toString(),
      blockedAt: DateTime.tryParse(map['blocked_at']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}
