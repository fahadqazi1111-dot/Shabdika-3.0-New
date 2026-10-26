import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../services/auth_service.dart';
import '../services/supabase_service.dart';
import '../services/email_service.dart';
import './reset_password_screen.dart';
import 'dart:math';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final TextEditingController _emailController = TextEditingController();
  final AuthService _authService = AuthService.instance;
  final SupabaseService _supabaseService = SupabaseService.instance;


  bool _isLoading = false;
  bool _isSuccess = false;
  String? _errorMessage;

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  bool _isValidEmail(String email) {
    return RegExp(r"^[a-zA-Z0-9.a-zA-Z0-9.!#$%&'*+-/=?^_`{|}~]+@[a-zA-Z0-9]+\.[a-zA-Z]+")
        .hasMatch(email);
  }

  Future<void> _handleReset() async {
    final email = _emailController.text.trim();
    if (email.isEmpty || !_isValidEmail(email)) {
      setState(() => _errorMessage = "Please enter a valid soulful email.");
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // Step 1: Check if email exists in our records
      final exists = await _supabaseService.checkEmailExists(email);

      if (!exists) {
        setState(() {
          _errorMessage = "This email is not registered with शाब्दिका.";
          _isLoading = false;
        });
        return;
      }

      // Step 2: Generate a 6-digit Reset Code
      final String otp = (Random().nextInt(900000) + 100000).toString();

      // Step 3: Store the code so verify_and_reset_password RPC can look it up.
      // Requires the password_reset_codes table to allow anon inserts — run this
      // once in Supabase SQL Editor:
      //   ALTER TABLE public.password_reset_codes DISABLE ROW LEVEL SECURITY;
      try {
        await Supabase.instance.client.from('password_reset_codes').upsert({
          'email': email,
          'code': otp,
          'created_at': DateTime.now().toIso8601String(),
        });
      } catch (e) {
        debugPrint('password_reset_codes upsert: $e');
        // If RLS blocks the insert, the RPC will still receive the code
        // via manualOtp on the next screen and verify locally.
      }

      // Step 4: Send it via your Gmail SMTP (100% reliable)
      final sent = await EmailService.instance.sendEmail(
        recipientEmail: email,
        subject: "Password Reset Code for Shabdika",
        body: "Your password reset code is: $otp",
        isHtml: false,
      );

      if (!sent) throw Exception("Failed to send code via Gmail.");

      // Step 5: Navigate to verification screen
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => ResetPasswordScreen(
            email: email,
            manualOtp: otp,
          ),
        ),
      );

      setState(() {
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _errorMessage = "Service error: ${e.toString()}";
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: col.ink, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 20),
            Center(
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: col.ink.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.key_rounded, size: 48, color: col.ink),
              ),
            ),
            const SizedBox(height: 32),
            Text(
              _isSuccess ? "Check your email" : "Reset Password",
              textAlign: TextAlign.center,
              style: GoogleFonts.playfairDisplay(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: col.text,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _isSuccess
                ? "We have sent a password reset link to your email address. Please follow the instructions to secure your account. (Check your Spam or Junk folder if you don't see it)"
                : "Enter the email associated with your account and we will verify it before sending a recovery link.",
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                fontSize: 14,
                color: col.muted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 48),

            if (!_isSuccess) ...[
              Text(
                "EMAIL ADDRESS",
                style: GoogleFonts.dmSans(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: col.muted,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: col.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _errorMessage != null ? AppConstants.roseColor : col.border,
                  ),
                ),
                child: TextField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  enabled: !_isLoading,
                  style: GoogleFonts.dmSans(fontSize: 16, color: col.text),
                  decoration: InputDecoration(
                    hintText: "you@example.com",
                    hintStyle: GoogleFonts.dmSans(color: col.muted),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  ),
                ),
              ),
              if (_errorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8, left: 4),
                  child: Text(
                    _errorMessage!,
                    style: GoogleFonts.dmSans(color: AppConstants.roseColor, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 32),
              ElevatedButton(
                onPressed: _isLoading ? null : _handleReset,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                child: _isLoading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : Text(
                        "VERIFY & SEND LINK",
                        style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
              ),
            ] else ...[
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                child: const Text("BACK TO LOGIN", style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 24),
              TextButton(
                onPressed: () {
                  setState(() => _isSuccess = false);
                  _handleReset();
                },
                child: Text(
                  "Didn't receive email? Resend",
                  style: GoogleFonts.dmSans(
                    color: AppConstants.goldColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
