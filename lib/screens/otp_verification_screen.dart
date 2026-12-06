// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import 'profile_setup/profile_info_screen.dart';
import '../services/email_service.dart';
import 'dart:math';


class OtpVerificationScreen extends StatefulWidget {
  final String email;
  final String? password;
  final String? manualOtp; // The code generated and sent via Gmail

  const OtpVerificationScreen({
    super.key,
    required this.email,
    this.password,
    this.manualOtp,
  });

  @override
  State<OtpVerificationScreen> createState() => _OtpVerificationScreenState();
}

class _OtpVerificationScreenState extends State<OtpVerificationScreen> {
  final List<TextEditingController> _controllers = List.generate(6, (index) => TextEditingController());
  final List<FocusNode> _focusNodes = List.generate(6, (index) => FocusNode());

  bool _isLoading = false;
  String? _errorMessage;
  String? _currentManualOtp; // To track OTP if resent during this session

  Timer? _timer;
  int _remainingSeconds = 600; // 10 minutes
  bool _canResend = false;

  @override
  void initState() {
    super.initState();
    _startTimer();
  }

  @override
  void dispose() {
    for (var controller in _controllers) {
      controller.dispose();
    }
    for (var node in _focusNodes) {
      node.dispose();
    }
    _timer?.cancel();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() {
        if (_remainingSeconds > 0) {
          _remainingSeconds--;
        } else {
          _canResend = true;
          timer.cancel();
        }
      });
    });
  }

  String _formatTime(int seconds) {
    int minutes = seconds ~/ 60;
    int secs = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  Future<void> _verifyOTP() async {
    final otp = _controllers.map((c) => c.text).join();

    if (otp.length != 6) {
      setState(() {
        _errorMessage = "Please enter 6-digit code";
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // 1) Verify the Manual OTP first (the one sent via your Gmail)
      final bool isCorrect = otp == widget.manualOtp || (_currentManualOtp != null && otp == _currentManualOtp);
      
      if (widget.manualOtp != null && !isCorrect) {
        setState(() {
          _isLoading = false;
          _errorMessage = "Incorrect verification code. Please try again.";
        });
        return;
      }

      // 2) If code is correct, create the user in Supabase
      // NOTE: Make sure "Confirm Email" is turned OFF in Supabase Dashboard -> Authentication -> Providers -> Email
      await AuthService.instance.signUp(widget.email, widget.password!);
      
      // Immediately sign in to establish the session
      await AuthService.instance.signIn(widget.email, widget.password!);

      // 2) The user is now confirmed and logged in automatically.
      // Since we used signUp initially, the password is already set.

      await AuthService.instance.loadProfile();

      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const ProfileInfoScreen()),
        (route) => false,
      );
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = "Invalid or expired code. ${e.message}";
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = "Verification failed: ${e.toString()}";
      });
    }
  }

  Future<void> _resendOTP() async {
    if (!_canResend) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // Generate a new 6-digit OTP for manual resend
      final String newOtp = (Random().nextInt(900000) + 100000).toString();
      final sent = await EmailService.instance.sendOtpCode(widget.email, newOtp);
      
      if (!sent) throw Exception("Failed to send code via Gmail");

      if (!mounted) return;
      setState(() {
        _currentManualOtp = newOtp; // Store the new OTP to verify against
        _isLoading = false;
        _remainingSeconds = 600;
        _canResend = false;
      });
      _startTimer();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = "Couldn't resend code: ${e.toString()}";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: SingleChildScrollView(
        child: Column(
          children: [
            // Top Section
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(24, 64, 24, 28),
              decoration: const BoxDecoration(
                color: AppConstants.inkColor,
                borderRadius: BorderRadius.only(
                  bottomLeft: Radius.circular(32),
                  bottomRight: Radius.circular(32),
                ),
              ),
              child: Column(
                children: [
                  const Text("📧", style: TextStyle(fontSize: 44)),
                  const SizedBox(height: 10),
                  Text(
                    "Verify your email",
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 6),
                  RichText(
                    textAlign: TextAlign.center,
                    text: TextSpan(
                      style: GoogleFonts.dmSans(fontSize: 13, color: Colors.white.withOpacity(0.55)),
                      children: [
                        const TextSpan(text: "OTP sent to "),
                        TextSpan(
                          text: widget.email,
                          style: const TextStyle(color: AppConstants.gold2Color, fontWeight: FontWeight.w500),
                        ),
                        const TextSpan(text: "\nCheck your spam folder if not found"),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Text(
                    "Enter the 6-digit code",
                    style: GoogleFonts.dmSans(
                      fontSize: 13,
                      color: AppConstants.mutedColor,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: List.generate(6, (index) {
                      return SizedBox(
                        width: 50,
                        height: 58,
                        child: TextField(
                          controller: _controllers[index],
                          focusNode: _focusNodes[index],
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          maxLength: 1,
                          style: GoogleFonts.dmSans(
                            fontSize: 22,
                            fontWeight: FontWeight.w500,
                            color: col.text,
                          ),
                          decoration: InputDecoration(
                            counterText: "",
                            fillColor: col.surface,
                            filled: true,
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(color: AppConstants.borderColor, width: 2),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(color: AppConstants.goldColor, width: 2),
                            ),
                            contentPadding: EdgeInsets.zero,
                          ),
                          onChanged: (value) {
                            if (value.isNotEmpty && index < 5) {
                              _focusNodes[index + 1].requestFocus();
                            } else if (value.isEmpty && index > 0) {
                              _focusNodes[index - 1].requestFocus();
                            }
                            
                            if (index == 5 && value.isNotEmpty) {
                              _verifyOTP();
                            }
                          },
                        ),
                      );
                    }),
                  ),
                  
                  const SizedBox(height: 16),
                  
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        "Code expires in ",
                        style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.mutedColor),
                      ),
                      Text(
                        _formatTime(_remainingSeconds),
                        style: GoogleFonts.dmSans(
                          fontSize: 13,
                          color: AppConstants.roseColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  
                  const SizedBox(height: 16),
                  
                  GestureDetector(
                    onTap: _canResend ? _resendOTP : null,
                    child: Text(
                      "Resend Code",
                      style: GoogleFonts.dmSans(
                        fontSize: 13,
                        color: _canResend ? AppConstants.tealColor : AppConstants.mutedColor,
                        fontWeight: _canResend ? FontWeight.w500 : FontWeight.normal,
                      ),
                    ),
                  ),
                  
                  const SizedBox(height: 24),
                  
                  if (_errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(color: AppConstants.roseColor, fontSize: 13),
                      ),
                    ),
                    
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _verifyOTP,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppConstants.inkColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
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
                              "Verify Email →",
                              style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w500),
                            ),
                    ),
                  ),
                  
                  const SizedBox(height: 24),
                  
                  // Info Card
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: col.card,
                      border: Border.all(color: col.border),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.mark_email_read_outlined, size: 16, color: AppConstants.mutedColor),
                            const SizedBox(width: 8),
                            Text(
                              "Check your inbox",
                              style: GoogleFonts.dmSans(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppConstants.inkColor.withOpacity(0.7),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          "We've sent a secure 6-digit code to your email. OTP is valid for 10 minutes.",
                          style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor, height: 1.6),
                        ),
                      ],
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
}