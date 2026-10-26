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
        iconColor = Colors.white;
        bgColor = AppConstants.goldColor;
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

    final isVerified = badgeId == 'verified';

    return Tooltip(
      message: badgeId.replaceAll('_', ' ').toUpperCase(),
      child: Container(
        margin: const EdgeInsets.only(left: 4),
        padding: isVerified ? EdgeInsets.zero : EdgeInsets.all(size * 0.15),
        decoration: BoxDecoration(
          color: isVerified ? Colors.transparent : bgColor,
          shape: BoxShape.circle,
        ),
        child: Icon(
          icon, 
          size: isVerified ? size : size * 0.7, 
          color: isVerified ? Colors.blue : iconColor
        ),
      ),
    );
  }
}
