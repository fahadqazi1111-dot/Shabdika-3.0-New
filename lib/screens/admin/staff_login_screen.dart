// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';

import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import 'admin_dashboard_screen.dart';

/// Task 69 — staff login now accepts EVERY way a person can hold an app
/// account, so the super admin can promote an already-registered user from
/// the dashboard and that person immediately opens the same dashboard with
/// the credentials they already have:
///
///   1. Staff credentials created from the "Add Staff Admin / Create
///      Moderator" dialog (legacy staff_admins password) — checked first,
///      and it never touches the app session.
///   2. Their APP account email + password (Supabase Auth) — the fallback.
///   3. "Continue with Google" — for users who registered with Google.
///
/// Every path ends in the same gate: the email must exist in staff_admins
/// with is_active = true, otherwise access is refused.
class StaffLoginScreen extends StatefulWidget {
  const StaffLoginScreen({super.key});

  @override
  State<StaffLoginScreen> createState() => _StaffLoginScreenState();
}

class _StaffLoginScreenState extends State<StaffLoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _supabaseService = SupabaseService.instance;

  // Same GoogleSignIn configuration as the main auth screen: iOS needs the
  // explicit client ID, Android reads it from google-services.json.
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    clientId: Platform.isIOS
        ? '908175592243-nj8gu25hapep86anfciv7sjkbm9ommja.apps.googleusercontent.com'
        : null,
    scopes: ['email', 'profile'],
  );

  bool _loading = false;
  bool _googleLoading = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _enterDashboard(Map<String, dynamic> admin) {
    final roles = List<String>.from(admin['roles'] ?? []);
    final name = admin['name'] as String?;
    // Task 64 — moderators and admins share this login; the dashboard adapts.
    final kind = (admin['kind'] as String?) ?? 'admin';
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => AdminDashboardScreen(
          isSuperAdmin: false,
          roles: roles,
          adminName: name,
          staffKind: kind,
        ),
      ),
    );
  }

  Future<void> _login() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Please enter email and password.');
      return;
    }
    setState(() { _loading = true; _error = null; });

    // ── Path 1 (legacy): staff credentials assigned by the super admin. ──
    final admin = await _supabaseService.authenticateStaffAdmin(email, password);
    if (!mounted) return;
    if (admin != null) {
      _enterDashboard(admin);
      return;
    }

    // ── Path 2 (Task 69): the user's APP account email + password. ──
    // Promoted registered users were never given a staff password — they
    // sign in with the credentials of their existing app account.
    final previousEmail = AuthService.instance.currentEmail?.trim().toLowerCase();
    try {
      await AuthService.instance.signIn(email, password);
      final staff = await _supabaseService.getActiveStaffAdminByEmail(email);
      if (!mounted) return;
      if (staff != null) {
        await _supabaseService.linkProfileByEmail();
        if (!mounted) return;
        _enterDashboard(staff);
        return;
      }
      // Real app account, but not staff. If we just switched the device's
      // app session to a DIFFERENT user, undo it — a failed staff attempt
      // must not silently log someone else into the app.
      final signedEmail = AuthService.instance.currentEmail?.trim().toLowerCase();
      if (signedEmail != null && signedEmail != previousEmail) {
        await AuthService.instance.signOut();
      }
      setState(() {
        _loading = false;
        _error = 'This account is not registered as staff.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Invalid credentials or account inactive.'; });
    }
  }

  Future<void> _loginWithGoogle() async {
    setState(() { _googleLoading = true; _error = null; });
    final previousEmail = AuthService.instance.currentEmail?.trim().toLowerCase();
    try {
      // Step 1: Google account chooser (google_sign_in v6 API).
      final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
      if (googleUser == null) {
        if (mounted) setState(() => _googleLoading = false);
        return; // User cancelled
      }

      // Step 2: tokens — Future in v6 (not a sync getter like v7).
      final GoogleSignInAuthentication googleAuth = await googleUser.authentication;
      final idToken = googleAuth.idToken;
      if (idToken == null) {
        throw Exception('No ID token returned by Google.');
      }

      // Step 3: authenticate the app account with Supabase via Google.
      await AuthService.instance.signInWithGoogle(
        idToken: idToken,
        accessToken: googleAuth.accessToken,
      );
      if (!mounted) return;

      // Step 4: staff gate — the Google account must be registered staff.
      final email = AuthService.instance.currentEmail?.trim().toLowerCase() ??
          googleUser.email.trim().toLowerCase();
      final staff = await _supabaseService.getActiveStaffAdminByEmail(email);
      if (staff != null) {
        // Link the existing app profile (migrated UID → Supabase auth UID),
        // then open the dashboard with this staff member's scoped access.
        await _supabaseService.linkProfileByEmail();
        if (!mounted) return;
        _enterDashboard(staff);
        return;
      }

      // Not staff — clean up so a failed staff attempt doesn't leave the
      // device signed into the app as this Google account.
      await AuthService.instance.signOut();
      try { await _googleSignIn.signOut(); } catch (_) {}
      if (!mounted) return;
      setState(() {
        _googleLoading = false;
        _error = 'This Google account is not registered as staff.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _googleLoading = false;
        _error = e.toString().contains('permanently deleted')
            ? 'This account has been permanently deleted and cannot be reactivated.'
            : 'Google sign-in failed. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: AppConstants.inkColor,
        title: Text('Staff Login', style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 24),
            Icon(Icons.badge_rounded, size: 64, color: col.ink),
            const SizedBox(height: 24),
            Text(
              'Admin Staff Login',
              textAlign: TextAlign.center,
              style: GoogleFonts.playfairDisplay(fontSize: 26, fontWeight: FontWeight.bold, color: col.text),
            ),
            const SizedBox(height: 8),
            Text(
              'Sign in with your app account, Google, or the credentials assigned by the super admin.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 14, color: col.muted),
            ),
            const SizedBox(height: 40),
            TextField(
              controller: _emailController,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                labelText: 'Email',
                prefixIcon: const Icon(Icons.email_outlined),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _passwordController,
              obscureText: _obscure,
              decoration: InputDecoration(
                labelText: 'Password',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onSubmitted: (_) => _login(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: GoogleFonts.dmSans(color: Colors.red, fontSize: 13), textAlign: TextAlign.center),
            ],
            const SizedBox(height: 28),
            SizedBox(
              height: 52,
              child: ElevatedButton(
                onPressed: (_loading || _googleLoading) ? null : _login,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _loading
                    ? const CircularProgressIndicator(color: Colors.white, strokeWidth: 2)
                    : Text('LOGIN', style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold, letterSpacing: 1.5)),
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                const Expanded(child: Divider()),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    'or',
                    style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor),
                  ),
                ),
                const Expanded(child: Divider()),
              ],
            ),
            const SizedBox(height: 24),
            SizedBox(
              height: 50,
              child: OutlinedButton(
                onPressed: (_loading || _googleLoading) ? null : _loginWithGoogle,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  side: BorderSide(
                    color: _googleLoading ? AppConstants.inkColor : AppConstants.borderColor,
                    width: _googleLoading ? 1.5 : 1,
                  ),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  backgroundColor: col.surface,
                ),
                child: _googleLoading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppConstants.inkColor),
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SvgPicture.string(
                            '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
                              <path fill="#FFC107" d="M43.611,20.083H42V20H24v8h11.303c-1.649,4.657-6.08,8-11.303,8c-6.627,0-12-5.373-12-12s5.373-12,12-12c3.059,0,5.842,1.154,7.961,3.039l5.657-5.657C34.046,6.053,29.268,4,24,4C12.955,4,4,12.955,4,24s8.955,20,20,20s20-8.955,20-20C44,22.659,43.862,21.35,43.611,20.083z"/>
                              <path fill="#FF3D00" d="M6.306,14.691l6.571,4.819C14.655,15.108,18.961,12,24,12c3.059,0,5.842,1.154,7.961,3.039l5.657-5.657C34.046,6.053,29.268,4,24,4C16.318,4,9.656,8.337,6.306,14.691z"/>
                              <path fill="#4CAF50" d="M24,44c5.166,0,9.86-1.977,13.409-5.192l-6.19-5.238C29.211,35.091,26.715,36,24,36c-5.202,0-9.619-3.317-11.283-7.946l-6.522,5.025C9.505,39.556,16.227,44,24,44z"/>
                              <path fill="#1976D2" d="M43.611,20.083H42V20H24v8h11.303c-0.792,2.237-2.231,4.166-4.087,5.571l6.19,5.238C36.971,39.205,44,34,44,24C44,22.659,43.862,21.35,43.611,20.083z"/>
                            </svg>''',
                            width: 20,
                            height: 20,
                          ),
                          const SizedBox(width: 12),
                          Text(
                            'Continue with Google',
                            style: GoogleFonts.dmSans(
                              fontSize: 14,
                              color: AppConstants.inkColor,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
