// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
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
  });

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
                  // Task 58: vanish marker — this message disappears after being seen
                  if (vanish && !deleted) ...[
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
