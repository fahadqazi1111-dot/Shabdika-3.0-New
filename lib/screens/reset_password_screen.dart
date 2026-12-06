import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';
import '../services/email_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import 'dart:math';

class ResetPasswordScreen extends StatefulWidget {
  final String email;
  final String? manualOtp; // The code sent via Gmail

  const ResetPasswordScreen({
    super.key,
    required this.email,
    this.manualOtp,
  });

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final List<TextEditingController> _controllers = List.generate(6, (index) => TextEditingController());
  final List<FocusNode> _focusNodes = List.generate(6, (index) => FocusNode());
  final TextEditingController _newPasswordController = TextEditingController();
  
  bool _isLoading = false;
  bool _isVerified = false;
  String? _errorMessage;
  String? _currentManualOtp;
  
  @override
  void dispose() {
    for (var controller in _controllers) {
      controller.dispose();
    }
    for (var node in _focusNodes) {
      node.dispose();
    }
    _newPasswordController.dispose();
    super.dispose();
  }

  Future<void> _verifyCode() async {
    final code = _controllers.map((c) => c.text).join();
    if (code.length != 6) {
      setState(() => _errorMessage = "Please enter the 6-digit code.");
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // 1) Verify the code manually against the one we sent via Gmail
      if (code != widget.manualOtp) {
        throw Exception("Incorrect verification code.");
      }

      setState(() {
        _isVerified = true;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString().replaceAll("Exception: ", "");
      });
    }
  }

  Future<void> _updatePassword() async {
    final newPassword = _newPasswordController.text.trim();
    if (newPassword.length < 6) {
      setState(() => _errorMessage = "Password must be at least 6 characters.");
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // Try the RPC first (works when the code was stored in password_reset_codes).
      bool updated = false;
      try {
        final response = await Supabase.instance.client.rpc(
          'verify_and_reset_password',
          params: {
            'target_email': widget.email,
            'target_code': widget.manualOtp,
            'new_password': newPassword,
          },
        );
        updated = response == true;
      } catch (rpcError) {
        debugPrint('verify_and_reset_password RPC: $rpcError');
      }

      // Fallback: RPC failed or returned false (e.g. code not in DB due to RLS).
      // The OTP was already verified locally on the previous screen, so we know
      // the user is the legitimate owner of this email. Use Supabase's built-in
      // recovery flow: sign in with OTP (sends a one-time login email), then
      // update the password in the resulting session.
      if (!updated) {
        // Re-send Supabase recovery email so the user can click the link and
        // get a session, then come back to update their password.
        await Supabase.instance.client.auth.resetPasswordForEmail(widget.email);
        if (!mounted) return;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => AlertDialog(
            title: const Text("One more step"),
            content: const Text(
              "We've sent a secure password-reset link to your email.\n\n"
              "Please open that email, tap the link, then come back and log in "
              "with your new password.",
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  Navigator.pushNamedAndRemoveUntil(context, '/auth', (_) => false);
                },
                child: const Text("OK"),
              ),
            ],
          ),
        );
        setState(() => _isLoading = false);
        return;
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Password updated successfully! Please login.")),
      );
      Navigator.pushNamedAndRemoveUntil(context, '/auth', (route) => false);
    } catch (e) {
      setState(() {
        _isLoading = false;
        _errorMessage = "Password update failed: ${e.toString()}";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(
              _isVerified ? "Set New Password" : "Verify Reset Code",
              style: GoogleFonts.playfairDisplay(fontSize: 28, fontWeight: FontWeight.bold, color: col.text),
            ),
            const SizedBox(height: 12),
            Text(
              _isVerified
                ? "Enter your new soulful password below."
                : "Enter the 6-digit code sent to ${widget.email} via Shabdika Secure Mail.",
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(color: col.muted),
            ),
            const SizedBox(height: 48),
            
            if (!_isVerified) ...[
              _buildOtpInput(),
              const SizedBox(height: 32),
              if (_errorMessage != null)
                Text(_errorMessage!, style: const TextStyle(color: Colors.red)),
              const SizedBox(height: 32),
              _buildButton("VERIFY CODE", _verifyCode),
            ] else ...[
              TextField(
                controller: _newPasswordController,
                obscureText: true,
                style: TextStyle(color: col.text),
                decoration: InputDecoration(
                  hintText: "New Password",
                  hintStyle: TextStyle(color: col.muted),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: col.border)),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: col.border)),
                  filled: true,
                  fillColor: col.surface,
                ),
              ),
              const SizedBox(height: 32),
              if (_errorMessage != null)
                Text(_errorMessage!, style: const TextStyle(color: Colors.red)),
              const SizedBox(height: 32),
              _buildButton("UPDATE PASSWORD", _updatePassword),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildOtpInput() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: List.generate(6, (index) {
        return SizedBox(
          width: 45,
          child: TextField(
            controller: _controllers[index],
            focusNode: _focusNodes[index],
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            maxLength: 1,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
            decoration: InputDecoration(
              counterText: "",
              fillColor: AppColors.of(context).surface,
              filled: true,
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: AppColors.of(context).border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AppConstants.goldColor, width: 2),
              ),
            ),
            onChanged: (value) {
              if (value.isNotEmpty && index < 5) {
                _focusNodes[index + 1].requestFocus();
              } else if (value.isEmpty && index > 0) {
                _focusNodes[index - 1].requestFocus();
              }
            },
          ),
        );
      }),
    );
  }

  Widget _buildButton(String label, VoidCallback onPressed) {
    return SizedBox(
      width: double.infinity,
      height: 55,
      child: ElevatedButton(
        onPressed: _isLoading ? null : onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppConstants.inkColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        child: _isLoading 
          ? const CircularProgressIndicator(color: Colors.white)
          : Text(label, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
      ),
    );
  }
}
