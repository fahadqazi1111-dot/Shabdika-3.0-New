import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/award_certificate.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Template-driven award certificate renderer.
///
/// Draws any `certificate_templates.config` recipe:
///   paper (light/dark) → frame style → header band → watermark →
///   body (presented to / name / category pill / month & points / note) →
///   footer (awarded on + certificate id | seal | Team Shabdika).
///
/// ALL WORDING IS ENGLISH ONLY by design.
/// Every size is proportional (u = width / 100) so the same widget works as a
/// full-screen certificate and as a small admin preview thumbnail.
/// ─────────────────────────────────────────────────────────────────────────

class AwardCertificateView extends StatelessWidget {
  final AwardCertificate certificate;
  final GlobalKey? captureKey;

  const AwardCertificateView({super.key, required this.certificate, this.captureKey});

  @override
  Widget build(BuildContext context) {
    final c = certificate.templateConfig;
    return RepaintBoundary(
      key: captureKey,
      child: AspectRatio(
        aspectRatio: 1.22 / 1,
        child: LayoutBuilder(builder: (context, box) {
          final u = box.maxWidth / 100;
          return Container(
            width: box.maxWidth,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [c.paperTop, c.paperBottom],
              ),
            ),
            child: Stack(
              children: [
                _FrameLayer(config: c, u: u),
                _CornerOrnaments(config: c, u: u),
                Center(child: _Watermark(config: c, u: u)),
                _PaperFinish(config: c, u: u),
                Column(
                  children: [
                    _HeaderBand(config: c, u: u),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8.5 * u),
                        child: _BodySection(certificate: certificate, u: u),
                      ),
                    ),
                    _FooterSection(certificate: certificate, u: u),
                  ],
                ),
              ],
            ),
          );
        }),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Header band
// ═══════════════════════════════════════════════════════════════════════

class _HeaderBand extends StatelessWidget {
  final CertificateTemplateConfig config;
  final double u;
  const _HeaderBand({required this.config, required this.u});

  @override
  Widget build(BuildContext context) {
    final c = config;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(4 * u, 1.6 * u, 4 * u, 1.2 * u),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.headerTop, c.headerBottom],
        ),
        border: Border(bottom: BorderSide(color: c.accent, width: math.max(1.4, 0.4 * u))),
      ),
      child: Stack(
        children: [
          // diagonal metallic sheen over the header band
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white.withValues(alpha: .10),
                      Colors.transparent,
                      Colors.white.withValues(alpha: .05),
                    ],
                    stops: const [0, .55, 1],
                  ),
                ),
              ),
            ),
          ),
          Column(
            children: [
              Center(child: _LogoMedallion(size: 5.3 * u, accent: c.accent)),
              SizedBox(height: 0.8 * u),
              Text('SHABDIKA',
                  style: GoogleFonts.cinzel(
                      fontSize: 1.8 * u,
                      letterSpacing: 3.2 * u * 0.35,
                      fontWeight: FontWeight.w700,
                      color: Colors.white)),
              SizedBox(height: 0.6 * u),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text('CERTIFICATE',
                        style: GoogleFonts.playfairDisplay(
                            fontSize: 4.0 * u,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.1 * u,
                            color: Colors.white)),
                    SizedBox(width: 1.4 * u),
                    Text('of',
                        style: GoogleFonts.playfairDisplay(
                            fontSize: 2.2 * u, fontStyle: FontStyle.italic, color: Colors.white70)),
                    SizedBox(width: 1.4 * u),
                    Text('AWARD',
                        style: GoogleFonts.cinzel(
                            fontSize: 3.5 * u,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.2 * u,
                            color: c.accent)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// Real app-logo medallion + paper finishing
// ═══════════════════════════════════════════════════════════════════

/// The real Shabdika app logo (assets/images/logo.jpeg) inside a
/// gold-ringed medallion with a soft glow — used in the header band.
class _LogoMedallion extends StatelessWidget {
  final double size;
  final Color accent;
  const _LogoMedallion({required this.size, required this.accent});

  @override
  Widget build(BuildContext context) {
    final ring = size * 0.075;
    final gap = size * 0.075;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .94),
        borderRadius: BorderRadius.circular(size * 0.30),
        border: Border.all(color: accent, width: ring),
        boxShadow: [
          BoxShadow(color: accent.withValues(alpha: .38), blurRadius: size * 0.38),
          BoxShadow(
              color: Colors.black.withValues(alpha: .22),
              blurRadius: size * 0.18,
              offset: Offset(0, size * 0.06)),
        ],
      ),
      padding: EdgeInsets.all(ring + gap),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.16),
        child: Image.asset('assets/images/logo.jpeg', fit: BoxFit.cover),
      ),
    );
  }
}

/// Premium paper finishing: soft edge vignette + top-left light sheen.
class _PaperFinish extends StatelessWidget {
  final CertificateTemplateConfig config;
  final double u;
  const _PaperFinish({required this.config, required this.u});

  @override
  Widget build(BuildContext context) {
    final c = config;
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    radius: 1.15,
                    center: const Alignment(0, -0.1),
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: c.dark ? .30 : .07),
                    ],
                    stops: const [0.60, 1],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.center,
                    colors: [
                      Colors.white.withValues(alpha: c.dark ? .06 : .22),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Body
// ═══════════════════════════════════════════════════════════════════════

class _BodySection extends StatelessWidget {
  final AwardCertificate certificate;
  final double u;
  const _BodySection({required this.certificate, required this.u});

  @override
  Widget build(BuildContext context) {
    final c = certificate.templateConfig;
    final handle = (certificate.username ?? '').trim();
    final winnerName = certificate.winnerName.trim();
    final winner = winnerName.isEmpty || winnerName.toLowerCase() == 'writer'
        ? (handle.startsWith('@') ? handle : '@$handle')
        : winnerName;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('This certificate is proudly presented to',
            style: GoogleFonts.dmSans(fontSize: 2.5 * u, letterSpacing: .3, color: c.textColor)),
        SizedBox(height: 1.0 * u),
        Text(
          winner,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: GoogleFonts.greatVibes(fontSize: 5.0 * u, height: 1.25, color: c.nameColor),
        ),
        SizedBox(height: 0.7 * u),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Line(color: c.accent, width: 9 * u),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 1.6 * u),
              child: Icon(Icons.auto_stories_rounded, size: 2.6 * u, color: c.accent),
            ),
            _Line(color: c.accent, width: 9 * u),
          ],
        ),
        SizedBox(height: 1.0 * u),
        Container(
          padding: EdgeInsets.symmetric(horizontal: 3.4 * u, vertical: 1.05 * u),
          decoration: BoxDecoration(
            color: c.pillBg,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: c.pillBorder, width: math.max(0.8, 0.3 * u)),
          ),
          child: Text(
            certificate.categoryLabel.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.cinzel(
                fontSize: 2.6 * u,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w700,
                color: c.titleColor),
          ),
        ),
        SizedBox(height: 1.0 * u),
        Text('for outstanding contribution to the Shabdika community',
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(fontSize: 2.45 * u, height: 1.35, color: c.textColor)),
        SizedBox(height: 0.7 * u),
        Text(certificate.monthLabel,
            style: GoogleFonts.playfairDisplay(
                fontSize: 2.6 * u,
                fontWeight: FontWeight.w700,
                fontStyle: FontStyle.italic,
                color: c.titleColor)),
        if (certificate.points != null) ...[
          SizedBox(height: 0.9 * u),
          Container(
            padding: EdgeInsets.symmetric(horizontal: 2.6 * u, vertical: 0.7 * u),
            decoration: BoxDecoration(
              color: c.accent.withValues(alpha: .14),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text('+${certificate.points} Points',
                style: GoogleFonts.dmSans(
                    fontSize: 2.3 * u, fontWeight: FontWeight.w800, color: c.titleColor)),
          ),
        ],
        if (certificate.note != null && certificate.note!.isNotEmpty) ...[
          SizedBox(height: 1.1 * u),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 3 * u),
            child: Text('"${certificate.note!}"',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: GoogleFonts.playfairDisplay(
                    fontStyle: FontStyle.italic,
                    fontSize: 2.2 * u,
                    height: 1.35,
                    color: c.textColor)),
          ),
        ],
      ],
    );
  }
}

class _Line extends StatelessWidget {
  final Color color;
  final double width;
  const _Line({required this.color, required this.width});

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: 1,
        decoration: BoxDecoration(
          gradient: LinearGradient(
              colors: [color.withValues(alpha: 0), color, color.withValues(alpha: 0)]),
        ),
      );
}

// ═══════════════════════════════════════════════════════════════════════
// Footer: awarded on + id | seal | signature
// ═══════════════════════════════════════════════════════════════════════

class _FooterSection extends StatelessWidget {
  final AwardCertificate certificate;
  final double u;
  const _FooterSection({required this.certificate, required this.u});

  @override
  Widget build(BuildContext context) {
    final c = certificate.templateConfig;
    final issued = certificate.createdAt ?? certificate.month;
    final two = (int v) => v.toString().padLeft(2, '0');
    const shortMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final dateLabel = '${two(issued.day)} ${shortMonths[issued.month - 1]} ${issued.year}';

    return Padding(
      padding: EdgeInsets.fromLTRB(6.5 * u, 0, 6.5 * u, 2.6 * u),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('AWARDED ON',
                    style: GoogleFonts.dmSans(
                        fontSize: 1.7 * u,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        color: c.accent)),
                SizedBox(height: 0.55 * u),
                Text(dateLabel,
                    style: GoogleFonts.dmSans(
                        fontSize: 2.35 * u, fontWeight: FontWeight.w800, color: c.titleColor)),
                SizedBox(height: 1.1 * u),
                Text('CERTIFICATE ID',
                    style: GoogleFonts.dmSans(
                        fontSize: 1.7 * u,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        color: c.accent)),
                SizedBox(height: 0.35 * u),
                Text(certificate.certificateCode,
                    style: GoogleFonts.dmSans(
                        fontSize: 2.2 * u,
                        fontWeight: FontWeight.w700,
                        letterSpacing: .4,
                        color: c.textColor)),
              ],
            ),
          ),
          SizedBox(
            width: 15 * u,
            child: Center(child: _Seal(config: c, size: 13.2 * u)),
          ),
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                SizedBox(height: 2.4 * u),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('Team Shabdika',
                      style: GoogleFonts.greatVibes(fontSize: 3.7 * u, color: c.titleColor)),
                ),
                SizedBox(height: 0.5 * u),
                Container(height: math.max(1, 0.25 * u), width: 13 * u, color: c.accent.withValues(alpha: .7)),
                SizedBox(height: 0.5 * u),
                Text('OFFICIAL SEAL',
                    style: GoogleFonts.dmSans(
                        fontSize: 1.7 * u,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        color: c.accent)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Frame styles: double | lace | columns | deco | ribbon
// ═══════════════════════════════════════════════════════════════════════

class _FrameLayer extends StatelessWidget {
  final CertificateTemplateConfig config;
  final double u;
  const _FrameLayer({required this.config, required this.u});

  @override
  Widget build(BuildContext context) {
    final c = config;
    switch (c.frame) {
      case 'columns':
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(2.6 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent.withValues(alpha: .55), width: math.max(1, .3 * u)),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            Positioned(left: 0.9 * u, top: 3.6 * u, bottom: 3.6 * u, width: 0.85 * u,
                child: Container(color: c.accent.withValues(alpha: .8))),
            Positioned(right: 0.9 * u, top: 3.6 * u, bottom: 3.6 * u, width: 0.85 * u,
                child: Container(color: c.accent.withValues(alpha: .8))),
          ],
        );
      case 'deco':
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(2.3 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent.withValues(alpha: .45), width: math.max(0.8, .25 * u)),
                  ),
                ),
              ),
            ),
            Positioned(left: 5 * u, right: 5 * u, top: 1.15 * u, height: math.max(1.4, .5 * u),
                child: Container(color: c.accent)),
            Positioned(left: 5 * u, right: 5 * u, bottom: 1.15 * u, height: math.max(1.4, .5 * u),
                child: Container(color: c.accent)),
            Positioned(
              left: 3.4 * u,
              top: 0,
              bottom: 0,
              child: Center(child: _diamond(c, 1.2 * u)),
            ),
            Positioned(
              right: 3.4 * u,
              top: 0,
              bottom: 0,
              child: Center(child: _diamond(c, 1.2 * u)),
            ),
          ],
        );
      case 'ribbon':
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(2.6 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent.withValues(alpha: .5), width: math.max(1, .35 * u)),
                    borderRadius: BorderRadius.circular(2.5 * u),
                  ),
                ),
              ),
            ),
            Positioned(left: 6.5 * u, right: 6.5 * u, top: 1.4 * u, height: math.max(1.6, .6 * u),
                child: Container(color: c.accent.withValues(alpha: .85))),
            Positioned(left: 6.5 * u, right: 6.5 * u, bottom: 1.4 * u, height: math.max(1.6, .6 * u),
                child: Container(color: c.accent.withValues(alpha: .85))),
          ],
        );
      case 'lace':
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(2.2 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent.withValues(alpha: .75), width: math.max(1.2, .45 * u)),
                    borderRadius: BorderRadius.circular(1.5 * u),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(3.1 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent.withValues(alpha: .4), width: math.max(0.8, .25 * u)),
                    borderRadius: BorderRadius.circular(1 * u),
                  ),
                ),
              ),
            ),
            ..._laceDots(c, u),
          ],
        );
      case 'double':
      default:
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(2.3 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent, width: math.max(1.6, .55 * u)),
                    borderRadius: BorderRadius.circular(1.2 * u),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(3.4 * u),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent.withValues(alpha: .5), width: math.max(0.8, .25 * u)),
                    borderRadius: BorderRadius.circular(0.8 * u),
                  ),
                ),
              ),
            ),
          ],
        );
    }
  }

  Widget _diamond(CertificateTemplateConfig c, double s) => Transform.rotate(
        angle: 0.785398,
        child: Container(width: s, height: s, color: c.accent.withValues(alpha: .85)),
      );

  List<Widget> _laceDots(CertificateTemplateConfig c, double u) {
    final d = math.max(1.6, .5 * u);
    final dot = Container(
        width: d, height: d, decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle));
    final dots = <Widget>[];
    const n = 16;
    for (var i = 0; i <= n; i++) {
      final t = i / n;
      final left = 2.2 * u + t * (100 - 4.4) * u;
      final maxLeft = 100 * u - d;
      dots.add(Positioned(left: math.min(left, maxLeft), top: 2.2 * u - d / 2, child: dot));
      dots.add(Positioned(
          left: math.min(left, maxLeft),
          bottom: 2.2 * u - d / 2,
          child: Container(
              width: d,
              height: d,
              decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle))));
    }
    const m = 9;
    for (var i = 1; i < m; i++) {
      final t = i / m;
      final top = 2.2 * u + t * (100 / 1.22 - 4.4) * u;
      final maxTop = 100 / 1.22 * u - d;
      dots.add(Positioned(left: 2.2 * u - d / 2, top: math.min(top, maxTop), child: dot));
      dots.add(Positioned(
          right: 2.2 * u - d / 2,
          top: math.min(top, maxTop),
          child: Container(
              width: d,
              height: d,
              decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle))));
    }
    return dots;
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Corner ornaments: flourish | leaf | diamond | swirl | none
// ═══════════════════════════════════════════════════════════════════════

class _CornerOrnaments extends StatelessWidget {
  final CertificateTemplateConfig config;
  final double u;
  const _CornerOrnaments({required this.config, required this.u});

  @override
  Widget build(BuildContext context) {
    if (config.corners == 'none') return const SizedBox.shrink();
    final c = config;
    Widget ornament(bool flipX, bool flipY) {
      Widget core;
      switch (c.corners) {
        case 'leaf':
          core = Icon(Icons.spa_rounded, size: 3.6 * u, color: c.accent.withValues(alpha: .8));
          break;
        case 'diamond':
          core = Transform.rotate(
            angle: 0.785398,
            child: Container(width: 2 * u, height: 2 * u, color: c.accent.withValues(alpha: .8)),
          );
          break;
        case 'swirl':
          core = Icon(Icons.all_inclusive_rounded, size: 3.8 * u, color: c.accent.withValues(alpha: .8));
          break;
        case 'flourish':
        default:
          core = Icon(Icons.auto_awesome_rounded, size: 3.4 * u, color: c.accent.withValues(alpha: .85));
      }
      return Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(flipX ? -1 : 1, flipY ? -1 : 1, 1),
        child: core,
      );
    }

    return Stack(
      children: [
        Positioned(top: 0.7 * u, left: 0.7 * u, child: ornament(false, false)),
        Positioned(top: 0.7 * u, right: 0.7 * u, child: ornament(true, false)),
        Positioned(bottom: 0.7 * u, left: 0.7 * u, child: ornament(false, true)),
        Positioned(bottom: 0.7 * u, right: 0.7 * u, child: ornament(true, true)),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Watermark + seal
// ═══════════════════════════════════════════════════════════════════════

class _Watermark extends StatelessWidget {
  final CertificateTemplateConfig config;
  final double u;
  const _Watermark({required this.config, required this.u});

  @override
  Widget build(BuildContext context) {
    final c = config;
    IconData icon;
    switch (c.watermark) {
      case 'laurel':
      case 'trophy':
        icon = Icons.emoji_events_rounded;
        break;
      case 'quill':
        icon = Icons.history_edu_rounded;
        break;
      case 'star':
        icon = Icons.star_rounded;
        break;
      case 'feather':
      default:
        icon = Icons.auto_stories_rounded;
    }
    return Icon(icon, size: 42 * u, color: c.accent.withValues(alpha: c.dark ? .07 : .09));
  }
}

class _Seal extends StatelessWidget {
  final CertificateTemplateConfig config;
  final double size;
  const _Seal({required this.config, required this.size});

  @override
  Widget build(BuildContext context) {
    final c = config;

    return SizedBox(
      width: size,
      height: size * 1.12,
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          Positioned(
            bottom: 0,
            child: Row(
              children: [
                Transform.rotate(
                  angle: -0.16,
                  child: Container(width: size * 0.22, height: size * 0.34, color: c.accentSoft),
                ),
                SizedBox(width: size * 0.08),
                Transform.rotate(
                  angle: 0.16,
                  child: Container(width: size * 0.22, height: size * 0.34, color: c.accentSoft),
                ),
              ],
            ),
          ),
          Container(
            width: size * 0.82,
            height: size * 0.82,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c.dark ? Colors.white.withValues(alpha: .10) : Colors.white.withValues(alpha: .75),
              border: Border.all(color: c.accent, width: math.max(1.2, size * 0.055)),
              boxShadow: [BoxShadow(color: c.accent.withValues(alpha: .35), blurRadius: size * 0.12)],
            ),
            child: Center(
              // the REAL Shabdika app logo as the official seal mark
              child: Container(
                width: size * 0.56,
                height: size * 0.56,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(size * 0.56 * 0.26),
                  border: Border.all(color: c.accent.withValues(alpha: .55), width: 1),
                ),
                padding: EdgeInsets.all(size * 0.03),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(size * 0.56 * 0.18),
                  child: Image.asset('assets/images/logo.jpeg', fit: BoxFit.cover),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
