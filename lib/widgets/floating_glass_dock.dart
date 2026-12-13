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
///  - An ANIMATED MULTI-COLOR LINE (white → gold → purple comet) that
///    travels around the rounded border forever — drawn with a
///    PathMetrics-based CustomPainter so it follows the capsule curve.
///    Tuned to stay clearly visible in BOTH dark and light mode.
///  - A glowing pill indicator that SPRINGS between tabs (easeOutBack
///    overshoot) behind the active icon. The pill's left math accounts for
///    the wider Create-orb slot so Community/Profile highlight correctly.
///  - Icon micro-bounce + label accent on selection, haptic feedback.
///  - A raised Create orb (half outside the capsule) — polished gold coin
///    with a gloss highlight and a dark ink plus, readable in both modes.
///  - A soft floating shadow under the whole capsule.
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
                              : col.ink.withValues(alpha: 0.14),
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
                          // ANIMATED MULTI-COLOR BORDER LINE — a glowing
                          // white→gold→purple comet that travels around the
                          // rounded capsule forever, visible in both modes.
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
                          // NOTE: slots 2 & 3 sit AFTER the 62px Create-orb
                          // spacer in the Row, so the pill must skip over it
                          // — otherwise Community/Profile never highlight
                          // correctly.
                          if (p != null)
                            AnimatedPositioned(
                              duration: const Duration(milliseconds: 380),
                              curve: Curves.easeOutBack,
                              left: _rowPad +
                                  slotW * p +
                                  (p >= 2 ? _orbSlot : 0.0) +
                                  6,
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
              // Polished gold "coin": warm gold gradient, gloss highlight on
              // the top half, thin white rim and a deep-ink plus icon so it
              // pops in both dark and light mode.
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
                        colors: [
                          Color(0xFFF6E08A),
                          AppConstants.goldColor,
                          Color(0xFFB8912C),
                        ],
                        stops: [0.0, 0.52, 1.0],
                      ),
                      border: Border.all(
                        color: Colors.white
                            .withValues(alpha: isDark ? 0.85 : 0.95),
                        width: 1.4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppConstants.goldColor
                              .withValues(alpha: isDark ? 0.45 : 0.40),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: isDark ? 0.35 : 0.18),
                          blurRadius: 14,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Stack(
                      children: [
                        // Gloss highlight across the top half of the coin.
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.white.withValues(alpha: 0.42),
                                  Colors.white.withValues(alpha: 0.0),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Center(
                          child: Icon(
                            Icons.add_rounded,
                            color: AppConstants.ink2Color,
                            size: 28,
                          ),
                        ),
                      ],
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

/// Paints the traveling MULTI-COLOR comet on the capsule border.
///
/// One comet with three colored segments flies head-first around the
/// rounded-rect path forever: a purple tail → gold middle → bright white
/// head, over a shared soft gold halo. A slimmer purple companion streak
/// runs half a loop ahead. All segments follow the capsule curve exactly
/// via PathMetrics. Alphas/widths are boosted in LIGHT mode so the line
/// stays clearly visible on the bright glass.
class _DockBorderComet extends CustomPainter {
  final double t; // 0..1 loop progress
  final bool isDark;

  _DockBorderComet({required this.t, required this.isDark});

  // Palette — yellow (gold), purple and white, per the design request.
  static const Color _purpleDark = Color(0xFFC4B5FD); // soft violet, dark bg
  static const Color _purpleLight = Color(0xFF8B5CF6); // saturated violet
  static const Color _gold = Color(0xFFD4AF37);
  static const Color _goldLight = Color(0xFFC9992E); // deeper gold on white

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

    // ── Primary multi-color comet: 14% of the perimeter ─────────────────
    final head = (t * len) % len;
    final cometLen = len * 0.14;
    final comet = seg(head - cometLen, head);

    // Shared soft halo under the whole comet (gold) — makes every segment
    // (including the white head) readable on the bright light-mode glass.
    canvas.drawPath(
      comet,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDark ? 5.0 : 5.5
        ..strokeCap = StrokeCap.round
        ..color = (isDark ? _gold : _goldLight)
            .withValues(alpha: isDark ? 0.55 : 0.50)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );

    // Purple tail (back 45% of the comet).
    canvas.drawPath(
      seg(head - cometLen, head - cometLen * 0.55),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDark ? 3.0 : 3.2
        ..strokeCap = StrokeCap.round
        ..color = (isDark ? _purpleDark : _purpleLight)
            .withValues(alpha: isDark ? 0.90 : 1.0)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );

    // Gold middle (brighter #E6C65A on dark, deep #C9992E on light).
    canvas.drawPath(
      seg(head - cometLen * 0.62, head - cometLen * 0.20),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDark ? 2.6 : 2.8
        ..strokeCap = StrokeCap.round
        ..color = (isDark ? const Color(0xFFE6C65A) : _goldLight)
            .withValues(alpha: 1.0)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
    );

    // Bright white head.
    canvas.drawPath(
      seg(head - cometLen * 0.26, head),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDark ? 2.2 : 2.4
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 1.0)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1),
    );

    // ── Companion purple streak: 5%, half a loop ahead ──────────────────
    final compHead = ((t + 0.5) * len) % len;
    final compLen = len * 0.05;
    final compPath = seg(compHead - compLen, compHead);
    canvas.drawPath(
      compPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round
        ..color = (isDark ? _purpleDark : _purpleLight)
            .withValues(alpha: isDark ? 0.50 : 0.42)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawPath(
      compPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round
        ..color = (isDark ? _purpleDark : _purpleLight)
            .withValues(alpha: isDark ? 0.85 : 0.68),
    );
  }

  @override
  bool shouldRepaint(_DockBorderComet oldDelegate) =>
      oldDelegate.t != t || oldDelegate.isDark != isDark;
}
