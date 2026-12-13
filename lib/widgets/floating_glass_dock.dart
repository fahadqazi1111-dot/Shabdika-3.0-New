import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../utils/app_theme.dart';
import '../utils/constants.dart';

/// Shabdika 3.0 — Floating Glass Dock
///
/// The bottom navigation, rebuilt as the popular floating rounded style:
///  - A capsule detached from the screen edges (floating with margins),
///    built from real glassmorphism: 28-level backdrop blur, translucent
///    fill, hairline border and a gold gradient hairline on the top edge.
///  - An ANIMATED GLOWING LINE that travels around the rounded border
///    forever (gold comet + lavender companion) — drawn with a
///    PathMetrics-based CustomPainter so it follows the capsule curve.
///  - A glowing pill indicator that SPRINGS between tabs (easeOutBack
///    overshoot) behind the active icon.
///  - Icon micro-bounce + label accent on selection, haptic feedback.
///  - A raised Create orb (half outside the capsule) with an ink gradient,
///    gold ring and glow shadow.
///  - A soft floating colored shadow under the whole capsule.
/// Fully theme-aware (light + dark).
class FloatingGlassDock extends StatefulWidget {
  final int selectedIndex;
  final ValueChanged<int> onTap;

  const FloatingGlassDock({
    super.key,
    required this.selectedIndex,
    required this.onTap,
  });

  @override
  State<FloatingGlassDock> createState() => _FloatingGlassDockState();
}

class _FloatingGlassDockState extends State<FloatingGlassDock>
    with SingleTickerProviderStateMixin {
  static const double _dockHeight = 68;
  static const double _orbSlot = 62;
  static const double _rowPad = 6;
  static const Color _lavender = Color(0xFFE9DCFF);

  /// Tab index (0,1,3,4) -> slot position among the four nav slots (0..3).
  static const Map<int, int> _tabToSlot = {0: 0, 1: 1, 3: 2, 4: 3};

  late final AnimationController _borderCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 5200),
  )..repeat();

  @override
  void dispose() {
    _borderCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final slotW = (w - _rowPad * 2 - _orbSlot) / 4;
          final p = _tabToSlot[widget.selectedIndex];
          // Orb center inside the row: rowPad + slotW*2 + _orbSlot/2.
          final orbLeft = _rowPad + slotW * 2 + (_orbSlot - 54) / 2;

          return Stack(
            clipBehavior: Clip.none,
            children: [
              // ── Glass capsule ──────────────────────────────────────────
              Container(
                // Shadow carrier — outside the ClipRRect so the float glow
                // stays visible outside the rounded blur region.
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(34),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: isDark ? 0.45 : 0.16),
                      blurRadius: 28,
                      offset: const Offset(0, 10),
                    ),
                    BoxShadow(
                      color: col.ink.withValues(alpha: isDark ? 0.30 : 0.10),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(34),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                    child: Container(
                      height: _dockHeight,
                      decoration: BoxDecoration(
                        color: (isDark ? col.surface : Colors.white)
                            .withValues(alpha: isDark ? 0.60 : 0.72),
                        borderRadius: BorderRadius.circular(34),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.10)
                              : col.ink.withValues(alpha: 0.10),
                        ),
                      ),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          // Gold gradient hairline on the top edge.
                          Positioned(
                            top: 0,
                            left: 40,
                            right: 40,
                            child: Container(
                              height: 1,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Colors.transparent,
                                    AppConstants.goldColor
                                        .withValues(alpha: isDark ? 0.55 : 0.65),
                                    isDark
                                        ? _lavender.withValues(alpha: 0.28)
                                        : col.ink.withValues(alpha: 0.25),
                                    Colors.transparent,
                                  ],
                                  stops: const [0.0, 0.35, 0.65, 1.0],
                                ),
                              ),
                            ),
                          ),
                          // ANIMATED BORDER LINE — a glowing comet that
                          // travels around the rounded capsule forever.
                          Positioned.fill(
                            child: AnimatedBuilder(
                              animation: _borderCtrl,
                              builder: (context, _) => CustomPaint(
                                painter: _DockBorderComet(
                                  t: _borderCtrl.value,
                                  isDark: isDark,
                                ),
                              ),
                            ),
                          ),
                          // Sliding glow pill — springs between tabs.
                          if (p != null)
                            AnimatedPositioned(
                              duration: const Duration(milliseconds: 380),
                              curve: Curves.easeOutBack,
                              left: _rowPad + slotW * p + 6,
                              top: 7,
                              width: slotW - 12,
                              height: 44,
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: col.ink.withValues(
                                      alpha: isDark ? 0.32 : 0.13),
                                  border: Border.all(
                                    color: isDark
                                        ? AppConstants.goldColor
                                            .withValues(alpha: 0.30)
                                        : col.ink.withValues(alpha: 0.14),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: col.ink.withValues(
                                          alpha: isDark ? 0.45 : 0.18),
                                      blurRadius: 14,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          // Nav slots (orb position kept as a spacer here;
                          // the orb itself floats above the capsule).
                          Positioned.fill(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: _rowPad),
                              child: Row(
                                children: [
                                  _navSlot(col, isDark, 0,
                                      Icons.home_outlined, Icons.home_rounded,
                                      'HOME'),
                                  _navSlot(col, isDark, 1,
                                      Icons.mic_none_outlined,
                                      Icons.mic_rounded, 'AUDIO'),
                                  const SizedBox(width: _orbSlot),
                                  _navSlot(col, isDark, 3,
                                      Icons.group_outlined,
                                      Icons.group_rounded, 'COMMUNITY'),
                                  _navSlot(col, isDark, 4,
                                      Icons.person_outline_rounded,
                                      Icons.person_rounded, 'PROFILE'),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // ── Raised Create orb (half outside the capsule) ───────────
              Positioned(
                left: orbLeft,
                top: _dockHeight / 2 - 27 - 16,
                width: 54,
                height: 54,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.lightImpact();
                    widget.onTap(2);
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [AppConstants.ink2Color, AppConstants.inkColor],
                      ),
                      border: Border.all(
                        color: AppConstants.goldColor.withValues(alpha: 0.9),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppConstants.ink2Color.withValues(alpha: 0.50),
                          blurRadius: 26,
                          offset: const Offset(0, 12),
                        ),
                        BoxShadow(
                          color: AppConstants.inkColor.withValues(alpha: 0.40),
                          blurRadius: 20,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.add_rounded,
                      color: Colors.white,
                      size: 28,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Animated nav slot: icon springs/bounces inside the sliding pill zone,
  /// label accents below. Fully theme-aware.
  Widget _navSlot(AppColors col, bool isDark, int index, IconData icon,
      IconData activeIcon, String label) {
    final selected = widget.selectedIndex == index;
    final activeColor = isDark ? _lavender : col.ink;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onTap(index);
        },
        child: Column(
          children: [
            const SizedBox(height: 7),
            // Icon zone — the sliding pill and border comet pass behind it.
            SizedBox(
              height: 44,
              child: Center(
                child: AnimatedScale(
                  duration: const Duration(milliseconds: 380),
                  curve: Curves.easeOutBack,
                  scale: selected ? 1.12 : 1.0,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Icon(
                      selected ? activeIcon : icon,
                      key: ValueKey<bool>(selected),
                      size: 21,
                      color: selected
                          ? activeColor
                          : col.subtext.withValues(alpha: isDark ? 0.72 : 0.66),
                    ),
                  ),
                ),
              ),
            ),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(
                fontSize: 9,
                letterSpacing: 0.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected
                    ? activeColor
                    : col.subtext.withValues(alpha: isDark ? 0.55 : 0.60),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints the traveling comet on the capsule border.
///
/// Two glowing streaks orbit the rounded-rect path forever:
///  - primary: gold comet (bright warm core + soft gold glow),
///  - secondary: lavender companion, offset ahead, subtler.
/// Both follow the capsule curve exactly via PathMetrics.
class _DockBorderComet extends CustomPainter {
  final double t; // 0..1 loop progress
  final bool isDark;

  _DockBorderComet({required this.t, required this.isDark});

  @override
  void paint(Canvas canvas, Size size) {
    // Stroke rides exactly on the 1px hairline border.
    final rect = Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(34)));

    final metric = path.computeMetrics().single;
    final len = metric.length;

    // Sub-path [from, to] in px along the path, wrapping at the seam.
    Path seg(double from, double to) {
      final m = from % len;
      final span = to - from;
      final end = m + span;
      if (end <= len) return metric.extractPath(m, end);
      final p = metric.extractPath(m, len);
      p.addPath(metric.extractPath(0, end - len), Offset.zero);
      return p;
    }

    // ── Primary gold comet: 11% of the perimeter ──────────────────────
    final goldHead = (t * len) % len;
    final goldLen = len * 0.11;
    final goldPath = seg(goldHead - goldLen, goldHead);

    // Soft glow pass.
    canvas.drawPath(
      goldPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.0
        ..strokeCap = StrokeCap.round
        ..color = AppConstants.goldColor.withValues(alpha: isDark ? 0.55 : 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    // Bright core pass (fades in near the head — comet feel).
    canvas.drawPath(
      goldPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..shader = LinearGradient(
          colors: [
            AppConstants.goldColor.withValues(alpha: 0.15),
            const Color(0xFFFFE9A8).withValues(alpha: isDark ? 0.95 : 0.85),
          ],
        ).createShader(rect),
    );

    // ── Secondary lavender companion: 6%, half a loop ahead ───────────
    final lavHead = ((t + 0.5) * len) % len;
    final lavLen = len * 0.06;
    final lavPath = seg(lavHead - lavLen, lavHead);
    canvas.drawPath(
      lavPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..color = _lavenderComet.withValues(alpha: isDark ? 0.50 : 0.30)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawPath(
      lavPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round
        ..color = _lavenderComet.withValues(alpha: isDark ? 0.75 : 0.45),
    );
  }

  static const Color _lavenderComet = Color(0xFFE9DCFF);

  @override
  bool shouldRepaint(_DockBorderComet oldDelegate) =>
      oldDelegate.t != t || oldDelegate.isDark != isDark;
}
