import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../utils/app_theme.dart';
import '../utils/constants.dart';

/// Shabdika 3.0 — Floating Glass Dock (v3)
///
/// The bottom navigation, rebuilt as the popular floating rounded style:
///  - A capsule detached from the screen edges (floating with margins),
///    built from real glassmorphism: 28-level backdrop blur, translucent
///    fill, hairline border and a gold gradient hairline on the top edge.
///  - An ANIMATED MULTI-COLOR LINE that travels around the rounded border
///    forever — 1:1 with the web preview: ONE smooth comet (~19% of the
///    perimeter) fading transparent → violet → gold → white → transparent,
///    painted as a thin 2px crisp line over a soft blurred halo. Sliced
///    PathMetrics painting gives a true gradient along the capsule curve,
///    so the line is silky — never chunky. Colors/stops match the CSS
///    conic-gradient exactly and stay clearly visible in BOTH modes.
///  - A glowing pill indicator that SPRINGS between tabs (easeOutBack
///    overshoot) behind the active icon. The pill's left math accounts for
///    the wider Create-orb slot so Community/Profile highlight correctly.
///  - Icon micro-bounce + label accent on selection, haptic feedback.
///  - A raised Create orb (half outside the capsule) — deep brand-purple
///    glass coin with a gold ring, top gloss and a crisp white plus.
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

  bool _orbPressed = false;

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
          final orbLeft = _rowPad + slotW * 2 + (_orbSlot - 56) / 2;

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
                          // ANIMATED MULTI-COLOR BORDER LINE — a smooth
                          // violet→gold→white comet that travels around the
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
              // Deep brand-purple glass coin: ink gradient, gold ring, top
              // gloss and a crisp chunky white plus — premium and readable
              // in both dark and light mode.
              Positioned(
                left: orbLeft,
                top: _dockHeight / 2 - 28 - 15,
                width: 56,
                height: 56,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (_) => setState(() => _orbPressed = true),
                  onTapCancel: () => setState(() => _orbPressed = false),
                  onTapUp: (_) => setState(() => _orbPressed = false),
                  onTap: () {
                    HapticFeedback.lightImpact();
                    widget.onTap(2);
                  },
                  child: AnimatedScale(
                    duration: const Duration(milliseconds: 150),
                    curve: Curves.easeOut,
                    scale: _orbPressed ? 0.90 : 1.0,
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color(0xFF8B2FD6),
                            AppConstants.inkColor,
                            AppConstants.ink2Color,
                          ],
                          stops: [0.0, 0.55, 1.0],
                        ),
                        border: Border.all(
                          color: AppConstants.goldColor
                              .withValues(alpha: 0.95),
                          width: 1.6,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: AppConstants.goldColor
                                .withValues(alpha: isDark ? 0.40 : 0.32),
                            blurRadius: 20,
                            offset: const Offset(0, 8),
                          ),
                          BoxShadow(
                            color: AppConstants.inkColor
                                .withValues(alpha: isDark ? 0.45 : 0.30),
                            blurRadius: 16,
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
                                    Colors.white.withValues(alpha: 0.28),
                                    Colors.white.withValues(alpha: 0.0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          // Crisp chunky white plus (custom bars — sharper
                          // than a font glyph at this size).
                          const Center(
                            child: SizedBox(
                              width: 21,
                              height: 21,
                              child: _PlusGlyph(),
                            ),
                          ),
                        ],
                      ),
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

/// Shabdika 3.0 — crisp white plus glyph drawn from two rounded bars so it
/// stays sharp and chunky at orb size (font plus glyphs read too thin).
class _PlusGlyph extends StatelessWidget {
  const _PlusGlyph();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Center(
          child: Container(
            width: 21,
            height: 3.6,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
        Center(
          child: Container(
            width: 3.6,
            height: 21,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ],
    );
  }
}

/// Paints the traveling MULTI-COLOR comet on the capsule border — 1:1 with
/// the web preview (`.dock-ring` conic-gradient).
///
/// ONE comet occupying 68° of the 360° loop flies head-first around the
/// rounded-rect path forever. Its color profile is a single smooth ramp —
/// transparent → violet tail → gold middle → white head → transparent —
/// copied stop-for-stop from the CSS. Flutter has no path-length shader, so
/// the comet is painted in 44 tiny slices with interpolated colors: layer 1
/// is the blurred halo twin (CSS `.dock-ring-glow`), layer 2 the crisp thin
/// core line (CSS `.dock-ring`). The result is the silky preview line —
/// not a chunky multi-stroke blob.
class _DockBorderComet extends CustomPainter {
  final double t; // 0..1 loop progress
  final bool isDark;

  _DockBorderComet({required this.t, required this.isDark});

  // Palette — identical to the CSS `--sb-c-tail / --sb-c-mid / --sb-c-head`.
  static const Color _tailDark = Color(0xFFC4B5FD); // soft violet
  static const Color _tailLight = Color(0xFF7C3AED); // vivid violet on white
  static const Color _midDark = Color(0xFFE6C65A); // bright gold
  static const Color _midLight = Color(0xFFC4921A); // deep gold on white

  @override
  void paint(Canvas canvas, Size size) {
    // Stroke rides exactly on the 1px hairline border.
    final rect = Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(34)));

    final metric = path.computeMetrics().single;
    final len = metric.length;

    // Comet length = 68° of the 360° loop (same as the CSS gradient).
    final cometLen = len * 68 / 360;

    // At t = 0 the white head sits at the TOP-CENTER of the capsule —
    // exactly where the CSS conic ring starts at --sbAngle = 0.
    final start = (rect.width / 2 - 34) % len;
    final head = (start + t * len) % len;

    // Sub-path [from, to] in px along the path, wrapping at the seam.
    Path seg(double from, double to) {
      double m = from % len;
      if (m < 0) m += len; // Dart % is non-negative for positive len, safety net
      final end = m + (to - from);
      if (end <= len) return metric.extractPath(m, end);
      final p = metric.extractPath(m, len);
      p.addPath(metric.extractPath(0, end - len), Offset.zero);
      return p;
    }

    final tail = isDark ? _tailDark : _tailLight;
    final mid = isDark ? _midDark : _midLight;
    const headColor = Colors.white;

    // Gradient profile — copied from the CSS stops:
    // 0.0 transparent → 0.353 tail → 0.647 mid → 0.853 white → 1.0 transparent.
    Color ramp(double u) {
      if (u <= 0.353) {
        final k = (u / 0.353).clamp(0.0, 1.0).toDouble();
        return Color.lerp(tail.withValues(alpha: 0), tail, k)!;
      } else if (u <= 0.647) {
        final k = ((u - 0.353) / 0.294).clamp(0.0, 1.0).toDouble();
        return Color.lerp(tail, mid, k)!;
      } else if (u <= 0.853) {
        final k = ((u - 0.647) / 0.206).clamp(0.0, 1.0).toDouble();
        return Color.lerp(mid, headColor, k)!;
      }
      final k = ((u - 0.853) / 0.147).clamp(0.0, 1.0).toDouble();
      return Color.lerp(headColor, headColor.withValues(alpha: 0), k)!;
    }

    // Sliced painting = a smooth gradient along the path. 44 slices over
    // ~19% of the perimeter is ~4px per slice — visually seamless.
    const slices = 44;
    final sliceLen = cometLen / slices;

    void pass(double width, double blurSigma, double alphaScale) {
      for (int i = 0; i < slices; i++) {
        final u = (i + 0.5) / slices;
        final c = ramp(u);
        final a = c.a * alphaScale;
        if (a <= 0.004) continue;
        final from = head - cometLen + i * sliceLen;
        canvas.drawPath(
          seg(from - 0.6, from + sliceLen + 0.6),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..strokeCap = StrokeCap.butt
            ..color = c.withValues(alpha: a)
            ..maskFilter = blurSigma > 0
                ? MaskFilter.blur(BlurStyle.normal, blurSigma)
                : null,
        );
      }
    }

    // Layer 1 — soft halo (the CSS `.dock-ring-glow` twin) under everything.
    pass(isDark ? 7.0 : 7.6, 6.0, isDark ? 0.55 : 0.50);
    // Layer 2 — crisp thin core line (the CSS `.dock-ring`).
    pass(isDark ? 2.0 : 2.4, 0, 1.0);
  }

  @override
  bool shouldRepaint(_DockBorderComet oldDelegate) =>
      oldDelegate.t != t || oldDelegate.isDark != isDark;
}
