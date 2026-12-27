// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/auth_service.dart';
import '../../services/chat_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../gifting/gold_screen.dart'; // Shabdika 3.0: Gold upsell
import '../support/support_screen.dart'; // Shabdika 3.0: Customer Support entry
import 'create_room_screen.dart';
import 'dm_list_screen.dart';
import 'room_chat_screen.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Public chat rooms hub (Phase 2 "Community").
///   • Discover: browse & join public rooms (text + emoji only)
///   • My Rooms: rooms you own / admin / joined
///   • App bar → Messages (DM inbox with requests)
/// ─────────────────────────────────────────────────────────────────────────

class ChatRoomsScreen extends StatefulWidget {
  const ChatRoomsScreen({super.key});

  @override
  State<ChatRoomsScreen> createState() => _ChatRoomsScreenState();
}

class _ChatRoomsScreenState extends State<ChatRoomsScreen>
    with SingleTickerProviderStateMixin {
  final ChatService _chat = ChatService.instance;
  late final TabController _tabs = TabController(length: 2, vsync: this);

  List<ChatRoom> _discover = [];
  List<ChatRoom> _myRooms = [];
  final Set<String> _joinedIds = {}; // rooms I'm already a member of
  bool _loading = true;
  bool _loadingMine = false;
  String _query = '';
  Timer? _debounce;
  int _dmRequests = 0;

  /// rev 25 — room CREATION is reserved for admins, moderators and Gold
  /// members. Everyone can still join any room and chat. Null = not checked
  /// yet (the FAB stays usable; the authoritative check runs again on tap).
  bool? _canCreateRoom;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (_tabs.indexIsChanging) return;
      if (_tabs.index == 1 && _myRooms.isEmpty) _loadMyRooms();
    });
    _load();
    _loadMyRooms(); // warm the joined set so Discover shows correct badges
    _loadDmBadge();
    _refreshCreateAccess();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final rooms = await _chat.getRooms(query: _query);
    if (mounted) setState(() {
      _discover = rooms;
      _loading = false;
    });
  }

  Future<void> _loadMyRooms() async {
    setState(() => _loadingMine = true);
    final rooms = await _chat.getMyRooms();
    if (mounted) {
      setState(() {
        _myRooms = rooms;
        _joinedIds
          ..clear()
          ..addAll(rooms.map((r) => r.id));
        _loadingMine = false;
      });
    }
  }

  Future<void> _loadDmBadge() async {
    final n = await _chat.pendingDmRequestCount();
    if (mounted) setState(() => _dmRequests = n);
  }

  /// rev 25 — can the signed-in user CREATE a room? Platform admins and
  /// moderators (role or badge) and Gold/Pro members. The server trigger
  /// (assert_room_create_premium) stays the authoritative gate; this only
  /// drives the UI so free users get the Gold upsell instead of an error.
  Future<bool> _computeCanCreateRoom() async {
    final profile = AuthService.instance.currentProfile;
    if (profile?.role == 'admin' || profile?.role == 'moderator') return true;
    if (profile?.isModerator ?? false) return true;
    if (await _chat.currentUserIsAdmin()) return true;
    if (await _chat.currentUserIsGold()) return true;
    return false;
  }

  Future<void> _refreshCreateAccess() async {
    final can = await _computeCanCreateRoom();
    if (mounted) setState(() => _canCreateRoom = can);
  }

  void _onSearchChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      setState(() => _query = v);
      _load();
    });
  }

  /// Shabdika 2.0 — opening a room NEVER auto-joins it. Joining happens
  /// only when the user explicitly presses "Join room to chat" inside the
  /// room screen; already-joined rooms open straight into the composer.
  void _openRoom(ChatRoom room) async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => RoomChatScreen(room: room)),
    );
    if (mounted) {
      _load();
      _loadMyRooms(); // refresh joined badges after join/leave
    }
  }

  /// rev 25 — the FAB is open to everyone, but what happens depends on the
  /// access level: admins/moderators/Gold members go to the create screen;
  /// free users see the Gold upsell (joining + chatting stay fully open).
  Future<void> _openCreate() async {
    final can = await _computeCanCreateRoom();
    if (!mounted) return;
    setState(() => _canCreateRoom = can);
    if (!can) {
      _showCreateRestrictedDialog();
      return;
    }
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const CreateRoomScreen()),
    );
    if (created == true && mounted) {
      _load();
      _tabs.animateTo(1);
      _loadMyRooms();
    }
  }

  /// rev 25 — Gold upsell for users without create access. Joining and
  /// chatting remain open to every member.
  void _showCreateRestrictedDialog() {
    final col = AppColors.of(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: col.surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppConstants.goldColor.withValues(alpha: 0.12),
                border: Border.all(
                    color: AppConstants.goldColor.withValues(alpha: 0.45),
                    width: 1.4),
                boxShadow: [
                  BoxShadow(
                    color: AppConstants.goldColor.withValues(alpha: 0.18),
                    blurRadius: 22,
                  ),
                ],
              ),
              child: const Icon(Icons.lock_rounded,
                  color: AppConstants.goldColor, size: 30),
            ),
            const SizedBox(height: 16),
            Text(
              'Creating rooms is a Gold feature',
              textAlign: TextAlign.center,
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.goldColor),
            ),
            const SizedBox(height: 10),
            Text(
              'Chat room creation is reserved for admins, moderators and '
              'Shabdika Gold members. You can still join any room and chat '
              'freely.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 13.5, color: col.subtext, height: 1.5),
            ),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Not now', style: GoogleFonts.dmSans(color: col.muted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.goldColor,
              foregroundColor: Colors.black,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            onPressed: () {
              Navigator.pop(ctx);
              GoldScreen.show(context);
            },
            child: Text('Get Gold',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openCreate,
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        // rev 25 — a lock instead of the plus for users who cannot create
        // (admins / moderators / Gold members keep the add icon).
        icon: Icon(
          _canCreateRoom == false
              ? Icons.lock_rounded
              : Icons.add_comment_rounded,
          size: 20,
        ),
        label: Text('New Room',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
      ),
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverAppBar(
            floating: true,
            pinned: true,
            backgroundColor: col.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            leading: IconButton(
              icon: Icon(Icons.arrow_back_rounded, color: col.text),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              'Chat Rooms',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 22, fontWeight: FontWeight.bold, color: col.text),
            ),
            actions: [
              Stack(
                children: [
                  IconButton(
                    icon: Icon(Icons.chat_bubble_outline_rounded,
                        color: col.text),
                    tooltip: 'Messages',
                    onPressed: () async {
                      await Navigator.push(context,
                          MaterialPageRoute(builder: (_) => const DmListScreen()));
                      _loadDmBadge();
                    },
                  ),
                  if (_dmRequests > 0)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        constraints:
                            const BoxConstraints(minWidth: 18, minHeight: 18),
                        decoration: const BoxDecoration(
                          color: Colors.redAccent,
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: Text(
                            _dmRequests > 9 ? '9+' : '$_dmRequests',
                            style: GoogleFonts.dmSans(
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                                color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              // Shabdika 3.0 — Customer Support entry (requirement #9).
              IconButton(
                icon: Icon(Icons.support_agent_rounded, color: col.text),
                tooltip: 'Support',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SupportScreen()),
                  );
                },
              ),
              const SizedBox(width: 4),
            ],
            bottom: TabBar(
              controller: _tabs,
              indicatorColor: AppConstants.goldColor,
              labelColor: col.text,
              unselectedLabelColor: col.subtext,
              labelStyle: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold, fontSize: 14),
              unselectedLabelStyle: GoogleFonts.dmSans(fontSize: 14),
              tabs: const [
                Tab(text: 'Discover'),
                Tab(text: 'My Rooms'),
              ],
            ),
          ),
        ],
        body: TabBarView(
          controller: _tabs,
          children: [
            _buildDiscover(col),
            _buildMyRooms(col),
          ],
        ),
      ),
    );
  }

  Widget _buildDiscover(AppColors col) {
    return RefreshIndicator(
      color: AppConstants.inkColor,
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: TextField(
                onChanged: _onSearchChanged,
                style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
                decoration: InputDecoration(
                  hintText: 'Search rooms…',
                  hintStyle: GoogleFonts.dmSans(
                      fontSize: 13.5, color: col.subtext),
                  prefixIcon: Icon(Icons.search_rounded,
                      color: col.subtext, size: 20),
                  filled: true,
                  fillColor: col.inputFill,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: col.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide:
                        BorderSide(color: AppConstants.inkColor),
                  ),
                ),
              ),
            ),
          ),
          if (_loading)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (_, __) => _roomCardSkeleton(col),
                  childCount: 4,
                ),
              ),
            )
          else if (_discover.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _emptyState(
                col,
                icon: Icons.forum_outlined,
                title: _query.isEmpty ? 'No rooms yet' : 'No rooms found',
                subtitle: _query.isEmpty
                    ? 'Be the first to create a space for writers!'
                    : 'Try a different search.',
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _roomCard(col, _discover[i]),
                  ),
                  childCount: _discover.length,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMyRooms(AppColors col) {
    if (_loadingMine && _myRooms.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 100),
        children: List.generate(3, (_) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _roomCardSkeleton(col),
        )),
      );
    }
    if (_myRooms.isEmpty) {
      return RefreshIndicator(
        color: AppConstants.inkColor,
        onRefresh: _loadMyRooms,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: _emptyState(
                col,
                icon: Icons.group_outlined,
                title: "You haven't joined any rooms",
                subtitle:
                    'Discover public rooms or create your own literary adda.',
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      color: AppConstants.inkColor,
      onRefresh: _loadMyRooms,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 100),
        itemCount: _myRooms.length,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _roomCard(col, _myRooms[i], mine: true),
        ),
      ),
    );
  }

  Widget _roomCard(AppColors col, ChatRoom room, {bool mine = false}) {
    // Shabdika 2.0 — Discover cards show the joined state too, so the
    // "Join" button never appears for a room the user already joined.
    final isMember = mine || _joinedIds.contains(room.id);
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border.withValues(alpha: 0.6)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openRoom(room),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Center(
                    child: Text(
                      room.name.isNotEmpty ? room.name[0].toUpperCase() : '#',
                      style: GoogleFonts.playfairDisplay(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: AppConstants.goldColor),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(room.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: col.text)),
                      if (room.description.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(room.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 12.5, color: col.subtext,
                                height: 1.3)),
                      ],
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Icon(Icons.people_alt_rounded,
                              size: 13, color: col.subtext),
                          const SizedBox(width: 4),
                          Text('${room.memberCount} members',
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5, color: col.subtext)),
                          const SizedBox(width: 10),
                          Icon(Icons.mic_none_rounded,
                              size: 13, color: col.subtext),
                          const SizedBox(width: 3),
                          Text('Words & voice',
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5, color: col.subtext)),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: isMember
                        ? AppConstants.goldColor.withValues(alpha: 0.15)
                        : AppConstants.inkColor,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isMember) ...[
                        const Icon(Icons.check_rounded,
                            size: 13,
                            color: AppConstants.goldColor),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        isMember ? 'Joined' : 'Join',
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: isMember
                                ? AppConstants.goldColor
                                : Colors.white),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _roomCardSkeleton(AppColors col) {
    return Container(
      height: 96,
      decoration: BoxDecoration(
        color: col.shimmer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
      ),
    );
  }

  Widget _emptyState(AppColors col,
      {required IconData icon, required String title, required String subtitle}) {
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
            Text(subtitle,
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 13.5, color: col.subtext, height: 1.4)),
          ],
        ),
      ),
    );
  }
}
