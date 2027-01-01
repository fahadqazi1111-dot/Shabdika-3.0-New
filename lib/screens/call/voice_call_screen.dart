// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;
import 'package:zego_express_engine/zego_express_engine.dart';

import '../../utils/mic_permission.dart'; // Shabdika 2.0: iOS-safe mic gate
import '../../services/auth_service.dart'; // Shabdika 3.0: my profile for video PiP
import '../../services/voice_call_service.dart';
import '../../services/call_keep_alive.dart'; // Task 54 hotfix: FGS keeps call audio alive on lock
import '../../services/notification_service.dart'; // Shabdika 2.0: stop ring loop
import '../../utils/call_ringtone.dart'; // Shabdika 2.0: ringback tone
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../../widgets/user_avatar.dart';
import '../audio/live_room_screen.dart' show ZegoConfig;

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — 1:1 voice call screen (Phase 4, PRD §10).
///
///   • Fullscreen, dark ink/gold gradient — the app's own palette
///   • RINGING (caller: pulse + cancel + 45s auto-miss | callee: accept/decline)
///   • CONNECTING → Zego engine start (both sides join AFTER the accept)
///   • CONNECTED → mute / speaker / end + live quota ring (server quota)
///   • Signaling: Supabase realtime UPDATEs on the voice_calls row
///   • Media: zego_express_engine (same app credentials as the live room;
///     deterministic stream ids 'voice_<uid-without-dashes>')
///
/// Ticking UI lives in two tiny StatefulWidgets (_RingCountdownPill and
/// _AvatarWithQuota) — the same pattern as the live-room elapsed pill
/// (Task 13): a 1Hz Timer must never setState the whole scaffold, so only
/// the pill/ring rebuilds every second.
/// ─────────────────────────────────────────────────────────────────────────

enum CallUiState { ringing, connecting, connected, ended }

/// ZIM/Zego user ids are capped at 32 chars — strip Supabase UUID dashes,
/// the exact convention live_room_screen.dart uses for room participants.
String _zegoUid(String supabaseUid) => supabaseUid.replaceAll('-', '');

class VoiceCallScreen extends StatefulWidget {
  final VoiceCallModel call;
  final String myUid;
  final bool isCaller;

  const VoiceCallScreen({
    super.key,
    required this.call,
    required this.myUid,
    required this.isCaller,
  });

  @override
  State<VoiceCallScreen> createState() => _VoiceCallScreenState();
}

class _VoiceCallScreenState extends State<VoiceCallScreen>
    with SingleTickerProviderStateMixin {
  static const _autoPopDelay = Duration(milliseconds: 1600);

  late CallUiState _state;
  late VoiceCallModel _call;

  bool _muted = false;
  bool _speakerOn = true;
  String? _statusLine; // inline status/error text (no ScaffoldMessenger here)
  String _endText = 'Call ended'; // big text on the ENDED overlay

  // Server row anchor for the quota ring (refreshed from realtime payloads).
  DateTime? _startedAt;

  // Guards so terminal transitions / end RPCs fire exactly once.
  bool _finished = false;
  bool _endCallSent = false;
  bool _connecting = false;

  // ── Zego engine state ──────────────────────────────────────────────────
  bool _engineStarted = false;
  String? _myStreamId;
  String? _peerStreamId;
  String? _playingStreamId;
  RealtimeChannel? _callChannel;

  // ── Shabdika 3.0 — video call state (kind == 'video') ───────────────────
  // Voice flow is untouched: every video branch below is gated on [_isVideo].
  bool get _isVideo => _call.isVideo;
  bool _cameraOn = true;
  // Revision 3 — explicit camera-permission flag. When the user denies the
  // camera the ringing/connecting stage falls back to the classic avatar
  // layout instead of mounting a black canvas, and the only hint shown is a
  // small line while the call is ACTIVE — never after the call ended.
  bool _cameraPermissionOk = true;
  // Canvas views created via ZegoExpressEngine.createCanvasView (texture
  // mode → viewId resolves synchronously inside onViewCreated; platform-view
  // mode → viewId arrives once the widget mounts, handled by the same
  // callback).
  Widget? _localVideoView;
  Widget? _remoteVideoView;
  int? _localViewId;
  int? _remoteViewId;
  bool _localPreviewStarted = false;
  bool _playingWithCanvas = false;

  // RINGING pulse/glow loop (1.6s repeat-reverse, per spec).
  late final AnimationController _pulse;

  // Shabdika 2.0: ringing-state reconciliation poll — if the realtime
  // UPDATE is missed (websocket drop/Doze), poll the row so accept/decline
  // still lands and the caller doesn't hang on "Ringing…" forever.
  Timer? _ringPoll;

  String get _otherUid => _call.otherUid(widget.myUid);
  String get _peerName => _call.otherName(widget.myUid);
  String get _peerImage => _call.otherImage(widget.myUid) ?? '';
  bool get _iAmCaller => _call.iAmCaller(widget.myUid);

  /// Revision 3 — true once the screen is leaving (or the call reached a
  /// terminal state). Async continuations (permission prompts, engine setup)
  /// bail on this so a cancelled call can never finish building the engine or
  /// write UI state that would bleed into the ENDED overlay.
  bool get _abandoned => _finished || !mounted;

  String get _myName {
    final n = _iAmCaller ? _call.callerName : _call.calleeName;
    return (n.isEmpty) ? 'Writer' : n;
  }

  @override
  void initState() {
    super.initState();
    _call = widget.call;
    _startedAt = _call.startedAt;
    _state = _call.isAccepted ? CallUiState.connected : CallUiState.ringing;

    // Caller ringback tone while "Ringing…" (the callee gets the full-volume
    // ring via NotificationService). Stopped on accept / decline / timeout /
    // dispose below.
    if (_state == CallUiState.ringing && _call.iAmCaller(widget.myUid)) {
      CallRingtone.startRingback();
    }

    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
      lowerBound: 0.0,
      upperBound: 1.0,
    );
    if (_state == CallUiState.ringing) _pulse.repeat(reverse: true);

    _callChannel = VoiceCallService.instance.subscribeCallChanges(
      callId: _call.id,
      onUpdated: _onRowUpdated,
      onError: () {},
    );

    // Shabdika 2.0: reconciliation poll while ringing (see _ringPoll note).
    if (_state == CallUiState.ringing) {
      _ringPoll = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (!mounted || _finished || _state != CallUiState.ringing) return;
        try {
          final fresh = await VoiceCallService.instance.getCall(_call.id);
          if (fresh == null || !mounted || _finished) return;
          if (fresh.isAccepted && _state == CallUiState.ringing) {
            _beginConnect();
          } else if (!fresh.isActive) {
            _finish(fresh.status);
          }
        } catch (_) {}
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_call.isAccepted) {
        // Restored onto an already-live call (e.g. notification tap after
        // accepting on the Activities screen) — join it now.
        _beginConnect();
      } else if (!_call.isActive) {
        // Defensive: row already finished before we subscribed (stale tap).
        _finish(_call.status);
      } else if (_isVideo && _iAmCaller && _state == CallUiState.ringing) {
        // Revision 2 — the video CALLER opens the camera + engine while the
        // phone is still ringing, so the local preview is visible from the
        // very first second: the call is unmistakably a VIDEO call, never a
        // silent voice downgrade. Voice calls keep the exact old timing.
        _startEngineEarly();
      }
    });
  }

  /// Revision 2 — early engine start for the video caller (ringing phase).
  /// A mic/camera failure cancels the ringing call with a clear message
  /// instead of silently degrading to audio-only.
  Future<void> _startEngineEarly() async {
    try {
      await _startEngine();
    } catch (e) {
      debugPrint('early video engine: $e');
      if (!mounted || _finished) return;
      _endCallOnServer(VoiceCallService.reasonCancelled);
      _finishWithText('Camera & microphone are required for video calls.');
      return;
    }
    if (!mounted || _finished) return;
    setState(() {}); // rebuild → local preview PiP appears
  }

  @override
  void dispose() {
    _ringPoll?.cancel();
    NotificationService().stopIncomingRing(); // Shabdika 2.0: ring loop off
    CallRingtone.stopAll(); // Shabdika 2.0: ringback too (screen gone)
    _pulse.dispose();
    if (_callChannel != null) {
      VoiceCallService.unsubscribe(_callChannel!);
      _callChannel = null;
    }
    _teardown();
    super.dispose();
  }

  // ═════════════════════════════════════════════════════════════════════════
  // REALTIME SIGNALING
  // ═════════════════════════════════════════════════════════════════════════

  void _onRowUpdated(Map<String, dynamic> row) {
    if (!mounted || _finished) return;
    final status = row['status']?.toString() ?? '';
    if (row['started_at'] != null) {
      _startedAt = TimeUtil.parseSupabaseTs(row['started_at']);
    }

    switch (_state) {
      case CallUiState.ringing:
      case CallUiState.connecting:
        if (status == 'accepted') {
          // Caller (or callee on another device): the call is live — join.
          if (_state == CallUiState.ringing) _beginConnect();
        } else if (_isTerminal(status)) {
          _finish(status);
        }
        break;
      case CallUiState.connected:
        if (_isTerminal(status)) _finish(status);
        break;
      case CallUiState.ended:
        break;
    }
  }

  bool _isTerminal(String status) =>
      status == 'declined' ||
      status == 'cancelled' ||
      status == 'missed' ||
      status == 'ended';

  // ═════════════════════════════════════════════════════════════════════════
  // ACTIONS
  // ═════════════════════════════════════════════════════════════════════════

  /// Best-effort, exactly-once server end (idempotent server-side anyway).
  Future<void> _endCallOnServer(String reason) async {
    if (_endCallSent) return;
    _endCallSent = true;
    try {
      await VoiceCallService.instance.endCall(_call.id, reason: reason);
    } catch (e) {
      debugPrint('endCall(${_call.id}): $e');
    }
  }

  /// Callee ACCEPT → server accept → connect → start engine.
  Future<void> _accept() async {
    if (_state != CallUiState.ringing) return;
    NotificationService().stopIncomingRing(); // Shabdika 2.0: silence the ring
    try {
      await VoiceCallService.instance.answerCall(_call.id);
    } on VoiceCallException catch (e) {
      _endCallSent = true; // the call is gone — nothing to end later
      _finishWithText(e.message);
      return;
    } catch (e) {
      debugPrint('accept: $e');
      _endCallSent = true;
      _finishWithText('Something went wrong. Please try again.');
      return;
    }
    _beginConnect();
  }

  /// Callee DECLINE → record reason → leave immediately (per spec).
  Future<void> _decline() async {
    NotificationService().stopIncomingRing(); // Shabdika 2.0: silence the ring
    await _endCallOnServer(VoiceCallService.reasonDeclined);
    if (mounted) Navigator.pop(context);
  }

  /// Caller CANCEL while ringing.
  Future<void> _cancel() async {
    await _endCallOnServer(VoiceCallService.reasonCancelled);
    _finish(VoiceCallService.reasonCancelled);
  }

  void _beginConnect() {
    if (_connecting || _finished || !mounted) return;
    _connecting = true;
    NotificationService().stopIncomingRing(); // Shabdika 2.0: ring loop off
    CallRingtone.stopRingback(); // Shabdika 2.0: ringback off
    setState(() {
      _state = CallUiState.connecting;
      _statusLine = null;
    });
    _pulse.stop();
    _startEngine().then((_) {
      if (!mounted || _finished) return;
      setState(() {
        _state = CallUiState.connected;
        _connecting = false;
      });
      if (_startedAt == null) _startedAt = DateTime.now().toUtc();
    }).catchError((e) {
      debugPrint('startEngine: $e');
      if (!mounted || _finished) return;
      // Rev 26 — surface the Zego error code (if any) so a release-build
      // failure can be diagnosed from a single screenshot.
      final msg = e?.toString() ?? '';
      final code =
          RegExp(r'loginRoom failed: (\d+)').firstMatch(msg)?.group(1);
      setState(() {
        _statusLine = code == null
            ? 'The call couldn\'t connect. Please try again.'
            : 'The call couldn\'t connect (error $code). Please try again.';
        _connecting = false;
      });
      _endCallOnServer(VoiceCallService.reasonEnded);
      _finishWithText('Connection failed');
    });
  }

  /// Caller ring timeout — driven by _RingCountdownPill.onTimeout.
  Future<void> _onRingTimeout() async {
    if (_finished || _state != CallUiState.ringing) return;
    await _endCallOnServer(VoiceCallService.reasonMissed);
    _finish(VoiceCallService.reasonMissed);
  }

  /// Quota exhausted — driven by _AvatarWithQuota.onQuotaReached.
  Future<void> _onQuotaReached() async {
    if (_finished || _state != CallUiState.connected) return;
    // Gold/Pro callers (and every video call) have max_seconds = NULL on the
    // server — unlimited. Never end those calls locally.
    if (_call.maxSeconds == null) return;
    await _endCallOnServer(VoiceCallService.reasonEnded);
    _finish('time_limit');
  }

  Future<void> _hangUp() async {
    await _endCallOnServer(VoiceCallService.reasonEnded);
    _finish(VoiceCallService.reasonEnded);
  }

  /// Terminal transition: show the ENDED overlay, then auto-pop.
  void _finish(String reason) {
    if (_finished || !mounted) return;
    _finished = true;
    CallRingtone.stopAll(); // Shabdika 2.0: any ring tone off
    _releaseCameraEarly(); // Revision 3: camera off the instant we end
    setState(() {
      _state = CallUiState.ended;
      _endText = _textForReason(reason);
      // Revision 3 — the ENDED overlay must be a clean "Call ended" screen.
      // A camera-permission hint (or any in-call status) leaking here read
      // like a new error appearing after the call was already over.
      _statusLine = null;
    });
    _pulse.stop();
    Future.delayed(_autoPopDelay, () {
      if (mounted) Navigator.pop(context);
    });
  }

  void _finishWithText(String text) {
    if (_finished || !mounted) return;
    _finished = true;
    _releaseCameraEarly(); // Revision 3: camera off the instant we end
    setState(() {
      _state = CallUiState.ended;
      _endText = text;
      _statusLine = null;
    });
    _pulse.stop();
    Future.delayed(_autoPopDelay, () {
      if (mounted) Navigator.pop(context);
    });
  }

  /// Revision 3 — best-effort camera/publish stop the moment the call turns
  /// terminal, so the camera light goes off immediately instead of staying on
  /// during the short auto-pop delay. Full teardown still runs in dispose().
  void _releaseCameraEarly() {
    if (!_engineStarted) return;
    Future<void>(() async {
      try {
        if (_isVideo) await ZegoExpressEngine.instance.stopPreview();
      } catch (_) {}
      try {
        await ZegoExpressEngine.instance
            .mutePublishStreamVideo(true, channel: ZegoPublishChannel.Main);
      } catch (_) {}
      try {
        await ZegoExpressEngine.instance.muteMicrophone(true);
      } catch (_) {}
    });
  }

  String _textForReason(String reason) {
    switch (reason) {
      case 'declined':
        return 'Call declined';
      case 'cancelled':
        return 'Call cancelled';
      case 'missed':
        return 'No response';
      case 'time_limit':
        return 'Time limit reached';
      default:
        return 'Call ended';
    }
  }

  Future<bool> _onWillPop() async {
    if (_finished) return true;
    // Back button = hang up with the right reason for this state.
    if (_state == CallUiState.connected || _state == CallUiState.connecting) {
      await _endCallOnServer(VoiceCallService.reasonEnded);
    } else {
      await _endCallOnServer(_iAmCaller
          ? VoiceCallService.reasonCancelled
          : VoiceCallService.reasonDeclined);
    }
    return true;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // ZEGO ENGINE (voice always; + video when kind == 'video')
  // ═════════════════════════════════════════════════════════════════════════

  Future<void> _startEngine() async {
    if (_engineStarted) return;
    _engineStarted = true;

    // Shabdika 2.0: RECORD_AUDIO runtime permission — Android only prompts
    // when explicitly requested, and this call flow never did, so Zego's
    // startPublishingStream failed silently ("connected" call, no audio).
    // iOS-safe gate: see utils/mic_permission.dart (Podfile macros fix).
    try {
      final micOk = await ensureMicPermission();
      if (!micOk) {
        throw Exception('Microphone permission is required for calls.');
      }
    } catch (e) {
      debugPrint('mic permission: $e');
      rethrow;
    }

    // Revision 3 — the call may have been cancelled/ended while the system
    // mic prompt was on screen. Stop here: never continue engine setup for a
    // call that no longer exists (this was the leak that left a fresh engine
    // running after cancel, and the path that let a late camera-permission
    // result paint the ENDED overlay with "Camera permission is off…").
    if (_abandoned) return;

    // Shabdika 3.0 — CAMERA permission for video calls. Never aborts the
    // call (audio still works); a denial degrades the local preview but the
    // call continues. Revision 4: the app manifest now DECLARES
    // android.permission.CAMERA, so this request actually prompts on
    // Android — before that fix the request could only fail, which is why
    // every video call showed "Camera permission is off".
    //
    // Revision 4 guarantees:
    //   • permission already granted → NO prompt, NO hint (status short-circuits)
    //   • not yet requested          → the system ask runs now (callee path:
    //     right after Accept); only a REAL denial after that ask can set the
    //     in-call hint — never before a request, never after the call ends.
    if (_isVideo) {
      try {
        var st = await Permission.camera.status;
        if (!st.isGranted) st = await Permission.camera.request();
        // Same abandonment guard: cancelling the call while this system
        // prompt is open must not resume engine setup afterwards.
        if (_abandoned) return;
        if (!st.isGranted && mounted && !_finished) {
          setState(() {
            _cameraPermissionOk = false;
            _statusLine =
                'Camera permission is off — your video will be unavailable.';
          });
        } else if (mounted && !_finished) {
          setState(() => _cameraPermissionOk = true);
        }
      } catch (e) {
        debugPrint('camera permission: $e');
      }
    }

    // Task 54 hotfix — hold a microphone-type foreground service for the
    // whole call so locking the screen / backgrounding the app does NOT
    // silence the call (Android 11+ kills background mics without it).
    unawaited(CallKeepAlive.start());

    final myZegoId = _zegoUid(widget.myUid);
    final peerZegoId = _zegoUid(_otherUid);
    _myStreamId = 'voice_$myZegoId';
    _peerStreamId = 'voice_$peerZegoId';

    try {
      await ZegoExpressEngine.createEngineWithProfile(ZegoEngineProfile(
        ZegoConfig.appId,
        // Video calls use the standard video-call scenario (encoder + camera
        // pipeline); voice keeps the exact previous scenario.
        _isVideo ? ZegoScenario.StandardVideoCall : ZegoScenario.StandardVoiceCall,
        appSign: ZegoConfig.appSign,
      ));
    } catch (e) {
      // The SDK keeps one engine singleton — an exception here usually means
      // an engine already exists (e.g. created by a live room). Login on the
      // existing engine instead; ZegoExpressEngine.instance is the same
      // singleton either way.
      debugPrint('createEngine (continuing on existing engine): $e');
    }

    if (_abandoned) return;

    _assignZegoHandlers();

    // Rev 26 — loginRoom with retry: transient room-server / network
    // failures self-heal instead of killing the call, and the real Zego
    // error code reaches the status line (release builds have no debugPrint
    // logs to diagnose from).
    var login = await ZegoExpressEngine.instance.loginRoom(
      _call.roomId,
      ZegoUser(myZegoId, _myName),
      config: ZegoRoomConfig.defaultConfig(), // isUserStatusNotify = false
    );
    for (var attempt = 1; login.errorCode != 0 && attempt <= 2; attempt++) {
      if (_abandoned) return;
      debugPrint('loginRoom attempt $attempt failed: '
          '${login.errorCode} — retrying');
      await Future.delayed(Duration(milliseconds: 1200 * attempt));
      if (_abandoned) return;
      login = await ZegoExpressEngine.instance.loginRoom(
        _call.roomId,
        ZegoUser(myZegoId, _myName),
        config: ZegoRoomConfig.defaultConfig(),
      );
    }
    if (login.errorCode != 0) {
      throw Exception('loginRoom failed: ${login.errorCode}');
    }

    if (_abandoned) return;

    // Voice-call audio preprocessing + routing (AEC/AGC/ANS on).
    await ZegoExpressEngine.instance.setAudioConfig(
        ZegoAudioConfig.preset(ZegoAudioConfigPreset.StandardQuality));
    await ZegoExpressEngine.instance.enableAEC(true);
    await ZegoExpressEngine.instance.enableAGC(true);
    await ZegoExpressEngine.instance.enableANS(true);
    await ZegoExpressEngine.instance.setAudioRouteToSpeaker(_speakerOn);

    // Shabdika 3.0 — video path: 360p preset, camera on, canvas views for
    // local preview + remote render. Voice path stays EXACTLY as before.
    if (_isVideo) {
      await ZegoExpressEngine.instance.setVideoConfig(
          ZegoVideoConfig.preset(ZegoVideoConfigPreset.Preset360P));
      await ZegoExpressEngine.instance.enableCamera(true);
      await _createVideoCanvasViews();
      await _startLocalPreview();
    }

    // Publish mine; play the peer's deterministic stream. The realtime ADD
    // handler below is the double-guard if the peer publishes later.
    await ZegoExpressEngine.instance
        .startPublishingStream(_myStreamId!, channel: ZegoPublishChannel.Main);
    await _playPeerStream(_peerStreamId!);
  }

  // ── Shabdika 3.0 — video canvas helpers ──────────────────────────────────

  /// Creates the two canvas views used to render local + remote video.
  /// Texture renderer mode (this screen's default engine profile) resolves
  /// the viewIds synchronously inside onViewCreated; platform-view mode
  /// resolves them on first mount — both are handled by the callbacks.
  Future<void> _createVideoCanvasViews() async {
    final engine = ZegoExpressEngine.instance;
    if (_localVideoView == null) {
      try {
        _localVideoView = await engine.createCanvasView((viewId) {
          _localViewId = viewId;
          // Platform-view mode: the id arrives on mount — start the preview
          // here if the engine is already publishing. Revision 2: the video
          // CALLER publishes while still ringing, so the preview no longer
          // waits for the connected state — any pre-accept frame shows live.
          if (_engineStarted && !_localPreviewStarted) {
            _startLocalPreview();
          }
        });
      } catch (e) {
        debugPrint('createCanvasView(local): $e');
      }
    }
    if (_remoteVideoView == null) {
      try {
        _remoteVideoView = await engine.createCanvasView((viewId) {
          _remoteViewId = viewId;
          // If the peer's stream is already playing WITHOUT a canvas
          // (platform-view id was late), rebind it now.
          _rebindPeerCanvas();
        });
      } catch (e) {
        debugPrint('createCanvasView(remote): $e');
      }
    }
  }

  Future<void> _startLocalPreview() async {
    // Revision 4 — `_cameraPermissionOk` guard: with the camera DENIED the
    // canvas would just render black, so the preview never starts and the
    // UI keeps the avatar fallback instead.
    if (_localPreviewStarted ||
        _localViewId == null ||
        !_isVideo ||
        !_cameraPermissionOk) {
      return;
    }
    try {
      await ZegoExpressEngine.instance.startPreview(
          canvas: ZegoCanvas(_localViewId!, viewMode: ZegoViewMode.AspectFill));
      _localPreviewStarted = true;
    } catch (e) {
      debugPrint('startPreview: $e');
    }
  }

  /// Rebinds the peer stream onto the remote canvas once its viewId exists
  /// (needed only in platform-view mode where startPlayingStream ran before
  /// the canvas was mounted).
  Future<void> _rebindPeerCanvas() async {
    final id = _playingStreamId;
    if (!_isVideo ||
        id == null ||
        _playingWithCanvas ||
        _remoteViewId == null ||
        _finished) {
      return;
    }
    try {
      await ZegoExpressEngine.instance.stopPlayingStream(id);
      await _playPeerStream(id, force: true);
    } catch (e) {
      debugPrint('rebindPeerCanvas: $e');
    }
  }

  Future<void> _playPeerStream(String streamId, {bool force = false}) async {
    if (_playingStreamId == streamId && !force) return;
    try {
      if (_isVideo && _remoteViewId != null) {
        // Video: bind the playing stream to the remote canvas in one call.
        await ZegoExpressEngine.instance.startPlayingStream(streamId,
            canvas: ZegoCanvas(_remoteViewId!, viewMode: ZegoViewMode.AspectFill));
        _playingWithCanvas = true;
      } else {
        await ZegoExpressEngine.instance.startPlayingStream(streamId);
        _playingWithCanvas = false;
      }
      _playingStreamId = streamId;
    } catch (e) {
      debugPrint('startPlayingStream($streamId): $e');
    }
  }

  void _assignZegoHandlers() {
    // Static singletons — cleared in _teardown so nothing leaks into the
    // live room's own handler set.
    ZegoExpressEngine.onRoomStateChanged = _onZegoRoomStateChanged;
    ZegoExpressEngine.onRoomStreamUpdate = _onZegoRoomStreamUpdate;
    ZegoExpressEngine.onPublisherStateUpdate =
        (String streamID, ZegoPublisherState state, int errorCode,
            Map<String, dynamic> extendedData) {
      if (errorCode != 0) debugPrint('Zego publisher $streamID err $errorCode');
    };
    ZegoExpressEngine.onPlayerStateUpdate =
        (String streamID, ZegoPlayerState state, int errorCode,
            Map<String, dynamic> extendedData) {
      if (errorCode != 0) debugPrint('Zego player $streamID err $errorCode');
    };
  }

  void _onZegoRoomStateChanged(String roomID, ZegoRoomStateChangedReason reason,
      int errorCode, Map<String, dynamic> extendedData) {
    if (roomID != _call.roomId) return;
    if (_state == CallUiState.connecting &&
        reason == ZegoRoomStateChangedReason.LoginFailed) {
      if (mounted && !_finished) {
        setState(() {
          _statusLine = 'The call couldn\'t connect. Please try again.';
          _connecting = false;
        });
        _endCallOnServer(VoiceCallService.reasonEnded);
        _finishWithText('Connection failed');
      }
    }
    // Logined / Reconnecting / Reconnected etc. are handled by Zego's own
    // retry machinery — no UI churn needed.
  }

  void _onZegoRoomStreamUpdate(String roomID, ZegoUpdateType updateType,
      List<ZegoStream> streamList, Map<String, dynamic> extendedData) {
    if (roomID != _call.roomId || _peerStreamId == null) return;
    if (updateType == ZegoUpdateType.Add) {
      // Double-guard: play the peer's stream if we somehow skipped it.
      for (final s in streamList) {
        if (s.streamID == _peerStreamId &&
            _playingStreamId == null &&
            !_finished &&
            (_state == CallUiState.connecting ||
                _state == CallUiState.connected)) {
          _playPeerStream(s.streamID);
        }
      }
    } else if (updateType == ZegoUpdateType.Delete) {
      // Peer stopped publishing (left the room / force-quit the app) while
      // we are live — end the call so rows never stay stuck on 'accepted'.
      for (final s in streamList) {
        if (s.streamID == _peerStreamId &&
            _playingStreamId != null &&
            !_finished &&
            (_state == CallUiState.connected ||
                _state == CallUiState.connecting)) {
          _playingStreamId = null;
          _endCallOnServer(VoiceCallService.reasonEnded);
          _finish(VoiceCallService.reasonEnded);
        }
      }
    }
  }

  void _teardown() {
    unawaited(CallKeepAlive.stop()); // Task 54 hotfix: release the call FGS
    _clearZegoHandlers();
    final engine = ZegoExpressEngine.instance;
    final localViewId = _localViewId;
    final remoteViewId = _remoteViewId;
    Future<void>(() async {
      try {
        if (_localPreviewStarted) {
          await engine.stopPreview();
        }
      } catch (_) {}
      try {
        if (localViewId != null) {
          await engine.destroyCanvasView(localViewId);
        }
      } catch (_) {}
      try {
        if (remoteViewId != null) {
          await engine.destroyCanvasView(remoteViewId);
        }
      } catch (_) {}
      try {
        if (_myStreamId != null) {
          await engine.stopPublishingStream(channel: ZegoPublishChannel.Main);
        }
      } catch (_) {}
      try {
        if (_playingStreamId != null) {
          await engine.stopPlayingStream(_playingStreamId!);
        }
      } catch (_) {}
      try {
        await engine.logoutRoom();
      } catch (_) {}
      try {
        await ZegoExpressEngine.destroyEngine();
      } catch (_) {}
    });
  }

  void _clearZegoHandlers() {
    ZegoExpressEngine.onRoomStateChanged = null;
    ZegoExpressEngine.onRoomStreamUpdate = null;
    ZegoExpressEngine.onPublisherStateUpdate = null;
    ZegoExpressEngine.onPlayerStateUpdate = null;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // CONTROLS
  // ═════════════════════════════════════════════════════════════════════════

  Future<void> _toggleMute() async {
    setState(() => _muted = !_muted);
    try {
      // zego_express_engine exposes muteMicrophone(bool) — there is no
      // enableMicrophone on the native Express engine (that's the Web SDK API).
      await ZegoExpressEngine.instance.muteMicrophone(_muted);
    } catch (e) {
      debugPrint('muteMicrophone: $e');
      if (mounted) setState(() => _muted = !_muted);
    }
  }

  Future<void> _toggleSpeaker() async {
    setState(() => _speakerOn = !_speakerOn);
    try {
      await ZegoExpressEngine.instance.setAudioRouteToSpeaker(_speakerOn);
    } catch (e) {
      debugPrint('setAudioRouteToSpeaker: $e');
      if (mounted) setState(() => _speakerOn = !_speakerOn);
    }
  }

  /// Shabdika 3.0 — toggle my outgoing VIDEO (video calls only). Mirrors the
  /// camera chip in every mainstream calling app; voice calls never show it.
  Future<void> _toggleCamera() async {
    final turningOn = !_cameraOn;
    setState(() => _cameraOn = turningOn);
    try {
      await ZegoExpressEngine.instance.mutePublishStreamVideo(!turningOn);
      if (turningOn) {
        await ZegoExpressEngine.instance.enableCamera(true);
        await _startLocalPreview();
      } else {
        await ZegoExpressEngine.instance.stopPreview();
        _localPreviewStarted = false;
        await ZegoExpressEngine.instance.enableCamera(false);
      }
    } catch (e) {
      debugPrint('toggleCamera: $e');
      if (mounted) setState(() => _cameraOn = !turningOn);
    }
  }

  // ═════════════════════════════════════════════════════════════════════════
  // UI
  // ═════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: _onWillPop,
      child: Scaffold(
        body: Container(
          width: double.infinity,
          height: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                AppConstants.ink2Color,
                AppConstants.inkColor,
                Colors.black,
              ],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Column(
                children: [
                  Align(alignment: Alignment.topCenter, child: _headerPill()),
                  Expanded(child: _mainStage()),
                  _bottomControls(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Revision 3 — the stage resolver.
  ///
  ///   • CONNECTED video      → remote video fills the card, my camera as a
  ///                            top-right PiP (WhatsApp-style, far from the
  ///                            bottom controls).
  ///   • RINGING/CONNECTING   → the proper video-call layout: MY live camera
  ///                            fills the card with the peer info overlaid
  ///                            (caller rings on their own camera preview;
  ///                            the callee sees it right after accepting).
  ///                            The old floating mini-PiP that hugged the call
  ///                            buttons is gone.
  ///   • Everything else      → the classic avatar stage (voice calls and the
  ///                            camera-denied fallback), unchanged.
  Widget _mainStage() {
    if (_isVideo && _state == CallUiState.connected) return _videoStage();

    if (_isVideo &&
        _cameraOn &&
        _cameraPermissionOk &&
        _localVideoView != null &&
        ((_state == CallUiState.ringing && _iAmCaller) ||
            _state == CallUiState.connecting)) {
      return _videoRingingStage();
    }

    // Revision 4 — video ringing/connecting WITHOUT a usable camera (denied
    // permission or canvas not ready yet): show the peer avatar + "Connecting
    // video…" exactly like the voice stage. The in-call hint (a REAL denial
    // after the system ask) still surfaces under the subtitle.
    return Stack(
      children: [
        Column(
          children: [
            const Spacer(),
            _centerStage(),
            const Spacer(),
          ],
        ),
      ],
    );
  }

  /// Revision 3 — RINGING/CONNECTING video stage: my live camera fills the
  /// card so the call is unmistakably a video call from the very first
  /// second (no silent voice downgrade, no PiP colliding with the controls).
  /// Peer identity + state text ride on a bottom scrim; the caller's auto-miss
  /// countdown still appears after 30s.
  Widget _videoRingingStage() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // My live camera — fills the stage the moment the canvas mounts.
            Positioned.fill(child: _localVideoView!),

            // Bottom scrim so the overlaid text stays readable on any scene.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                height: 200,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.72),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),

            // A "YOU" tag so it is obvious the full-frame feed is my camera.
            Positioned(
              top: 12,
              left: 14,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                      color: Colors.white.withValues(alpha: 0.25)),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.videocam_rounded,
                      size: 12, color: Colors.white70),
                  const SizedBox(width: 5),
                  Text('You',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.8,
                          color: Colors.white70)),
                ]),
              ),
            ),

            // Peer identity + state, anchored to the bottom.
            Positioned(
              left: 20,
              right: 20,
              bottom: 18,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _peerName.isEmpty ? 'Writer' : _peerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _videoSubtitle(),
                    textAlign: TextAlign.center,
                    style:
                        GoogleFonts.dmSans(fontSize: 14, color: Colors.white70),
                  ),
                  if (_statusLine != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _statusLine!,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(
                          fontSize: 12, color: AppConstants.gold2Color),
                    ),
                  ],
                  if (_state == CallUiState.ringing && _iAmCaller) ...[
                    const SizedBox(height: 12),
                    _RingCountdownPill(
                      totalSeconds: VoiceCallService.ringingTimeoutSeconds,
                      onTimeout: _onRingTimeout,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Top status pill — state label only. The 1Hz countdown/duration live in
  /// the ticker widgets below; this never rebuilds per second on its own.
  /// Revision 2 — video calls are explicitly branded "Video call" in EVERY
  /// state so the interface can never be mistaken for (or silently downgraded
  /// to) a voice call.
  Widget _headerPill() {
    final String base;
    switch (_state) {
      case CallUiState.ringing:
        base = _iAmCaller ? 'Ringing…' : 'Incoming call';
        break;
      case CallUiState.connecting:
        base = 'Connecting…';
        break;
      case CallUiState.connected:
        base = 'Connected';
        break;
      case CallUiState.ended:
        base = 'Call ended';
        break;
    }
    final label = _isVideo ? 'Video call · $base' : base;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: _isVideo
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: _isVideo
            ? Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.45))
            : null,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (_isVideo) ...[
          const Icon(Icons.videocam_rounded,
              size: 14, color: AppConstants.goldColor),
          const SizedBox(width: 6),
        ],
        Text(
          label,
          style: GoogleFonts.dmSans(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.2,
            color: _isVideo ? Colors.white : Colors.white70,
          ),
        ),
      ]),
    );
  }

  Widget _centerStage() {
    if (_state == CallUiState.ended) return _endedStage();

    final Widget avatar;
    if (_state == CallUiState.connected) {
      // Quota ring + duration live INSIDE this ticker widget.
      avatar = _AvatarWithQuota(
        name: _peerName,
        imageUrl: _peerImage,
        maxSeconds: _call.maxSeconds,
        startedAt: _startedAt,
        onQuotaReached: _onQuotaReached,
      );
    } else {
      avatar = _PulsingAvatar(
        name: _peerName,
        imageUrl: _peerImage,
        pulse: _pulse,
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        avatar,
        const SizedBox(height: 28),
        Text(
          _peerName.isEmpty ? 'Writer' : _peerName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: GoogleFonts.playfairDisplay(
            fontSize: 26,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 10),
        // Revision 2 — video calls announce themselves here too.
        if (_isVideo &&
            (_state == CallUiState.ringing || _state == CallUiState.connecting))
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(99),
                border: Border.all(
                    color: AppConstants.goldColor.withValues(alpha: 0.45)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.videocam_rounded,
                    size: 13, color: AppConstants.goldColor),
                const SizedBox(width: 5),
                Text('Video call',
                    style: GoogleFonts.dmSans(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: AppConstants.goldColor)),
              ]),
            ),
          ),
        Text(
          _videoSubtitle(),
          textAlign: TextAlign.center,
          style: GoogleFonts.dmSans(fontSize: 14.5, color: Colors.white70),
        ),
        // Revision 3 — in-call hint (e.g. camera permission denied while the
        // call continues as audio). Shown only while the call is ACTIVE; it is
        // always cleared the moment the call ends.
        if (_statusLine != null && _state != CallUiState.ended) ...[
          const SizedBox(height: 8),
          Text(
            _statusLine!,
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
                fontSize: 12.5, color: AppConstants.gold2Color),
          ),
        ],
        const SizedBox(height: 18),
        // Caller-only auto-miss countdown (appears after 30s of ringing).
        if (_state == CallUiState.ringing && _iAmCaller)
          _RingCountdownPill(
            totalSeconds: VoiceCallService.ringingTimeoutSeconds,
            onTimeout: _onRingTimeout,
          ),
      ],
    );
  }

  /// Revision 2 — state subtitle; video calls get video-specific wording so
  /// the ringing/connecting UI is clearly NOT the voice call UI.
  String _videoSubtitle() {
    final name = _peerName.isEmpty ? 'Writer' : _peerName;
    switch (_state) {
      case CallUiState.ringing:
        return _isVideo
            ? (_iAmCaller ? 'Starting video call with $name…' : '$name is video calling…')
            : (_iAmCaller ? 'Calling $name…' : '$name is calling…');
      case CallUiState.connecting:
        return _isVideo ? 'Connecting video…' : 'Connecting…';
      default:
        return _isVideo
            ? 'See each other, heart to heart'
            : 'Talk heart-to-heart, in your own voice';
    }
  }

  /// Shabdika 3.0 — CONNECTED video stage: the peer's stream fills the card,
  /// my camera renders as a rounded picture-in-picture, with the name and
  /// live duration overlaid (the duration ticker also enforces a server
  /// quota when one exists — unlimited calls never trigger it).
  Widget _videoStage() {
    final myProfile = AuthService.instance.currentProfile;
    final myImage = myProfile?.profileImageUrl ?? '';
    final myName =
        (myProfile?.name.isNotEmpty == true) ? myProfile!.name : 'You';
    final remoteLive = _playingStreamId != null && _remoteVideoView != null;

    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Container(
        color: Colors.black.withValues(alpha: 0.45),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Remote video — fills the stage the moment the canvas exists.
            if (_remoteVideoView != null)
              Positioned.fill(child: _remoteVideoView!),

            // Fallback while the peer's first frame has not arrived.
            if (!remoteLive)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 128,
                      height: 128,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.black.withValues(alpha: 0.5),
                        border: Border.all(
                          color: AppConstants.goldColor.withValues(alpha: 0.55),
                          width: 2,
                        ),
                      ),
                      child: UserAvatar(
                        name: _peerName.isEmpty ? 'Writer' : _peerName,
                        imageUrl: _peerImage,
                        radius: 62,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      _peerName.isEmpty ? 'Writer' : _peerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.playfairDisplay(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: Colors.white),
                    ),
                  ],
                ),
              ),

            // Top overlay — peer name + live duration (quota-aware).
            // Revision 3 — left-aligned and constrained so it can never run
            // underneath the top-right local PiP.
            Positioned(
              top: 14,
              left: 16,
              right: 136,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _peerName.isEmpty ? 'Writer' : _peerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: Colors.white),
                  ),
                  const SizedBox(height: 4),
                  _CallDurationTicker(
                    maxSeconds: _call.maxSeconds,
                    startedAt: _startedAt,
                    onQuotaReached: _onQuotaReached,
                  ),
                ],
              ),
            ),

            // Local picture-in-picture — top-right (Revision 3). The old
            // bottom-right position sat directly on top of the call buttons;
            // the top-right corner is the mainstream calling-app placement
            // and never collides with any control.
            Positioned(
              right: 12,
              top: 76,
              child: Container(
                width: 108,
                height: 148,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: AppConstants.goldColor.withValues(alpha: 0.45),
                      width: 1.4),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.4),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                // Revision 4 — also require `_cameraPermissionOk`: with the
                // camera denied the canvas would only ever render black.
                child: (_cameraOn &&
                        _cameraPermissionOk &&
                        _localVideoView != null)
                    ? _localVideoView!
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          UserAvatar(name: myName, imageUrl: myImage, radius: 30),
                          const SizedBox(height: 8),
                          Text('Camera off',
                              style: GoogleFonts.dmSans(
                                  fontSize: 10.5, color: Colors.white60)),
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _endedStage() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 108,
          height: 108,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: 0.06),
            border: Border.all(color: Colors.white24, width: 2),
          ),
          child: const Icon(Icons.call_end_rounded,
              color: Colors.white70, size: 46),
        ),
        const SizedBox(height: 28),
        Text(
          _endText,
          textAlign: TextAlign.center,
          style: GoogleFonts.playfairDisplay(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 12),
        if (_statusLine != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              _statusLine!,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 13, color: AppConstants.gold2Color),
            ),
          ),
        const SizedBox(height: 24),
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            side: const BorderSide(color: Colors.white38),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            minimumSize: const Size(140, 44),
          ),
          child: Text('Close',
              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }

  Widget _bottomControls() {
    if (_state == CallUiState.ended) {
      return const SizedBox(height: 96);
    }

    if (_state == CallUiState.ringing && !_iAmCaller) {
      // Incoming: DECLINE (red) + ACCEPT (gold) — 72px round targets.
      return Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _roundButton(
              icon: Icons.call_end_rounded,
              color: Colors.redAccent,
              label: 'Decline',
              size: 72,
              onTap: _decline,
            ),
            _roundButton(
              icon: Icons.call_rounded,
              color: AppConstants.goldColor,
              label: 'Accept',
              size: 72,
              onTap: _accept,
            ),
          ],
        ),
      );
    }

    if (_state == CallUiState.ringing && _iAmCaller) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: _roundButton(
          icon: Icons.call_end_rounded,
          color: Colors.redAccent,
          label: 'Cancel',
          size: 68,
          onTap: _cancel,
        ),
      );
    }

    if (_state == CallUiState.connecting) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: _roundButton(
          icon: Icons.call_end_rounded,
          color: Colors.redAccent,
          label: 'End',
          size: 68,
          onTap: _hangUp,
        ),
      );
    }

    // CONNECTED: mute / (video: camera) / speaker / end — all ≥ 56px targets.
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_statusLine != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _statusLine!,
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 12.5, color: AppConstants.gold2Color),
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _roundButton(
                icon: _muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                color:
                    _muted ? Colors.white24 : Colors.white.withValues(alpha: 0.14),
                iconColor: _muted ? Colors.white60 : Colors.white,
                label: _muted ? 'Unmute' : 'Mute',
                size: 60,
                onTap: _toggleMute,
              ),
              // Shabdika 3.0 — camera toggle on video calls only.
              if (_isVideo)
                _roundButton(
                  icon: _cameraOn
                      ? Icons.videocam_rounded
                      : Icons.videocam_off_rounded,
                  color: _cameraOn
                      ? Colors.white.withValues(alpha: 0.14)
                      : Colors.white24,
                  iconColor: _cameraOn ? Colors.white : Colors.white60,
                  label: _cameraOn ? 'Camera' : 'Camera off',
                  size: 60,
                  onTap: _toggleCamera,
                ),
              _roundButton(
                icon: _speakerOn
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                color: _speakerOn
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.white24,
                iconColor: _speakerOn ? Colors.white : Colors.white60,
                label: _speakerOn ? 'Speaker' : 'Earpiece',
                size: 60,
                onTap: _toggleSpeaker,
              ),
              _roundButton(
                icon: Icons.call_end_rounded,
                color: Colors.redAccent,
                label: 'End',
                size: 68,
                onTap: _hangUp,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _roundButton({
    required IconData icon,
    required Color color,
    Color iconColor = Colors.white,
    required String label,
    required double size,
    required VoidCallback onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkResponse(
          onTap: onTap,
          radius: size * 0.8,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: iconColor, size: size * 0.42),
          ),
        ),
        const SizedBox(height: 8),
        Text(label,
            style: GoogleFonts.dmSans(fontSize: 12, color: Colors.white70)),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TICKERS — the 1Hz Timers are owned by these tiny widgets so ONLY the pill
// / ring rebuilds every second (never the whole scaffold). Same reasoning as
// the Task-13 _RoomElapsedTimer in the live room.
// ═══════════════════════════════════════════════════════════════════════════

/// Caller ring countdown — the pill appears after 30s of ringing and fires
/// [onTimeout] exactly once at 0 (auto-miss, server reason 'missed').
class _RingCountdownPill extends StatefulWidget {
  final int totalSeconds;
  final Future<void> Function() onTimeout;

  const _RingCountdownPill({
    required this.totalSeconds,
    required this.onTimeout,
  });

  @override
  State<_RingCountdownPill> createState() => _RingCountdownPillState();
}

class _RingCountdownPillState extends State<_RingCountdownPill> {
  Timer? _timer;
  int _elapsed = 0;
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsed += 1);
      final remaining = widget.totalSeconds - _elapsed;
      if (remaining <= 0 && !_fired) {
        _fired = true;
        _timer?.cancel();
        widget.onTimeout();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.totalSeconds - _elapsed;
    // Per spec: the countdown pill only appears after 30s of ringing.
    if (remaining > widget.totalSeconds - 30) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        'No answer — the call ends in ${remaining}s',
        style: GoogleFonts.dmSans(fontSize: 12.5, color: Colors.white70),
      ),
    );
  }
}

/// CONNECTED stage: avatar wrapped in a thin CircularProgressIndicator ring
/// that depletes with the server quota (remaining/max), plus the live
/// duration text (MM:SS → H:MM:SS past 1h). Owns the 1s Timer; fires
/// [onQuotaReached] exactly once when the quota is exhausted.
///
/// Shabdika 3.0 — [maxSeconds] may be NULL (= unlimited, gold trigger sets
/// max_seconds null for premium callers): the ring stays full, the fire
/// never happens, and a small "Unlimited" tag shows instead.
class _AvatarWithQuota extends StatefulWidget {
  final String name;
  final String imageUrl;
  final int? maxSeconds; // null = unlimited
  final DateTime? startedAt;
  final Future<void> Function() onQuotaReached;

  const _AvatarWithQuota({
    required this.name,
    required this.imageUrl,
    required this.maxSeconds,
    required this.startedAt,
    required this.onQuotaReached,
  });

  @override
  State<_AvatarWithQuota> createState() => _AvatarWithQuotaState();
}

class _AvatarWithQuotaState extends State<_AvatarWithQuota> {
  Timer? _timer;
  int _fallbackTicks = 0;
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _fallbackTicks += 1);
      final max = widget.maxSeconds;
      if (!_fired && max != null && elapsedSeconds >= max) {
        _fired = true;
        _timer?.cancel();
        widget.onQuotaReached();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int get elapsedSeconds {
    final started = widget.startedAt;
    if (started == null) return _fallbackTicks;
    // Server clock vs device clock — clamp any negative skew to 0.
    final e = DateTime.now().toUtc().difference(started).inSeconds;
    return e < 0 ? 0 : e;
  }

  String get _durationText {
    final s = elapsedSeconds;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  @override
  Widget build(BuildContext context) {
    final unlimited = widget.maxSeconds == null;
    final max = unlimited ? 1 : widget.maxSeconds!;
    final remainingRatio =
        unlimited ? 1.0 : (1.0 - elapsedSeconds / max).clamp(0.0, 1.0);
    const size = 168.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size,
          height: size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Thin depleting ring: remaining / max quota (full + static
              // when the call is unlimited).
              SizedBox(
                width: size,
                height: size,
                child: CircularProgressIndicator(
                  value: remainingRatio,
                  strokeWidth: 3,
                  strokeCap: StrokeCap.round,
                  backgroundColor: Colors.white.withValues(alpha: 0.12),
                  valueColor: const AlwaysStoppedAnimation<Color>(
                      AppConstants.goldColor),
                ),
              ),
              Container(
                width: size - 18,
                height: size - 18,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.black,
                ),
                padding: const EdgeInsets.all(3),
                child: UserAvatar(
                  name: widget.name.isEmpty ? 'Writer' : widget.name,
                  imageUrl: widget.imageUrl,
                  radius: (size - 24) / 2,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          _durationText,
          style: GoogleFonts.dmSans(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.5,
            color: Colors.white,
          ),
        ),
        // Unlimited tag for gold/pro rows (max_seconds = null).
        if (unlimited) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.all_inclusive_rounded,
                    size: 13, color: AppConstants.goldColor),
                const SizedBox(width: 4),
                Text('Unlimited',
                    style: GoogleFonts.dmSans(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: AppConstants.goldColor)),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Shabdika 3.0 — compact 1Hz duration ticker for the VIDEO stage overlay.
/// Renders the live call duration and enforces a server quota when one
/// exists (fires [onQuotaReached] exactly once); unlimited calls
/// (max_seconds null) never trigger it.
class _CallDurationTicker extends StatefulWidget {
  final int? maxSeconds; // null = unlimited
  final DateTime? startedAt;
  final Future<void> Function() onQuotaReached;

  const _CallDurationTicker({
    required this.maxSeconds,
    required this.startedAt,
    required this.onQuotaReached,
  });

  @override
  State<_CallDurationTicker> createState() => _CallDurationTickerState();
}

class _CallDurationTickerState extends State<_CallDurationTicker> {
  Timer? _timer;
  int _fallbackTicks = 0;
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _fallbackTicks += 1);
      final max = widget.maxSeconds;
      if (!_fired && max != null && elapsedSeconds >= max) {
        _fired = true;
        _timer?.cancel();
        widget.onQuotaReached();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int get elapsedSeconds {
    final started = widget.startedAt;
    if (started == null) return _fallbackTicks;
    final e = DateTime.now().toUtc().difference(started).inSeconds;
    return e < 0 ? 0 : e;
  }

  String get _durationText {
    final s = elapsedSeconds;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _durationText,
            style: GoogleFonts.dmSans(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.2,
              color: Colors.white,
            ),
          ),
          if (widget.maxSeconds == null) ...[
            const SizedBox(width: 6),
            const Icon(Icons.all_inclusive_rounded,
                size: 13, color: AppConstants.goldColor),
          ],
        ],
      ),
    );
  }
}

/// RINGING/CONNECTING avatar with the looping scale+glow animation driven by
/// the screen's shared 1.6s [pulse] controller.
class _PulsingAvatar extends StatelessWidget {
  final String name;
  final String imageUrl;
  final Animation<double> pulse;

  const _PulsingAvatar({
    required this.name,
    required this.imageUrl,
    required this.pulse,
  });

  @override
  Widget build(BuildContext context) {
    const size = 168.0;
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, child) {
        final t = Curves.easeInOut.transform(pulse.value);
        final scale = 1.0 + 0.06 * t;
        return Transform.scale(
          scale: scale,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: AppConstants.goldColor.withValues(alpha: 0.35 * t),
                  blurRadius: 40 + 30 * t,
                  spreadRadius: 4 + 8 * t,
                ),
              ],
            ),
            child: child,
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.5),
          border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.55),
            width: 2,
          ),
        ),
        child: UserAvatar(
          name: name.isEmpty ? 'Writer' : name,
          imageUrl: imageUrl,
          radius: (size - 18) / 2,
        ),
      ),
    );
  }
}
