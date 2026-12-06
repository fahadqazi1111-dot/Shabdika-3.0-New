import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../utils/constants.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 3.0 — "Founding Member • Since 2026" profile badge.
///
/// Granted to the FIRST 100 accounts ever created on Shabdika (server RPC
/// `is_founding_member`). Matches the approved design 1:1:
///   • gold laurel wreaths flanking a deep-purple pill with a gold border
///   • ★ Founding Member • Since 2026 ★ in gold inside the pill
///   • "Part of Shabdika's founding journey" in purple italics below
/// ─────────────────────────────────────────────────────────────────────────
class FoundingMemberBadge extends StatelessWidget {
  const FoundingMemberBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            CustomPaint(
              size: const Size(24, 40),
              painter: _LaurelBranchPainter(flip: false),
            ),
            const SizedBox(width: 5),
            Flexible(child: _pill()),
            const SizedBox(width: 5),
            CustomPaint(
              size: const Size(24, 40),
              painter: _LaurelBranchPainter(flip: true),
            ),
          ],
        ),
        const SizedBox(height: 7),
        _caption(),
      ],
    );
  }

  /// The purple pill with the gold border and gold star + title.
  Widget _pill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF6A0DAD), // AppConstants.inkColor
            Color(0xFF4A0072), // AppConstants.ink2Color
          ],
        ),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppConstants.goldColor, width: 1.6),
        boxShadow: [
          BoxShadow(
            color: AppConstants.goldColor.withValues(alpha: 0.28),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('★',
              style: TextStyle(
                  fontSize: 12.5, color: AppConstants.goldColor, height: 1)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              'Founding Member • Since 2026',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.playfairDisplay(
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                color: AppConstants.goldColor,
                letterSpacing: 0.2,
              ),
            ),
          ),
          const SizedBox(width: 8),
          const Text('★',
              style: TextStyle(
                  fontSize: 12.5, color: AppConstants.goldColor, height: 1)),
        ],
      ),
    );
  }

  /// Purple italic tagline under the pill.
  Widget _caption() {
    const purple = Color(0xFF8B2FC9);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _dash(),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            "Part of Shabdika's founding journey",
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
              fontStyle: FontStyle.italic,
              color: purple,
            ),
          ),
        ),
        const SizedBox(width: 8),
        _dash(),
      ],
    );
  }

  Widget _dash() {
    return Container(
      width: 16,
      height: 1.6,
      decoration: BoxDecoration(
        color: const Color(0xFF8B2FC9).withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

/// One golden laurel branch. [flip] mirrors it so the same painter draws
/// the left and right wreath halves around the pill.
class _LaurelBranchPainter extends CustomPainter {
  final bool flip;
  _LaurelBranchPainter({required this.flip});

  static const Color _gold = AppConstants.goldColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (flip) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }

    final stemPaint = Paint()
      ..color = _gold.withValues(alpha: 0.9)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round;

    // Curved stem: bottom-left → top-right (hugs the pill's left edge).
    final stem = Path()
      ..moveTo(size.width * 0.14, size.height * 0.95)
      ..quadraticBezierTo(size.width * 0.98, size.height * 0.84,
          size.width * 0.86, size.height * 0.06);
    canvas.drawPath(stem, stemPaint);

    // Leaves along the stem, fanning outward. Each entry:
    // [t along bezier, angle degrees, leaf length, leaf width].
    const leaves = <List<double>>[
      [0.02, -148, 12.5, 4.6],
      [0.18, -128, 11.5, 4.3],
      [0.34, -108, 10.8, 4.1],
      [0.50, -90, 10.2, 3.9],
      [0.66, -73, 9.6, 3.7],
      [0.82, -58, 8.8, 3.4],
    ];

    final leafPaint = Paint()
      ..color = _gold
      ..style = PaintingStyle.fill;

    for (final l in leaves) {
      final p = _bezierPoint(size, l[0]);
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(l[1] * math.pi / 180);
      canvas.drawOval(
        Rect.fromCenter(
          center: const Offset(0, -1),
          width: l[3],
          height: l[2],
        ),
        leafPaint,
      );
      canvas.restore();
    }
  }

  /// Point on the quadratic stem at parameter [t].
  Offset _bezierPoint(Size s, double t) {
    final p0 = Offset(s.width * 0.14, s.height * 0.95);
    final p1 = Offset(s.width * 0.98, s.height * 0.84);
    final p2 = Offset(s.width * 0.86, s.height * 0.06);
    final u = 1 - t;
    return Offset(
      u * u * p0.dx + 2 * u * t * p1.dx + t * t * p2.dx,
      u * u * p0.dy + 2 * u * t * p1.dy + t * t * p2.dy,
    );
  }

  @override
  bool shouldRepaint(covariant _LaurelBranchPainter oldDelegate) =>
      oldDelegate.flip != flip;
}
