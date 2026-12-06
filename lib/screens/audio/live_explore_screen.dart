// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import '../../models/live_room_model.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';

import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import 'live_room_screen.dart';
import 'live_room_entry_screen.dart';

class LiveExploreScreen extends StatefulWidget {
  final bool myRoomsOnly;
  final bool allRooms;
  const LiveExploreScreen({super.key, this.myRoomsOnly = false, this.allRooms = false});

  @override
  State<LiveExploreScreen> createState() => _LiveExploreScreenState();
}

class _LiveExploreScreenState extends State<LiveExploreScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;

  Stream<List<LiveRoomModel>> get _stream {
    if (widget.myRoomsOnly) return _supabaseService.getMyLiveRoomsStream();
    if (widget.allRooms) return _supabaseService.getAllRoomsStream();
    return _supabaseService.getAllLiveRoomsStream();
  }


  @override
  Widget build(BuildContext context) {
    final title = widget.myRoomsOnly ? "My Rooms" : widget.allRooms ? "All Rooms" : "Live Now";
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(title, style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: col.text)),
        actions: [
          if (widget.myRoomsOnly)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TextButton.icon(
                onPressed: _startRoom,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text("Start", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                style: TextButton.styleFrom(foregroundColor: col.ink),
              ),
            ),
        ],
      ),
      floatingActionButton: widget.myRoomsOnly
          ? null
          : FloatingActionButton.extended(
              onPressed: _startRoom,
              backgroundColor: AppConstants.inkColor,
              icon: const Icon(Icons.add_rounded, color: Colors.white),
              label: Text("Start Room", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white)),
            ),
      body: StreamBuilder<List<LiveRoomModel>>(
        stream: _stream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(color: AppConstants.inkColor));
          }

          final rooms = snapshot.data ?? [];
          if (rooms.isEmpty) return _buildEmptyState();

          // Shabdika 3.0 — All Rooms groups into three clearly separated
          // sections: rooms live right now, rooms scheduled for a future
          // date/time, and everything else (ended / older rooms). The
          // "Live Now" tab keeps its single live-only grid.
          final live = rooms.where((r) => r.isLive).toList();
          final scheduled = rooms
              .where((r) => !r.isLive && r.scheduledAt != null)
              .toList()
            ..sort((a, b) => a.scheduledAt!.compareTo(b.scheduledAt!));
          final recent =
              rooms.where((r) => !r.isLive && r.scheduledAt == null).toList();

          final String? currentUid = AuthService.instance.currentUid;
          return CustomScrollView(
            slivers: [
              if (live.isNotEmpty) ...[
                _sectionHeader(
                  icon: Icons.circle,
                  iconColor: Colors.red,
                  title: widget.myRoomsOnly ? "Live Now" : "Live Now",
                  subtitle: "${live.length} live",
                ),
                _roomGrid(live),
              ],
              if (scheduled.isNotEmpty) ...[
                _sectionHeader(
                  icon: Icons.event_available_rounded,
                  iconColor: AppConstants.goldColor,
                  title: "Scheduled",
                  subtitle: "${scheduled.length} upcoming",
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  sliver: SliverList.separated(
                    itemCount: scheduled.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (context, index) =>
                        _buildScheduledCard(scheduled[index], currentUid),
                  ),
                ),
              ],
              if (recent.isNotEmpty) ...[
                _sectionHeader(
                  icon: Icons.history_rounded,
                  iconColor: col.ink,
                  title: "Recent",
                  subtitle: null,
                ),
                _roomGrid(recent),
              ],
              const SliverPadding(padding: EdgeInsets.only(bottom: 100)),
            ],
          );
        },
      ),
    );
  }

  Widget _roomGrid(List<LiveRoomModel> rooms) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 14,
          crossAxisSpacing: 14,
          childAspectRatio: 0.72,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) => _buildRoomCard(rooms[index]),
          childCount: rooms.length,
        ),
      ),
    );
  }

  Widget _sectionHeader({
    required IconData icon,
    required Color iconColor,
    required String title,
    String? subtitle,
  }) {
    final col = AppColors.of(context);
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
        child: Row(
          children: [
            Icon(icon, size: title == "Live Now" ? 10 : 16, color: iconColor),
            const SizedBox(width: 7),
            Text(title,
                style: GoogleFonts.playfairDisplay(
                    fontSize: 16.5, fontWeight: FontWeight.bold, color: col.text)),
            const Spacer(),
            if (subtitle != null)
              Text(subtitle,
                  style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
          ],
        ),
      ),
    );
  }

  void _startRoom() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const LiveRoomEntryScreen()),
    );
  }

  Widget _buildRoomCard(LiveRoomModel room) {
    final isLive = room.isLive;
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: () => _joinRoom(room),
      child: Container(
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: isLive ? col.ink.withValues(alpha: 0.2) : col.border),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 4)),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Base gradient
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: isLive
                            ? [const Color(0xFF4A145C), const Color(0xFF6A0DAD)]
                            : [Colors.grey.shade400, Colors.grey.shade500],
                      ),
                    ),
                  ),
                  // Cover image (roomImageUrl first, fallback to hostImage)
                  if ((room.roomImageUrl ?? '').isNotEmpty)
                    Image(image: ImageUtil.getImageProvider(room.roomImageUrl!), fit: BoxFit.cover)
                  else if ((room.hostImage ?? '').isNotEmpty)
                    Image(image: ImageUtil.getImageProvider(room.hostImage!), fit: BoxFit.cover)
                  else
                    Center(child: Icon(Icons.podcasts_rounded, color: Colors.white.withOpacity(0.25), size: 44)),
                  // Gradient overlay
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black.withOpacity(0.5)],
                      ),
                    ),
                  ),
                  if (isLive)
                    Positioned(
                      top: 8, left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(7)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.circle, color: Colors.white, size: 6),
                            const SizedBox(width: 4),
                            Text("LIVE", style: GoogleFonts.dmSans(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.white)),
                          ],
                        ),
                      ),
                    ),
                  // Listener count, top-right.
                  Positioned(
                    top: 8, right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.45),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.people_outline, size: 11, color: Colors.white.withOpacity(0.9)),
                          const SizedBox(width: 4),
                          Text("${room.participants.length}",
                              style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(room.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.playfairDisplay(fontSize: 14.5, fontWeight: FontWeight.bold, color: col.text)),
                  const SizedBox(height: 6),
                  FutureBuilder(
                    future: SupabaseService.instance.getUserProfile(room.hostUid),
                    builder: (context, snap) {
                      final host = snap.data;
                      final hostName = host?.name ?? room.hostName;
                      final hostImage = host?.profileImageUrl ?? room.hostImage ?? '';
                      return Row(
                        children: [
                          CircleAvatar(
                            radius: 11,
                            backgroundImage: ImageUtil.getImageProvider(hostImage),
                            backgroundColor: AppConstants.goldColor.withOpacity(0.1),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text("Hosted by $hostName",
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 9),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isLive ? AppConstants.inkColor : Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(isLive ? "JOIN" : "VIEW",
                        style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold,
                            color: isLive ? Colors.white : Colors.grey.shade600)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Distinct, attractive card for a scheduled room: full-width, gold
  /// accents, shows the exact date + time and a live countdown, clearly
  /// different from the dark LIVE grid cards above it.
  Widget _buildScheduledCard(LiveRoomModel room, String? currentUid) {
    final col = AppColors.of(context);
    final bool isHostCard = currentUid != null && room.hostUid == currentUid;
    final at = room.scheduledAt!;
    final bool due = !at.isAfter(DateTime.now());

    return GestureDetector(
      onTap: () => _showScheduledSheet(room, isHostCard),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppConstants.goldColor.withOpacity(due ? 0.65 : 0.3), width: 1),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 4)),
          ],
        ),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            // Cover thumbnail with calendar badge.
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    width: 78,
                    height: 78,
                    color: AppConstants.goldColor.withOpacity(0.12),
                    child: (room.roomImageUrl ?? '').isNotEmpty
                        ? Image(
                            image: ImageUtil.getImageProvider(room.roomImageUrl!),
                            fit: BoxFit.cover,
                          )
                        : (room.hostImage ?? '').isNotEmpty
                            ? Image(
                                image: ImageUtil.getImageProvider(room.hostImage!),
                                fit: BoxFit.cover,
                              )
                            : Icon(Icons.event_note_rounded,
                                color: AppConstants.goldColor.withOpacity(0.5), size: 30),
                  ),
                ),
                Positioned(
                  bottom: 4, right: 4,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: AppConstants.goldColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: col.card, width: 2),
                    ),
                    child: const Icon(Icons.calendar_today_rounded,
                        size: 10, color: Colors.white),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppConstants.goldColor.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text("SCHEDULED",
                            style: GoogleFonts.dmSans(
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.6,
                                color: AppConstants.goldColor)),
                      ),
                      if (room.entryFeeCoins > 0) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.monetization_on_rounded,
                            size: 13, color: AppConstants.goldColor),
                        const SizedBox(width: 2),
                        Text("${room.entryFeeCoins}",
                            style: GoogleFonts.dmSans(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: AppConstants.goldColor)),
                      ],
                      const Spacer(),
                      Flexible(
                        child: _ScheduledCountdownChip(scheduledAt: at),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(room.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.playfairDisplay(
                          fontSize: 15, fontWeight: FontWeight.bold, color: col.text)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.calendar_today_rounded,
                          size: 11, color: col.muted),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(DateFormat('EEE, d MMM').format(at),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 11.5, color: col.muted)),
                      ),
                      const SizedBox(width: 10),
                      Icon(Icons.schedule_rounded,
                          size: 12, color: col.muted),
                      const SizedBox(width: 4),
                      Text(DateFormat('h:mm a').format(at),
                          style: GoogleFonts.dmSans(
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                              color: col.text)),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 10,
                        backgroundImage:
                            ImageUtil.getImageProvider(room.hostImage ?? ''),
                        backgroundColor: AppConstants.goldColor.withOpacity(0.1),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text("Hosted by ${room.hostName}",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 11, color: col.muted)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
              ],
            ),
            const SizedBox(height: 10),
            // Action button on its own full-width row — it can never sit on
            // top of the schedule info. (The old right-hand column squeezed
            // the date/time row behind START NOW on small screens.)
            SizedBox(
              width: double.infinity,
              height: 36,
              child: isHostCard
                  ? ElevatedButton(
                      onPressed: () => _joinRoom(room),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppConstants.goldColor,
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: Text(due ? "START — GO LIVE NOW" : "START NOW",
                          style: GoogleFonts.dmSans(
                              fontSize: 11, fontWeight: FontWeight.bold)),
                    )
                  : OutlinedButton(
                      onPressed: null,
                      style: OutlinedButton.styleFrom(
                        disabledForegroundColor: col.muted,
                        side: BorderSide(color: col.border),
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: Text("UPCOMING — TAP FOR DETAILS",
                          style: GoogleFonts.dmSans(
                              fontSize: 10.5, fontWeight: FontWeight.bold)),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// Details + actions for a scheduled room. Hosts can go live from here
  /// (the room screen revives it through the normal flow); listeners see
  /// when the room opens and are told to come back at that time.
  void _showScheduledSheet(LiveRoomModel room, bool isHost) {
    final col = AppColors.of(context);
    final at = room.scheduledAt!;
    showModalBottomSheet(
      context: context,
      backgroundColor: col.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                      color: col.border,
                      borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.event_available_rounded,
                          size: 13, color: AppConstants.goldColor),
                      const SizedBox(width: 5),
                      Text("SCHEDULED",
                          style: GoogleFonts.dmSans(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.6,
                              color: AppConstants.goldColor)),
                    ],
                  ),
                ),
                if (room.entryFeeCoins > 0) ...[
                  const Spacer(),
                  Icon(Icons.monetization_on_rounded,
                      size: 14, color: AppConstants.goldColor),
                  const SizedBox(width: 3),
                  Text("${room.entryFeeCoins} coins to join",
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          color: AppConstants.goldColor)),
                ],
              ],
            ),
            const SizedBox(height: 14),
            Text(room.title,
                style: GoogleFonts.playfairDisplay(
                    fontSize: 22, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withOpacity(0.07),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: AppConstants.goldColor.withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.calendar_today_rounded,
                      color: AppConstants.goldColor, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            DateFormat('EEEE, d MMMM yyyy').format(at),
                            style: GoogleFonts.dmSans(
                                fontSize: 14.5,
                                fontWeight: FontWeight.bold,
                                color: col.text)),
                        const SizedBox(height: 2),
                        Text("Goes live at ${DateFormat('h:mm a').format(at)}",
                            style: GoogleFonts.dmSans(
                                fontSize: 12, color: col.muted)),
                      ],
                    ),
                  ),
                  _ScheduledCountdownChip(scheduledAt: at),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundImage:
                      ImageUtil.getImageProvider(room.hostImage ?? ''),
                  backgroundColor: AppConstants.goldColor.withOpacity(0.1),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text("Hosted by ${room.hostName}",
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5, color: col.muted)),
                ),
              ],
            ),
            const SizedBox(height: 22),
            if (isHost) ...[
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _joinRoom(room);
                  },
                  icon: const Icon(Icons.podcasts_rounded,
                      color: Colors.white, size: 20),
                  label: Text("START NOW — GO LIVE",
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, letterSpacing: 0.8)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                "Going live opens the room for everyone. Listeners see it as "
                "Upcoming until then — even across app restarts.",
                style: GoogleFonts.dmSans(
                    fontSize: 11, color: col.muted, height: 1.5),
              ),
            ] else
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.notifications_rounded, size: 18),
                  label: Text("GOT IT — SEE YOU THERE",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: col.ink,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _joinRoom(LiveRoomModel room) async {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return;
    final user = await _supabaseService.getUserProfile(uid);
    if (user == null || !mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => LiveRoomScreen(
          roomId: room.id,
          isHost: room.hostUid == user.uid,
          userName: user.name,
          userId: user.uid,
          roomTitle: room.title,
        ),
      ),
    );
  }


  Widget _buildEmptyState() {
    final col = AppColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 80, height: 80,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: col.ink.withValues(alpha: 0.06),
              ),
              child: Icon(Icons.mic_off_rounded, size: 36, color: col.ink),
            ),
            const SizedBox(height: 20),
            Text("No Rooms Yet", style: GoogleFonts.playfairDisplay(fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 8),
            Text(
              widget.myRoomsOnly
                  ? "You haven't hosted any rooms yet.\nTap + to start your first room."
                  : "No live rooms right now.\nBe the first to start one!",
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(color: col.muted, height: 1.6),
            ),
            const SizedBox(height: 28),
            ElevatedButton.icon(
              onPressed: _startRoom,
              icon: const Icon(Icons.add_rounded, color: Colors.white),
              label: Text("Start a Room", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white)),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.inkColor,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Auto-refreshing countdown pill shown on scheduled room cards and in the
/// scheduled-room sheet. Refreshes every 30 s and reads the persisted
/// scheduled time, so the label is always accurate across refreshes.
class _ScheduledCountdownChip extends StatefulWidget {
  final DateTime scheduledAt;
  const _ScheduledCountdownChip({required this.scheduledAt});

  @override
  State<_ScheduledCountdownChip> createState() =>
      _ScheduledCountdownChipState();
}

class _ScheduledCountdownChipState extends State<_ScheduledCountdownChip> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String get _label {
    final diff = widget.scheduledAt.difference(DateTime.now());
    if (diff.isNegative) return "Awaiting host";
    if (diff.inDays > 0) return "in ${diff.inDays}d ${diff.inHours % 24}h";
    if (diff.inHours > 0) return "in ${diff.inHours}h ${diff.inMinutes % 60}m";
    if (diff.inMinutes > 0) return "in ${diff.inMinutes}m";
    return "Starting now";
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppConstants.goldColor.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        _label,
        style: GoogleFonts.dmSans(
            fontSize: 10, fontWeight: FontWeight.bold,
            color: AppConstants.goldColor),
      ),
    );
  }
}
