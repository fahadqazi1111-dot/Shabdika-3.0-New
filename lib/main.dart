// ignore_for_file: unused_import, deprecated_member_use

import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/auth_service.dart';
import 'services/supabase_service.dart';
import 'services/live_service.dart'; // Shabdika 3.0 — YouTube OAuth deep link
import 'package:google_fonts/google_fonts.dart';
import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'screens/profile_setup/profile_info_screen.dart';
import 'screens/auth/reactivation_screen.dart';
import 'screens/auth/banned_screen.dart';
import 'utils/constants.dart';
import 'utils/app_theme.dart';
import 'utils/theme_controller.dart'; // Revision 6 — System / Light / Dark switcher

import 'services/connectivity_service.dart';
import 'services/coin_service.dart'; // Rev 18 — daily USD→INR auto rate
import 'services/callkit_service.dart'; // Shabdika 3.0 rev 5 — native calling
import 'screens/error/no_internet_screen.dart';
import 'screens/main_nav_screen.dart';
import 'services/notification_service.dart';

import 'package:just_audio_background/just_audio_background.dart';
import 'utils/sound_util.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:app_links/app_links.dart';
import 'screens/post_detail_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/audio/live_room_screen.dart';
import 'widgets/reel_download_banner.dart'; // Task 49: TikTok-style download pill
import 'utils/app_font_controller.dart'; // Task 58: app-wide font style

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Task 51 — never let a widget-build error render as a silent blank area.
  // In release builds Flutter's default error widget paints NOTHING the user
  // can describe, which made feed issues impossible to diagnose remotely.
  // Every build-phase exception now shows a compact, tappable-looking report
  // with the actual error text — a single screenshot from a tester is enough
  // to pinpoint the broken widget.
  ErrorWidget.builder = (FlutterErrorDetails details) {
    FlutterError.reportError(details); // keep normal logging too
    final String msg = '${details.exception}';
    return Material(
      color: const Color(0xFFFFF4E5),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.bug_report_rounded,
                      size: 16, color: Color(0xFFB3261E)),
                  const SizedBox(width: 6),
                  Text(
                    'UI error',
                    style: GoogleFonts.dmSans(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFFB3261E),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                msg.length > 600 ? '${msg.substring(0, 600)}…' : msg,
                style: GoogleFonts.dmSans(
                  fontSize: 11,
                  height: 1.4,
                  color: const Color(0xFF5B3A1E),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  };

  runApp(_AppLoader());
}

/// True only when the stored refresh token is definitively unusable and the
/// session can never recover. Everything else (offline, timeouts, server
/// hiccups) keeps the session alive — autoRefresh will retry transparently.
bool _isFatalRefreshError(Object e) {
  final s = e.toString().toLowerCase();
  // Transient / network failures are NEVER fatal.
  const transient = [
    'socketexception', 'clientexception', 'timeoutexception',
    'failed host lookup', 'connection refused', 'connection closed',
    'connection errored', 'network is unreachable', 'handshake',
    'software caused connection abort', 'timed out',
  ];
  if (transient.any(s.contains)) return false;
  // Auth-level rejections ARE fatal.
  const fatal = [
    'refresh_token_not_found', 'refresh token not found',
    'invalid refresh token', 'invalid_refresh_token',
    'invalid_grant', 'session_not_found', 'session not found',
    'revoked', 'invalid credentials',
  ];
  if (fatal.any(s.contains)) return true;
  // GotrueException / AuthApiException often carry an HTTP status code in the
  // message. 400/401/403 = the server examined the token and rejected it;
  // 5xx/429 = server trouble, keep the session.
  for (final m in RegExp(r'status\s*code\D{0,4}(\d{3})').allMatches(s)) {
    final code = int.parse(m.group(1)!);
    if (code == 400 || code == 401 || code == 403) return true;
    if (code >= 500 || code == 429) return false;
  }
  // Unclassifiable — keep the session (safe default; the next authenticated
  // request will surface a clear error instead of silently logging out).
  return false;
}

class _AppLoader extends StatefulWidget {
  @override
  State<_AppLoader> createState() => _AppLoaderState();
}

class _AppLoaderState extends State<_AppLoader> {
  String? _error;
  Widget? _app;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      // Revision 6 — load the appearance preference FIRST so the real
      // MaterialApp launches directly in the chosen mode (no flash of the
      // wrong theme). Default stays System.
      try { await ThemeController.instance.load(); } catch (_) {}

      // ── Step 1: Firebase (both platforms) ──────────────────────────────────
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

      // ── Step 2: Supabase (both platforms) ─────────────────────────────────
      const useDevDb = bool.fromEnvironment('USE_DEV_DB', defaultValue: false);
      await Supabase.initialize(
        url: useDevDb
            ? 'https://YOUR_DEV_PROJECT_ID.supabase.co'
            : 'https://bgfkcspiofokvgkriptv.supabase.co',
        anonKey: useDevDb
            ? 'YOUR_DEV_ANON_KEY'
            : 'sb_publishable_xSVm94tmYLevbThIJUya8Q_srXXQF2z',
      );

      // ── Step 3: Android-only heavy init ───────────────────────────────────
      // On iOS every third-party init that touches native audio/sign-in is
      // deferred to AppBootstrap._initIOS() which runs after the UI is visible.
      // This prevents any native-thread block from causing a blank launch screen.
      if (!Platform.isIOS) {
        try { await NotificationService().init(); } catch (e) { debugPrint('NotificationService: $e'); }
        // Revision 5 — WhatsApp-style native calling. Registers the
        // CallKit/event stream + full-screen-intent permission so Accept /
        // Decline from the native call screen (including app-killed cold
        // starts) always reach VoiceCallService.
        try { await CallKitService.instance.init(); } catch (e) { debugPrint('CallKitService: $e'); }
        try {
          await JustAudioBackground.init(
            androidNotificationChannelId: 'com.ryanheise.bg_demo.channel.audio',
            androidNotificationChannelName: 'Audio playback',
            androidNotificationOngoing: true,
          );
        } catch (e) { debugPrint('JustAudioBackground: $e'); }
        try { await SoundUtil.init(); } catch (e) { debugPrint('SoundUtil: $e'); }
      }

      // ── Step 4: Auth cache (both platforms) ───────────────────────────────
      // Task 60 — after an APP UPDATE the stored session often hydrates a
      // tick AFTER initialize() returns, and the restored access token is
      // frequently already expired. Both made every auth.uid() RPC return
      // silently-empty lists (no chats, no profile data) until the user
      // logged out and back in. Three fixes:
      //   a) briefly wait for the stored session to hydrate;
      //   b) force a token refresh so every query runs with a valid JWT;
      //   c) if the refresh token is dead, sign out CLEANLY so the user
      //      lands on the login screen instead of an empty app.
      dynamic session = Supabase.instance.client.auth.currentSession;
      if (session == null) {
        for (var i = 0; i < 20 && session == null; i++) {
          await Future.delayed(const Duration(milliseconds: 100));
          session = Supabase.instance.client.auth.currentSession;
        }
      }
      if (session != null) {
        try {
          await Supabase.instance.client.auth.refreshSession();
        } catch (e) {
          // Task 68 — ONLY discard the session when the refresh token itself
          // is dead (revoked / not found / bad grant). A transient network
          // failure (offline at launch, flaky mobile data, captive portal,
          // 5xx) must NOT sign the user out: supabase autoRefresh retries in
          // the background and the next request transparently succeeds.
          // Signing out on any failure previously created a "zombie" state —
          // the UI (isLoggedIn pref) still showed the app incl. the admin
          // dashboard, but every authenticated/RPC call ran as anon and
          // failed with misleading "Not authenticated" / "Only platform
          // admins" errors.
          if (_isFatalRefreshError(e)) {
            debugPrint('Refresh token dead — signing out cleanly: $e');
            try { await Supabase.instance.client.auth.signOut(); } catch (_) {}
            session = null;
            try {
              final sp = await SharedPreferences.getInstance();
              await sp.setBool('isLoggedIn', false);
            } catch (_) {}
          } else {
            debugPrint('Transient refresh failure — keeping session: $e');
          }
        }
      }
      if (session != null) {
        try {
          await AuthService.instance.loadProfile();
          unawaited(SupabaseService.instance.warmCache());
          unawaited(SupabaseService.instance.loadBlockCache());
        } catch (e) { debugPrint('AuthService: $e'); }
      }

      // Rev 18 — daily USD→INR auto-refresh (fire-and-forget): loads the
      // finance config, then fetches Frankfurter's rate. The server-side RPC
      // accepts at most one update per 20 hours; on any failure the last
      // saved rate keeps driving every USD / INR price. No manual update.
      unawaited(() async {
        await CoinService.instance.loadFinanceConfig();
        await CoinService.instance.refreshFxRateIfStale();
      }());

      // Revision 5 — init CallKit on iOS too (deferred init keeps the launch
      // screen unblocked; the same service powers iOS CallKit UI + events).
      // Also drains any Accept that landed before the navigator existed.
      if (Platform.isIOS) {
        try { await CallKitService.instance.init(); } catch (e) { debugPrint('CallKitService: $e'); }
      }

      // ── Step 5: Determine initial route ───────────────────────────────────
      final prefs = await SharedPreferences.getInstance();
      final prefsLoggedIn = prefs.getBool('isLoggedIn') ?? false;

      String initRoute = '/';
      if (session != null || prefsLoggedIn) {
        // Only a PERMANENT ban (is_blocked with no expiry) lands on the ban
        // screen. A time-boxed restriction (auto daily-limit / admin
        // restriction with block_expires_at) enters the app normally — the
        // user keeps browsing; publishing/sharing is gated inside.
        initRoute = (session != null &&
                AuthService.instance.currentProfile?.isPermanentlyBanned == true)
            ? '/banned'
            : '/main';
      } else if (prefs.getBool(AppConstants.onboardingKey) == true) {
        initRoute = '/auth';
      }

      setState(() => _app = ShabkadaApp(initialRoute: initRoute));
    } catch (e, st) {
      debugPrint('Boot error: $e\n$st');
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.white,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Startup error:\n$_error',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: Colors.red),
              ),
            ),
          ),
        ),
      );
    }
    if (_app != null) return _app!;
    // Show branded spinner while booting — never a blank white screen.
    return const MaterialApp(
      home: Scaffold(
        backgroundColor: Color(0xFFFAEBE8),
        body: Center(child: CircularProgressIndicator(color: Color(0xFF4A145C))),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  AppBootstrap
//
//  Sits silently inside the MaterialApp builder.
//  On iOS: deferred init (notifications, sign-in, sounds) runs here — after
//  the UI is already rendered, so any hang doesn't block the launch screen.
//  On Android: full init already done in _boot(); only realtime listeners here.
// ─────────────────────────────────────────────────────────────────────────────
class AppBootstrap extends StatefulWidget {
  final Widget child;
  const AppBootstrap({super.key, required this.child});

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> with WidgetsBindingObserver {
  String? _lastSessionUid;
  StreamSubscription? _linkSub;

  @override
  void initState() {
    super.initState();
    // Task 61 — heal the JWT every time the app comes back to the
    // foreground. Long background stretches (or an app UPDATE while the
    // token aged out) leave an expired access token; supabase_flutter's
    // background timer does not always recover it in time, which produced
    // "Please sign in to continue" on the first taps after reopening.
    WidgetsBinding.instance.addObserver(this);
    // Also force one heal right after mount — covers an app UPDATE cold
    // start where the stored access token is already expired: the boot
    // refresh and this one together make every early query run on a
    // fresh token.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SupabaseService.instance.ensureFreshSession();
    });

    // iOS deferred init — fire-and-forget so a hang doesn't freeze the UI.
    if (Platform.isIOS) {
      _initIOS();
    }

    // Task 60 — cold-start session restore: the initialSession event can fire
    // BEFORE this widget mounts, so the listener below never sees it and the
    // one-time init (notifications, heartbeat, profile, font) silently never
    // runs — chats/data look "missing" until re-login. Re-run it manually.
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSessionInit());

    AuthService.instance.onAuthStateChange.listen((authState) {
      // rev 20 — dedup on the AUTH-level uid (stable across profile reloads).
      // The old guard used currentUid, which falls back to the Supabase auth
      // UUID while loadProfile() is mid-flight (_profile == null), so the
      // rapid-fire events at app open (initialSession → signedIn →
      // userUpdated/tokenRefreshed) each re-triggered loadProfile() — the
      // notifier flapped null↔profile and the home blue-tick card flickered.
      final uid = AuthService.instance.currentUser?.id ??
          AuthService.instance.currentUid;
      _runSessionInit(uid);
    });
    _initDeepLinks();
  }

  void _runSessionInit(String? uid) {
    if (uid != null) {
      NotificationService().startRealtimeListener(uid);
      // Task 58: presence heartbeat ("Active now" / last seen in DMs).
      SupabaseService.instance.startLastSeenHeartbeat();
      if (uid != _lastSessionUid) {
        _lastSessionUid = uid;
        AuthService.instance.loadProfile();
        unawaited(SupabaseService.instance.loadBlockCache());
        unawaited(SupabaseService.instance.runWeeklyBadgePipeline());
        unawaited(_loadFontPref(uid));
      }
    } else {
      NotificationService().stopRealtimeListener();
      SupabaseService.instance.stopLastSeenHeartbeat();
    }
  }

  void _ensureSessionInit() {
    _runSessionInit(AuthService.instance.currentUid);
  }

  // Task 61 — foreground resume: heal an aged-out token + ping presence so
  // "Active now" is correct immediately after reopening the app.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      SupabaseService.instance.ensureFreshSession();
      SupabaseService.instance.touchLastSeen();
      // Revision 5 — a call accepted on the NATIVE screen while the app was
      // in the background has no Dart event yet; the resume sweep answers
      // and opens the in-app call screen.
      CallKitService.instance.processPendingAcceptedCalls();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _linkSub?.cancel();
    super.dispose();
  }

  // Task 58: adopt the account's font style when no local choice exists yet.
  Future<void> _loadFontPref(String uid) async {
    final serverFont = await SupabaseService.instance.fetchAppFontStyle(uid);
    await AppFontController.instance.load(serverFont: serverFont);
  }

  // Runs on iOS only, after the UI is visible.
  // Each step is individually guarded — one failure never blocks the next.
  Future<void> _initIOS() async {
    // Small delay so the splash screen renders before any permission dialogs.
    await Future.delayed(const Duration(milliseconds: 500));

    try { await NotificationService().init(); }
    catch (e) { debugPrint('iOS NotificationService: $e'); }

    try { await SoundUtil.init(); }
    catch (e) { debugPrint('iOS SoundUtil: $e'); }
  }

  void _initDeepLinks() {
    final appLinks = AppLinks();
    // Handle link that launched the app cold.
    appLinks.getInitialLink().then((uri) {
      if (uri != null) _handleDeepLink(uri);
    });
    // Handle links while the app is already running.
    _linkSub = appLinks.uriLinkStream.listen(_handleDeepLink);
  }

  void _handleDeepLink(Uri uri) async {
    final nav = ShabkadaApp.navigatorKey.currentState;
    if (nav == null) return;

    // Shabdika 3.0 — YouTube OAuth redirect (Admin → Live Management →
    // Connect YouTube): shabdika://youtube-oauth?code=...&scope=...
    if (uri.scheme == 'shabdika' && uri.host == 'youtube-oauth') {
      final code = uri.queryParameters['code'];
      if (code != null && code.isNotEmpty) {
        final reqId = await LiveService.instance.exchangeYouTubeCode(code);
        if (reqId != null) {
          // Poll the server-side exchange a few times; the admin Live page is
          // also polling status, this just shortens the feedback loop.
          for (int i = 0; i < 10; i++) {
            await Future.delayed(const Duration(milliseconds: 800));
            final (ok, err) =
                await LiveService.instance.pollYouTubeExchange(reqId);
            if (ok || (err != null && err.isNotEmpty)) {
              debugPrint('YouTube OAuth exchange: ok=$ok err=$err');
              break;
            }
          }
        }
      }
      return;
    }

    // Custom scheme: shabdika://post/<id>  →  host='post', pathSegments=['<id>']
    // HTTPS App Link: https://shabkda-4a767.web.app/post/<id>  →  pathSegments=['post','<id>']
    final String? pathType;
    final String? targetId;
    if (uri.scheme == 'shabdika') {
      pathType = uri.host.isNotEmpty ? uri.host : null;
      targetId = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
    } else {
      pathType = uri.pathSegments.length >= 2 ? uri.pathSegments[0] : null;
      targetId = uri.pathSegments.length >= 2 ? uri.pathSegments[1] : null;
    }

    if (pathType == 'post' && targetId != null) {
      final post = await SupabaseService.instance.getPost(targetId);
      if (post != null) {
        // Ensure /main is always the back-stack base so pressing back
        // returns the user to the home feed, not the login screen.
        if (AuthService.instance.isLoggedIn) {
          nav.pushNamedAndRemoveUntil('/main', (_) => false);
        }
        nav.push(MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
      }
    } else if (pathType == 'profile' && targetId != null) {
      if (AuthService.instance.isLoggedIn) {
        nav.pushNamedAndRemoveUntil('/main', (_) => false);
      }
      nav.push(MaterialPageRoute(builder: (_) => ProfileScreen(uid: targetId)));
    } else if (pathType == 'room' && targetId != null) {
      final roomId = targetId;
      final roomMap = await SupabaseService.instance.getLiveRoom(roomId);
      if (roomMap == null || roomMap['is_live'] != true) return;

      final uid = AuthService.instance.currentUid;
      if (uid == null) return;
      final user = await SupabaseService.instance.getUserProfile(uid);
      if (user == null) return;

      if (AuthService.instance.isLoggedIn) {
        nav.pushNamedAndRemoveUntil('/main', (_) => false);
      }
      nav.push(MaterialPageRoute(
        builder: (_) => LiveRoomScreen(
          roomId: roomId,
          isHost: roomMap['host_uid'] == user.uid,
          userName: user.name,
          userId: user.uid,
          roomTitle: roomMap['title'] as String?,
        ),
      ));
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ─────────────────────────────────────────────────────────────────────────────
//  Root App Widget
// ─────────────────────────────────────────────────────────────────────────────
class ShabkadaApp extends StatefulWidget {
  final String initialRoute;
  const ShabkadaApp({super.key, required this.initialRoute});

  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  @override
  State<ShabkadaApp> createState() => _ShabkadaAppState();
}

class _ShabkadaAppState extends State<ShabkadaApp> with WidgetsBindingObserver {
  final ConnectivityService _connectivityService = ConnectivityService();
  static final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
  bool _wasOffline = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Task 58: load the persisted font choice and rebuild on changes.
    AppFontController.instance.addListener(_onFontChanged);
    unawaited(AppFontController.instance.load());
    // Revision 6: rebuild when the user switches System / Light / Dark.
    ThemeController.instance.addListener(_onThemeChanged);
    if (!ThemeController.instance.loaded) {
      unawaited(ThemeController.instance.load());
    }
    // Revision 5 — an incoming call ACCEPTED from the native screen during
    // a cold start waits here; drain it once the first frame exists so the
    // in-app call screen opens with the Zego media session ready.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      CallKitService.instance.processPendingAcceptedCalls();
    });
    _connectivityService.statusStream.listen((status) {
      if (status == ConnectivityStatus.offline) {
        _wasOffline = true;
        scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.wifi_off_rounded, color: Colors.white, size: 20),
                const SizedBox(width: 12),
                Text("You are currently offline.", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white)),
              ],
            ),
            backgroundColor: Colors.red.shade800,
            duration: const Duration(days: 1),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else if (status == ConnectivityStatus.online && _wasOffline) {
        _wasOffline = false;
        scaffoldMessengerKey.currentState?.hideCurrentSnackBar();
        scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.wifi_rounded, color: Colors.white, size: 20),
                const SizedBox(width: 12),
                Text("You are now connected.", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.white)),
              ],
            ),
            backgroundColor: Colors.green.shade600,
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    });
  }

  void _onFontChanged() {
    if (mounted) setState(() {});
  }

  // Revision 6 — rebuild MaterialApp when the user switches System/Light/Dark
  // in Settings → Appearance.
  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  // Task 58: accurate presence — touch the instant the app returns to the
  // foreground; the periodic heartbeat keeps it fresh while it stays open.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      SupabaseService.instance.touchLastSeen();
      SupabaseService.instance.startLastSeenHeartbeat();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppFontController.instance.removeListener(_onFontChanged);
    ThemeController.instance.removeListener(_onThemeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fonts = AppFontController.instance;
    final theme = AppTheme.light.copyWith(textTheme: fonts.applyTo(AppTheme.light.textTheme));
    final darkTheme = AppTheme.dark.copyWith(textTheme: fonts.applyTo(AppTheme.dark.textTheme));
    return MaterialApp(
      navigatorKey: ShabkadaApp.navigatorKey,
      scaffoldMessengerKey: scaffoldMessengerKey,
      title: AppConstants.appNameEnglish,
      debugShowCheckedModeBanner: false,
      theme: theme,
      darkTheme: darkTheme,
      // Revision 6 — the user's Appearance choice (System / Light / Dark),
      // persisted on the device. Default: System.
      themeMode: ThemeController.instance.mode,
      builder: (context, child) {
        return AppBootstrap(
          // Task 49: the reel-download progress pill floats above every screen.
          child: Stack(
            fit: StackFit.expand,
            children: [
              child ?? const SizedBox(),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ReelDownloadBanner(),
              ),
            ],
          ),
        );
      },
      initialRoute: widget.initialRoute,
      routes: {
        '/': (context) => const SplashScreen(),
        '/auth': (context) => const AuthScreen(),
        '/main': (context) => const MainNavScreen(),
        '/reactivate': (context) => const ReactivationScreen(),
        '/banned': (context) => const BannedScreen(),
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Splash Screen
// ─────────────────────────────────────────────────────────────────────────────
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  Future<void> _handleStart() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.onboardingKey, true);
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, '/auth');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.bgColor,
      body: Stack(
        children: [
          // Background gradient
          Container(
            width: double.infinity,
            height: double.infinity,
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.topRight,
                radius: 1.5,
                colors: [
                  Color(0xFFF8DAE2),
                  Color(0xFFFAEBE8),
                ],
                stops: [0.0, 0.7],
              ),
            ),
          ),
          // Background artwork
          Positioned.fill(
            child: Image.asset(
              'assets/images/splash_bg.jpeg',
              fit: BoxFit.fitWidth,
              alignment: Alignment.center,
              color: const Color(0xFFFAEBE8),
              colorBlendMode: BlendMode.darken,
            ),
          ),
          // Content
          SafeArea(
            child: Column(
              children: [
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 32, vertical: 48),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _handleStart,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF4A145C),
                        padding:
                            const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        elevation: 8,
                        shadowColor:
                            const Color(0xFF4A145C).withOpacity(0.5),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            "Get Started",
                            style: GoogleFonts.dmSans(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                              letterSpacing: 1,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Icon(Icons.arrow_forward_rounded,
                              color: Colors.white, size: 20),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
