// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/chat_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import 'room_chat_screen.dart';

/// SHABDIKA 2.0 — Create a public chat room (text + emoji only).
class CreateRoomScreen extends StatefulWidget {
  const CreateRoomScreen({super.key});

  @override
  State<CreateRoomScreen> createState() => _CreateRoomScreenState();
}

class _CreateRoomScreenState extends State<CreateRoomScreen> {
  final ChatService _chat = ChatService.instance;
  final TextEditingController _name = TextEditingController();
  final TextEditingController _description = TextEditingController();
  bool _creating = false;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_creating) return;
    final name = _name.text.trim();
    if (name.length < 2 || name.length > 60) {
      _toast('Room name must be 2-60 characters', error: true);
      return;
    }
    setState(() => _creating = true);
    try {
      final roomId = await _chat.createRoom(
        name: name,
        description: _description.text.trim(),
      );
      if (!mounted) return;
      // Re-fetch the room card for the chat screen (carries creator info).
      final rooms = await _chat.getRooms(query: name, limit: 10);
      final room = rooms.where((r) => r.id == roomId).firstOrNull;
      if (!mounted) return;
      if (room != null) {
        await Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => RoomChatScreen(room: room)),
        );
      } else {
        Navigator.pop(context, true);
      }
    } on ChatException catch (e) {
      _toast(e.message, error: true);
      if (mounted) setState(() => _creating = false);
    } catch (e) {
      _toast('Could not create the room. Please try again.', error: true);
      if (mounted) setState(() => _creating = false);
    }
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
        title: Text('Create Room',
            style: GoogleFonts.playfairDisplay(
                fontSize: 21, fontWeight: FontWeight.bold, color: col.text)),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: AppConstants.goldColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline_rounded,
                      size: 20, color: AppConstants.goldColor),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Public rooms are text + emoji only — no images, voice or files. As the owner you can appoint admins and ban members.',
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5, color: col.text, height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            Text('Room name *',
                style: GoogleFonts.dmSans(
                    fontSize: 13, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 8),
            TextField(
              controller: _name,
              maxLength: 60,
              textCapitalization: TextCapitalization.words,
              style: GoogleFonts.dmSans(fontSize: 15, color: col.text),
              decoration: _input(col, 'e.g. Shayari Mehfil, Sunday Stories'),
            ),
            const SizedBox(height: 14),
            Text('Description',
                style: GoogleFonts.dmSans(
                    fontSize: 13, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 8),
            TextField(
              controller: _description,
              maxLength: 300,
              maxLines: 3,
              style: GoogleFonts.dmSans(fontSize: 14.5, color: col.text),
              decoration: _input(col, 'What will this room be about? (optional)'),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: _creating ? null : _create,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  disabledBackgroundColor:
                      AppConstants.inkColor.withValues(alpha: 0.5),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                child: _creating
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text('Create room',
                        style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold, fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  InputDecoration _input(AppColors col, String hint) {
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.dmSans(fontSize: 13.5, color: col.subtext),
      counterText: '',
      filled: true,
      fillColor: col.inputFill,
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: col.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: AppConstants.inkColor),
      ),
    );
  }
}
