import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 3.0 — Customer Support service (requirement #9, user side).
///
/// Thin client over the audited support RPCs (all authorization SERVER-SIDE):
///   support_create_ticket(p_subject, p_category, p_message) -> {ok, ticket_id}
///       non-gold non-admin raise `SUPPORT_GOLD_REQUIRED::Upgrade to …`
///   support_list_my_tickets()  -> [{id, subject, category, status,
///                                   created_at, updated_at, admin_reply,
///                                   replied_at, messages}]
///   support_get_thread(p_ticket_id) -> {ticket: {...},
///                                   messages: [{id, sender_uid, sender_role,
///                                   message, created_at, sender_name}]}
///   support_reply(p_ticket_id, p_message)
///
/// Ticket statuses: open | answered | resolved | closed.
/// ─────────────────────────────────────────────────────────────────────────

/// Typed failure. [goldRequired] is true when the server raised the
/// `SUPPORT_GOLD_REQUIRED::` prefix so the UI can react with the Gold
/// upsell instead of a generic error.
class SupportException implements Exception {
  final String message;
  final bool goldRequired;
  SupportException(this.message, {this.goldRequired = false});

  @override
  String toString() => message;
}

class SupportService {
  SupportService._();
  static final SupportService instance = SupportService._();

  SupabaseClient get _sb => Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  static Map<String, dynamic>? _mapOf(dynamic v) =>
      v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : null);

  String _friendly(String? raw) {
    final m = (raw ?? '').trim();
    if (m.isEmpty) return 'Something went wrong. Please try again.';
    return m.replaceFirst(RegExp(r'^exception:\s*', caseSensitive: false), '');
  }

  /// Wraps RPC errors → typed [SupportException]. Recognises the
  /// SUPPORT_GOLD_REQUIRED:: prefix (requirement #9).
  Future<dynamic> _rpc(String fn, Map<String, dynamic> params) async {
    try {
      return params.isEmpty
          ? await _sb.rpc(fn)
          : await _sb.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      final msg = _friendly(e.message);
      throw SupportException(
        msg.replaceFirst('SUPPORT_GOLD_REQUIRED::', ''),
        goldRequired: e.message.contains('SUPPORT_GOLD_REQUIRED'),
      );
    } catch (e) {
      debugPrint('SupportService.$fn: $e');
      throw SupportException('Something went wrong. Please try again.');
    }
  }

  /// My tickets (newest activity first). Empty list on transient failure —
  /// the screen renders its own retry affordance.
  Future<List<SupportTicket>> fetchMyTickets() async {
    try {
      final res = await _sb.rpc('support_list_my_tickets');
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(SupportTicket.fromMap).toList();
    } catch (e) {
      debugPrint('SupportService.fetchMyTickets: $e');
      return [];
    }
  }

  /// One ticket + its full message thread. Throws [SupportException]
  /// ('Ticket not found') when the id isn't mine or is gone.
  Future<SupportThread> fetchThread(String ticketId) async {
    final res = await _rpc(
        'support_get_thread', {'p_ticket_id': ticketId});
    final map = _mapOf(res);
    if (map == null) throw SupportException('Ticket not found');
    return SupportThread.fromMap(map);
  }

  /// Create a ticket. Returns the new ticket id. Throws a
  /// [SupportException] with goldRequired=true for non-gold creators
  /// (support_gold_only setting).
  Future<String> createTicket(
      String subject, String category, String message) async {
    final res = await _rpc('support_create_ticket', {
      'p_subject': subject,
      'p_category': category,
      'p_message': message,
    });
    final map = _mapOf(res) ?? const {};
    return map['ticket_id']?.toString() ?? '';
  }

  /// Append my reply to a ticket thread (flips status back to 'open'
  /// server-side unless the ticket is closed).
  Future<void> reply(String ticketId, String message) async {
    await _rpc('support_reply', {'p_ticket_id': ticketId, 'p_message': message});
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MODELS
// ═══════════════════════════════════════════════════════════════════════════

/// One support_tickets row (support_list_my_tickets shape).
class SupportTicket {
  final String id;
  final String subject;
  final String category;
  final String status; // open | answered | resolved | closed
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final String? adminReply;
  final DateTime? repliedAt;
  final int messageCount;

  const SupportTicket({
    required this.id,
    required this.subject,
    required this.category,
    required this.status,
    this.createdAt,
    this.updatedAt,
    this.adminReply,
    this.repliedAt,
    this.messageCount = 0,
  });

  factory SupportTicket.fromMap(Map<String, dynamic> map) {
    return SupportTicket(
      id: map['id']?.toString() ?? '',
      subject: map['subject']?.toString() ?? '',
      category: map['category']?.toString() ?? 'general',
      status: map['status']?.toString() ?? 'open',
      createdAt: map['created_at'] == null
          ? null
          : DateTime.tryParse(map['created_at'].toString())?.toUtc(),
      updatedAt: map['updated_at'] == null
          ? null
          : DateTime.tryParse(map['updated_at'].toString())?.toUtc(),
      adminReply: map['admin_reply']?.toString(),
      repliedAt: map['replied_at'] == null
          ? null
          : DateTime.tryParse(map['replied_at'].toString())?.toUtc(),
      messageCount: (map['messages'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One support_ticket_messages row (support_get_thread shape).
class SupportMessage {
  final String id;
  final String senderUid;
  final String senderRole; // 'user' | 'admin'
  final String message;
  final DateTime? createdAt;
  final String senderName;

  const SupportMessage({
    required this.id,
    required this.senderUid,
    required this.senderRole,
    required this.message,
    this.createdAt,
    this.senderName = 'User',
  });

  bool get isFromAdmin => senderRole == 'admin';

  factory SupportMessage.fromMap(Map<String, dynamic> map) {
    return SupportMessage(
      id: map['id']?.toString() ?? '',
      senderUid: map['sender_uid']?.toString() ?? '',
      senderRole: map['sender_role']?.toString() ?? 'user',
      message: map['message']?.toString() ?? '',
      createdAt: map['created_at'] == null
          ? null
          : DateTime.tryParse(map['created_at'].toString())?.toUtc(),
      senderName: map['sender_name']?.toString() ?? 'User',
    );
  }
}

/// support_get_thread response: the ticket header + the ordered messages.
class SupportThread {
  final SupportTicket ticket;
  final List<SupportMessage> messages; // oldest → newest

  const SupportThread({required this.ticket, this.messages = const []});

  factory SupportThread.fromMap(Map<String, dynamic> map) {
    final t = map['ticket'];
    final ticket = (t is Map)
        ? SupportTicket.fromMap(Map<String, dynamic>.from(t))
        : const SupportTicket(id: '', subject: '', category: 'general', status: 'open');
    final msgs = (map['messages'] as List?)
            ?.map((m) => SupportMessage.fromMap(
                m is Map ? Map<String, dynamic>.from(m) : const {}))
            .toList() ??
        <SupportMessage>[];
    // Server returns them ordered ascending already; sort defensively.
    msgs.sort((a, b) =>
        (a.createdAt ?? DateTime.now()).compareTo(b.createdAt ?? DateTime.now()));
    return SupportThread(ticket: ticket, messages: msgs);
  }
}
