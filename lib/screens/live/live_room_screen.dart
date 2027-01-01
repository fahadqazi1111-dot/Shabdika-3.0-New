// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — SHABDIKA PODCAST room (TikTok-style multi-host video live)
//
//   • Up to 4 hosts on camera together (main host + invited co-hosts) —
//     each publishes `zs_<zegoUid>` into Zego room `live_<sessionId>`;
//     everyone plays every host stream into a 1/2/4-cell premium grid.
//     Free accounts run a 2-host stage; Shabdika Gold unlocks the
//     admin-configured maximum (up to 4).
//   • Viewers watch all hosts, comment in the realtime chat rail, send
//     gifts from the existing coin economy and see TikTok-style animations.
//   • The main host has a dedicated Record button (Shabdika Gold only):
//     every host captures its own camera+mic locally (Zego captured-data
//     recorder) and the clips are merged into the host grid with FFmpeg —
//     raw captures only, so the saved MP4 contains the real discussion with
//     NO app UI. The main host can also record a "solo" layout where only
//     their own video fills the screen.
//   • Signaling/presence: Supabase realtime (session row, host roster,
//     comments) + viewer heartbeat RPC.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:io';
import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show RealtimeChannel, Supabase;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:zego_express_engine/zego_express_engine.dart';

import '../../models/live_session_models.dart';
import '../../services/auth_service.dart';
import '../../services/call_keep_alive.dart';
import '../../services/coin_service.dart';
import '../../services/gold_service.dart';
import '../../services/live_local_recorder.dart';
import '../../services/live_service.dart';
import '../../services/supabase_service.dart';
import '../../services/voice_bgm_service.dart';
import '../../utils/camera_permission.dart';
import '../../utils/constants.dart';
import '../../utils/mic_permission.dart';
import '../../widgets/live_gift_effects.dart';
import '../../widgets/user_avatar.dart';
import '../audio/live_room_screen.dart' show ZegoConfig;
import '../gifting/gold_screen.dart';
import 'live_bgm_sheet.dart';
import 'live_gift_sheet.dart';
import 'live_invite_sheet.dart';

class LiveRoomScreen extends StatefulWidget {
  final LiveSession session;
  final String myUid;

  const LiveRoomScreen({super.key, required this.session, required this.myUid});

  @override
  State<LiveRoomScreen> createState() => _LiveRoomScreenState();
}

class _LiveRoomScreenState extends State<LiveRoomScreen> {
  late LiveSession _session;
  List<LiveHost> _hosts = [];
  LiveConfig _config = LiveConfig.fallback;
  bool _isGold = false;

  bool get _isMainHost => _session.hostUid == widget.myUid;
  bool get _iAmHost => _isMainHost || _hosts.any((h) => h.uid == widget.myUid);

  /// Seats on this stage. Free sessions: main host + 1 invited host.
  /// Gold sessions: the admin-configured maximum (≤ 4).
  int get _hostCap {
    final cap = _isGold ? _config.maxHosts : _config.freeMaxHosts;
    return max(min(max(cap, 1), max(_config.maxHosts, 1)), 1);
  }

  /// Recording requires an active Shabdika Gold (admins always allowed).
  bool get _canRecord => !_config.recordingGoldOnly || _isGold;

  // ── Zego state ───────────────────────────────────────────────────────────
  bool _engineReady = false;
  bool _roomLoggedIn = false;
  bool _publishing = false;

  /// Set the moment this device DECIDES to publish (permission gates passed,
  /// before any await) — a realtime roster refresh firing during the async
  /// publish setup must never start a second publish. Reset on teardown.
  bool _publishRequested = false;
  bool _cameraOn = true;
  bool _micOn = true;
  String? _cameraHint; // shown only after a real denial
  Widget? _localCanvas;
  int? _localViewId;
  bool _previewStarted = false;
  final Map<String, Widget> _remoteCanvases = {}; // streamId → canvas widget
  final Map<String, int> _remoteViewIds = {}; // streamId → viewId
  final Set<String> _playingStreams = {}; // streamIds actively playing

  /// Sentinel for "canvas queued, stream not rendering yet" — lets the grid
  /// show a friendly connecting state instead of a dead black cell.
  static const Widget _kCanvasPlaceholder = SizedBox.expand();

  // ── Media self-healing ───────────────────────────────────────────────────
  // The host sees their own camera via the LOCAL preview even when publishing
  // silently fails — which used to leave every viewer on a black screen with
  // no audio. These watchdogs confirm the stream really reached the Zego room
  // and restart publishing / playing when it did not.
  bool _publishConfirmed = false; // my stream is really in the room
  int _publishAttempts = 0;
  Timer? _publishWatchdog;
  Timer? _playWatchdog;
  final Map<String, int> _playRetries = {};

  // ── Realtime / timers ────────────────────────────────────────────────────
  RealtimeChannel? _sessionCh;
  RealtimeChannel? _hostsCh;
  RealtimeChannel? _commentsCh;
  Timer? _heartbeat;
  Timer? _elapsed;

  // ── Chat + gifts ─────────────────────────────────────────────────────────
  final List<LiveComment> _comments = [];
  final TextEditingController _chatCtrl = TextEditingController();
  final GlobalKey<LiveGiftOverlayState> _giftOverlayKey =
      GlobalKey<LiveGiftOverlayState>();
  LiveGiftEvent? _lastGiftEvent;
  DateTime _lastGiftAt = DateTime.fromMillisecondsSinceEpoch(0);
  final ScrollController _chatScroll = ScrollController();
  int _viewers = 0;

  // ── Recording (local pipeline — every host captures its own clip) ─────
  bool _recordingBusy = false;
  bool _processingRecording = false;
  int _myOffsetMs = 0;
  bool _myChunkStarted = false;

  // Shabdika 3.0 — whether camera PERMISSION was granted on this device for
  // this session (independent of the on/off toggle). Drives the local chunk
  // recorder: an A/V recording keeps gaining video even when the camera is
  // switched on mid-session, so both hosts always land in the recording.
  bool _cameraAllowed = true;
  final List<String> _myChunkStoragePaths = [];

  // ── YouTube LIVE — the "0 minutes" mode (rev 18) ────────────────────────
  // When the admin sets the in-app recording duration to 0, the podcast
  // records NOTHING in-app: the main host's published stream relays (RTMP)
  // LIVE to a YouTube broadcast while the room is on air. The app keeps
  // only mid-stream thumbnails — the episode itself lives on YouTube.
  // Any failure falls back to the normal local-recording pipeline so the
  // session is never lost.
  bool _ytLiveActive = false;
  bool _ytLiveFallback = false;
  bool _ytLiveMode = false; // true from successful start until finish begins
  String _ytBroadcastId = '';
  String _ytIngestUrl = '';
  final List<File> _ytSnapshots = [];
  Timer? _ytSnapTimer;
  int _ytSnapCount = 0;
  DateTime? _ytLiveStartedAt;
  Future<void>? _ytFinishFuture;

  bool _ended = false;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    _session = widget.session;
    _viewers = _session.viewerCount;
    _bootstrap();
  }

  bool get _recordingActive =>
      _session.recordingStatus == 'recording' ||
      _session.recordingStatus == 'stopping';

  Future<void> _bootstrap() async {
    // Refresh the row — the widget's session object may be stale (a host
    // joining mid-recording must see recordingStatus == 'recording').
    final fresh = await LiveService.instance.getSession(_session.id);
    if (!mounted) return;
    if (fresh != null) {
      final prev = _session.recordingStatus;
      setState(() => _session = fresh);
      _onRecordingSideEffects(prev, fresh);
    }

    // Stage cap (free 2 hosts / Gold admin-max) + recording entitlement.
    unawaited(_loadEntitlements());

    // 1Hz refresh for EVERYONE — the LIVE-elapsed and REC timers must tick
    // smoothly for hosts AND viewers (they used to freeze for anyone who was
    // not the main host mid-recording).
    _elapsed = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });

    // The host ROSTER decides viewer vs co-host — it must be loaded BEFORE
    // the engine mode is chosen. The roster used to be fetched after the
    // engine decision, so a freshly-arrived co-host always evaluated as a
    // viewer (`_iAmHost` false on an empty list), started a play-only
    // engine, and the later upgrade check saw `_engineReady == true` and
    // never published them — invited co-hosts were stuck as listeners.
    await _loadHosts();

    // Viewers start a play-only engine (hosts already went live through
    // _loadHosts → _goLiveHost). Any stream discovered afterwards still
    // arrives through onRoomStreamUpdate and the play watchdogs.
    if (!_iAmHost && !_engineReady && !_ended) {
      await _startEngine(playOnly: true);
    }

    // Everyone (hosts included) contributes to the presence count.
    _heartbeat = Timer.periodic(
        const Duration(seconds: 10), (_) => unawaited(_doHeartbeat()));
    unawaited(_doHeartbeat());

    _subscribeRealtime();
  }

  /// Stage limits + entitlements: admin config (max hosts, recording gate)
  /// and the viewer's own Shabdika Gold status.
  Future<void> _loadEntitlements() async {
    final cfg = await LiveService.instance.loadConfig();
    final gold = await GoldService.instance.fetchStatus();
    if (!mounted) return;
    setState(() {
      _config = cfg;
      _isGold = gold['isGold'] == true || gold['isPro'] == true;
    });
  }

  Future<void> _loadHosts() async {
    final hosts = await LiveService.instance.hosts(_session.id);
    if (!mounted) return;
    setState(() => _hosts = hosts);

    // A user who accepted an invite becomes a co-host live — from either
    // starting point: no engine yet (full host path with permission gate) or
    // a play-only engine already running (in-place publish upgrade). This is
    // what makes an invited co-host a REAL host with mic/camera controls.
    if (!_publishing && !_publishRequested && _iAmHost && !_ended) {
      if (!_engineReady) {
        await _goLiveHost();
      } else {
        await _upgradeToPublishing();
      }
    }
    // Make sure every other host's stream is playing (canvases need a live
    // engine; before one exists the streams are ensured in _startEngine).
    if (_engineReady) {
      for (final h in hosts) {
        final sid = LiveService.streamForUid(h.uid);
        if (sid != LiveService.streamForUid(widget.myUid)) {
          _ensureRemoteCanvas(sid);
        }
      }
    }
  }

  Future<void> _doHeartbeat() async {
    if (_ended || !mounted) return;
    final n = await LiveService.instance.heartbeat(_session.id);
    if (mounted && n > 0 && n != _viewers) setState(() => _viewers = n);
  }

  void _subscribeRealtime() {
    _sessionCh = LiveService.instance.subscribeSession(_session.id, (s) {
      if (!mounted) return;
      final wasLive = _session.isLive;
      final prevStatus = _session.recordingStatus;
      setState(() => _session = s);
      _onRecordingSideEffects(prevStatus, s);
      if (wasLive && !s.isLive && !_ended) _onSessionEnded();
    });
    _hostsCh =
        LiveService.instance.subscribeHosts(_session.id, () => _loadHosts());
    _commentsCh = LiveService.instance.subscribeComments(_session.id, _onComment);
  }

  // ═══════════════════════════════════════════════════════════════
  // LOCAL RECORDING — every host captures its own clip
  // ═══════════════════════════════════════════════════════════════

  /// Session-row side effects shared by hosts and viewers: publishing hosts
  /// start/stop their local clip recorder, finished recordings clean up the
  /// raw uploads of this device.
  void _onRecordingSideEffects(String prevStatus, LiveSession s) {
    // Recording became active → mode split (rev 18):
    //   in-app seconds == 0 → YouTube LIVE: the MAIN host relays the room's
    //     published stream to YouTube; nothing is recorded locally.
    //   otherwise → every publishing host records its own clip. In the
    //     'main' (solo) layout only the main host's device records —
    //     co-host clips would never appear in the merged video anyway.
    if (s.recordingStatus == 'recording' &&
        prevStatus != 'recording' &&
        s.recordingStartedAt != null) {
      final ytLiveMode = s.recordingInAppSeconds == 0;
      if (ytLiveMode && _isMainHost && _publishing && !_ended) {
        unawaited(_startYouTubeLiveMode());
      } else if (!ytLiveMode || _ytLiveFallback) {
        final shouldRecord = _publishing &&
            (s.recordingLayout != 'main' || _isMainHost) &&
            !_myChunkStarted &&
            !_ended;
        if (shouldRecord) {
          _myChunkStarted = true;
          unawaited(_startMyChunk());
        }
      }
    }
    // Recording stopped → finish the YouTube live, or hand the clip in.
    if (prevStatus == 'recording' &&
        s.recordingStatus != 'recording') {
      if (_ytLiveMode) {
        unawaited(_finishYouTubeLiveOnce());
      } else if (LiveChunkRecorder.instance.isRecording &&
          LiveChunkRecorder.instance.sessionId == s.id) {
        _handInMyChunk();
      }
    }
    // Recording SAVED → delete this device's raw uploads (best effort).
    // 'failed' keeps the raw clips in storage — a retry from Podcast →
    // Recordings needs exactly those clips to succeed.
    if (s.recordingStatus == 'saved' && _myChunkStoragePaths.isNotEmpty) {
      final paths = List<String>.from(_myChunkStoragePaths);
      _myChunkStoragePaths.clear();
      unawaited(_deleteStorageObjects(paths));
    }
  }

  /// Measures this device's clock against the server (half-RTT corrected)
  /// and starts the local clip recorder at the right spot on the session
  /// timeline. Works for the main host AND for co-hosts joining
  /// mid-recording.
  Future<void> _startMyChunk() async {
    final startedAt = _session.recordingStartedAt;
    if (startedAt == null || !_publishing) return;
    try {
      final t0 = DateTime.now();
      final serverMs = await LiveService.instance.serverTime();
      final t1 = DateTime.now();
      final deviceAtServer =
          t0.millisecondsSinceEpoch + t1.difference(t0).inMilliseconds ~/ 2;
      final skew = deviceAtServer - serverMs;
      _myOffsetMs = max(
          0,
          DateTime.now().millisecondsSinceEpoch -
              skew -
              startedAt.millisecondsSinceEpoch);
    } catch (_) {
      _myOffsetMs = 0;
    }
    final ok = await LiveChunkRecorder.instance.start(
      sessionId: _session.id,
      cameraAllowed: _cameraAllowed,
      offsetSec: _myOffsetMs / 1000.0,
    );
    if (!ok && mounted && _isMainHost) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('This device could not join the recording — '
            'your video will be missing from it'),
        backgroundColor: Colors.redAccent,
      ));
    }
  }

  /// Stops the local recorder and uploads + registers the clip in the
  /// background (the job survives leaving the room).
  void _handInMyChunk() {
    final sessionId = _session.id;
    unawaited(LiveService.instance
        .submitMyChunk(sessionId,
            offsetMs: _myOffsetMs, cameraOn: _cameraOn)
        .then((paths) {
      if (paths.isNotEmpty) _myChunkStoragePaths.addAll(paths);
    }));
  }

  Future<void> _deleteStorageObjects(List<String> paths) async {
    try {
      await Supabase.instance.client.storage.from('post_media').remove(paths);
    } catch (e) {
      debugPrint('chunk cleanup: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // YouTube LIVE — "0 minutes" mode (rev 18)
  // ═══════════════════════════════════════════════════════════════

  /// Relays this host's published stream LIVE to YouTube for the whole
  /// session. Every failure degrades gracefully to the local recorder so a
  /// broken YouTube setup can never cost the room its episode.
  Future<void> _startYouTubeLiveMode() async {
    _ytLiveStartedAt = DateTime.now();
    _ytSnapshots.clear();
    _ytSnapCount = 0;
    try {
      final created = await LiveService.instance.youtubeLiveCreate(
        _session.id,
        title: '${_session.hostName} — ${_session.title} (Shabdika Podcast LIVE)',
      );
      if (mounted == false) return;
      _ytBroadcastId = created.$1;
      _ytIngestUrl = created.$2;

      // Relay the Zego RTC stream to YouTube's RTMP ingest. The room keeps
      // its normal low-latency audience path — the relay is additive.
      final myStreamId = LiveService.streamForUid(widget.myUid);
      final relay = await ZegoExpressEngine.instance
          .addPublishCdnUrl(myStreamId, _ytIngestUrl);
      if (relay.errorCode != 0) {
        throw Exception('CDN relay refused (code ${relay.errorCode})');
      }

      _ytLiveActive = true;
      _ytLiveMode = true;
      unawaited(LiveService.instance
          .youtubeLiveMarkStarted(_session.id, _ytBroadcastId));

      // Mid-stream thumbnails: an early frame plus one every 3 minutes —
      // at stop time the frame closest to the MIDDLE of the broadcast wins.
      _scheduleYtSnapshot(const Duration(seconds: 45));
      _ytSnapTimer = Timer.periodic(const Duration(minutes: 3), (_) {
        _captureYtSnapshot();
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Going LIVE on YouTube — the podcast is streaming '
              'to your channel right now'),
          backgroundColor: AppConstants.inkColor,
        ));
      }
    } catch (e) {
      debugPrint('YouTube live start failed: $e');
      _ytLiveActive = false;
      _ytBroadcastId = '';
      _ytIngestUrl = '';
      // GRACEFUL FALLBACK — record in-app instead (full span is saved).
      _ytLiveFallback = true;
      if (mounted) {
        // rev 19 — the service throws the REAL reason (liveStreamingNotEnabled,
        // missing scope, …); show it clean instead of "Exception: …".
        final why = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('YouTube live unavailable ($why) — recording in-app '
              'instead; it will upload after saving'),
          backgroundColor: Colors.redAccent,
        ));
      }
      unawaited(_startMyChunk());
    }
  }

  void _scheduleYtSnapshot(Duration delay) {
    Future.delayed(delay, () {
      if (_ytLiveActive && !_ended) _captureYtSnapshot();
    });
  }

  /// Grabs the current frame of THIS host's published stream. Non-fatal.
  Future<void> _captureYtSnapshot() async {
    try {
      final res = await ZegoExpressEngine.instance.takePublishStreamSnapshot();
      final img = res.image;
      if (res.errorCode != 0 || img == null) return;
      final dir = await getTemporaryDirectory();
      final f = File(
          '${dir.path}/live_ytthumb_${_session.id}_${_ytSnapCount++}.jpg')
        ..writeAsBytesSync(img.bytes);
      _ytSnapshots.add(f);
    } catch (e) {
      debugPrint('YT snapshot: $e');
    }
  }

  /// Ends the YouTube live: relay off, mid-broadcast thumbnail uploaded
  /// (YouTube + app), broadcast completed, session flipped to saved with
  /// the thumbnail + YouTube link. Fully non-fatal. Concurrent triggers
  /// (stop echo, session end, leaving) share ONE job via [finishOnce].
  Future<void> _finishYouTubeLiveOnce() {
    final running = _ytFinishFuture;
    if (running != null) return running;
    final job = _finishYouTubeLiveMode();
    _ytFinishFuture = job;
    return job;
  }

  Future<void> _finishYouTubeLiveMode() async {
    final active = _ytLiveMode;
    _ytSnapTimer?.cancel();
    _ytSnapTimer = null;
    _ytLiveMode = false;
    _ytLiveActive = false;
    if (!active || _ytBroadcastId.isEmpty) {
      if (_ytLiveFallback &&
          LiveChunkRecorder.instance.isRecording &&
          LiveChunkRecorder.instance.sessionId == _session.id) {
        _handInMyChunk();
      }
      return;
    }
    if (_ytIngestUrl.isNotEmpty) {
      try {
        final myStreamId = LiveService.streamForUid(widget.myUid);
        await ZegoExpressEngine.instance
            .removePublishCdnUrl(myStreamId, _ytIngestUrl);
      } catch (_) {}
    }

    // The thumbnail closest to the MIDDLE of the broadcast is the one used.
    File? thumb;
    if (_ytSnapshots.isNotEmpty) {
      final span = _ytLiveStartedAt == null
          ? null
          : DateTime.now().difference(_ytLiveStartedAt!);
      if (span == null) {
        thumb = _ytSnapshots[_ytSnapshots.length ~/ 2];
      } else {
        final midMs = span.inMilliseconds ~/ 2;
        thumb = _ytSnapshots.first;
        var bestDelta = 1 << 60;
        var t = _ytLiveStartedAt!;
        for (final f in _ytSnapshots) {
          final shotAt = f.lastModifiedSync();
          final delta =
              (shotAt.difference(t).inMilliseconds - midMs).abs();
          if (delta < bestDelta) {
            bestDelta = delta;
            thumb = f;
          }
        }
      }
    }

    final elapsed = _ytLiveStartedAt == null
        ? 0
        : DateTime.now().difference(_ytLiveStartedAt!).inSeconds;
    final url = 'https://youtube.com/watch?v=$_ytBroadcastId';

    // 1. Thumbnail → YouTube broadcast (base64 through the edge function).
    if (thumb != null) {
      try {
        await LiveService.instance
            .youtubeLiveThumbnail(_ytBroadcastId, await thumb.readAsBytes());
      } catch (e) {
        debugPrint('YT live thumbnail: $e');
      }
    }
    // 2. Thumbnail → app storage (the Recordings grid uses this).
    String? thumbUrl;
    if (thumb != null) {
      try {
        thumbUrl = await SupabaseService.instance.uploadMedia(
            file: thumb, path: 'covers', bucket: 'post_media');
      } catch (e) {
        debugPrint('YT live thumb upload: $e');
      }
    }
    // 3. Complete the broadcast → YouTube archives the episode (autoStop
    //    usually already did; 403/409 answers are treated as done).
    unawaited(LiveService.instance.youtubeLiveComplete(_ytBroadcastId));
    // 4. Flip the session row — thumbnail + link, exactly like an upload.
    await LiveService.instance.youtubeLiveSaved(
      _session.id,
      broadcastId: _ytBroadcastId,
      url: url,
      thumbUrl: thumbUrl,
      durationSeconds: elapsed,
    );

    for (final f in _ytSnapshots) {
      try {
        await f.delete();
      } catch (_) {}
    }
    _ytSnapshots.clear();
    _ytBroadcastId = '';
    _ytIngestUrl = '';
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(thumbUrl != null
            ? 'YouTube live ended — the episode and its thumbnail are saved'
            : 'YouTube live ended — the episode is saved on YouTube'),
        backgroundColor: AppConstants.inkColor,
      ));
    }
  }

  void _onComment(LiveComment c) {
    if (!mounted) return;
    setState(() {
      _comments.add(c);
      if (_comments.length > 80) _comments.removeRange(0, _comments.length - 80);
    });
    _scrollChatToBottom();

    if (c.isGift) {
      final now = DateTime.now();
      int combo = 1;
      if (_lastGiftEvent != null &&
          _lastGiftEvent!.senderName == c.name &&
          _lastGiftEvent!.emoji == (c.giftEmoji ?? '🎁') &&
          now.difference(_lastGiftAt).inMilliseconds < 2500) {
        combo = _lastGiftEvent!.combo + 1;
      }
      _lastGiftEvent = LiveGiftEvent(
        senderName: c.name,
        recipientName: c.recipientName ?? 'Host',
        emoji: c.giftEmoji ?? '🎁',
        giftName: c.giftName ?? 'Gift',
        animation: c.giftAnimation,
        coins: c.coins,
        combo: combo,
      );
      _lastGiftAt = now;
      _giftOverlayKey.currentState?.show(_lastGiftEvent!);
    }
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chatScroll.hasClients) {
        _chatScroll.animateTo(
          _chatScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  // ═════════════════════════════════════════════════════════════════════════
  // ZEGO ENGINE
  // ═════════════════════════════════════════════════════════════════════════

  /// Permission gate + engine start for hosts (main + co-hosts).
  Future<void> _goLiveHost() async {
    if (_engineReady || _publishRequested || _ended) return;

    final micOk = await ensureMicPermission(context: context, feature: 'live');
    if (!mounted || _ended) return;
    if (!micOk) {
      setState(() {
        _cameraHint = 'Microphone permission is off — enable it to speak on the live.';
      });
      return;
    }

    final cam = await ensureCameraPermission(context: context, feature: 'live');
    if (!mounted || _ended) return;
    setState(() {
      if (cam == CameraPermissionResult.granted) {
        _cameraOn = true;
        _cameraAllowed = true;
        _cameraHint = null;
      } else {
        // Audio-only hosting: the live continues, video degrades gracefully.
        _cameraOn = false;
        _cameraAllowed = false;
        _cameraHint =
            'Camera permission is off — your video will be unavailable.';
      }
    });

    _publishRequested = true;
    await _startEngine(playOnly: false);
  }

  /// Upgrades a play-only engine (this device joined as a viewer) into a
  /// publishing co-host WITHOUT re-logging into the room: same permission
  /// gates as the fresh host path, then video config + camera + preview +
  /// publish on the existing room session. This is the invited co-host's
  /// path to real host controls when their engine was already running.
  Future<void> _upgradeToPublishing() async {
    if (_publishing || _publishRequested || !_engineReady || _ended) return;
    if (!_roomLoggedIn) {
      // Engine exists but the room login never completed — the full path
      // would hang the same way; nothing to upgrade safely.
      return;
    }

    final micOk = await ensureMicPermission(context: context, feature: 'live');
    if (!mounted || _ended) return;
    if (!micOk) {
      setState(() {
        _cameraHint =
            'Microphone permission is off — enable it to speak on the live.';
      });
      return;
    }

    final cam = await ensureCameraPermission(context: context, feature: 'live');
    if (!mounted || _ended) return;
    setState(() {
      if (cam == CameraPermissionResult.granted) {
        _cameraOn = true;
        _cameraAllowed = true;
        _cameraHint = null;
      } else {
        // Audio-only co-hosting: voice reaches everyone, video degrades to
        // the avatar + camera-off badge (synced to the roster).
        _cameraOn = false;
        _cameraAllowed = false;
        _cameraHint =
            'Camera permission is off — you are on the stage with audio only.';
      }
    });

    _publishRequested = true;
    unawaited(CallKeepAlive.start());
    await _beginPublishing();
  }

  Future<void> _startEngine({required bool playOnly}) async {
    if (_engineReady || _ended) return;
    _engineReady = true;

    if (!playOnly) unawaited(CallKeepAlive.start());
    unawaited(WakelockPlus.enable());

    final myZegoId = LiveService.zegoUid(widget.myUid);
    final myStreamId = LiveService.streamForUid(widget.myUid);

    try {
      await ZegoExpressEngine.createEngineWithProfile(ZegoEngineProfile(
        ZegoConfig.appId,
        // Broadcast scenario: optimized for live viewing with many audience
        // members while still allowing every room user to publish (the
        // up-to-4 co-hosts do exactly that).
        ZegoScenario.Broadcast,
        appSign: ZegoConfig.appSign,
      ));
    } catch (e) {
      // Engine is a singleton — if a call/room created it, reuse it.
      debugPrint('createEngine (continuing on existing engine): $e');
    }
    // Shabdika 3.0 rev 14 (green-line fix, layer 1) — force SOFTWARE
    // encoding for everything this engine encodes. The saved podcast
    // recording is written by Zego's native record module from the encode
    // pipeline, and a class of device hardware encoders (confirmed on
    // Samsung Galaxy A52s 5G / Android 14) produces damaged GOPs that
    // render as green horizontal bands in the saved MP4. Zego's own docs
    // name hardware encoding as the model-specific culprit ("hard-coded
    // support is not particularly good for a few models"); at 720p/15fps
    // the software encoder is comfortably fast and its output decodes
    // cleanly on every device. Explicitly OFF — never trust model defaults.
    try {
      await ZegoExpressEngine.instance.enableHardwareEncoder(false);
    } catch (e) {
      debugPrint('enableHardwareEncoder(false) skipped: $e');
    }
    if (!mounted || _ended) return;

    _assignZegoHandlers();

    final myName = AuthService.instance.currentProfile?.name ?? 'Writer';
    // Rev 26 — loginRoom with retry: transient room-server / network
    // failures self-heal instead of blocking the host/audience, and the
    // real Zego error code is shown in the hint (release builds have no
    // debugPrint logs to diagnose from).
    var login = await ZegoExpressEngine.instance.loginRoom(
      LiveService.roomForSession(_session.id),
      ZegoUser(myZegoId, myName),
      config: ZegoRoomConfig.defaultConfig(),
    );
    for (var attempt = 1; login.errorCode != 0 && attempt <= 2; attempt++) {
      if (!mounted || _ended) return;
      debugPrint('loginRoom attempt $attempt failed: '
          '${login.errorCode} — retrying');
      await Future.delayed(Duration(milliseconds: 1200 * attempt));
      if (!mounted || _ended) return;
      login = await ZegoExpressEngine.instance.loginRoom(
        LiveService.roomForSession(_session.id),
        ZegoUser(myZegoId, myName),
        config: ZegoRoomConfig.defaultConfig(),
      );
    }
    if (login.errorCode != 0) {
      debugPrint('loginRoom failed: ${login.errorCode}');
      if (mounted) {
        setState(() => _cameraHint =
            'Could not connect to the live stream. (error ${login.errorCode})');
      }
      return;
    }
    if (!mounted || _ended) return;
    // Inside the room from here on — queued remote streams can now start.
    _roomLoggedIn = true;

    await ZegoExpressEngine.instance.setAudioConfig(
        ZegoAudioConfig.preset(ZegoAudioConfigPreset.HighQuality));
    await ZegoExpressEngine.instance.enableAEC(true);
    await ZegoExpressEngine.instance.enableAGC(true);
    await ZegoExpressEngine.instance.enableANS(true);
    // Live audio must come out of the loudspeaker (not the earpiece).
    await ZegoExpressEngine.instance.setAudioRouteToSpeaker(true);

    if (!playOnly) {
      await _beginPublishing();
    }

    // Keep healing the play side for as long as the room is open: canvases
    // created before login, streams that arrived while the app was busy, or
    // a silent play failure are all recovered by re-flushing.
    _playWatchdog?.cancel();
    _playWatchdog = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!_roomLoggedIn || !mounted) return;
      // Recreate canvases that never produced a render view (stuck creation
      // would otherwise leave the cell black forever).
      for (final streamId in _remoteCanvases.keys.toList()) {
        if (!_remoteViewIds.containsKey(streamId) &&
            !_playingStreams.contains(streamId)) {
          _remoteCanvases.remove(streamId);
          _ensureRemoteCanvas(streamId);
        }
      }
      _flushPendingPlays();
    });

    // Play the host streams that already exist (queued during bootstrap —
    // canvases are created before loginRoom, so the actual play must wait
    // until we are inside the room).
    for (final h in _hosts) {
      final sid = LiveService.streamForUid(h.uid);
      if (sid != myStreamId) _ensureRemoteCanvas(sid);
    }
    _flushPendingPlays();
  }

  /// The publish side of going live: video config, camera, local preview,
  /// startPublishingStream + the publish watchdog. Runs AFTER the room login
  /// — both the fresh-host path (_startEngine) and the viewer→co-host
  /// upgrade (_upgradeToPublishing) call it on the logged-in room session.
  Future<void> _beginPublishing() async {
    final myStreamId = LiveService.streamForUid(widget.myUid);
    await ZegoExpressEngine.instance
        .setVideoConfig(ZegoVideoConfig.preset(ZegoVideoConfigPreset.Preset720P));
    await ZegoExpressEngine.instance.enableCamera(_cameraOn);
    _ensureLocalCanvas();
    _publishConfirmed = false;
    await ZegoExpressEngine.instance.startPublishingStream(myStreamId,
        channel: ZegoPublishChannel.Main);
    if (mounted) setState(() => _publishing = true);
    _armPublishWatchdog();
    // Sync the real mic/camera state into the roster so EVERY participant's
    // grid shows the correct badges (main host and co-hosts alike) — no-op
    // when the 20261215000001 migration is not applied yet.
    unawaited(LiveService.instance.updateMyMediaState(_session.id,
        cameraOn: _cameraOn, micOn: _micOn));
    // A host that went live while a recording is already running must join
    // it (co-hosts joining mid-live, or the app restarted mid-session).
    if (_recordingActive &&
        _session.recordingStatus == 'recording' &&
        (_session.recordingLayout != 'main' || _isMainHost) &&
        !_myChunkStarted) {
      _myChunkStarted = true;
      unawaited(_startMyChunk());
    }
  }

  /// Confirms within 7 s that this device's stream really reached the room
  /// (onRoomStreamUpdate Add / PublisherState Publish). If not, publishing is
  /// restarted automatically — the local preview works even when publishing
  /// silently fails, which used to strand every viewer on a black screen.
  void _armPublishWatchdog() {
    _publishWatchdog?.cancel();
    _publishWatchdog = Timer(const Duration(seconds: 7), () async {
      if (!mounted || _ended || !_publishing || _publishConfirmed) return;
      _publishAttempts++;
      if (_publishAttempts > 10) {
        setState(() =>
            _cameraHint = 'Live connection is unstable — trying to reconnect…');
        return;
      }
      debugPrint('publish watchdog: stream not in room — restarting '
          '(attempt $_publishAttempts)');
      await _restartPublishing();
      _armPublishWatchdog();
    });
  }

  Future<void> _restartPublishing() async {
    if (!_publishing || _ended) return;
    final myStreamId = LiveService.streamForUid(widget.myUid);
    try {
      await ZegoExpressEngine.instance
          .stopPublishingStream(channel: ZegoPublishChannel.Main);
      if (_cameraOn) {
        await ZegoExpressEngine.instance.enableCamera(true);
      }
      await ZegoExpressEngine.instance.startPublishingStream(myStreamId,
          channel: ZegoPublishChannel.Main);
      _publishConfirmed = false;
    } catch (e) {
      debugPrint('restartPublishing: $e');
    }
  }

  void _ensureLocalCanvas() {
    if (_localCanvas != null) return;
    ZegoExpressEngine.instance
        .createCanvasView((viewId) {
          _localViewId = viewId;
          if (_cameraOn && !_previewStarted && _engineReady) {
            ZegoExpressEngine.instance.startPreview(
                canvas: ZegoCanvas(viewId, viewMode: ZegoViewMode.AspectFill));
            _previewStarted = true;
          }
        })
        .then((w) {
          if (mounted) setState(() => _localCanvas = w);
        })
        .catchError((e) {
          debugPrint('createCanvasView(local): $e');
          return null;
        });
  }

  /// Creates (once) the render canvas for a remote host stream and starts
  /// playing it as soon as BOTH the canvas view and the room login exist.
  /// Streams discovered before `loginRoom` completes stay queued — calling
  /// startPlayingStream before joining the room silently fails, which used
  /// to leave viewers with a black grid and no audio.
  void _ensureRemoteCanvas(String streamId) {
    final alreadyQueued = _remoteCanvases.containsKey(streamId);
    if (!alreadyQueued) {
      _remoteCanvases[streamId] = _kCanvasPlaceholder; // placeholder
      ZegoExpressEngine.instance
          .createCanvasView((viewId) {
            _remoteViewIds[streamId] = viewId;
            _maybePlayRemote(streamId, viewId);
          })
          .then((w) {
            if (w != null && mounted) setState(() => _remoteCanvases[streamId] = w);
            // Canvas arrived after the room login — play now.
            _maybePlayRemote(streamId);
          })
          .catchError((e) {
            debugPrint('createCanvasView($streamId): $e');
            if (mounted) setState(() => _remoteCanvases.remove(streamId));
          });
    }
    _maybePlayRemote(streamId);
  }

  /// Plays [streamId] when the canvas view exists and we are logged into the
  /// room; otherwise it stays queued until the missing piece arrives.
  void _maybePlayRemote(String streamId, [int? viewId]) {
    if (_playingStreams.contains(streamId)) return;
    final vid = viewId ?? _remoteViewIds[streamId];
    if (vid == null || !_roomLoggedIn) return; // still queued
    _playingStreams.add(streamId);
    ZegoExpressEngine.instance
        .startPlayingStream(streamId,
            canvas: ZegoCanvas(vid, viewMode: ZegoViewMode.AspectFill))
        .catchError((e) {
      debugPrint('startPlayingStream($streamId): $e');
      _playingStreams.remove(streamId);
    });
  }

  /// Starts (or restarts) every queued remote stream — called right after
  /// loginRoom and whenever the room delivers new streams.
  void _flushPendingPlays() {
    for (final streamId in _remoteCanvases.keys.toList()) {
      _maybePlayRemote(streamId);
    }
  }

  void _assignZegoHandlers() {
    ZegoExpressEngine.onRoomStreamUpdate =
        (String roomID, ZegoUpdateType updateType, List<ZegoStream> streamList,
            Map<String, dynamic> extendedData) {
      if (roomID != LiveService.roomForSession(_session.id)) return;
      if (updateType == ZegoUpdateType.Add) {
        for (final s in streamList) {
          if (s.streamID == LiveService.streamForUid(widget.myUid)) {
            // My own stream reached the room — publishing is confirmed.
            if (!_publishConfirmed && mounted) {
              setState(() => _publishConfirmed = true);
            }
            continue;
          }
          _ensureRemoteCanvas(s.streamID);
        }
        _flushPendingPlays();
      } else if (updateType == ZegoUpdateType.Delete) {
        for (final s in streamList) {
          if (!_remoteCanvases.containsKey(s.streamID)) continue;
          ZegoExpressEngine.instance.stopPlayingStream(s.streamID);
          _playingStreams.remove(s.streamID);
          if (mounted) {
            setState(() {
              _remoteCanvases.remove(s.streamID);
              _remoteViewIds.remove(s.streamID);
            });
          }
        }
      }
    };
    ZegoExpressEngine.onRoomStateUpdate =
        (String roomID, ZegoRoomState state, int errorCode,
            Map<String, dynamic> extendedData) {
      if (roomID != LiveService.roomForSession(_session.id)) return;
      debugPrint('Zego room $roomID → $state (err $errorCode)');
      if (state == ZegoRoomState.Connecting) {
        // The SDK is re-connecting after a drop — queued plays resume once
        // the room is Connected again.
        _playingStreams.clear();
      } else if (state == ZegoRoomState.Connected) {
        _flushPendingPlays();
      }
    };
    ZegoExpressEngine.onPublisherStateUpdate =
        (String streamID, ZegoPublisherState state, int errorCode,
            Map<String, dynamic> extendedData) {
      if (state == ZegoPublisherState.Publishing) {
        if (!_publishConfirmed && mounted) {
          setState(() => _publishConfirmed = true);
        }
        return;
      }
      if (state == ZegoPublisherState.NoPublish) {
        debugPrint('Zego publish $streamID err $errorCode — restarting');
        _publishConfirmed = false;
        if (mounted && !_ended && errorCode != 0) {
          Future.delayed(const Duration(seconds: 2), _restartPublishing);
        }
      }
    };
    ZegoExpressEngine.onPlayerStateUpdate =
        (String streamID, ZegoPlayerState state, int errorCode,
            Map<String, dynamic> extendedData) {
      if (errorCode != 0) {
        debugPrint('Zego play $streamID err $errorCode');
        // Retry with backoff — the stream may have arrived before we were
        // ready, or the CDN handshake failed once.
        _playingStreams.remove(streamID);
        final tries = (_playRetries[streamID] ?? 0) + 1;
        _playRetries[streamID] = tries;
        if (tries <= 5 && _roomLoggedIn && mounted) {
          Future.delayed(Duration(seconds: 2 * tries), () {
            if (mounted &&
                _roomLoggedIn &&
                _remoteCanvases.containsKey(streamID) &&
                !_playingStreams.contains(streamID)) {
              _maybePlayRemote(streamID);
            }
          });
        }
      } else if (state == ZegoPlayerState.Playing) {
        _playRetries.remove(streamID);
      } else if (state == ZegoPlayerState.NoPlay) {
        _playingStreams.remove(streamID);
      }
    };
  }

  // Shabdika 3.0 — front/back camera selection (Zego defaults to front).
  bool _useFrontCamera = true;

  /// Flips the podcast camera between front and back. Works while publishing
  /// and while the camera is toggled off — the choice applies to the next
  /// preview/publish too. The Admin/Gold start gate is untouched (this only
  /// changes which lens an already-hosting host uses).
  Future<void> _switchCamera() async {
    final next = !_useFrontCamera;
    try {
      await ZegoExpressEngine.instance.useFrontCamera(next,
          channel: ZegoPublishChannel.Main);
      _useFrontCamera = next;
      // Restart the local preview so the flip is visible immediately.
      if (_publishing && _cameraOn && _localViewId != null) {
        try {
          await ZegoExpressEngine.instance.stopPreview();
        } catch (_) {}
        await ZegoExpressEngine.instance.startPreview(
            canvas: ZegoCanvas(_localViewId!, viewMode: ZegoViewMode.AspectFill));
        _previewStarted = true;
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('switchCamera failed: $e');
    }
  }

  Future<void> _toggleCamera() async {
    if (!_publishing) return;
    if (_cameraOn) {
      // While recording, capture must actually stop so the recorded file
      // matches what the audience sees (publish-mute only hides the video).
      if (LiveChunkRecorder.instance.isRecording) {
        await ZegoExpressEngine.instance.enableCamera(false);
      } else {
        await ZegoExpressEngine.instance.mutePublishStreamVideo(true,
            channel: ZegoPublishChannel.Main);
      }
      await ZegoExpressEngine.instance.stopPreview();
      _previewStarted = false;
    } else {
      final cam =
          await ensureCameraPermission(context: context, feature: 'live');
      if (cam != CameraPermissionResult.granted) {
        if (mounted && cam == CameraPermissionResult.permanentlyDenied) {
          setState(() =>
              _cameraHint = 'Camera permission is off — enable it in Settings.');
        }
        return;
      }
      await ZegoExpressEngine.instance.enableCamera(true);
      if (_localViewId != null) {
        await ZegoExpressEngine.instance.startPreview(
            canvas: ZegoCanvas(_localViewId!, viewMode: ZegoViewMode.AspectFill));
        _previewStarted = true;
      }
    }
    if (mounted) setState(() => _cameraOn = !_cameraOn);
    // Broadcast the new camera state to the roster — every participant's
    // grid switches between the live video and the avatar + camera-off
    // badge (best-effort RPC; no-op when the migration is not applied yet).
    unawaited(LiveService.instance.updateMyMediaState(_session.id,
        cameraOn: _cameraOn, micOn: _micOn));
  }

  Future<void> _toggleMic() async {
    if (!_publishing) return;
    if (LiveChunkRecorder.instance.isRecording) {
      // Capture-level mute: the recorded clip must match the audience.
      await ZegoExpressEngine.instance.muteMicrophone(_micOn);
    } else {
      await ZegoExpressEngine.instance.mutePublishStreamAudio(_micOn,
          channel: ZegoPublishChannel.Main);
    }
    if (mounted) setState(() => _micOn = !_micOn);
    // Broadcast the new mic state to the roster (mic-off badge everywhere).
    unawaited(LiveService.instance.updateMyMediaState(_session.id,
        cameraOn: _cameraOn, micOn: _micOn));
  }

  Future<void> _teardownEngine() async {
    unawaited(CallKeepAlive.stop());
    unawaited(WakelockPlus.disable());
    _heartbeat?.cancel();
    _publishWatchdog?.cancel();
    _playWatchdog?.cancel();
    // Finalize a still-running local clip BEFORE the engine goes away —
    // idempotent; the background upload job reuses the finished file.
    try {
      await LiveChunkRecorder.instance.stopAndCollect();
    } catch (_) {}
    final engine = ZegoExpressEngine.instance;
    try {
      if (_previewStarted) await engine.stopPreview();
      for (final viewId in [
        if (_localViewId != null) _localViewId!,
        ..._remoteViewIds.values
      ]) {
        try {
          await engine.destroyCanvasView(viewId);
        } catch (_) {}
      }
      if (_publishing) {
        await engine.stopPublishingStream(channel: ZegoPublishChannel.Main);
      }
      for (final sid in List<String>.from(_remoteViewIds.keys)) {
        try {
          await engine.stopPlayingStream(sid);
        } catch (_) {}
      }
      await engine.logoutRoom(LiveService.roomForSession(_session.id));
      await ZegoExpressEngine.destroyEngine();
    } catch (e) {
      debugPrint('teardownEngine: $e');
    }
    _engineReady = false;
    _roomLoggedIn = false;
    _publishing = false;
    _publishRequested = false;
    _publishConfirmed = false;
    _previewStarted = false;
    _playingStreams.clear();
    _remoteCanvases.clear();
    _remoteViewIds.clear();
    _playRetries.clear();
  }

  // ═════════════════════════════════════════════════════════════════════════
  // RECORDING (main host, Shabdika Gold only) — every host records itself,
  // device-side merge. The main host picks the layout: the host grid or a
  // solo full-screen video of just their own camera.
  // ═════════════════════════════════════════════════════════════════════════

  /// The exact message shown when a non-Gold user tries to record.
  static const String _recordingGoldMessage =
      'Recording is a Shabdika Gold feature. Upgrade to Shabdika Gold to '
      'unlock podcast recordings.';

  void _showGoldRecordingDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF2C1338),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        icon: const Icon(Icons.workspace_premium_rounded,
            color: AppConstants.goldColor, size: 40),
        title: Text('Shabdika Gold feature',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, color: Colors.white)),
        content: Text(_recordingGoldMessage,
            style: GoogleFonts.dmSans(color: Colors.white70, height: 1.5)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Maybe later',
                  style: GoogleFonts.dmSans(color: Colors.white54))),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: AppConstants.goldColor,
                foregroundColor: const Color(0xFF3A2500)),
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const GoldScreen()),
              );
            },
            child: Text('Upgrade to Gold',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  /// Asks the main host what the saved video should look like:
  /// the full host grid, or only their own camera full screen.
  Future<String?> _askRecordingLayout() async {
    final others = _hosts.length > 1;
    if (!others) return 'grid'; // solo session — nothing to choose
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF2C1338),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Recording layout',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, color: Colors.white)),
        content: Text(
            'Choose what the saved podcast video will show.',
            style: GoogleFonts.dmSans(color: Colors.white70)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancel',
                  style: GoogleFonts.dmSans(color: Colors.white54))),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.12),
                foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, 'main'),
            child: Text('Only me (full screen)',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w700)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: AppConstants.goldColor,
                foregroundColor: const Color(0xFF3A2500)),
            onPressed: () => Navigator.pop(ctx, 'grid'),
            child: Text('All hosts (grid)',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  Future<void> _startRecording([String layout = 'grid']) async {
    if (_recordingBusy || _recordingActive) return;
    // Subscription check first — recording is a Shabdika Gold feature.
    if (!_canRecord) {
      _showGoldRecordingDialog();
      return;
    }
    setState(() => _recordingBusy = true);
    try {
      await LiveService.instance.recordingStart(_session.id, layout: layout);
      // Refresh the row so the side-effect handler starts our own recorder
      // (the realtime echo may arrive a moment later).
      final s = await LiveService.instance.getSession(_session.id);
      if (mounted && s != null) {
        final prev = _session.recordingStatus;
        setState(() => _session = s);
        _onRecordingSideEffects(prev, s);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(layout == 'main'
              ? 'Recording started — your camera is being captured full screen'
              : 'Recording started — every host is being captured'),
          backgroundColor: AppConstants.inkColor,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    } finally {
      if (mounted) setState(() => _recordingBusy = false);
    }
  }

  Future<void> _stopRecording() async {
    if (_recordingBusy || !_recordingActive) return;
    setState(() => _recordingBusy = true);
    try {
      // Flips the session to 'stopping' — every host's app (including ours,
      // via the side-effect handler) now hands its clip in.
      await LiveService.instance.recordingStop(_session.id);
      final s = await LiveService.instance.getSession(_session.id);
      if (mounted && s != null) {
        final prev = _session.recordingStatus;
        setState(() => _session = s);
        _onRecordingSideEffects(prev, s);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    } finally {
      if (mounted) setState(() => _recordingBusy = false);
    }
  }

  Future<void> _processRecording() async {
    if (_processingRecording) return;
    _processingRecording = true;
    final progress = _RecProgress();
    if (mounted) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RecordingProgressDialog(progress: progress),
      );
    }
    // ownChunk is a no-op while the side-effect job is already uploading
    // (submitMyChunk runs once per session) and a safety net otherwise.
    final ok = await LiveService.instance.processRecording(
      _session.id,
      onProgress: (p, status) => progress.update(p, status),
      ownChunk: (offsetMs: _myOffsetMs, cameraOn: _cameraOn),
    );
    if (mounted) {
      final nav = Navigator.of(context, rootNavigator: true);
      if (nav.canPop()) nav.pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'Recording saved — find it in Podcast → Recordings'
            : 'Recording could not be processed — retry from Podcast → Recordings'),
        backgroundColor: ok ? AppConstants.inkColor : Colors.redAccent,
      ));
    }
    _processingRecording = false;
    if (mounted && _ended) _popNow();
  }

  // ═════════════════════════════════════════════════════════════════════════
  // END / LEAVE
  // ═════════════════════════════════════════════════════════════════════════

  Future<void> _endLive() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF2C1338),
        title: Text('End podcast?',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, color: Colors.white)),
        content: Text(
            _recordingActive
                ? 'Your recording will stop and be saved automatically.'
                : 'Everyone will leave the podcast session.',
            style: GoogleFonts.dmSans(color: Colors.white70)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('End podcast'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;

    final wasRecording = _recordingActive;
    final wasYtLive = _ytLiveMode;
    if (wasRecording) await _stopRecording();
    try {
      await LiveService.instance.endSession(_session.id);
    } catch (_) {}
    await _teardownEngine();
    if (mounted) setState(() => _ended = true);
    if (wasYtLive) {
      // YouTube-live mode: the finish job (thumbnail + broadcast complete +
      // session flip) was already triggered by the stop echo — await it,
      // then leave. No local merge exists to process.
      await _finishYouTubeLiveOnce();
      _popNow();
    } else if (wasRecording) {
      // Keep the room open until the merge + upload finish; it pops itself.
      await _processRecording();
    } else {
      _popNow();
    }
  }

  Future<void> _leaveAsCoHost() async {
    // Hand in our clip first — the recorder stop must happen before the
    // engine is destroyed (teardown awaits the same idempotent stop).
    if (LiveChunkRecorder.instance.isRecording &&
        LiveChunkRecorder.instance.sessionId == _session.id) {
      _handInMyChunk();
    }
    await LiveService.instance.leaveHost(_session.id);
    await _teardownEngine();
    if (mounted) _popNow();
  }

  void _onSessionEnded() {
    _ended = true;
    // YouTube live: finish the broadcast for everyone (main host side).
    if (_ytLiveMode) {
      unawaited(_finishYouTubeLiveOnce());
    }
    // Hand in our clip (the recorder stop happens in teardown if needed).
    if (_iAmHost &&
        LiveChunkRecorder.instance.isRecording &&
        LiveChunkRecorder.instance.sessionId == _session.id) {
      _handInMyChunk();
    }
    // Main host: run the merge pipeline when nobody processed it yet —
    // but NOT in YouTube-live mode (nothing local exists to merge).
    if (_isMainHost &&
        !_ytLiveMode &&
        (_session.recordingStatus == 'stopping' ||
            _session.recordingStatus == 'recording')) {
      unawaited(LiveService.instance
          .recordingStop(_session.id)
          .catchError((_) {}));
      unawaited(_processRecording());
      return; // pop happens when processing completes
    }
    if (_isMainHost && _ytLiveMode) {
      // Wait for the YouTube finish (thumbnail + complete + session flip),
      // then leave like everyone else.
      unawaited(_finishYouTubeLiveOnce().then((_) => _popNow()));
      return;
    }
    unawaited(_teardownEngine());
    _showEndedAndPop();
  }

  Future<void> _showEndedAndPop() async {
    if (_popped || !mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog(
        backgroundColor: Colors.black87,
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.sensors_off_rounded,
                  color: Colors.white70, size: 40),
              const SizedBox(height: 12),
              Text('The podcast has ended',
                  style: GoogleFonts.dmSans(
                      color: Colors.white, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
    await Future.delayed(const Duration(milliseconds: 1400));
    _popNow();
  }

  void _popNow() {
    if (_popped || !mounted) return;
    _popped = true;
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  // ═════════════════════════════════════════════════════════════════════════
  // CHAT + GIFT ACTIONS
  // ═════════════════════════════════════════════════════════════════════════

  Future<void> _sendChat() async {
    final text = _chatCtrl.text.trim();
    if (text.isEmpty) return;
    _chatCtrl.clear();
    try {
      await LiveService.instance.sendChat(_session.id, text);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    }
  }

  Future<void> _openGiftSheet() async {
    final hosts = _hosts.where((h) => h.uid != widget.myUid).map((h) {
      // Show the real stage role on every gift-receiver card.
      return h.isMain
          ? h.copyWithRole('Host')
          : h.copyWithRole(h.roleLabel ?? 'Co-host');
    }).toList();
    if (hosts.isEmpty) return;
    final (_, spendable) = await CoinService.instance.loadSpendableWallet();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => LiveGiftSheet(
        sessionId: _session.id,
        recipients: hosts,
        initialBalance: spendable,
      ),
    );
  }

  /// Opens the host Background Music picker (Zego aux mixing — everyone in
  /// the room hears it, volume applies to the music only, mic is untouched).
  Future<void> _openBgmSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const LiveBgmSheet(),
    );
  }

  Future<void> _openInviteSheet() async {
    final used = _hosts.map((h) => h.uid).toSet();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => LiveInviteSheet(
        sessionId: _session.id,
        existingHostUids: used,
        remainingSeats: max(_hostCap - _hosts.length, 0),
        goldStage: _isGold,
      ),
    );
    _loadHosts();
  }

  // ═════════════════════════════════════════════════════════════════════════
  // BUILD
  // ═════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: () async {
        if (_ended || _popped) return true;
        if (_isMainHost) {
          await _endLive();
          return _popped;
        }
        if (_iAmHost) {
          await _leaveAsCoHost();
          return _popped;
        }
        unawaited(LiveService.instance.leaveViewer(_session.id));
        unawaited(_teardownEngine());
        return true;
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            // 1) Host video grid.
            Positioned.fill(child: _buildHostGrid(_hosts)),

            // 2) Gift animations overlay (above video, below controls).
            Positioned.fill(
              child: LiveGiftOverlay(
                key: _giftOverlayKey,
                overlayPositionBuilder: () => 210,
              ),
            ),

            // 3) Top bar.
            Positioned(
              top: MediaQuery.of(context).padding.top + 8,
              left: 12,
              right: 12,
              child: _buildTopBar(),
            ),

            // 4) Chat rail + bottom controls.
            Positioned(left: 0, right: 0, bottom: 0, child: _buildBottomArea()),
          ],
        ),
      ),
    );
  }

  // ── Host grid ─────────────────────────────────────────────────────────────

  Widget _buildHostGrid(List<LiveHost> hosts) {
    if (hosts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: AppConstants.goldColor),
            const SizedBox(height: 12),
            Text('Connecting to the live…',
                style: GoogleFonts.dmSans(color: Colors.white70, fontSize: 12)),
          ],
        ),
      );
    }
    if (hosts.length == 1) {
      return _hostCell(hosts.first);
    }
    if (hosts.length == 2) {
      return Column(
        children: [
          Expanded(child: _hostCell(hosts[0])),
          Expanded(child: _hostCell(hosts[1])),
        ],
      );
    }
    // 3–4 hosts: 2-column grid.
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: _hostCell(hosts[0])),
              if (hosts.length > 1) Expanded(child: _hostCell(hosts[1])),
              if (hosts.length == 3) const Expanded(child: SizedBox()),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              if (hosts.length > 2) Expanded(child: _hostCell(hosts[2])),
              if (hosts.length > 3) Expanded(child: _hostCell(hosts[3])),
              if (hosts.length == 3) const Expanded(child: SizedBox()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _hostCell(LiveHost host) {
    final isMe = host.uid == widget.myUid;
    final canvasId = LiveService.streamForUid(host.uid);
    final Widget? canvas =
        isMe ? _localCanvas : _remoteCanvases[canvasId];
    final bool connecting =
        !isMe && identical(canvas, _kCanvasPlaceholder);
    final bool hostMicOn = isMe ? _micOn : host.micOn;
    final bool hostCamOn = isMe ? _cameraOn : host.cameraOn;
    // Remote host with the camera off: show the avatar + camera-off badge
    // (their stream still plays the audio). The roster state comes from the
    // live_host_media_state sync — before it existed the badge could never
    // be trusted and a camera-off co-host looked like a dead black cell.
    final showAvatar = (!isMe && (canvas == null || !hostCamOn)) ||
        (isMe && !_publishing) ||
        (isMe && !hostCamOn);

    return Container(
      color: const Color(0xFF14101C),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!showAvatar && canvas != null && !connecting) canvas,
          if (showAvatar)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  UserAvatar(name: host.name, imageUrl: host.image, radius: 34),
                  const SizedBox(height: 8),
                  Text(host.name,
                      style: GoogleFonts.dmSans(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          // Remote cell still waiting for its stream — never a dead black box.
          if (connecting)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  UserAvatar(name: host.name, imageUrl: host.image, radius: 30),
                  const SizedBox(height: 10),
                  Text('${host.name} is connecting…',
                      style: GoogleFonts.dmSans(
                          color: Colors.white60, fontSize: 11.5)),
                  const SizedBox(height: 10),
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: AppConstants.goldColor),
                  ),
                ],
              ),
            ),
          // Name + role pill.
          Positioned(
            left: 10,
            top: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (host.isMain) ...[
                    const Icon(Icons.star_rounded,
                        color: AppConstants.goldColor, size: 13),
                    const SizedBox(width: 3),
                  ],
                  Flexible(
                    child: Text(
                      isMe ? '${host.name} (you)' : host.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Mic / camera state badges.
          Positioned(
            right: 10,
            top: 10,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!hostMicOn)
                  _cellBadge(Icons.mic_off_rounded, Colors.redAccent),
                if (!hostCamOn)
                  _cellBadge(Icons.videocam_off_rounded, Colors.redAccent),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cellBadge(IconData icon, Color color) {
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.85), shape: BoxShape.circle),
      child: Icon(icon, size: 13, color: Colors.white),
    );
  }

  // ── Top bar ───────────────────────────────────────────────────────────────

  Widget _buildTopBar() {
    final startedAt = _session.startedAt;
    final elapsed = startedAt == null
        ? ''
        : _formatElapsed(DateTime.now().difference(startedAt));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Host avatar strip.
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Row(
            children: [
              for (final h in _hosts.take(4))
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: UserAvatar(name: h.name, imageUrl: h.image, radius: 14),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        // LIVE pill + viewers.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xFFFF3B5C), Color(0xFFFF7A3D)]),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                    color: Colors.white, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text('LIVE',
                  style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                      letterSpacing: 0.6)),
              const SizedBox(width: 6),
              Icon(Icons.visibility_rounded,
                  size: 13, color: Colors.white.withValues(alpha: 0.9)),
              const SizedBox(width: 3),
              Text('$_viewers',
                  style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.white)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        // Recording pill (when active).
        if (_recordingActive)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.redAccent, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                      color: Colors.redAccent, shape: BoxShape.circle),
                ),
                const SizedBox(width: 5),
                Text(
                  _session.recordingStatus == 'stopping'
                      ? 'Saving…'
                      : 'REC ${_formatElapsed(DateTime.now().difference(_session.recordingStartedAt ?? startedAt ?? DateTime.now()))}',
                  style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.white),
                ),
              ],
            ),
          ),
        const Spacer(),
        if (elapsed.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(elapsed,
                style: GoogleFonts.dmSans(
                    fontSize: 12, color: Colors.white.withValues(alpha: 0.8))),
          ),
        _topButton(
          icon: Icons.close_rounded,
          onTap: () {
            if (_isMainHost && !_ended) {
              _endLive();
            } else if (_iAmHost && !_ended) {
              _leaveAsCoHost();
            } else {
              unawaited(LiveService.instance.leaveViewer(_session.id));
              unawaited(_teardownEngine());
              _popNow();
            }
          },
        ),
      ],
    );
  }

  Widget _topButton({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: Colors.black.withValues(alpha: 0.4),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, size: 20, color: Colors.white)),
      ),
    );
  }

  // ── Bottom area: chat rail + input bar ────────────────────────────────────

  Widget _buildBottomArea() {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Chat rail (72% width — the right side stays clear for gifts/controls).
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: MediaQuery.of(context).size.width * 0.72,
              height: 150,
              child: ListView.builder(
                controller: _chatScroll,
                padding: EdgeInsets.zero,
                itemCount: _comments.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _chatBubble(_comments[i]),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        // Input bar.
        Container(
          margin: EdgeInsets.fromLTRB(12, 0, 12, bottomInset + 12),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(28),
            border:
                Border.all(color: Colors.white.withValues(alpha: 0.15), width: 1),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chatCtrl,
                  style: GoogleFonts.dmSans(color: Colors.white, fontSize: 13.5),
                  maxLength: 300,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _sendChat(),
                  decoration: InputDecoration(
                    counterText: '',
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    hintStyle: GoogleFonts.dmSans(
                        color: Colors.white.withValues(alpha: 0.55),
                        fontSize: 13),
                    hintText: 'Say something nice…',
                  ),
                ),
              ),
              // Gift button (viewers + co-hosts gift the other hosts).
              if (_hosts.any((h) => h.uid != widget.myUid))
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Material(
                    color: AppConstants.goldColor,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _openGiftSheet,
                      child: const Padding(
                        padding: EdgeInsets.all(8),
                        child: Icon(Icons.card_giftcard_rounded,
                            size: 20, color: Color(0xFF3A2500)),
                      ),
                    ),
                  ),
                ),
              // Background music (hosts + co-hosts only). Gold while a
              // track is playing so the room can see who is playing music.
              if (_iAmHost)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: ValueListenableBuilder<bool>(
                    valueListenable: VoiceBgmService.instance.playing,
                    builder: (_, playing, __) => Material(
                      color: playing
                          ? AppConstants.goldColor
                          : Colors.white.withValues(alpha: 0.16),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _openBgmSheet,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Icon(
                              playing
                                  ? Icons.graphic_eq_rounded
                                  : Icons.music_note_rounded,
                              size: 20,
                              color: playing
                                  ? const Color(0xFF3A2500)
                                  : Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              // Invite (main host, until the stage cap is reached — free
              // sessions: 2 hosts, Gold sessions: the admin-configured max).
              if (_isMainHost && _hosts.length < _hostCap)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Material(
                    color: Colors.white.withValues(alpha: 0.16),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _openInviteSheet,
                      child: const Padding(
                        padding: EdgeInsets.all(8),
                        child: Icon(Icons.person_add_alt_1_rounded,
                            size: 20, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              // Camera/mic toggles (publishing hosts).
              if (_publishing) ...[
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Material(
                    color: Colors.white.withValues(alpha: 0.16),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _switchCamera,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Icon(
                            _useFrontCamera
                                ? Icons.flip_camera_ios_outlined
                                : Icons.flip_camera_android_outlined,
                            size: 20,
                            color: Colors.white),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Material(
                    color: Colors.white.withValues(alpha: 0.16),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _toggleCamera,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Icon(
                            _cameraOn
                                ? Icons.videocam_rounded
                                : Icons.videocam_off_rounded,
                            size: 20,
                            color: Colors.white),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Material(
                    color: Colors.white.withValues(alpha: 0.16),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _toggleMic,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Icon(_micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                            size: 20, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ],
              // Record (main host only — Shabdika Gold feature).
              if (_isMainHost)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Material(
                    color: _recordingActive
                        ? Colors.redAccent
                        : _canRecord
                            ? Colors.white.withValues(alpha: 0.16)
                            : Colors.white.withValues(alpha: 0.10),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _recordingBusy
                          ? null
                          : () async {
                              if (_recordingActive) {
                                await _stopRecording();
                                await _processRecording();
                              } else {
                                if (!_canRecord) {
                                  _showGoldRecordingDialog();
                                  return;
                                }
                                final layout = await _askRecordingLayout();
                                if (layout != null &&
                                    mounted &&
                                    !_recordingActive) {
                                  await _startRecording(layout);
                                }
                              }
                            },
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Icon(
                          _recordingActive
                              ? Icons.stop_rounded
                              : Icons.fiber_manual_record_rounded,
                          size: 20,
                          color: _canRecord || _recordingActive
                              ? Colors.white
                              : Colors.white38,
                        ),
                      ),
                    ),
                  ),
                ),
              // End (main host) / Leave (co-hosts & viewers).
              Padding(
                padding: const EdgeInsets.only(left: 6, right: 4),
                child: Material(
                  color: _isMainHost
                      ? Colors.redAccent
                      : Colors.white.withValues(alpha: 0.16),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      if (_isMainHost) {
                        _endLive();
                      } else if (_iAmHost) {
                        _leaveAsCoHost();
                      } else {
                        unawaited(LiveService.instance.leaveViewer(_session.id));
                        unawaited(_teardownEngine());
                        _popNow();
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Icon(
                          _isMainHost
                              ? Icons.power_settings_new_rounded
                              : Icons.logout_rounded,
                          size: 20,
                          color: Colors.white),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Camera/mic hint (only after a real denial — never before a request).
        if (_cameraHint != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(_cameraHint!,
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: Colors.white.withValues(alpha: 0.75))),
          ),
      ],
    );
  }

  Widget _chatBubble(LiveComment c) {
    if (c.isGift) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppConstants.goldColor.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: AppConstants.goldColor.withValues(alpha: 0.4), width: 0.8),
        ),
        child: Text(
          '${c.name} gifted ${c.giftName} ${c.giftEmoji ?? ''} to ${c.recipientName ?? 'the host'}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: const Color(0xFFFFE9B8)),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        color: Colors.black.withValues(alpha: 0.42),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: RichText(
          text: TextSpan(
            children: [
              TextSpan(
                text: '${c.name}  ',
                style: GoogleFonts.dmSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: const Color(0xFFFFD9A0)),
              ),
              TextSpan(
                text: c.content,
                style: GoogleFonts.dmSans(fontSize: 12.5, color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatElapsed(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final h = d.inHours;
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  void dispose() {
    _heartbeat?.cancel();
    _elapsed?.cancel();
    _sessionCh?.unsubscribe();
    _hostsCh?.unsubscribe();
    _commentsCh?.unsubscribe();
    _chatCtrl.dispose();
    _chatScroll.dispose();
    VoiceBgmService.instance.handleRoomClosed();
    _teardownEngine();
    super.dispose();
  }
}

// ── Recording progress plumbing ──────────────────────────────────────────────

/// Shared between the room (pipeline callbacks) and the progress dialog.
class _RecProgress {
  final ValueNotifier<(int, String)?> state = ValueNotifier(null);
  void update(int percent, String status) => state.value = (percent, status);
}

class _RecordingProgressDialog extends StatelessWidget {
  final _RecProgress progress;
  const _RecordingProgressDialog({required this.progress});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF2C1338),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.movie_creation_rounded,
                color: AppConstants.goldColor, size: 36),
            const SizedBox(height: 12),
            Text('Finishing your live recording',
                style: GoogleFonts.dmSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: Colors.white)),
            const SizedBox(height: 4),
            Text('All hosts and audio are being captured cleanly',
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: Colors.white60)),
            const SizedBox(height: 18),
            ValueListenableBuilder<(int, String)?>(
              valueListenable: progress.state,
              builder: (context, v, _) {
                final pct = (v?.$1 ?? 0).clamp(0, 100);
                return Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: pct / 100,
                        minHeight: 8,
                        backgroundColor: Colors.white12,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                            AppConstants.goldColor),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '$pct%  ·  ${v?.$2 ?? 'Working…'}',
                      style: GoogleFonts.dmSans(
                          fontSize: 12, color: Colors.white70),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
