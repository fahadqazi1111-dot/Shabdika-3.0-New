import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'; // Shabdika 2.0: SystemSound + HapticFeedback (call ring)
import './auth_service.dart';
import './supabase_service.dart';
import './callkit_service.dart'; // revision 5 — WhatsApp-style native calling
import '../main.dart';
import '../utils/call_ringtone.dart';
import '../screens/audio/live_room_screen.dart';
import '../screens/call/voice_call_screen.dart';
import '../services/voice_call_service.dart';
import '../screens/post_detail_screen.dart';
import '../screens/profile_screen.dart';
import './email_service.dart';

// Must be top-level — runs in a separate isolate when the app is killed.
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // Shabdika 3.0 revision 5 — WhatsApp-style incoming calls. A 'call' data
  // message that lands while the app is BACKGROUND or KILLED presents the
  // NATIVE incoming-call screen (full-screen intent + ringtone + vibration
  // + Accept/Decline) — not a silent notification. Everything the handler
  // needs (caller name / avatar / kind) rides on the FCM data payload, so
  // the background isolate never touches Supabase before it can render.
  final data = message.data;
  if (data['type'] == 'call') {
    final callId = data['targetId']?.toString() ?? '';
    if (callId.isNotEmpty) {
      await CallKitService.instance.showIncomingCall(
        callId: callId,
        callerName: data['callerName']?.toString().isNotEmpty == true
            ? data['callerName'].toString()
            : 'Someone',
        callerImage: data['callerImage']?.toString(),
        kind: data['kind']?.toString() ?? 'voice',
      );
    }
  }
}

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  Future<void> init() async {
    // ── Local notifications ──────────────────────────────────────────────────
    const AndroidInitializationSettings androidInit =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const DarwinInitializationSettings iosInit = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _localNotifications.initialize(
      settings: const InitializationSettings(android: androidInit, iOS: iosInit),
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        _handleNotificationTap(response.payload);
      },
    );

    // ── FCM background handler (must register before any other FCM call) ─────
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    // ── Request permission (Android 13+) ────────────────────────────────────
    await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    // ── Foreground: show a heads-up local notification ───────────────────────
    await FirebaseMessaging.instance
        .setForegroundNotificationPresentationOptions(
      alert: false, // we handle it ourselves via local notifications
      badge: true,
      sound: true,
    );

    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      // Shabdika 2.0: foreground call invites are handled by the realtime
      // INSERT listener below (full-screen ringing UI) — showing a local
      // notification too would double up the UI.
      if (message.data['type'] == 'call') return;
      final notification = message.notification;
      if (notification == null) return;
      // Use FCM message ID for deduplication — same message won't stack.
      final msgId = message.messageId?.hashCode.abs().remainder(100000) ??
          DateTime.now().millisecondsSinceEpoch.remainder(100000);
      showLocalNotification(
        id: msgId,
        title: notification.title ?? 'शब्दिका',
        body: notification.body ?? '',
        payload: jsonEncode(message.data),
      );
    });

    // ── Background tap: app was in background, user tapped the notification ──
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      _handleNotificationTap(jsonEncode(message.data));
    });

    // ── Cold-start tap: app was killed, opened via notification ─────────────
    final initialMessage =
        await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null) {
      // Defer until the navigator is ready.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleNotificationTap(jsonEncode(initialMessage.data));
      });
    }
  }

  /// Called when user logs in — save the current FCM token to their profile.
  Future<void> saveFcmTokenForCurrentUser() async {
    try {
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null) {
        await SupabaseService.instance.saveFcmToken(token);
      }
      // Keep token fresh on rotation.
      FirebaseMessaging.instance.onTokenRefresh.listen((newToken) {
        SupabaseService.instance.saveFcmToken(newToken);
      });
    } catch (e) {
      debugPrint('NotificationService.saveFcmTokenForCurrentUser: $e');
    }
  }

  void _handleNotificationTap(String? payload) async {
    if (payload == null) return;
    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      final targetId = data['targetId'] as String?;
      final type = data['type'] as String?;
      final senderUid = data['senderUid'] as String?;

      final context = ShabkadaApp.navigatorKey.currentContext;
      if (context == null) return;

      if (type == 'follow' && senderUid != null) {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => ProfileScreen(uid: senderUid)),
        );
        return;
      }

      if (type == 'motivation') {
        Navigator.pushNamed(context, '/main');
        return;
      }

      // PRD §10 — tap an incoming-call push → present the SAME native call
      // screen the realtime path uses (one unified flow, no double UI).
      // The voice_calls SELECT policy restricts rows to participants, so a
      // stale/expired call surfaces as null or a non-ringing status.
      if (type == 'call' && targetId != null) {
        // Shabdika 2.0: cold-start race — session restore may still be in
        // flight when the user taps a call notification. Retry briefly.
        String? uid = AuthService.instance.currentUid;
        for (int i = 0; i < 6 && uid == null; i++) {
          await Future.delayed(const Duration(milliseconds: 500));
          uid = AuthService.instance.currentUid;
        }
        if (uid == null || !context.mounted) return;
        await _handleIncomingCallRealtime(targetId);
        return;
      }

      if (targetId == null) return;

      if (type == 'room_invite' || type == 'room_request' || type == 'live_room') {
        final room = await SupabaseService.instance.getLiveRoom(targetId);
        if (!context.mounted) return;

        // Room no longer exists or has ended — show a polished ended screen.
        if (room == null || room['is_live'] != true) {
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => _RoomEndedPage(
              roomTitle: room?['title'] as String? ?? 'Live Room',
              hostName: room?['host_name'] as String? ?? 'Host',
            ),
          ));
          return;
        }

        final uid = AuthService.instance.currentUid;
        if (uid == null) return;
        final profile = await SupabaseService.instance.getUserProfile(uid);
        if (!context.mounted) return;
        Navigator.of(context).pushNamedAndRemoveUntil('/main', (_) => false);
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => LiveRoomScreen(
              roomId: targetId,
              isHost: room['host_uid'] == uid,
              userName: profile?.name ?? 'User',
              userId: uid,
              roomTitle: room['title'] as String?,
            ),
          ),
        );
      } else {
        final post = await SupabaseService.instance.getPost(targetId);
        if (post != null) {
          if (!context.mounted) return;
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)),
          );
        }
      }
    } catch (e) {
      debugPrint('NotificationService._handleNotificationTap: $e');
    }
  }

  Future<void> showLocalNotification({
    required String title,
    required String body,
    String? payload,
    int? id,
  }) async {
    const AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      'shabdika_channel',
      'शब्दिका Notifications',
      channelDescription: 'Main channel for app notifications',
      importance: Importance.max,
      priority: Priority.high,
    );
    // Shabdika 2.0 FIX: iOS details were missing — on iOS,
    // flutter_local_notifications shows NOTHING when the Darwin details are
    // null, so foreground pushes never appeared on TestFlight builds.
    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: true,
      presentBadge: true,
      interruptionLevel: InterruptionLevel.active,
    );
    await _localNotifications.show(
      id: id ?? DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: title,
      body: body,
      notificationDetails: const NotificationDetails(
        android: androidDetails,
        iOS: iosDetails,
      ),
      payload: payload,
    );
  }

  /// Sends an email notification to the user.
  Future<void> sendEmailNotification({
    required String email,
    required String subject,
    required String message,
  }) async {
    await EmailService.instance.sendEmail(
      recipientEmail: email,
      subject: subject,
      body: message,
      isHtml: false,
    );
  }

  RealtimeChannel? _notificationChannel;

  // ── Shabdika 2.0: incoming-call ring loop ────────────────────────────
  Timer? _ringTimer;

  void _startRingLoop() {
    _stopRingLoop();
    // Proper ringing: bundled looping ringtone (audioplayers) instead of the
    // near-silent system alert "tick". Haptic pulse stays on the loop.
    CallRingtone.startIncoming();
    _ringTimer = Timer.periodic(
        const Duration(milliseconds: 1800), (_) => HapticFeedback.heavyImpact());
  }

  void _stopRingLoop() {
    _ringTimer?.cancel();
    _ringTimer = null;
    CallRingtone.stopIncoming();
  }

  /// Stops the incoming-call ringtone. Called by VoiceCallScreen once the
  /// call is accepted/declined/ended (or its dispose).
  void stopIncomingRing() => _stopRingLoop();

  /// Shabdika 2.0: a 'call' notifications row was INSERTed live → present
  /// the NATIVE incoming-call screen (revision 5). The old in-app ring loop
  /// (audioplayers + haptics) remains only as the FALLBACK when the native
  /// CallKit presentation is unavailable — so a call can never arrive with
  /// zero ringing.
  Future<void> _handleIncomingCallRealtime(String callId) async {
    RealtimeChannel? watch;
    try {
      final uid = AuthService.instance.currentUid;
      if (uid == null) return;
      final call = await VoiceCallService.instance.getCall(callId);
      if (call == null || !call.isRinging || call.calleeUid != uid) return;

      // 1) Native call screen (CallKit on iOS, ConnectionService-style
      //    full-screen intent on Android) — handles ringing, vibration,
      //    Accept/Decline AND keeps ringing on the lock screen.
      final shown = await CallKitService.instance.showIncomingCall(
        callId: call.id,
        callerName: call.callerName.isNotEmpty ? call.callerName : 'Someone',
        callerImage: call.callerImage,
        kind: call.kind,
      );

      // 2) Watch the row while it rings: the caller cancelling, declining,
      //    timing out or ANY terminal transition closes the native UI at
      //    once — ringing stops immediately (requirement 8).
      watch = VoiceCallService.instance.subscribeCallChanges(
        callId: callId,
        onUpdated: (row) {
          final status = row['status']?.toString();
          if (status != null && status != 'ringing') {
            CallKitService.instance.endCall(callId);
            VoiceCallService.unsubscribe(watch!);
          }
        },
        onError: () {},
      );

      // 3) Fallback only when the native screen could not be shown (e.g.
      //    the plugin is unavailable on this device): the classic in-app
      //    ringing screen.
      if (!shown) {
        final nav = ShabkadaApp.navigatorKey.currentState;
        if (nav == null) return;
        _startRingLoop();
        await nav.push(MaterialPageRoute(
          builder: (_) => VoiceCallScreen(call: call, myUid: uid, isCaller: false),
        ));
        _stopRingLoop();
      }
    } catch (e) {
      debugPrint('NotificationService._handleIncomingCallRealtime: $e');
      _stopRingLoop();
    } finally {
      // Safety net: if the watch never fired (e.g. realtime hiccup), stop
      // unsubscribed — VoiceCallService.unsubscribe is idempotent-safe.
      if (watch != null) {
        // Deliberately left subscribed when still ringing — the onUpdated
        // branch unsubscribes on the first terminal status. When the call
        // was answered by the CallKit flow, the caller's updates stop
        // mattering; the channel is dropped by the plugin teardown in
        // CallKitService.endAllCalls(). To avoid channel leaks we detach
        // after the ring window (45 s ring timeout + grace).
        Future.delayed(const Duration(seconds: 60), () {
          VoiceCallService.unsubscribe(watch!);
        });
      }
    }
  }

  void startRealtimeListener(String uid) {
    _notificationChannel?.unsubscribe();

    // Save/refresh FCM token each time a session starts.
    saveFcmTokenForCurrentUser();

    _notificationChannel = Supabase.instance.client
        .channel('public:notifications:user:$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'notifications',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'recipient_uid',
            value: uid,
          ),
          callback: (payload) {
            final data = payload.newRecord;
            final type = data['type']?.toString();
            final targetId = data['target_id']?.toString();
            final senderName = data['sender_name']?.toString() ?? 'Someone';
            final content = data['content']?.toString();

            // Shabdika 2.0: full-screen incoming call — NOT a banner.
            if (type == 'call' && targetId != null) {
              _handleIncomingCallRealtime(targetId);
              return;
            }

            String title = 'शब्दिका';
            String body = 'You have a new interaction';

            switch (type) {
              case 'like':
                title = 'Someone loves your work!';
                body = '$senderName liked your post';
                break;
              case 'vote':
                title = 'New vote on your entry!';
                body = '$senderName voted for your challenge submission';
                break;
              case 'comment':
                title = 'New comment on your post';
                body = '$senderName commented: ${content ?? ''}';
                break;
              case 'follow':
                title = 'New follower!';
                body = '$senderName started following you';
                break;
              case 'repost':
                title = 'Your post was shared!';
                body = '$senderName shared your post';
                break;
              case 'repost_activity':
                title = 'New activity from $senderName';
                body = '$senderName shared a post';
                break;
              case 'new_post':
                title = '$senderName posted something new';
                body = (content != null && content.isNotEmpty) ? '"$content"' : 'A new piece is waiting for you';
                break;
              // Task 64 — reels/photos get accurate wording, never "a post".
              case 'new_reel':
                title = '$senderName posted a new reel 🎬';
                body = (content != null && content.isNotEmpty) ? '"$content"' : 'Tap to watch';
                break;
              case 'new_photo':
                title = '$senderName posted a new photo 📸';
                body = (content != null && content.isNotEmpty) ? '"$content"' : 'Tap to view';
                break;
              case 'story_mention':
                title = 'Story mention ✨';
                body = '$senderName mentioned you in their story';
                break;
              case 'story_repost':
                title = 'Your story was shared';
                body = '$senderName shared your story to their story';
                break;
              case 'story_share':
                title = 'Your post was shared';
                body = '$senderName shared your post to their story';
                break;
              case 'system':
                title = 'System Announcement';
                body = content ?? 'Important update from शब्दिका';
                break;
              case 'admin':
                title = senderName; // admin stores the custom notification title in sender_name
                body = content ?? 'You have a message from admin';
                break;
              default:
                if (data['title'] != null) title = data['title'].toString();
                if (data['body'] != null) body = data['body'].toString();
            }

            // Use notification row's own id for deduplication so that a
            // duplicate delivery (Realtime + FCM foreground) replaces rather
            // than stacks.
            final rowId = data['id']?.toString();
            final notifId = rowId != null
                ? rowId.hashCode.abs().remainder(100000)
                : DateTime.now().millisecondsSinceEpoch.remainder(100000);
            showLocalNotification(
              id: notifId,
              title: title,
              body: body,
              payload: jsonEncode({'type': type, 'targetId': targetId}),
            );
          },
        );

    _notificationChannel!.subscribe();
  }

  void stopRealtimeListener() {
    _notificationChannel?.unsubscribe();
    _notificationChannel = null;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Room Ended Screen
//  Shown when the user taps a live-room notification but the session is over.
// ─────────────────────────────────────────────────────────────────────────────
class _RoomEndedPage extends StatelessWidget {
  final String roomTitle;
  final String hostName;

  const _RoomEndedPage({required this.roomTitle, required this.hostName});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1A0A2E),
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.topLeft,
              child: IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white70),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            const Spacer(),
            // Mic icon with red overlay
            Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.06),
                    border: Border.all(color: Colors.white24, width: 2),
                  ),
                  child: const Icon(Icons.mic_off_rounded, color: Colors.white38, size: 44),
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(color: Colors.redAccent, shape: BoxShape.circle),
                    child: const Icon(Icons.close_rounded, color: Colors.white, size: 14),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            Text(
              roomTitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
                fontFamily: 'Georgia',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Hosted by $hostName',
              style: const TextStyle(color: Colors.white60, fontSize: 14),
            ),
            const SizedBox(height: 32),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 40),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white12),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.info_outline_rounded, color: Colors.white38, size: 18),
                  SizedBox(width: 10),
                  Text(
                    'This live room has ended.',
                    style: TextStyle(color: Colors.white70, fontSize: 14),
                  ),
                ],
              ),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 32, 32),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).pushNamedAndRemoveUntil('/main', (_) => false),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFC9A84C),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 0,
                  ),
                  child: const Text('Go to Home Feed', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
