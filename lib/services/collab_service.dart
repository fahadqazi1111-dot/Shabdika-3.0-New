// ignore_for_file: deprecated_member_use

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Collaboration service
//
// Wraps the invite_collaborator / respond_collab_invite RPCs (the server
// validates the creator, appends accepted uids to posts/stories
// collaborator_uids and writes the in-app notifications). The invitee's
// email is returned by the server so the client can send the branded
// invitation email — the same pattern used for live co-host invites.
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/user_model.dart';

class CollabInviteResult {
  final String id;
  final String? inviteeEmail;
  final String? inviteeName;
  final String? inviterName;
  final String? targetTitle;

  const CollabInviteResult({
    required this.id,
    this.inviteeEmail,
    this.inviteeName,
    this.inviterName,
    this.targetTitle,
  });

  factory CollabInviteResult.fromMap(Map<String, dynamic> m) =>
      CollabInviteResult(
        id: (m['id'] ?? '').toString(),
        inviteeEmail: m['invitee_email'] as String?,
        inviteeName: m['invitee_name'] as String?,
        inviterName: m['inviter_name'] as String?,
        targetTitle: m['target_title'] as String?,
      );
}

class CollabService {
  CollabService._();
  static final CollabService instance = CollabService._();

  final SupabaseClient _sb = Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  /// Invite a user to collaborate on a post ('post') or story ('story').
  /// Returns the server result (including the invitee's email) or null on
  /// failure — the error text is surfaced by callers through [lastError].
  String lastError = '';
  Future<CollabInviteResult?> inviteCollaborator({
    required String targetType,
    required String targetId,
    required String inviteeUid,
  }) async {
    try {
      final res = await _sb.rpc('invite_collaborator', params: {
        'p_target_type': targetType,
        'p_target_id': targetId,
        'p_invitee_uid': inviteeUid,
      });
      lastError = '';
      return CollabInviteResult.fromMap(Map<String, dynamic>.from(res));
    } catch (e) {
      lastError = e.toString().replaceFirst(RegExp(r'^.*?message:\s*'), '');
      debugPrint('CollabService.inviteCollaborator: $e');
      return null;
    }
  }

  /// Accept or decline a collaboration invitation (invitee only).
  Future<bool> respond(String inviteId, {required bool accept}) async {
    try {
      await _sb.rpc('respond_collab_invite', params: {
        'p_invite_id': inviteId,
        'p_accept': accept,
      });
      return true;
    } catch (e) {
      debugPrint('CollabService.respond: $e');
      return false;
    }
  }

  /// The pending invite id for this content + current user — drives the
  /// Accept / Decline buttons in the notifications inbox.
  Future<String?> pendingInviteId(
      {required String targetType, required String targetId}) async {
    final uid = currentUid;
    if (uid == null) return null;
    try {
      final rows = await _sb
          .from('content_collaborators')
          .select('id')
          .eq('target_type', targetType)
          .eq('target_id', targetId)
          .eq('user_uid', uid)
          .eq('status', 'pending')
          .limit(1);
      final list = rows as List;
      if (list.isEmpty) return null;
      return list.first['id'].toString();
    } catch (e) {
      debugPrint('CollabService.pendingInviteId: $e');
      return null;
    }
  }

  /// Profiles for the shared avatar stack on collaborative content.
  Future<List<UserModel>> fetchProfiles(List<String> uids) async {
    if (uids.isEmpty) return [];
    try {
      final rows = await _sb
          .from('users')
          .select()
          .inFilter('uid', uids)
          .limit(uids.length);
      return (rows as List)
          .map((r) => UserModel.fromSupabase(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      debugPrint('CollabService.fetchProfiles: $e');
      return [];
    }
  }
}
