// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../screens/stories/story_backgrounds.dart';
import 'user_avatar.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — shared chat message bubble (rooms + DMs).
/// Text + emoji only by design — there is deliberately no attachment UI.
/// ─────────────────────────────────────────────────────────────────────────

class ChatBubble extends StatelessWidget {
  final String content;
  final bool mine;
  final bool deleted;
  final String? senderName;
  final String? senderPhoto;
  final DateTime createdAt;
  final bool showSender;
  final bool read; // DM read receipt (own messages)
  final VoidCallback? onLongPress;
  final bool vanish; // Task 58: vanishing message — hourglass chip next to time

  // Shabdika 3.0 — one-time view: a distinctive "view once" chip replaces
  // the plain hourglass so both sides can tell burn-after-view messages apart.
  final bool viewOnce;

  // Task 68 — Instagram-style quoted story (story reply in DMs).
  final String? quotedStoryText;
  final String? quotedStoryBackgroundKey;
  final String? quotedStoryAuthorName;
  final String? quotedStoryAuthorImage;
  // Task 71 — the card is keyed on the story id so it renders even when the
  // quoted story has no text (author header still shows, Instagram-like).
  final String? quotedStoryId;
  final VoidCallback? onQuotedStoryTap;

  const ChatBubble({
    super.key,
    required this.content,
    required this.mine,
    required this.createdAt,
    this.deleted = false,
    this.senderName,
    this.senderPhoto,
    this.showSender = false,
    this.read = false,
    this.onLongPress,
    this.vanish = false,
    this.viewOnce = false,
    this.quotedStoryText,
    this.quotedStoryBackgroundKey,
    this.quotedStoryAuthorName,
    this.quotedStoryAuthorImage,
    this.quotedStoryId,
    this.onQuotedStoryTap,
  });

  bool get hasQuotedStory =>
      !deleted &&
      ((quotedStoryId ?? '').isNotEmpty ||
          (quotedStoryText ?? '').trim().isNotEmpty);

  String _stamp(DateTime t) {
    final local = t.toLocal();
    final h = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final m = local.minute.toString().padLeft(2, '0');
    final ap = local.hour >= 12 ? 'pm' : 'am';
    return '$h:$m $ap';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final alignRight = mine;

    final bubbleColor = deleted
        ? col.inputFill
        : mine
            ? AppConstants.inkColor
            : col.card;
    final textColor = deleted
        ? col.subtext
        : mine
            ? Colors.white
            : col.text;

    final body = deleted
        ? 'This message was deleted'
        : content;

    return Align(
      alignment: alignRight ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          margin: EdgeInsets.only(
            top: 3,
            bottom: 3,
            left: alignRight ? 56 : 0,
            right: alignRight ? 0 : 56,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.78,
          ),
          decoration: BoxDecoration(
            color: bubbleColor,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(alignRight ? 16 : 4),
              bottomRight: Radius.circular(alignRight ? 4 : 16),
            ),
            border: mine
                ? null
                : Border.all(color: col.border.withValues(alpha: 0.6)),
          ),
          child: Column(
            crossAxisAlignment: alignRight
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (showSender && !mine && !deleted) ...[
                Text(
                  senderName?.isNotEmpty == true ? senderName! : 'Writer',
                  style: GoogleFonts.dmSans(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: AppConstants.goldColor,
                  ),
                ),
                const SizedBox(height: 2),
              ],
              // Task 68 — the story the reply is about (Instagram-style
              // quoted card, lives INSIDE the bubble above the text).
              if (hasQuotedStory) ...[
                _QuotedStoryCard(
                  storyText: quotedStoryText!,
                  backgroundKey: quotedStoryBackgroundKey ?? 'midnight',
                  authorName: quotedStoryAuthorName,
                  authorImage: quotedStoryAuthorImage,
                  onTap: onQuotedStoryTap,
                ),
                const SizedBox(height: 6),
              ],
              Text(
                body,
                style: GoogleFonts.dmSans(
                  fontSize: 14.5,
                  height: 1.35,
                  color: textColor,
                  fontStyle: deleted ? FontStyle.italic : FontStyle.normal,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Shabdika 3.0: one-time view marker — burns after the
                  // first view (distinctive from the plain vanish hourglass).
                  if (viewOnce && !deleted) ...[
                    Icon(
                      Icons.visibility_off_rounded,
                      size: 11,
                      color: mine
                          ? Colors.white.withValues(alpha: 0.75)
                          : Colors.deepOrangeAccent,
                    ),
                    const SizedBox(width: 3),
                  ] else if (vanish && !deleted) ...[
                    Icon(
                      Icons.hourglass_bottom_rounded,
                      size: 11,
                      color: mine
                          ? Colors.white.withValues(alpha: 0.75)
                          : Colors.deepOrangeAccent,
                    ),
                    const SizedBox(width: 3),
                  ],
                  Text(_stamp(createdAt),
                      style: GoogleFonts.dmSans(
                          fontSize: 10,
                          color: mine
                              ? Colors.white.withValues(alpha: 0.65)
                              : col.subtext)),
                  if (mine && !deleted) ...[
                    const SizedBox(width: 4),
                    Icon(
                      read
                          ? Icons.done_all_rounded
                          : Icons.done_rounded,
                      size: 13,
                      color: read
                          ? AppConstants.goldColor
                          : Colors.white.withValues(alpha: 0.65),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Small header row used above message groups (avatar + name + time),
/// typically rendered for the first bubble of a group in group chats.
class ChatSenderHeader extends StatelessWidget {
  final String? senderName;
  final String? senderPhoto;
  final VoidCallback? onTap;

  const ChatSenderHeader({
    super.key,
    this.senderName,
    this.senderPhoto,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, left: 4, bottom: 2),
      child: Row(
        children: [
          UserAvatar(
            name: senderName ?? 'Writer',
            imageUrl: senderPhoto,
            radius: 11,
            onTap: onTap,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              senderName?.isNotEmpty == true ? senderName! : 'Writer',
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: AppConstants.goldColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Task 68 — Instagram-style quoted story card rendered inside a DM bubble
/// when a message is a story reply. Shows the story's own theme gradient, a
/// short excerpt and the story author. Tapping opens the story writer's
/// profile (the story itself expires after 24h).
class _QuotedStoryCard extends StatelessWidget {
  final String storyText;
  final String backgroundKey;
  final String? authorName;
  final String? authorImage;
  final VoidCallback? onTap;

  const _QuotedStoryCard({
    required this.storyText,
    required this.backgroundKey,
    this.authorName,
    this.authorImage,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 232,
        padding: const EdgeInsets.all(10),
        constraints: const BoxConstraints(minHeight: 96),
        decoration: BoxDecoration(
          gradient: StoryBackgrounds.gradient(backgroundKey),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                UserAvatar(
                  name: (authorName?.isNotEmpty == true) ? authorName! : 'W',
                  imageUrl: authorImage,
                  radius: 9,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    authorName?.isNotEmpty == true ? authorName! : 'Story',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
                const Icon(Icons.auto_awesome_rounded,
                    size: 11, color: Colors.white70),
              ],
            ),
            const SizedBox(height: 6),
            if (storyText.trim().isNotEmpty)
              Text(
                storyText.trim(),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.playfairDisplay(
                  fontSize: 12,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            if (storyText.trim().isEmpty)
              Text(
                'Tap to view the story',
                style: GoogleFonts.dmSans(
                  fontSize: 10.5,
                  color: Colors.white70,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
