// ignore_for_file: use_build_context_synchronously

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Customer Support
//
// Mirrors the Gold / Restriction admin conventions. Wired to the deployed
// support RPCs:
//   • Tickets list  — admin_list_tickets(p_status, p_query) with status
//     filter chips (all / open / answered / resolved / closed) + search.
//     Rows show the user (photo, name, @username, gold star when is_gold),
//     subject, category, status chip and the last-updated time. Gold
//     subscribers get a subtle gold border.
//   • Conversation  — admin_get_thread(p_ticket_id) → {ticket, messages:
//     [{sender_role, message, created_at, sender_name}]} opened in a bottom
//     sheet; reply composer → admin_reply_ticket(p_ticket_id, p_message);
//     status chips → admin_set_ticket_status(p_ticket_id, p_status).
// ═══════════════════════════════════════════════════════════════════════════

class SupportAdminPage extends StatefulWidget {
  const SupportAdminPage({super.key});

  @override
  State<SupportAdminPage> createState() => _SupportAdminPageState();
}

class _SupportAdminPageState extends State<SupportAdminPage> {
  final _sb = Supabase.instance.client;

  List<Map<String, dynamic>>? _tickets;
  bool _loading = true;
  String _statusFilter = 'all';

  // Search (debounced)
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final res = await _sb.rpc('admin_list_tickets', params: {
        'p_status': _statusFilter,
        'p_query': _query.isEmpty ? null : _query,
      });
      if (!mounted) return;
      setState(() {
        _tickets = res is List
            ? res
                .whereType<Map>()
                .map((r) => Map<String, dynamic>.from(r))
                .toList()
            : [];
        _loading = false;
      });
    } catch (e) {
      debugPrint('SupportAdmin load: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      _query = value.trim();
      if (mounted) _load();
    });
  }

  void _setStatusFilter(String value) {
    if (_statusFilter == value) return;
    setState(() {
      _statusFilter = value;
      _loading = true;
    });
    _load();
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final tickets = _tickets;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Customer Support',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Answer user tickets • update status • Gold members flagged',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: TextField(
          controller: _searchCtrl,
          onChanged: _onSearchChanged,
          decoration: InputDecoration(
            hintText: 'Search subject, username or name…',
            hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 13),
            prefixIcon: Icon(Icons.search_rounded, color: col.muted, size: 20),
            filled: true,
            fillColor: col.card,
            contentPadding: const EdgeInsets.symmetric(vertical: 0),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: col.border)),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: col.border)),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in const ['all', 'open', 'answered', 'resolved', 'closed'])
            _statusChip(col, s, _capitalize(s)),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : tickets == null || tickets.isEmpty
                ? Center(
                    child: Text(
                        _query.isEmpty && _statusFilter == 'all'
                            ? 'No support tickets yet'
                            : 'No tickets match this filter',
                        style: GoogleFonts.dmSans(color: col.muted)))
                : RefreshIndicator(
                    color: AppConstants.goldColor,
                    onRefresh: _load,
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      itemCount: tickets.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) => _buildTicketRow(col, tickets[i]),
                    ),
                  ),
      ),
    ]);
  }

  Widget _statusChip(AppColors col, String value, String label) {
    final selected = _statusFilter == value;
    return InkWell(
      onTap: () => _setStatusFilter(value),
      borderRadius: BorderRadius.circular(99),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? AppConstants.goldColor.withValues(alpha: 0.18)
              : col.card,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
              color: selected ? AppConstants.goldColor : col.border),
        ),
        child: Text(label,
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: selected ? AppConstants.goldColor : col.muted)),
      ),
    );
  }

  Color _statusColor(String status) {
    return switch (status) {
      'open' => Colors.orange,
      'answered' => Colors.blue,
      'resolved' => Colors.green,
      'closed' => Colors.blueGrey,
      _ => Colors.blueGrey,
    };
  }

  Widget _buildTicketRow(AppColors col, Map<String, dynamic> t) {
    final isGold = t['is_gold'] == true;
    final name = (t['display_name']?.toString().isNotEmpty == true)
        ? t['display_name'].toString()
        : (t['username']?.toString().isNotEmpty == true)
            ? t['username'].toString()
            : 'User';
    final username = t['username']?.toString() ?? '';
    final photo = t['photo_url']?.toString() ?? '';
    final subject = t['subject']?.toString() ?? '';
    final category = t['category']?.toString() ?? '';
    final status = t['status']?.toString() ?? 'open';
    final updated = DateTime.tryParse(t['updated_at']?.toString() ?? '');
    final statusColor = _statusColor(status);

    return GestureDetector(
      onTap: () => _openTicket(t),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: isGold
                  ? AppConstants.goldColor.withValues(alpha: 0.45)
                  : col.border,
              width: isGold ? 1.3 : 1),
        ),
        child: Row(children: [
        CircleAvatar(
          radius: 20,
          backgroundColor: AppConstants.goldColor.withValues(alpha: 0.12),
          backgroundImage: photo.isNotEmpty ? NetworkImage(photo) : null,
          child: photo.isEmpty
              ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: AppConstants.goldColor))
              : null,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Flexible(
                    child: Text(name,
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: col.text),
                        overflow: TextOverflow.ellipsis),
                  ),
                  if (isGold) ...[
                    const SizedBox(width: 5),
                    const Icon(Icons.star_rounded,
                        size: 15, color: AppConstants.goldColor),
                  ],
                  if (username.isNotEmpty) ...[
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text('@$username',
                          style: GoogleFonts.dmSans(
                              fontSize: 10.5, color: col.muted),
                          overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ]),
                const SizedBox(height: 2),
                Text(subject,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: col.subtext)),
                const SizedBox(height: 3),
                Row(children: [
                  if (category.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: col.inputFill,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(category,
                          style: GoogleFonts.dmSans(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w600,
                              color: col.muted)),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Text(
                      updated != null
                          ? 'Updated ${TimeUtil.formatRelative(updated)}'
                          : '',
                      style: GoogleFonts.dmSans(
                          fontSize: 10, color: col.muted)),
                ]),
              ]),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(status.toUpperCase(),
              style: GoogleFonts.dmSans(
                  fontSize: 9.5,
                  fontWeight: FontWeight.bold,
                  color: statusColor)),
        ),
      ]),
        ),
      );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // CONVERSATION — admin_get_thread + admin_reply_ticket + status control
  // ─────────────────────────────────────────────────────────────────────────

  void _openTicket(Map<String, dynamic> t) {
    final ticketId = t['id']?.toString() ?? '';
    if (ticketId.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _TicketConversationSheet(
        ticket: t,
        sb: _sb,
        onToast: _toast,
        onChanged: _load,
      ),
    );
  }

  String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
}

// ═══════════════════════════════════════════════════════════════════════════
// Conversation bottom sheet
// ═══════════════════════════════════════════════════════════════════════════

class _TicketConversationSheet extends StatefulWidget {
  final Map<String, dynamic> ticket;
  final SupabaseClient sb;
  final void Function(String msg, {bool error}) onToast;
  final VoidCallback onChanged;

  const _TicketConversationSheet({
    required this.ticket,
    required this.sb,
    required this.onToast,
    required this.onChanged,
  });

  @override
  State<_TicketConversationSheet> createState() =>
      _TicketConversationSheetState();
}

class _TicketConversationSheetState extends State<_TicketConversationSheet> {
  List<Map<String, dynamic>> _messages = [];
  Map<String, dynamic> _ticket = const {};
  bool _loading = true;
  bool _sending = false;
  String? _busyStatus;
  final TextEditingController _replyCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _ticket = widget.ticket;
    _loadThread();
  }

  @override
  void dispose() {
    _replyCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String get _ticketId => _ticket['id']?.toString() ?? '';

  Future<void> _loadThread() async {
    if (_ticketId.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final res =
          await widget.sb.rpc('admin_get_thread', params: {'p_ticket_id': _ticketId});
      if (!mounted) return;
      Map<String, dynamic> ticket = Map<String, dynamic>.from(_ticket);
      List<Map<String, dynamic>> messages = [];
      if (res is Map) {
        final map = Map<String, dynamic>.from(res);
        if (map['ticket'] is Map) {
          ticket = Map<String, dynamic>.from(map['ticket'] as Map);
          // keep the joined user info from the list row
          ticket['display_name'] ??= _ticket['display_name'];
          ticket['username'] ??= _ticket['username'];
          ticket['photo_url'] ??= _ticket['photo_url'];
          ticket['is_gold'] ??= _ticket['is_gold'];
        }
        if (map['messages'] is List) {
          messages = (map['messages'] as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      }
      setState(() {
        _ticket = ticket;
        _messages = messages;
        _loading = false;
      });
      _scrollToBottom();
    } catch (e) {
      debugPrint('SupportAdmin thread: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendReply() async {
    final message = _replyCtrl.text.trim();
    if (message.isEmpty || _sending || _ticketId.isEmpty) return;
    setState(() => _sending = true);
    try {
      await widget.sb.rpc('admin_reply_ticket',
          params: {'p_ticket_id': _ticketId, 'p_message': message});
      _replyCtrl.clear();
      widget.onToast('Reply sent — the user has been notified');
      await _loadThread();
      widget.onChanged();
    } catch (e) {
      widget.onToast('Reply failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _setStatus(String status) async {
    if (_busyStatus != null || _ticketId.isEmpty) return;
    setState(() => _busyStatus = status);
    try {
      await widget.sb.rpc('admin_set_ticket_status',
          params: {'p_ticket_id': _ticketId, 'p_status': status});
      widget.onToast('Ticket marked ${_capitalize(status)}');
      setState(() => _ticket = {..._ticket, 'status': status});
      widget.onChanged();
    } catch (e) {
      widget.onToast('Status change failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyStatus = null);
    }
  }

  String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final status = _ticket['status']?.toString() ?? 'open';
    final isGold = _ticket['is_gold'] == true;
    final name = (_ticket['display_name']?.toString().isNotEmpty == true)
        ? _ticket['display_name'].toString()
        : (_ticket['username']?.toString().isNotEmpty == true)
            ? _ticket['username'].toString()
            : 'User';
    final photo = _ticket['photo_url']?.toString() ?? '';
    final viewInsets = MediaQuery.of(context).viewInsets.bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: viewInsets),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.88),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // ── Header ────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      CircleAvatar(
                        radius: 20,
                        backgroundColor:
                            AppConstants.goldColor.withValues(alpha: 0.12),
                        backgroundImage:
                            photo.isNotEmpty ? NetworkImage(photo) : null,
                        child: photo.isEmpty
                            ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: AppConstants.goldColor))
                            : null,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Flexible(
                                  child: Text(_ticket['subject']?.toString() ??
                                      'Support ticket',
                                      style: GoogleFonts.playfairDisplay(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                          color: col.text),
                                      overflow: TextOverflow.ellipsis),
                                ),
                                if (isGold) ...[
                                  const SizedBox(width: 5),
                                  const Icon(Icons.star_rounded,
                                      size: 16, color: AppConstants.goldColor),
                                ],
                              ]),
                              const SizedBox(height: 2),
                              Text('$name · ${_ticket['category'] ?? ''}',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11, color: col.muted),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ]),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        color: col.muted,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    // Status chips
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final s in const ['open', 'answered', 'resolved', 'closed'])
                        _statusChip(col, s, status),
                    ]),
                  ]),
            ),
            const Divider(height: 1),
            // ── Thread ────────────────────────────────────────────────
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(
                          color: AppConstants.goldColor))
                  : _messages.isEmpty
                      ? Center(
                          child: Text('No messages in this thread',
                              style: GoogleFonts.dmSans(color: col.muted)))
                      : ListView.builder(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.all(16),
                          itemCount: _messages.length,
                          itemBuilder: (ctx, i) =>
                              _buildMessageBubble(col, _messages[i]),
                        ),
            ),
            const Divider(height: 1),
            // ── Reply composer ────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _replyCtrl,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _sendReply(),
                    style: GoogleFonts.dmSans(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Write a reply…',
                      hintStyle:
                          GoogleFonts.dmSans(color: col.muted, fontSize: 13),
                      filled: true,
                      fillColor: col.card,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: col.border)),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: col.border)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 46,
                  width: 46,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.black,
                      elevation: 0,
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: _sending ? null : _sendReply,
                    child: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.black))
                        : const Icon(Icons.send_rounded, size: 20),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _statusChip(AppColors col, String value, String current) {
    final selected = current == value;
    final accent = switch (value) {
      'open' => Colors.orange,
      'answered' => Colors.blue,
      'resolved' => Colors.green,
      'closed' => Colors.blueGrey,
      _ => Colors.blueGrey,
    };
    return InkWell(
      onTap: () => _setStatus(value),
      borderRadius: BorderRadius.circular(99),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.16) : col.card,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: selected ? accent : col.border),
        ),
        child: _busyStatus == value
            ? SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2, color: accent))
            : Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  switch (value) {
                    'open' => Icons.inbox_rounded,
                    'answered' => Icons.reply_rounded,
                    'resolved' => Icons.check_circle_rounded,
                    _ => Icons.archive_rounded,
                  },
                  size: 13,
                  color: selected ? accent : col.muted,
                ),
                const SizedBox(width: 5),
                Text(_capitalize(value),
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: selected ? accent : col.muted)),
              ]),
      ),
    );
  }

  Widget _buildMessageBubble(AppColors col, Map<String, dynamic> m) {
    final role = m['sender_role']?.toString() ?? 'user';
    final isAdmin = role == 'admin';
    final text = m['message']?.toString() ?? '';
    final created = DateTime.tryParse(m['created_at']?.toString() ?? '');
    final senderName = m['sender_name']?.toString();
    final df = DateFormat('d MMM, HH:mm');

    return Align(
      alignment: isAdmin ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.72),
        decoration: BoxDecoration(
          color: isAdmin
              ? AppConstants.goldColor.withValues(alpha: 0.16)
              : col.card,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isAdmin ? 16 : 4),
            bottomRight: Radius.circular(isAdmin ? 4 : 16),
          ),
          border: Border.all(
              color: isAdmin
                  ? AppConstants.goldColor.withValues(alpha: 0.4)
                  : col.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            isAdmin
                ? 'Support team'
                : (senderName?.isNotEmpty == true ? senderName! : 'User'),
            style: GoogleFonts.dmSans(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: isAdmin ? AppConstants.goldColor : col.muted),
          ),
          const SizedBox(height: 3),
          SelectableText(text,
              style: GoogleFonts.dmSans(fontSize: 13, height: 1.45, color: col.text)),
          const SizedBox(height: 3),
          Text(created != null ? df.format(created.toLocal()) : '',
              style: GoogleFonts.dmSans(fontSize: 9, color: col.muted)),
        ]),
      ),
    );
  }
}
