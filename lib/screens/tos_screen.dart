import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';

class TosScreen extends StatelessWidget {
  const TosScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          'Terms of Service',
          style: GoogleFonts.playfairDisplay(
            fontWeight: FontWeight.bold,
            fontSize: 18,
            color: col.text,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Column(
                children: [
                  Text(
                    'शब्दिका',
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: AppConstants.inkColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Terms of Service & Community Guidelines',
                    style: GoogleFonts.dmSans(
                      fontSize: 13,
                      color: AppConstants.mutedColor,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Last updated: June 2026',
                    style: GoogleFonts.dmSans(
                      fontSize: 11,
                      color: AppConstants.mutedColor,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            _buildDivider(),
            _buildSection(
              number: '1',
              title: 'Acceptance of Terms',
              body:
                  'By creating an account or using शब्दिका, you agree to be bound by these Terms of Service and all applicable laws and regulations. If you do not agree to these terms, you may not use the platform.',
            ),
            _buildSection(
              number: '2',
              title: 'Purpose of the Platform',
              body:
                  'शब्दिका is an app dedicated exclusively to literary expression — poetry, ghazals, short stories, creative writing, and audio narratives. It is a space for artists, poets, and writers to share their creative works with a like-minded community.',
            ),
            _buildSection(
              number: '3',
              title: 'Prohibited Content',
              body:
                  'You must NOT post content that:\n\n• Targets, demeans, or incites hatred against any religion, caste, gender, ethnicity, or community\n• Contains explicit sexual content or nudity\n• Promotes violence, self-harm, or illegal activities\n• Spreads misinformation, defamation, or false news\n• Violates any individual\'s privacy or intellectual property rights\n• Is spam, advertisement, or commercial solicitation without permission\n• Is plagiarized or presented as your own work without proper attribution\n\nViolations may result in content removal, account suspension, or permanent ban.',
            ),
            _buildSection(
              number: '4',
              title: 'User Conduct',
              body:
                  'You agree to:\n\n• Treat all members with respect and dignity\n• Not harass, bully, or stalk other users\n• Not impersonate any person or entity\n• Not share or distribute another user\'s personal information\n• Not attempt to hack, disrupt, or manipulate the platform\n• Report content that violates these guidelines using the in-app Report feature',
            ),
            _buildSection(
              number: '5',
              title: 'Content Ownership & License',
              body:
                  'You retain ownership of all original content you post on शब्दिका. By posting, you grant शब्दिका a non-exclusive, royalty-free license to display and distribute your content within the app. You may delete your content at any time.',
            ),
            _buildSection(
              number: '6',
              title: 'Privacy & Data',
              body:
                  'We collect only the information necessary to operate the platform (name, email, profile information, and usage data). We do not sell your personal data to third parties. Your data may be shared with service providers (Supabase, Firebase, Google) solely to operate the platform. You may request deletion of your account and data at any time through the app settings.',
            ),
            _buildSection(
              number: '7',
              title: 'User Safety Features',
              body:
                  'शब्दिका provides the following safety tools:\n\n• Report Post: Flag inappropriate content for admin review\n• Block User: Prevent a user from interacting with you and hide their content\n• Account Deletion: Permanently remove your account and all associated data\n\nWe review all reports within 48 hours and take appropriate action.',
            ),
            _buildSection(
              number: '8',
              title: 'Account Termination',
              body:
                  'We reserve the right to suspend or permanently terminate accounts that violate these Terms of Service, with or without notice. Serious violations (hate speech, harassment, illegal content) will result in immediate permanent bans.',
            ),
            _buildSection(
              number: '9',
              title: 'Disclaimer of Warranties',
              body:
                  'शब्दिका is provided "as is" without warranties of any kind. We do not guarantee uninterrupted service or the accuracy of user-generated content. We are not liable for any damages arising from your use of the platform.',
            ),
            _buildSection(
              number: '10',
              title: 'Changes to Terms',
              body:
                  'We may update these Terms of Service from time to time. Continued use of the app after changes constitutes acceptance of the updated terms. We will notify users of significant changes through the app.',
            ),
            _buildSection(
              number: '11',
              title: 'Contact',
              body:
                  'For questions, concerns, or to report violations, please contact us through the app or email shabkda@gmail.com.',
            ),
            _buildDivider(),
            const SizedBox(height: 16),
            Center(
              child: Text(
                '© 2026 शब्दिका. All rights reserved.',
                style: GoogleFonts.dmSans(
                  fontSize: 11,
                  color: AppConstants.mutedColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection({
    required String number,
    required String title,
    required String body,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: const BoxDecoration(
                  color: AppConstants.inkColor,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(
                    number,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: GoogleFonts.playfairDisplay(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: AppConstants.inkColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 38),
            child: Text(
              body,
              style: GoogleFonts.dmSans(
                fontSize: 13,
                height: 1.6,
                color: const Color(0xFF444444),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDivider() {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: 12),
      color: AppConstants.inkColor.withOpacity(0.1),
    );
  }
}
