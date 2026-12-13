// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/chat_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../../widgets/report_sheet.dart';
import '../../widgets/user_avatar.dart';
import 'dm_chat_screen.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Messages inbox (Phase 2 DMs).
///   • Chats tab: active conversations (+ outgoing pending)
///   • Requests tab: incoming DM requests → Accept / Decline
///   • App bar menu: blocked users management
/// ─────────────────────────────────────────────────────────────────────────

class DmListScreen extends StatefulWidget {
  const DmListScreen({super.key});

  @override
  State<DmListScreen> createState() => _DmListScreenState();
}

class _DmListScreenState extends State<DmListScreen>
    with SingleTickerProviderStateMixin {
  final ChatService _chat = ChatService.instance;
  late final TabController _tabs = TabController(length: 2, vsync: this);
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  List<DmConversation> _all = [];
  bool _loading = true;
  StreamSubscription<void>? _sub;

  List<DmConversation> get _chats {
    final base = _all
        .where((c) => c.isActive || (c.isPending && !c.incomingPending))
        .toList();
    if (_query.isEmpty) return base;
    final q = _query.toLowerCase();
    return base
        .where((c) =>
            (c.otherName ?? '').toLowerCase().contains(q) ||
            (c.otherUsername ?? '').toLowerCase().contains(q))
        .toList();
  }
  List<DmConversation> get _requests =>
      _all.where((c) => c.isPending && c.incomingPending).toList();

  @override
  void initState() {
    super.initState();
    _load();
    _sub = _chat.watchConversations().listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tabs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final convs = await _chat.getConversations();
    if (mounted) {
      setState(() {
        _all = convs;
        _loading = false;
      });
    }
  }

  void _openChat(DmConversation c) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => DmChatScreen(
                conversation: c,
                peerName: c.otherName ?? 'Writer',
                peerPhoto: c.otherPhoto,
              )),
    );
    _load();
  }

  Future<void> _accept(DmConversation c) async {
    try {
      await _chat.acceptDm(c.id);
      await _load();
      if (mounted) _openChat(c);
    } on ChatException catch (e) {
      _toast(e.message, error: true);
    }
  }

  Future<void> _decline(DmConversation c) async {
    try {
      await _chat.declineDm(c.id);
      await _load();
    } on ChatException catch (e) {
      _toast(e.message, error: true);
    }
  }

  // ── Task 41 — long-press a chat → Delete chat (for me) ──────────────────
  void _showChatOptions(DmConversation c) {
    final col = AppColors.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 10),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded,
                  color: Colors.redAccent),
              title: Text('Delete chat',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      color: Colors.redAccent,
                      fontSize: 15)),
              subtitle: Text(
                  'The chat will disappear from your list — it reappears on a new message.',
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext)),
              onTap: () {
                Navigator.pop(sheetCtx);
                _confirmDeleteChat(c);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _confirmDeleteChat(DmConversation c) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete chat?',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          'The entire chat with ${c.otherName ?? 'Writer'} will disappear from your list. It won\'t affect their chat.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('CANCEL',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    color: AppColors.of(context).muted)),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              // Optimistic: remove from the list at once.
              setState(() => _all =
                  _all.where((x) => x.id != c.id).toList());
              try {
                await _chat.deleteDmConversationForMe(c.id);
              } on ChatException catch (e) {
                await _load();
                _toast(e.message, error: true);
                return;
              } catch (e) {
                debugPrint('deleteDmConversationForMe: $e');
              }
              await _load();
            },
            child: Text('DELETE',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold, color: Colors.red)),
          ),
        ],
      ),
    );
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.dmSans()),
        backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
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
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Messages',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 22, fontWeight: FontWeight.bold, color: col.text)),
            // Revision 6 — live inbox summary under the title.
            Text(
              _all.isEmpty
                  ? 'Your conversations live here'
                  : '${_chats.length} conversation${_chats.length == 1 ? '' : 's'}'
                    '${_requests.isEmpty ? '' : ' • ${_requests.length} request${_requests.length == 1 ? '' : 's'}'}',
              style: GoogleFonts.dmSans(
                  fontSize: 11.5, color: col.muted, fontWeight: FontWeight.w500),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert_rounded, color: col.text),
            color: col.surface,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: col.border)),
            onSelected: (v) {
              if (v == 'blocked') _openBlockedUsers();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'blocked',
                child: Row(children: [
                  Icon(Icons.block_rounded, size: 18, color: col.subtext),
                  const SizedBox(width: 10),
                  Text('Blocked users',
                      style: GoogleFonts.dmSans(fontSize: 14)),
                ]),
              ),
            ],
          ),
        ],
        bottom: PreferredSize(
          // TabBar (48) + gold→ink hairline (1) + breathing room.
          preferredSize: const Size.fromHeight(54),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TabBar(
                controller: _tabs,
                indicatorColor: AppConstants.goldColor,
                indicatorSize: TabBarIndicatorSize.label,
                indicatorWeight: 2.5,
                labelColor: col.text,
                unselectedLabelColor: col.muted,
                labelStyle: GoogleFonts.dmSans(
                    fontWeight: FontWeight.w800, fontSize: 14),
                unselectedLabelStyle:
                    GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w500),
                dividerColor: Colors.transparent,
                tabs: [
                  Tab(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Chats'),
                        if (_chats.any((c) => c.unreadCount > 0)) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: col.ink,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Text(
                              '${_chats.fold<int>(0, (s, c) => s + c.unreadCount)}',
                              style: GoogleFonts.dmSans(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Tab(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Requests'),
                        if (_requests.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: Colors.redAccent,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Text('${_requests.length}',
                                style: GoogleFonts.dmSans(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              // Gold → ink hairline under the tabs (matches the glass bottom bar).
              Container(
                height: 1,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      AppConstants.goldColor.withValues(alpha: 0.4),
                      col.ink.withValues(alpha: 0.3),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.4, 0.6, 1.0],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      body: Column(
        children: [
          // Revision 6 — premium search field: filters conversations by name
          // or @username across the Chats tab.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v.trim()),
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                hintText: 'Search writers…',
                prefixIcon: Icon(Icons.search_rounded,
                    color: col.muted, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: Icon(Icons.close_rounded,
                            size: 16, color: col.muted),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      ),
                filled: true,
                fillColor: col.inputFill,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(color: col.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                      color: col.ink.withValues(alpha: 0.6), width: 1.4),
                ),
                hintStyle: GoogleFonts.dmSans(
                    fontSize: 13.5, color: col.muted),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? ListView.builder(
                    padding: const EdgeInsets.all(20),
                    itemCount: 5,
                    itemBuilder: (_, i) => Container(
                      height: 66,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: col.shimmer.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                  )
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _buildChatList(col, _chats,
                          emptyTitle:
                              _query.isEmpty ? 'No conversations yet' : 'No matches',
                          emptySub: _query.isEmpty
                              ? 'The Message button appears on a writer\'s profile once you both follow each other.'
                              : 'No conversation matches \"$_query\".'),
                      _requests.isEmpty
                          ? _empty(col,
                              icon: Icons.mark_email_unread_outlined,
                              title: 'No requests',
                              sub:
                                  'When a writer sends you a DM request, it will appear here.')
                          : RefreshIndicator(
                              color: AppConstants.inkColor,
                              onRefresh: _load,
                              child: ListView.builder(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 14, 20, 30),
                                itemCount: _requests.length,
                                itemBuilder: (context, i) =>
                                    _requestCard(col, _requests[i]),
                              ),
                            ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildChatList(AppColors col, List<DmConversation> items,
      {required String emptyTitle, required String emptySub}) {
    if (items.isEmpty) {
      return _empty(col,
          icon: Icons.chat_bubble_outline_rounded,
          title: emptyTitle,
          sub: emptySub);
    }
    return RefreshIndicator(
      color: AppConstants.inkColor,
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 30),
        itemCount: items.length,
        itemBuilder: (context, i) => _chatTile(col, items[i]),
      ),
    );
  }

  Widget _chatTile(AppColors col, DmConversation c) {
    final isOutgoingPending = c.isPending && !c.incomingPending;
    final showPreview = c.isActive;
    final unread = c.unreadCount > 0;
    // Revision 6 — premium chat card: soft elevation, ink accent while
    // unread, presence dot with glow, and a cleaner time/unread layout.
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: unread ? col.ink.withValues(alpha: 0.05) : col.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: unread
                ? col.ink.withValues(alpha: 0.35)
                : col.border.withValues(alpha: 0.6)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ListTile(
        onTap: () => _openChat(c),
        onLongPress: () => _showChatOptions(c),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        leading: Stack(
          clipBehavior: Clip.none,
          children: [
            UserAvatar(
              name: c.otherName ?? 'Writer',
              imageUrl: c.otherPhoto,
              radius: 24,
            ),
            // Task 58 — "Active now" presence dot with a soft glow ring
            if (c.isActive && c.isOtherActiveNow)
              Positioned(
                right: -1,
                bottom: -1,
                child: Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    color: Colors.green,
                    shape: BoxShape.circle,
                    border: Border.all(color: col.card, width: 2),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.green.withValues(alpha: 0.5),
                          blurRadius: 6),
                    ],
                  ),
                ),
              ),
          ],
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                c.otherName?.isNotEmpty == true ? c.otherName! : 'Writer',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                    fontSize: 14.5,
                    fontWeight:
                        unread ? FontWeight.w800 : FontWeight.w700,
                    color: col.text),
              ),
            ),
            const SizedBox(width: 8),
            Text(
                c.lastMessageAt != null
                    ? TimeUtil.formatRelative(c.lastMessageAt!)
                    : '',
                style: GoogleFonts.dmSans(
                    fontSize: 10.5,
                    fontWeight: unread ? FontWeight.w700 : FontWeight.w400,
                    color: unread ? col.ink : col.subtext)),
          ],
        ),
        subtitle: Row(
          children: [
            Expanded(
              child: Text(
                isOutgoingPending
                    ? 'Request pending…'
                    : (showPreview &&
                            c.lastMessagePreview?.isNotEmpty == true)
                        ? c.lastMessagePreview!
                        : 'Say hello ✨',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    color: unread ? col.text : col.subtext,
                    fontWeight: unread ? FontWeight.w600 : FontWeight.w400),
              ),
            ),
            if (unread) ...[
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                    color: col.ink,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                          color: col.ink.withValues(alpha: 0.4),
                          blurRadius: 8,
                          offset: const Offset(0, 2)),
                    ]),
                child: Text(
                  c.unreadCount > 9 ? '9+' : '${c.unreadCount}',
                  style: GoogleFonts.dmSans(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Colors.white),
                ),
              ),
            ],
          ],
        ),
        trailing: unread
            ? null
            : (isOutgoingPending
                ? Icon(Icons.schedule_rounded, size: 18, color: col.subtext)
                : Icon(Icons.chevron_right_rounded,
                    size: 20, color: col.muted.withValues(alpha: 0.6))),
      ),
    );
  }

  Widget _requestCard(AppColors col, DmConversation c) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              UserAvatar(
                name: c.otherName ?? 'Writer',
                imageUrl: c.otherPhoto,
                radius: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        c.otherName?.isNotEmpty == true
                            ? c.otherName!
                            : 'Writer',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: col.text)),
                    if (c.otherUsername?.isNotEmpty == true)
                      Text(
                          // Revision 6 — guard against handles saved with a
                          // leading '@' (rendered '@@name').
                          c.otherUsername!.startsWith('@')
                              ? c.otherUsername!
                              : '@${c.otherUsername}',
                          style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              color: AppConstants.goldColor,
                              fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              Text(TimeUtil.formatRelative(c.createdAt),
                  style:
                      GoogleFonts.dmSans(fontSize: 11, color: col.subtext)),
            ],
          ),
          if (c.lastMessagePreview?.isNotEmpty == true) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: col.inputFill,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(c.lastMessagePreview!,
                  style: GoogleFonts.dmSans(
                      fontSize: 13, color: col.text, height: 1.4)),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _decline(c),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: col.subtext,
                    side: BorderSide(color: col.border),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    minimumSize: const Size.fromHeight(40),
                  ),
                  child: Text('Decline',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 13.5)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _accept(c),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: col.ink,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    minimumSize: const Size.fromHeight(40),
                  ),
                  child: Text('Accept',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 13.5)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _empty(AppColors col,
      {required IconData icon,
      required String title,
      required String sub}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: AppConstants.inkColor.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 32, color: AppConstants.inkColor),
            ),
            const SizedBox(height: 16),
            Text(title,
                textAlign: TextAlign.center,
                style: GoogleFonts.playfairDisplay(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 6),
            Text(sub,
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 13.5, color: col.subtext, height: 1.4)),
          ],
        ),
      ),
    );
  }

  // ── Blocked users management ────────────────────────────────────────────

  void _openBlockedUsers() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _BlockedUsersSheet(),
    );
  }
}

class _BlockedUsersSheet extends StatefulWidget {
  const _BlockedUsersSheet();

  @override
  State<_BlockedUsersSheet> createState() => _BlockedUsersSheetState();
}

class _BlockedUsersSheetState extends State<_BlockedUsersSheet> {
  final ChatService _chat = ChatService.instance;
  List<BlockedUser> _blocked = [];
  bool _loading = true;
  String? _unblocking;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final users = await _chat.getMyBlockedUsers();
    if (mounted) {
      setState(() {
        _blocked = users;
        _loading = false;
      });
    }
  }

  Future<void> _unblock(BlockedUser u) async {
    setState(() => _unblocking = u.userUid);
    try {
      await _chat.unblockUser(u.userUid);
      await _load();
    } on ChatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    } finally {
      if (mounted) setState(() => _unblocking = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.65),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                  color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('Blocked users',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
          ),
          const Divider(height: 1),
          Flexible(
            child: _loading
                ? const Center(
                    child: Padding(
                        padding: EdgeInsets.all(28),
                        child:
                            CircularProgressIndicator(strokeWidth: 2)))
                : _blocked.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                            'You have not blocked anyone.\nBlocked users cannot DM you.',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                                fontSize: 13.5, color: col.subtext,
                                height: 1.5)),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 20),
                        itemCount: _blocked.length,
                        itemBuilder: (context, i) {
                          final u = _blocked[i];
                          return ListTile(
                            leading: UserAvatar(
                              name: u.name ?? 'Writer',
                              imageUrl: u.photoUrl,
                              radius: 19,
                            ),
                            title: Text(u.name ?? 'Writer',
                                style: GoogleFonts.dmSans(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                    color: col.text)),
                            subtitle: u.username?.isNotEmpty == true
                                ? Text(
                                    // Task 68 — guard against handles saved
                                    // with a leading '@' (rendered '@@name').
                                    u.username!.startsWith('@')
                                        ? u.username!
                                        : '@${u.username}',
                                    style: GoogleFonts.dmSans(
                                        fontSize: 12, color: col.subtext))
                                : null,
                            trailing: _unblocking == u.userUid
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : TextButton(
                                    onPressed: () => _unblock(u),
                                    child: Text('Unblock',
                                        style: GoogleFonts.dmSans(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                            color:
                                                AppConstants.inkColor))),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
