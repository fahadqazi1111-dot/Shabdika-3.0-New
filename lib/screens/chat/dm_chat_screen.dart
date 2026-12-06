// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart'; // Shabdika 2.0: voice messages
import '../../utils/mic_permission.dart'; // Shabdika 2.0: iOS-safe mic gate
import '../../utils/camera_permission.dart'; // Shabdika 3.0 rev 4: camera gate for video calls
import '../../services/chat_service.dart';
import '../../services/supabase_service.dart';
import '../../services/voice_call_service.dart';
import '../../models/user_model.dart'; // Task 61: peer profile for contact info
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/chat_bubble.dart';
import '../../widgets/report_sheet.dart';
import '../../widgets/shared_post_bubble.dart'; // Task 46: rich shared-post cards
import '../../widgets/restriction_popup.dart'; // Shabdika 3.0: account-restriction popup
import '../../widgets/voice_message_bubble.dart';
import '../../utils/time_util.dart'; // Task 58: last seen formatting
import '../call/voice_call_screen.dart';
import '../gifting/gold_screen.dart'; // Shabdika 3.0: Gold upsell (cross-contract Agent A)
import '../profile/profile_screen.dart'; // Task 68: quoted story card tap
import 'contact_info_screen.dart'; // Task 61: WhatsApp-style contact info

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — 1:1 direct message chat (Phase 2).
///   • Pending: waiting state / accept-decline bar for the receiver
///   • Active: realtime text chat + read receipts
///   • Safety: block & report from the app bar
/// ─────────────────────────────────────────────────────────────────────────

class DmChatScreen extends StatefulWidget {
  final DmConversation conversation;
  final String peerName;
  final String? peerPhoto;

  const DmChatScreen({
    super.key,
    required this.conversation,
    required this.peerName,
    this.peerPhoto,
  });

  @override
  State<DmChatScreen> createState() => _DmChatScreenState();
}

class _DmChatScreenState extends State<DmChatScreen> {
  final ChatService _chat = ChatService.instance;
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();

  late DmConversation _conv;
  List<DmMessage> _messages = []; // oldest → newest
  final Set<String> _ids = {};
  bool _loading = true;
  bool _loadingOlder = false;
  bool _hasMore = true;
  bool _sending = false;
  // Shabdika 2.0 — voice messages
  AudioRecorder? _recorder;
  bool _recording = false;
  int _recSeconds = 0;
  Timer? _recTimer;
  bool _sendingVoice = false;
  bool _iBlockedThem = false;
  bool _theyBlockedMe = false;
  // Task 38 — peer's calls privacy (null = not yet fetched). Drives the
  // dimmed call icon; the authoritative check is server-side.
  bool? _peerCallsEnabled;
  // Shabdika 3.0 — Gold gating for the VIDEO call button: both sides must
  // hold Gold for the button to show. null = not yet fetched.
  bool? _peerIsGold;
  bool _iAmGold = false;
  bool _iAmAdmin = false;
  // Track a video call in flight so double-taps cannot start two calls.
  bool _startingCall = false;
  // Shabdika 3.0 — the DM daily-limit Gold upsell card (requirement 2B):
  // shown IN-CHAT when a send fails with DM_LIMIT_REACHED (never a plain
  // snackbar), dismissed manually or hidden after a successful send.
  bool _showDmLimitCard = false;
  // Task 61 — the peer's profile fetched during bootstrap; reused by the
  // WhatsApp-style contact info page so it renders instantly.
  UserModel? _peerProfile;
  StreamSubscription<DmMessage>? _sub;
  // Shabdika 3.0 — live DELETE feed (view-once burns / 24h sweep).
  StreamSubscription<String>? _subDelete;

  // Shabdika 3.0 — one-time-view state: locally revealed message ids.
  final Set<String> _revealed = {};

  // Shabdika 3.0 — screenshot prevention channel (Android FLAG_SECURE +
  // API-34+ capture callback). No-ops on iOS by design.
  static const MethodChannel _secureChannel =
      MethodChannel('shabdika/secure_window');

  // Task 58 — presence ("Active now") + vanish mode
  Timer? _presenceTimer;
  DateTime? _peerLastSeen;

  String? get _peerName => _conv.otherName ?? widget.peerName;
  bool get _isActive => _conv.isActive;
  bool get _incomingPending => _conv.incomingPending;
  bool get _outgoingPending => _conv.isPending && !_conv.incomingPending;
  bool get _canSend => _isActive && !_sending && !_iBlockedThem && !_theyBlockedMe;

  @override
  void initState() {
    super.initState();
    _conv = widget.conversation;
    _scroll.addListener(_onScroll);
    _bootstrap();
    // Task 58: live presence — the peer's "Active now" refreshes every 30 s,
    // and opening a chat pings our own last_seen immediately.
    _chat.touchLastSeen();
    _refreshPeerPresence();
    _presenceTimer = Timer.periodic(const Duration(seconds: 30), (_) => _refreshPeerPresence());
    // Shabdika 3.0 — block screenshots while disappearing mode is enabled.
    _secureChannel.setMethodCallHandler((call) async {
      if (call.method == 'onScreenshotAttempt') {
        _onScreenshotAttempt();
      }
      return null;
    });
    _applySecureFlag();
  }

  /// Shabdika 3.0 — enables/disables OS-level screenshot blocking for this
  /// chat screen depending on the conversation's disappearing mode.
  void _applySecureFlag() {
    final secure = _conv.disappearMode != 'off';
    _secureChannel.invokeMethod('setSecure', {'enabled': secure}).catchError((_) {});
    if (secure) {
      _secureChannel.invokeMethod('observeScreenshots').catchError((_) {});
    }
  }

  /// Shabdika 3.0 — fired from the native side when the user attempts a
  /// screenshot while disappearing mode is on.
  void _onScreenshotAttempt() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
      backgroundColor: Colors.black87,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      content: Text(
        "You can't take screenshots in disappearing message mode.",
        style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white),
      ),
    ));
  }

  @override
  void dispose() {
    _sub?.cancel();
    _subDelete?.cancel();
    _presenceTimer?.cancel();
    _scroll.dispose();
    _input.dispose();
    // Shabdika 3.0 — restore screenshots.
    _secureChannel.setMethodCallHandler(null);
    _secureChannel.invokeMethod('setSecure', {'enabled': false}).catchError((_) {});
    // Task 58 — vanish mode: leaving the chat deletes messages that were seen.
    if (_messages.any((m) => m.vanish)) {
      unawaited(_chat.cleanupVanishMessages(_conv.id));
    }
    // Shabdika 2.0 — voice recording cleanup (fire-and-forget, sync dispose).
    _recTimer?.cancel();
    final rec = _recorder;
    _recorder = null;
    if (rec != null) {
      rec.cancel().whenComplete(() => rec.dispose());
    }
    super.dispose();
  }

  Future<void> _refreshPeerPresence() async {
    final seen = await SupabaseService.instance.fetchLastSeen(_conv.otherUid);
    if (mounted && seen != _peerLastSeen) {
      setState(() => _peerLastSeen = seen);
    }
  }

  bool get _peerActiveNow {
    final seen = _peerLastSeen ?? _conv.otherLastSeen;
    if (seen == null) return false;
    return DateTime.now().toUtc().difference(seen.toUtc()).inMinutes < 2;
  }

  String _presenceSubtitle() {
    if (_outgoingPending) return 'Request pending';
    if (_incomingPending) return 'Wants to chat with you';
    if (_theyBlockedMe) return 'Unavailable';
    // Task 61 — SHORT line for the header; the full "Active today at …"
    // sentence lives on the WhatsApp-style contact info page.
    return TimeUtil.formatLastSeenShort(_peerLastSeen ?? _conv.otherLastSeen);
  }

  // Task 61 — open the WhatsApp-style contact info page (full last seen,
  // bio, quick actions). Tapping the avatar OR the name opens it.
  void _openContactInfo() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ContactInfoScreen(
          conversation: _conv,
          preloadedProfile: _peerProfile,
        ),
      ),
    );
  }

  // ── Shabdika 3.0 — 3-mode disappearing messages picker ──────────────────
  Future<void> _showDisappearModeSheet() async {
    final col = AppColors.of(context);
    final modes = <String, (IconData, String, String)>{
      'off': (Icons.all_inclusive_rounded, 'Off',
          'Messages stay in the chat until deleted'),
      '24h': (Icons.schedule_rounded, '24 Hours',
          'New messages automatically disappear after 24 hours'),
      'once': (Icons.visibility_off_rounded, 'One-Time View',
          'Messages can only be viewed once, then disappear'),
    };
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            Text('Disappearing Messages',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 4),
            Text('Applies to new messages in this chat',
                style: GoogleFonts.dmSans(
                    fontSize: 12, color: col.muted)),
            const SizedBox(height: 14),
            ...modes.entries.map((e) {
              final mode = e.key;
              final (icon, label, subtitle) = e.value;
              final selected = _conv.disappearMode == mode;
              return ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: selected
                        ? Colors.deepOrangeAccent.withValues(alpha: 0.12)
                        : col.inputFill,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon,
                      size: 19,
                      color: selected
                          ? Colors.deepOrangeAccent
                          : col.subtext),
                ),
                title: Text(label,
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 14.5,
                        color: selected
                            ? Colors.deepOrangeAccent
                            : col.text)),
                subtitle: Text(subtitle,
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5, color: col.muted)),
                trailing: selected
                    ? const Icon(Icons.check_circle_rounded,
                        color: Colors.deepOrangeAccent)
                    : null,
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  await _setDisappearMode(mode);
                },
              );
            }),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: col.inputFill,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(children: [
                const Icon(Icons.shield_rounded,
                    size: 15, color: Colors.deepOrangeAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Screenshots are blocked while disappearing mode is on.',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: col.subtext),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _setDisappearMode(String mode) async {
    final error = await _chat.setDmDisappearMode(_conv.id, mode);
    if (!mounted) return;
    if (error == null) {
      setState(() => _conv = _conv.copyWith(
          disappearMode: mode,
          vanishMode: mode == 'once'));
      _applySecureFlag();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        content: Text(
          mode == 'off'
              ? 'Disappearing messages turned off.'
              : mode == '24h'
                  ? 'New messages will disappear after 24 hours.'
                  : 'New messages can be viewed once only.',
          style: GoogleFonts.dmSans(fontWeight: FontWeight.bold),
        ),
      ));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(error),
      ));
    }
  }

  Future<void> _bootstrap() async {
    // Task 38 — peer's calls preference (getUserProfile is cache-backed, so
    // this is one cheap query; instant on repeat opens).
    try {
      final peer = await SupabaseService.instance.getUserProfile(_conv.otherUid);
      if (mounted && peer != null) {
        setState(() {
          _peerCallsEnabled = peer.callsEnabled;
          _peerProfile = peer; // Task 61 — reused by contact info page
        });
      }
    } catch (_) {}

    // Shabdika 3.0 — Gold statuses (video-call button + DM limit upsell).
    unawaited(_loadGoldStatuses());

    final newest = await _chat.getDmMessages(_conv.id, limit: 50);
    if (!mounted) return;
    setState(() {
      _messages = newest.reversed.toList();
      _ids.addAll(_messages.map((m) => m.id));
      _loading = false;
      _hasMore = newest.length >= 50;
    });
    _jumpToBottom();
    if (_conv.isActive) _chat.markDmRead(_conv.id);

    final state = await _chat.getBlockState(_conv.otherUid);
    if (mounted) {
      setState(() {
        _iBlockedThem = state.iBlockedThem;
        _theyBlockedMe = state.theyBlockedMe;
      });
    }

    _sub = _chat.watchDmMessages(_conv.id).listen(_onIncoming);
    // Shabdika 3.0 — burned/expired messages disappear live for both sides.
    _subDelete = _chat.watchDmMessageDeletes(_conv.id).listen(_onMessageDeleted);
  }

  /// Shabdika 3.0 — Gold status of BOTH sides. Drives the video-call
  /// upgrade dialogs and the in-chat upsell card CTA. Admin status is
  /// tracked separately (admins bypass every video gate, server-side too).
  Future<void> _loadGoldStatuses() async {
    try {
      final peer = await _chat.peerIsGold(_conv.otherUid);
      final mine = await _chat.currentUserIsGold();
      final admin = await _chat.currentUserIsAdmin();
      if (!mounted) return;
      setState(() {
        _peerIsGold = peer;
        _iAmGold = mine;
        _iAmAdmin = admin;
      });
    } catch (_) {}
  }

  /// Revision 2 — ensures the gold/admin flags are FRESH before any video
  /// gate decision. Always fetches once (3 cheap RPCs): the bootstrap load
  /// may still be in flight when the user taps, and a membership can have
  /// started since the chat opened. Stale defaults must never mis-gate.
  Future<void> _ensureGoldStatuses() async {
    await _loadGoldStatuses();
  }

  void _onMessageDeleted(String messageId) {
    if (!mounted || !_ids.contains(messageId)) return;
    setState(() {
      _ids.remove(messageId);
      _messages.removeWhere((m) => m.id == messageId);
      _revealed.remove(messageId);
    });
  }

  /// Shabdika 3.0 — receiver taps a one-time message to reveal it. The
  /// server's vanish pipeline (mark_dm_read + sweep_disappeared_messages)
  /// burns the row once it's read; the realtime DELETE event removes the
  /// bubble from both sides.
  void _revealViewOnce(DmMessage msg) {
    if (_revealed.contains(msg.id)) return;
    setState(() => _revealed.add(msg.id));
  }

  void _onIncoming(DmMessage msg) {
    if (!mounted || _ids.contains(msg.id)) return;
    setState(() {
      _messages.add(msg);
      _ids.add(msg.id);
    });
    _chat.markDmRead(_conv.id);
    _refreshPeerPresence(); // Task 58: incoming activity → refresh presence
    _scrollToBottom();
  }

  void _onScroll() {
    if (_scroll.hasClients && _scroll.position.pixels <= 400) {
      _loadOlder();
    }
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    final before =
        _messages.first.createdAt.subtract(const Duration(milliseconds: 1));
    final older = await _chat.getDmMessages(_conv.id, limit: 50, before: before);
    if (!mounted) return;
    setState(() {
      final fresh =
          older.reversed.where((m) => !_ids.contains(m.id)).toList();
      _ids.addAll(fresh.map((m) => m.id));
      _messages.insertAll(0, fresh);
      _hasMore = older.length >= 50;
      _loadingOlder = false;
    });
  }

  // ── Task 41 — Unsend / Delete for me / Delete chat ────────────────────────

  void _showMessageOptions(DmMessage msg) {
    final mine = msg.senderUid == _chat.currentUid;
    if (msg.isDeleted) return; // nothing to do on an already-unsent bubble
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
            if (mine)
              ListTile(
                leading: const Icon(Icons.undo_rounded, color: Colors.orange),
                title: Text('Unsend',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        color: Colors.orange,
                        fontSize: 15)),
                subtitle: Text('Sab ke liye hata diya jayega',
                    style:
                        GoogleFonts.dmSans(fontSize: 12, color: col.subtext)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _confirmUnsend(msg);
                },
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded,
                  color: Colors.redAccent),
              title: Text('Delete for me',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      color: Colors.redAccent,
                      fontSize: 15)),
              subtitle: Text('Removes it only from your chat list',
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext)),
              onTap: () {
                Navigator.pop(sheetCtx);
                _deleteMessageForMe(msg);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _confirmUnsend(DmMessage msg) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Unsend message?',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          'Ye message aapke aur receiver dono ki chat se hat jayega.',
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
            onPressed: () {
              Navigator.pop(ctx);
              _unsendMessage(msg);
            },
            child: Text('UNSEND',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold, color: Colors.orange)),
          ),
        ],
      ),
    );
  }

  Future<void> _unsendMessage(DmMessage msg) async {
    // Optimistic: bubble becomes "message unsent" at once.
    final idx = _messages.indexWhere((m) => m.id == msg.id);
    if (idx != -1) {
      setState(() {
        _messages[idx] = DmMessage(
          id: msg.id,
          conversationId: msg.conversationId,
          senderUid: msg.senderUid,
          content: 'This message was unsent',
          createdAt: msg.createdAt,
          isRead: msg.isRead,
          isDeleted: true,
        );
      });
    }
    try {
      await _chat.unsendDmMessage(msg.id);
    } on ChatException catch (e) {
      if (!mounted) return;
      // Revert on failure
      final i = _messages.indexWhere((m) => m.id == msg.id);
      if (i != -1) setState(() => _messages[i] = msg);
      _toast(e.toString(), error: true);
    } catch (e) {
      debugPrint('unsendDmMessage: $e');
    }
  }

  Future<void> _deleteMessageForMe(DmMessage msg) async {
    // Optimistic: remove from my list instantly.
    setState(() {
      _messages.removeWhere((m) => m.id == msg.id);
      _ids.remove(msg.id);
    });
    try {
      await _chat.deleteDmMessageForMe(msg.id);
    } on ChatException catch (e) {
      if (!mounted) return;
      setState(() {
        if (!_ids.contains(msg.id)) {
          _messages.add(msg);
          _ids.add(msg.id);
          _messages.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        }
      });
      _toast(e.toString(), error: true);
    } catch (e) {
      debugPrint('deleteDmMessageForMe: $e');
    }
  }

  void _confirmDeleteChat() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete chat?',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          'The whole chat will disappear from your list. It will reappear when a new message arrives. This does not affect the other person\'s chat.',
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
              try {
                await _chat.deleteDmConversationForMe(_conv.id);
              } on ChatException catch (e) {
                if (mounted) _toast(e.toString(), error: true);
                return;
              } catch (e) {
                debugPrint('deleteDmConversationForMe: $e');
              }
              if (mounted) Navigator.of(context).pop();
            },
            child: Text('DELETE',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold, color: Colors.red)),
          ),
        ],
      ),
    );
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(_scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut);
    });
  }

  // ── Shabdika 2.0: voice messages ─────────────────────────────────────────
  Future<void> _startRecording() async {
    if (_recording || _sendingVoice || !_canSend) return;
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
          '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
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
      final id = await _chat.sendDmVoice(_conv.id, url, secs);
      if (!mounted) return;
      if (!_ids.contains(id)) {
        setState(() {
          _showDmLimitCard = false;
          _messages.add(DmMessage(
            id: id,
            conversationId: _conv.id,
            senderUid: uid,
            content: '🎙️ Voice message',
            createdAt: DateTime.now().toUtc(),
            isRead: false,
            isDeleted: false,
            messageType: 'voice',
            mediaUrl: url,
            mediaDurationSeconds: secs,
          ));
          _ids.add(id);
        });
        _scrollToBottom();
      }
    } on ChatException catch (e) {
      if (mounted) {
        // Shabdika 3.0 — account-restriction errors open the premium popup.
        if (RestrictionPopup.maybeShowFromError(context, e)) return;
        // Shabdika 3.0 — DM daily limit (requirement 2B): in-chat Gold card.
        if (e.message.contains('DM_LIMIT_REACHED')) {
          setState(() => _showDmLimitCard = true);
          return;
        }
        _toast(e.message, error: true);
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

  String get _recLabel {
    final m = (_recSeconds ~/ 60).toString();
    final s = (_recSeconds % 60).toString().padLeft(2, '0');
    return 'Recording $m:$s — send button se bhejein';
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || !_canSend) return;
    setState(() => _sending = true);
    try {
      final id = await _chat.sendDm(_conv.id, text);
      _input.clear();
      if (!mounted) return;
      if (!_ids.contains(id)) {
        setState(() {
          _showDmLimitCard = false; // Shabdika 3.0 — limit cleared, hide upsell
          _messages.add(DmMessage(
            id: id,
            conversationId: _conv.id,
            senderUid: _chat.currentUid ?? '',
            content: text,
            createdAt: DateTime.now().toUtc(),
            isRead: false,
            isDeleted: false,
          ));
          _ids.add(id);
        });
        _scrollToBottom();
      }
    } on ChatException catch (e) {
      if (mounted) {
        // Shabdika 3.0 — account-restriction errors open the premium popup.
        if (RestrictionPopup.maybeShowFromError(context, e)) {
          _input.text = text;
          return;
        }
        // Shabdika 3.0 — DM daily limit (requirement 2B): surface the
        // in-chat Gold upgrade card instead of a plain snackbar.
        if (e.message.contains('DM_LIMIT_REACHED')) {
          setState(() => _showDmLimitCard = true);
          _input.text = text;
          return;
        }
        _input.text = text;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _accept() async {
    try {
      await _chat.acceptDm(_conv.id);
      if (!mounted) return;
      setState(() {
        _conv = DmConversation(
          id: _conv.id,
          status: 'active',
          requestedBy: _conv.requestedBy,
          createdAt: _conv.createdAt,
          lastMessageAt: _conv.lastMessageAt,
          lastMessagePreview: _conv.lastMessagePreview,
          lastSenderUid: _conv.lastSenderUid,
          otherUid: _conv.otherUid,
          otherName: _conv.otherName,
          otherUsername: _conv.otherUsername,
          otherPhoto: _conv.otherPhoto,
          unreadCount: _conv.unreadCount,
        );
      });
      _chat.markDmRead(_conv.id);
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

  Future<void> _decline() async {
    try {
      await _chat.declineDm(_conv.id);
      if (mounted) Navigator.pop(context);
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

  Future<void> _toggleBlock() async {
    if (_iBlockedThem) {
      try {
        await _chat.unblockUser(_conv.otherUid);
        if (mounted) setState(() => _iBlockedThem = false);
      } on ChatException catch (e) {
        if (mounted) _toast(e.message, error: true);
      }
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.of(ctx).surface,
        title: Text('Block ${_peerName}?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: AppColors.of(ctx).text)),
        content: Text(
            'They will not be able to message you. You can unblock anytime from Messages → Blocked users.',
            style: GoogleFonts.dmSans(
                fontSize: 13.5, color: AppColors.of(ctx).subtext)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel', style: GoogleFonts.dmSans())),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Block',
                  style: GoogleFonts.dmSans(color: Colors.redAccent))),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _chat.blockUser(_conv.otherUid);
      if (mounted) {
        setState(() => _iBlockedThem = true);
        _toast('${_peerName} blocked');
      }
    } on ChatException catch (e) {
      if (mounted) _toast(e.message, error: true);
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

  /// PRD §10 — start a 1:1 voice call from the chat app bar.
  /// Server-side guards (mutual follow, blocks, busy, per-user calls
  /// privacy, kill-switch) live in start_voice_call; this only pre-checks
  /// the cheap ones for snappy UX.
  Future<void> _startVoiceCall() async {
    if (_iBlockedThem || _theyBlockedMe) {
      _toast('Call not available');
      return;
    }
    final uid = _chat.currentUid;
    if (uid == null) return;

    // Task 38 — peer turned calls off? Fresh check (cache-backed → instant
    // when we already fetched it in _bootstrap). The RPC enforces this too,
    // so a stale cache can never let a call through.
    final peer = await SupabaseService.instance.getUserProfile(_conv.otherUid);
    if (peer != null && !peer.callsEnabled) {
      if (mounted) {
        setState(() => _peerCallsEnabled = false);
        _toast('${_peerName ?? 'This user'} has turned off calls', error: true);
      }
      return;
    }

    // Shabdika 2.0: mic permission BEFORE the call screen opens — Android
    // never prompts on its own, and without it the call connects silently
    // with no audio. Uses the iOS-safe gate (see utils/mic_permission.dart).
    final micOk = await ensureMicPermission(context: context, feature: 'calls');
    if (!micOk) return;

    // Small loading dialog while the RPCs run.
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppConstants.goldColor),
      ),
    );
    try {
      final limits = await VoiceCallService.instance.getLimits();
      if (limits == null || limits['enabled'] != true) {
        if (mounted) {
          Navigator.pop(context);
          _toast('Calls are temporarily off');
        }
        return;
      }
      final call = await VoiceCallService.instance.startCall(_conv.otherUid);
      if (!mounted) return;
      Navigator.pop(context);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => VoiceCallScreen(call: call, myUid: uid, isCaller: true),
        ),
      );
    } on VoiceCallException catch (e) {
      if (mounted) {
        Navigator.pop(context);
        _toast(e.message, error: true);
      }
    } catch (e) {
      debugPrint('startVoiceCall: $e');
      if (mounted) {
        Navigator.pop(context);
        _toast('Couldn\'t start the call — please try again in a moment',
            error: true);
      }
    }
  }

  // ═════════════════════════════════════════════════════════════════════════
  // SHABDIKA 3.0 — GOLD VIDEO CALLS (requirement #7)
  // ═════════════════════════════════════════════════════════════════════════

  /// Revision 1 — the Video Call button is visible to EVERYONE. Ordinary
  /// users get a beautiful Gold upgrade popup when they tap it; Gold users
  /// with a non-Gold peer get the "both users" explanation; both-Gold (or
  /// any admin) actually starts the call. The server trigger remains the
  /// authority for every case.
  bool get _canShowVideoCall => true;

  /// Start a 1:1 video call (Gold feature). Client dialogs mirror the
  /// server-side trigger guards (trg_voice_calls_gold) for snappy UX; the
  /// server remains the authority and its error prefixes are mapped below.
  ///
  /// Revision 2 permission matrix (verified against the server trigger):
  ///   | Account type            | Video calling                            |
  ///   | Admin                   | Full access — NEVER an upgrade popup     |
  ///   | Active Shabdika Gold    | Full access — NEVER an upgrade popup     |
  ///   | Ordinary user           | Gold upgrade popup                       |
  ///   | Gold → ordinary peer    | "both users" explanation + notify option |
  ///   | Gold → Gold             | Video call starts                        |
  Future<void> _startVideoCall() async {
    if (_startingCall) return; // no double-tap double calls
    if (_iBlockedThem || _theyBlockedMe) {
      _toast('Call not available');
      return;
    }
    final uid = _chat.currentUid;
    if (uid == null) return;

    // Refresh Gold/admin statuses first — the bootstrap load is async and
    // a membership can also have started since the chat opened (user just
    // returned from the Gold screen). Stale flags must never mis-gate.
    await _ensureGoldStatuses();
    if (!mounted) return;

    // Gate 1 — I lack Gold: upgrade popup. ADMINS ALWAYS BYPASS (full Gold
    // privileges without a subscription — the server trigger agrees:
    // is_platform_admin_uid passes assert_video_call_allowed).
    if (!_iAmGold && !_iAmAdmin) {
      _showVideoGoldRequiredDialog();
      return;
    }
    // Gate 2 — the peer lacks Gold (admins are unrestricted and may call
    // anyone; Gold calling an admin peer is allowed server-side too).
    if (!_iAmAdmin && _peerIsGold == false) {
      _showPeerNotGoldDialog();
      return;
    }
    _startingCall = true;

    // Same pre-flight as voice calls: calls privacy + mic permission + limits.
    final peer = await SupabaseService.instance.getUserProfile(_conv.otherUid);
    if (peer != null && !peer.callsEnabled) {
      if (mounted) {
        setState(() => _peerCallsEnabled = false);
        _toast('${_peerName ?? 'This user'} has turned off calls', error: true);
      }
      return;
    }
    final micOk = await ensureMicPermission(context: context, feature: 'calls');
    if (!micOk) return;

    // Shabdika 3.0 revision 4 — CAMERA permission BEFORE the video call
    // starts (the requirement: check at button-click, not mid-call).
    //   • granted / first-ask accepted  → the call starts with live video
    //   • permanently denied            → the call does NOT start; the user
    //     is pointed to Settings (no point starting a video call their
    //     camera can never serve)
    //   • plain denial for this ask     → the call still starts audio-first;
    //     the call screen shows the no-camera fallback, no error popup.
    // Voice calls are untouched (no camera ask below).
    final cam = await ensureCameraPermission(context: context, feature: 'video calls');
    if (cam == CameraPermissionResult.permanentlyDenied) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppConstants.goldColor),
      ),
    );
    try {
      final limits = await VoiceCallService.instance.getLimits();
      if (limits == null || limits['enabled'] != true) {
        if (mounted) {
          Navigator.pop(context);
          _toast('Calls are temporarily off');
        }
        return;
      }
      final call = await VoiceCallService.instance
          .startCall(_conv.otherUid, kind: 'video');
      if (!mounted) return;
      Navigator.pop(context);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => VoiceCallScreen(call: call, myUid: uid, isCaller: true),
        ),
      );
    } on VoiceCallException catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      // Map the server's gold-trigger prefixes to the exact dialogs.
      if (e.message.contains('VIDEO_GOLD_REQUIRED')) {
        _showVideoGoldRequiredDialog();
      } else if (e.message.contains('VIDEO_PEER_NOT_GOLD')) {
        _showPeerNotGoldDialog();
      } else {
        _toast(e.message, error: true);
      }
    } catch (e) {
      debugPrint('startVideoCall: $e');
      if (mounted) {
        Navigator.pop(context);
        _toast('Couldn\'t start the call — please try again in a moment',
            error: true);
      }
    } finally {
      _startingCall = false;
    }
  }

  /// EXACT dialog copy for “caller lacks Gold”.
  void _showVideoGoldRequiredDialog() {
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
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppConstants.goldColor.withValues(alpha: 0.12),
                border: Border.all(
                    color: AppConstants.goldColor.withValues(alpha: 0.4)),
              ),
              child: const Icon(Icons.videocam_off_rounded,
                  color: AppConstants.goldColor, size: 30),
            ),
            const SizedBox(height: 16),
            Text(
              'Video Calling is a Shabdika Gold feature.\nSubscribe to Shabdika Gold to unlock video calls.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: col.text,
                  height: 1.4),
            ),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Not now',
                style: GoogleFonts.dmSans(color: col.muted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.goldColor,
              foregroundColor: Colors.black,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              // Revision 2 — WAIT for the Gold screen to close, then refresh
              // the statuses so a subscriber returning from a successful
              // purchase can start video calls immediately (no stale popup).
              await GoldScreen.show(context);
              if (!mounted) return;
              unawaited(_loadGoldStatuses());
            },
            child: Text('Upgrade to Gold',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  /// Revision 2 — EXACT copy for “peer lacks Gold” + a real invite option:
  /// “Notify them” sends a friendly DM explaining that video calling needs
  /// Shabdika Gold on both sides, so the other user clearly learns WHY the
  /// call cannot start and how to unlock it.
  void _showPeerNotGoldDialog() {
    final col = AppColors.of(context);
    final peerName = _peerName ?? 'This writer';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: col.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: col.inputFill,
                border: Border.all(color: col.border),
              ),
              child: Icon(Icons.person_off_outlined,
                  color: col.subtext, size: 30),
            ),
            const SizedBox(height: 16),
            Text(
              'You have an active Shabdika Gold subscription, but the person you\'re trying to call does not have Shabdika Gold. Both users must have an active Gold subscription to start a video call.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 14.5,
                  fontWeight: FontWeight.bold,
                  color: col.text,
                  height: 1.4),
            ),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Not now',
                style: GoogleFonts.dmSans(color: col.muted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.goldColor,
              foregroundColor: Colors.black,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              await _notifyPeerToGetGold(peerName);
            },
            child: Text('Notify $peerName',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  /// Sends the video-call Gold invite as a normal DM (visible in the
  /// existing chat thread). Best-effort: DM limits / pending conversations
  /// degrade to a gentle toast, never a crash.
  Future<void> _notifyPeerToGetGold(String peerName) async {
    const invite = 'Hi! I tried to start a video call with you on Shabdika. '
        'Video calling needs an active Shabdika Gold subscription for both '
        'users — grab Shabdika Gold from the app, and we can video call '
        'right away! ✨';
    try {
      await _chat.sendDm(_conv.id, invite);
      if (!mounted) return;
      _toast('Invite sent to $peerName');
    } catch (e) {
      debugPrint('notifyPeerToGetGold: $e');
      if (!mounted) return;
      _toast('Couldn\'t send the invite — try again in a moment',
          error: true);
    }
  }

  /// Shabdika 3.0 — requirement 2B: the DM-limit upgrade card. Gold-bordered,
  /// lock icon, EXACT copy, with a “Get Gold” action opening GoldScreen.
  Widget _dmLimitUpgradeCard(AppColors col) {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.75), width: 1.4),
        boxShadow: [
          BoxShadow(
            color: AppConstants.goldColor.withValues(alpha: 0.12),
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppConstants.goldColor.withValues(alpha: 0.14),
              border: Border.all(
                  color: AppConstants.goldColor.withValues(alpha: 0.5)),
            ),
            child: const Icon(Icons.lock_rounded,
                color: AppConstants.goldColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Upgrade to Shabdika Gold for unlimited messages.',
                  style: GoogleFonts.dmSans(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                      height: 1.35),
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: () => GoldScreen.show(context),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [
                          AppConstants.goldColor,
                          AppConstants.gold2Color,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.workspace_premium_rounded,
                            size: 14, color: Colors.black),
                        const SizedBox(width: 5),
                        Text('Get Gold',
                            style: GoogleFonts.dmSans(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.black)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () => setState(() => _showDmLimitCard = false),
            child: Icon(Icons.close_rounded,
                size: 18, color: Colors.white.withValues(alpha: 0.5)),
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
      appBar: AppBar(
        backgroundColor: col.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: col.text),
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            // Task 61 — WhatsApp-style: tapping the avatar opens contact info.
            GestureDetector(
              onTap: _openContactInfo,
              child: _avatarCircle(),
            ),
            const SizedBox(width: 10),
            // Expanded + InkWell keeps long names ellipsized; the whole
            // two-line block (name + short presence) opens the contact
            // info page where the FULL last seen is shown.
            Expanded(
              child: InkWell(
                onTap: _openContactInfo,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_peerName!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: col.text)),
                      Text(
                        _presenceSubtitle(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            fontWeight: (_isActive && !_outgoingPending && !_incomingPending && _peerActiveNow)
                                ? FontWeight.w700
                                : FontWeight.normal,
                            color: (_isActive && !_outgoingPending && !_incomingPending && _peerActiveNow)
                                ? Colors.green
                                : col.subtext),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        actions: [
          // Shabdika 3.0 — 3-mode disappearing messages picker.
          if (_isActive)
            IconButton(
              icon: Icon(
                _conv.disappearMode != 'off'
                    ? Icons.auto_delete_rounded
                    : Icons.auto_delete_outlined,
                color: _conv.disappearMode != 'off'
                    ? Colors.deepOrangeAccent
                    : col.subtext,
              ),
              tooltip: 'Disappearing messages',
              onPressed: _showDisappearModeSheet,
            ),
          IconButton(
            icon: Icon(
              Icons.call_rounded,
              color: _peerCallsEnabled == false
                  ? col.subtext.withOpacity(0.35)
                  : col.subtext,
            ),
            tooltip: _peerCallsEnabled == false
                ? 'Calls are turned off by this user'
                : 'Voice call',
            onPressed: _startVoiceCall,
          ),
          // Revision 1 — Video Call button is always visible beside the
          // voice button. Ordinary users get the Gold upgrade popup on tap;
          // Gold/Gold pairs connect for real; admins are unrestricted.
          if (_canShowVideoCall)
            IconButton(
              icon: const Icon(Icons.videocam_rounded,
                  color: AppConstants.goldColor),
              tooltip: 'Video call',
              onPressed: _startVideoCall,
            ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert_rounded, color: col.text),
            color: col.surface,
            onSelected: (v) {
              switch (v) {
                case 'block':
                  _toggleBlock();
                  break;
                case 'unblock':
                  _toggleBlock();
                  break;
                case 'report':
                  showReportSheet(context,
                      targetType: 'user',
                      targetId: _conv.otherUid,
                      targetLabel: _peerName);
                  break;
                case 'delete_chat':
                  _confirmDeleteChat();
                  break;
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _iBlockedThem ? 'unblock' : 'block',
                child: Row(children: [
                  Icon(
                      _iBlockedThem
                          ? Icons.lock_open_rounded
                          : Icons.block_rounded,
                      size: 18,
                      color: col.subtext),
                  const SizedBox(width: 10),
                  Text(_iBlockedThem ? 'Unblock' : 'Block user',
                      style: GoogleFonts.dmSans(fontSize: 14)),
                ]),
              ),
              PopupMenuItem(
                value: 'report',
                child: Row(children: [
                  const Icon(Icons.flag_rounded,
                      size: 18, color: Colors.redAccent),
                  const SizedBox(width: 10),
                  Text('Report user',
                      style: GoogleFonts.dmSans(fontSize: 14)),
                ]),
              ),
              PopupMenuItem(
                value: 'delete_chat',
                child: Row(children: [
                  const Icon(Icons.delete_outline_rounded,
                      size: 18, color: Colors.redAccent),
                  const SizedBox(width: 10),
                  Text('Delete chat',
                      style: GoogleFonts.dmSans(fontSize: 14)),
                ]),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // Shabdika 3.0 — DM daily-limit Gold upsell card (requirement 2B).
          if (_showDmLimitCard) _dmLimitUpgradeCard(col),
          // Shabdika 3.0 — disappearing-mode banner (per mode) + screenshot note.
          if (_conv.disappearMode != 'off')
            Container(
              width: double.infinity,
              color: Colors.deepOrangeAccent.withValues(alpha: 0.10),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.auto_delete_rounded,
                      size: 15, color: Colors.deepOrangeAccent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _conv.disappearMode == '24h'
                          ? 'Disappearing on — messages vanish after 24 hours. Screenshots blocked.'
                          : 'One-time view — messages vanish after being seen. Screenshots blocked.',
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5,
                          color: Colors.deepOrangeAccent,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(child: _messageList(col)),
          _buildFooter(col),
        ],
      ),
    );
  }

  Widget _avatarCircle() {
    return CircleAvatar(
      radius: 18,
      backgroundColor: AppConstants.inkColor.withValues(alpha: 0.12),
      backgroundImage: (_conv.otherPhoto ?? widget.peerPhoto) != null &&
              (_conv.otherPhoto ?? widget.peerPhoto)!.isNotEmpty
          ? NetworkImage(_conv.otherPhoto ?? widget.peerPhoto!)
          : null,
      child: (_conv.otherPhoto ?? widget.peerPhoto) == null ||
              (_conv.otherPhoto ?? widget.peerPhoto)!.isEmpty
          ? Text(
              (_peerName ?? 'W').isNotEmpty
                  ? (_peerName ?? 'W')[0].toUpperCase()
                  : 'W',
              style: GoogleFonts.dmSans(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.inkColor))
          : null,
    );
  }

  Widget _messageList(AppColors col) {
    if (_loading) {
      return ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: 4,
        itemBuilder: (context, i) => Align(
          alignment: i.isEven ? Alignment.centerLeft : Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: 10),
            width: 160.0 + (i % 3) * 30,
            height: 40,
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
              Icon(Icons.favorite_border_rounded,
                  size: 38, color: AppConstants.goldColor),
              const SizedBox(height: 12),
              Text(
                _outgoingPending
                    ? 'Request sent'
                    : _incomingPending
                        ? 'New message request'
                        : 'Say hello ✨',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
              const SizedBox(height: 6),
              Text(
                _outgoingPending
                    ? 'If $_peerName likes your message, they will accept it.'
                    : _incomingPending
                        ? 'Accept it and your chat begins.'
                        : 'Words only — text and emojis, straight from the heart.',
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

        // ── Shabdika 3.0 — One-Time View messages ───────────────────────────
        // The receiver sees a locked cover until they tap to reveal; the
        // server's vanish sweep deletes the row once it's read and the
        // realtime DELETE event removes it from both sides. The sender sees
        // a small "view once" chip on their sent message.
        if (msg.viewOnce && !msg.isDeleted) {
          final revealed = _revealed.contains(msg.id);
          if (mine) {
            return ChatBubble(
              content: msg.content,
              mine: true,
              deleted: false,
              createdAt: msg.createdAt,
              read: msg.isRead,
              onLongPress: () => _showMessageOptions(msg),
              vanish: true,
              viewOnce: true,
              quotedStoryId: msg.hasStory ? msg.storyId : null,
              quotedStoryText: msg.hasStory ? msg.storyContent : null,
              quotedStoryBackgroundKey: msg.hasStory ? msg.storyBackgroundKey : null,
              onQuotedStoryTap: msg.hasStory
                  ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: msg.storyAuthorUid)))
                  : null,
            );
          }
          if (!revealed) {
            return GestureDetector(
              onTap: () => _revealViewOnce(msg),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 5),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: col.border),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.deepOrangeAccent.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.visibility_off_rounded,
                          size: 16, color: Colors.deepOrangeAccent),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        msg.isVoice
                            ? 'One-time voice message — tap to listen'
                            : 'One-time message — tap to view',
                        style: GoogleFonts.dmSans(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: col.subtext),
                      ),
                    ),
                  ]),
                ),
              ),
            );
          }
          // Revealed: show the content with a burning countdown chip; the
          // bubble disappears entirely when the burn completes.
          return ChatBubble(
            content: msg.content,
            mine: false,
            deleted: false,
            createdAt: msg.createdAt,
            read: msg.isRead,
            onLongPress: () {},
            vanish: true,
            viewOnce: true,
            quotedStoryId: msg.hasStory ? msg.storyId : null,
            quotedStoryText: msg.hasStory ? msg.storyContent : null,
            quotedStoryBackgroundKey: msg.hasStory ? msg.storyBackgroundKey : null,
            onQuotedStoryTap: msg.hasStory
                ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: msg.storyAuthorUid)))
                : null,
          );
        }

        // Task 58 — system notices ("Vanish mode turned on/off") render as a
        // centered pill, never as a chat bubble.
        // Revision 1 — responsiveness fix: the pill is now width-constrained
        // to the available chat width and the text wraps to at most two
        // lines, so long disappearing-mode notices never overflow the screen
        // on any phone size. Spacing/alignment and the existing behaviour
        // are unchanged.
        if (msg.isSystemNotice) {
          return Align(
            alignment: Alignment.center,
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              padding: const EdgeInsets.symmetric(
                  horizontal: 14, vertical: 6),
              constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.86),
              decoration: BoxDecoration(
                color: col.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: col.border.withValues(alpha: 0.6)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.auto_delete_rounded,
                      size: 13, color: Colors.deepOrangeAccent),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      msg.content,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      softWrap: true,
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5,
                          color: col.subtext,
                          fontWeight: FontWeight.w600,
                          height: 1.3),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        // Task 41 — long-press: Unsend (mine) / Delete for me.
        void onMsgLongPress() => _showMessageOptions(msg);
        // Shabdika 2.0 — voice notes render as a playable bubble.
        if (msg.isVoice && !msg.isDeleted) {
          return VoiceMessageBubble(
            id: msg.id,
            mediaUrl: msg.mediaUrl,
            durationSeconds: msg.mediaDurationSeconds ?? 0,
            mine: mine,
            createdAt: msg.createdAt,
            read: mine && msg.isRead,
            onLongPress: onMsgLongPress,
          );
        }
        // Task 46 — shared posts render as rich cards (message content stays
        // the plain deep link; the bubble just recognises it).
        final sharedPostId =
            !msg.isDeleted ? SharedPostBubble.extractPostId(msg.content) : null;
        if (sharedPostId != null) {
          return SharedPostBubble(
            postId: sharedPostId,
            mine: mine,
            createdAt: msg.createdAt,
            read: mine && msg.isRead,
            onLongPress: onMsgLongPress,
          );
        }
        return ChatBubble(
          content: msg.content,
          mine: mine,
          deleted: msg.isDeleted,
          createdAt: msg.createdAt,
          read: mine && msg.isRead,
          onLongPress: onMsgLongPress,
          vanish: msg.vanish,
          // Task 68 — Instagram-style quoted story above story replies.
          // Task 71 — card keyed on the story id so it renders even for
          // stories without text.
          quotedStoryId: msg.hasStory ? msg.storyId : null,
          quotedStoryText: msg.hasStory ? msg.storyContent : null,
          quotedStoryBackgroundKey:
              msg.hasStory ? msg.storyBackgroundKey : null,
          quotedStoryAuthorName:
              msg.hasStory ? msg.storyAuthorName : null,
          quotedStoryAuthorImage:
              msg.hasStory ? msg.storyAuthorImage : null,
          onQuotedStoryTap: msg.hasStory && msg.storyAuthorUid.isNotEmpty
              ? () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) =>
                            ProfileScreen(uid: msg.storyAuthorUid)),
                  )
              : null,
        );
      },
    );
  }

  Widget _buildFooter(AppColors col) {
    // Incoming pending → Accept / Decline bar
    if (_incomingPending) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
            20, 14, 20, 14 + MediaQuery.of(context).padding.bottom),
        decoration: BoxDecoration(
          color: col.surface,
          border: Border(top: BorderSide(color: col.border)),
        ),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _decline,
                style: OutlinedButton.styleFrom(
                  foregroundColor: col.subtext,
                  side: BorderSide(color: col.border),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  minimumSize: const Size.fromHeight(44),
                ),
                child: Text('Decline',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, fontSize: 14)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: ElevatedButton(
                onPressed: _accept,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  minimumSize: const Size.fromHeight(44),
                ),
                child: Text('Accept request',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, fontSize: 14)),
              ),
            ),
          ],
        ),
      );
    }

    if (_outgoingPending) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
            20, 16, 20, 16 + MediaQuery.of(context).padding.bottom),
        decoration: BoxDecoration(
          color: col.surface,
          border: Border(top: BorderSide(color: col.border)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.schedule_rounded, size: 18, color: col.subtext),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Waiting for $_peerName to accept your request…',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 13, color: col.subtext),
              ),
            ),
          ],
        ),
      );
    }

    if (_iBlockedThem || _theyBlockedMe) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
            20, 16, 20, 16 + MediaQuery.of(context).padding.bottom),
        decoration: BoxDecoration(
          color: col.surface,
          border: Border(top: BorderSide(color: col.border)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.block_rounded, size: 18, color: Colors.redAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _iBlockedThem
                    ? 'You blocked ${_peerName}'
                    : 'You cannot message this user',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 13,
                    color: _iBlockedThem ? col.subtext : Colors.redAccent),
              ),
            ),
          ],
        ),
      );
    }

    // Active composer — or the voice recording bar (Shabdika 2.0)
    if (_recording || _sendingVoice) {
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
              maxLines: 4,
              minLines: 1,
              maxLength: 2000,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: GoogleFonts.dmSans(fontSize: 14.5, color: col.text),
              decoration: InputDecoration(
                hintText: 'Message $_peerName…',
                hintStyle:
                    GoogleFonts.dmSans(fontSize: 13.5, color: col.subtext),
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
                  borderSide: BorderSide(color: AppConstants.inkColor),
                ),
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 8),
          // Shabdika 2.0 — voice message mic button
          GestureDetector(
            onTap: _canSend ? _startRecording : null,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: col.inputFill,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.mic_rounded, color: col.text, size: 20),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _canSend ? _send : null,
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: _canSend
                    ? AppConstants.inkColor
                    : AppConstants.inkColor.withValues(alpha: 0.4),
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
