import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/award_certificate.dart';
import '../../services/rewards_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/award_certificate_view.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Admin "Certificates" manager.
///
/// Two tabs:
///   • TEMPLATES — the premium prebuilt certificate templates. Admin can
///     preview each design, activate/deactivate it, pick which template is
///     the DEFAULT (used to auto-generate a certificate for every monthly
///     award), add a duplicate and remove templates.
///   • ISSUED — every certificate auto-issued with a monthly award, with a
///     one-tap revoke.
///
/// All wording is English only.
/// ─────────────────────────────────────────────────────────────────────────

class CertificatesAdminPage extends StatefulWidget {
  const CertificatesAdminPage({super.key});

  @override
  State<CertificatesAdminPage> createState() => _CertificatesAdminPageState();
}

class _CertificatesAdminPageState extends State<CertificatesAdminPage>
    with SingleTickerProviderStateMixin {
  final RewardsService _rewards = RewardsService.instance;

  late final TabController _tabs = TabController(length: 2, vsync: this);

  List<CertificateTemplateInfo> _templates = [];
  List<IssuedCertificateInfo> _issued = [];
  bool _loading = true;
  bool _busy = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (mounted) setState(() {}); // keep the FAB in sync with the active tab
    });
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red.shade700 : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<void> _load() async {
    // Admin RPCs need the caller's JWT — without a live session they fail
    // with "Only platform admins..." and the silent catch would show
    // "No templates yet", which is misleading.
    if (Supabase.instance.client.auth.currentSession == null) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack('Your session expired. Please log out and sign in again with your admin account.',
          error: true);
      return;
    }
    setState(() => _loading = true);
    // Kick both calls off in parallel, then await each typed future directly
    // so the lists keep their element types (Future.wait would erase them).
    final templatesFuture = _rewards.adminListCertificateTemplates();
    final issuedFuture = _rewards.adminListAwardCertificates(limit: 200);
    final (templates, terr) = await templatesFuture;
    final (issued, ierr) = await issuedFuture;
    if (!mounted) return;
    setState(() {
      // Keep previously loaded data on a failed refresh so a transient error
      // never wipes the view or fakes an empty state.
      if (templates != null) _templates = templates;
      if (issued != null) _issued = issued;
      _loadError = terr ?? ierr;
      _loading = false;
    });
    if (_loadError != null) {
      _snack("Couldn't load certificates data — ${_loadError!}", error: true);
    }
  }

  /// Sample certificate used for the template preview thumbnails.
  AwardCertificate _previewFor(CertificateTemplateInfo t) => AwardCertificate(
        id: 'preview',
        certificateCode: 'SHB-AWD-0000-PREVIEW',
        userUid: 'preview',
        winnerName: 'Pratima Mishra',
        username: '@pratima',
        category: 'writer_of_the_month',
        categoryLabel: 'Writer of the Month',
        month: DateTime(2026, 11, 1),
        points: 50,
        templateId: t.id,
        templateName: t.name,
        templateConfig: t.config,
        createdAt: DateTime(2026, 11, 13),
      );

  Future<void> _setDefault(CertificateTemplateInfo t) async {
    if (_busy) return;
    setState(() => _busy = true);
    final (ok, err) = await _rewards.adminSetDefaultCertificateTemplate(t.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _snack('"${t.name}" is now the default template for new monthly awards.');
      await _load();
    } else {
      _snack(err ?? 'Failed to set the default template.', error: true);
    }
  }

  Future<void> _toggleActive(CertificateTemplateInfo t) async {
    if (_busy) return;
    setState(() => _busy = true);
    final (ok, err) = await _rewards.adminUpsertCertificateTemplate(
      id: t.id,
      name: t.name,
      description: t.description,
      config: t.configMap,
      isActive: !t.isActive,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await _load();
    } else {
      _snack(err ?? 'Failed to update the template.', error: true);
    }
  }

  Future<void> _addTemplate() async {
    final base = await showModalBottomSheet<CertificateTemplateInfo>(
      context: context,
      backgroundColor: AppColors.of(context).card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Text('Pick a base design',
                  style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.w800,
                      color: AppColors.of(ctx).text)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text('The new template copies this design — you can rename it after.',
                  style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(ctx).muted)),
            ),
            ..._templates.map((t) => ListTile(
                  leading: Container(
                    width: 34, height: 34,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [t.config.headerTop, t.config.headerBottom]),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.workspace_premium_rounded,
                        size: 18, color: t.config.accent),
                  ),
                  title: Text(t.name, style: GoogleFonts.dmSans(fontWeight: FontWeight.w700)),
                  onTap: () => Navigator.pop(ctx, t),
                )),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (base == null || !mounted) return;

    final nameCtrl = TextEditingController(text: '${base.name} Copy');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Add template', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Template name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppConstants.inkColor),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    final (done, err) = await _rewards.adminUpsertCertificateTemplate(
      name: nameCtrl.text.trim().isEmpty ? base.name : nameCtrl.text.trim(),
      description: base.description,
      config: base.configMap,
      isActive: true,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      _snack('Template added.');
      await _load();
    } else {
      _snack(err ?? 'Failed to add the template.', error: true);
    }
  }

  Future<void> _deleteTemplate(CertificateTemplateInfo t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove "${t.name}"?', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Text(
          'Issued certificates keep their design, but this template will no longer be available for new awards.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final (done, err) = await _rewards.adminDeleteCertificateTemplate(t.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      _snack('Template removed.');
      await _load();
    } else {
      _snack(err ?? 'Failed to remove the template.', error: true);
    }
  }

  Future<void> _revokeCertificate(IssuedCertificateInfo c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Revoke this certificate?',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Text(
          '${c.winnerName} — ${c.categoryLabel} (${_monthOf(c)})\n\n'
          'It will disappear from the winner\'s certificates section. The award itself stays.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final (done, err) = await _rewards.adminRevokeAwardCertificate(c.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      _snack('Certificate revoked.');
      await _load();
    } else {
      _snack(err ?? 'Failed to revoke the certificate.', error: true);
    }
  }

  String _monthOf(IssuedCertificateInfo c) {
    final m = c.month;
    if (m == null) return '';
    const names = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${names[m.month - 1]} ${m.year}';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text('Certificates',
            style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: Colors.white)),
        bottom: TabBar(
          controller: _tabs,
          indicatorColor: AppConstants.goldColor,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white60,
          tabs: const [
            Tab(text: 'Templates'),
            Tab(text: 'Issued'),
          ],
        ),
      ),
      floatingActionButton: _tabs.index == 0 ? FloatingActionButton.extended(
        onPressed: _busy ? null : _addTemplate,
        backgroundColor: AppConstants.goldColor,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.add_rounded),
        label: Text('Add', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
      ) : null,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabs,
              children: [
                _buildTemplatesTab(col),
                _buildIssuedTab(col),
              ],
            ),
    );
  }

  Widget _buildTemplatesTab(AppColors col) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppConstants.goldColor.withValues(alpha: .3)),
            ),
            child: Text(
              'The DEFAULT template is used to auto-generate a certificate for every monthly award. '
              'The winner finds it in Rewards > Competitions & Certificates > My Certificates.',
              style: GoogleFonts.dmSans(fontSize: 12, height: 1.5, color: const Color(0xFF8A6D1B)),
            ),
          ),
          const SizedBox(height: 12),
          if (_templates.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 40),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.report_problem_rounded, size: 40, color: col.muted),
                    const SizedBox(height: 10),
                    Text(
                      _loadError == null
                          ? 'No templates yet.'
                          : "Couldn't load templates:\n$_loadError",
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(color: col.muted),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
          else
            ..._templates.map((t) => Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: _TemplateCard(
                    template: t,
                    preview: _previewFor(t),
                    busy: _busy,
                    onSetDefault: () => _setDefault(t),
                    onToggleActive: () => _toggleActive(t),
                    onDelete: () => _deleteTemplate(t),
                  ),
                )),
        ],
      ),
    );
  }

  Widget _buildIssuedTab(AppColors col) {
    return RefreshIndicator(
      onRefresh: _load,
      child: _issued.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 80),
                  child: Column(
                    children: [
                      Icon(Icons.workspace_premium_rounded, size: 48, color: col.muted),
                      const SizedBox(height: 12),
                      Text('No certificates issued yet.',
                          style: GoogleFonts.dmSans(color: col.muted)),
                      const SizedBox(height: 4),
                      Text('Give a monthly award and a certificate is created automatically.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                    ],
                  ),
                ),
              ],
            )
          : ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: _issued.map((c) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _IssuedCard(
                      certificate: c,
                      monthLabel: _monthOf(c),
                      onRevoke: () => _revokeCertificate(c),
                    ),
                  )).toList(),
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Template card with live mini preview
// ═══════════════════════════════════════════════════════════════════════════

class _TemplateCard extends StatelessWidget {
  final CertificateTemplateInfo template;
  final AwardCertificate preview;
  final bool busy;
  final VoidCallback onSetDefault;
  final VoidCallback onToggleActive;
  final VoidCallback onDelete;

  const _TemplateCard({
    required this.template,
    required this.preview,
    required this.busy,
    required this.onSetDefault,
    required this.onToggleActive,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final t = template;
    return Material(
      color: col.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: busy ? null : onSetDefault,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: t.isDefault
                  ? AppConstants.goldColor
                  : col.border,
              width: t.isDefault ? 1.6 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(t.name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 15, fontWeight: FontWeight.w800, color: col.text)),
                            ),
                            if (t.isDefault) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppConstants.goldColor,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text('DEFAULT',
                                    style: GoogleFonts.dmSans(
                                        fontSize: 9.5, fontWeight: FontWeight.w900,
                                        color: Colors.black)),
                              ),
                            ],
                            if (!t.isActive) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.red.shade100,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text('HIDDEN',
                                    style: GoogleFonts.dmSans(
                                        fontSize: 9.5, fontWeight: FontWeight.w900,
                                        color: Colors.red.shade700)),
                              ),
                            ],
                          ],
                        ),
                        if (t.description != null && t.description!.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(t.description!,
                              maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                        ],
                        const SizedBox(height: 3),
                        Text('${t.issuedCount} issued',
                            style: GoogleFonts.dmSans(
                                fontSize: 11, fontWeight: FontWeight.w700,
                                color: AppConstants.goldColor)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Live mini preview
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 132,
                      child: AwardCertificateView(certificate: preview),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  if (!t.isDefault)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : onSetDefault,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF8A6D1B),
                          side: BorderSide(color: AppConstants.goldColor.withValues(alpha: .6)),
                        ),
                        icon: const Icon(Icons.verified_rounded, size: 16),
                        label: Text('Set as default',
                            style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w800)),
                      ),
                    )
                  else
                    Expanded(
                      child: Container(
                        alignment: Alignment.centerLeft,
                        child: Text('Used for every new monthly award',
                            style: GoogleFonts.dmSans(
                                fontSize: 11.5, fontStyle: FontStyle.italic, color: col.muted)),
                      ),
                    ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: t.isActive ? 'Hide from pickers' : 'Show',
                    onPressed: busy ? null : onToggleActive,
                    icon: Icon(
                      t.isActive ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                      color: col.muted, size: 20,
                    ),
                  ),
                  if (!t.isDefault)
                    IconButton(
                      tooltip: 'Remove template',
                      onPressed: busy ? null : onDelete,
                      icon: Icon(Icons.delete_outline_rounded,
                          color: Colors.red.shade400, size: 20),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Issued certificate card
// ═══════════════════════════════════════════════════════════════════════════

class _IssuedCard extends StatelessWidget {
  final IssuedCertificateInfo certificate;
  final String monthLabel;
  final VoidCallback onRevoke;

  const _IssuedCard({
    required this.certificate,
    required this.monthLabel,
    required this.onRevoke,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final c = certificate;
    return Material(
      color: col.card,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: col.border),
        ),
        child: Row(
          children: [
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: .15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.workspace_premium_rounded,
                  color: AppConstants.goldColor, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(c.winnerName,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 14, fontWeight: FontWeight.w800, color: col.text)),
                  const SizedBox(height: 2),
                  Text('${c.categoryLabel} • $monthLabel',
                      style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                  const SizedBox(height: 2),
                  Text(
                    'ID ${c.certificateCode}${c.templateName != null ? ' • ${c.templateName}' : ''}',
                    style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Revoke certificate',
              onPressed: onRevoke,
              icon: Icon(Icons.delete_outline_rounded, color: Colors.red.shade400, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}
