// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/restriction_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../utils/time_util.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 3.0 — Account-restriction popup (requirement #4/#5, user side).
///
/// Cross-contract (PHASE2_SPEC.md — Agent C):
///   class RestrictionPopup {
///     static Future<void> show(BuildContext context, {String? message, DateTime? expiresAt});
///     static bool maybeShowFromError(BuildContext context, Object error);
///     static bool isRestrictionError(Object error);
///   }
///
/// The server raises `ACCOUNT_RESTRICTED: …` when a restricted user tries to
/// publish posts / Bytes, like content, or share/repost (comments stay
/// allowed). Any catch site can call [maybeShowFromError]: restriction errors
/// open this premium dialog instead of a raw snackbar.
/// ─────────────────────────────────────────────────────────────────────────
class RestrictionPopup {
  RestrictionPopup._();

  /// True when [error]'s text indicates an account restriction — the
  /// `ACCOUNT_RESTRICTED:` prefix from the posts/Bytes/likes/share triggers,
  /// plus the human wording used by the server ("sharing is disabled until
  /// the restriction expires", "account is restricted", …).
  static bool isRestrictionError(Object error) {
    final t = error.toString().toLowerCase();
    if (t.contains('account_restricted')) return true;
    if (t.contains('sharing is disabled until the restriction expires')) {
      return true;
    }
    if (!t.contains('restrict')) return false;
    // "Your account is restricted" / "account restriction" …
    if (t.contains('account')) return true;
    // "…until the restriction expires"
    if (t.contains('restriction expires')) return true;
    // Post / Bytes / like / share restriction messages.
    if (t.contains('publish') ||
        t.contains('bytes') ||
        t.contains('like') ||
        t.contains('share') ||
        t.contains('repost')) {
      return true;
    }
    return false;
  }

  /// Inspects [error]; when it is a restriction error, shows the popup and
  /// returns true so the caller can skip its generic error handling.
  static bool maybeShowFromError(BuildContext context, Object error) {
    if (!isRestrictionError(error)) return false;
    final text = error.toString();
    show(context, message: text, expiresAt: _parseRestoreDate(text));
    return true;
  }

  /// Premium restriction dialog — purple primary theme, rounded-2xl card.
  ///
  /// [message] — the server error text (shown as the quoted reason when it
  /// adds real information beyond the standard body).
  /// [expiresAt] — when provided, the dialog shows the exact auto-restore
  /// date + time ("Your account will automatically be restored on …").
  static Future<void> show(
    BuildContext context, {
    String? message,
    DateTime? expiresAt,
  }) {
    final col = AppColors.of(context);
    final restore = expiresAt;
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          decoration: BoxDecoration(
            color: col.surface,
            borderRadius: BorderRadius.circular(24), // rounded-2xl
            border: Border.all(color: col.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.18),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 26, 24, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Icon medallion — shield + gavel cue, purple primary.
                  Center(
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: col.ink.withValues(alpha: 0.10),
                        border: Border.all(
                            color: col.ink.withValues(alpha: 0.35), width: 1.4),
                      ),
                      child: Icon(Icons.gavel_rounded,
                          size: 34, color: col.ink),
                    ),
                  ),
                  const SizedBox(height: 18),
                  // Title — EXACT copy required by the spec.
                  Text(
                    'Your account is restricted.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: col.text,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'While the restriction is active you cannot publish posts, '
                    'upload Bytes, like content, or share/repost. '
                    'You can still read posts, browse and comment as usual.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(
                      fontSize: 13.5,
                      height: 1.5,
                      color: col.subtext,
                    ),
                  ),
                  // Optional quoted reason — only when it adds information.
                  if (_extraReason(message) != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: col.inputFill,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline_rounded,
                              size: 16, color: col.muted),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _extraReason(message)!,
                              style: GoogleFonts.dmSans(
                                  fontSize: 12, color: col.muted, height: 1.45),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  // Auto-restore line — exact date + time formatting.
                  if (restore != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: AppConstants.goldColor.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.schedule_rounded,
                              size: 16, color: AppConstants.goldColor),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Your account will automatically be restored on '
                              '${TimeUtil.formatExact(restore.toLocal())}.',
                              style: GoogleFonts.dmSans(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: col.text,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  // Actions — "Got it" primary (+ optional "Learn more").
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(dialogCtx).pop(),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: col.subtext,
                            side: BorderSide(color: col.border),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                            minimumSize: const Size.fromHeight(46),
                          ),
                          child: Text('Learn more',
                              style: GoogleFonts.dmSans(
                                  fontWeight: FontWeight.bold, fontSize: 14)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          onPressed: () => Navigator.of(dialogCtx).pop(),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: col.ink,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                            minimumSize: const Size.fromHeight(46),
                          ),
                          child: Text('Got it',
                              style: GoogleFonts.dmSans(
                                  fontWeight: FontWeight.bold, fontSize: 14)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The server message is already summarised by the standard body; only
  /// surface it when it carries a distinct reason sentence.
  static String? _extraReason(String? message) {
    final raw = (message ?? '').trim();
    if (raw.isEmpty) return null;
    final lower = raw.toLowerCase();
    if (lower.contains('account_restricted:')) {
      // Keep the human part after the machine prefix.
      final after = raw.substring(raw.indexOf(':') + 1).trim();
      return after.isEmpty ? null : after;
    }
    if (lower.startsWith('sharing is disabled') ||
        lower.startsWith('posting is disabled') ||
        lower.startsWith('liking is disabled') ||
        lower.startsWith('you cannot')) {
      return raw;
    }
    return null;
  }

  // ── Restore-date parsing ─────────────────────────────────────────────────

  static final RegExp _monthName = RegExp(
      r'jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec',
      caseSensitive: false);

  /// Server texts embed the restore stamp in `DD Mon YYYY, HH24:MI` or
  /// `DD Mon YYYY at HH24:MI` (UTC) form, e.g.
  ///   "Your account will be restored on 05 Dec 2026, 14:30."
  ///   "Your account will automatically be restored on 05 Dec 2026 at 14:30 (UTC)."
  static DateTime? _parseRestoreDate(String text) {
    final dateMatch = RegExp(
            r'(\d{1,2})\s+([A-Za-z]{3,9})\s+(\d{4})(?:\s*,?\s*(?:at)?\s*(\d{1,2}):(\d{2}))?')
        .firstMatch(text);
    if (dateMatch == null) return null;
    final month = _monthName
        .stringMatch(dateMatch.group(2) ?? '')
        ?.substring(0, 3)
        .toLowerCase();
    const months = {
      'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
      'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    };
    final monthNum = months[month];
    final day = int.tryParse(dateMatch.group(1) ?? '');
    final year = int.tryParse(dateMatch.group(3) ?? '');
    if (monthNum == null || day == null || year == null) return null;
    final hour = int.tryParse(dateMatch.group(4) ?? '0') ?? 0;
    final minute = int.tryParse(dateMatch.group(5) ?? '0') ?? 0;
    // The server always stamps UTC (see auto_restrict_for_limit / email copy).
    return DateTime.utc(year, monthNum, day, hour, minute);
  }
}
