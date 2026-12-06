// ignore_for_file: use_build_context_synchronously, deprecated_member_use

// Task 55 — Admin "Background Music" manager.
//
// Replaces the removed 17-track hardcoded demo catalog. The admin can now:
//   • add real music files under any category (existing or brand-new),
//   • preview any track before/after adding,
//   • remove tracks (file + catalog row deleted).
// Users see the live catalog in the voice-recording BGM picker.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:file_picker/file_picker.dart' as fp;

import '../../data/bgm_catalog.dart';
import '../../services/bgm_mixer_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

class BgmAdminPage extends StatefulWidget {
  const BgmAdminPage({super.key});

  @override
  State<BgmAdminPage> createState() => _BgmAdminPageState();
}

class _BgmAdminPageState extends State<BgmAdminPage> {
  final SupabaseService _service = SupabaseService.instance;
  final ap.AudioPlayer _preview = ap.AudioPlayer();

  String? _previewingId;
  String? _loadingId;
  String? _deletingId;
  String _filterCategory = 'all';

  @override
  void initState() {
    super.initState();
    _preview.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _previewingId = null);
    });
  }

  @override
  void dispose() {
    try {
      _preview.dispose();
    } catch (_) {}
    super.dispose();
  }

  String _fmt(int sec) {
    final m = (sec ~/ 60).toString();
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  String _fmtSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _togglePreview(BgmTrack t) async {
    if (_previewingId == t.id) {
      try {
        await _preview.stop();
      } catch (_) {}
      if (mounted) setState(() => _previewingId = null);
      return;
    }
    if (_loadingId != null) return;
    setState(() => _loadingId = t.id);
    try {
      final path = await BgmMixerService().resolveMusicFile(BgmSelection(
        title: t.title,
        url: t.url,
      ));
      if (!mounted) return;
      if (path == null || !File(path).existsSync()) {
        throw Exception('Could not download the track.');
      }
      await _preview.play(ap.DeviceFileSource(path));
      if (mounted) setState(() {
        _previewingId = t.id;
        _loadingId = null;
      });
    } catch (e) {
      debugPrint('BGM admin preview: $e');
      if (mounted) {
        setState(() => _loadingId = null);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("Couldn't play the preview."),
          behavior: SnackBarBehavior.floating,
        ));
      }
    }
  }

  Future<void> _confirmDelete(BgmTrack t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.of(ctx).surface,
        title: Text('Remove track?',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
        content: Text(
          '"${t.title}" will be deleted from the library and users will no longer see it.',
          style: GoogleFonts.dmSans(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: GoogleFonts.dmSans()),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Remove',
                style: GoogleFonts.dmSans(
                    color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _deletingId = t.id);
    try {
      await _service.deleteBgmTrack(t);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('"${t.title}" removed from the library.'),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Colors.green.shade700,
      ));
    } catch (e) {
      if (!mounted) return;
      final detail = e.toString().replaceAll('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not remove the track: $detail',
            style: GoogleFonts.dmSans()),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Colors.red.shade700,
      ));
    } finally {
      if (mounted) setState(() => _deletingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final cached = _service.getCachedBgmTracks();

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        title: Text('Background Music',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold, color: col.text)),
        actions: [
          IconButton(
            tooltip: 'Add music',
            icon: const Icon(Icons.add_circle_rounded,
                color: AppConstants.goldColor),
            onPressed: _showAddSheet,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppConstants.goldColor,
        foregroundColor: Colors.black,
        onPressed: _showAddSheet,
        icon: const Icon(Icons.library_music_rounded),
        label: Text('Add Music',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
      ),
      body: StreamBuilder<List<BgmTrack>>(
        stream: _service.getBgmTracksStream(),
        initialData: cached,
        builder: (context, snap) {
          final tracks = snap.data ?? const <BgmTrack>[];

          // Distinct categories in catalog order.
          final categories = <String>[];
          for (final t in tracks) {
            if (!categories.contains(t.category)) categories.add(t.category);
          }
          final visible = _filterCategory == 'all'
              ? tracks
              : tracks.where((t) => t.category == _filterCategory).toList();

          return Column(
            children: [
              // ── Category filter chips ──
              SizedBox(
                height: 44,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  scrollDirection: Axis.horizontal,
                  itemCount: categories.length + 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final key = i == 0 ? 'all' : categories[i - 1];
                    final label = i == 0
                        ? '✨ All (${tracks.length})'
                        : '${bgmCategoryEmoji(categories[i - 1])} ${categories[i - 1]}';
                    final active = _filterCategory == key;
                    return GestureDetector(
                      onTap: () => setState(() => _filterCategory = key),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: active
                              ? AppConstants.goldColor
                              : col.card,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: active
                                ? AppConstants.goldColor
                                : col.border,
                          ),
                        ),
                        child: Text(label,
                            style: GoogleFonts.dmSans(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: active ? Colors.black : col.muted)),
                      ),
                    );
                  },
                ),
              ),
              Expanded(
                child: visible.isEmpty
                    ? _buildEmpty(col, hasCatalog: tracks.isNotEmpty)
                    : RefreshIndicator(
                        color: AppConstants.goldColor,
                        onRefresh: _service.refreshBgmTracks,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                          itemCount: visible.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, i) =>
                              _buildTrackCard(col, visible[i]),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmpty(AppColors col, {required bool hasCatalog}) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.library_music_rounded,
              size: 52, color: AppConstants.goldColor.withOpacity(0.4)),
          const SizedBox(height: 12),
          Text(
            hasCatalog ? 'Nothing in this category' : 'No music yet',
            style: GoogleFonts.dmSans(
                fontSize: 15, fontWeight: FontWeight.bold, color: col.text),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Text(
              hasCatalog
                  ? 'Pick another category or add a track to it.'
                  : 'Add the first background music track — users will see it in the voice recorder\'s music picker, grouped by category.',
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackCard(AppColors col, BgmTrack t) {
    final playing = _previewingId == t.id;
    final loading = _loadingId == t.id;
    final deleting = _deletingId == t.id;
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        leading: GestureDetector(
          onTap: () => _togglePreview(t),
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: playing || loading
                  ? AppConstants.goldColor
                  : AppConstants.goldColor.withOpacity(0.12),
              shape: BoxShape.circle,
            ),
            child: loading
                ? const Padding(
                    padding: EdgeInsets.all(11),
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.black),
                  )
                : Icon(playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    color: playing ? Colors.black : AppConstants.goldColor,
                    size: 24),
          ),
        ),
        title: Text(t.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: col.text)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${bgmCategoryEmoji(t.category)} ${t.category}',
                  style: GoogleFonts.dmSans(
                      fontSize: 10, color: AppConstants.goldColor),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    if (t.artist.trim().isNotEmpty) t.artist.trim(),
                    if (t.durationSec > 0) _fmt(t.durationSec),
                    if (_fmtSize(t.fileSizeBytes).isNotEmpty)
                      _fmtSize(t.fileSizeBytes),
                  ].join(' • '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
                ),
              ),
            ],
          ),
        ),
        trailing: deleting
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.red),
              )
            : IconButton(
                tooltip: 'Remove',
                icon: Icon(Icons.delete_outline_rounded,
                    color: Colors.red.shade400),
                onPressed: () => _confirmDelete(t),
              ),
      ),
    );
  }

  // ── Add-track sheet ─────────────────────────────────────────────────────

  Future<void> _showAddSheet() async {
    final added = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _AddTrackSheet(),
    );
    if (added == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Track added — it is live in the music picker now.'),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Colors.green,
      ));
    }
  }
}

class _AddTrackSheet extends StatefulWidget {
  const _AddTrackSheet();

  @override
  State<_AddTrackSheet> createState() => _AddTrackSheetState();
}

class _AddTrackSheetState extends State<_AddTrackSheet> {
  final SupabaseService _service = SupabaseService.instance;
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _artistCtrl = TextEditingController();
  final TextEditingController _newCatCtrl = TextEditingController();

  String? _category; // chosen category (null until picked / typed)
  bool _pickingNewCategory = false;
  File? _file;
  String? _fileName;
  int? _durationSec;
  bool _probing = false;
  bool _submitting = false;
  String _status = '';

  @override
  void dispose() {
    _titleCtrl.dispose();
    _artistCtrl.dispose();
    _newCatCtrl.dispose();
    super.dispose();
  }

  String _fmtSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _pickFile() async {
    if (_submitting) return;
    try {
      final result = await fp.FilePicker.platform.pickFiles(
        type: fp.FileType.custom,
        allowedExtensions: ['mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac', 'opus'],
        allowMultiple: false,
      );
      if (result == null) return;
      final path = result.files.single.path;
      if (path == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not read the selected file.'),
          behavior: SnackBarBehavior.floating,
        ));
        return;
      }
      final f = File(path);
      final sizeBytes = f.lengthSync();
      if (sizeBytes > 50 * 1024 * 1024) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Music file too large — please keep it under 50 MB.'),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.red,
        ));
        return;
      }
      setState(() {
        _file = f;
        _fileName = result.files.single.name;
        _probing = true;
      });
      final dur = await BgmMixerService().probeDurationSec(path);
      if (!mounted) return;
      setState(() {
        _durationSec = dur ?? 0;
        _probing = false;
      });
    } catch (e) {
      debugPrint('BGM admin pick: $e');
      if (mounted) {
        setState(() => _probing = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not open the file picker: $e'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    }
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    final category = _pickingNewCategory
        ? _newCatCtrl.text.trim()
        : (_category ?? '');
    if (title.isEmpty) {
      _toast('Please enter a track title.');
      return;
    }
    if (category.isEmpty) {
      _toast('Please choose or type a category.');
      return;
    }
    if (_file == null) {
      _toast('Please choose a music file.');
      return;
    }
    setState(() {
      _submitting = true;
      _status = 'Starting upload...';
    });
    try {
      await _service.addBgmTrack(
        title: title,
        artist: _artistCtrl.text,
        category: category,
        file: _file!,
        durationSec: _durationSec ?? 0,
        onStatus: (s) {
          if (mounted) setState(() => _status = s);
        },
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _status = '';
      });
      final detail = e.toString().replaceAll('Exception: ', '');
      final clipped =
          detail.length > 160 ? '${detail.substring(0, 160)}…' : detail;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Upload failed: $clipped',
            style: GoogleFonts.dmSans()),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Colors.red.shade700,
      ));
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: GoogleFonts.dmSans()),
      behavior: SnackBarBehavior.floating,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final cached = _service.getCachedBgmTracks() ?? const <BgmTrack>[];
    final existingCategories = <String>[];
    for (final t in cached) {
      if (!existingCategories.contains(t.category)) {
        existingCategories.add(t.category);
      }
    }
    final chipOptions = <String>{...kBgmSuggestedCategories, ...existingCategories}.toList();

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        decoration: BoxDecoration(
          color: col.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    decoration: BoxDecoration(
                      color: col.muted.withOpacity(0.3),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text('Add Background Music',
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(
                    'Pick a real music file, give it a title and a category — it becomes instantly playable for everyone.',
                    style: GoogleFonts.dmSans(
                        fontSize: 12, color: col.muted)),
                const SizedBox(height: 18),

                // ── Title ──
                Text('TITLE',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                        color: col.muted)),
                const SizedBox(height: 6),
                TextField(
                  controller: _titleCtrl,
                  maxLength: 60,
                  style: GoogleFonts.dmSans(color: col.text),
                  decoration: InputDecoration(
                    hintText: 'e.g. Soft Piano Intro',
                    hintStyle: GoogleFonts.dmSans(color: col.muted.withOpacity(0.6)),
                    counterText: '',
                    filled: true,
                    fillColor: col.card,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: col.border)),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: col.border)),
                  ),
                ),
                const SizedBox(height: 14),

                // ── Artist (optional) ──
                Text('ARTIST (OPTIONAL)',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                        color: col.muted)),
                const SizedBox(height: 6),
                TextField(
                  controller: _artistCtrl,
                  maxLength: 60,
                  style: GoogleFonts.dmSans(color: col.text),
                  decoration: InputDecoration(
                    hintText: 'Who performs this track?',
                    hintStyle: GoogleFonts.dmSans(color: col.muted.withOpacity(0.6)),
                    counterText: '',
                    filled: true,
                    fillColor: col.card,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: col.border)),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: col.border)),
                  ),
                ),
                const SizedBox(height: 14),

                // ── Category ──
                Text('CATEGORY',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                        color: col.muted)),
                const SizedBox(height: 8),
                if (!_pickingNewCategory)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final c in chipOptions)
                        GestureDetector(
                          onTap: () => setState(() => _category = c),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              color: _category == c
                                  ? AppConstants.goldColor
                                  : col.card,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                  color: _category == c
                                      ? AppConstants.goldColor
                                      : col.border),
                            ),
                            child: Text(
                              '${bgmCategoryEmoji(c)} $c',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: _category == c
                                      ? Colors.black
                                      : col.muted),
                            ),
                          ),
                        ),
                      GestureDetector(
                        onTap: () => setState(() => _pickingNewCategory = true),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: Colors.transparent,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                                color: AppConstants.goldColor.withOpacity(0.5)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.add_rounded,
                                  size: 15, color: AppConstants.goldColor),
                              const SizedBox(width: 4),
                              Text('New category',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: AppConstants.goldColor)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _newCatCtrl,
                          autofocus: true,
                          maxLength: 24,
                          style: GoogleFonts.dmSans(color: col.text),
                          decoration: InputDecoration(
                            hintText: 'e.g. Classical',
                            hintStyle:
                                GoogleFonts.dmSans(color: col.muted.withOpacity(0.6)),
                            counterText: '',
                            filled: true,
                            fillColor: col.card,
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: col.border)),
                            enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(color: col.border)),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Back to suggestions',
                        icon: Icon(Icons.close_rounded, color: col.muted),
                        onPressed: () =>
                            setState(() => _pickingNewCategory = false),
                      ),
                    ],
                  ),
                const SizedBox(height: 16),

                // ── File ──
                Text('MUSIC FILE',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                        color: col.muted)),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: _submitting ? null : _pickFile,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 16),
                    decoration: BoxDecoration(
                      color: _file != null
                          ? AppConstants.goldColor.withOpacity(0.08)
                          : col.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: _file != null
                              ? AppConstants.goldColor.withOpacity(0.5)
                              : col.border),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _file != null
                              ? Icons.audio_file_rounded
                              : Icons.upload_file_rounded,
                          color: AppConstants.goldColor,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _fileName ?? 'Choose an audio file (MP3, M4A, WAV…)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 13,
                                color: _file != null ? col.text : col.muted),
                          ),
                        ),
                        if (_probing)
                          const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                        if (_file != null && !_probing)
                          Text(
                            [
                              _fmtSize(_file!.lengthSync()),
                              if ((_durationSec ?? 0) > 0)
                                '${(_durationSec! ~/ 60)}:${((_durationSec! % 60).toString().padLeft(2, '0'))}',
                            ].join(' • '),
                            style: GoogleFonts.dmSans(
                                fontSize: 11, color: col.muted),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ── Submit ──
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: _submitting ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      disabledBackgroundColor:
                          AppConstants.goldColor.withOpacity(0.4),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.black))
                        : const Icon(Icons.cloud_upload_rounded,
                            color: Colors.black),
                    label: Text(
                      _submitting
                          ? (_status.isEmpty ? 'Uploading…' : _status)
                          : 'Add to Library',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: Colors.black),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
