// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE gift animations (TikTok-style)
//
// Pure-Flutter effects layered over the live video:
//   • Banner rail  — sliding "X sent 🌹 Rose to Y" capsules (stacked, max 2)
//   • Burst effect — full-screen emoji burst for premium gifts (≥ 25 coins)
// Each gift's `animation` column drives the particle style (flower petals,
// hearts, butterflies, balloons, music notes, sparkles, boom …).
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../utils/constants.dart';

/// One gift event to visualize.
class LiveGiftEvent {
  final String senderName;
  final String recipientName;
  final String emoji;
  final String giftName;
  final String? animation;
  final int coins;
  final int combo;

  const LiveGiftEvent({
    required this.senderName,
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

  static const _maxBanners = 2;
  static const _bannerLife = Duration(milliseconds: 3400);
  static const _burstLife = Duration(milliseconds: 2600);

  void show(LiveGiftEvent event) {
    setState(() {
      _banners.add(_BannerData(id: _nextId++, event: event));
      if (_banners.length > _maxBanners) {
        _banners.removeRange(0, _banners.length - _maxBanners);
      }
      if (event.coins >= 25) {
        _bursts.add(_BurstData(id: _nextId++, event: event));
        if (_bursts.length > 2) _bursts.removeAt(0);
      }
    });
    // Schedule banner removal.
    final bannerId = _banners.last.id;
    Timer(_bannerLife, () {
      if (!mounted) return;
      setState(() => _banners.removeWhere((b) => b.id == bannerId));
    });
    if (event.coins >= 25) {
      final burstId = _bursts.last.id;
      Timer(_burstLife, () {
        if (!mounted) return;
        setState(() => _bursts.removeWhere((b) => b.id == burstId));
      });
    }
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
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Colors.black.withValues(alpha: 0.55),
                const Color(0xFF6A0DAD).withValues(alpha: 0.45),
              ],
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
                color: AppConstants.goldColor.withValues(alpha: 0.35), width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.favorite_rounded,
                  color: Color(0xFFFF5E8A), size: 16),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '${e.senderName} sent ${e.giftName} ${e.emoji} to ${e.recipientName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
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
                      ? AppConstants.goldColor.withValues(alpha: 0.9)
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
              const SizedBox(width: 10),
              Text(e.emoji, style: const TextStyle(fontSize: 18)),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Full-screen burst (premium gifts) ────────────────────────────────────────

class _GiftBurst extends StatefulWidget {
  final _BurstData data;
  const _GiftBurst({super.key, required this.data});

  @override
  State<_GiftBurst> createState() => _GiftBurstState();
}

class _GiftBurstState extends State<_GiftBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2600))
    ..forward();

  late final List<_Particle> _particles;
  late final math.Random _rnd = math.Random(widget.data.id);

  @override
  void initState() {
    super.initState();
    final kind = _kindFor(widget.data.event.animation, widget.data.event.emoji);
    _particles = List.generate(kind == _GiftKind.boom ? 26 : 20, (i) {
      final angle = _rnd.nextDouble() * math.pi * 2;
      final speed = 90 + _rnd.nextDouble() * 210;
      return _Particle(
        dx: math.cos(angle) * speed,
        dy: math.sin(angle) * speed - 120,
        size: 16 + _rnd.nextDouble() * 22,
        rot: (_rnd.nextDouble() - 0.5) * 6,
        delay: _rnd.nextDouble() * 0.25,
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
    final glyph = kind == _GiftKind.flower
        ? '🌸'
        : kind == _GiftKind.heart
            ? '💖'
            : kind == _GiftKind.butterfly
                ? '🦋'
                : kind == _GiftKind.music
                    ? '🎵'
                    : kind == _GiftKind.balloon
                        ? '🎈'
                        : kind == _GiftKind.twinkle
                            ? '✨'
                            : kind == _GiftKind.boom
                                ? '💥'
                                : e.emoji;

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = _ctrl.value;
        return IgnorePointer(
          child: Stack(
            children: [
              // Particles flying out from the center.
              ..._particles.map((p) {
                final localT = ((t - p.delay) / 0.9).clamp(0.0, 1.0);
                final ease = Curves.easeOutCubic.transform(localT);
                final size = MediaQuery.of(context).size;
                return Positioned(
                  left: size.width / 2 + p.dx * ease,
                  top: size.height / 2 + p.dy * ease + 120 * ease * ease,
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
              // Hero gift scale-in at the center.
              if (t < 0.55)
                Center(
                  child: Transform.scale(
                    scale: Curves.elasticOut.transform((t / 0.35).clamp(0.0, 1.0)) *
                        (1 - (t / 0.55).clamp(0.0, 1.0) * 0.25),
                    child: Opacity(
                      opacity: t < 0.4 ? 1 : (1 - (t - 0.4) / 0.15).clamp(0.0, 1.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.14),
                              boxShadow: [
                                BoxShadow(
                                  color: AppConstants.goldColor
                                      .withValues(alpha: 0.35),
                                  blurRadius: 40,
                                  spreadRadius: 6,
                                ),
                              ],
                            ),
                            child: Text(e.emoji,
                                style: const TextStyle(fontSize: 76)),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '${e.giftName}  ·  ${e.coins} coins',
                            style: GoogleFonts.dmSans(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              shadows: const [
                                Shadow(color: Colors.black54, blurRadius: 8)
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
      return _GiftKind.twinkle;
    case 'boom':
    case 'clap':
    case 'wow':
    case 'thumbsup':
      return _GiftKind.boom;
    default:
      if (emoji.contains('🌹') || emoji.contains('💐') || emoji.contains('🌷')) {
        return _GiftKind.flower;
      }
      if (emoji.contains('❤') || emoji.contains('💖') || emoji.contains('💕')) {
        return _GiftKind.heart;
      }
      return _GiftKind.generic;
  }
}
