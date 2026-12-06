// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../services/chat_service.dart';
import '../../services/support_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../gifting/gold_screen.dart'; // Shabdika 3.0: Gold upsell (cross-contract Agent A)
import 'support_tickets_screen.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 3.0 — Customer Support screen (requirement #9, user side).
///
///   • Premium header ("We're here to help")
///   • Non-Gold users: an attractive "Priority support is a Shabdika Gold
///     benefit" upsell card (Gold CTA) + a read-only FAQ-style tips section
///     so the page is never empty.
///   • Gold / admin: "New request" form (subject, category, message) and the
///     ticket list with status chips → conversation view.
///
/// Entry point: the Support icon in the Chat Rooms app bar (Agent C's file)
/// — the profile header entry is owned by Agent A.
/// ─────────────────────────────────────────────────────────────────────────
class SupportScreen extends StatefulWidget {
  const SupportScreen({super.key});

  @override
  State<SupportScreen> createState() => _SupportScreenState();
}

class _SupportScreenState extends State<SupportScreen> {
  final SupportService _support = SupportService.instance;
  final TextEditingController _subject = TextEditingController();
  final TextEditingController _message = TextEditingController();
  String _category = 'General';

  bool _loading = true;
  bool _isGold = false;
  List<SupportTicket> _tickets = [];
  bool _loadingTickets = false;
  bool _submitting = false;
  bool _showUpsell = false; // re-shown when the server raises SUPPORT_GOLD_REQUIRED

  static const List<String> _categories = [
    'General',
    'Payments & Coins',
    'Account',
    'Verification',
    'Report a problem',
    'Other',
  ];

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _subject.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    // Gold / admin detection (my_gold_status — admins carry status 'admin').
    final gold = await ChatService.instance.currentUserIsGold();
    if (!mounted) return;
    setState(() {
      _isGold = gold;
      _loading = false;
    });
    _loadTickets();
  }

  Future<void> _loadTickets() async {
    setState(() => _loadingTickets = true);
    final tickets = await _support.fetchMyTickets();
    if (!mounted) return;
    setState(() {
      _tickets = tickets;
      _loadingTickets = false;
    });
  }

  Future<void> _submitTicket() async {
    final subject = _subject.text.trim();
    final message = _message.text.trim();
    if (subject.isEmpty || message.isEmpty) {
      _toast('Please add a subject and describe your issue.', error: true);
      return;
    }
    setState(() => _submitting = true);
    try {
      await _support.createTicket(subject, _category, message);
      _subject.clear();
      _message.clear();
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _showUpsell = false;
      });
      _toast('Request received — our team will reply here soon.');
      await _loadTickets();
    } on SupportException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      if (e.goldRequired) {
        // Stale gold state — flip this screen back to the upsell layout.
        setState(() => _showUpsell = true);
        return;
      }
      _toast(e.message, error: true);
    } catch (e) {
      debugPrint('submitTicket: $e');
      if (!mounted) return;
      setState(() => _submitting = false);
      _toast('Could not submit your request. Please try again.', error: true);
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

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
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
        title: Text('Customer Support',
            style: GoogleFonts.playfairDisplay(
                fontSize: 21, fontWeight: FontWeight.bold, color: col.text)),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppConstants.goldColor))
          : RefreshIndicator(
              color: AppConstants.inkColor,
              onRefresh: _loadTickets,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
                children: [
                  _headerCard(col),
                  const SizedBox(height: 16),
                  if (_showUpsell || !_isGold) ...[
                    _goldUpsellCard(col),
                    const SizedBox(height: 16),
                    _tipsCard(col),
                  ] else ...[
                    _newRequestCard(col),
                    const SizedBox(height: 22),
                    _ticketsSection(col),
                  ],
                ],
              ),
            ),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────

  Widget _headerCard(AppColors col) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4A0072), Color(0xFF6A0DAD)],
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: AppConstants.inkColor.withValues(alpha: 0.25),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withValues(alpha: 0.14),
              border: Border.all(
                  color: Colors.white.withValues(alpha: 0.35), width: 1.2),
            ),
            child: const Icon(Icons.headset_mic_rounded,
                color: Colors.white, size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("We're here to help",
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
                const SizedBox(height: 4),
                Text(
                  'Ask anything about your account, coins, payments or the app — the Shabdika team replies right here.',
                  style: GoogleFonts.dmSans(
                      fontSize: 12.5,
                      color: Colors.white.withValues(alpha: 0.85),
                      height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Gold upsell (non-gold users) ─────────────────────────────────────────

  Widget _goldUpsellCard(AppColors col) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.75), width: 1.4),
        boxShadow: [
          BoxShadow(
            color: AppConstants.goldColor.withValues(alpha: 0.15),
            blurRadius: 24,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppConstants.goldColor.withValues(alpha: 0.14),
              border: Border.all(
                  color: AppConstants.goldColor.withValues(alpha: 0.5)),
            ),
            child: const Icon(Icons.workspace_premium_rounded,
                color: AppConstants.goldColor, size: 30),
          ),
          const SizedBox(height: 12),
          Text(
            'Priority support is a Shabdika Gold benefit',
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Colors.white,
                height: 1.4),
          ),
          const SizedBox(height: 8),
          Text(
            'Gold subscribers get a direct line to the Shabdika team — open a ticket and get replies right here in the app.',
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.75),
                height: 1.45),
          ),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: () => GoldScreen.show(context),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppConstants.goldColor, AppConstants.gold2Color],
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.lock_rounded, size: 15, color: Colors.black),
                  const SizedBox(width: 6),
                  Text('Get Gold',
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.black)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── FAQ-style tips (read-only, everyone) ─────────────────────────────────

  Widget _tipsCard(AppColors col) {
    const tips = <(IconData, String, String)>[
      (
        Icons.monetization_on_rounded,
        'Coins & payments',
        'Coins are bought from the wallet and never expire. If a purchase did not land, check your payment receipt — then reach out via Gold support.',
      ),
      (
        Icons.verified_rounded,
        'Blue Tick verification',
        'Applications are reviewed from your profile. Status and pricing are shown on the Blue Tick sheet before you apply.',
      ),
      (
        Icons.shield_rounded,
        'Account safety',
        'Blocked someone by mistake? Manage blocked users from Messages → ⋮ → Blocked users. Restrictions automatically expire on the stated date.',
      ),
      (
        Icons.report_rounded,
        'Report a problem',
        'For posts or users that break the rules, use the Report option on the content itself — reports are reviewed by moderators.',
      ),
      (
        Icons.workspace_premium_rounded,
        'Shabdika Gold',
        'Gold unlocks unlimited Bytes uploads, unlimited DMs, exclusive chat rooms, video calls and priority support.',
      ),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.border.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.tips_and_updates_outlined,
                  size: 18, color: AppConstants.inkColor),
              const SizedBox(width: 8),
              Text('Quick answers',
                  style: GoogleFonts.dmSans(
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'The most common questions — answered instantly.',
            style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
          ),
          const SizedBox(height: 12),
          ...tips.map((t) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: AppConstants.inkColor.withValues(alpha: 0.08),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(t.$1, size: 15, color: AppConstants.inkColor),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.$2,
                              style: GoogleFonts.dmSans(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: col.text)),
                          const SizedBox(height: 2),
                          Text(t.$3,
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5,
                                  color: col.subtext,
                                  height: 1.4)),
                        ],
                      ),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }

  // ── New request form (Gold / admin) ──────────────────────────────────────

  Widget _newRequestCard(AppColors col) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.border.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.edit_note_rounded,
                  size: 18, color: AppConstants.inkColor),
              const SizedBox(width: 8),
              Text('New request',
                  style: GoogleFonts.dmSans(
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
            ],
          ),
          const SizedBox(height: 14),
          Text('Subject',
              style: GoogleFonts.dmSans(
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                  color: col.subtext)),
          const SizedBox(height: 6),
          TextField(
            controller: _subject,
            maxLength: 120,
            style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
            decoration: _inputDecoration(col, 'e.g. Coin purchase did not arrive'),
          ),
          const SizedBox(height: 12),
          Text('Category',
              style: GoogleFonts.dmSans(
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                  color: col.subtext)),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: col.inputFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: col.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _category,
                isExpanded: true,
                dropdownColor: col.surface,
                icon: Icon(Icons.expand_more_rounded, color: col.subtext),
                style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
                items: _categories
                    .map((c) => DropdownMenuItem<String>(
                          value: c,
                          child: Text(c),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _category = v);
                },
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text('Message',
              style: GoogleFonts.dmSans(
                  fontSize: 12.5,
                  fontWeight: FontWeight.bold,
                  color: col.subtext)),
          const SizedBox(height: 6),
          TextField(
            controller: _message,
            maxLength: 2000,
            minLines: 4,
            maxLines: 6,
            style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
            decoration:
                _inputDecoration(col, 'Describe your issue in detail…'),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              onPressed: _submitting ? null : _submitTicket,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.inkColor,
                foregroundColor: Colors.white,
                elevation: 0,
                disabledBackgroundColor:
                    AppConstants.inkColor.withValues(alpha: 0.5),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: _submitting
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : Text('Submit request',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 14.5)),
            ),
          ),
        ],
      ),
    );
  }

  // ── Ticket list ──────────────────────────────────────────────────────────

  Widget _ticketsSection(AppColors col) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.confirmation_number_rounded,
                size: 18, color: AppConstants.inkColor),
            const SizedBox(width: 8),
            Text('My requests',
                style: GoogleFonts.dmSans(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const Spacer(),
            if (!_loadingTickets)
              Text('${_tickets.length}',
                  style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted)),
          ],
        ),
        const SizedBox(height: 12),
        if (_loadingTickets)
          ...List.generate(
            2,
            (_) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                height: 88,
                decoration: BoxDecoration(
                  color: col.shimmer.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          )
        else if (_tickets.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: col.border.withValues(alpha: 0.6)),
            ),
            child: Column(
              children: [
                Icon(Icons.mark_email_unread_outlined,
                    size: 30, color: col.muted),
                const SizedBox(height: 10),
                Text('No requests yet',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(
                  'Open a request above and the conversation will appear here.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(
                      fontSize: 12, color: col.subtext, height: 1.4),
                ),
              ],
            ),
          )
        else
          ..._tickets.map((t) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _ticketTile(col, t),
              )),
      ],
    );
  }

  Widget _ticketTile(AppColors col, SupportTicket ticket) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => SupportTicketThreadScreen(ticket: ticket),
            ),
          );
          if (mounted) _loadTickets(); // refresh status chips after replies
        },
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: col.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: col.border.withValues(alpha: 0.6)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            ticket.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: col.text),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SupportStatusChip(status: ticket.status),
                      ],
                    ),
                    if (ticket.adminReply != null &&
                        ticket.adminReply!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Support: ${ticket.adminReply!}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: col.subtext),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(Icons.chat_bubble_outline_rounded,
                            size: 12, color: col.muted),
                        const SizedBox(width: 4),
                        Text('${ticket.messageCount} messages',
                            style: GoogleFonts.dmSans(
                                fontSize: 11, color: col.muted)),
                        const SizedBox(width: 10),
                        Text(
                          ticket.updatedAt != null
                              ? TimeUtil.formatRelative(ticket.updatedAt!)
                              : ticket.category,
                          style: GoogleFonts.dmSans(
                              fontSize: 11, color: col.muted),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: col.muted),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(AppColors col, String hint) {
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.dmSans(fontSize: 13, color: col.muted),
      counterText: '',
      filled: true,
      fillColor: col.inputFill,
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: col.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppConstants.inkColor, width: 1.4),
      ),
    );
  }
}
