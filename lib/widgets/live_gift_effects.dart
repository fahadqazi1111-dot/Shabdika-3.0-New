// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE gift animations (TikTok-style)
//
// Pure-Flutter effects layered over the live room:
//   • Banner rail  — sliding "X sent 🌹 Rose to Y" capsules with the sender's
//     avatar and a combo chip (stacked, max 3)
//   • Burst effect — a full-screen celebration for EVERY gift, scaled by the
//     gift's coin tier: shockwave rings, a glowing hero gift and themed
//     particles (flower petals, hearts, butterflies, balloons, music notes,
//     sparkles, boom …), plus a "from SENDER to RECIPIENT" caption so the
//     whole room sees who gifted whom.
// Each gift's `animation` column drives the particle style.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../utils/constants.dart';
import 'user_avatar.dart';

/// One gift event to visualize.
class LiveGiftEvent {
  final String senderName;
  final String? senderImage;
  final String recipientName;
  final String emoji;
  final String giftName;
  final String? animation;
  final int coins;
  final int combo;

  const LiveGiftEvent({
    required this.senderName,
    this.senderImage,
    required this.recipientName,
    required this.emoji,
    required this.giftName,
    this.animation,
    this.coins = 0,
    this.combo = 1,
  });
}

class LiveGiftOverlay extends StatefulWidget {
  /// Distance (px) from the bottom edge where the banner rail starts — the
  /// room passes the height of its chat rail + input bar so banners never
  /// overlap the comments.
  final double? Function()? overlayPositionBuilder;
  const LiveGiftOverlay({super.key, this.overlayPositionBuilder});

  @override
  State<LiveGiftOverlay> createState() => LiveGiftOverlayState();
}

class LiveGiftOverlayState extends State<LiveGiftOverlay>
    with SingleTickerProviderStateMixin {
  final List<_BannerData> _banners = [];
  final List<_BurstData> _bursts = [];
  int _nextId = 0;

  static const _maxBanners = 3;
  static const _maxBursts = 2;
  static const _bannerLife = Duration(milliseconds: 3400);
  static const _burstLife = Duration(milliseconds: 2800);

  void show(LiveGiftEvent event) {
    setState(() {
      _banners.add(_BannerData(id: _nextId++, event: event));
      if (_banners.length > _maxBanners) {
        _banners.removeRange(0, _banners.length - _maxBanners);
      }
      // Every gift gets a burst — small gifts burst small, premium gifts
      // fill the screen. A rapid combo of the same gift re-triggers it with
      // an extra kick instead of stacking duplicates.
      _bursts.add(_BurstData(id: _nextId++, event: event));
      if (_bursts.length > _maxBursts) _bursts.removeAt(0);
    });
    // Schedule banner removal.
    final bannerId = _banners.last.id;
    Timer(_bannerLife, () {
      if (!mounted) return;
      setState(() => _banners.removeWhere((b) => b.id == bannerId));
    });
    final burstId = _bursts.last.id;
    Timer(_burstLife, () {
      if (!mounted) return;
      setState(() => _bursts.removeWhere((b) => b.id == burstId));
    });
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: true,
      child: Stack(
        children: [
          for (final burst in _bursts)
            _GiftBurst(key: ValueKey('burst-${burst.id}'), data: burst),
          Positioned(
            left: 12,
            bottom: widget.overlayPositionBuilder?.call() ?? 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final b in _banners)
                  _GiftBanner(key: ValueKey('banner-${b.id}'), data: b),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BannerData {
  final int id;
  final LiveGiftEvent event;
  const _BannerData({required this.id, required this.event});
}

class _BurstData {
  final int id;
  final LiveGiftEvent event;
  const _BurstData({required this.id, required this.event});
}

// ── Banner capsule ───────────────────────────────────────────────────────────

class _GiftBanner extends StatefulWidget {
  final _BannerData data;
  const _GiftBanner({super.key, required this.data});

  @override
  State<_GiftBanner> createState() => _GiftBannerState();
}

class _GiftBannerState extends State<_GiftBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 380))
    ..forward();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.data.event;
    final isCombo = e.combo > 1;
    return FadeTransition(
      opacity: CurvedAnimation(parent: _ctrl, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(-1, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic)),
        child: Container(
          margin: const EdgeInsets.only(top: 8, bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Colors.black.withValues(alpha: 0.62),
                const Color(0xFF6A0DAD).withValues(alpha: 0.55),
              ],
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
            ),
            borderRadius: BorderRadius.circular(26),
            border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.45), width: 1),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Sender avatar — makes it obvious who sent the gift.
              UserAvatar(name: e.senderName, imageUrl: e.senderImage, radius: 12),
              const SizedBox(width: 8),
              Flexible(
                child: RichText(
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  text: TextSpan(
                    style: GoogleFonts.dmSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                    children: [
                      TextSpan(text: e.senderName),
                      const TextSpan(
                          text: ' sent ',
                          style: TextStyle(fontWeight: FontWeight.w400)),
                      TextSpan(
                        text: '${e.giftName} ${e.emoji}',
                        style: const TextStyle(
                            color: AppConstants.goldColor,
                            fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(
                          text: ' to ',
                          style: TextStyle(fontWeight: FontWeight.w400)),
                      TextSpan(text: e.recipientName),
                    ],
                  ),
                ),
              ),
              // Count chip — always visible ("1x" for a single gift, "x4"
              // and up when the same gifter stacks a combo).
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: isCombo
                      ? AppConstants.goldColor.withValues(alpha: 0.95)
                      : AppConstants.goldColor.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'x${e.combo}',
                  style: GoogleFonts.dmSans(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: isCombo
                          ? const Color(0xFF3A2500)
                          : AppConstants.goldColor),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Full-screen celebration (EVERY gift, scaled by the coin tier) ────────────

class _GiftBurst extends StatefulWidget {
  final _BurstData data;
  const _GiftBurst({super.key, required this.data});

  @override
  State<_GiftBurst> createState() => _GiftBurstState();
}

class _GiftBurstState extends State<_GiftBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2800))
    ..forward();

  late final List<_Particle> _particles;
  late final math.Random _rnd = math.Random(widget.data.id);
  late final _BurstScale _scale;

  @override
  void initState() {
    super.initState();
    final kind = _kindFor(widget.data.event.animation, widget.data.event.emoji);
    _scale = _scaleFor(widget.data.event.coins);
    final count = _scale.particleCount(kind);
    _particles = List.generate(count, (i) {
      final angle = _rnd.nextDouble() * math.pi * 2;
      final speed = (70 + _rnd.nextDouble() * 190) * _scale.radius;
      return _Particle(
        dx: math.cos(angle) * speed,
        dy: math.sin(angle) * speed - 110 * _scale.radius,
        size: (13 + _rnd.nextDouble() * 20) * _scale.radius,
        rot: (_rnd.nextDouble() - 0.5) * 6,
        delay: _rnd.nextDouble() * 0.3,
        isCenterGlyph: i % 4 == 0,
      );
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.data.event;
    final kind = _kindFor(e.animation, e.emoji);
    final glyph = _glyphFor(kind, e.emoji);
    final heroSize = 62.0 * _scale.radius;
    final ringBase = 60.0 * _scale.radius;

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = _ctrl.value;
        return IgnorePointer(
          child: Stack(
            children: [
              // Shockwave rings expanding from the center.
              for (var r = 0; r < _scale.rings; r++)
                _ShockwaveRing(
                  t: ((t - r * 0.09) / 0.75).clamp(0.0, 1.0),
                  maxRadius: ringBase + r * 34 * _scale.radius,
                  color: r.isEven
                      ? AppConstants.goldColor
                      : const Color(0xFFB98AFB),
                ),
              // Particles flying out from the center.
              ..._particles.map((p) {
                final localT = ((t - p.delay) / 0.9).clamp(0.0, 1.0);
                final ease = Curves.easeOutCubic.transform(localT);
                final size = MediaQuery.of(context).size;
                return Positioned(
                  left: size.width / 2 + p.dx * ease,
                  top: size.height / 2 + p.dy * ease + 110 * ease * ease,
                  child: Opacity(
                    opacity: (1 - localT).clamp(0.0, 1.0),
                    child: Transform.rotate(
                      angle: p.rot * ease,
                      child: Text(
                        p.isCenterGlyph ? e.emoji : glyph,
                        style: TextStyle(fontSize: p.size),
                      ),
                    ),
                  ),
                );
              }),
              // Hero gift + who-gifted-whom caption at the center.
              if (t < 0.6)
                Center(
                  child: Transform.scale(
                    scale: Curves.elasticOut.transform((t / 0.35).clamp(0.0, 1.0)) *
                        (1 - ((t - 0.4) / 0.2).clamp(0.0, 1.0) * 0.3),
                    child: Opacity(
                      opacity: t < 0.42
                          ? 1
                          : (1 - (t - 0.42) / 0.18).clamp(0.0, 1.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: EdgeInsets.all(heroSize * 0.28),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.14),
                              boxShadow: [
                                BoxShadow(
                                  color: AppConstants.goldColor
                                      .withValues(alpha: 0.4),
                                  blurRadius: 36,
                                  spreadRadius: 6,
                                ),
                              ],
                            ),
                            child: Text(e.emoji,
                                style: TextStyle(fontSize: heroSize)),
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: AppConstants.goldColor
                                    .withValues(alpha: 0.4),
                                width: 1,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${e.giftName}  ·  ${e.coins} coins',
                                  style: GoogleFonts.dmSans(
                                    fontSize: 14.5 * _scale.radius
                                        .clamp(0.85, 1.15),
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'from ${e.senderName} to ${e.recipientName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 12.5 * _scale.radius
                                        .clamp(0.85, 1.15),
                                    fontWeight: FontWeight.w700,
                                    color: AppConstants.goldColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Expanding golden ring with a fading stroke.
class _ShockwaveRing extends StatelessWidget {
  final double t; // 0→1 progress
  final double maxRadius;
  final Color color;
  const _ShockwaveRing({
    required this.t,
    required this.maxRadius,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    if (t <= 0 || t >= 1) return const SizedBox.shrink();
    final ease = Curves.easeOutCubic.transform(t);
    return Center(
      child: Container(
        width: maxRadius * 2 * ease,
        height: maxRadius * 2 * ease,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: color.withValues(alpha: (1 - t) * 0.7),
            width: 2.5 * (1 - t) + 0.5,
          ),
        ),
      ),
    );
  }
}

/// Visual intensity tiers — small gifts stay subtle, big gifts fill the
/// screen with more particles and rings.
class _BurstScale {
  final double radius;
  final int rings;
  final int baseCount;
  const _BurstScale(this.radius, this.rings, this.baseCount);

  int particleCount(_GiftKind kind) {
    switch (kind) {
      case _GiftKind.boom:
        return (baseCount * 1.3).round();
      default:
        return baseCount;
    }
  }
}

_BurstScale _scaleFor(int coins) {
  if (coins >= 500) return const _BurstScale(1.5, 4, 30);
  if (coins >= 100) return const _BurstScale(1.25, 3, 26);
  if (coins >= 25) return const _BurstScale(1.1, 2, 22);
  return const _BurstScale(0.85, 1, 16);
}

class _Particle {
  final double dx;
  final double dy;
  final double size;
  final double rot;
  final double delay;
  final bool isCenterGlyph;
  const _Particle({
    required this.dx,
    required this.dy,
    required this.size,
    required this.rot,
    required this.delay,
    required this.isCenterGlyph,
  });
}

enum _GiftKind { flower, heart, butterfly, music, balloon, twinkle, boom, generic }

String _glyphFor(_GiftKind kind, String emoji) {
  switch (kind) {
    case _GiftKind.flower:
      return '🌸';
    case _GiftKind.heart:
      return '💖';
    case _GiftKind.butterfly:
      return '🦋';
    case _GiftKind.music:
      return '🎵';
    case _GiftKind.balloon:
      return '🎈';
    case _GiftKind.twinkle:
      return '✨';
    case _GiftKind.boom:
      return '💥';
    case _GiftKind.generic:
      return emoji;
  }
}

_GiftKind _kindFor(String? animation, String emoji) {
  switch (animation) {
    case 'flower':
      return _GiftKind.flower;
    case 'heart':
      return _GiftKind.heart;
    case 'butterfly':
      return _GiftKind.butterfly;
    case 'music':
      return _GiftKind.music;
    case 'balloon':
      return _GiftKind.balloon;
    case 'twinkle':
    case 'crown':
    case 'sparkle':
    case 'star':
      return _GiftKind.twinkle;
    case 'boom':
    case 'clap':
    case 'wow':
    case 'thumbsup':
    case 'fireworks':
    case 'rocket':
      return _GiftKind.boom;
    default:
      if (emoji.contains('🌹') ||
          emoji.contains('💐') ||
          emoji.contains('🌷')) {
        return _GiftKind.flower;
      }
      if (emoji.contains('❤') || emoji.contains('💖') || emoji.contains('💕')) {
        return _GiftKind.heart;
      }
      if (emoji.contains('🦋')) return _GiftKind.butterfly;
      if (emoji.contains('🎵') || emoji.contains('🎸')) return _GiftKind.music;
      if (emoji.contains('🎈')) return _GiftKind.balloon;
      if (emoji.contains('⭐') || emoji.contains('✨')) return _GiftKind.twinkle;
      if (emoji.contains('💥') || emoji.contains('🎆')) return _GiftKind.boom;
      return _GiftKind.generic;
  }
}
