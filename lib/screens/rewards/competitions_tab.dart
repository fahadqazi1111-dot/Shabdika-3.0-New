// ignore_for_file: deprecated_member_use

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/award_certificate.dart';
import '../../services/auth_service.dart';
import '../../services/rewards_service.dart';
import '../../screens/certificate/award_certificate_viewer_screen.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/skeleton_loading.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — "Competitions & Certificates" tab.
///
/// Public workflow (PRD §4.2):
///   Rewards > Competitions & Certificates > browse/search competitions
///   > open a competition > see winners & positions
///   > tap a winner > certificate preview + Download Certificate.
///
/// Winners linked to the signed-in user also appear under "My Certificates".
/// ─────────────────────────────────────────────────────────────────────────

class CompetitionsTab extends StatefulWidget {
  const CompetitionsTab({super.key});

  @override
  State<CompetitionsTab> createState() => _CompetitionsTabState();
}

class _CompetitionsTabState extends State<CompetitionsTab>
    with AutomaticKeepAliveClientMixin {
  final RewardsService _rewards = RewardsService.instance;
  final TextEditingController _searchCtrl = TextEditingController();

  List<Competition> _competitions = [];
  List<Competition> _filtered = [];
  List<MyCertificate> _myCertificates = [];
  List<AwardCertificate> _myAwardCertificates = [];
  bool _loading = true;
  String _query = '';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      _rewards.getCompetitions(publishedOnly: true),
      _loadMyCertificates(),
      _loadMyAwardCertificates(),
    ]);
    if (!mounted) return;
    setState(() {
      _competitions = results[0] as List<Competition>;
      _myCertificates = results[1] as List<MyCertificate>;
      _myAwardCertificates = results[2] as List<AwardCertificate>;
      _loading = false;
      _applyFilter();
    });
  }

  Future<List<MyCertificate>> _loadMyCertificates() async {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return [];
    return _rewards.getMyCertificates(uid);
  }

  /// Certificates auto-issued when an admin gives a monthly award.
  Future<List<AwardCertificate>> _loadMyAwardCertificates() async {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return [];
    return _rewards.getMyAwardCertificates(uid);
  }

  void _applyFilter() {
    final q = _query.trim().toLowerCase();
    setState(() {
      _filtered = q.isEmpty
          ? List.of(_competitions)
          : _competitions
              .where((c) =>
                  c.title.toLowerCase().contains(q) ||
                  (c.theme ?? '').toLowerCase().contains(q) ||
                  (c.language ?? '').toLowerCase().contains(q))
              .toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final col = AppColors.of(context);

    if (_loading) {
      return ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: 4,
        itemBuilder: (_, __) => const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: SkeletonLoading(width: double.infinity, height: 110, borderRadius: 16),
        ),
      );
    }

    return RefreshIndicator(
      color: AppConstants.inkColor,
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          // ── Search ──
          TextField(
            controller: _searchCtrl,
            onChanged: (v) {
              _query = v;
              _applyFilter();
            },
            style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
            decoration: InputDecoration(
              hintText: 'Search competitions, themes, languages…',
              hintStyle: GoogleFonts.dmSans(fontSize: 13, color: col.muted),
              prefixIcon: Icon(Icons.search_rounded, color: col.muted),
              filled: true,
              fillColor: col.inputFill,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: col.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: col.border),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // ── My Certificates ──
          // Include monthly-award certificates too — the old condition only
          // checked competition certificates, so users with award
          // certificates (and no competitions yet) never saw the section.
          if (_myCertificates.isNotEmpty || _myAwardCertificates.isNotEmpty) ...[
            _buildMyCertificatesSection(col),
            const SizedBox(height: 16),
          ],

          // ── Competitions list ──
          Row(
            children: [
              Icon(Icons.emoji_events_rounded, size: 18, color: AppConstants.goldColor),
              const SizedBox(width: 8),
              Text('Competitions',
                  style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.w800, color: col.text)),
            ],
          ),
          const SizedBox(height: 10),
          if (_filtered.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: col.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: col.border),
              ),
              child: Column(
                children: [
                  Icon(Icons.emoji_events_outlined, size: 44, color: col.muted.withValues(alpha: 0.4)),
                  const SizedBox(height: 10),
                  Text(
                    _query.isEmpty
                        ? 'No published competitions yet.\nStay tuned for announcements!'
                        : 'No competitions match "$_query".',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 13, color: col.muted, height: 1.5),
                  ),
                ],
              ),
            )
          else
            ..._filtered.map((c) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _CompetitionCard(
                    competition: c,
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => CompetitionDetailScreen(competition: c),
                        ),
                      );
                      // Refresh "My Certificates" in case the user is a winner.
                      _load();
                    },
                  ),
                )),
        ],
      ),
    );
  }

  Widget _buildMyCertificatesSection(AppColors col) {
    final total = _myCertificates.length + _myAwardCertificates.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.workspace_premium_rounded, size: 18, color: AppConstants.goldColor),
            const SizedBox(width: 8),
            Text('My Certificates',
                style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.w800, color: col.text)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('$total',
                  style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w800, color: const Color(0xFF8A6D1B))),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // Monthly-award certificates (auto-issued, rendered in-app).
        ..._myAwardCertificates.take(4).map((ac) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _AwardCertificateTile(certificate: ac),
            )),
        ..._myCertificates.take(4).map((mc) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _CertificateTile(myCertificate: mc),
            )),
        if (total > 4)
          TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => MyCertificatesAllScreen(
                  certificates: _myCertificates,
                  awardCertificates: _myAwardCertificates,
                ),
              ),
            ),
            child: Text('View all ($total)',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w700, color: AppConstants.inkColor)),
          ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Competition card
// ═══════════════════════════════════════════════════════════════════════════

class _CompetitionCard extends StatelessWidget {
  final Competition competition;
  final VoidCallback onTap;

  const _CompetitionCard({required this.competition, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Material(
      color: col.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: col.border),
          ),
          child: Row(
            children: [
              // Artwork or placeholder
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: competition.artworkUrl != null && competition.artworkUrl!.isNotEmpty
                    ? Image.network(
                        competition.artworkUrl!,
                        width: 64, height: 64, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => _artPlaceholder(col),
                      )
                    : _artPlaceholder(col),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      competition.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w800, color: col.text),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (competition.theme != null && competition.theme!.isNotEmpty)
                          _chip(col, competition.theme!, Icons.category_rounded),
                        if (competition.language != null && competition.language!.isNotEmpty)
                          _chip(col, competition.language!, Icons.translate_rounded),
                      ],
                    ),
                    if (competition.competitionDate != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.calendar_today_rounded, size: 12, color: col.muted),
                          const SizedBox(width: 4),
                          Text(competition.competitionDate!,
                              style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: col.muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _artPlaceholder(AppColors col) => Container(
        width: 64, height: 64,
        color: AppConstants.goldColor.withValues(alpha: 0.15),
        child: const Icon(Icons.emoji_events_rounded, color: AppConstants.goldColor, size: 30),
      );

  Widget _chip(AppColors col, String label, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: col.inputFill,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: col.muted),
            const SizedBox(width: 3),
            Text(label, style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
          ],
        ),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// Competition detail — winners & certificates
// ═══════════════════════════════════════════════════════════════════════════

class CompetitionDetailScreen extends StatefulWidget {
  final Competition competition;

  const CompetitionDetailScreen({super.key, required this.competition});

  @override
  State<CompetitionDetailScreen> createState() => _CompetitionDetailScreenState();
}

class _CompetitionDetailScreenState extends State<CompetitionDetailScreen> {
  final RewardsService _rewards = RewardsService.instance;
  List<CompetitionWinner> _winners = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final w = await _rewards.getCompetitionWinners(widget.competition.id);
    if (!mounted) return;
    setState(() {
      _winners = w;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final c = widget.competition;

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text('Competition',
            style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: Colors.white)),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Header
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
                begin: Alignment.topLeft, end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.title,
                    style: GoogleFonts.playfairDisplay(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.white)),
                if (c.description != null && c.description!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(c.description!,
                      style: GoogleFonts.dmSans(fontSize: 13.5, color: Colors.white70, height: 1.5)),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    if (c.competitionDate != null)
                      _metaRow(Icons.calendar_today_rounded, c.competitionDate!),
                    if (c.theme != null && c.theme!.isNotEmpty)
                      _metaRow(Icons.category_rounded, c.theme!),
                    if (c.language != null && c.language!.isNotEmpty)
                      _metaRow(Icons.translate_rounded, c.language!),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Winners
          Row(
            children: [
              Icon(Icons.military_tech_rounded, size: 20, color: AppConstants.goldColor),
              const SizedBox(width: 8),
              Text('Winners',
                  style: GoogleFonts.dmSans(fontSize: 17, fontWeight: FontWeight.w800, color: col.text)),
            ],
          ),
          const SizedBox(height: 10),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_winners.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: col.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: col.border),
              ),
              child: Text(
                'Winners haven\'t been announced yet.\nThey\'ll appear here as soon as they are.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(fontSize: 13, color: col.muted, height: 1.5),
              ),
            )
          else
            ..._winners.map((w) => _WinnerCard(winner: w)),
        ],
      ),
    );
  }

  Widget _metaRow(IconData icon, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: Colors.white60),
          const SizedBox(width: 4),
          Text(label, style: GoogleFonts.dmSans(fontSize: 12, color: Colors.white70)),
        ],
      );
}

class _WinnerCard extends StatelessWidget {
  final CompetitionWinner winner;

  const _WinnerCard({required this.winner});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final publishedCerts = winner.certificates.where((c) => c.visibility == 'public').toList();
    final myCerts = winner.certificates.where((c) => c.visibility != 'public').toList();
    final viewableCerts = [...publishedCerts, ...myCerts];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Rank medal
              Container(
                width: 42, height: 42,
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(
                    (winner.rankPosition != null && winner.rankPosition! <= 3)
                        ? ['🥇', '🥈', '🥉'][winner.rankPosition! - 1]
                        : '${winner.rankPosition ?? ''}',
                    style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(winner.publicName,
                        style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w800, color: col.text)),
                    const SizedBox(height: 2),
                    Text(winner.awardCategory,
                        style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                  ],
                ),
              ),
              if (winner.userUid != null)
                TextButton(
                  onPressed: () {
                    // Linked Shabdika profile — opened by the app's profile route
                    // from the parent module if available; kept optional here.
                  },
                  child: Text('Profile', style: GoogleFonts.dmSans(fontSize: 12)),
                ),
            ],
          ),
          // Certificates
          if (viewableCerts.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...viewableCerts.map((cert) => _CertificateButton(cert: cert, winnerName: winner.publicName)),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.lock_outline_rounded, size: 14, color: col.muted),
                const SizedBox(width: 6),
                Text('Certificate isn\'t available yet',
                    style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, fontStyle: FontStyle.italic)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Certificate tile / button — preview + download
// ═══════════════════════════════════════════════════════════════════════════

class _CertificateButton extends StatelessWidget {
  final CertificateItem cert;
  final String winnerName;

  const _CertificateButton({required this.cert, required this.winnerName});

  Future<void> _open(BuildContext context) async {
    final rewards = RewardsService.instance;
    final url = await rewards.getCertificateDownloadUrl(cert);
    if (!context.mounted) return;
    if (url == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Couldn\'t load the certificate. Please try again.'),
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CertificateViewerScreen(
          title: '$winnerName — Certificate',
          url: url,
          cert: cert,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: AppConstants.goldColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: () => _open(context),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  cert.fileType == 'pdf' ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
                  size: 18,
                  color: const Color(0xFF8A6D1B),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'View & Download Certificate (${cert.certType})',
                    style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w700, color: const Color(0xFF8A6D1B)),
                  ),
                ),
                Icon(Icons.download_rounded, size: 18, color: const Color(0xFF8A6D1B)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CertificateTile extends StatelessWidget {
  final MyCertificate myCertificate;

  const _CertificateTile({required this.myCertificate});
  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Material(
      color: col.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => CertificateViewerScreen(
              title: '${myCertificate.competitionTitle} — Certificate',
              cert: myCertificate.certificate,
            ),
          ),
        ),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.workspace_premium_rounded, color: AppConstants.goldColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(myCertificate.competitionTitle,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800, color: col.text)),
                    Text('${myCertificate.winner.awardCategory} • ${myCertificate.certificate.certType}',
                        style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: AppConstants.goldColor),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Full certificate viewer + authorized download
// ═══════════════════════════════════════════════════════════════════════════

class CertificateViewerScreen extends StatefulWidget {
  final String title;
  final String? url;       // pre-signed URL (from competition flow)
  final CertificateItem cert;

  const CertificateViewerScreen({
    super.key,
    required this.title,
    required this.cert,
    this.url,
  });

  @override
  State<CertificateViewerScreen> createState() => _CertificateViewerScreenState();
}

class _CertificateViewerScreenState extends State<CertificateViewerScreen> {
  bool _downloading = false;

  Future<Uint8List?> _downloadBytes() async {
    // Original-quality authorized download via the private bucket.
    return SupabaseStorageBridge.downloadCertificate(widget.cert);
  }

  Future<void> _downloadAndShare() async {
    if (_downloading) return;
    setState(() => _downloading = true);
    try {
      final bytes = await _downloadBytes();
      if (bytes == null) throw Exception('Download failed');
      final dir = await getTemporaryDirectory();
      final ext = widget.cert.fileType;
      final safeTitle = widget.title.replaceAll(RegExp(r'[^\w\s-]'), '').trim().replaceAll(' ', '_');
      final file = File('${dir.path}/$safeTitle.$ext');
      await file.writeAsBytes(bytes);
      await Share.shareXFiles(
        [XFile(file.path)],
        subject: widget.title,
        text: 'My Shabdika certificate 🏆',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Couldn\'t download the certificate.'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final url = widget.url;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(widget.title,
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: 'Download Certificate',
            onPressed: _downloading ? null : _downloadAndShare,
            icon: _downloading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.download_rounded),
          ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          maxScale: 4,
          child: widget.cert.isImage && url != null
              ? Image.network(url, fit: BoxFit.contain,
                  loadingBuilder: (_, child, progress) =>
                      progress == null ? child : const Center(child: CircularProgressIndicator()),
                  errorBuilder: (_, __, ___) => _error(col))
              : widget.cert.isImage && url == null
                  ? _SignedImageLoader(cert: widget.cert)
                  : _PdfFallback(cert: widget.cert, onDownload: _downloadAndShare, downloading: _downloading),
        ),
      ),
    );
  }

  Widget _error(AppColors col) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline_rounded, color: Colors.white54, size: 44),
          const SizedBox(height: 10),
          Text('Preview didn\'t load — try the Download button.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(color: Colors.white54, fontSize: 13)),
        ],
      );
}

/// Loads a signed URL itself, for flows opened from "My Certificates".
class _SignedImageLoader extends StatefulWidget {
  final CertificateItem cert;
  const _SignedImageLoader({required this.cert});

  @override
  State<_SignedImageLoader> createState() => _SignedImageLoaderState();
}

class _SignedImageLoaderState extends State<_SignedImageLoader> {
  Future<String?>? _future;

  @override
  void initState() {
    super.initState();
    _future = RewardsService.instance.getCertificateDownloadUrl(widget.cert);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!snap.hasData) {
          return const Center(
            child: Text('Certificate unavailable', style: TextStyle(color: Colors.white54)),
          );
        }
        return Image.network(snap.data!, fit: BoxFit.contain);
      },
    );
  }
}

class _PdfFallback extends StatelessWidget {
  final CertificateItem cert;
  final VoidCallback onDownload;
  final bool downloading;

  const _PdfFallback({required this.cert, required this.onDownload, required this.downloading});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.picture_as_pdf_rounded, color: Colors.white70, size: 64),
          const SizedBox(height: 16),
          Text('PDF Certificate',
              style: GoogleFonts.dmSans(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(
            'PDF preview isn\'t available in-app.\nUse the Download button to save the original-quality file.',
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(color: Colors.white54, fontSize: 13, height: 1.5),
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: downloading ? null : onDownload,
            style: ElevatedButton.styleFrom(backgroundColor: AppConstants.goldColor, foregroundColor: Colors.black),
            icon: downloading
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.download_rounded),
            label: Text(downloading ? 'Downloading…' : 'Download Certificate',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Bridge: original-quality bytes via Supabase storage download
// ═══════════════════════════════════════════════════════════════════════════

class SupabaseStorageBridge {
  static Future<Uint8List?> downloadCertificate(CertificateItem cert) async {
    try {
      return await RewardsService.instance
          .downloadCertificateBytes(cert.storagePath);
    } catch (_) {
      return null;
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Monthly-award certificate tile (rendered in-app, template-driven)
// ═══════════════════════════════════════════════════════════════════════════

class _AwardCertificateTile extends StatelessWidget {
  final AwardCertificate certificate;

  const _AwardCertificateTile({required this.certificate});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Material(
      color: col.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => AwardCertificateViewerScreen(certificate: certificate),
          ),
        ),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      certificate.templateConfig.headerTop,
                      certificate.templateConfig.headerBottom,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.workspace_premium_rounded, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(certificate.categoryLabel,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800, color: col.text)),
                    Text('Monthly Award • ${certificate.monthLabel}',
                        style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: AppConstants.goldColor),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// "View all" — every certificate the signed-in user owns, grouped by type.
// ═══════════════════════════════════════════════════════════════════════════

class MyCertificatesAllScreen extends StatelessWidget {
  final List<MyCertificate> certificates;
  final List<AwardCertificate> awardCertificates;

  const MyCertificatesAllScreen({
    super.key,
    required this.certificates,
    required this.awardCertificates,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final hasAwards = awardCertificates.isNotEmpty;
    final hasComps = certificates.isNotEmpty;

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text('My Certificates',
            style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: Colors.white)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          if (hasAwards) ...[
            _sectionHeader(col, Icons.workspace_premium_rounded, 'Monthly Awards'),
            ...awardCertificates.map((ac) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _AwardCertificateTile(certificate: ac),
                )),
          ],
          if (hasComps) ...[
            if (hasAwards) const SizedBox(height: 16),
            _sectionHeader(col, Icons.emoji_events_rounded, 'Competition Certificates'),
            ...certificates.map((mc) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _CertificateTile(myCertificate: mc),
                )),
          ],
          if (!hasAwards && !hasComps)
            Padding(
              padding: const EdgeInsets.only(top: 80),
              child: Column(
                children: [
                  Icon(Icons.workspace_premium_outlined,
                      size: 48, color: col.muted.withValues(alpha: 0.4)),
                  const SizedBox(height: 12),
                  Text('No certificates yet.',
                      style: GoogleFonts.dmSans(fontSize: 14, color: col.muted)),
                  const SizedBox(height: 4),
                  Text(
                    'Win a monthly award or a competition and your certificates will appear here.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, height: 1.5),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _sectionHeader(AppColors col, IconData icon, String label) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            Icon(icon, size: 18, color: AppConstants.goldColor),
            const SizedBox(width: 8),
            Text(label,
                style: GoogleFonts.dmSans(
                    fontSize: 16, fontWeight: FontWeight.w800, color: col.text)),
          ],
        ),
      );
}
