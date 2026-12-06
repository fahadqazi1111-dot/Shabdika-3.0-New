import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/auth_service.dart';
import '../../services/rewards_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Admin "Competitions & Certificates" manager.
///
/// Workflow (PRD §4.1):
///   • Create/edit competitions (name, description, date, theme, language,
///     status, announcement date, optional artwork).
///   • Add winner records (position/category, public name, optional linked
///     Shabdika user).
///   • Upload a separate PDF/PNG/JPG certificate per winner; replace, delete,
///     publish/unpublish via visibility + approval state.
/// ─────────────────────────────────────────────────────────────────────────

class CompetitionsAdminPage extends StatefulWidget {
  const CompetitionsAdminPage({super.key});

  @override
  State<CompetitionsAdminPage> createState() => _CompetitionsAdminPageState();
}

class _CompetitionsAdminPageState extends State<CompetitionsAdminPage> {
  final RewardsService _rewards = RewardsService.instance;
  final TextEditingController _searchCtrl = TextEditingController();

  List<Competition> _competitions = [];
  bool _loading = true;
  String _query = '';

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

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Colors.red.shade700 : AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// True when the device has a live Supabase session. Without it every
  /// admin write runs as anon and fails with a confusing RLS error.
  bool get _hasSession => Supabase.instance.client.auth.currentSession != null;

  Future<void> _load() async {
    if (!_hasSession) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack('Your session expired. Please log out and sign in again with your admin account.',
          error: true);
      return;
    }
    setState(() => _loading = true);
    final list = await _rewards.getCompetitions(publishedOnly: false);
    if (!mounted) return;
    setState(() {
      _competitions = list;
      _loading = false;
    });
  }

  List<Competition> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _competitions;
    return _competitions
        .where((c) => c.title.toLowerCase().contains(q) || (c.theme ?? '').toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        onPressed: () => _openCompetitionEditor(null),
        icon: const Icon(Icons.add_rounded),
        label: Text('New Competition', style: GoogleFonts.dmSans(fontWeight: FontWeight.w700)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                hintText: 'Search competitions…',
                prefixIcon: const Icon(Icons.search_rounded),
                filled: true,
                fillColor: col.inputFill,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    color: AppConstants.inkColor,
                    onRefresh: _load,
                    child: _filtered.isEmpty
                        ? ListView(
                            children: [
                              const SizedBox(height: 80),
                              Icon(Icons.emoji_events_outlined, size: 56, color: col.muted.withValues(alpha: 0.4)),
                              const SizedBox(height: 12),
                              Center(
                                child: Text('No competitions yet.\nStart with "+ New Competition".',
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.dmSans(color: col.muted, fontSize: 13, height: 1.5)),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                            itemCount: _filtered.length,
                            itemBuilder: (_, i) => _CompetitionAdminCard(
                              competition: _filtered[i],
                              onChanged: _load,
                              onEdit: () => _openCompetitionEditor(_filtered[i]),
                              onManage: () => _openWinnersManager(_filtered[i]),
                              onDelete: () => _confirmDelete(_filtered[i]),
                            ),
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(Competition c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete competition?', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Text('"${c.title}" and all of its winners/certificates will be deleted. This cannot be undone.',
            style: GoogleFonts.dmSans(fontSize: 13)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final (done, err) = await _rewards.deleteCompetition(c.id);
    _snack(
      done ? 'Competition deleted' : 'Delete failed' + (err == null || err.isEmpty ? '' : ' — $err'),
      error: !done,
    );
    _load();
  }

  // ── Create / edit competition ────────────────────────────────────────────

  Future<void> _openCompetitionEditor(Competition? existing) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CompetitionEditorSheet(existing: existing),
    );
    if (saved == true) {
      _snack(existing == null ? 'Competition created ✅' : 'Competition updated ✅');
      _load();
    }
  }

  Future<void> _openWinnersManager(Competition c) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => WinnersManagerScreen(competition: c)),
    );
    _load();
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Competition admin card
// ═══════════════════════════════════════════════════════════════════════════

class _CompetitionAdminCard extends StatelessWidget {
  final Competition competition;
  final VoidCallback onChanged;
  final VoidCallback onEdit;
  final VoidCallback onManage;
  final VoidCallback onDelete;

  const _CompetitionAdminCard({
    required this.competition,
    required this.onChanged,
    required this.onEdit,
    required this.onManage,
    required this.onDelete,
  });

  Color _statusColor(String status) {
    switch (status) {
      case 'published':
        return const Color(0xFF2E7D32);
      case 'archived':
        return const Color(0xFF9E9E9E);
      default:
        return const Color(0xFFE65100);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final c = competition;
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
              Expanded(
                child: Text(c.title,
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w800, color: col.text)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _statusColor(c.status).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(c.status.toUpperCase(),
                    style: GoogleFonts.dmSans(fontSize: 10.5, fontWeight: FontWeight.w800, color: _statusColor(c.status))),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              if (c.competitionDate != null)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.calendar_today_rounded, size: 12, color: col.muted),
                  const SizedBox(width: 3),
                  Text(c.competitionDate!, style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                ]),
              if (c.theme != null && c.theme!.isNotEmpty)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.category_rounded, size: 12, color: col.muted),
                  const SizedBox(width: 3),
                  Text(c.theme!, style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                ]),
              if (c.language != null && c.language!.isNotEmpty)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.translate_rounded, size: 12, color: col.muted),
                  const SizedBox(width: 3),
                  Text(c.language!, style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                ]),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onManage,
                  icon: const Icon(Icons.workspace_premium_rounded, size: 16),
                  label: Text('Winners & Certificates', style: GoogleFonts.dmSans(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppConstants.inkColor,
                    side: BorderSide(color: AppConstants.inkColor.withValues(alpha: 0.4)),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Edit',
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF8A6D1B)),
              ),
              IconButton(
                tooltip: 'Delete',
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline_rounded, size: 18, color: Colors.red),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Create / edit sheet
// ═══════════════════════════════════════════════════════════════════════════

class _CompetitionEditorSheet extends StatefulWidget {
  final Competition? existing;

  const _CompetitionEditorSheet({this.existing});

  @override
  State<_CompetitionEditorSheet> createState() => _CompetitionEditorSheetState();
}

class _CompetitionEditorSheetState extends State<_CompetitionEditorSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _themeCtrl;
  late final TextEditingController _languageCtrl;
  DateTime? _competitionDate;
  DateTime? _announcementDate;
  String _status = 'draft';

  @override
  void initState() {
    super.initState();
    final c = widget.existing;
    _titleCtrl = TextEditingController(text: c?.title ?? '');
    _descCtrl = TextEditingController(text: c?.description ?? '');
    _themeCtrl = TextEditingController(text: c?.theme ?? '');
    _languageCtrl = TextEditingController(text: c?.language ?? '');
    _status = c?.status ?? 'draft';
    _competitionDate = c?.competitionDate != null ? DateTime.tryParse(c!.competitionDate!) : null;
    _announcementDate = null;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _themeCtrl.dispose();
    _languageCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Colors.red.shade700 : AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _pickDate(bool isCompetitionDate) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _competitionDate ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 3),
    );
    if (picked != null) {
      setState(() {
        if (isCompetitionDate) {
          _competitionDate = picked;
        } else {
          _announcementDate = picked;
        }
      });
    }
  }

  String? _fmt(DateTime? d) => d == null
      ? null
      : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    if (_titleCtrl.text.trim().isEmpty) {
      _snack('Competition ka naam zaroori hai');
      return;
    }
    final data = {
      'title': _titleCtrl.text.trim(),
      'description': _descCtrl.text.trim(),
      'theme': _themeCtrl.text.trim(),
      'language': _languageCtrl.text.trim(),
      'competition_date': _fmt(_competitionDate),
      'announcement_date': _fmt(_announcementDate),
      'status': _status,
    };
    bool ok;
    String? err;
    if (widget.existing != null) {
      (ok, err) = await RewardsService.instance.updateCompetition(widget.existing!.id, data);
    } else {
      final (id, e) = await RewardsService.instance.createCompetition(data);
      ok = id != null;
      err = e;
    }
    if (!mounted) return;
    Navigator.pop(context, ok);
    if (!ok) {
      _snack(
        'Save failed' + (err == null || err.isEmpty ? '' : ' — $err'),
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                widget.existing == null ? 'New Competition' : 'Edit Competition',
                style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  _field(_titleCtrl, 'Competition name *', col),
                  const SizedBox(height: 10),
                  _field(_descCtrl, 'Description', col, maxLines: 3),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _field(_themeCtrl, 'Theme (e.g. Watan)', col)),
                    const SizedBox(width: 10),
                    Expanded(child: _field(_languageCtrl, 'Language (e.g. Urdu)', col)),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: _dateTile('Competition date', _competitionDate, () => _pickDate(true), col)),
                    const SizedBox(width: 10),
                    Expanded(child: _dateTile('Announcement date', _announcementDate, () => _pickDate(false), col)),
                  ]),
                  const SizedBox(height: 12),
                  Text('Status', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w700, color: col.muted)),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'draft', label: Text('Draft')),
                      ButtonSegment(value: 'published', label: Text('Published')),
                      ButtonSegment(value: 'archived', label: Text('Archived')),
                    ],
                    selected: {_status},
                    onSelectionChanged: (s) => setState(() => _status = s.first),
                    style: SegmentedButton.styleFrom(
                      selectedBackgroundColor: AppConstants.inkColor,
                      selectedForegroundColor: Colors.white,
                      textStyle: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    height: 46,
                    child: ElevatedButton(
                      onPressed: _save,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppConstants.inkColor,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(widget.existing == null ? 'Create Competition' : 'Save Changes',
                          style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800)),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(TextEditingController ctrl, String label, AppColors col, {int maxLines = 1}) {
    return TextField(
      controller: ctrl,
      maxLines: maxLines,
      style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
        filled: true,
        fillColor: col.inputFill,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
      ),
    );
  }

  Widget _dateTile(String label, DateTime? value, VoidCallback onTap, AppColors col) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: col.inputFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: col.border),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_today_rounded, size: 14, color: col.muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                value == null ? label : _fmt(value)!,
                style: GoogleFonts.dmSans(fontSize: 12, color: value == null ? col.muted : col.text),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Winners manager — add winners + upload certificates
// ═══════════════════════════════════════════════════════════════════════════

class WinnersManagerScreen extends StatefulWidget {
  final Competition competition;

  const WinnersManagerScreen({super.key, required this.competition});

  @override
  State<WinnersManagerScreen> createState() => _WinnersManagerScreenState();
}

class _WinnersManagerScreenState extends State<WinnersManagerScreen> {
  final RewardsService _rewards = RewardsService.instance;
  List<CompetitionWinner> _winners = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: AppConstants.inkColor, behavior: SnackBarBehavior.floating),
    );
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
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(widget.competition.title,
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: Colors.white)),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppConstants.inkColor,
        foregroundColor: Colors.white,
        onPressed: _openAddWinnerSheet,
        icon: const Icon(Icons.person_add_alt_rounded),
        label: Text('Add Winner', style: GoogleFonts.dmSans(fontWeight: FontWeight.w700)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              color: AppConstants.inkColor,
              onRefresh: _load,
              child: _winners.isEmpty
                  ? ListView(
                      children: [
                        const SizedBox(height: 100),
                        Icon(Icons.emoji_events_outlined, size: 56, color: col.muted.withValues(alpha: 0.4)),
                        const SizedBox(height: 12),
                        Center(
                          child: Text('No winners added yet.\nDeclare winners with "Add Winner".',
                              textAlign: TextAlign.center,
                              style: GoogleFonts.dmSans(color: col.muted, fontSize: 13, height: 1.5)),
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                      itemCount: _winners.length,
                      itemBuilder: (_, i) => _WinnerAdminCard(
                        winner: _winners[i],
                        onSnack: _snack,
                        onChanged: _load,
                        onDelete: () => _deleteWinner(_winners[i]),
                      ),
                    ),
            ),
    );
  }

  Future<void> _deleteWinner(CompetitionWinner w) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove winner?', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Text('"${w.publicName}" and their certificates will be removed.', style: GoogleFonts.dmSans(fontSize: 13)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), style: TextButton.styleFrom(foregroundColor: Colors.red), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    final done = await _rewards.deleteWinner(w.id);
    _snack(done ? 'Winner removed' : 'Remove failed');
    _load();
  }

  Future<void> _openAddWinnerSheet() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddWinnerSheet(competition: widget.competition),
    );
    if (saved == true) {
      _snack('Winner added ✅');
      _load();
    }
  }
}

class _WinnerAdminCard extends StatelessWidget {
  final CompetitionWinner winner;
  final void Function(String msg) onSnack;
  final VoidCallback onChanged;
  final VoidCallback onDelete;

  const _WinnerAdminCard({
    required this.winner,
    required this.onSnack,
    required this.onChanged,
    required this.onDelete,
  });

  Future<void> _uploadCertificate(BuildContext context) async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery, imageQuality: 95);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    final uploaded = await RewardsService.instance.uploadCertificate(
      winnerId: winner.id,
      fileBytes: bytes,
      fileName: picked.name,
      uploadedBy: AuthService.instance.currentUid ?? 'admin',
    );
    onSnack(uploaded != null ? 'Certificate uploaded ✅' : 'Upload failed');
    onChanged();
  }

  Future<void> _uploadPdfCertificate(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Upload PDF certificate', style: GoogleFonts.dmSans(fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Paste the PDF\'s direct device path\n(e.g. /storage/emulated/0/Download/cert.pdf).\nThe file must already exist on the admin device.',
                style: GoogleFonts.dmSans(fontSize: 12.5, height: 1.4)),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(hintText: '/path/to/certificate.pdf', isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Upload')),
        ],
      ),
    );
    if (ok != true) return;
    final path = ctrl.text.trim();
    if (path.isEmpty) return;
    try {
      final f = File(path);
      if (!await f.exists()) {
        onSnack('File not found at that path');
        return;
      }
      final bytes = await f.readAsBytes();
      final uploaded = await RewardsService.instance.uploadCertificate(
        winnerId: winner.id,
        fileBytes: bytes,
        fileName: path.split('/').last,
        uploadedBy: AuthService.instance.currentUid ?? 'admin',
      );
      onSnack(uploaded != null ? 'PDF certificate uploaded ✅' : 'Upload failed');
      onChanged();
    } catch (_) {
      onSnack('Couldn\'t read the PDF');
    }
  }

  Future<void> _toggleVisibility(CertificateItem cert) async {
    final next = cert.visibility == 'public' ? 'private' : 'public';
    final done = await RewardsService.instance.setCertificateVisibility(cert.id, next);
    onSnack(done ? 'Visibility: $next ✅' : 'Update failed');
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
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
              Container(
                width: 38, height: 38,
                decoration: BoxDecoration(color: AppConstants.goldColor.withValues(alpha: 0.15), shape: BoxShape.circle),
                child: Center(
                  child: Text('${winner.rankPosition ?? '•'}',
                      style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800, color: const Color(0xFF8A6D1B))),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(winner.publicName,
                        style: GoogleFonts.dmSans(fontSize: 14.5, fontWeight: FontWeight.w800, color: col.text)),
                    Text('${winner.awardCategory}${winner.userUid != null ? ' • linked' : ''}',
                        style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Remove winner',
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline_rounded, size: 18, color: Colors.red),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Existing certificates
          for (final cert in winner.certificates)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: col.inputFill,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(cert.fileType == 'pdf' ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
                      size: 16, color: const Color(0xFF8A6D1B)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('${cert.certType} • ${cert.visibility}',
                        style: GoogleFonts.dmSans(fontSize: 12, color: col.text)),
                  ),
                  Tooltip(
                    message: cert.visibility == 'public' ? 'Unpublish' : 'Publish',
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _toggleVisibility(cert),
                      icon: Icon(
                        cert.visibility == 'public' ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                        size: 17, color: AppConstants.inkColor,
                      ),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Delete certificate',
                    onPressed: () async {
                      final done = await RewardsService.instance.deleteCertificate(cert.id, cert.storagePath);
                      onSnack(done ? 'Certificate deleted' : 'Delete failed');
                      onChanged();
                    },
                    icon: const Icon(Icons.delete_outline_rounded, size: 17, color: Colors.red),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _uploadCertificate(context),
                  icon: const Icon(Icons.image_outlined, size: 16),
                  label: Text('Upload PNG/JPG', style: GoogleFonts.dmSans(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppConstants.inkColor,
                    side: BorderSide(color: AppConstants.inkColor.withValues(alpha: 0.4)),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _uploadPdfCertificate(context),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                  label: Text('Upload PDF', style: GoogleFonts.dmSans(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppConstants.inkColor,
                    side: BorderSide(color: AppConstants.inkColor.withValues(alpha: 0.4)),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AddWinnerSheet extends StatefulWidget {
  final Competition competition;

  const _AddWinnerSheet({required this.competition});

  @override
  State<_AddWinnerSheet> createState() => _AddWinnerSheetState();
}

class _AddWinnerSheetState extends State<_AddWinnerSheet> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _usernameCtrl = TextEditingController();
  final TextEditingController _rankCtrl = TextEditingController();
  String _category = 'Winner';
  String? _linkedUid;
  bool _saving = false;

  static const List<String> _categories = [
    'Winner', 'Runner-up', 'Second Runner-up',
    'Participation', 'Appreciation', 'Special Recognition', 'Monthly Award',
  ];

  @override
  void dispose() {
    _nameCtrl.dispose();
    _usernameCtrl.dispose();
    _rankCtrl.dispose();
    super.dispose();
  }

  Future<void> _lookupUser() async {
    final username = _usernameCtrl.text.trim().replaceAll('@', '');
    if (username.isEmpty) {
      setState(() => _linkedUid = null);
      return;
    }
    final uid = await SupabaseService.instance.getUidByUsername(username);
    if (mounted) setState(() => _linkedUid = uid);
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Public name zaroori hai')));
      return;
    }
    setState(() => _saving = true);
    final id = await RewardsService.instance.addWinner(
      competitionId: widget.competition.id,
      userUid: _linkedUid,
      publicName: name,
      awardCategory: _category,
      rankPosition: int.tryParse(_rankCtrl.text.trim()),
      displayOrder: 0,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    Navigator.pop(context, id != null);
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(width: 40, height: 4, decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 14),
            Text('Add Winner',
                style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
            const SizedBox(height: 14),
            TextField(
              controller: _nameCtrl,
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                labelText: 'Public display name *',
                labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                filled: true, fillColor: col.inputFill,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _usernameCtrl,
              onChanged: (_) => _lookupUser(),
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                labelText: 'Link Shabdika username (optional)',
                helperText: _linkedUid != null ? '✅ Account linked — the certificate will appear in "My Certificates"' : null,
                helperStyle: GoogleFonts.dmSans(fontSize: 11, color: const Color(0xFF2E7D32)),
                labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                filled: true, fillColor: col.inputFill,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _category,
                  items: _categories.map((c) => DropdownMenuItem(value: c, child: Text(c, style: GoogleFonts.dmSans(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() => _category = v ?? 'Winner'),
                  decoration: InputDecoration(
                    labelText: 'Award category',
                    labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                    filled: true, fillColor: col.inputFill,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 90,
                child: TextField(
                  controller: _rankCtrl,
                  keyboardType: TextInputType.number,
                  style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
                  decoration: InputDecoration(
                    labelText: 'Rank',
                    labelStyle: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                    filled: true, fillColor: col.inputFill,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 18),
            SizedBox(
              height: 46,
              child: ElevatedButton(
                onPressed: _saving ? null : _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _saving
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text('Add Winner', style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.w800)),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
