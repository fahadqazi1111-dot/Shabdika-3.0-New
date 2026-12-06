import 'dart:ui';

class AppConstants {
  static const String appName = "शब्दिका";
  static const String appNameEnglish = "Shabdika";
  static const String tagline = "जहां शब्द बनते हैं एहसास";
  
  // Design System Colors
  static const Color inkColor = Color(0xFF6A0DAD); // Deep Purple
  static const Color ink2Color = Color(0xFF4A0072);
  static const Color goldColor = Color(0xFFD4AF37); // Golden
  static const Color gold2Color = Color(0xFFE6C65A);
  static const Color roseColor = Color(0xFFF48FB1); // Soft Pink
  static const Color tealColor = Color(0xFFF48FB1);
  static const Color bgColor = Color(0xFFFFF8F0); // Off White
  static const Color offBgColor = Color(0xFFEDEAE3);
  static const Color cardColor = Color(0xFFFFFFFF);
  static const Color mutedColor = Color(0xFF6B7280);
  static const Color borderColor = Color(0xFFE5E0D8);
  
  // Content Categories
  static const List<String> categories = ['Poetry & Ghazal', 'Story', 'Audio'];

  
  // Legacy mapping (to avoid breaking existing code immediately)
  static const Color primaryColor = goldColor;
  static const Color secondaryColor = gold2Color;
  static const Color darkBgColor = inkColor;
  static const Color lightBgColor = bgColor;
  
  // SMTP Configuration (for Gmail App Password)
  static const String smtpEmail = "shabkda@gmail.com";
  static const String smtpAppPassword = "zhouynvpkkiqnuyz"; // 16-character code

  // SharedPreferences Keys
  static const String onboardingKey = "onboarding_complete";
  static const String userTokenKey = "user_token";
  static const String userIdKey = "user_id";
}