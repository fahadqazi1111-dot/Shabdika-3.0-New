// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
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

          // Shabdika 3.0 — consistent two-column room grid (2 cards per row)
          // for Live Now, All Rooms and My Rooms alike.
          return GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio: 0.72,
            ),
            itemCount: rooms.length,
            itemBuilder: (context, index) => _buildRoomCard(rooms[index]),
          );
        },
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
