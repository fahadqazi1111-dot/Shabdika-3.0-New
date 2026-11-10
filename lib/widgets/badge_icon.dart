import 'package:flutter/material.dart';
import '../utils/constants.dart';

class BadgeIcon extends StatelessWidget {
  final String badgeId;
  final double size;

  const BadgeIcon({
    super.key,
    required this.badgeId,
    this.size = 16,
  });

  @override
  Widget build(BuildContext context) {
    if (badgeId == 'admin') {
      return Tooltip(
        message: 'SHABDIKA ADMIN',
        child: Container(
          margin: const EdgeInsets.only(left: 4),
          width: size + 2,
          height: size + 2,
          decoration: const BoxDecoration(shape: BoxShape.circle),
          clipBehavior: Clip.antiAlias,
          child: Image.asset('assets/images/logo.jpeg', fit: BoxFit.cover),
        ),
      );
    }

    IconData icon;
    Color iconColor;
    Color bgColor;

    switch (badgeId) {
      case 'verified':
        icon = Icons.verified;
        // Task 67 — the verified tick is BLUE (was white/invisible on light
        // backgrounds). Same blue as feed, reels and post-detail ticks.
        iconColor = const Color(0xFF1D9BF0);
        bgColor = Colors.transparent;
        break;
      // Task 64 — moderators wear the GREEN verified tick.
      case 'moderator':
        icon = Icons.verified;
        iconColor = Colors.green.shade600;
        bgColor = Colors.green.shade600;
        break;
      case 'top_voice':
        icon = Icons.campaign;
        iconColor = Colors.white;
        bgColor = AppConstants.roseColor;
        break;
      case 'contest_winner':
        icon = Icons.emoji_events;
        iconColor = Colors.white;
        bgColor = AppConstants.tealColor;
        break;
      case 'rising':
        icon = Icons.rocket_launch;
        iconColor = Colors.white;
        bgColor = Colors.blueAccent;
        break;
      // Weekly earned badges
      case 'hot_writer':
        icon = Icons.local_fire_department;
        iconColor = Colors.white;
        bgColor = Colors.deepOrange;
        break;
      case 'beloved':
        icon = Icons.favorite;
        iconColor = Colors.white;
        bgColor = AppConstants.roseColor;
        break;
      case 'spark':
        icon = Icons.bolt;
        iconColor = Colors.white;
        bgColor = const Color(0xFF9B30D0);
        break;
      case 'challenge_gold':
        icon = Icons.emoji_events;
        iconColor = Colors.white;
        bgColor = const Color(0xFFFFD700);
        break;
      case 'challenge_silver':
        icon = Icons.emoji_events;
        iconColor = Colors.white;
        bgColor = const Color(0xFFC0C0C0);
        break;
      case 'challenge_bronze':
        icon = Icons.emoji_events;
        iconColor = Colors.white;
        bgColor = const Color(0xFFCD7F32);
        break;
      default:
        return const SizedBox.shrink();
    }

    // Blue + green ticks render as a bare icon (no filled disc behind).
    final isPlain = badgeId == 'verified' || badgeId == 'moderator';

    return Tooltip(
      message: badgeId == 'moderator'
          ? 'SHABDIKA MODERATOR'
          : badgeId.replaceAll('_', ' ').toUpperCase(),
      child: Container(
        margin: const EdgeInsets.only(left: 4),
        padding: isPlain ? EdgeInsets.zero : EdgeInsets.all(size * 0.15),
        decoration: BoxDecoration(
          color: isPlain ? Colors.transparent : bgColor,
          shape: BoxShape.circle,
        ),
        child: Icon(
          icon,
          size: isPlain ? size : size * 0.7,
          color: iconColor,
        ),
      ),
    );
  }
}
