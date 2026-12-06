// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../services/auth_service.dart';
import '../../services/support_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 3.0 — Support ticket conversation (requirement #9).
///
///   • Full thread: my messages right in purple, support-team messages left
///     in gray with the team member's name
///   • Composer → support_reply; the thread auto-refreshes after every send
///   • Live status badge (open / answered / resolved / closed)
/// ─────────────────────────────────────────────────────────────────────────

/// Status chip colors — open=amber, answered=purple, resolved=green,
/// closed=gray. Shared with the ticket list in support_screen.dart.
class SupportStatusChip extends StatelessWidget {
  final String status;
  const SupportStatusChip({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final (Color bg, Color fg, IconData icon) = switch (status) {
      'open' => (
          Colors.amber.shade600.withValues(alpha: 0.15),
          Colors.amber.shade800,
          Icons.schedule_rounded
        ),
      'answered' => (
          const Color(0xFF6A0DAD).withValues(alpha: 0.14),
          const Color(0xFF6A0DAD),
          Icons.headset_mic_rounded
        ),
      'resolved' => (
          const Color(0xFF00BA7C).withValues(alpha: 0.14),
          const Color(0xFF00915E),
          Icons.check_circle_rounded
        ),
      _ => (
          Colors.grey.shade500.withValues(alpha: 0.15),
          Colors.grey.shade700,
          Icons.remove_circle_outline_rounded
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: fg),
          const SizedBox(width: 4),
          Text(
            switch (status) {
              'open' => 'Open',
              'answered' => 'Answered',
              'resolved' => 'Resolved',
              'closed' => 'Closed',
              _ => status,
            },
            style: GoogleFonts.dmSans(
                fontSize: 10.5, fontWeight: FontWeight.bold, color: fg),
          ),
        ],
      ),
    );
  }
}

class SupportTicketThreadScreen extends StatefulWidget {
  final SupportTicket ticket;

  const SupportTicketThreadScreen({super.key, required this.ticket});

  @override
  State<SupportTicketThreadScreen> createState() =>
      _SupportTicketThreadScreenState();
}

class _SupportTicketThreadScreenState extends State<SupportTicketThreadScreen> {
  final SupportService _support = SupportService.instance;
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();

  SupportThread? _thread;
  late String _status = widget.ticket.status;
  bool _loading = true;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadThread();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _loadThread() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final thread = await _support.fetchThread(widget.ticket.id);
      if (!mounted) return;
      setState(() {
        _thread = thread;
        _status = thread.ticket.status;
        _loading = false;
      });
      _jumpToBottom();
    } on SupportException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      debugPrint('loadThread: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this conversation. Please try again.';
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await _support.reply(widget.ticket.id, text);
      _input.clear();
      // Auto-refresh: re-pull the thread so the new message + status lands.
      await _loadThread();
    } on SupportException catch (e) {
      if (!mounted) return;
      _toast(e.message, error: true);
    } catch (e) {
      debugPrint('support reply: $e');
      if (!mounted) return;
      _toast('Could not send your message. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.dmSans()),
        backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final myUid = AuthService.instance.currentUid;
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: col.text),
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.ticket.subject,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(
                  fontSize: 15.5, fontWeight: FontWeight.w800, color: col.text),
            ),
            const SizedBox(height: 2),
            SupportStatusChip(status: _status),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: col.subtext),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _loadThread,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? ListView(
              padding: const EdgeInsets.all(16),
              children: List.generate(
                4,
                (i) => Align(
                  alignment:
                      i.isEven ? Alignment.centerLeft : Alignment.centerRight,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    width: 180.0 + (i % 3) * 40,
                    height: 46,
                    decoration: BoxDecoration(
                      color: col.shimmer.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ),
            )
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.error_outline_rounded,
                            size: 34, color: Colors.redAccent),
                        const SizedBox(height: 12),
                        Text(_error!,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                                fontSize: 13.5, color: col.subtext)),
                        const SizedBox(height: 16),
                        OutlinedButton(
                          onPressed: _loadThread,
                          child: Text('Try again',
                              style: GoogleFonts.dmSans(
                                  fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Expanded(
                      child: ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(14, 16, 14, 10),
                        itemCount: _thread!.messages.length,
                        itemBuilder: (context, i) {
                          final msg = _thread!.messages[i];
                          final mine =
                              msg.senderUid == myUid && !msg.isFromAdmin;
                          return _bubble(col, msg, mine);
                        },
                      ),
                    ),
                    _composer(col),
                  ],
                ),
    );
  }

  Widget _bubble(AppColors col, SupportMessage msg, bool mine) {
    final time = msg.createdAt != null
        ? TimeUtil.formatExactShort(msg.createdAt!)
        : '';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.78),
        decoration: BoxDecoration(
          // My messages: purple. Support team: soft gray.
          color: mine
              ? AppConstants.inkColor.withValues(alpha: 0.12)
              : Colors.grey.shade500.withValues(alpha: 0.14),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(mine ? 16 : 4),
            bottomRight: Radius.circular(mine ? 4 : 16),
          ),
          border: Border.all(
            color: mine
                ? AppConstants.inkColor.withValues(alpha: 0.25)
                : col.border.withValues(alpha: 0.7),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!mine) ...[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.headset_mic_rounded,
                      size: 12, color: AppConstants.inkColor),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      // Admin sender name; falls back to the team label.
                      (msg.senderName.isNotEmpty &&
                              msg.senderName.toLowerCase() != 'user')
                          ? msg.senderName
                          : 'Shabdika Support',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: AppConstants.inkColor),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text('· Support team',
                      style: GoogleFonts.dmSans(
                          fontSize: 10, color: col.muted)),
                ],
              ),
              const SizedBox(height: 5),
            ],
            Text(
              msg.message,
              style: GoogleFonts.dmSans(
                  fontSize: 13.5, color: col.text, height: 1.45),
            ),
            const SizedBox(height: 4),
            Text(
              time,
              style: GoogleFonts.dmSans(fontSize: 9.5, color: col.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _composer(AppColors col) {
    // Closed tickets are read-only conversations.
    final readOnly = _status == 'closed' || _status == 'resolved';
    return Container(
      padding: EdgeInsets.fromLTRB(
          12, 10, 12, 10 + MediaQuery.of(context).padding.bottom),
      decoration: BoxDecoration(
        color: col.surface,
        border: Border(top: BorderSide(color: col.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              enabled: !readOnly,
              maxLines: 4,
              minLines: 1,
              maxLength: 2000,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                hintText: readOnly
                    ? 'This request is ${_status} — replies are closed.'
                    : 'Write a reply to the support team…',
                hintStyle:
                    GoogleFonts.dmSans(fontSize: 13, color: col.muted),
                counterText: '',
                filled: true,
                fillColor: col.inputFill,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 11),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: col.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide:
                      BorderSide(color: AppConstants.inkColor, width: 1.4),
                ),
                disabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: col.border),
                ),
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: (readOnly || _sending) ? null : _send,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: (readOnly || _sending)
                    ? AppConstants.inkColor.withValues(alpha: 0.4)
                    : AppConstants.inkColor,
                shape: BoxShape.circle,
              ),
              child: _sending
                  ? const Padding(
                      padding: EdgeInsets.all(11),
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.send_rounded,
                      color: Colors.white, size: 19),
            ),
          ),
        ],
      ),
    );
  }
}
