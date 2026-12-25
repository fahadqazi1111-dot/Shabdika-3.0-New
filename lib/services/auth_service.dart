import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import '../models/user_model.dart';
import 'supabase_service.dart';

/// Single source of truth for authentication.
///
/// Uses Supabase Auth for all login/signup operations.
/// After sign-in it resolves the app-level profile UID by looking up
/// public.users by email — so existing Firebase UIDs are preserved for all
/// Firestore data links. New users get the Supabase Auth UUID as their UID.
class AuthService {
  static final AuthService instance = AuthService._();
  AuthService._();

  final SupabaseClient _sb = Supabase.instance.client;

  // Lightweight profile — just enough to resolve the app-level UID.
  UserModel? _profile;

  /// Reactive notifier — any widget wrapping itself in ValueListenableBuilder
  /// on this will rebuild the moment loadProfile() or setProfile() fires.
  final ValueNotifier<UserModel?> profileNotifier = ValueNotifier(null);

  /// The UID used in ALL data queries (Firestore + Supabase).
  /// For existing users: original Firebase UID.
  /// For brand-new users: Supabase Auth UUID (before profile is created).
  String? get currentUid => _profile?.uid ?? _sb.auth.currentUser?.id;

  String? get currentEmail => _profile?.email ?? _sb.auth.currentUser?.email;
  UserModel? get currentProfile => _profile;
  bool get isLoggedIn => _sb.auth.currentSession != null;

  Stream<AuthState> get onAuthStateChange => _sb.auth.onAuthStateChange;

  User? get currentUser => _sb.auth.currentUser;

  // ── Profile resolution ─────────────────────────────────────────────────────

  /// Fetches the lightweight profile from public.users by email.
  /// Called automatically after every sign-in.
  ///
  /// rev 20 — FLICKER FIX (home blue-tick card / profile headers flapping):
  /// this method used to null [profileNotifier] BEFORE the fetch on every
  /// call, so any repeated load (auth-state events at app open, badge
  /// pipeline, privacy updates…) drove every listener null→profile→null→…
 /// — the home screen's verified flag toggled with it and the blue-tick
  /// suggestion card appeared/disappeared over and over. Now the previous
  /// identity stays visible while the refresh is in flight; the notifier
  /// only changes on a REAL identity change (account switch, row gone, or
  /// fields actually differing). The wrong-user-comment protection is
  /// preserved: on a genuine account switch (email changed) the old
  /// identity is still dropped immediately.
  Future<void> loadProfile() async {
    final email = _sb.auth.currentUser?.email;
    if (email == null) {
      _profile = null;
      profileNotifier.value = null;
      return;
    }
    // Account SWITCH: the signed-in email actually changed → drop the old
    // identity mid-flight (wrong-user-comment fix, original behavior).
    if (_profile != null &&
        _profile!.email.toLowerCase() != email.toLowerCase()) {
      _profile = null;
      profileNotifier.value = null;
    }
    try {
      // 1) Sync admin status FIRST so the row we read below already has the
      //    correct role + verification badge. Idempotent and cheap (one RPC).
      try {
        await SupabaseService.instance.syncAdminStatusForEmail(email);
      } catch (_) {}

      // 2) limit(1) instead of maybeSingle() — avoids 406 when duplicate rows exist for the same email
      final rows = await _sb
          .from('users')
          .select()
          .eq('email', email.toLowerCase())
          .order('created_at', ascending: false)
          .limit(1);
      final next = rows.isNotEmpty ? UserModel.fromSupabase(rows.first) : null;
      // Only touch the notifier when the identity genuinely differs —
      // listeners (blue-tick card, profile headers) stay rock solid across
      // redundant reloads. A failed lookup keeps the last known identity
      // instead of blanking the UI.
      if (next == null) {
        if (_profile != null) {
          _profile = null;
          profileNotifier.value = null;
        }
      } else if (!identical(next, _profile)) {
        _profile = next;
        profileNotifier.value = next;
      }
    } catch (e) {
      debugPrint('AuthService.loadProfile: $e');
      // Keep the last profile — a transient network failure must not
      // flicker the whole UI.
    }
  }

  /// Called from ProfileInfoScreen right after a new user's profile is created.
  void setProfile(UserModel user) {
    _profile = user;
    profileNotifier.value = user;
  }

  void clearProfile() {
    _profile = null;
    profileNotifier.value = null;
  }

  // ── Email / Password ───────────────────────────────────────────────────────

  Future<void> signIn(String email, String password) async {
    await _sb.auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );
    await loadProfile();
    if (_profile?.status == 'permanently_deleted') {
      await signOut();
      throw Exception('This account has been permanently deleted and cannot be reactivated.');
    }
  }

  /// Creates a Supabase Auth account. The profile row in public.users is
  /// created later by SupabaseService.saveProfileInfo inside ProfileInfoScreen.
  Future<void> signUp(String email, String password) async {
    final normalised = email.trim().toLowerCase();
    // Reject blacklisted emails (accounts permanently deleted by admin).
    final blacklisted = await SupabaseService.instance.isEmailBlacklisted(normalised);
    if (blacklisted) {
      throw Exception('This email address is not permitted to create an account.');
    }
    await _sb.auth.signUp(email: normalised, password: password);
    // currentUid falls back to Supabase UUID until loadProfile() finds a row.
  }


  // ── Google Sign-In ─────────────────────────────────────────────────────────

  Future<void> signInWithGoogle({
    required String idToken,
    String? accessToken,
  }) async {
    await _sb.auth.signInWithIdToken(
      provider: OAuthProvider.google,
      idToken: idToken,
      accessToken: accessToken,
    );

    // Blacklist check: happens after OAuth so we know the email.
    // Banned users are signed out immediately — Google OAuth cannot bypass this.
    final email = _sb.auth.currentUser?.email;
    if (email != null) {
      final banned = await SupabaseService.instance.isEmailBlacklisted(email.trim().toLowerCase());
      if (banned) {
        await _sb.auth.signOut();
        throw Exception('This account has been permanently deleted and cannot be reactivated.');
      }
    }

    await loadProfile();

    // Catch the edge case where auth.users was not deleted but the public.users
    // row was marked permanently_deleted (e.g. deletion happened before the
    // admin_delete_auth_user RPC existed).
    if (_profile?.status == 'permanently_deleted') {
      await signOut();
      throw Exception('This account has been permanently deleted and cannot be reactivated.');
    }
  }

  // ── Apple Sign-In ──────────────────────────────────────────────────────────

  Future<void> signInWithApple({
    required String idToken,
    String? nonce,
  }) async {
    await _sb.auth.signInWithIdToken(
      provider: OAuthProvider.apple,
      idToken: idToken,
      nonce: nonce,
    );

    final email = _sb.auth.currentUser?.email;
    if (email != null) {
      final banned = await SupabaseService.instance.isEmailBlacklisted(email.trim().toLowerCase());
      if (banned) {
        await _sb.auth.signOut();
        throw Exception('This account has been permanently deleted and cannot be reactivated.');
      }
    }

    await loadProfile();

    if (_profile?.status == 'permanently_deleted') {
      await signOut();
      throw Exception('This account has been permanently deleted and cannot be reactivated.');
    }
  }

  // ── Sign-out ───────────────────────────────────────────────────────────────

  Future<void> signOut() async {
    _profile = null;
    profileNotifier.value = null;
    SupabaseService.instance.clearCache();
    await _sb.auth.signOut();
  }

  // ── Password management ────────────────────────────────────────────────────

  Future<void> sendPasswordResetEmail(String email) async {
    await _sb.auth.resetPasswordForEmail(email.trim().toLowerCase());
  }

  Future<void> updatePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final email = currentEmail;
    if (email == null) throw Exception('No email found for current session.');
    // Re-auth to confirm the current password before changing.
    await _sb.auth.signInWithPassword(email: email, password: currentPassword);
    await _sb.auth.updateUser(UserAttributes(password: newPassword));
  }

  /// Re-authenticates with a password — used before destructive actions.
  Future<void> verifyPassword(String password) async {
    final email = currentEmail;
    if (email == null) throw Exception('No email found for current session.');
    await _sb.auth.signInWithPassword(email: email, password: password);
  }
}
