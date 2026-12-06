import 'package:flutter/material.dart';

import '../utils/constants.dart';

/// Shabdika Gold — the GOLDEN verification tick.
///
/// Visually distinct from the blue tick: the same verified-badge silhouette
/// (Icons.verified) painted with a metallic gold gradient via ShaderMask and
/// finished with a soft warm glow so it reads as premium metal, not flat gold.
/// Shown beside profile names for active Gold subscribers (users.is_gold).
class GoldenBadge extends StatelessWidget {
  final double size;

  const GoldenBadge({super.key, this.size = 18});

  // Metallic gold ramp — bright highlight → brand gold → deep bronze.
  static const List<Color> _goldGradient = [
    Color(0xFFF9E27D),
    Color(0xFFF6D96B),
    Color(0xFFD4AF37),
    Color(0xFFB8860B),
  ];

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'SHABDIKA GOLD',
      child: Container(
        margin: const EdgeInsets.only(left: 4),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            // Warm halo — separates the badge from busy avatars/names.
            BoxShadow(
              color: AppConstants.goldColor.withValues(alpha: 0.35),
              blurRadius: size * 0.6,
              spreadRadius: size * 0.06,
            ),
          ],
        ),
        child: ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: _goldGradient,
            stops: [0.0, 0.35, 0.7, 1.0],
          ).createShader(bounds),
          blendMode: BlendMode.srcIn,
          child: Icon(
            Icons.verified,
            size: size,
            color: Colors.white, // masked into the gold gradient
          ),
        ),
      ),
    );
  }
}
