import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'; // MaterialPageRoute for the call screen
import 'package:flutter_callkit_incoming/entities/android_params.dart';
import 'package:flutter_callkit_incoming/entities/call_event.dart';
import 'package:flutter_callkit_incoming/entities/call_kit_params.dart';
import 'package:flutter_callkit_incoming/entities/ios_params.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

import '../main.dart';
import '../screens/call/voice_call_screen.dart';
import 'auth_service.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'voice_call_service.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// Shabdika 3.0 revision 5 — WhatsApp-style native calling experience.
///
/// Wraps flutter_callkit_incoming so EVERY incoming call (voice + video)
/// presents the same full-screen native call UI a normal phone call uses:
///
///   • native incoming-call screen with the caller's name + avatar,
///     ringing, vibration, Accept / Decline buttons
///   • Android: full-screen intent — appears over the lock screen and over
///     ANY other app, including when the app is fully killed (FCM data
///     message → background handler → showCallkitIncoming)
///   • iOS: CallKit UI while the app is alive (foreground + background);
///     a killed app falls back to the FCM notification tap → CallKit on open
///   • ringing stops IMMEDIATELY on accept / decline / cancel / timeout /
///     end — both locally (CallEvent) and via the realtime call-status feed
///     that NotificationService drives (endCall / endAllCalls)
///
/// Accept/Decline/Timeout events are translated into the exact same
/// SECURITY DEFINER RPCs the in-app call screen uses (answer_voice_call /
/// end_voice_call), so quota handling, status transitions and busy checks
/// all keep working unchanged.
/// ─────────────────────────────────────────────────────────────────────────
class CallKitService {
  CallKitService._();
  static final CallKitService instance = CallKitService._();

  StreamSubscription<CallEvent?>? _eventSub;
  bool _initialized = false;

  /// Guard so one physical action (Accept tap) is never answered twice —
  /// the event can arrive on both the callkit stream and a cold-start
  /// "active calls" sweep.
  final Set<String> _handledCallIds = {};

  /// When each call id was last presented — the realtime listener AND the
  /// FCM background handler can both fire for the same ringing call; within
  /// this window the second presentation is skipped (no double call screen).
  final Map<String, DateTime> _shownAt = {};

  /// Cold-start backfill: an Accept that landed while the UI was still
  /// booting waits in this queue until [processPendingAcceptedCalls]
  /// drains it once the navigator is live.
  final List<String> _pendingAcceptedCallIds = [];

  bool get isInitialized => _initialized;

  /// Call once from main() AFTER Supabase+Auth init but the event handlers
  /// survive the session race internally (they wait for a uid themselves).
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    // Android 10+ full-screen-intent permission — the thing that makes the
    // incoming call screen appear OVER the lock screen / other apps when
    // the app is backgrounded or killed. Silently skipped when the user
    // has already decided.
    try {
      await FlutterCallkitIncoming.requestFullIntentPermission();
    } catch (_) {}

    _eventSub = FlutterCallkitIncoming.onEvent.listen(_onCallEvent);
  }

  void dispose() {
    _eventSub?.cancel();
    _eventSub = null;
    _initialized = false;
  }

  // ── Show / hide ──────────────────────────────────────────────────────────

  /// Presents the native incoming-call screen for a ringing voice_calls row.
  /// Returns true when the native screen was actually shown (false → callers
  /// fall back to the in-app ringing screen).
  /// [callerImage] may be null — the UI falls back to a letter avatar.
  /// [kind] is 'voice' or 'video' (0 / 1 in the plugin's convention).
  Future<bool> showIncomingCall({
    required String callId,
    required String callerName,
    String? callerImage,
    String kind = 'voice',
    int timeoutSeconds = 45,
  }) async {
    if (callId.isEmpty) return false;
    // Same-call dedup within 10 s (realtime + FCM double-fire protection).
    final last = _shownAt[callId];
    if (last != null && DateTime.now().difference(last).inSeconds < 10) {
      return true; // already on screen — treat as shown
    }
    _shownAt[callId] = DateTime.now();
    try {
      final params = CallKitParams(
        id: callId,
        nameCaller: callerName,
        appName: 'Shabdika',
        avatar: (callerImage?.isNotEmpty ?? false) ? callerImage : null,
        handle: 'shabdika:$callId',
        type: kind == 'video' ? 1 : 0,
        duration: timeoutSeconds * 1000,
        isAccepted: false,
        extra: <String, dynamic>{
          'callId': callId,
          'kind': kind,
        },
        headers: <String, dynamic>{},
        android: const AndroidParams(
          isCustomNotification: false,
          isShowCallID: false,
          isShowLogo: false,
          ringtonePath: 'system_ringtone_default',
          backgroundColor: '#1A0A2E',
          backgroundUrl: '',
          actionColor: '#F5B942',
          textColor: '#FFFFFF',
          incomingCallNotificationChannelName: 'Incoming Calls',
          missedCallNotificationChannelName: 'Missed Calls',
          isShowFullLockedScreen: true,
          isImportant: true,
        ),
        ios: const IOSParams(
          handleType: 'generic',
          supportsVideo: true,
          maximumCallGroups: 1,
          maximumCallsPerCallGroup: 1,
          audioSessionMode: 'default',
          audioSessionActive: true,
          audioSessionPreferredSampleRate: 44100,
          audioSessionPreferredIOBufferDuration: 0.005,
          supportsHolding: true,
          supportsDTMF: false,
          supportsGrouping: false,
          supportsUngrouping: false,
          ringtonePath: 'system_ringtone_default',
        ),
      );
      await FlutterCallkitIncoming.showCallkitIncoming(params);
      return true;
    } catch (e) {
      debugPrint('CallKitService.showIncomingCall: $e');
      return false;
    }
  }

  /// Kills the native call UI (ringing stops instantly).
  Future<void> endCall(String callId) async {
    if (callId.isEmpty) return;
    try {
      await FlutterCallkitIncoming.endCall(callId);
    } catch (e) {
      debugPrint('CallKitService.endCall: $e');
    }
  }

  /// Kills every native call screen — used when a room/screen tears down.
  Future<void> endAllCalls() async {
    try {
      await FlutterCallkitIncoming.endAllCalls();
    } catch (e) {
      debugPrint('CallKitService.endAllCalls: $e');
    }
  }

  // ── Events ───────────────────────────────────────────────────────────────

  Future<void> _onCallEvent(CallEvent? event) async {
    if (event == null) return;
    try {
      if (event is CallEventActionCallAccept) {
        final id = event.callKitParams.id;
        await _handleAccept(id);
      } else if (event is CallEventActionCallDecline) {
        final id = event.callKitParams.id;
        await _handleDecline(id);
      } else if (event is CallEventActionCallTimeout) {
        await _handleTimeout(event.id);
      } else if (event is CallEventActionCallEnded) {
        // User / system ended the native screen (e.g. iOS CallKit report).
        // If the call is still ringing on the server, mark it ended so the
        // caller's side stops ringing too. Accepted calls are managed by
        // the in-app screen — never touched here.
        final id = event.callKitParams.id;
        await _endRingingCallIfStillLive(id, VoiceCallService.reasonEnded);
      } else if (event is CallEventActionCallCallback) {
        // Missed-call "call back" button (Android) — start a fresh call.
        final id = event.id;
        final uid = await _waitForUid();
        final call = await VoiceCallService.instance.getCall(id);
        if (uid != null && call != null && mounted) {
          final other = call.otherUid(uid);
          final otherName = call.otherName(uid);
          try {
            final fresh =
                await VoiceCallService.instance.startCall(other);
            debugPrint('CallKit callback → new call ${fresh.id} to $otherName');
          } catch (e) {
            debugPrint('CallKit callback failed: $e');
          }
        }
      }
    } catch (e) {
      debugPrint('CallKitService._onCallEvent: $e');
    }
  }

  bool get mounted => ShabkadaApp.navigatorKey.currentContext != null;

  /// Waits (briefly) for the auth session — a cold-start Accept can arrive
  /// before Supabase finishes restoring the session.
  Future<String?> _waitForUid() async {
    String? uid = AuthService.instance.currentUid;
    for (int i = 0; i < 12 && uid == null; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      uid = AuthService.instance.currentUid;
    }
    return uid;
  }

  /// ACCEPT — answer the call server-side and open the in-app call screen
  /// (voice or video stage) which owns the Zego media session.
  Future<void> _handleAccept(String callId) async {
    if (callId.isEmpty || _handledCallIds.contains(callId)) return;
    _handledCallIds.add(callId);

    final uid = await _waitForUid();
    if (uid == null) {
      _handledCallIds.remove(callId);
      return;
    }

    final call = await VoiceCallService.instance.getCall(callId);
    if (call == null || call.calleeUid != uid) {
      _handledCallIds.remove(callId);
      return;
    }

    if (!call.isRinging) {
      // Already answered / ended elsewhere (double-tap race) — just close
      // the native UI, never double-answer.
      await endCall(callId);
      _handledCallIds.remove(callId);
      return;
    }

    try {
      await VoiceCallService.instance.answerCall(callId);
    } catch (e) {
      debugPrint('CallKit accept answerCall: $e');
    }

    final nav = ShabkadaApp.navigatorKey.currentState;
    if (nav == null) {
      // Navigator not ready yet (cold start) — retry once the app boots:
      // processPendingAcceptedCalls() is called after the first frame.
      if (!_pendingAcceptedCallIds.contains(callId)) {
        _pendingAcceptedCallIds.add(callId);
      }
      return;
    }
    await _openCallScreen(callId, uid);
  }

  /// Called from main() once the first frame is up — drains any Accept that
  /// arrived before the navigator existed AND sweeps the native side for a
  /// call the user already ACCEPTED from the native screen while the app
  /// was killed (the official flutter_callkit_incoming cold-start pattern:
  /// `activeCalls()[0].isAccepted` → open the in-app call screen).
  Future<void> processPendingAcceptedCalls() async {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return;
    final nav = ShabkadaApp.navigatorKey.currentState;
    if (nav == null) return;

    // 1) Accepts queued by the event handler before the navigator existed.
    if (_pendingAcceptedCallIds.isNotEmpty) {
      final ids = List<String>.from(_pendingAcceptedCallIds);
      _pendingAcceptedCallIds.clear();
      for (final id in ids) {
        await _openCallScreen(id, uid);
      }
    }

    // 2) Cold-start sweep — the app was KILLED, the user accepted on the
    //    native screen, the plugin relaunched the app: the main isolate has
    //    no event, only `activeCalls()` knows. Answer + open the screen.
    try {
      final calls = await FlutterCallkitIncoming.activeCalls();
      for (final c in calls) {
        if (!(c.isAccepted)) continue;
        final id = c.id;
        if (id.isEmpty || _handledCallIds.contains(id)) continue;
        _handledCallIds.add(id);
        try {
          await VoiceCallService.instance.answerCall(id);
        } catch (_) {}
        await _openCallScreen(id, uid);
      }
    } catch (e) {
      debugPrint('CallKitService.processPendingAcceptedCalls sweep: $e');
    }
  }

  Future<void> _openCallScreen(String callId, String uid) async {
    try {
      final call = await VoiceCallService.instance.getCall(callId);
      final nav = ShabkadaApp.navigatorKey.currentState;
      if (call == null || nav == null || call.calleeUid != uid) {
        return;
      }
      // Ringing → the answerCall RPC already ran in _handleAccept, so the
      // row may already read 'accepted'; anything else (declined/ended/
      // cancelled) means the call is gone — don't open a dead screen.
      if (!call.isActive) return;
      // Stop the legacy in-app ring loop if it ever started.
      NotificationService().stopIncomingRing();
      await nav.push(MaterialPageRoute(
        builder: (_) => VoiceCallScreen(call: call, myUid: uid, isCaller: false),
      ));
    } catch (e) {
      debugPrint('CallKitService._openCallScreen: $e');
    }
  }

  /// DECLINE — server-side declined; native UI closes with the event itself.
  Future<void> _handleDecline(String callId) async {
    if (callId.isEmpty || _handledCallIds.contains('decline:$callId')) return;
    _handledCallIds.add('decline:$callId');
    try {
      await VoiceCallService.instance.endCall(callId,
          reason: VoiceCallService.reasonDeclined);
    } catch (e) {
      debugPrint('CallKit decline endCall: $e');
    }
    await endCall(callId);
    _handledCallIds.remove('decline:$callId');
  }

  /// TIMEOUT — nobody picked; mark missed so the caller stops ringing.
  Future<void> _handleTimeout(String callId) async {
    if (callId.isEmpty) return;
    try {
      await VoiceCallService.instance.endCall(callId,
          reason: VoiceCallService.reasonMissed);
    } catch (e) {
      debugPrint('CallKit timeout endCall: $e');
    }
    await endCall(callId);
  }

  /// Ends a ringing call server-side (best effort, no auth → skip).
  Future<void> _endRingingCallIfStillLive(
      String callId, String reason) async {
    if (callId.isEmpty) return;
    try {
      final uid = AuthService.instance.currentUid;
      if (uid == null) return;
      final call = await VoiceCallService.instance.getCall(callId);
      if (call == null || !call.isRinging) return;
      await VoiceCallService.instance.endCall(callId, reason: reason);
    } catch (_) {}
  }
}
