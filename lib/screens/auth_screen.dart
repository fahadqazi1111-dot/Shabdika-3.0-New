// ignore_for_file: deprecated_member_use, unnecessary_nullable_for_final_variable_declarations, avoid_print

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:crypto/crypto.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';
import 'auth/banned_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../services/supabase_service.dart';
import 'otp_verification_screen.dart';
import 'profile_setup/profile_info_screen.dart';
import 'admin/admin_dashboard_screen.dart';
import 'admin/staff_login_screen.dart';
import 'forgot_password_screen.dart';
import '../services/notification_service.dart';
import '../services/email_service.dart';
import 'tos_screen.dart';
import 'dart:math';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  // No serverClientId: the native iOS Google SDK auto-generates a nonce when
  // serverClientId is set, and that nonce is never exposed to Dart — so Supabase
  // always rejects the token ("nonce mismatch"). Without serverClientId the SDK
  // returns a plain ID token (aud = iOS client ID, no nonce) which Supabase
  // accepts once the iOS client ID is added to Auth → Providers → Google →
  // Authorized Client IDs in the Supabase dashboard.
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    // iOS needs the client ID explicitly; Android reads it from google-services.json.
    // Passing an iOS client ID to Android causes ApiException (DEVELOPER_ERROR).
    clientId: Platform.isIOS
        ? '908175592243-nj8gu25hapep86anfciv7sjkbm9ommja.apps.googleusercontent.com'
        : null,
    scopes: ['email', 'profile'],
  );
  final SupabaseService _supabaseService = SupabaseService.instance;
  
  bool _isLoginMode = true;
  bool _obscurePassword = true;
  bool _isEmailLoading = false;
  bool _isGoogleLoading = false;
  bool _isAppleLoading = false;
  bool _termsAccepted = false;
  String? _errorMessage;
  int _adminTapCount = 0;
  Timer? _adminTapTimer;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  bool _isValidEmail(String email) {
    return RegExp(r"^[a-zA-Z0-9.a-zA-Z0-9.!#$%&'*+-/=?^_`{|}~]+@[a-zA-Z0-9]+\.[a-zA-Z]+")
        .hasMatch(email);
  }

  Future<void> _continueWithEmail() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();

    if (email.isEmpty || !_isValidEmail(email)) {
      setState(() => _errorMessage = "Enter a valid email address");
      return;
    }

    if (password.length < 6) {
      setState(() => _errorMessage = "Password must be at least 6 characters");
      return;
    }

    if (!_isLoginMode && !_termsAccepted) {
      setState(() => _errorMessage = "Please accept the community guidelines to continue.");
      return;
    }

    setState(() {
      _isEmailLoading = true;
      _errorMessage = null;
    });

    try {
      if (_isLoginMode) {
        // --- LOGIN MODE ---
        await AuthService.instance.signIn(email, password);
        if (!mounted) return;

        final user = AuthService.instance.currentProfile;
        if (user == null) throw Exception("Login failed — no user session.");

        if (user.isPermanentlyBanned) {
          // PERMANENT ban only: ban screen + sign-out — no app access at all.
          // Time-boxed restrictions enter the app normally (browse allowed;
          // publishing/sharing gated inside until the expiry).
          Navigator.pushReplacement(context,
              MaterialPageRoute(builder: (context) => const BannedScreen()));
          return;
        } else if (user.status == 'suspended' || user.status == 'deleted') {
          Navigator.pushReplacementNamed(context, '/reactivate');
        } else if (!user.onboardingComplete) {
          Navigator.pushReplacement(context, MaterialPageRoute(builder: (context) => const ProfileInfoScreen()));
        } else {
          _onSuccess();
        }

      } else {
        // --- SIGNUP MODE (Manual OTP via Gmail) ---
        // Generate a 6-digit OTP code
        final String otp = (Random().nextInt(900000) + 100000).toString();
        
        // Send it via our custom EmailService using your Gmail (shabkda@gmail.com)
        final sent = await EmailService.instance.sendOtpCode(email, otp);
        
        if (!sent) {
          throw Exception("Failed to send verification code. Please check your SMTP settings in constants.dart");
        }

        if (!mounted) return;
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => OtpVerificationScreen(
              email: email,
              password: password,
              manualOtp: otp, // Pass the code to verify against
            ),
          ),
        );
      }
    } on AuthException catch (e) {
      String msg = e.message;
      if (msg.contains('Invalid login credentials') || msg.contains('invalid_credentials')) {
        // Two real causes here:
        //  (a) Account exists in our public.users (Firebase-migrated or
        //      Google-only) but has no password set in Supabase Auth.
        //  (b) Genuinely wrong password / unregistered email.
        // Disambiguate by checking the public.users table.
        final exists = await _supabaseService.checkEmailExists(email);
        if (exists && mounted) {
          await _handleAccountWithoutPassword(email);
          return;
        }
        msg = "User not registered or incorrect password.";
      } else if (msg.contains('Email not confirmed')) {
        msg = "Please verify your email before logging in.";
      } else if (msg.contains('too many requests') || msg.contains('rate limit')) {
        msg = "Too many attempts. Please try again later.";
      }
      setState(() => _errorMessage = msg);
    } catch (e) {
      if (mounted) setState(() => _errorMessage = "Service error: ${e.toString()}");
    } finally {
      if (mounted) setState(() => _isEmailLoading = false);
    }
  }

  /// Account exists in public.users but Supabase Auth rejected the password.
  /// Most likely the user originally signed up with Google or was migrated from
  /// Firebase, so no password is on file. Offer them a one-tap password setup.
  Future<void> _handleAccountWithoutPassword(String email) async {
    if (!mounted) return;
    setState(() => _isEmailLoading = false);

    final shouldSend = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text("Set a password?", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: const Text(
          "This account was created with Google sign-in (or before email passwords were enabled). "
          "We'll send a setup link to your email so you can choose a password and use email + password sign-in from now on.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Use Google instead"),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text("Send setup link",
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
          ),
        ],
      ),
    );

    if (shouldSend == true && mounted) {
      try {
        await AuthService.instance.sendPasswordResetEmail(email);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Setup link sent. Check your email (and spam folder)."),
            backgroundColor: Colors.green,
          ),
        );
      } catch (e) {
        if (!mounted) return;
        setState(() => _errorMessage = "Couldn't send setup email: ${e.toString()}");
      }
    }
  }


  Future<void> _signInWithGoogle() async {

    setState(() {
      _isGoogleLoading = true;
      _errorMessage = null;
    });

    try {
      // Step 1: Trigger Google Sign-In (google_sign_in v6 API)
      final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
      if (googleUser == null) {
        setState(() => _isGoogleLoading = false);
        return; // User cancelled
      }

      // Step 2: Obtain tokens — Future in v6 (not a sync getter like v7)
      final GoogleSignInAuthentication googleAuth = await googleUser.authentication;
      final idToken = googleAuth.idToken;
      if (idToken == null) {
        throw Exception(
          "No ID token returned by Google. Check that the iOS client ID is correct in the GoogleSignIn constructor.",
        );
      }

      // Step 3: Sign in to Supabase with the Google ID token + access token
      await AuthService.instance.signInWithGoogle(
        idToken: idToken,
        accessToken: googleAuth.accessToken,
      );
      if (!mounted) return;

      // Link existing profile (migrated Firebase UID → new Supabase auth UID)
      // and clean up any duplicate rows created by previous sign-in attempts.
      await _supabaseService.linkProfileByEmail();
      if (!mounted) return;

      // Use the profile already loaded by loadProfile() — no second DB call needed.
      final user = AuthService.instance.currentProfile;

      if (user?.isPermanentlyBanned == true) {
        // PERMANENT ban only: ban screen + sign-out — no app access at all.
        // Time-boxed restrictions enter the app normally.
        if (!mounted) return;
        Navigator.pushReplacement(context,
            MaterialPageRoute(builder: (context) => const BannedScreen()));
        return;
      } else if (user?.status == 'suspended' || user?.status == 'deleted') {
        Navigator.pushReplacementNamed(context, '/reactivate');
      } else if (user?.onboardingComplete != true) {
        _showTermsPopup();
      } else {
        _onSuccess();
      }

    } catch (e) {
      if (mounted) {
        String msg = e.toString().replaceAll("Exception: ", "");
        if (msg.length > 200) msg = msg.substring(0, 200);
        setState(() => _errorMessage = "Google Sign-In failed: $msg");
        debugPrint("Google Sign-In error: $e");
      }
    } finally {
      if (mounted) setState(() => _isGoogleLoading = false);
    }
  }

  Future<void> _signInWithApple() async {
    if (!_isLoginMode && !_termsAccepted) {
      setState(() => _errorMessage = "Please accept the Terms of Service to continue.");
      return;
    }
    setState(() { _isAppleLoading = true; _errorMessage = null; });
    try {
      final rawNonce = _generateNonce();
      final hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();

      final credential = await SignInWithApple.getAppleIDCredential(
        scopes: [AppleIDAuthorizationScopes.email, AppleIDAuthorizationScopes.fullName],
        nonce: hashedNonce,
      );

      if (credential.identityToken == null) throw Exception("No identity token from Apple.");

      // Capture name Apple provides (only on first sign-in; null on subsequent)
      final givenName = credential.givenName ?? '';
      final familyName = credential.familyName ?? '';
      final appleDisplayName = [givenName, familyName]
          .where((s) => s.isNotEmpty)
          .join(' ');

      await AuthService.instance.signInWithApple(
        idToken: credential.identityToken!,
        nonce: rawNonce,
      );

      if (!mounted) return;
      final user = AuthService.instance.currentProfile;
      if (user?.isPermanentlyBanned == true) {
        // PERMANENT ban only: ban screen + sign-out — no app access at all.
        // Time-boxed restrictions enter the app normally.
        if (!mounted) return;
        Navigator.pushReplacement(context,
            MaterialPageRoute(builder: (context) => const BannedScreen()));
        return;
      } else if (user?.status == 'suspended' || user?.status == 'deleted') {
        Navigator.pushReplacementNamed(context, '/reactivate');
      } else if (user?.onboardingComplete != true) {
        _showTermsPopup(initialName: appleDisplayName.isNotEmpty ? appleDisplayName : null);
      } else {
        _onSuccess();
      }
    } catch (e) {
      if (mounted) {
        final msg = e.toString();
        // Don't show error if user simply cancelled the sheet
        if (!msg.contains('canceled') && !msg.contains('cancelled') && !msg.contains('AuthorizationErrorCode.canceled')) {
          setState(() => _errorMessage = "Apple Sign-In failed. Please try again.");
          debugPrint("Apple Sign-In error: $e");
        }
      }
    } finally {
      if (mounted) setState(() => _isAppleLoading = false);
    }
  }

  String _generateNonce([int length = 32]) {
    const charset = '0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._';
    final random = Random.secure();
    return List.generate(length, (_) => charset[random.nextInt(charset.length)]).join();
  }

  void _showTermsPopup({String? initialName}) {
    bool localTermsAccepted = false;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            title: Text("Terms of Service", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: AppConstants.inkColor)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Checkbox(
                      value: localTermsAccepted,
                      onChanged: (v) => setDialogState(() => localTermsAccepted = v ?? false),
                      activeColor: AppConstants.inkColor,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: RichText(
                          text: TextSpan(
                            style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor, height: 1.5),
                            children: [
                              const TextSpan(text: "I have read and agree to शब्दिका's "),
                              WidgetSpan(
                                child: GestureDetector(
                                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TosScreen())),
                                  child: Text(
                                    "Terms of Service",
                                    style: GoogleFonts.dmSans(
                                      fontSize: 12,
                                      color: AppConstants.inkColor,
                                      fontWeight: FontWeight.bold,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ),
                              ),
                              const TextSpan(text: " and Community Guidelines."),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  await AuthService.instance.signOut();
                  await _googleSignIn.signOut();
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) setState(() => _errorMessage = "You must accept the guidelines to join शब्दिका.");
                },
                child: Text("CANCEL", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.mutedColor)),
              ),
              ElevatedButton(
                onPressed: localTermsAccepted ? () {
                  Navigator.pop(ctx);
                  Navigator.pushReplacement(this.context, MaterialPageRoute(builder: (context) => ProfileInfoScreen(initialName: initialName)));
                } : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: Text("ACCEPT & CONTINUE", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        });
      }
    );
  }

  Future<void> _handleForgotPassword() async {
    final email = _emailController.text.trim();
    if (email.isEmpty || !_isValidEmail(email)) {
      setState(() => _errorMessage = "Please enter your email address to reset password.");
      return;
    }

    setState(() => _isEmailLoading = true);
    try {
      await AuthService.instance.sendPasswordResetEmail(email);
      if (mounted) {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            title: Text("Email Sent ✉️", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
            content: Text("A password reset link has been sent to $email. Please check your inbox (and spam) to reset your password.", style: GoogleFonts.dmSans()),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text("GOT IT", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.inkColor)),
              ),
            ],
          ),
        );
      }
    } on AuthException catch (e) {
      setState(() => _errorMessage = e.message);
    } catch (e) {
      setState(() => _errorMessage = "Failed to send reset email.");
    } finally {
      if (mounted) setState(() => _isEmailLoading = false);
    }
  }

  void _onSuccess() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isLoggedIn', true);
    // Preload first 5 posts so the feed renders instantly with real content.
    await _supabaseService.preloadFeedPosts();
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, '/main');
    // Sync FCM token in background (non-blocking)
    NotificationService().init();
  }

  void _onVersionTap() {
    _adminTapTimer?.cancel();
    _adminTapCount++;
    _adminTapTimer = Timer(const Duration(seconds: 2), () {
      _adminTapCount = 0;
    });

    if (_adminTapCount >= 10) {
      _adminTapCount = 0;
      _showAdminGate();
    }
  }

  void _showAdminGate() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => Container(
        decoration: BoxDecoration(
          color: AppColors.of(context).surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40, height: 4,
              decoration: BoxDecoration(color: AppColors.of(context).border, borderRadius: BorderRadius.circular(2)),
            ),
            const SizedBox(height: 20),
            Text("Admin Access", style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.of(context).ink)),
            const SizedBox(height: 8),
            Text("Choose how you want to sign in.", style: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 14)),
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.security_rounded, color: Colors.white),
                label: Text("Super Admin (PIN)", style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  Navigator.pop(sheetCtx);
                  _showSuperAdminPinGate();
                },
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.badge_rounded, color: AppConstants.inkColor),
                label: Text("Staff Login (Email & Password)", style: GoogleFonts.dmSans(color: AppConstants.inkColor, fontWeight: FontWeight.bold)),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  side: const BorderSide(color: AppConstants.inkColor),
                ),
                onPressed: () {
                  Navigator.pop(sheetCtx);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const StaffLoginScreen()));
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Task 68 — true only when the device holds a live Supabase session whose
  /// user passes the server-side admin check (users.is_admin / staff_admins).
  Future<bool> _hasLiveAdminSession() async {
    try {
      final sb = Supabase.instance.client;
      if (sb.auth.currentSession == null) return false;
      final ok = await sb.rpc('is_shabdika_admin');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Task 69 — PIN-only sign-in. The admin-pin-login Edge Function validates
  /// the PIN server-side and mints a REAL refresh token for the dedicated
  /// super admin account (shabdika.app@gmail.com). setSession() then behaves
  /// exactly like a normal login: persisted, auto-refreshed, and every admin
  /// RPC/RLS check runs with a genuine admin JWT (is_shabdika_admin = true).
  /// Returns false when the function is unreachable/rejects — callers fall
  /// back to the live-session check or the staff login screen.
  Future<bool> _superAdminPinLogin(String pin) async {
    try {
      final res = await Supabase.instance.client.functions.invoke(
        'admin-pin-login',
        body: {'pin': pin},
      );
      final data = res.data;
      final rt = data is Map ? data['refresh_token'] : null;
      if (rt is! String || rt.isEmpty) return false;
      await Supabase.instance.client.auth.setSession(rt);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _showSuperAdminPinGate() {
    final pinController = TextEditingController();
    bool loading = false;
    String? error;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          void verify() async {
            if (pinController.text.trim().isEmpty) return;
            setDialogState(() { loading = true; error = null; });
            try {
              final correctPin = await _supabaseService.getSuperAdminPin();
              if (!dialogCtx.mounted) return;
              if (pinController.text.trim() == correctPin) {
                Navigator.pop(dialogCtx);
                // Task 69 — PIN-only login: the Edge Function mints a REAL
                // session for the dedicated super admin account, so the
                // dashboard opens directly like before — but with a genuine
                // admin JWT behind every action (no more anonymous failures).
                final loggedIn =
                    await _superAdminPinLogin(pinController.text.trim());
                if (!mounted) return;
                if (loggedIn) {
                  Navigator.push(context, MaterialPageRoute(
                    builder: (_) => const AdminDashboardScreen(isSuperAdmin: true),
                  ));
                  return;
                }
                // Fallbacks — an existing live admin session also opens the
                // dashboard; otherwise the staff login screen (PIN alone can
                // never satisfy the server-side admin checks without it).
                final hasAdminSession = await _hasLiveAdminSession();
                if (!mounted) return;
                if (hasAdminSession) {
                  Navigator.push(context, MaterialPageRoute(
                    builder: (_) => const AdminDashboardScreen(isSuperAdmin: true),
                  ));
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: const Text(
                        'PIN verified. For security, please sign in with your admin account to open the dashboard.'),
                    backgroundColor: AppConstants.inkColor,
                    behavior: SnackBarBehavior.floating,
                  ));
                  Navigator.push(context, MaterialPageRoute(
                    builder: (_) => const StaffLoginScreen(),
                  ));
                }
              } else {
                setDialogState(() { loading = false; error = 'Incorrect PIN. Please try again.'; });
              }
            } catch (_) {
              if (dialogCtx.mounted) setDialogState(() { loading = false; error = 'Verification failed. Try again.'; });
            }
          }

          return AlertDialog(
            title: Text("Super Admin PIN", style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text("Enter your super admin PIN to continue."),
                const SizedBox(height: 16),
                TextField(
                  controller: pinController,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  maxLength: 6,
                  enabled: !loading,
                  onSubmitted: (_) => verify(),
                  decoration: InputDecoration(
                    hintText: "PIN",
                    border: const OutlineInputBorder(),
                    errorText: error,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: loading ? null : () => Navigator.pop(dialogCtx),
                child: const Text("CANCEL"),
              ),
              if (loading)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else
                TextButton(
                  onPressed: verify,
                  child: Text("ENTER", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.inkColor)),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isAnyLoading = _isEmailLoading || _isGoogleLoading || _isAppleLoading;
    
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: SingleChildScrollView(
        child: Column(
          children: [
            // Top Section
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(24, 64, 24, 36),
              decoration: BoxDecoration(
                color: const Color(0xFF4A145C), // Rich Deep Purple matching brand
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(32),
                  bottomRight: Radius.circular(32),
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF4A145C).withOpacity(0.4),
                    spreadRadius: 2,
                    blurRadius: 15,
                    offset: const Offset(0, 8),
                  )
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center, // Center aligned for enterprise look
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: AppConstants.goldColor.withOpacity(0.6), width: 2),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.2),
                          blurRadius: 15,
                          spreadRadius: 2,
                        ),
                      ],
                      image: const DecorationImage(
                        image: AssetImage('assets/images/logo.jpeg'),
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    _isLoginMode ? "Welcome back" : "Create Account",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _isLoginMode 
                        ? "Sign in to your writer's account" 
                        : "Join the largest community of soulful writers",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(
                      fontSize: 13,
                      color: Colors.white.withOpacity(0.7),
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
            
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Form
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "Email Address",
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          color: AppConstants.mutedColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        decoration: BoxDecoration(
                          color: col.inputFill,
                          border: Border.all(
                            color: _errorMessage != null && _emailController.text.isNotEmpty
                                ? AppConstants.roseColor
                                : col.border
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: TextField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          enabled: !isAnyLoading,
                          style: const TextStyle(fontSize: 14),
                          decoration: const InputDecoration(
                            hintText: "you@example.com",
                            hintStyle: TextStyle(color: AppConstants.mutedColor),
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        "Password",
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          color: AppConstants.mutedColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        decoration: BoxDecoration(
                          color: col.inputFill,
                          border: Border.all(color: col.border),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: TextField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          enabled: !isAnyLoading,
                          style: const TextStyle(fontSize: 14),
                          decoration: InputDecoration(
                            hintText: "••••••••",
                            hintStyle: TextStyle(color: AppConstants.mutedColor.withOpacity(0.4)),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                size: 18,
                                color: AppConstants.mutedColor,
                              ),
                              onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      GestureDetector(
                        onTap: _isLoginMode 
                            ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ForgotPasswordScreen())) 
                            : null,
                        child: Text(
                          _isLoginMode 
                              ? "Forgot password?" 
                              : "Enter a strong password for your account",
                          style: GoogleFonts.dmSans(
                            fontSize: 11,
                            color: _isLoginMode ? AppConstants.goldColor : AppConstants.mutedColor,
                            fontWeight: _isLoginMode ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                      ),
                    ],
                  ),
                  
                  const SizedBox(height: 24),
                  
                  if (_errorMessage != null)
                    Container(
                      padding: const EdgeInsets.all(12),
                      margin: const EdgeInsets.only(bottom: 24),
                      decoration: BoxDecoration(
                        color: AppConstants.roseColor.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppConstants.roseColor.withOpacity(0.2)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline, color: AppConstants.roseColor, size: 18),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: GoogleFonts.dmSans(
                                color: AppConstants.roseColor,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    
                  // Terms of Service Checkbox (Only for Email Signup)
                  if (!_isLoginMode)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: InkWell(
                        onTap: () => setState(() => _termsAccepted = !_termsAccepted),
                        borderRadius: BorderRadius.circular(8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Checkbox(
                              value: _termsAccepted,
                              onChanged: (v) => setState(() => _termsAccepted = v ?? false),
                              activeColor: AppConstants.inkColor,
                              visualDensity: VisualDensity.compact,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: RichText(
                                  text: TextSpan(
                                    style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor, height: 1.5),
                                    children: [
                                      const TextSpan(text: "I have read and agree to शब्दिका's "),
                                      WidgetSpan(
                                        child: GestureDetector(
                                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TosScreen())),
                                          child: Text(
                                            "Terms of Service",
                                            style: GoogleFonts.dmSans(
                                              fontSize: 12,
                                              color: AppConstants.inkColor,
                                              fontWeight: FontWeight.bold,
                                              decoration: TextDecoration.underline,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const TextSpan(text: " and Community Guidelines. This platform is for literary expression only. Hate speech targeting any religion, caste, gender, or community is strictly prohibited."),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                  ElevatedButton(
                    onPressed: isAnyLoading ? null : _continueWithEmail,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    child: _isEmailLoading
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Text(
                            _isLoginMode ? "Sign In →" : "Get Verification Code →",
                            style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                  ),
                  
                  const SizedBox(height: 20),
                  
                  Center(
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _isLoginMode = !_isLoginMode;
                        _errorMessage = null;
                      }),
                      child: RichText(
                        text: TextSpan(
                          style: GoogleFonts.dmSans(fontSize: 14, color: AppConstants.inkColor),
                          children: [
                            TextSpan(text: _isLoginMode ? "New writer? " : "Already have an account? "),
                            TextSpan(
                              text: _isLoginMode ? "Sign Up" : "Login",
                              style: const TextStyle(color: AppConstants.goldColor, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  
                  const SizedBox(height: 24),
                  
                  Row(
                    children: [
                      Expanded(child: Divider(color: AppConstants.borderColor)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text(
                          "or",
                          style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor),
                        ),
                      ),
                      Expanded(child: Divider(color: AppConstants.borderColor)),
                    ],
                  ),
                  
                  const SizedBox(height: 24),
                  
                  _buildSocialButton(
                    method: "google",
                    label: "Continue with Google",
                    onPressed: isAnyLoading ? null : _signInWithGoogle,
                    isLoading: _isGoogleLoading,
                  ),

                  if (Platform.isIOS) ...[
                    const SizedBox(height: 12),
                    _buildSocialButton(
                      method: "apple",
                      label: "Continue with Apple",
                      onPressed: isAnyLoading ? null : _signInWithApple,
                      isLoading: _isAppleLoading,
                    ),
                  ],

                  const SizedBox(height: 48),
                  
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.security, size: 14, color: AppConstants.mutedColor.withOpacity(0.5)),
                      const SizedBox(width: 8),
                      Text(
                        "Enterprise Secure Authentication",
                        style: GoogleFonts.dmSans(
                          fontSize: 11,
                          color: AppConstants.mutedColor.withOpacity(0.8),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),
                  // ── NEW: Hidden Admin Access ──
                  Center(
                    child: GestureDetector(
                      onTap: _onVersionTap,
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
                        child: Opacity(
                          opacity: 0.6,
                          child: Text(
                            "शब्दावली Version 1.1",
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              color: AppConstants.mutedColor,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSocialButton({required String method, required String label, required VoidCallback? onPressed, required bool isLoading}) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 13),
        side: BorderSide(
          color: isLoading ? AppConstants.inkColor : AppConstants.borderColor,
          width: isLoading ? 1.5 : 1,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        backgroundColor: AppColors.of(context).surface,
      ),
      child: isLoading 
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: AppConstants.inkColor),
          )
        : Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (method == "google")
                SvgPicture.string(
                  '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
                    <path fill="#FFC107" d="M43.611,20.083H42V20H24v8h11.303c-1.649,4.657-6.08,8-11.303,8c-6.627,0-12-5.373-12-12s5.373-12,12-12c3.059,0,5.842,1.154,7.961,3.039l5.657-5.657C34.046,6.053,29.268,4,24,4C12.955,4,4,12.955,4,24s8.955,20,20,20s20-8.955,20-20C44,22.659,43.862,21.35,43.611,20.083z"/>
                    <path fill="#FF3D00" d="M6.306,14.691l6.571,4.819C14.655,15.108,18.961,12,24,12c3.059,0,5.842,1.154,7.961,3.039l5.657-5.657C34.046,6.053,29.268,4,24,4C16.318,4,9.656,8.337,6.306,14.691z"/>
                    <path fill="#4CAF50" d="M24,44c5.166,0,9.86-1.977,13.409-5.192l-6.19-5.238C29.211,35.091,26.715,36,24,36c-5.202,0-9.619-3.317-11.283-7.946l-6.522,5.025C9.505,39.556,16.227,44,24,44z"/>
                    <path fill="#1976D2" d="M43.611,20.083H42V20H24v8h11.303c-0.792,2.237-2.231,4.166-4.087,5.571l6.19,5.238C36.971,39.205,44,34,44,24C44,22.659,43.862,21.35,43.611,20.083z"/>
                  </svg>''',
                  width: 20,
                  height: 20,
                )
              else if (method == "apple")
                const Icon(Icons.apple, size: 22, color: AppConstants.inkColor),
              const SizedBox(width: 12),
              Text(
                label,
                style: GoogleFonts.dmSans(
                  fontSize: 14,
                  color: AppConstants.inkColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
    );
  }
}