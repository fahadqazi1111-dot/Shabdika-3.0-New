// lib/screens/auth/banned_screen.dart
//
// Full-screen gate for admin-blocked accounts. Shown at login and on app
// start INSTEAD of letting the user in — a blocked account must not be able
// to use the app at all. Includes the contact link the user can tap if they
// believe the ban is a mistake.

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/auth_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

class BannedScreen extends StatefulWidget {
  const BannedScreen({super.key});

  @override
  State<BannedScreen> createState() => _BannedScreenState();
}

class _BannedScreenState extends State<BannedScreen> {
  String? _reason;

  @override
  void initState() {
    super.initState();
    _reason = AuthService.instance.currentProfile?.blockReason;
    // Clear the session right away — a banned account must not keep a live
    // Supabase session on the device.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        AuthService.instance.signOut();
      } catch (_) {}
    });
  }

  Future<void> _contactUs() async {
    final Uri email = Uri(
      scheme: 'mailto',
      path: 'shabdika.app@gmail.com',
      query: 'subject=${Uri.encodeComponent('Ban appeal — account review')}',
    );
    try {
      await launchUrl(email, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Email us at shabdika.app@gmail.com'),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return PopScope(
      canPop: false, // no back into the app — the account is banned
      child: Scaffold(
        backgroundColor: col.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: Colors.red.withOpacity(0.10),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.red.withOpacity(0.35), width: 2),
                  ),
                  child: const Icon(Icons.gavel_rounded, color: Colors.red, size: 46),
                ),
                const SizedBox(height: 26),
                Text(
                  'Your account is banned',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 26, fontWeight: FontWeight.bold, color: col.text),
                ),
                const SizedBox(height: 12),
                Text(
                  'Your account has been banned by the moderation team for '
                  'violating our community guidelines. You can no longer sign in '
                  'or use the app with this account.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(
                      fontSize: 14, height: 1.5, color: col.muted),
                ),
                if (_reason != null && _reason!.trim().isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: col.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: col.border),
                    ),
                    child: Text(
                      'Reason: $_reason',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5, color: col.text.withOpacity(0.8)),
                    ),
                  ),
                ],
                const SizedBox(height: 22),
                Text(
                  'If you feel this is by mistake, contact us:',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(
                      fontSize: 13.5, fontWeight: FontWeight.w700, color: col.text),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _contactUs,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppConstants.goldColor,
                    side: BorderSide(color: AppConstants.goldColor.withOpacity(0.55)),
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.mail_outline_rounded, size: 18),
                  label: Text('shabdika.app@gmail.com',
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5, fontWeight: FontWeight.w800)),
                ),
                const SizedBox(height: 28),
                TextButton(
                  onPressed: () {
                    if (mounted) {
                      Navigator.pushNamedAndRemoveUntil(context, '/auth', (r) => false);
                    }
                  },
                  child: Text('Back to sign in',
                      style: GoogleFonts.dmSans(
                          fontSize: 13, fontWeight: FontWeight.w700, color: col.muted)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
