import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:intl/intl.dart';
import '../../utils/mic_permission.dart'; // Shabdika 2.0: iOS-safe mic gate
import 'package:permission_handler/permission_handler.dart'
    as ph; // FULL import (MicDiag): .status/.request live on extensions — a
           // `show Permission` clause drops them and the build breaks with
           // "getter 'status' isn't defined for the type 'Permission'".
           // Prefix avoids any name clash with the zego imports above.
import 'package:zego_uikit_prebuilt_live_audio_room/zego_uikit_prebuilt_live_audio_room.dart';
import 'package:zego_uikit/zego_uikit.dart';
import 'package:zego_uikit_signaling_plugin/zego_uikit_signaling_plugin.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show RealtimeChannel;
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../profile_screen.dart';
import '../../widgets/user_avatar.dart';
import '../../widgets/badge_icon.dart';
 
import '../../main.dart';
import '../../models/live_room_model.dart';
import '../../models/user_model.dart';
import '../../models/live_session_models.dart';
import '../../services/coin_service.dart';
import '../../services/live_service.dart';
import '../../services/voice_bgm_service.dart';
import '../../services/call_keep_alive.dart'; // revision 5: background voice-room keep-alive
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../widgets/comments_bottom_sheet.dart';
import '../../widgets/live_gift_effects.dart';
import '../gifting/gold_screen.dart';
import '../live/live_bgm_sheet.dart';
import '../live/live_gift_sheet.dart';


// IMPORTANT: Replace these with your real ZEGOCLOUD credentials from admin console
class ZegoConfig {
  static const int appId = 304548760;
  static const String appSign = "30e0233899172bd2e7f0e44a0ca0a679af2278dfca45d9c295119d659b26210d";
}

/// ZIM rejects user IDs longer than 32 characters (error 50013 "userid length
/// limit err"). Supabase UUIDs are 36 chars with dashes — stripping the dashes
/// gives us exactly 32 chars and keeps uniqueness, so every device that joins
/// a room derives the same short ID and seat ownership stays consistent.
String _zegoUid(String supabaseUid) => supabaseUid.replaceAll('-', '');

class LiveRoomScreen extends StatefulWidget {
  final String roomId;
  final bool isHost;
  final String userName;
  final String userId;
  final String? roomTitle;

  const LiveRoomScreen({
    super.key,
    required this.roomId,
    required this.isHost,
    required this.userName,
    required this.userId,
    this.roomTitle,
  });

  @override
  State<LiveRoomScreen> createState() => _LiveRoomScreenState();
}

class _LiveRoomScreenState extends State<LiveRoomScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final ZegoUIKitPrebuiltLiveAudioRoomController controller =
      ZegoUIKitPrebuiltLiveAudioRoomController();
  final Set<String> _invitingIds = {};

  bool _hasTakenSeat = false;

  // Drives all admin-privilege checks in this screen.
  bool _isAppAdmin = false;
  // Moderator support: 'admin' | 'moderator' | 'writer' — used to word the
  // host notice correctly when an admin OR moderator ends a live room.
  String _myRole = 'writer';

  // PRD §12 — an app admin entering a room they did not create picks where
  // they sit before the join is finalized: true = Speaker Stage (hot seat),
  // false = Audience Area (silent listener), null = prompt not answered yet.
  // The room's host and co-host are never prompted — they already hold
  // the stage.
  bool? _adminStageChoice;

  // Guarantees the admin entry prompt shows at most once per room entry.
  bool _adminPromptShown = false;

  // ── Shabdika 3.0 — gifts + background music + paid entry ──────────────────
  // Realtime gift events (room_gift_events inserts) drive the room-wide
  // animation overlay; the paid-entry gate charges the listener's wallet once.
  RealtimeChannel? _roomGiftsCh;
  final GlobalKey<LiveGiftOverlayState> _giftOverlayKey =
      GlobalKey<LiveGiftOverlayState>();
  LiveGiftEvent? _lastVoiceGift;
  DateTime _lastVoiceGiftAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _giftsSubscribed = false;
  bool _entryGateDone = false;

  /// Hosts / co-hosts can play background music for the whole room via the
  /// Zego media player aux channel (mixes into the published stream).
  bool _amStageHost(LiveRoomModel room) =>
      widget.isHost ||
      room.hostUid == widget.userId ||
      room.coHostUid == widget.userId;

  // Set true the moment the user confirms End Room so the !isLive
  // emission that follows doesn't trigger the host's auto-revive logic.
  bool _isEndingRoom = false;

  // Tracks signaling-plugin readiness. We init + login ZIM ourselves before
  // the prebuilt mounts so the prebuilt's later login() short-circuits as
  // "already logged in". Any genuine init failure (e.g. ZIM service disabled
  // on the ZegoCloud project) surfaces on screen instead of being swallowed.
  bool _signalingReady = false;
  String? _signalingError;

  // ── Shabdika 3.0 revision 5 — seats / pinned comments / audience ──────────

  /// The seat index the server ledger assigned to this user (null until the
  /// claim lands). The ledger is authoritative — Zego take() only ACTS on it,
  /// so an occupied seat is never handed to a second participant.
  int? _claimedSeatIndex;

  /// How many times we've retried the SAME claimed seat in Zego. After 3
  /// failures the ledger claim is released and a different seat is claimed.
  int _sameSeatAttempts = 0;

  /// True once the "all seats taken" snackbar has been shown for this entry —
  /// the room keeps the user as a graceful listener instead of looping.
  bool _roomFullNotified = false;

  /// The freshest room snapshot — captured in _buildLiveRoomContent so chat
  /// taps / pin actions can map Zego IDs back to Supabase UIDs without a
  /// build-frame closure dance.
  LiveRoomModel? _activeRoom;

  /// The room's pinned comment (null = nothing pinned). Drives the banner
  /// overlay that EVERY member of the room sees.
  Map<String, dynamic>? _pinnedComment;
  RealtimeChannel? _pinsChannel;
  bool _pinsSubscribed = false;

  /// True while the revision-5 room keep-alive foreground service is up.
  bool _keepAliveStarted = false;

  /// Memoized user-profile lookups. Each uid keeps a single Future for the
  /// lifetime of the screen so FutureBuilders don't reset to "Loading..." every
  /// time the room stream emits a new value.
  final Map<String, Future<UserModel?>> _userFutures = {};
  Future<UserModel?> _userFor(String uid) =>
      _userFutures.putIfAbsent(uid, () => _supabaseService.getUserProfile(uid));

  /// Sync cache of profile data keyed by the dash-stripped Zego user ID. The
  /// seat avatar builder is called dozens of times per second and must return
  /// synchronously, so we hydrate this map in the background and rebuild via
  /// setState whenever a new entry resolves. Keyed by Zego ID because that's
  /// what Zego hands the avatar builder; the value's `uid` is the full UUID.
  final Map<String, UserModel?> _profileByZegoId = {};
  final Set<String> _profileLoadsInFlight = {};

  /// Kicks off a profile lookup for a Zego-side user we haven't seen yet.
  /// Uses [room.participants] (full UUIDs) to map Zego ID → Supabase UID, then
  /// fetches the profile and triggers a rebuild so the seat shows the avatar.
  void _ensureProfileForZegoId(String zegoId, LiveRoomModel room) {
    if (_profileByZegoId.containsKey(zegoId)) return;
    if (_profileLoadsInFlight.contains(zegoId)) return;

    String? supabaseUid;
    // First try known UIDs (host + approved participants) for an exact match.
    for (final uid in [room.hostUid, ...room.participants]) {
      if (_zegoUid(uid) == zegoId) {
        supabaseUid = uid;
        break;
      }
    }
    // Fallback: reconstruct the Supabase UUID from the 32-char dash-stripped
    // Zego ID. This handles admins who bypass the participants list and any
    // user whose seat was taken before they were added to room.participants.
    if (supabaseUid == null && zegoId.length == 32) {
      supabaseUid = '${zegoId.substring(0, 8)}-${zegoId.substring(8, 12)}'
          '-${zegoId.substring(12, 16)}-${zegoId.substring(16, 20)}'
          '-${zegoId.substring(20)}';
    }
    if (supabaseUid == null) return;

    _profileLoadsInFlight.add(zegoId);
    _supabaseService.getUserProfile(supabaseUid).then((user) {
      if (!mounted) return;
      setState(() {
        _profileByZegoId[zegoId] = user;
        _profileLoadsInFlight.remove(zegoId);
      });
    }).catchError((_) {
      if (!mounted) return;
      _profileLoadsInFlight.remove(zegoId);
    });
  }

  @override
  void initState() {
    super.initState();
    _bootstrapSignaling();
    _checkPermissions();
    _loadCurrentUser();
  }

  /// Installs the signaling plugin, initializes the ZIM SDK, and connects the
  /// user — *before* the prebuilt widget mounts. We call `connectUser` on the
  /// plugin directly (instead of the bool-returning wrapper `login`) so the
  /// actual ZIM error code surfaces — that tells us whether ZIM is disabled
  /// on the project, the appSign is wrong, or it's a network issue.
  Future<void> _bootstrapSignaling() async {
    try {
      ZegoUIKit().installPlugins([ZegoUIKitSignalingPlugin()]);
      await ZegoUIKitSignalingPlugin().init(
        appID: ZegoConfig.appId,
        appSign: ZegoConfig.appSign,
      );
      final result = await ZegoUIKitSignalingPlugin().connectUser(
        id: _zegoUid(widget.userId),
        name: widget.userName,
      );
      if (!mounted) return;

      if (result.error == null) {
        setState(() => _signalingReady = true);
        return;
      }

      // ZIM rejected the login. Pull out the platform error code so we can
      // tell the user (and ourselves) exactly what's wrong.
      final err = result.error;
      String code = '';
      String message = err.toString();
      if (err is PlatformException) {
        code = err.code;
        message = err.message ?? err.toString();
      }

      String hint;
      switch (code) {
        case '6000001': // app id error
        case '6000002':
          hint = 'The ZegoCloud appID is invalid or does not match the project. '
              'Double-check ZegoConfig.appId in lib/screens/audio/live_room_screen.dart.';
          break;
        case '6000003': // appSign error
          hint = 'The ZegoCloud appSign is invalid. Copy the appSign from '
              'console.zegocloud.com → your project → Project Information.';
          break;
        case '6000004': // ZIM service not activated
        case '6000005':
          hint = 'In-room Messaging (ZIM) is NOT enabled on your ZegoCloud '
              'project. Open console.zegocloud.com → your project → Service '
              'and enable "In-room Messaging" (free tier is fine).';
          break;
        case '6000037': // login token expired
        case '6000038':
          hint = 'The login token has expired. The project may be configured '
              'to require token auth instead of appSign.';
          break;
        default:
          hint = 'Open console.zegocloud.com → your project → Service and '
              'verify both "Voice/Video Call" and "In-room Messaging (ZIM)" '
              'are enabled. The error code above is from ZIM\'s SDK.';
      }

      setState(() => _signalingError =
          'Live signaling rejected the connection.\n\n'
          'Error code: ${code.isEmpty ? 'unknown' : code}\n'
          'Reason: $message\n\n$hint');
    } catch (e) {
      if (!mounted) return;
      setState(() => _signalingError =
          'Live signaling failed to start: $e\n\n'
          'If this keeps happening, verify In-room Messaging (ZIM) is enabled '
          'on the ZegoCloud project (console.zegocloud.com → your project → Service).');
    }
  }

  Future<void> _loadCurrentUser() async {
    final user = await _supabaseService.getUserProfile(widget.userId);
    if (!mounted) return;
    setState(() {
      _myRole = user?.role ?? 'writer';
      // Moderators get every in-room admin power (stage management,
      // force-end flow, host moderation panel).
      _isAppAdmin = user?.role == 'admin' || user?.isModerator == true;
    });
    // Details-visibility fix (revision 5): an app admin entering someone
    // else's room via NORMAL entry must appear in the room's Details list
    // too — not only the admin who started the room. adminJoinRoom adds the
    // uid to room.participants with role 'admin'; hosts/co-hosts are
    // already tracked separately. It never force-starts a scheduled room.
    if (_isAppAdmin && !widget.isHost) {
      try {
        await _supabaseService.adminJoinRoom(widget.roomId);
      } catch (_) {}
    }
  }


  // ── Seat management ───────────────────────────────────────────────────────

  /// Tracks an in-flight seat attempt so we never have two overlapping takes.
  bool _takingSeat = false;

  /// True once a seat-take attempt has been scheduled at least once. Prevents
  /// the build from kicking off a fresh attempt sequence on every emission.
  bool _seatTakeScheduled = false;

  /// Schedules a seat-take with retries. Zego's `Logined` state-change event
  /// fires *before* the internal signaling session is authenticated, so any
  /// `take()` called immediately gets "user is not logged in yet". We wait
  /// briefly, then retry with backoff up to 8 attempts before giving up
  /// silently. Idempotent — calling multiple times is harmless.
  void _scheduleSeatTake({required bool isAdminSeat}) {
    if (_seatTakeScheduled || _hasTakenSeat) return;
    _seatTakeScheduled = true;
    _attemptSeatTake(isAdminSeat: isAdminSeat, attempt: 0);
  }

  Future<void> _attemptSeatTake({required bool isAdminSeat, required int attempt}) async {
    if (!mounted || _hasTakenSeat) return;
    if (_takingSeat) return;
    _takingSeat = true;

    // Wait long enough for the prebuilt's initial room-attribute batch (avatar
    // + in-room attribute setup) to fully settle. While that batch is in flight
    // the seat manager is in "batching" state and silently drops every take.
    // 2.5 s is the empirical floor on real devices; below that the very first
    // take always lands while the avatar set is still pending.
    await Future.delayed(const Duration(milliseconds: 2500));

    // Revision 5 — LEDGER-BACKED seat assignment.
    //
    // The old loop blindly tried seat after seat with Zego take(). That raced
    // the room-attribute sync: while the local seat snapshot was still empty a
    // take() "succeeded" on an ALREADY-OCCUPIED seat — two users on one seat,
    // the existing participant's voice disrupted. Now the Supabase seat
    // ledger hands out each seat ATOMICALLY (unique constraints + retry), so
    // two devices joining at the same instant can never receive the same
    // index. Zego take() merely acts on the assigned index; if Zego still
    // refuses it 3 times the claim is released and a different seat claimed.
    // Full stage ⇒ graceful "all seats taken" (listener stays, nobody
    // existing is overwritten or unmuted).
    for (int i = 0; mounted && !_hasTakenSeat && i < 60; i++) {
      try {
        // 1) Claim a seat index from the authoritative ledger (idempotent —
        //    a user who already holds one gets the SAME seat back).
        if (_claimedSeatIndex == null) {
          final int claimed;
          if (widget.isHost) {
            // Host always owns seat 0. Ledger registration blocks speakers
            // from ever being assigned the host seat.
            claimed = await _supabaseService.claimVoiceRoomSeat(
                widget.roomId, from: 0, to: 0);
          } else if (_isAppAdmin && isAdminSeat) {
            // Admin on stage: preferred seat 1, falls back through 2-10.
            claimed = await _supabaseService.claimVoiceRoomSeat(
                widget.roomId, from: 1, to: 10);
          } else {
            // Approved speakers: first free seat 2-9; seat 10 is the
            // overflow "11th seat".
            claimed = await _supabaseService.claimVoiceRoomSeat(
                widget.roomId, from: 2, to: 10);
          }

          if (claimed == -1) {
            // Stage is FULL. Stay a listener — never overwrite anybody.
            if (!_roomFullNotified && mounted) {
              _roomFullNotified = true;
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text(
                    "All speaker seats are taken right now — you're still in the room as a listener."),
                behavior: SnackBarBehavior.floating,
              ));
            }
            break;
          }
          _claimedSeatIndex = claimed;
          _sameSeatAttempts = 0;
        }

        // 2) Take the assigned seat in Zego. Force only where the host seat
        //    is involved (the host MUST always get seat 0); everyone else
        //    takes politely so an occupied seat can never be stolen.
        final idx = _claimedSeatIndex!;
        final ok = await controller.seat.audience
            .take(idx, isForce: widget.isHost);

        if (ok) {
          _hasTakenSeat = true;
          if (mounted) setState(() {});
          if (!widget.isHost && !_isAppAdmin) {
            ZegoUIKit().turnMicrophoneOn(false); // Speakers join muted.
          }
          break;
        }

        // 3) Zego refused the assigned seat — usually a stale attribute
        //    snapshot or a locked seat. Retry the same seat a few times
        //    before releasing the claim and picking a different one.
        _sameSeatAttempts++;
        if (_sameSeatAttempts >= 3) {
          await _supabaseService.releaseVoiceRoomSeat(widget.roomId);
          _claimedSeatIndex = null;
          _sameSeatAttempts = 0;
        }
      } catch (_) {
        // Suppress transient Zego signaling errors and retry.
      }

      await Future.delayed(const Duration(milliseconds: 500));
    }

    _takingSeat = false;
    _seatTakeScheduled = false;
  }

  @override
  void dispose() {
    _roomGiftsCh?.unsubscribe();
    _pinsChannel?.unsubscribe();
    VoiceBgmService.instance.handleRoomClosed();
    // Revision 5 — background keep-alive + seat release. The room session
    // ends here, so the OS-level foreground service must go down with it and
    // our ledger claim must free the seat for the next participant.
    if (_keepAliveStarted) {
      _keepAliveStarted = false;
      CallKeepAlive.stopRoom();
    }
    _supabaseService.releaseVoiceRoomSeat(widget.roomId);
    super.dispose();
  }

  // ── Gifts (audio voice rooms) ─────────────────────────────────────────────

  /// Subscribes once to the room's realtime gift stream. Every client in the
  /// room receives these inserts, so everyone sees the same animation.
  void _subscribeGifts(LiveRoomModel room) {
    if (_giftsSubscribed) return;
    _giftsSubscribed = true;
    _roomGiftsCh =
        LiveService.instance.subscribeRoomGifts(room.id, _onGiftEvent);
  }

  void _onGiftEvent(RoomGiftEvent e) {
    final now = DateTime.now();
    var combo = 1;
    if (_lastVoiceGift != null &&
        _lastVoiceGift!.senderName == e.senderName &&
        _lastVoiceGift!.emoji == e.giftEmoji &&
        now.difference(_lastVoiceGiftAt).inMilliseconds < 2500) {
      combo = _lastVoiceGift!.combo + 1;
    }
    _lastVoiceGift = LiveGiftEvent(
      senderName: e.senderName,
      senderImage: e.senderImage,
      recipientName: e.recipientName,
      emoji: e.giftEmoji,
      giftName: e.giftName,
      animation: e.animation,
      coins: e.coins,
      combo: combo,
    );
    _lastVoiceGiftAt = now;
    _giftOverlayKey.currentState?.show(_lastVoiceGift!);
  }

  Future<void> _openGiftSheet(LiveRoomModel room) async {
    // Everyone on stage can receive a gift: host, co-host and speakers.
    // Each one is offered as a pickable card so the sender chooses exactly
    // WHO the gift goes to.
    final stageUids = <String>{
      if (room.hostUid.isNotEmpty) room.hostUid,
      if (room.coHostUid != null && room.coHostUid!.isNotEmpty) room.coHostUid!,
      ...room.participants.where((p) {
        final r = room.roles[p];
        return r == 'speaker' || r == 'host' || r == 'co-host';
      }),
    }..remove(widget.userId);
    if (stageUids.isEmpty) {
      // The presser is the only person on stage — explain that a receiver
      // is needed (the host themselves cannot receive their own gift).
      final iAmOnStage = room.hostUid == widget.userId ||
          room.coHostUid == widget.userId ||
          room.roles[widget.userId] == 'speaker';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(iAmOnStage
              ? "You're the only one on stage right now — a gift needs someone else on stage to receive it."
              : 'No one is on stage to receive a gift yet.'),
          behavior: SnackBarBehavior.floating));
      return;
    }
    final recipients = <LiveHost>[];
    for (final uid in stageUids) {
      final u = await _userFor(uid);
      final role = uid == room.hostUid
          ? 'Host'
          : uid == room.coHostUid
              ? 'Co-host'
              : (room.roles[uid] == 'speaker' ? 'Speaker' : 'Guest');
      recipients.add(LiveHost(
        sessionId: room.id,
        uid: uid,
        name: u?.name ?? room.hostName,
        image: u?.profileImageUrl,
        isMain: uid == room.hostUid,
        micOn: true,
        streamId: '',
        joinedAt: DateTime.now(),
        roleLabel: role,
      ));
    }
    // Main host first, then co-host, then speakers — the order the sender
    // sees in the picker.
    recipients.sort((a, b) {
      int rank(LiveHost h) => h.isMain ? 0 : (h.roleLabel == 'Co-host' ? 1 : 2);
      return rank(a).compareTo(rank(b));
    });
    final (_, spendable) = await CoinService.instance.loadSpendableWallet();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => LiveGiftSheet(
        voiceRoomId: room.id,
        recipients: recipients,
        initialBalance: spendable,
      ),
    );
  }

  // ── Background music (hosts + co-hosts) ───────────────────────────────────

  Future<void> _openBgmSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const LiveBgmSheet(),
    );
  }

  // ── Paid entry gate ───────────────────────────────────────────────────────

  /// Runs once per entry. Free rooms pass through; paid rooms charge the
  /// listener's coin wallet via the server RPC (never double-charges — the
  /// server records one payment per room per user, so rejoining is free).
  Future<void> _ensureEntryPaid(LiveRoomModel room) async {
    if (_entryGateDone) return;
    _entryGateDone = true;
    if (room.entryFeeCoins <= 0) return;
    if (_amStageHost(room) ||
        room.invitedFollowers.contains(widget.userId)) {
      return;
    }
    final (charged, err) = await LiveService.instance.joinVoiceRoom(room.id);
    if (!mounted) return;
    if (charged == null) {
      // Payment rejected — typically "Not enough coins" from the wallet.
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: Text('Paid room',
              style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
          content: Text(
            '${room.title} charges ${room.entryFeeCoins} coins to enter.\n\n'
            '${err ?? 'Entry payment failed.'}',
            style: GoogleFonts.dmSans(fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('Leave',
                  style: GoogleFonts.dmSans(color: Colors.redAccent)),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                GoldScreen.show(context);
              },
              child: Text('Top up',
                  style: GoogleFonts.dmSans(
                      color: AppConstants.goldColor,
                      fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
      if (mounted) Navigator.of(context).pop(); // leave the room
      return;
    }
    if (charged > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Welcome! Entry fee of $charged coins paid.'),
        backgroundColor: AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  Future<void> _checkPermissions() async {
    // MicDiag: log the exact OS permission state at room entry so devices
    // where the mic "never turns on" are diagnosable afterwards.
    try {
      final status = await ph.Permission.microphone.status;
      debugPrint('MicDiag: room entry — OS permission=$status');
    } catch (_) {}
    // Shabdika 2.0: iOS-safe mic gate (see utils/mic_permission.dart).
    final ok = await ensureMicPermission(context: context, feature: 'live rooms');
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                "Microphone permission is required for live rooms.")),
      );
    }
  }

  /// Toggles the mic with a permission gate + diagnostic logging.
  ///
  /// WHY: on some devices the mic "never turns on". The two real causes are
  /// (a) the OS microphone permission is denied/revoked, (b) the audio
  /// publish silently failing (usually a weak network). This helper logs
  /// both signals — exact permission status and the mic state 1.5s after
  /// the request — and, when the permission is off, blocks the SDK call and
  /// opens a dialog pointing to Settings instead of leaving a dead toggle.
  ///
  /// NOTE: in the happy path (permission already granted at room entry) we
  /// only read `.status` — we never call request() again, per the iOS caveat
  /// documented above (a redundant request can report restricted/limited).
  Future<void> _toggleMicWithDiag(bool turnOn) async {
    final micNotifier =
        ZegoUIKit().getMicrophoneStateNotifier(_zegoUid(widget.userId));
    debugPrint('MicDiag: toggle → on=$turnOn, state-before=${micNotifier.value}');

    if (turnOn) {
      final status = await ph.Permission.microphone.status;
      debugPrint('MicDiag: unmute — OS permission=$status');
      if (!status.isGranted && !status.isLimited) {
        // Permission lost since room entry (revoked, OS cleanup…). One
        // polite re-request, then a Settings dialog if still denied.
        final granted = await ph.Permission.microphone.request();
        debugPrint('MicDiag: re-request → $granted');
        if (!granted.isGranted && !granted.isLimited) {
          if (!mounted) return;
          _showMicPermissionDialog();
          return; // never call the SDK with a denied mic — that is the
                  // classic "toggle does nothing" case.
        }
      }
    }

    ZegoUIKit().turnMicrophoneOn(turnOn);

    // Verify the device actually switched. A mismatch means the SDK refused
    // the change — almost always a publish failure (weak network) or the OS
    // blocking the mic mid-session.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted) return;
    final after = micNotifier.value;
    debugPrint('MicDiag: requested-on=$turnOn, state-after-1.5s=$after');
    if (turnOn && !after) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              "Mic won't turn on. If your internet is stable, allow Microphone for Shabdika in Settings and rejoin."),
          behavior: SnackBarBehavior.floating));
    }
  }

  void _showMicPermissionDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Microphone is off'),
        content: const Text(
            'Shabdika cannot use your mic because the permission is turned '
            'off on this device.\n\nTo fix it: Settings → Apps → Shabdika → '
            'Permissions → Microphone → Allow, then rejoin the room.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                ph.openAppSettings();
              },
              child: const Text('Open Settings')),
        ],
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Show signaling failure banner if ZIM init/login broke. This is the only
    // way users see actionable info instead of an empty stage and silent retries.
    if (_signalingError != null) return _buildSignalingErrorView();

    return StreamBuilder<LiveRoomModel?>(
      stream: _supabaseService.getLiveRoomStream(widget.roomId),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
          return const Scaffold(
              body: Center(child: CircularProgressIndicator()));
        }

        final room = snapshot.data;
        if (room == null) {
          return const Scaffold(
              body: Center(child: CircularProgressIndicator()));
        }

        // Approval gate: every user (except host and app admins) must request
        // to join and be accepted before entering the live room.
        final isApproved = widget.isHost ||
            _isAppAdmin ||
            room.participants.contains(widget.userId);
        if (!isApproved) {
          return _buildLobby(room);
        }

        // Hold the prebuilt widget back until ZIM is fully connected.
        if (!_signalingReady) {
          return const Scaffold(
            backgroundColor: Colors.black,
            body: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(color: Colors.white),
                  SizedBox(height: 16),
                  Text("Connecting to the live room...",
                      style: TextStyle(color: Colors.white70)),
                ],
              ),
            ),
          );
        }

        return _buildLiveRoomContent(room);
      },
    );
  }

  Widget _buildSignalingErrorView() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.wifi_tethering_error_rounded,
                  color: Colors.redAccent, size: 56),
              const SizedBox(height: 16),
              Text("Live signaling unavailable",
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Text(_signalingError ?? '',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(color: Colors.white70, height: 1.45)),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: () {
                  setState(() {
                    _signalingError = null;
                    _signalingReady = false;
                  });
                  _bootstrapSignaling();
                },
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14)),
                child: const Text("Retry"),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Go back",
                    style: TextStyle(color: Colors.white60)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Live room content (Zego + sidebar) ───────────────────────────────────

  Widget _buildLiveRoomContent(LiveRoomModel room) {
    // Revision 5 — keep the freshest snapshot handy for chat taps / pin
    // actions (they map Zego IDs back to Supabase UIDs through it).
    _activeRoom = room;
    final isHost = room.hostUid == widget.userId;

    // Room is not live:
    //  - SCHEDULED room (scheduled_at set): it NEVER auto-starts. The host
    //    sees a lobby with an explicit "Start now" button; listeners see a
    //    waiting screen ("postponed — waiting for host" once the time has
    //    passed). The Zego room only mounts once the host goes live, so no
    //    minutes are wasted while everyone waits.
    //  - ENDED room (no scheduled_at): host may restart the session (revive),
    //    everyone else is returned to the feed.
    if (!room.isLive) {
      // If the host just pressed End Room, don't revive — let them leave.
      if (_isEndingRoom) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            Navigator.pushNamedAndRemoveUntil(context, '/main', (route) => false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text("The session has been ended by the host."),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        });
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (room.scheduledAt != null) {
        return _ScheduledLobby(
          room: room,
          isHost: isHost,
          onStart: () {
            // Also clears scheduled_at so a scheduled room that has gone
            // live never shows as "Upcoming" again.
            _supabaseService.goLiveFromSchedule(widget.roomId);
          },
        );
      }
      if (isHost) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _supabaseService.goLiveFromSchedule(widget.roomId);
          }
        });
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          // Always land on home feed regardless of how deep the navigation stack
          // is (live explore → entry → room can be 3+ levels). Clears the stack
          // and pushes /main so audience and host both end up on the feed.
          Navigator.pushNamedAndRemoveUntil(context, '/main', (route) => false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("The session has been ended by the host."),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      });
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // Reactive seat-taking: ensures the right seat is occupied even if the
    // Zego state-changed event was missed (e.g. on hot-reload, reconnect, or
    // a listener getting promoted to speaker after the room is already loaded).
    final myRoleHere = room.roles[widget.userId];

    // PRD §12: an app admin who did not create this room (and is not its
    // co-host) chooses Stage vs Audience via the entry prompt instead of
    // being auto-assigned the stage. Until they answer, no seat is taken
    // on their behalf.
    final isAdminVisitor =
        _isAppAdmin && !isHost && room.coHostUid != widget.userId;
    final shouldOccupyHostSeat = isHost ||
        room.coHostUid == widget.userId ||
        (isAdminVisitor && _adminStageChoice == true);
    final shouldOccupySpeakerSeat =
        !shouldOccupyHostSeat && !isAdminVisitor && myRoleHere == 'speaker';

    // Admin entry prompt: fired once per entry via post-frame so it never
    // interrupts the build. Dismissal defaults to the Audience Area.
    if (isAdminVisitor && !_adminPromptShown && _adminStageChoice == null) {
      _adminPromptShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showAdminEntryPrompt();
      });
    }
    if (shouldOccupyHostSeat && !_hasTakenSeat) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scheduleSeatTake(isAdminSeat: true);
      });
    } else if (shouldOccupySpeakerSeat && !_hasTakenSeat) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scheduleSeatTake(isAdminSeat: false);
      });
    }
    final shouldOccupySeat = shouldOccupyHostSeat || shouldOccupySpeakerSeat;

    // If admin demoted a speaker (role flipped to 'listener' or below), release
    // the seat so they go back to the audience and have to re-request to speak.
    if (!shouldOccupySeat && _hasTakenSeat && !isHost && !_isAppAdmin) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        try {
          ZegoUIKit().turnMicrophoneOn(false);
          await controller.seat.speaker.leave(showDialog: false);
          if (mounted) setState(() => _hasTakenSeat = false);
        } catch (_) {}
      });
    }

    // Shabdika 3.0 — gifts stream + paid-entry gate (both once per entry).
    _subscribeGifts(room);
    _subscribePins(room);
    if (!_entryGateDone) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureEntryPaid(room);
      });
    }

    // Revision 5 — background keep-alive. Holds an Android microphone-type
    // foreground service ("Voice room active") while this room is mounted so
    // the OS never silences the mic / kills the session when the app is
    // minimised or the screen locks. iOS keeps audio alive via the existing
    // UIBackgroundModes=audio entitlement. Started/stopped with the room.
    if (!_keepAliveStarted) {
      _keepAliveStarted = true;
      CallKeepAlive.startRoom();
    }

    return Scaffold(
      backgroundColor: AppColors.of(context).bg,
      body: SafeArea(
        child: Stack(
          children: [
            ZegoUIKitPrebuiltLiveAudioRoom(
              appID: ZegoConfig.appId,
              appSign: ZegoConfig.appSign,
              // ZIM caps user IDs at 32 chars; Supabase UUIDs are 36. Strip
              // dashes so RTC + signaling agree on the same ID per user.
              userID: _zegoUid(widget.userId),
              userName: widget.userName,
              roomID: widget.roomId,
              config: (widget.isHost
                      ? ZegoUIKitPrebuiltLiveAudioRoomConfig.host()
                      : ZegoUIKitPrebuiltLiveAudioRoomConfig.audience())
                ..bottomMenuBar.hostButtons = []
                ..bottomMenuBar.speakerButtons = []
                ..bottomMenuBar.audienceButtons = []
                ..bottomMenuBar.showInRoomMessageButton = true
                ..topMenuBar.buttons = []
                ..background = _buildRoomBackground()
                // Revision 5 — custom chat bubbles: tap a comment to open the
                // sender's profile, long-press for actions, pinned comments
                // wear a gold badge (see _buildChatItem below).
                ..inRoomMessage.itemBuilder = _buildChatItem
                ..inRoomMessage.backgroundColor = Colors.black.withValues(alpha: 0.05)
                // Revision 6 — give the chat list a FIXED zone of its own so
                // comments can never climb into the floating Gift / Music
                // buttons above it: the list is capped at 200dp and anchored
                // 10dp from the left edge (aligned with the buttons). The
                // buttons sit ABOVE this capped zone (bottom: 356), so no
                // comment can ever render under/over them again.
                ..inRoomMessage.height = 200
                ..inRoomMessage.bottomLeft = const Offset(10, 6)
                // 11 seats: 1 + 3 + 3 + 3 + 1
                // Seat 0  = Host (top center)
                // Seats 1-9 = regular speaker seats
                // Seat 10 = overflow "11th seat" (bottom center, mirrors seat 0)
                // Keeping each row at ≤3 seats prevents the rightmost seat from
                // sliding under the sidebar panel on narrow phones.
                ..seat.layout.rowConfigs = [
                  ZegoLiveAudioRoomLayoutRowConfig(count: 1, alignment: ZegoLiveAudioRoomLayoutAlignment.center), // Seat 0  — Host
                  ZegoLiveAudioRoomLayoutRowConfig(count: 3, alignment: ZegoLiveAudioRoomLayoutAlignment.center), // Seats 1-3
                  ZegoLiveAudioRoomLayoutRowConfig(count: 3, alignment: ZegoLiveAudioRoomLayoutAlignment.center), // Seats 4-6
                  ZegoLiveAudioRoomLayoutRowConfig(count: 3, alignment: ZegoLiveAudioRoomLayoutAlignment.center), // Seats 7-9
                  ZegoLiveAudioRoomLayoutRowConfig(count: 1, alignment: ZegoLiveAudioRoomLayoutAlignment.center), // Seat 10 — overflow (bottom center)
                ]
                // -1 disables the prebuilt's automatic seat-take. The prebuilt
                // tries to auto-take seat 0 for host while its own avatar
                // attribute set is still in flight, which puts the seat
                // manager in "batching" state and silently drops the take.
                // We drive every seat-take from _attemptSeatTake instead,
                // after waiting for that batch to settle.
                ..seat.takeIndexWhenJoining = -1
                // Default in host() is true, which LOCKS every seat — that's
                // why approved speakers couldn't occupy any seat. Open them.
                ..seat.closeWhenJoining = false
                ..seat.avatarBuilder = (context, size, user, extraInfo) {
                   // Empty seat — return an empty container.
                   // IMPORTANT: Do NOT return null, as that spams (null) is null logs in Zego.
                   if (user == null || user.id.isEmpty) return const SizedBox.shrink();

                   // Resolve the avatar image URL.
                   // - Local user: use the freshest URL from AuthService so a
                   //   profile-pic change reflects instantly.
                   // - Remote user: look up the cached Supabase profile by
                   //   their Zego ID, kicking off a background fetch the
                   //   first time we see them. On resolve, setState rebuilds
                   //   this and the seat picks up the photo automatically.
                   final isLocal = user.id == _zegoUid(widget.userId);
                   String? imageUrl;
                   if (isLocal) {
                     imageUrl = AuthService.instance.currentProfile?.profileImageUrl;
                   } else {
                     final cached = _profileByZegoId[user.id];
                     imageUrl = cached?.profileImageUrl;
                     if (cached == null) {
                       // Kick off async fetch outside this synchronous build.
                       WidgetsBinding.instance.addPostFrameCallback((_) {
                         _ensureProfileForZegoId(user.id, room);
                       });
                     }
                   }

                   return Stack(
                     alignment: Alignment.center,
                     children: [
                       // Focus Effect / Sound Wave
                       if (extraInfo['isTalking'] ?? false)
                        Container(
                          width: size.width * 1.1,
                          height: size.height * 1.1,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: AppConstants.goldColor, width: 3),
                            boxShadow: [
                              BoxShadow(color: AppConstants.goldColor.withOpacity(0.4), blurRadius: 10, spreadRadius: 4)
                            ],
                          ),
                        ),
                       UserAvatar(
                         name: user.name,
                         imageUrl: imageUrl,
                         radius: size.width / 2,
                       ),
                     ],
                   );
                },
              events: ZegoUIKitPrebuiltLiveAudioRoomEvents(
                onLeaveConfirmation: _onLeaveConfirmation,
                room: ZegoLiveAudioRoomRoomEvents(
                  onStateChanged: (ZegoUIKitRoomState state) {
                    if (state.reason == ZegoRoomStateChangedReason.Logined) {
                      // Drive the take ourselves for everyone — the prebuilt's
                      // own auto-take races the avatar-attribute batch and
                      // silently fails. _attemptSeatTake waits for that batch
                      // to settle, then takes the right seat per role.
                      // PRD §12: an admin visiting someone else's room only
                      // takes the stage after picking it in the entry prompt.
                      final adminStageDecided = _isAppAdmin &&
                          (!isAdminVisitor || _adminStageChoice == true);
                      if (widget.isHost || adminStageDecided) {
                        _scheduleSeatTake(isAdminSeat: true);
                      } else if (!isAdminVisitor &&
                          room.participants.contains(widget.userId)) {
                        _scheduleSeatTake(isAdminSeat: false);
                      }
                    } else if (state.reason == ZegoRoomStateChangedReason.Logout ||
                               state.reason == ZegoRoomStateChangedReason.KickOut) {
                      _seatTakeScheduled = false;
                    }
                  },
                ),
              ),
            ),
            _buildSidebarOverlay(),
            // Shabdika 3.0 — gift animations rail (above the message bar) +
            // floating gift and background-music buttons (LEFT edge — the
            // right column is reserved for Leave / End Room / mic / invite /
            // hands / details, and the two stacks used to collide on short
            // screens).
            Positioned.fill(
              child: LiveGiftOverlay(
                key: _giftOverlayKey,
                overlayPositionBuilder: () => 230,
              ),
            ),
            // Revision 5 — pinned-comment banner. EVERY member of the room
            // sees it (realtime), right under the top edge where the seats
            // never reach. The ✕ is only visible to room managers.
            if (_pinnedComment != null)
              Positioned(top: 8, left: 60, right: 72, child: _buildPinnedBanner()),
            // Revision 6 — the Gift / Music stack now floats ABOVE the
            // capped chat-message zone (chat list: bottomBar ~130dp + 200dp
            // cap ≈ 330dp → buttons start at 356dp with a clean gap).
            // Comments scroll INSIDE their own capped area and can never
            // overflow onto these buttons.
            Positioned(
              left: 10,
              bottom: 356,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildGiftFab(room),
                  if (_amStageHost(room)) ...[
                    const SizedBox(height: 10),
                    _buildBgmFab(),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Revision 5 — pinned comments + chat interactions ──────────────────────

  /// Subscribes once to the room's pinned-comment stream (INSERT = pin,
  /// DELETE = unpin). Also hydrates the existing pin (rejoin case) — after
  /// the realtime channel is live, a one-shot fetch fills the current pin.
  void _subscribePins(LiveRoomModel room) {
    if (_pinsSubscribed) return;
    _pinsSubscribed = true;
    _pinsChannel = _supabaseService.subscribeVoiceRoomPins(
      roomId: room.id,
      onPinChanged: (pin) {
        if (!mounted) return;
        setState(() => _pinnedComment = pin);
      },
    );
    _supabaseService.getPinnedVoiceRoomComment(room.id).then((pin) {
      if (!mounted) return;
      setState(() => _pinnedComment = pin);
    });
  }

  /// Maps a dash-stripped Zego user ID back to the full Supabase UUID.
  /// Exact match against host/participants first (authoritative), then the
  /// UUID reconstruction fallback that _ensureProfileForZegoId already uses.
  String? _supabaseUidForZegoId(String zegoId, LiveRoomModel room) {
    for (final uid in [room.hostUid, room.coHostUid ?? '', ...room.participants]) {
      if (uid.isNotEmpty && _zegoUid(uid) == zegoId) return uid;
    }
    if (zegoId.length == 32) {
      return '${zegoId.substring(0, 8)}-${zegoId.substring(8, 12)}'
          '-${zegoId.substring(12, 16)}-${zegoId.substring(16, 20)}'
          '-${zegoId.substring(20)}';
    }
    return null;
  }

  /// Chat bubble shown for every in-room message (custom builder installed
  /// via `config.inRoomMessage.itemBuilder`).
  ///
  ///   • tap                → open the sender's profile
  ///   • long-press         → actions (open profile; managers: pin / unpin)
  ///   • the pinned message → gold pin badge next to the sender name
  Widget _buildChatItem(
      BuildContext context, ZegoInRoomMessage message, Map<String, dynamic> extraInfo) {
    final room = _activeRoom;
    final isLocalSender = message.user.id == _zegoUid(widget.userId);
    final isPinned = _pinnedComment != null &&
        _pinnedComment!['message_id']?.toString() == message.messageID;

    // Resolve the sender's profile for avatar + username (sync cache; async
    // hydration rebuilds — same pattern the seat avatar builder uses).
    UserModel? sender;
    String? supabaseUid;
    if (room != null) {
      supabaseUid = _supabaseUidForZegoId(message.user.id, room);
      if (supabaseUid != null) {
        sender = _profileByZegoId[message.user.id];
        if (sender == null) {
          final fut = _userFor(supabaseUid);
          fut.then((u) {
            if (!mounted) return;
            setState(() => _profileByZegoId[message.user.id] = u);
          });
        }
      }
    }
    // Hydration also matters for the PIN action below (sender image/name).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (room != null) _ensureProfileForZegoId(message.user.id, room);
    });

    final senderName =
        sender?.name.isNotEmpty == true ? sender!.name : message.user.name;
    final senderImage = sender?.profileImageUrl;

    return GestureDetector(
      onTap: () => _openChatProfile(message, room),
      onLongPress: () => _showChatActions(message, room),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 2),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: isPinned
              ? AppConstants.goldColor.withValues(alpha: 0.12)
              : Colors.black.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(14),
          border: isPinned
              ? Border.all(color: AppConstants.goldColor.withValues(alpha: 0.5), width: 1)
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            UserAvatar(
              name: senderName,
              imageUrl: senderImage,
              radius: 11,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: RichText(
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                text: TextSpan(
                  style: GoogleFonts.dmSans(fontSize: 12.5, color: Colors.white),
                  children: [
                    TextSpan(
                      text: isLocalSender ? 'You' : senderName,
                      style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: isPinned
                            ? AppConstants.goldColor
                            : Colors.white.withValues(alpha: 0.75),
                      ),
                    ),
                    if (isPinned) ...[
                      const WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: EdgeInsets.only(left: 4, right: 2),
                          child: Icon(Icons.push_pin_rounded,
                              size: 11, color: AppConstants.goldColor),
                        ),
                      ),
                    ],
                    const TextSpan(text: '  '),
                    TextSpan(text: message.message),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Tap on a chat comment → the sender's profile opens (requirement 1.2).
  Future<void> _openChatProfile(
      ZegoInRoomMessage message, LiveRoomModel? room) async {
    if (room == null) return;
    final uid = _supabaseUidForZegoId(message.user.id, room);
    if (uid == null || !mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ProfileScreen(uid: uid)),
    );
  }

  /// Long-press a chat comment → actions sheet. Managers (host / co-host /
  /// platform admin) get the Pin / Unpin actions here.
  Future<void> _showChatActions(
      ZegoInRoomMessage message, LiveRoomModel? room) async {
    if (room == null || !mounted) return;
    final canModerate = _amStageHost(room) || _isAppAdmin;
    final senderUid = _supabaseUidForZegoId(message.user.id, room);
    final cached = _profileByZegoId[message.user.id];
    final senderName = cached?.name.isNotEmpty == true
        ? cached!.name
        : message.user.name;
    final isPinned = _pinnedComment != null &&
        _pinnedComment!['message_id']?.toString() == message.messageID;
    final col = AppColors.of(context);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                      color: col.border, borderRadius: BorderRadius.circular(2))),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    UserAvatar(
                        name: senderName,
                        imageUrl: cached?.profileImageUrl,
                        radius: 16),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(senderName,
                          style: GoogleFonts.dmSans(
                              fontWeight: FontWeight.w800, fontSize: 15)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              // View profile — available to everyone.
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: Text('View profile',
                    style: GoogleFonts.dmSans(fontWeight: FontWeight.w600)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _openChatProfile(message, room);
                },
              ),
              // Pin / unpin — managers only.
              if (canModerate)
                ListTile(
                  leading: Icon(
                    isPinned
                        ? Icons.push_pin_outlined
                        : Icons.push_pin_rounded,
                    color: AppConstants.goldColor,
                  ),
                  title: Text(
                    isPinned ? 'Unpin comment' : 'Pin comment',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.w600,
                        color: AppConstants.goldColor),
                  ),
                  subtitle: Text(
                    isPinned
                        ? 'Remove the pinned banner for everyone'
                        : 'Highlight this comment for the whole room',
                    style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                  ),
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    await _togglePin(message, room,
                        senderUid: senderUid, senderName: senderName);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _togglePin(
    ZegoInRoomMessage message,
    LiveRoomModel room, {
    String? senderUid,
    required String senderName,
  }) async {
    final isPinned = _pinnedComment != null &&
        _pinnedComment!['message_id']?.toString() == message.messageID;
    bool ok;
    if (isPinned) {
      ok = await _supabaseService.unpinVoiceRoomComment(room.id);
    } else {
      final cached = _profileByZegoId[message.user.id];
      ok = await _supabaseService.pinVoiceRoomComment(
        roomId: room.id,
        messageId: message.messageID,
        senderUid: senderUid ?? message.user.id,
        senderName: senderName,
        senderImage: cached?.profileImageUrl,
        message: message.message,
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok
          ? (isPinned ? 'Comment unpinned' : 'Comment pinned for everyone')
          : 'Could not update the pin — only the host, co-host or an admin can pin.'),
      behavior: SnackBarBehavior.floating,
    ));
  }

  /// The gold banner every room member sees while a comment is pinned.
  Widget _buildPinnedBanner() {
    final pin = _pinnedComment!;
    final room = _activeRoom;
    final canModerate = room != null && (_amStageHost(room) || _isAppAdmin);
    final senderName = pin['sender_name']?.toString().isNotEmpty == true
        ? pin['sender_name'].toString()
        : 'Someone';
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: AppConstants.goldColor.withValues(alpha: 0.6), width: 1),
        ),
        child: Row(
          children: [
            const Icon(Icons.push_pin_rounded,
                size: 15, color: AppConstants.goldColor),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('$senderName · pinned by host',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: AppConstants.goldColor)),
                  const SizedBox(height: 1),
                  Text(pin['message']?.toString() ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5,
                          color: Colors.white,
                          height: 1.25)),
                ],
              ),
            ),
            if (canModerate)
              GestureDetector(
                onTap: () async {
                  final room2 = _activeRoom;
                  if (room2 == null) return;
                  await _supabaseService.unpinVoiceRoomComment(room2.id);
                  if (mounted) setState(() => _pinnedComment = null);
                },
                child: const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(Icons.close_rounded,
                      size: 15, color: Colors.white70),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ── Lobby (unauthorized users) ────────────────────────────────────────────

  Widget _buildLobby(LiveRoomModel room) {
    final isPending = room.pendingRequests.contains(widget.userId);
    final isInvited = room.invitedFollowers.contains(widget.userId);
    final speakerCount = room.participants.length;

    return Scaffold(
      backgroundColor: const Color(0xFF1A0A2E),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SizedBox(height: 16),
              // Back button
              Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white70),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              const Spacer(),
              // Host avatar + name — fetched live from profile so the lobby
              // always shows the real name and picture regardless of what's
              // stored (or not stored) in the live_rooms row.
              FutureBuilder<UserModel?>(
                future: _userFor(room.hostUid),
                builder: (ctx, snap) {
                  final hostName = snap.data?.name ?? room.hostName;
                  final hostImage = snap.data?.profileImageUrl ?? room.hostImage;
                  return Column(
                    children: [
                      Stack(
                        alignment: Alignment.bottomRight,
                        children: [
                          Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: AppConstants.goldColor, width: 2.5),
                            ),
                            child: UserAvatar(
                              name: hostName,
                              imageUrl: hostImage,
                              radius: 44,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                              color: AppConstants.goldColor,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.mic_rounded, color: Colors.white, size: 14),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        room.title.isEmpty ? 'Live Room' : room.title,
                        textAlign: TextAlign.center,
                        style: GoogleFonts.playfairDisplay(
                          color: Colors.white,
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Hosted by $hostName',
                        style: GoogleFonts.dmSans(color: Colors.white60, fontSize: 14),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 4),
              Text(
                '$speakerCount on stage',
                style: GoogleFonts.dmSans(color: Colors.white38, fontSize: 13),
              ),
              const SizedBox(height: 48),
              // Action area
              if (isPending) ...[
                const CircularProgressIndicator(color: AppConstants.goldColor),
                const SizedBox(height: 16),
                Text(
                  'Request sent — waiting for host approval…',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(color: Colors.white70, fontSize: 14),
                ),
                const SizedBox(height: 16),
                TextButton(
                  onPressed: () async {
                    await _supabaseService.rejectJoinRequest(widget.roomId, widget.userId);
                    if (mounted) Navigator.pop(context);
                  },
                  child: Text('Cancel Request',
                      style: GoogleFonts.dmSans(color: Colors.redAccent, fontSize: 13)),
                ),
              ] else if (isInvited) ...[
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => _supabaseService.acceptRoomInvitation(widget.roomId),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    child: Text('Accept Invitation',
                        style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                ),
              ] else ...[
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => _supabaseService.requestToJoinRoom(widget.roomId),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    child: Text('Request to Join',
                        style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }

  // ── Admin entry prompt (PRD §12) ──────────────────────────────────────────

  /// Shown to a platform admin entering a room they did not create: pick the
  /// Speaker Stage (hot seat) or stay in the Audience Area as a silent
  /// listener. Dismissing the sheet (backdrop tap, swipe down, back) counts
  /// as Audience — the safe default, as stated in the sheet itself.
  Future<void> _showAdminEntryPrompt() async {
    final choice = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) {
        final col = AppColors.of(sheetContext);
        return Container(
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: col.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  "Where would you like to join?",
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: col.text,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  "You're entering as a platform admin. Dismiss this sheet and "
                  "you'll join the Audience Area (silent listener) by default.",
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(
                    fontSize: 13,
                    color: col.muted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 24),
                _AdminEntryChoiceCard(
                  icon: Icons.mic_rounded,
                  title: "🎤 Speaker Stage (Hot Seat)",
                  subtitle: "Take a seat on stage and join the conversation.",
                  accent: AppConstants.goldColor,
                  onTap: () => Navigator.pop(sheetContext, true),
                ),
                const SizedBox(height: 12),
                _AdminEntryChoiceCard(
                  icon: Icons.hearing_rounded,
                  title: "👂 Audience Area (Silent Listener)",
                  subtitle: "Listen quietly from the audience — mic stays off.",
                  accent: col.ink,
                  onTap: () => Navigator.pop(sheetContext, false),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted) return;
    // Dismissal (null) resolves to Audience — the safe choice.
    final joinStage = choice == true;
    setState(() => _adminStageChoice = joinStage);

    if (joinStage) {
      // Existing admin join-as-speaker path: claim seat 1 (force), fall back
      // to seats 2-9. Idempotent if a seat is already held.
      _scheduleSeatTake(isAdminSeat: true);
    } else {
      // Silent listener: keep the mic firmly off, and if the role-check race
      // already seated us, step back down so the choice is honored.
      ZegoUIKit().turnMicrophoneOn(false);
      if (_hasTakenSeat && !widget.isHost) {
        try {
          await controller.seat.speaker.leave(showDialog: false);
        } catch (_) {}
        if (mounted) setState(() => _hasTakenSeat = false);
      }
    }
  }

  // ── Floating gift & music buttons ─────────────────────────────────────────

  /// Gold gift button — visible to everyone in the room; gifts any user on
  /// stage. Animations render for the whole room via the realtime overlay.
  Widget _buildGiftFab(LiveRoomModel room) {
    return Material(
      color: AppConstants.goldColor,
      shape: const CircleBorder(),
      elevation: 3,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => _openGiftSheet(room),
        child: const Padding(
          padding: EdgeInsets.all(10),
          child: Icon(Icons.card_giftcard_rounded,
              size: 24, color: Color(0xFF3A2500)),
        ),
      ),
    );
  }

  /// Host-only background-music button — gold with an equalizer icon while a
  /// track is playing, so the room can see who is playing music.
  Widget _buildBgmFab() {
    return ValueListenableBuilder<bool>(
      valueListenable: VoiceBgmService.instance.playing,
      builder: (_, playing, __) => Material(
        color: playing
            ? AppConstants.goldColor
            : Colors.white.withValues(alpha: 0.9),
        shape: const CircleBorder(),
        elevation: 3,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: _openBgmSheet,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(
              playing ? Icons.graphic_eq_rounded : Icons.music_note_rounded,
              size: 24,
              color:
                  playing ? const Color(0xFF3A2500) : AppConstants.inkColor,
            ),
          ),
        ),
      ),
    );
  }

  // ── Sidebar overlay ───────────────────────────────────────────────────────

  Widget _buildSidebarOverlay() {
    return StreamBuilder<LiveRoomModel?>(
      stream: _supabaseService.getLiveRoomStream(widget.roomId),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();
        final room = snapshot.data!;
        final isHost = room.hostUid == widget.userId;
        final isCoHost = room.coHostUid == widget.userId;
        final canManageRoom = isHost || isCoHost || _isAppAdmin;
        final myRole = room.roles[widget.userId];

        // Hand raise badge logic: count pendingRequests + speak requests in roles
        int speakRequests = room.roles.values.where((r) => r == 'request_to_speak').length;
        int totalHands = room.pendingRequests.length + speakRequests;

        return Stack(
          children: [
            Positioned(
              right: 16,
              top: 250,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    // Hide Leave only for the host who has not yet promoted a
                    // co-host. Once a co-host exists, the host can step away
                    // and the room keeps running. Audience, app admins, and
                    // co-hosts always see Leave.
                    if (!(isHost &&
                        (room.coHostUid == null || room.coHostUid!.isEmpty))) ...[
                      _buildSidebarButton(
                        icon: Icons.logout_rounded,
                        onTap: () async {
                          final leave = await _onLeaveConfirmation(
                            ZegoLiveAudioRoomLeaveConfirmationEvent(context: context),
                            () async => true,
                          );
                          if (leave && mounted) {
                            Navigator.pushNamedAndRemoveUntil(
                                context, '/main', (route) => false);
                          }
                        },
                        color: Colors.red.withOpacity(0.7),
                        label: "Leave",
                      ),
                      const SizedBox(height: 16),
                    ],

                    if (canManageRoom) ...[
                      _buildSidebarButton(
                        icon: Icons.stop_circle_rounded,
                        onTap: () => _confirmEndRoom(),
                        color: Colors.red.shade700,
                        label: "End Room",
                      ),
                      const SizedBox(height: 16),
                    ],

                    // Mic toggle with multi-stage permission
                    // Use _zegoUid(widget.userId) — getLocalUser().id can be empty
                    // before Zego fully connects, causing the notifier to track the
                    // wrong user and making the button appear non-responsive.
                    ValueListenableBuilder<bool>(
                      valueListenable: ZegoUIKit().getMicrophoneStateNotifier(_zegoUid(widget.userId)),
                      builder: (context, isMicOn, _) {
                        final onStage = room.participants.contains(widget.userId) || isHost || _isAppAdmin;
                        if (!onStage) return const SizedBox.shrink();

                        if (myRole == 'request_to_speak' && !isHost && !_isAppAdmin) {
                          return _buildSidebarButton(
                            icon: Icons.front_hand_rounded,
                            onTap: () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Speak request is pending approval."))),
                            color: Colors.orange,
                            label: "Pending",
                          );
                        }

                        // Muted by host/admin — must request to speak again
                        if (myRole == 'muted' && !isHost && !_isAppAdmin) {
                          return _buildSidebarButton(
                            icon: Icons.mic_off_rounded,
                            onTap: () {
                              showDialog(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text("Request to Speak?"),
                                  content: const Text("You were muted. Request permission to speak again."),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("Cancel")),
                                    TextButton(
                                      onPressed: () {
                                        _supabaseService.requestToSpeak(widget.roomId);
                                        Navigator.pop(ctx);
                                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Request sent!")));
                                      },
                                      child: const Text("Request"),
                                    ),
                                  ],
                                ),
                              );
                            },
                            color: Colors.red.shade400,
                            label: "Muted",
                          );
                        }

                        // Audience on stage but no speak permission yet
                        if (myRole != 'speaker' && !isHost && !_isAppAdmin) {
                          return _buildSidebarButton(
                            icon: Icons.mic_none_rounded,
                            onTap: () {
                              showDialog(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text("Request to Speak?"),
                                  content: const Text("Ask the admin for permission to unmute and speak."),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("Cancel")),
                                    TextButton(
                                      onPressed: () {
                                        _supabaseService.requestToSpeak(widget.roomId);
                                        Navigator.pop(ctx);
                                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Request sent to admin!")));
                                      },
                                      child: const Text("Request"),
                                    ),
                                  ],
                                ),
                              );
                            },
                            color: Colors.white24,
                            label: "Speak?",
                          );
                        }

                        // Authorized to speak (Host, Admin, or Speaker).
                        // Do NOT await Permission.microphone.request() here —
                        // permission was already requested in _checkPermissions()
                        // at initState. Awaiting again on iOS can silently return
                        // 'restricted' or 'limited' making isGranted = false and
                        // the toggle appearing dead. Call turnMicrophoneOn directly.
                        return _buildSidebarButton(
                          icon: isMicOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                          // Gated + logged (MicDiag) so a dead toggle tells us
                          // whether it was permission or a publish failure.
                          onTap: () => _toggleMicWithDiag(!isMicOn),
                          color: isMicOn ? AppConstants.goldColor : Colors.white24,
                          label: isMicOn ? "On" : "Muted",
                        );
                      },
                    ),
                    const SizedBox(height: 16),

                    _buildSidebarButton(
                      icon: Icons.person_add_rounded,
                      onTap: () => _showInviteSheet(room),
                      color: AppConstants.goldColor.withOpacity(0.8),
                      label: "Invite",
                    ),
                    const SizedBox(height: 16),

                    if (canManageRoom)
                      _buildSidebarButton(
                        icon: Icons.pan_tool_rounded,
                        onTap: () => _showRequestsSheet(room),
                        color: Colors.orange.withOpacity(0.8),
                        label: "Hands",
                        badgeCount: totalHands,
                      ),
                    const SizedBox(height: 16),

                    _buildSidebarButton(
                      icon: Icons.info_outline_rounded,
                      onTap: () => _showRoomDetails(room),
                      color: Colors.white24,
                      label: "Details",
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // ── End-room confirmation (co-host / app admin) ───────────────────────────

  // ── End-room reason presets ────────────────────────────────────────────────
  static const List<String> _adminEndReasons = [
    'Inappropriate or abusive language',
    'Hate speech or harassment',
    'Sexual or explicit content',
    'Spam or self-promotion',
    'Misinformation or harmful claims',
    'Off-topic or low-quality discussion',
    'Other community guideline violation',
  ];

  void _confirmEndRoom() {
    final isHost = widget.isHost;
    final isAppAdminEnding = !isHost && _isAppAdmin;

    if (isAppAdminEnding) {
      _showAdminEndRoomFlow();
      return;
    }
    // Co-hosts can End the room but NOT delete it — the room belongs to its
    // host. Hosts get both options.
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          isHost ? "End or delete the room?" : "End this room?",
          style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold),
        ),
        content: Text(
          isHost
              ? "End closes the session for all listeners — you can restart it later.\n\n"
                "Delete permanently removes the room from your library. This cannot be undone."
              : "This will end the live session for everyone. The host can restart it later.",
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text("Cancel")),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              if (mounted) setState(() => _isEndingRoom = true);
              if (mounted) {
                Navigator.pushNamedAndRemoveUntil(context, '/main', (route) => false);
              }
              // Revision 5 — free every seat claim so the next session of
              // this room starts with an empty stage.
              await _supabaseService.releaseAllVoiceRoomSeats(widget.roomId);
              await _supabaseService.endLiveRoom(widget.roomId);
            },
            child: const Text("End",
                style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
          if (isHost)
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                if (mounted) setState(() => _isEndingRoom = true);
                if (mounted) {
                  Navigator.pushNamedAndRemoveUntil(context, '/main', (route) => false);
                }
                await _supabaseService.releaseAllVoiceRoomSeats(widget.roomId);
                await _supabaseService.deleteLiveRoomPermanently(widget.roomId);
              },
              child: const Text("Delete permanently",
                  style: TextStyle(color: Colors.red, fontWeight: FontWeight.w900)),
            ),
        ],
      ),
    );
  }

  /// App admin ending someone else's room: pick a reason, then choose a
  /// moderation action against the host (ignore / warn / suspend / block).
  void _showAdminEndRoomFlow() async {
    String? selectedReason;
    final reason = await showDialog<String?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          title: Text("Why end this room?",
              style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: _adminEndReasons.map((r) => RadioListTile<String>(
                value: r,
                groupValue: selectedReason,
                title: Text(r, style: GoogleFonts.dmSans(fontSize: 14)),
                onChanged: (v) => setSt(() => selectedReason = v),
                dense: true,
                activeColor: AppConstants.goldColor,
              )).toList(),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text("Cancel")),
            TextButton(
              onPressed: selectedReason == null ? null : () => Navigator.pop(ctx, selectedReason),
              child: Text("Continue",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
            ),
          ],
        ),
      ),
    );
    if (reason == null || !mounted) return;

    // Snapshot the host before destroying the room.
    final cachedRoom = _supabaseService.getCachedLiveRoom(widget.roomId);
    final hostUid = cachedRoom?.hostUid;

    // 1) Delete the room permanently and notify the host of the end + reason.
    final actorLabel = _myRole == 'admin' ? 'An admin' : 'A moderator';
    final hostNotice = "$actorLabel ended your live room. Reason: $reason";
    if (mounted) setState(() => _isEndingRoom = true);
    if (mounted) {
      Navigator.pushNamedAndRemoveUntil(context, '/main', (route) => false);
    }
    await _supabaseService.deleteLiveRoomPermanently(
      widget.roomId,
      hostUid: hostUid,
      hostNotice: hostNotice,
    );

    // 2) Open the moderation panel against the host.
    if (hostUid != null && hostUid.isNotEmpty) {
      _showHostModerationPanel(hostUid, reason);
    }
  }

  /// Post-deletion moderation choice (admin only).
  /// Mirrors the admin-dashboard user actions: ignore / warn / suspend / block.
  void _showHostModerationPanel(String hostUid, String reason) {
    final rootContext = ShabkadaApp.navigatorKey.currentContext ?? context;
    showDialog(
      context: rootContext,
      builder: (ctx) => AlertDialog(
        title: Text("Action against host",
            style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: const Text("Choose how to follow up with the room host."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Ignore"),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _supabaseService.sendAdminNotification(
                recipientUid: hostUid,
                message: "Warning: $reason. Please follow community guidelines.",
              );
            },
            child: Text("Warn",
                style: GoogleFonts.dmSans(color: Colors.orange, fontWeight: FontWeight.bold)),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _supabaseService.blockUser(hostUid,
                  duration: const Duration(days: 7), reason: reason);
              await _supabaseService.sendAdminNotification(
                recipientUid: hostUid,
                message: "You have been blocked for 7 days. Reason: $reason",
              );
            },
            child: Text("Block 7d",
                style: GoogleFonts.dmSans(color: Colors.deepOrange, fontWeight: FontWeight.bold)),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _supabaseService.suspendUser(hostUid, reason: reason);
              await _supabaseService.sendAdminNotification(
                recipientUid: hostUid,
                message: "Your account has been suspended. Reason: $reason",
              );
            },
            child: Text("Suspend",
                style: GoogleFonts.dmSans(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  // ── Leave confirmation ────────────────────────────────────────────────────

  Future<bool> _onLeaveConfirmation(
    ZegoLiveAudioRoomLeaveConfirmationEvent event,
    Future<bool> Function() defaultAction,
  ) async {
    // Leaving never ends the room. The host's Leave button is gated on having
    // promoted a co-host, so the co-host keeps the session alive while the
    // host steps away. To permanently end the room the host uses the explicit
    // "End Room" sidebar button.
    final isHost = widget.isHost;
    final body = isHost
        ? "The room will stay live for everyone else. You can return any time, and the co-host will keep things running."
        : "You'll need to request again to rejoin the stage.";

    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text("Leave Room?",
                style: GoogleFonts.playfairDisplay(
                    fontWeight: FontWeight.bold)),
            content: Text(body),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text("Stay")),
              TextButton(
                onPressed: () async {
                  if (ctx.mounted) Navigator.pop(ctx, true);
                  await _supabaseService.leaveRoom(widget.roomId);
                },
                child: const Text(
                  "Leave",
                  style: TextStyle(
                      color: Colors.red, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ) ??
        false;
  }

  // ── Room details sheet ────────────────────────────────────────────────────

  void _showRoomDetails(LiveRoomModel initialRoom) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => StreamBuilder<LiveRoomModel?>(
        stream: _supabaseService.getLiveRoomStream(widget.roomId),
        initialData: initialRoom,
        builder: (context, snapshot) {
          // Always render against the freshest room snapshot — keeps the
          // Mute/Unmute popup, co-host badge, and speaker list reactive while
          // the sheet stays open.
          final room = snapshot.data ?? initialRoom;
          final isHost = room.hostUid == widget.userId;
          final isCoHost = room.coHostUid == widget.userId;
          final canManageRoom = isHost || isCoHost || _isAppAdmin;

          return Container(
            height: MediaQuery.of(context).size.height * 0.7,
            decoration: BoxDecoration(
              color: AppColors.of(context).surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
            ),
            child: Column(
              children: [
                const SizedBox(height: 12),
                Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                        color: AppColors.of(context).border,
                        borderRadius: BorderRadius.circular(2))),
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Row(
                    children: [
                      Text("Room Details",
                          style: GoogleFonts.playfairDisplay(
                              fontSize: 22, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      if (!canManageRoom &&
                          !room.participants.contains(widget.userId))
                        TextButton(
                          onPressed: () {
                            _supabaseService
                                .requestToJoinRoom(widget.roomId);
                            Navigator.pop(context);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text("Request sent to host!")),
                            );
                          },
                          child: Text("Request to Speak",
                              style: GoogleFonts.dmSans(
                                  fontWeight: FontWeight.bold,
                                  color: AppConstants.goldColor)),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    children: [
                      _buildMemberSection(
                          "Host", [room.hostUid], room, canManageRoom,
                          isHostSection: true),
                      if (room.coHostUid != null)
                        _buildMemberSection("Co-Host", [room.coHostUid!], room,
                            canManageRoom,
                            isCoHostSection: true),
                      _buildMemberSection(
                        "Speakers",
                        room.participants
                            .where((uid) =>
                                uid != room.hostUid &&
                                uid != room.coHostUid)
                            .toList(),
                        room,
                        canManageRoom,
                      ),
                      // Revision 5 — audience section: the usernames of
                      // EVERYONE currently watching the room (live from the
                      // Zego member list), so the host can see exactly who
                      // is listening.
                      _buildAudienceSection(room),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildMemberSection(
    String title,
    List<String> uids,
    LiveRoomModel room,
    bool canManageRoom, {
    bool isHostSection = false,
    bool isCoHostSection = false,
  }) {
    if (uids.isEmpty) return const SizedBox.shrink();
    final currentUid = AuthService.instance.currentUid;
    final isCurrentUserHost = room.hostUid == currentUid;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: GoogleFonts.dmSans(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: AppConstants.mutedColor)),
        const SizedBox(height: 12),
        ...uids.map((uid) => FutureBuilder<UserModel?>(
              future: _userFor(uid),

              builder: (context, snap) {
                final user = snap.data;
                // Can manage this member if:
                //  - you are room manager AND the target is not the host
                //  - OR you are app admin AND the target is not yourself
                final canActOnMember = canManageRoom &&
                    uid != currentUid &&
                    (!isHostSection);

                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundImage:
                        ImageUtil.getImageProvider(user?.profileImageUrl),
                    child: user == null ? const Icon(Icons.person) : null,
                  ),
                  title: Row(
                    children: [
                      Text(user?.name ?? "Loading…",
                          style: GoogleFonts.dmSans(
                              fontWeight: FontWeight.w600)),
                      if (_isAppAdmin &&
                          room.roles[uid] == 'admin') ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.admin_panel_settings_rounded,
                            color: AppConstants.roseColor, size: 14),
                      ],
                    ],
                  ),
                  trailing: canActOnMember
                      ? PopupMenuButton<String>(
                          onSelected: (val) async {
                            // Zego knows users by their dash-stripped ID.
                            // Supabase still uses the full UUID, so we
                            // convert only when crossing into Zego.
                            final zegoTargetId = _zegoUid(uid);
                            if (val == 'mute') {
                              ZegoUIKit().muteUserAudio(zegoTargetId, true);
                              await _supabaseService.muteRoomMember(widget.roomId, uid);
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content:
                                          Text("User muted.")));
                            } else if (val == 'unmute') {
                              ZegoUIKit().muteUserAudio(zegoTargetId, false);
                              await _supabaseService.unmuteRoomMember(widget.roomId, uid);
                              if (!context.mounted) return;
                               ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content:
                                          Text("User unmuted.")));
                            } else if (val == 'kick') {
                              // Perform instant kick via Zego and Firestore
                              ZegoUIKit().removeUserFromRoom([zegoTargetId]);
                              await _supabaseService.kickFromRoom(
                                  widget.roomId, uid);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                        content:
                                            Text("User removed from room.")));
                              }
                            } else if (val == 'promote' &&
                                isCurrentUserHost &&
                                !isCoHostSection) {
                              await _supabaseService.promoteToCoHost(
                                  widget.roomId, uid);
                              ZegoUIKit().sendInRoomMessage(
                                  "${user?.name} is now the Co-Host! 🌟");
                            }
                          },
                          itemBuilder: (context) {
                            final targetRole = room.roles[uid];
                            final isMuted = targetRole == 'muted';
                            return [
                              if (!isMuted)
                                const PopupMenuItem(
                                    value: 'mute', child: Text("Mute User")),
                              if (isMuted)
                                const PopupMenuItem(
                                    value: 'unmute', child: Text("Unmute User")),
                              if (isCurrentUserHost && !isCoHostSection)
                                const PopupMenuItem(
                                    value: 'promote',
                                    child: Text("Make Co-Host")),
                              const PopupMenuItem(
                                  value: 'kick',
                                  child: Text("Remove from room",
                                      style:
                                          TextStyle(color: Colors.red))),
                            ];
                          },
                        )
                      : null,
                );
              },
            )),
        const Divider(),
      ],
    );
  }

  // ── Requests sheet ────────────────────────────────────────────────────────

  /// Revision 5 — "Audience (watching now)" section inside the room Details
  /// sheet. Live from ZegoUIKit's member list: EVERY user currently in the
  /// room (host, speakers, admins, listeners) with their username, so the
  /// host can identify exactly who is watching. Updates in realtime as
  /// people join/leave.
  Widget _buildAudienceSection(LiveRoomModel room) {
    return StreamBuilder<List<ZegoUIKitUser>>(
      stream: ZegoUIKit().getUserListStream(),
      builder: (context, snap) {
        final users = snap.data ?? ZegoUIKit().getAllUsers();
        // Dedupe Zego members → Supabase UIDs and drop everyone already
        // listed above (host / co-host / speakers).
        final listed = <String>{
          room.hostUid,
          if (room.coHostUid != null) room.coHostUid!,
          ...room.participants,
        };
        final audience = <(String, ZegoUIKitUser)>[];
        final seenUids = <String>{};
        for (final u in users) {
          final uid = _supabaseUidForZegoId(u.id, room);
          if (uid == null || seenUids.contains(uid)) continue;
          if (listed.contains(uid)) continue;
          seenUids.add(uid);
          audience.add((uid, u));
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("Audience — watching now",
                style: GoogleFonts.dmSans(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: AppConstants.mutedColor)),
            const SizedBox(height: 4),
            Text("${audience.length} listening",
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: AppConstants.mutedColor)),
            const SizedBox(height: 10),
            if (audience.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text("No listeners in the room right now.",
                    style: GoogleFonts.dmSans(
                        fontSize: 13,
                        color: AppColors.of(context).muted,
                        fontStyle: FontStyle.italic)),
              )
            else
              ...audience.map((entry) => FutureBuilder<UserModel?>(
                    future: _userFor(entry.$1),
                    builder: (context, snap) {
                      final user = snap.data;
                      final name = user?.name.isNotEmpty == true
                          ? user!.name
                          : entry.$2.name;
                      final username = user?.formattedUsername ?? '';
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: CircleAvatar(
                          radius: 17,
                          backgroundImage: ImageUtil.getImageProvider(
                              user?.profileImageUrl),
                          child: user == null
                              ? const Icon(Icons.person)
                              : null,
                        ),
                        title: Text(name,
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.w600)),
                        subtitle: username.isNotEmpty
                            ? Text(username,
                                style: GoogleFonts.dmSans(
                                    fontSize: 12,
                                    color: AppColors.of(context).muted))
                            : null,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => ProfileScreen(uid: entry.$1)),
                        ),
                      );
                    },
                  )),
            const Divider(),
          ],
        );
      },
    );
  }

  void _showRequestsSheet(LiveRoomModel room) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StreamBuilder<LiveRoomModel?>(
        stream: _supabaseService.getLiveRoomStream(widget.roomId),
        builder: (ctx, snap) {
          if (!snap.hasData) return const SizedBox.shrink();
          final liveRoom = snap.data!;
          final stageRequests = liveRoom.pendingRequests;
          final speakRequests = liveRoom.roles.entries.where((e) => e.value == 'request_to_speak').toList();

          return Container(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
            decoration: BoxDecoration(color: AppColors.of(context).surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(32))),
            child: ListView(
              shrinkWrap: true,
              children: [
                const SizedBox(height: 12),
                Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.of(context).border, borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text("Stage Requests (${stageRequests.length})", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
                ...stageRequests.map((uid) => _buildRequestTile(uid, "stage", room)),
                if (stageRequests.isEmpty) 
                   Padding(padding: const EdgeInsets.all(24), child: Text("No stage requests", style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 13))),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text("Speak Requests (${speakRequests.length})", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
                ...speakRequests.map((e) => _buildRequestTile(e.key, "speak", room)),
                if (speakRequests.isEmpty) 
                   Padding(padding: const EdgeInsets.all(24), child: Text("No speak requests", style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 13))),
                const SizedBox(height: 32),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildRequestTile(String uid, String type, LiveRoomModel room) {
    return FutureBuilder<UserModel?>(
      future: _userFor(uid),
      builder: (context, snap) {
        final user = snap.data;
        return ListTile(
          leading: CircleAvatar(backgroundImage: ImageUtil.getImageProvider(user?.profileImageUrl)),
          title: Text(user?.name ?? 'Loading…', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          subtitle: Text(type == 'stage' ? "wants to join stage" : "wants to speak", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ElevatedButton(
                onPressed: () async {
                  try {
                    if (type == 'stage') {
                      await _supabaseService.acceptJoinRequest(widget.roomId, uid);
                      ZegoUIKit().sendInRoomMessage("${user?.name} joined the stage! 👋");
                    } else {
                      await _supabaseService.acceptSpeakRequest(widget.roomId, uid);
                      ZegoUIKit().sendInRoomMessage("${user?.name} is authorized to speak! 🎤");
                    }
                  } catch (e) {
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
                    );
                  }
                },
                style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                child: const Text("Accept", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.close, color: Colors.red),
                onPressed: () => type == 'stage'
                    ? _supabaseService.rejectJoinRequest(widget.roomId, uid)
                    : _supabaseService.rejectSpeakRequest(widget.roomId, uid),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Invite sheet ──────────────────────────────────────────────────────────

  void _showInviteSheet(LiveRoomModel room) {
    final currentUid = AuthService.instance.currentUid;
    // Shabdika 3.0 — live user search state for the sheet (lives for the
    // sheet's lifetime; the results list is a dedicated StatefulWidget).
    final searchCtrl = TextEditingController();
    String inviteQuery = '';
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => Container(
          height: MediaQuery.of(context).size.height * 0.7,
          decoration: BoxDecoration(
            color: AppColors.of(context).surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 12),
              Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                      color: AppColors.of(context).border,
                      borderRadius: BorderRadius.circular(2))),
              const SizedBox(height: 16),
              Text("Invite to Room",
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.link_rounded, size: 18),
                        label: Text("Copy Link",
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppConstants.inkColor,
                          side: const BorderSide(
                              color: AppConstants.inkColor),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          padding:
                              const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onPressed: () {
                          final link =
                              'https://shabkda-4a767.web.app/room/${room.id}';
                          Clipboard.setData(
                              ClipboardData(text: link));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('Room link copied!'),
                                duration: Duration(seconds: 2)),
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton.icon(
                        icon: const Icon(Icons.share_rounded,
                            size: 18, color: Colors.white),
                        label: Text("Share",
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold,
                                color: Colors.white)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppConstants.inkColor,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          padding:
                              const EdgeInsets.symmetric(vertical: 10),
                        ),
                        onPressed: () {
                          final link =
                              'https://shabkda-4a767.web.app/room/${room.id}';
                          SharePlus.instance.share(
                            ShareParams(
                              text:
                                  'Join me on शब्दिका Live Room "${room.title}"!\n\n$link',
                              subject: 'Join my live room on शब्दिका!',
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 24),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: TextField(
                  controller: searchCtrl,
                  onChanged: (v) => setSheetState(() => inviteQuery = v),
                  style: GoogleFonts.dmSans(fontSize: 14),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 12),
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: inviteQuery.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () {
                              searchCtrl.clear();
                              setSheetState(() => inviteQuery = '');
                            },
                          ),
                    hintText: 'Search users by name or @username',
                    hintStyle: GoogleFonts.dmSans(fontSize: 13),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14)),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(
                            color: AppConstants.goldColor, width: 2)),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(inviteQuery.trim().isEmpty
                      ? "Invite Followers"
                      : "Search Results",
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: AppConstants.mutedColor)),
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: StreamBuilder<LiveRoomModel?>(
                  stream: _supabaseService.getLiveRoomStream(widget.roomId),
                  builder: (context, roomSnap) {
                    if (!roomSnap.hasData) {
                      return const Center(
                          child: CircularProgressIndicator());
                    }
                    final currentRoom = roomSnap.data!;

                    // Shabdika 3.0 — while the host types a search, live
                    // user suggestions (name / username) replace the
                    // follower list; selecting one invites directly.
                    if (inviteQuery.trim().isNotEmpty) {
                      return _InviteSearchResults(
                        query: inviteQuery,
                        room: currentRoom,
                        invitingIds: _invitingIds,
                      );
                    }

                    return StreamBuilder<List<UserModel>>(
                      stream: _supabaseService
                          .getFollowersStream(currentUid ?? ''),
                      builder: (context, snapshot) {
                        if (!snapshot.hasData) {
                          return const Center(
                              child: CircularProgressIndicator());
                        }
                        final followers = snapshot.data!;
                        if (followers.isEmpty) {
                          return Center(
                            child: Column(
                              mainAxisAlignment:
                                  MainAxisAlignment.center,
                              children: [
                                Icon(Icons.people_outline,
                                    size: 48, color: AppColors.of(context).muted),
                                const SizedBox(height: 12),
                                Text(
                                  "You don't have any followers yet!",
                                  style: GoogleFonts.dmSans(
                                      color: AppColors.of(context).muted),
                                ),
                              ],
                            ),
                          );
                        }
                        return ListView.builder(
                          itemCount: followers.length,
                          itemBuilder: (context, index) {
                            final follower = followers[index];
                            final bool isParticipant = currentRoom
                                .participants
                                .contains(follower.uid);
                            final bool isInvited =
                                currentRoom.invitedFollowers
                                    .contains(follower.uid) ||
                                _invitingIds.contains(follower.uid);

                            return ListTile(
                              leading: CircleAvatar(
                                backgroundImage:
                                    ImageUtil.getImageProvider(
                                        follower.profileImageUrl),
                              ),
                              title: Row(
                                children: [
                                  Text(follower.name,
                                      style: GoogleFonts.dmSans(
                                          fontWeight:
                                              FontWeight.w600)),
                                  // Task 68 — moderators show the green tick
                                  // instead of the blue verified one.
                                  if (follower.role == 'moderator' ||
                                      follower.badges.contains('moderator')) ...[
                                    const SizedBox(width: 4),
                                    const BadgeIcon(
                                        badgeId: 'moderator',
                                        size: 14),
                                  ] else if (follower.isVerified) ...[
                                    const SizedBox(width: 4),
                                    const BadgeIcon(
                                        badgeId: 'verified',
                                        size: 14),
                                  ],
                                ],
                              ),
                              subtitle: follower.username.isNotEmpty
                                  ? Text('@${follower.username}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.dmSans(
                                          fontSize: 11,
                                          color: AppColors.of(context)
                                              .muted))
                                  : null,
                              trailing: SizedBox(
                                width: 90,
                                height: 36,
                                child: ElevatedButton(
                                  onPressed: (isInvited ||
                                          isParticipant)
                                      ? null
                                      : () async {
                                          setState(() => _invitingIds
                                              .add(follower.uid));
                                          try {
                                            await _supabaseService
                                                .inviteUserToRoom(
                                                    widget.roomId,
                                                    follower.uid);
                                          } catch (e) {
                                            setState(() => _invitingIds
                                                .remove(follower.uid));
                                            // ignore: use_build_context_synchronously
                                            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Failed: $e")));
                                          }
                                        },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor:
                                        (isInvited || isParticipant)
                                            ? AppColors.of(context).border
                                            : AppConstants.goldColor,
                                    foregroundColor:
                                        (isInvited || isParticipant)
                                            ? AppColors.of(context).muted
                                            : Colors.white,
                                    padding: EdgeInsets.zero,
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(18)),
                                  ),
                                  child: Text(
                                    isParticipant
                                        ? "Joined ✓"
                                        : (isInvited
                                            ? "Invited ✓"
                                            : "Invite"),
                                    style: GoogleFonts.dmSans(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    searchCtrl.dispose();
  }

  // ── Room background ───────────────────────────────────────────────────────

  Widget _buildRoomBackground() {
    return StreamBuilder<LiveRoomModel?>(
      stream: _supabaseService.getLiveRoomStream(widget.roomId),
      builder: (context, snapshot) {
        final room = snapshot.data;
        final imageUrl = room?.roomImageUrl;
        return Container(
          decoration: BoxDecoration(
            color: AppColors.of(context).bg,
            image: imageUrl != null
                ? DecorationImage(
                    image: ImageUtil.getImageProvider(imageUrl),
                    fit: BoxFit.cover,
                    colorFilter: ColorFilter.mode(
                        Colors.black.withValues(alpha: 0.7), BlendMode.darken),
                  )
                : null,
          ),
          child: Stack(
            children: [
              if (imageUrl == null)
                Center(
                  child: Opacity(
                    opacity: 0.05,
                    child: Icon(Icons.history_edu_rounded,
                        size: 200, color: AppConstants.goldColor),
                  ),
                ),
              Positioned(
                top: 20,
                left: 20,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.roomTitle ?? "Soulful Session",
                      style: GoogleFonts.playfairDisplay(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: Colors.white),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.red.withValues(alpha: 0.8),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.circle,
                                  color: Colors.white, size: 8),
                              const SizedBox(width: 6),
                              Text("LIVE",
                                  style: GoogleFonts.dmSans(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                        // PRD §12: elapsed session timer, visible to the
                        // host, speakers, and audience alike.
                        if (room != null) ...[
                          const SizedBox(width: 6),
                          _RoomElapsedTimer(startedAt: room.createdAt),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Shared sidebar button ─────────────────────────────────────────────────

  Widget _buildSidebarButton({
    required IconData icon,
    required VoidCallback onTap,
    required Color color,
    required String label,
    int badgeCount = 0,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  boxShadow: const [
                    BoxShadow(
                        color: Colors.black26,
                        blurRadius: 8,
                        offset: Offset(0, 4))
                  ],
                ),
                child: Icon(icon, color: Colors.white, size: 24),
              ),
              if (badgeCount > 0)
                Positioned(
                  top: -4,
                  right: -4,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: const BoxDecoration(
                        color: Colors.red, shape: BoxShape.circle),
                    child: Text(badgeCount.toString(),
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(label,
              style: GoogleFonts.dmSans(
                  fontSize: 10,
                  color: Colors.white,
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  // ignore: unused_element
  void _showComments() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => CommentsBottomSheet(postId: widget.roomId),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Elapsed session timer (PRD §12)
// ─────────────────────────────────────────────────────────────────────────────

/// Small pill shown in the room header for every participant. Ticks once per
/// second via [Timer.periodic] and renders "MM:SS", rolling over to
/// "H:MM:SS" past the first hour. It is a dedicated [StatefulWidget] so the
/// once-a-second setState re-renders ONLY this badge — never the Zego prebuilt
/// tree, whose seat manager is documented above as sensitive to extra
/// rebuilds. The ticker is cancelled in [dispose].
class _RoomElapsedTimer extends StatefulWidget {
  /// Session start — the room's server-side `created_at` timestamp (UTC).
  final DateTime startedAt;

  const _RoomElapsedTimer({required this.startedAt});

  @override
  State<_RoomElapsedTimer> createState() => _RoomElapsedTimerState();
}

class _RoomElapsedTimerState extends State<_RoomElapsedTimer> {
  Timer? _ticker;
  Duration _elapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _elapsed = _currentElapsed();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      final next = _currentElapsed();
      if (mounted && next.inSeconds != _elapsed.inSeconds) {
        setState(() => _elapsed = next);
      }
    });
  }

  /// Elapsed = now (UTC) − room createdAt (Supabase timestamps are UTC).
  /// Negative values (clock skew) are clamped to zero.
  Duration _currentElapsed() {
    final elapsed = DateTime.now().toUtc().difference(widget.startedAt);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  String get _formatted {
    String two(int value) => value.toString().padLeft(2, '0');
    final hours = _elapsed.inHours;
    if (hours > 0) {
      return '$hours:${two(_elapsed.inMinutes % 60)}:${two(_elapsed.inSeconds % 60)}';
    }
    return '${two(_elapsed.inMinutes)}:${two(_elapsed.inSeconds % 60)}';
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.schedule_rounded, color: Colors.white70, size: 12),
          const SizedBox(width: 5),
          Text(
            _formatted,
            style: GoogleFonts.dmSans(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Admin entry prompt option card (PRD §12)
// ─────────────────────────────────────────────────────────────────────────────

/// One of the two large option cards in the admin entry prompt bottom sheet.
class _AdminEntryChoiceCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;
  final VoidCallback onTap;

  const _AdminEntryChoiceCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: accent.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: accent, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.dmSans(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: col.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: GoogleFonts.dmSans(
                      fontSize: 12,
                      color: col.muted,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, color: col.muted, size: 20),
          ],
        ),
      ),
    );
  }
}

/// Shabdika 3.0 — live user-search suggestions for the invite sheet. As the
/// host types, users matching by name or username appear below the search
/// field (debounced, ordered by reach). Selecting a suggestion sends the
/// invitation through the same [SupabaseService.inviteUserToRoom] flow the
/// follower list uses — same pending/invited/joined button states.
class _InviteSearchResults extends StatefulWidget {
  final String query;
  final LiveRoomModel room;
  final Set<String> invitingIds;
  const _InviteSearchResults({
    required this.query,
    required this.room,
    required this.invitingIds,
  });

  @override
  State<_InviteSearchResults> createState() => _InviteSearchResultsState();
}

class _InviteSearchResultsState extends State<_InviteSearchResults> {
  static const _debounceDuration = Duration(milliseconds: 350);
  Timer? _debounce;
  String _ranQuery = '';
  List<UserModel>? _results;
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _ranQuery = widget.query;
    _runSearch(widget.query);
  }

  @override
  void didUpdateWidget(covariant _InviteSearchResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != _ranQuery) {
      _ranQuery = widget.query;
      _runSearch(widget.query);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _runSearch(String query) {
    _debounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = null;
        _searching = false;
      });
      return;
    }
    _debounce = Timer(_debounceDuration, () async {
      setState(() => _searching = true);
      try {
        final res = await SupabaseService.instance.searchUsers(trimmed);
        if (!mounted) return;
        // Never suggest the host themselves.
        final me = AuthService.instance.currentUid;
        setState(() {
          _results =
              res.where((u) => u.uid != me).toList();
          _searching = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _results = [];
          _searching = false;
        });
      }
    });
  }

  Future<void> _invite(UserModel user) async {
    setState(() => widget.invitingIds.add(user.uid));
    try {
      await SupabaseService.instance.inviteUserToRoom(widget.room.id, user.uid);
    } catch (e) {
      if (!mounted) return;
      setState(() => widget.invitingIds.remove(user.uid));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Failed: $e")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_searching) {
      return const Center(
          child: CircularProgressIndicator(
              color: AppConstants.goldColor, strokeWidth: 2));
    }
    final results = _results;
    if (results == null) return const SizedBox.shrink();
    if (results.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.person_search_rounded,
                size: 44, color: AppColors.of(context).muted),
            const SizedBox(height: 10),
            Text(
              'No users found for "${widget.query.trim()}"',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  color: AppColors.of(context).muted),
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      itemCount: results.length,
      itemBuilder: (context, index) =>
          _buildResultTile(results[index]),
    );
  }

  Widget _buildResultTile(UserModel user) {
    final bool isParticipant = widget.room.participants.contains(user.uid);
    final bool isInvited = widget.room.invitedFollowers
            .contains(user.uid) ||
        widget.invitingIds.contains(user.uid);
    return ListTile(
      leading: CircleAvatar(
        backgroundImage: ImageUtil.getImageProvider(user.profileImageUrl),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(user.name,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w600)),
          ),
          if (user.role == 'moderator' ||
              user.badges.contains('moderator')) ...[
            const SizedBox(width: 4),
            const BadgeIcon(badgeId: 'moderator', size: 14),
          ] else if (user.isVerified) ...[
            const SizedBox(width: 4),
            const BadgeIcon(badgeId: 'verified', size: 14),
          ],
        ],
      ),
      subtitle: user.username.isNotEmpty
          ? Text('@${user.username}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(
                  fontSize: 11, color: AppColors.of(context).muted))
          : null,
      trailing: SizedBox(
        width: 90,
        height: 36,
        child: ElevatedButton(
          onPressed: (isInvited || isParticipant) ? null : () => _invite(user),
          style: ElevatedButton.styleFrom(
            backgroundColor: (isInvited || isParticipant)
                ? AppColors.of(context).border
                : AppConstants.goldColor,
            foregroundColor: (isInvited || isParticipant)
                ? AppColors.of(context).muted
                : Colors.white,
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18)),
          ),
          child: Text(
            isParticipant ? "Joined ✓" : (isInvited ? "Invited ✓" : "Invite"),
            style: GoogleFonts.dmSans(
                fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }
}

/// Scheduled-room lobby. Shown INSTEAD of the Zego room while a scheduled
/// room has not gone live yet — nobody joins Zego here, so no minutes are
/// spent while waiting.
///  - Host: room details + an explicit "START NOW — GO LIVE" button.
///  - Listener: waiting screen; once the scheduled time has passed the copy
///    becomes "It's been a little bit postponed — waiting for the host".
class _ScheduledLobby extends StatefulWidget {
  final LiveRoomModel room;
  final bool isHost;
  final VoidCallback onStart;

  const _ScheduledLobby({
    required this.room,
    required this.isHost,
    required this.onStart,
  });

  @override
  State<_ScheduledLobby> createState() => _ScheduledLobbyState();
}

class _ScheduledLobbyState extends State<_ScheduledLobby> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Keeps the countdown fresh and flips the copy to "postponed" at the
    // scheduled time even if the room stream is quiet.
    _tick = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String get _countdown {
    final diff = widget.room.scheduledAt!.difference(DateTime.now());
    if (diff.isNegative) return 'Starting now';
    if (diff.inDays > 0) return 'in ${diff.inDays}d ${diff.inHours % 24}h';
    if (diff.inHours > 0) return 'in ${diff.inHours}h ${diff.inMinutes % 60}m';
    if (diff.inMinutes > 0) return 'in ${diff.inMinutes}m';
    return 'Starting now';
  }

  @override
  Widget build(BuildContext context) {
    final room = widget.room;
    final at = room.scheduledAt!;
    final overdue = at.isBefore(DateTime.now());
    final cover = (room.roomImageUrl ?? '').isNotEmpty
        ? room.roomImageUrl!
        : (room.hostImage ?? '');

    return Scaffold(
      backgroundColor: const Color(0xFF1A0A2E),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  width: double.infinity,
                  height: 190,
                  color: AppConstants.goldColor.withOpacity(0.12),
                  child: cover.isNotEmpty
                      ? Image(
                          image: ImageUtil.getImageProvider(cover),
                          fit: BoxFit.cover,
                        )
                      : Icon(Icons.event_note_rounded,
                          color: AppConstants.goldColor.withOpacity(0.5), size: 40),
                ),
              ),
              const SizedBox(height: 20),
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
                    const SizedBox(width: 8),
                    Icon(Icons.monetization_on_rounded,
                        size: 14, color: AppConstants.goldColor),
                    const SizedBox(width: 3),
                    Text("${room.entryFeeCoins}",
                        style: GoogleFonts.dmSans(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppConstants.goldColor)),
                  ],
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppConstants.goldColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(_countdown,
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: AppConstants.goldColor)),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(room.title,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 24, fontWeight: FontWeight.bold, color: Colors.white)),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.calendar_today_rounded,
                      size: 13, color: Colors.white.withOpacity(0.65)),
                  const SizedBox(width: 5),
                  Text(DateFormat('EEE, d MMM').format(at),
                      style: GoogleFonts.dmSans(
                          fontSize: 13, color: Colors.white.withOpacity(0.75))),
                  const SizedBox(width: 12),
                  Icon(Icons.schedule_rounded,
                      size: 14, color: Colors.white.withOpacity(0.65)),
                  const SizedBox(width: 5),
                  Text(DateFormat('h:mm a').format(at),
                      style: GoogleFonts.dmSans(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Colors.white)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircleAvatar(
                    radius: 12,
                    backgroundImage:
                        ImageUtil.getImageProvider(room.hostImage ?? ''),
                    backgroundColor: AppConstants.goldColor.withOpacity(0.15),
                  ),
                  const SizedBox(width: 7),
                  Text("Hosted by ${room.hostName}",
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5, color: Colors.white.withOpacity(0.7))),
                ],
              ),
              const SizedBox(height: 26),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: AppConstants.goldColor.withOpacity(0.25)),
                ),
                child: overdue
                    ? Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.hourglass_top_rounded,
                                  size: 16, color: Colors.orangeAccent),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  "It's been a little bit postponed — waiting for ${room.hostName}",
                                  textAlign: TextAlign.center,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            widget.isHost
                                ? "You're the host — tap Start below whenever you're ready."
                                : "The room opens the moment the host arrives and goes live.",
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                                fontSize: 12, color: Colors.white.withOpacity(0.6)),
                          ),
                        ],
                      )
                    : Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.event_available_rounded,
                                  size: 16, color: AppConstants.goldColor),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  "Scheduled for ${DateFormat('EEE, d MMM').format(at)} at ${DateFormat('h:mm a').format(at)}",
                                  textAlign: TextAlign.center,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            widget.isHost
                                ? "You can start early — or come back at the scheduled time."
                                : "We'll take you straight into the room as soon as the host starts it.",
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                                fontSize: 12, color: Colors.white.withOpacity(0.6)),
                          ),
                        ],
                      ),
              ),
              const SizedBox(height: 28),
              if (widget.isHost)
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: widget.onStart,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text("START NOW — GO LIVE",
                        style: GoogleFonts.dmSans(
                            fontSize: 14.5, fontWeight: FontWeight.bold)),
                  ),
                )
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppConstants.goldColor),
                    ),
                    const SizedBox(width: 10),
                    Text("Waiting for the host…",
                        style: GoogleFonts.dmSans(
                            fontSize: 13, color: Colors.white.withOpacity(0.7))),
                  ],
                ),
              const SizedBox(height: 10),
              Text(
                "Nobody can speak or listen inside until the host starts.",
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 11, color: Colors.white.withOpacity(0.45)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
