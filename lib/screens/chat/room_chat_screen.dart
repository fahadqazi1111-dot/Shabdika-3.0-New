// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart'; // Shabdika 2.0: room voice messages
import '../../utils/mic_permission.dart'; // Shabdika 2.0: iOS-safe mic gate
import '../../services/chat_service.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/chat_bubble.dart';
import '../../widgets/report_sheet.dart';
import '../../widgets/restriction_popup.dart'; // Shabdika 3.0: restriction popup
import '../../widgets/user_avatar.dart';
import '../../widgets/voice_message_bubble.dart';
import '../gifting/gold_screen.dart'; // Shabdika 3.0: Gold upsell (cross-contract Agent A)

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Room chat (Phase 2).
///   • History via cursor pagination + realtime INSERT feed
///   • Voice notes (Shabdika 2.0): hold the room to a 120 s cap, sent via
///     send_room_voice RPC, played through the shared VoiceMessageBubble
///   • Owner: appoint/remove admins, delete room, ban anyone
///   • Admins: ban members
///   • Long-press: delete own message / moderate (owner+admin)
/// ─────────────────────────────────────────────────────────────────────────

class RoomChatScreen extends StatefulWidget {
  final ChatRoom room;
  const RoomChatScreen({super.key, required this.room});

  @override
  State<RoomChatScreen> createState() => _RoomChatScreenState();
}

class _RoomChatScreenState extends State<RoomChatScreen> {
  final ChatService _chat = ChatService.instance;
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  List<ChatRoomMessage> _messages = []; // oldest → newest
  final Set<String> _ids = {};
  bool _loading = true;
  bool _loadingOlder = false;
  bool _hasMore = true;

  late ChatRoom _room;
  String? _myRole; // owner | admin | member | null
  bool _banned = false;
  bool _sending = false;
  StreamSubscription<ChatRoomMessage>? _sub;

  // ── Shabdika 2.0 — room voice messages ────────────────────────────
  AudioRecorder? _recorder;
  bool _recording = false;
  int _recSeconds = 0;
  Timer? _recTimer;
  bool _sendingVoice = false;

  bool get _canModerate => _myRole == 'owner' || _myRole == 'admin';
  bool get _canChat => _myRole != null && !_banned;

  @override
  void initState() {
    super.initState();
    _room = widget.room;
    _scroll.addListener(_onScroll);
    _bootstrap();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scroll.dispose();
    _input.dispose();
    _inputFocus.dispose();
    // Shabdika 2.0: voice recording cleanup (fire-and-forget, sync dispose).
    _recTimer?.cancel();
    final rec = _recorder;
    _recorder = null;
    if (rec != null) {
      rec.cancel().whenComplete(() => rec.dispose());
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    // My membership state (owner is derived from room.created_by).
    final uid = _chat.currentUid;
    if (uid != null) {
      if (_room.createdBy == uid) {
        _myRole = 'owner';
      } else {
        final members = await _chat.getRoomMembers(_room.id, limit: 200);
        final me = members.where((m) => m.userUid == uid).firstOrNull;
        if (me != null) {
          _myRole = me.isBanned ? 'member' : me.role;
          _banned = me.isBanned;
        }
      }
    }

    final newest = await _chat.getRoomMessages(_room.id, limit: 50);
    if (!mounted) return;
    setState(() {
      _messages = newest.reversed.toList();
      _ids.addAll(_messages.map((m) => m.id));
      _loading = false;
      _hasMore = newest.length >= 50;
    });
    _jumpToBottom();

    _sub = _chat.watchRoomMessages(_room.id).listen(_onIncoming);
  }

  void _onIncoming(ChatRoomMessage msg) {
    if (!mounted || _ids.contains(msg.id)) return;
    setState(() {
      _messages.add(msg);
      _ids.add(msg.id);
    });
    _scrollToBottom(animated: true);
  }

  void _onScroll() {
    // Near the top of a non-reversed list → fetch the next older page
    // (guard-debounced by _loadingOlder / _hasMore).
    if (_scroll.hasClients && _scroll.position.pixels <= 400) {
      _loadOlder();
    }
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    final before = _messages.first.createdAt;
    final older = await _chat.getRoomMessages(_room.id,
        limit: 50, before: before.subtract(const Duration(milliseconds: 1)));
    if (!mounted) return;
    setState(() {
      final fresh = older.reversed
          .where((m) => !_ids.contains(m.id))
          .toList();
      _ids.addAll(fresh.map((m) => m.id));
      _messages.insertAll(0, fresh);
      _hasMore = older.length >= 50;
      _loadingOlder = false;
    });
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _scrollToBottom({bool animated = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent;
      if (animated) {
        _scroll.animateTo(target,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut);
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  String get _recLabel {
    final m = (_recSeconds ~/ 60).toString();
    final s = (_recSeconds % 60).toString().padLeft(2, '0');
    return 'Recording $m:$s — send button se bhejein';
  }

  // ── Shabdika 2.0: room voice messages ──────────────────────────────────
  Future<void> _startRecording() async {
    if (_recording || _sendingVoice || !_canChat) return;
    // Shabdika 2.0: iOS-safe mic gate (see utils/mic_permission.dart).
    final micOk = await ensureMicPermission(context: context, feature: 'voice messages');
    if (!micOk) return;
    try {
      final rec = AudioRecorder();
      if (!await rec.hasPermission()) {
        if (mounted) _toast('Microphone permission required', error: true);
        return;
      }
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/room_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await rec.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc, // m4a — small and plays everywhere
          bitRate: 64000,
          sampleRate: 44100,
          numChannels: 1,
        ),
        path: path,
      );
      _recorder = rec;
      if (mounted) {
        setState(() {
          _recording = true;
          _recSeconds = 0;
        });
      }
      _recTimer?.cancel();
      _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (_recSeconds >= 120) {
          _sendVoice(); // hard cap 120 s — auto-send
        } else {
          setState(() => _recSeconds += 1);
        }
      });
    } catch (e) {
      debugPrint('startRecording: $e');
      if (mounted) _toast('Couldn\'t start recording', error: true);
    }
  }

  Future<void> _cancelRecording() async {
    _recTimer?.cancel();
    _recTimer = null;
    final rec = _recorder;
    _recorder = null;
    if (mounted) setState(() => _recording = false);
    try {
      await rec?.cancel(); // stop + discard the temp file
      await rec?.dispose();
    } catch (e) {
      debugPrint('cancelRecording: $e');
    }
  }

  Future<void> _sendVoice() async {
    if (!_recording || _sendingVoice) return;
    _recTimer?.cancel();
    _recTimer = null;
    final rec = _recorder;
    _recorder = null;
    final int secs = _recSeconds;
    if (mounted) {
      setState(() {
        _recording = false;
        _sendingVoice = true;
      });
    }
    String? path;
    try {
      path = await rec?.stop();
      try {
        await rec?.dispose();
      } catch (_) {}
      if (path == null || secs < 1) {
        if (mounted) _toast('Recording bahut chhoti thi', error: true);
        return;
      }
      final uid = _chat.currentUid;
      if (uid == null) return;
      final url = await SupabaseService.instance.uploadMedia(
        file: File(path),
        path: 'voice_notes/$uid',
        bucket: 'post_media',
      );
      final id = await _chat.sendRoomVoice(_room.id, url, secs);
      if (!mounted) return;
      if (!_ids.contains(id)) {
        setState(() {
          _messages.add(ChatRoomMessage(
            id: id,
            roomId: _room.id,
            senderUid: uid,
            content: '🎙️ Voice message',
            createdAt: DateTime.now().toUtc(),
            isDeleted: false,
            senderName: 'You',
            messageType: 'voice',
            mediaUrl: url,
            mediaDurationSeconds: secs,
          ));
          _ids.add(id);
        });
        _scrollToBottom();
      }
    } on ChatException catch (e) {
      // Shabdika 3.0 — account-restriction errors open the premium popup.
      if (mounted && RestrictionPopup.maybeShowFromError(context, e)) return;
      if (mounted) {
        _toast(e.message, error: true);
        if (e.message.toLowerCase().contains('banned')) {
          setState(() => _banned = true);
        }
      }
    } catch (e) {
      debugPrint('sendVoice: $e');
      if (mounted) _toast('Couldn\'t send the voice message', error: true);
    } finally {
      try {
        if (path != null) File(path).deleteSync();
      } catch (_) {}
      if (mounted) setState(() => _sendingVoice = false);
    }
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.dmSans()),
        backgroundColor:
            error ? Colors.redAccent : AppConstants.inkColor,
      ),
    );
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending || !_canChat) return;
    setState(() => _sending = true);
    try {
      final id = await _chat.sendRoomMessage(_room.id, text);
      _input.clear();
      if (!mounted) return;
      // Optimistic echo — realtime INSERT is deduped by id.
      if (!_ids.contains(id)) {
        setState(() {
          _messages.add(ChatRoomMessage(
            id: id,
            roomId: _room.id,
            senderUid: _chat.currentUid ?? '',
            content: text,
            createdAt: DateTime.now().toUtc(),
            isDeleted: false,
            senderName: 'You',
          ));
          _ids.add(id);
        });
        _scrollToBottom();
      }
    } on ChatException catch (e) {
      if (mounted) {
        // Shabdika 3.0 — account-restriction errors open the premium popup.
        if (RestrictionPopup.maybeShowFromError(context, e)) {
          _input.text = text; // keep draft
          return;
        }
        _input.text = text; // keep draft
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
        if (e.message.toLowerCase().contains('banned')) {
          setState(() => _banned = true);
        }
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _deleteMessage(ChatRoomMessage msg) async {
    final mine = msg.senderUid == _chat.currentUid;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.of(ctx).surface,
        title: Text('Delete message?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: AppColors.of(ctx).text)),
        content: Text(
          mine
              ? 'This message will be removed for everyone.'
              : 'Delete this member\'s message as a moderator?',
          style: GoogleFonts.dmSans(
              fontSize: 13.5, color: AppColors.of(ctx).subtext),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: GoogleFonts.dmSans()),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete',
                style: GoogleFonts.dmSans(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _chat.deleteRoomMessage(msg.id);
      if (!mounted) return;
      setState(() {
        _messages = _messages
            .map((m) => m.id == msg.id
                ? ChatRoomMessage(
                    id: m.id,
                    roomId: m.roomId,
                    senderUid: m.senderUid,
                    content: m.content,
                    createdAt: m.createdAt,
                    isDeleted: true,
                    senderName: m.senderName,
                    senderUsername: m.senderUsername,
                    senderPhoto: m.senderPhoto,
                  )
                : m)
            .toList();
      });
    } on ChatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  Future<void> _join() async {
    try {
      await _chat.joinRoom(_room.id);
      if (!mounted) return;
      setState(() {
        _myRole = 'member';
        _banned = false;
        _room = ChatRoom(
          id: _room.id,
          name: _room.name,
          description: _room.description,
          createdBy: _room.createdBy,
          memberCount: _room.memberCount + 1,
          isActive: _room.isActive,
          createdAt: _room.createdAt,
          creatorName: _room.creatorName,
          creatorUsername: _room.creatorUsername,
          creatorPhoto: _room.creatorPhoto,
        );
      });
    } on ChatException catch (e) {
      // Shabdika 3.0 — Gold gate (requirement 2E): joining a room without
      // Gold raises `GOLD_REQUIRED::…` server-side → upgrade dialog.
      if (mounted && e.message.contains('GOLD_REQUIRED')) {
        _showGoldRequiredDialog();
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  /// Shabdika 3.0 — requirement 2E: Gold-required upgrade dialog.
  /// Gold styling, lock icon, “Get Gold” → GoldScreen.
  void _showGoldRequiredDialog() {
    final col = AppColors.of(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: col.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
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
              'Shabdika Gold required',
              textAlign: TextAlign.center,
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.goldColor),
            ),
            const SizedBox(height: 10),
            Text(
              'Upgrade to Shabdika Gold to create and join exclusive chat rooms.',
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

  // ── Members & moderation ────────────────────────────────────────────────

  void _openMembers() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MembersSheet(room: _room, myRole: _myRole),
    ).then((changed) {
      if (changed == true && mounted) {
        // refresh my role — it may have changed (promoted / banned / removed)
        _bootstrapRoleOnly();
      }
    });
  }

  Future<void> _bootstrapRoleOnly() async {
    final uid = _chat.currentUid;
    if (uid == null) return;
    if (_room.createdBy == uid) {
      setState(() => _myRole = 'owner');
      return;
    }
    final members = await _chat.getRoomMembers(_room.id, limit: 200);
    final me = members.where((m) => m.userUid == uid).firstOrNull;
    if (!mounted) return;
    setState(() {
      if (me == null) {
        _myRole = null;
        _banned = false;
      } else {
        _myRole = me.role;
        _banned = me.isBanned;
      }
    });
  }

  Future<void> _leaveRoom() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.of(ctx).surface,
        title: Text('Leave room?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: AppColors.of(ctx).text)),
        content: Text('You can re-join anytime while the room is public.',
            style: GoogleFonts.dmSans(
                fontSize: 13.5, color: AppColors.of(ctx).subtext)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel', style: GoogleFonts.dmSans())),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Leave',
                  style:
                      GoogleFonts.dmSans(color: Colors.redAccent))),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _chat.leaveRoom(_room.id);
      if (mounted) Navigator.pop(context, true);
    } on ChatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  Future<void> _deleteRoom() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.of(ctx).surface,
        title: Text('Delete room?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: AppColors.of(ctx).text)),
        content: Text(
            'The room, its members and all messages will be removed permanently.',
            style: GoogleFonts.dmSans(
                fontSize: 13.5, color: AppColors.of(ctx).subtext)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel', style: GoogleFonts.dmSans())),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Delete',
                  style:
                      GoogleFonts.dmSans(color: Colors.redAccent))),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _chat.deleteRoom(_room.id);
      if (mounted) Navigator.pop(context, true);
    } on ChatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    // Requirement: admins can DELETE any public chat room (owner OR admin).
    // Moderators deliberately excluded — spec grants room deletion to admins.
    // The server-side delete_chat_room RPC already allows is_shabdika_admin().
    final profile = AuthService.instance.currentProfile;
    final isAdmin = profile?.role == 'admin';
    final canDeleteRoom = _room.createdBy == _chat.currentUid || isAdmin;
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
          title: InkWell(
            onTap: _openMembers,
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                        colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)]),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Center(
                    child: Text(
                      _room.name.isNotEmpty
                          ? _room.name[0].toUpperCase()
                          : '#',
                      style: GoogleFonts.playfairDisplay(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppConstants.goldColor),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_room.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: col.text)),
                      Text(
                          _banned
                              ? 'You are banned'
                              : '${_room.memberCount} members · words & voice',
                          style: GoogleFonts.dmSans(
                              fontSize: 11.5, color: col.subtext)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            IconButton(
              icon: Icon(Icons.people_alt_rounded, color: col.text),
              tooltip: 'Members',
              onPressed: _openMembers,
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert_rounded, color: col.text),
              color: col.surface,
              onSelected: (v) {
                switch (v) {
                  case 'report':
                    showReportSheet(context,
                        targetType: 'room',
                        targetId: _room.id,
                        targetLabel: 'this room');
                    break;
                  case 'leave':
                    _leaveRoom();
                    break;
                  case 'delete':
                    _deleteRoom();
                    break;
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'report',
                  child: Row(children: [
                    Icon(Icons.flag_rounded,
                        size: 18, color: Colors.redAccent),
                    const SizedBox(width: 10),
                    Text('Report room',
                        style: GoogleFonts.dmSans(fontSize: 14)),
                  ]),
                ),
                if (_myRole != null && _myRole != 'owner')
                  PopupMenuItem(
                    value: 'leave',
                    child: Row(children: [
                      Icon(Icons.logout_rounded,
                          size: 18, color: col.subtext),
                      const SizedBox(width: 10),
                      Text('Leave room',
                          style: GoogleFonts.dmSans(fontSize: 14)),
                    ]),
                  ),
                if (canDeleteRoom)
                  PopupMenuItem(
                    value: 'delete',
                    child: Row(children: [
                      Icon(Icons.delete_forever_rounded,
                          size: 18, color: Colors.redAccent),
                      const SizedBox(width: 10),
                      Text('Delete room',
                          style: GoogleFonts.dmSans(fontSize: 14)),
                    ]),
                  ),
              ],
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(child: _messageList(col)),
            _buildComposer(col),
          ],
        ),
    );
  }

  Widget _messageList(AppColors col) {
    if (_loading) {
      return ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: 5,
        itemBuilder: (context, i) => Align(
          alignment: Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.only(bottom: 10),
            width: 170.0 + (i % 3) * 26,
            height: 42,
            decoration: BoxDecoration(
              color: col.shimmer.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(16),
            ),
          ),
        ),
      );
    }
    if (_messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 44),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.waving_hand_rounded,
                  size: 40, color: AppConstants.goldColor),
              const SizedBox(height: 14),
              Text('Say hello to the room ✨',
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
              const SizedBox(height: 6),
              Text(
                _canChat
                    ? 'Words & voice notes — bas shabd.'
                    : 'Join the room to start writing here.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 13, color: col.subtext, height: 1.4),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      controller: _scroll,
      reverse: false,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      itemCount: _messages.length + (_loadingOlder || _hasMore ? 1 : 0),
      itemBuilder: (context, i) {
        if (i == 0 && (_loadingOlder || _hasMore)) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Center(
              child: _loadingOlder
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : TextButton(
                      onPressed: _loadOlder,
                      child: Text('Load earlier messages',
                          style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              color: AppConstants.inkColor)),
                    ),
            ),
          );
        }
        final index = i - ((_loadingOlder || _hasMore) ? 1 : 0);
        final msg = _messages[index];
        final mine = msg.senderUid == _chat.currentUid;
        final prev =
            index > 0 ? _messages[index - 1] : null;
        final newGroup = prev == null ||
            prev.senderUid != msg.senderUid ||
            msg.createdAt.difference(prev.createdAt).inMinutes.abs() > 5;

        Widget? header;
        if (newGroup && !mine && !msg.isDeleted) {
          header = ChatSenderHeader(
            senderName: msg.senderName,
            senderPhoto: msg.senderPhoto,
          );
        }

        final canDeleteThis =
            mine || (_canModerate && !mine);

        // Shabdika 2.0 — voice notes render as a playable bubble.
        if (msg.isVoice && !msg.isDeleted) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (header != null) header,
              GestureDetector(
                onLongPress:
                    canDeleteThis ? () => _deleteMessage(msg) : null,
                child: VoiceMessageBubble(
                  id: msg.id,
                  mediaUrl: msg.mediaUrl,
                  durationSeconds: msg.mediaDurationSeconds ?? 0,
                  mine: mine,
                  createdAt: msg.createdAt,
                ),
              ),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (header != null) header,
            ChatBubble(
              content: msg.content,
              mine: mine,
              deleted: msg.isDeleted,
              createdAt: msg.createdAt,
              showSender: false,
              onLongPress: (msg.isDeleted || !canDeleteThis)
                  ? null
                  : () => _deleteMessage(msg),
            ),
          ],
        );
      },
    );
  }

  Widget _buildComposer(AppColors col) {
    // Shabdika 2.0 — voice recording bar takes over while recording.
    if (_canChat && (_recording || _sendingVoice)) {
      return Container(
        padding: EdgeInsets.fromLTRB(12, 10, 12,
            10 + MediaQuery.of(context).padding.bottom),
        decoration: BoxDecoration(
          color: col.surface,
          border: Border(top: BorderSide(color: col.border)),
        ),
        child: Row(
          children: [
            GestureDetector(
              onTap: _sendingVoice ? null : _cancelRecording,
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: col.inputFill,
                  shape: BoxShape.circle,
                ),
                child: _sendingVoice
                    ? const Padding(
                        padding: EdgeInsets.all(11),
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: AppConstants.goldColor))
                    : Icon(Icons.close_rounded, color: col.text, size: 20),
              ),
            ),
            const SizedBox(width: 10),
            if (_recording)
              const Icon(Icons.fiber_manual_record,
                  color: Colors.redAccent, size: 15),
            if (_recording) const SizedBox(width: 6),
            Expanded(
              child: Text(
                _sendingVoice ? 'Sending voice message…' : _recLabel,
                style: GoogleFonts.dmSans(fontSize: 13.5, color: col.text),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: _sendingVoice ? null : _sendVoice,
              child: Container(
                width: 42,
                height: 42,
                decoration: const BoxDecoration(
                  color: AppConstants.inkColor,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.send_rounded,
                    color: Colors.white, size: 19),
              ),
            ),
          ],
        ),
      );
    }

    if (!_canChat) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
            20, 14, 20, 14 + MediaQuery.of(context).padding.bottom),
        decoration: BoxDecoration(
          color: col.surface,
          border: Border(top: BorderSide(color: col.border)),
        ),
        child: _banned
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.block_rounded, size: 18, color: Colors.redAccent),
                  const SizedBox(width: 8),
                  Text('You are banned from this room',
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5,
                          color: Colors.redAccent,
                          fontWeight: FontWeight.w600)),
                ],
              )
            : SizedBox(
                height: 44,
                child: ElevatedButton(
                  onPressed: _join,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.inkColor,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text('Join room to chat',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 14.5)),
                ),
              ),
      );
    }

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
              focusNode: _inputFocus,
              maxLines: 4,
              minLines: 1,
              maxLength: 2000,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: GoogleFonts.dmSans(fontSize: 14.5, color: col.text),
              decoration: InputDecoration(
                hintText: 'Write your shabd…',
                hintStyle:
                    GoogleFonts.dmSans(fontSize: 13.5, color: col.subtext),
                counterText: '',
                filled: true,
                fillColor: col.inputFill,
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: col.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: AppConstants.inkColor),
                ),
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 8),
          // Shabdika 2.0 — room voice message mic button
          GestureDetector(
            onTap: _canChat ? _startRecording : null,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: col.inputFill,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.mic_none_rounded,
                  color: AppConstants.inkColor, size: 21),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _sending ? null : _send,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: AppConstants.inkColor,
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

// ═══════════════════════════════════════════════════════════════════════════
// Members sheet with moderation actions
// ═══════════════════════════════════════════════════════════════════════════

class _MembersSheet extends StatefulWidget {
  final ChatRoom room;
  final String? myRole;

  const _MembersSheet({required this.room, this.myRole});

  @override
  State<_MembersSheet> createState() => _MembersSheetState();
}

class _MembersSheetState extends State<_MembersSheet> {
  final ChatService _chat = ChatService.instance;
  List<ChatRoomMember> _members = [];
  bool _loading = true;
  String? _actingOn;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final members = await _chat.getRoomMembers(widget.room.id, limit: 200);
    if (mounted) {
      setState(() {
        _members = members;
        _loading = false;
      });
    }
  }

  bool get iAmOwner => widget.myRole == 'owner';
  bool get iAmModerator => iAmOwner || widget.myRole == 'admin';

  Future<void> _act(String action, ChatRoomMember m) async {
    setState(() => _actingOn = '${action}:${m.userUid}');
    try {
      switch (action) {
        case 'appoint':
          await _chat.appointAdmin(widget.room.id, m.userUid);
          break;
        case 'demote':
          await _chat.removeAdmin(widget.room.id, m.userUid);
          break;
        case 'ban':
          await _chat.banMember(widget.room.id, m.userUid);
          break;
        case 'unban':
          await _chat.unbanMember(widget.room.id, m.userUid);
          break;
      }
      await _load();
      if (mounted) {
        Navigator.pop(context, true); // signal role refresh
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_actionLabel(action, m),
                style: GoogleFonts.dmSans()),
            backgroundColor: AppConstants.inkColor,
          ),
        );
      }
    } on ChatException catch (e) {
      if (mounted) {
        setState(() => _actingOn = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  String _actionLabel(String action, ChatRoomMember m) {
    final name = m.name?.isNotEmpty == true ? m.name! : 'member';
    switch (action) {
      case 'appoint':
        return '$name is now an admin';
      case 'demote':
        return '$name is no longer an admin';
      case 'ban':
        return '$name was banned';
      case 'unban':
        return '$name can join again';
    }
    return 'Done';
  }

  void _memberActions(ChatRoomMember m) {
    final col = AppColors.of(context);
    final isMe = m.userUid == _chat.currentUid;
    if (!iAmModerator || isMe || m.role == 'owner') return;

    showModalBottomSheet(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 12),
            ListTile(
              leading: Icon(Icons.shield_rounded,
                  color: iAmOwner ? AppConstants.goldColor : col.subtext),
              title: Text(m.role == 'admin' ? 'Remove admin' : 'Make admin',
                  style: GoogleFonts.dmSans(
                      fontSize: 14.5,
                      color: iAmOwner ? col.text : col.subtext)),
              enabled: iAmOwner,
              onTap: () {
                Navigator.pop(sheetCtx);
                _act(m.role == 'admin' ? 'demote' : 'appoint', m);
              },
            ),
            ListTile(
              leading: Icon(m.isBanned
                  ? Icons.undo_rounded
                  : Icons.block_rounded,
                  color: Colors.redAccent),
              title: Text(m.isBanned ? 'Unban member' : 'Ban member',
                  style: GoogleFonts.dmSans(
                      fontSize: 14.5, color: col.text)),
              onTap: () {
                Navigator.pop(sheetCtx);
                _act(m.isBanned ? 'unban' : 'ban', m);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72),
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
                  color: col.border,
                  borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
            child: Row(
              children: [
                Text('Members · ${_members.length}',
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const Spacer(),
                if (iAmModerator)
                  Text('tap to manage',
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5, color: col.subtext)),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: _loading
                ? const Center(
                    child: Padding(
                        padding: EdgeInsets.all(28),
                        child: CircularProgressIndicator(strokeWidth: 2)))
                : ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 20),
                    itemCount: _members.length,
                    itemBuilder: (context, i) {
                      final m = _members[i];
                      final isMe = m.userUid == _chat.currentUid;
                      return ListTile(
                        onTap: m.isBanned ? null : () => _memberActions(m),
                        leading: Stack(
                          children: [
                            UserAvatar(
                              name: m.name ?? 'Writer',
                              imageUrl: m.photoUrl,
                              radius: 19,
                            ),
                            if (m.role == 'owner')
                              Positioned(
                                right: -2,
                                bottom: -2,
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: const BoxDecoration(
                                      color: AppConstants.goldColor,
                                      shape: BoxShape.circle),
                                  child: Icon(Icons.workspace_premium_rounded,
                                      size: 10, color: Colors.white),
                                ),
                              )
                            else if (m.role == 'admin')
                              Positioned(
                                right: -2,
                                bottom: -2,
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                      color: AppConstants.inkColor,
                                      shape: BoxShape.circle),
                                  child: const Icon(Icons.shield_rounded,
                                      size: 10, color: Colors.white),
                                ),
                              ),
                          ],
                        ),
                        title: Text(
                          isMe ? 'You' : (m.name ?? 'Writer'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: m.isBanned
                                  ? col.subtext
                                  : col.text,
                              decoration: m.isBanned
                                  ? TextDecoration.lineThrough
                                  : null),
                        ),
                        subtitle: m.username?.isNotEmpty == true
                            ? Text('@${m.username}',
                                style: GoogleFonts.dmSans(
                                    fontSize: 12, color: col.subtext))
                            : null,
                        trailing: _trailingFor(m, col),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget? _trailingFor(ChatRoomMember m, AppColors col) {
    if (_actingOn != null && _actingOn!.endsWith(m.userUid)) {
      return const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (m.isBanned) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.redAccent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text('BANNED',
            style: GoogleFonts.dmSans(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: Colors.redAccent)),
      );
    }
    switch (m.role) {
      case 'owner':
        return Text('Owner',
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppConstants.goldColor));
      case 'admin':
        return Text('Admin',
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppConstants.inkColor));
    }
    return null;
  }
}
