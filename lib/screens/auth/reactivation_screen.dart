import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';

class ReactivationScreen extends StatefulWidget {
  const ReactivationScreen({super.key});

  @override
  State<ReactivationScreen> createState() => _ReactivationScreenState();
}

class _ReactivationScreenState extends State<ReactivationScreen> {
  bool _isLoading = false;

  Future<void> _handleReactivate() async {
    setState(() => _isLoading = true);
    try {
      final uid = AuthService.instance.currentUid;
      if (uid == null) {
        setState(() => _isLoading = false);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Session expired. Please sign in again."), backgroundColor: Colors.red),
        );
        Navigator.pushReplacementNamed(context, '/auth');
        return;
      }
      
      await SupabaseService.instance.reactivateAccount();
      
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('isLoggedIn', true);
      
      if (!mounted) return;
      Navigator.pushReplacementNamed(context, '/main');
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Failed to reactivate: ${e.toString()}"), backgroundColor: Colors.red),
      );
    }
  }


  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.history_edu_rounded, size: 64, color: Colors.orange.shade800),
              ),
              const SizedBox(height: 32),
              Text(
                "Welcome Back to शाब्दिका",
                textAlign: TextAlign.center,
                style: GoogleFonts.playfairDisplay(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  color: col.text,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                "Your account is currently deactivated. Would you like to pick up your ink and continue your soulful journey?",
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(
                  fontSize: 16,
                  color: col.muted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 48),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  onPressed: _isLoading ? null : _handleReactivate,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 0,
                  ),
                  child: _isLoading 
                    ? const CircularProgressIndicator(color: Colors.white)
                    : Text(
                        "REACTIVATE ACCOUNT",
                        style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, letterSpacing: 1.2),
                      ),
                ),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => Navigator.pushReplacementNamed(context, '/auth'),
                child: Text(
                  "Logout & Stay Deactivated",
                  style: GoogleFonts.dmSans(color: col.muted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
