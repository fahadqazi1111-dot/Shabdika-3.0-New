import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/constants.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Birthday balloons overlay
//
// A stack-positioned, self-animating celebration: colourful balloons rise
// from the bottom of the profile and drift organically. Wrap a birthday
// user's profile content with this overlay — it never intercepts touches.
// ═══════════════════════════════════════════════════════════════════════════

class BirthdayBalloonsOverlay extends StatefulWidget {
  final Widget child;

  const BirthdayBalloonsOverlay({super.key, required this.child});

  @override
  State<BirthdayBalloonsOverlay> createState() =>
      _BirthdayBalloonsOverlayState();
}

class _BirthdayBalloonsOverlayState extends State<BirthdayBalloonsOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat();

  static const List<Color> _palette = [
    Color(0xFFE91E63),
    Color(0xFF9C27B0),
    Color(0xFFFFC107),
    Color(0xFF43A047),
    Color(0xFF6A0DAD),
    Color(0xFFF48FB1),
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        // Balloons ignore pointer events so the profile stays fully usable.
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) => CustomPaint(
                painter: _BalloonsPainter(
                  progress: _controller.value,
                  palette: _palette,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BalloonsPainter extends CustomPainter {
  final double progress;
  final List<Color> palette;

  _BalloonsPainter({required this.progress, required this.palette});

  @override
  void paint(Canvas canvas, Size size) {
    const count = 9;
    for (int i = 0; i < count; i++) {
      final seed = i / count;
      final seed2 = (i * 0.37 + 0.21) % 1.0;
      final seed3 = (i * 0.61 + 0.53) % 1.0;

      // Rise from below the screen to the top, then wrap around seamlessly.
      final t = (progress + seed) % 1.0;
      final y = size.height * (1.15 - 1.45 * t);
      final drift = math.sin((t * math.pi * 2) + seed2 * 6.3) * size.width * 0.06;
      final x = size.width * seed3 + drift;
      final r = 12.0 + (seed2 * 10.0);
      final color = palette[i % palette.length].withValues(alpha: 0.32 + seed2 * 0.2);

      // String
      final stringPaint = Paint()
        ..color = Colors.grey.withValues(alpha: 0.25)
        ..strokeWidth = 1;
      canvas.drawLine(Offset(x, y + r * 1.4),
          Offset(x + math.sin(t * 6 + i) * 6, y + r * 1.4 + 22), stringPaint);

      // Balloon body (ellipse)
      final bodyRect = Rect.fromCenter(
        center: Offset(x, y),
        width: r * 1.35,
        height: r * 1.7,
      );
      canvas.drawOval(bodyRect, Paint()..color = color);

      // Highlight
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(x - r * 0.35, y - r * 0.45),
          width: r * 0.45,
          height: r * 0.6,
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.35),
      );

      // Knot
      final knot = Path()
        ..moveTo(x - 3, y + r * 0.85)
        ..lineTo(x + 3, y + r * 0.85)
        ..lineTo(x, y + r * 1.4)
        ..close();
      canvas.drawPath(knot, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _BalloonsPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
