import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../screens/main/hashtag_posts_screen.dart';
import '../screens/home_screen.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';

class ClickableCaption extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final String? authorName;
  final String? authorUid;

  const ClickableCaption({
    super.key,
    required this.text,
    this.style,
    this.authorName,
    this.authorUid,
  });

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty && authorName == null) return const SizedBox.shrink();

    final List<TextSpan> spans = [];

    // Prepend author name if available
    if (authorName != null) {
      spans.add(TextSpan(
        text: "$authorName ",
        style: (style ?? GoogleFonts.dmSans(fontSize: 14)).copyWith(fontWeight: FontWeight.bold),
        recognizer: TapGestureRecognizer()..onTap = () {
          if (authorUid != null) {
            Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: authorUid!)));
          }
        },
      ));
    }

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
          style: style ?? GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(context).text),
        ));
      }

      final String raw = match.group(0)!;
      // Strip trailing punctuation that is not part of the name/hashtag
      // ("@user." at the end of a sentence → "@user").
      final String word = raw.replaceAll(RegExp(r'[._\-]+$'), '');
      if (word.length < 2) {
        // Nothing usable left after stripping — render as plain text.
        spans.add(TextSpan(
          text: raw,
          style: style ?? GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(context).text),
        ));
        lastMatchEnd = match.end;
        continue;
      }
      final bool isTag = word.startsWith('#');

      spans.add(TextSpan(
        text: word,
        style: (style ?? GoogleFonts.dmSans(fontSize: 14)).copyWith(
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
      spans.add(TextSpan(
        text: text.substring(lastMatchEnd),
        style: style ?? GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(context).text),
      ));
    }

    return RichText(
      text: TextSpan(children: spans),
    );
  }
}
