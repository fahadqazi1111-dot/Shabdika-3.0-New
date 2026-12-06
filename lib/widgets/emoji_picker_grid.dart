import 'package:flutter/material.dart';

/// Task 58 — lightweight emoji picker (no external dependency).
///
/// A compact, scrollable sheet of curated emojis grouped by category.
/// Tapping an emoji returns it via [onEmojiSelected]. Used in the comment
/// composer so every comment box can express reactions properly.
class EmojiPickerGrid extends StatelessWidget {
  final ValueChanged<String> onEmojiSelected;
  final double emojiSize;

  const EmojiPickerGrid({
    super.key,
    required this.onEmojiSelected,
    this.emojiSize = 28,
  });

  static const Map<String, List<String>> _categories = {
    'Smileys': [
      '😀', '😃', '😄', '😁', '🥹', '😅', '😂', '🤣', '🥲', '☺️',
      '😊', '😇', '🙂', '🙃', '😉', '😌', '😍', '🥰', '😘', '😗',
      '😙', '😚', '😋', '😛', '😝', '😜', '🤪', '🤨', '🧐', '🤓',
      '😎', '🥸', '🤩', '🥳', '😏', '😒', '😞', '😔', '😟', '😕',
      '🙁', '☹️', '😣', '😖', '😫', '😩', '🥺', '😢', '😭', '😤',
      '😠', '😡', '🤬', '🤯', '😳', '🥵', '🥶', '😱', '😨', '😰',
      '😥', '😓', '🤗', '🤔', '🤭', '🤫', '🤥', '😶', '😐', '😑',
      '😬', '🙄', '😯', '😦', '😧', '😮', '😲', '🥱', '😴', '🤤',
      '😪', '😵', '🤐', '🥴', '🤢', '🤮', '🤧', '😷', '🤒', '🤕',
    ],
    'Gestures': [
      '👍', '👎', '👌', '🤌', '🤏', '✌️', '🤞', '🤟', '🤘', '🤙',
      '👈', '👉', '👆', '🖕', '👇', '☝️', '👋', '🤚', '🖐️', '✋',
      '🖖', '🫶', '👏', '🙌', '🫰', '🤝', '🙏', '💪', '🦾', '✍️',
      '💅', '🤳', '👎', '👶', '💃', '🕺', '👯', '🙋', '🤦', '🤷',
    ],
    'Hearts': [
      '❤️', '🧡', '💛', '💚', '💙', '💜', '🖤', '🤍', '🤎', '💔',
      '❣️', '💕', '💞', '💓', '💗', '💖', '💘', '💝', '💟', '♥️',
      '🫀', '💯', '💢', '💥', '💫', '💦', '💨', '🕊️', '💌', '🌹',
    ],
    'Fun': [
      '🎉', '🎊', '🎈', '🎁', '🎂', '🍰', '🕯️', '🪔', '🎆', '🎇',
      '🧨', '✨', '⭐', '🌟', '💫', '⚡', '🔥', '🌈', '☀️', '🌙',
      '🍀', '🌸', '🌺', '🌻', '🌼', '🌷', '🥀', '🍁', '🌍', '🌊',
      '🐱', '🐶', '🦋', '🐦', '🐘', '🦁', '🐼', '🦄', '🐰', '🐻',
      '🍎', '🍕', '🍔', '🍟', '🍩', '🍪', '☕', '🍵', '🧋', '🍯',
    ],
    'Objects': [
      '📱', '💻', '⌚', '📷', '🎧', '🎤', '🎬', '📚', '✏️', '🖊️',
      '📝', '📖', '📰', '🗞️', '🔖', '🏷️', '💬', '💭', '🗯️', '🔔',
      '📧', '📨', '📩', '📤', '📥', '📦', '📮', '🗓️', '📅', '⏰',
      '⏳', '🕐', '💳', '💎', '🏆', '🥇', '🥈', '🥉', '🎯', '🎮',
      '🎵', '🎶', '🎼', '🎹', '🎸', '🥁', '🎺', '🎻', '🎙️', '🔊',
    ],
    'Symbols': [
      '✅', '❌', '❗', '❓', '❕', '❔', '‼️', '⁉️', '💢', '🚫',
      '♻️', '⚜️', '🔱', '✳️', '✴️', '❇️', '©️', '®️', '™️', '#️⃣',
      '*️⃣', '0️⃣', '1️⃣', '2️⃣', '3️⃣', '4️⃣', '5️⃣', '6️⃣', '7️⃣', '8️⃣',
      '9️⃣', '🔟', '🆗', '🆕', '🆙', '🆒', '🆓', '🆖', '🆒', '🅰️',
    ],
  };

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 8,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 260,
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  children: [
                    for (final entry in _categories.entries) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 2, left: 4),
                        child: Text(
                          entry.key,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: Theme.of(context).colorScheme.outline,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1,
                              ),
                        ),
                      ),
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: EdgeInsets.zero,
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 48,
                          mainAxisSpacing: 2,
                          crossAxisSpacing: 2,
                          childAspectRatio: 1,
                        ),
                        itemCount: entry.value.length,
                        itemBuilder: (context, i) {
                          final emoji = entry.value[i];
                          return InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => onEmojiSelected(emoji),
                            child: Center(
                              child: Text(emoji, style: TextStyle(fontSize: emojiSize)),
                            ),
                          );
                        },
                      ),
                    ],
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
