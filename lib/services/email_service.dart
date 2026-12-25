import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:intl/intl.dart';
import 'package:flutter/foundation.dart';
import '../utils/constants.dart';

class EmailService {
  static final EmailService instance = EmailService._();
  EmailService._();

  // Credentials pulled from AppConstants for easy configuration
  static const String _senderEmail = AppConstants.smtpEmail; 
  static const String _appPassword = AppConstants.smtpAppPassword; 

  /// Sends a professional email using Gmail SMTP and an App Password.
  Future<bool> sendEmail({
    required String recipientEmail,
    required String subject,
    required String body,
    bool isHtml = true,
  }) async {
    // Create the SMTP server using Google's settings
    final smtpServer = gmail(_senderEmail, _appPassword);

    // Create the message
    final message = Message()
      ..from = const Address(_senderEmail, 'Shabdika')
      ..recipients.add(recipientEmail)
      ..subject = subject;

    if (isHtml) {
      message.html = body;
    } else {
      message.text = body;
    }

    try {
      final sendReport = await send(message, smtpServer);
      debugPrint('Message sent: $sendReport');
      return true;
    } on MailerException catch (e) {
      debugPrint('Message not sent. \n${e.toString()}');
      for (var p in e.problems) {
        debugPrint('Problem: ${p.code}: ${p.msg}');
      }
      return false;
    } catch (e) {
      debugPrint('Unexpected error while sending email: $e');
      return false;
    }
  }

  /// Sends a branded welcome email to a newly-registered member.
  Future<bool> sendWelcomeEmail(String email, String name) async {
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr>
      <td align="center">
        <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(106,13,173,0.08);">
          <!-- Header -->
          <tr>
            <td style="background:linear-gradient(135deg,#6A0DAD 0%,#9B30D0 100%);padding:40px 32px;text-align:center;">
              <h1 style="margin:0;font-size:40px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
              <p style="margin:8px 0 0;color:#E8D5F5;font-size:14px;letter-spacing:1px;">जहां शब्द बनते हैं एहसास</p>
            </td>
          </tr>
          <!-- Body -->
          <tr>
            <td style="padding:40px 40px 32px;">
              <h2 style="margin:0 0 16px;color:#1A0533;font-size:24px;font-weight:700;">Welcome, $name! 🎉</h2>
              <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
                Your creative journey on <strong style="color:#6A0DAD;">शब्दिका</strong> begins today.
                This is a space built for poets, storytellers, and writers who believe that words carry souls.
              </p>
              <p style="margin:0 0 24px;color:#4B5563;font-size:16px;line-height:1.7;">
                Here's what you can do right now:
              </p>
              <!-- Feature list -->
              <table width="100%" cellpadding="0" cellspacing="0">
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-size:20px;">✍️</span>
                    <span style="margin-left:12px;color:#1A0533;font-size:15px;font-weight:600;">Write &amp; publish your poetry, ghazals, and stories</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-size:20px;">🎙️</span>
                    <span style="margin-left:12px;color:#1A0533;font-size:15px;font-weight:600;">Join live audio mushaira rooms</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-size:20px;">🤝</span>
                    <span style="margin-left:12px;color:#1A0533;font-size:15px;font-weight:600;">Follow writers and build your community</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;">
                    <span style="color:#6A0DAD;font-size:20px;">🏆</span>
                    <span style="margin-left:12px;color:#1A0533;font-size:15px;font-weight:600;">Participate in writing challenges</span>
                  </td>
                </tr>
              </table>
              <!-- CTA -->
              <div style="text-align:center;margin-top:36px;">
                <p style="margin:0 0 8px;color:#9CA3AF;font-size:13px;">Open the app to start writing</p>
                <div style="display:inline-block;background:linear-gradient(135deg,#6A0DAD,#9B30D0);padding:14px 36px;border-radius:50px;">
                  <span style="color:#FFFFFF;font-size:16px;font-weight:700;letter-spacing:0.5px;">Start Writing</span>
                </div>
              </div>
            </td>
          </tr>
          <!-- Footer -->
          <tr>
            <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
              <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
                &copy; 2026 शब्दिका. All rights reserved.<br/>
                You received this email because you signed up for a शब्दिका account.
              </p>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
''';

    return await sendEmail(
      recipientEmail: email,
      subject: 'Welcome to शब्दिका, $name! ✨',
      body: htmlContent,
    );
  }

  /// Sends a 6-digit OTP code to the user for manual verification.
  /// Use this if Supabase Auth's built-in email service is not desired.
  Future<bool> sendOtpCode(String email, String code) async {
    final htmlContent = '''
      <div style="font-family: 'DM Sans', sans-serif; max-width: 600px; margin: 0 auto; padding: 20px; border: 1px solid #e5e0d8; border-radius: 16px;">
        <div style="text-align: center; margin-bottom: 30px;">
          <h1 style="color: #6A0DAD; margin-bottom: 10px;">शब्दिका</h1>
          <p style="color: #6B7280; font-size: 14px;">जहां शब्द बनते हैं एहसास</p>
        </div>
        <div style="background-color: #FFF8F0; padding: 30px; border-radius: 12px; text-align: center;">
          <h2 style="color: #6A0DAD; margin-bottom: 20px;">Verify your email</h2>
          <p style="color: #4B5563; font-size: 16px; margin-bottom: 30px;">Use the following 6-digit code to complete your registration.</p>
          <div style="background-color: #FFFFFF; border: 2px solid #D4AF37; padding: 15px; border-radius: 8px; display: inline-block;">
            <span style="font-size: 32px; font-weight: bold; letter-spacing: 5px; color: #6A0DAD;">$code</span>
          </div>
          <p style="color: #9CA3AF; font-size: 12px; margin-top: 30px;">This code will expire in 10 minutes.</p>
        </div>
        <div style="text-align: center; margin-top: 40px; color: #9CA3AF; font-size: 12px;">
          <p>&copy; 2026 शब्दika. All rights reserved.</p>
        </div>
      </div>
    ''';

    return await sendEmail(
      recipientEmail: email,
      subject: 'Your शब्दिका Verification Code: $code',
      body: htmlContent,
    );
  }

  /// Sends the branded co-host invitation email for a Shabdika Podcast.
  /// Called once per freshly-created invitation (LiveService.inviteHost).
  Future<bool> sendCoHostInviteEmail({
    required String recipientEmail,
    required String inviteeName,
    required String inviterName,
    required String sessionTitle,
  }) async {
    final safeInvitee = inviteeName.isEmpty ? 'Writer' : inviteeName;
    final safeTitle = sessionTitle.isEmpty ? 'a live podcast' : sessionTitle;
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr>
      <td align="center">
        <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(106,13,173,0.08);">
          <!-- Header -->
          <tr>
            <td style="background:linear-gradient(135deg,#4A145C 0%,#6A0DAD 100%);padding:36px 32px;text-align:center;">
              <h1 style="margin:0;font-size:38px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
              <p style="margin:8px 0 0;color:#E8D5F5;font-size:13px;letter-spacing:1px;">Shabdika Podcast</p>
            </td>
          </tr>
          <!-- Body -->
          <tr>
            <td style="padding:40px 40px 32px;">
              <h2 style="margin:0 0 16px;color:#1A0533;font-size:23px;font-weight:700;">
                $inviterName invited you to co-host a podcast! 🎙️
              </h2>
              <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
                Hi $safeInvitee — <strong style="color:#6A0DAD;">$inviterName</strong> has invited you to join
                <strong>"$safeTitle"</strong> on Shabdika Podcast as a <strong>co-host</strong>.
                You will be on camera together, live, with your own microphone and controls.
              </p>
              <!-- Steps -->
              <table width="100%" cellpadding="0" cellspacing="0">
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-weight:700;">1.</span>
                    <span style="margin-left:10px;color:#1A0533;font-size:15px;">Open the Shabdika app on your phone</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-weight:700;">2.</span>
                    <span style="margin-left:10px;color:#1A0533;font-size:15px;">Go to <strong>Join Live → Podcast</strong> (or tap the podcast icon at the top)</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;">
                    <span style="color:#6A0DAD;font-weight:700;">3.</span>
                    <span style="margin-left:10px;color:#1A0533;font-size:15px;">Accept the invitation waiting for you — the host is live now</span>
                  </td>
                </tr>
              </table>
              <p style="margin:24px 0 0;color:#9CA3AF;font-size:13px;line-height:1.6;">
                The invitation expires if the podcast ends before you respond.
                You can also find it in your in-app notifications.
              </p>
            </td>
          </tr>
          <!-- Footer -->
          <tr>
            <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
              <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
                &copy; 2026 शब्दिका. All rights reserved.<br/>
                You received this email because $inviterName invited you to co-host their Shabdika Podcast.
              </p>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
''';

    return await sendEmail(
      recipientEmail: recipientEmail,
      subject: '$inviterName invited you to co-host a Shabdika Podcast 🎙️',
      body: htmlContent,
    );
  }

  /// Sends the branded collaboration invitation email for a post, byte,
  /// voice recording or story. Called once per freshly-created collaboration
  /// invite (SupabaseService._inviteCollaborators / story creation flow).
  Future<bool> sendCollabInviteEmail({
    required String recipientEmail,
    required String inviteeName,
    required String inviterName,
    required String postTitle,
  }) async {
    final safeInvitee = inviteeName.isEmpty ? 'Writer' : inviteeName;
    final safeTitle = postTitle.isEmpty ? 'their new content' : postTitle;
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr>
      <td align="center">
        <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(106,13,173,0.08);">
          <!-- Header -->
          <tr>
            <td style="background:linear-gradient(135deg,#4A145C 0%,#6A0DAD 100%);padding:36px 32px;text-align:center;">
              <h1 style="margin:0;font-size:38px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
              <p style="margin:8px 0 0;color:#E8D5F5;font-size:13px;letter-spacing:1px;">Collaboration Invitation</p>
            </td>
          </tr>
          <!-- Body -->
          <tr>
            <td style="padding:40px 40px 32px;">
              <h2 style="margin:0 0 16px;color:#1A0533;font-size:23px;font-weight:700;">
                $inviterName invited you to collaborate! 🤝
              </h2>
              <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
                Hi $safeInvitee — <strong style="color:#6A0DAD;">$inviterName</strong> wants to create
                <strong>"$safeTitle"</strong> together with you on Shabdika.
                If you accept, the content will carry both of your profile pictures,
                and it will appear on your profile as one of your collaborations.
              </p>
              <!-- Steps -->
              <table width="100%" cellpadding="0" cellspacing="0">
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-weight:700;">1.</span>
                    <span style="margin-left:10px;color:#1A0533;font-size:15px;">Open the Shabdika app on your phone</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;border-bottom:1px solid #F3EEF9;">
                    <span style="color:#6A0DAD;font-weight:700;">2.</span>
                    <span style="margin-left:10px;color:#1A0533;font-size:15px;">Open your <strong>Notifications</strong> (the bell at the top)</span>
                  </td>
                </tr>
                <tr>
                  <td style="padding:12px 0;">
                    <span style="color:#6A0DAD;font-weight:700;">3.</span>
                    <span style="margin-left:10px;color:#1A0533;font-size:15px;">Tap <strong>Accept</strong> or <strong>Decline</strong> on the collaboration invitation</span>
                  </td>
                </tr>
              </table>
              <p style="margin:24px 0 0;color:#9CA3AF;font-size:13px;line-height:1.6;">
                You can respond any time from the invitation in your notifications.
              </p>
            </td>
          </tr>
          <!-- Footer -->
          <tr>
            <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
              <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
                &copy; 2026 शब्दिका. All rights reserved.<br/>
                You received this email because $inviterName invited you to collaborate on Shabdika.
              </p>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
''';

    return await sendEmail(
      recipientEmail: recipientEmail,
      subject: '$inviterName invited you to collaborate on Shabdika 🤝',
      body: htmlContent,
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // BLUE TICK EMAILS (rev 22)
  // The Gmail SMTP sender works out of the box; the same notifications are
  // additionally queued server-side (email_outbox) by the daily sweep for
  // the email-outbox-drain pipeline.
  // ═══════════════════════════════════════════════════════════════════════

  static final DateFormat _dayFormat = DateFormat('d MMM y');

  /// Application confirmation — fired right after blue_tick_apply_wallet.
  Future<bool> sendBlueTickAppliedEmail({
    required String recipientEmail,
    required String applicantName,
    required int tierMonths,
    required int tierCoins,
  }) async {
    final safeName = applicantName.isEmpty ? 'Writer' : applicantName;
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr><td align="center">
      <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(29,155,240,0.10);">
        <tr>
          <td style="background:linear-gradient(135deg,#0B4D8F 0%,#1D9BF0 100%);padding:36px 32px;text-align:center;">
            <h1 style="margin:0;font-size:38px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
            <p style="margin:8px 0 0;color:#CFE9FF;font-size:13px;letter-spacing:1px;">Blue Tick Verification</p>
          </td>
        </tr>
        <tr>
          <td style="padding:40px 40px 32px;">
            <h2 style="margin:0 0 16px;color:#1A0533;font-size:23px;font-weight:700;">
              Application received, $safeName!
            </h2>
            <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
              Your <strong style="color:#1D9BF0;">Blue Tick verification application</strong> was submitted
              successfully — you chose the <strong>$tierMonths month${tierMonths == 1 ? '' : 's'}</strong> plan
              ($tierCoins coins).
            </p>
            <p style="margin:0 0 24px;color:#4B5563;font-size:16px;line-height:1.7;">
              Our team reviews every request by hand. Once your verification is approved,
              the blue tick goes live on your profile and every post — and you will
              receive another email the moment it happens.
            </p>
            <div style="text-align:center;margin-top:28px;">
              <div style="display:inline-block;background:linear-gradient(135deg,#0B4D8F,#1D9BF0);padding:14px 36px;border-radius:50px;">
                <span style="color:#FFFFFF;font-size:15px;font-weight:700;">Track it in Profile → Settings → Blue Tick</span>
              </div>
            </div>
          </td>
        </tr>
        <tr>
          <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
            <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
              &copy; 2026 शब्दिका. All rights reserved.<br/>
              You received this email because a Blue Tick application was submitted for this account.
            </p>
          </td>
        </tr>
      </table>
    </td></tr>
  </table>
</body>
</html>
''';
    return await sendEmail(
      recipientEmail: recipientEmail,
      subject: 'Blue Tick application received — Shabdika',
      body: htmlContent,
    );
  }

  /// Approval email — fired from the admin's device after blue_tick_decide.
  Future<bool> sendBlueTickApprovedEmail({
    required String recipientEmail,
    required String applicantName,
    required int months,
  }) async {
    final safeName = applicantName.isEmpty ? 'Writer' : applicantName;
    final until = DateTime.now().add(Duration(days: months * 30));
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr><td align="center">
      <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(29,155,240,0.10);">
        <tr>
          <td style="background:linear-gradient(135deg,#0B4D8F 0%,#1D9BF0 100%);padding:36px 32px;text-align:center;">
            <h1 style="margin:0;font-size:38px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
            <p style="margin:8px 0 0;color:#CFE9FF;font-size:13px;letter-spacing:1px;">You are verified</p>
          </td>
        </tr>
        <tr>
          <td style="padding:40px 40px 32px;">
            <h2 style="margin:0 0 16px;color:#1A0533;font-size:23px;font-weight:700;">
              Welcome to verified Shabdika, $safeName!
            </h2>
            <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
              Your <strong style="color:#1D9BF0;">Blue Tick application has been approved</strong>.
              The verified badge is now live on your profile, your posts and your Bytes.
            </p>
            <p style="margin:0 0 24px;color:#4B5563;font-size:16px;line-height:1.7;">
              Your verification is active for <strong>$months month${months == 1 ? '' : 's'}</strong>
              (until ${_dayFormat.format(until)}). Readers instantly know it is really you —
              thank you for keeping Shabdika authentic.
            </p>
            <div style="text-align:center;margin-top:28px;">
              <div style="display:inline-block;background:linear-gradient(135deg,#0B4D8F,#1D9BF0);padding:14px 36px;border-radius:50px;">
                <span style="color:#FFFFFF;font-size:15px;font-weight:700;">Open Shabdika and enjoy your tick</span>
              </div>
            </div>
          </td>
        </tr>
        <tr>
          <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
            <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
              &copy; 2026 शब्दिका. All rights reserved.<br/>
              Your verification details live in Profile → Settings → Blue Tick.
            </p>
          </td>
        </tr>
      </table>
    </td></tr>
  </table>
</body>
</html>
''';
    return await sendEmail(
      recipientEmail: recipientEmail,
      subject: 'Your Shabdika Blue Tick is approved',
      body: htmlContent,
    );
  }

  /// Rejection email — includes the team note and the refund info.
  Future<bool> sendBlueTickRejectedEmail({
    required String recipientEmail,
    required String applicantName,
    String? adminNote,
    bool refunded = false,
  }) async {
    final safeName = applicantName.isEmpty ? 'Writer' : applicantName;
    final noteHtml = (adminNote != null && adminNote.isNotEmpty)
        ? '<br/><br/><em style="color:#6B7280;">Team note: $adminNote</em>'
        : '';
    final refundHtml =
        refunded ? '<br/><br/>Your coins have been refunded to your wallet.' : '';
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr><td align="center">
      <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(0,0,0,0.06);">
        <tr>
          <td style="background:linear-gradient(135deg,#374151 0%,#6B7280 100%);padding:36px 32px;text-align:center;">
            <h1 style="margin:0;font-size:38px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
            <p style="margin:8px 0 0;color:#E5E7EB;font-size:13px;letter-spacing:1px;">Blue Tick Verification</p>
          </td>
        </tr>
        <tr>
          <td style="padding:40px 40px 32px;">
            <h2 style="margin:0 0 16px;color:#1A0533;font-size:23px;font-weight:700;">
              Update on your Blue Tick application
            </h2>
            <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
              Hi $safeName — unfortunately your Blue Tick application was
              <strong>not approved this time</strong>.$noteHtml$refundHtml
            </p>
            <p style="margin:0;color:#4B5563;font-size:15px;line-height:1.7;">
              You are welcome to apply again later. Keep writing and building your
              presence — the team looks at every application fresh.
            </p>
          </td>
        </tr>
        <tr>
          <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
            <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
              &copy; 2026 शब्दिका. All rights reserved.
            </p>
          </td>
        </tr>
      </table>
    </td></tr>
  </table>
</body>
</html>
''';
    return await sendEmail(
      recipientEmail: recipientEmail,
      subject: 'Update on your Blue Tick application — Shabdika',
      body: htmlContent,
    );
  }

  /// "Your Blue Tick is about to expire" reminder — the client sends it when
  /// the Blue Tick page reports expiry_email_due (7 days or fewer left).
  Future<bool> sendBlueTickExpiringEmail({
    required String recipientEmail,
    required String userName,
    required DateTime expiresOn,
    required int daysLeft,
  }) async {
    final safeName = userName.isEmpty ? 'Writer' : userName;
    final htmlContent = '''
<!DOCTYPE html>
<html lang="en">
<body style="margin:0;padding:0;background:#FDF8F2;font-family:'DM Sans',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF8F2;padding:40px 0;">
    <tr><td align="center">
      <table width="600" cellpadding="0" cellspacing="0" style="background:#FFFFFF;border-radius:20px;overflow:hidden;box-shadow:0 4px 24px rgba(217,119,6,0.12);">
        <tr>
          <td style="background:linear-gradient(135deg,#92400E 0%,#F59E0B 100%);padding:36px 32px;text-align:center;">
            <h1 style="margin:0;font-size:38px;color:#FFFFFF;letter-spacing:2px;">शब्दिका</h1>
            <p style="margin:8px 0 0;color:#FEF3C7;font-size:13px;letter-spacing:1px;">Blue Tick reminder</p>
          </td>
        </tr>
        <tr>
          <td style="padding:40px 40px 32px;">
            <h2 style="margin:0 0 16px;color:#1A0533;font-size:23px;font-weight:700;">
              Your Blue Tick expires soon, $safeName
            </h2>
            <p style="margin:0 0 20px;color:#4B5563;font-size:16px;line-height:1.7;">
              Your <strong style="color:#1D9BF0;">Blue Tick verification</strong> is scheduled to expire on
              <strong>${_dayFormat.format(expiresOn)}</strong>
              ${daysLeft > 0 ? '— that is <strong>$daysLeft day${daysLeft == 1 ? '' : 's'}</strong> from today.' : '— that is today.'}
            </p>
            <p style="margin:0 0 24px;color:#4B5563;font-size:16px;line-height:1.7;">
              After expiry the verified badge disappears from your profile and posts.
              Open <strong>Profile → Settings → Blue Tick</strong> in the app to check your
              verification details and renew.
            </p>
            <div style="text-align:center;margin-top:28px;">
              <div style="display:inline-block;background:linear-gradient(135deg,#92400E,#F59E0B);padding:14px 36px;border-radius:50px;">
                <span style="color:#FFFFFF;font-size:15px;font-weight:700;">Renew your Blue Tick in the app</span>
              </div>
            </div>
          </td>
        </tr>
        <tr>
          <td style="background:#F9F5FF;padding:24px 40px;text-align:center;border-top:1px solid #EDE7F6;">
            <p style="margin:0;color:#9CA3AF;font-size:12px;line-height:1.6;">
              &copy; 2026 शब्दिका. All rights reserved.<br/>
              You received this reminder because your Shabdika verification is about to expire.
            </p>
          </td>
        </tr>
      </table>
    </td></tr>
  </table>
</body>
</html>
''';
    return await sendEmail(
      recipientEmail: recipientEmail,
      subject: 'Your Shabdika Blue Tick expires soon',
      body: htmlContent,
    );
  }
}
