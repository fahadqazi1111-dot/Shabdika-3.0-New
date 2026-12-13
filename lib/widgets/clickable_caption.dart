import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../screens/main/hashtag_posts_screen.dart';
import '../screens/home_screen.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';

/// Shabdika 3.0 Revision 6 — long post descriptions now collapse behind a
/// gold "more" pill. Tap it (or the caption itself) to open the FULL
/// description inline; "less" folds it back. Mention / hashtag linking and
/// the author-name tap behave exactly as before.
class ClickableCaption extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final String? authorName;
  final String? authorUid;

  /// Lines shown while collapsed. `null` = always show the full description.
  final int? collapsedLines;

  const ClickableCaption({
    super.key,
    required this.text,
    this.style,
    this.authorName,
    this.authorUid,
    this.collapsedLines = 3,
  });

  @override
  State<ClickableCaption> createState() => _ClickableCaptionState();
}

class _ClickableCaptionState extends State<ClickableCaption> {
  bool _expanded = false;

  List<TextSpan> _buildSpans(BuildContext context) {
    final text = widget.text;
    final style = widget.style ??
        GoogleFonts.dmSans(
            fontSize: 14, color: AppColors.of(context).text);
    final List<TextSpan> spans = [];

    // Prepend author name if available
    if (widget.authorName != null) {
      spans.add(TextSpan(
        text: "${widget.authorName} ",
        style: style.copyWith(fontWeight: FontWeight.bold),
        recognizer: TapGestureRecognizer()..onTap = () {
          if (widget.authorUid != null) {
            Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: widget.authorUid!)));
          }
        },
      ));
    }

    if (text.isEmpty) return spans;

    // Use regex to split but keep delimiters.
    // Unicode-aware: legacy usernames may be Hindi/Urdu or contain dots
    // ('बदनाम आशिक़', '@fahad.q') — the old ASCII-only `\w+` cut them off, so
    // the tap resolved to a truncated name and the profile said "User not
    // found". Trailing dots/hyphens are stripped (sentence punctuation).
    final RegExp tagMentionRegex = RegExp(r'([#@][\p{L}\p{N}_.\-]+)', unicode: true);

    // Process text by finding all tags and mentions
    final Iterable<Match> matches = tagMentionRegex.allMatches(text);
    int lastMatchEnd = 0;

    for (final Match match in matches) {
      // Add plain text before the match
      if (match.start > lastMatchEnd) {
        spans.add(TextSpan(
          text: text.substring(lastMatchEnd, match.start),
          style: style,
        ));
      }

      final String raw = match.group(0)!;
      // Strip trailing punctuation that is not part of the name/hashtag
      // ("@user." at the end of a sentence → "@user").
      final String word = raw.replaceAll(RegExp(r'[._\-]+$'), '');
      if (word.length < 2) {
        // Nothing usable left after stripping — render as plain text.
        spans.add(TextSpan(text: raw, style: style));
        lastMatchEnd = match.end;
        continue;
      }
      final bool isTag = word.startsWith('#');

      spans.add(TextSpan(
        text: word,
        style: style.copyWith(
          color: Colors.blueAccent,
          fontWeight: FontWeight.bold,
        ),
        recognizer: TapGestureRecognizer()..onTap = () async {
          if (isTag) {
            final tag = word.substring(1).toLowerCase();
            Navigator.push(context, MaterialPageRoute(builder: (_) => HashtagPostsScreen(hashtag: tag)));
          } else {
            // Pass the name EXACTLY as typed — getUidByUsername handles the
            // '@' prefix and casing. Lowercasing here broke mixed-case
            // usernames like '@AbhishekVishwakarma'.
            final username = word.substring(1);
            Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(username: username)));
          }
        },
      ));

      lastMatchEnd = match.end;
    }

    // Add remaining plain text
    if (lastMatchEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastMatchEnd), style: style));
    }

    return spans;
  }

  /// Measures whether the caption overflows [maxLines] with the same span
  /// tree that gets rendered, at the REAL available width from LayoutBuilder,
  /// so "more" only appears when it's really needed.
  bool _measureOverflow(List<TextSpan> spans, int maxLines, double maxWidth) {
    final tp = TextPainter(
      text: TextSpan(children: spans),
      maxLines: maxLines,
      textDirection: TextDirection.ltr,
      locale: Localizations.maybeLocaleOf(context),
    );
    tp.layout(maxWidth: maxWidth.isFinite ? maxWidth : 360);
    final overflow = tp.didExceedMaxLines;
    tp.dispose();
    return overflow;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.text.isEmpty && widget.authorName == null) {
      return const SizedBox.shrink();
    }

    return LayoutBuilder(builder: (context, constraints) {
      final spans = _buildSpans(context);
      final maxLines = widget.collapsedLines;
      final shouldClamp = maxLines != null && !_expanded;
      final truncated =
          shouldClamp && _measureOverflow(spans, maxLines, constraints.maxWidth);

      final effectiveMaxLines = shouldClamp ? maxLines : null;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            // Tapping the collapsed caption also opens the full description
            // (links inside keep their own tap handlers).
            onTap: truncated ? () => setState(() => _expanded = true) : null,
            child: RichText(
              text: TextSpan(children: spans),
              maxLines: effectiveMaxLines,
              overflow: effectiveMaxLines != null
                  ? TextOverflow.ellipsis
                  : TextOverflow.visible,
            ),
          ),
          if (truncated || _expanded) ...[
            const SizedBox(height: 2),
            GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _expanded ? 'less' : 'more',
                      style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: _expanded
                            ? AppColors.of(context).muted
                            : AppConstants.goldColor,
                      ),
                    ),
                    Icon(
                      _expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 15,
                      color: _expanded
                          ? AppColors.of(context).muted
                          : AppConstants.goldColor,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      );
    });
  }
}
