// ignore_for_file: use_build_context_synchronously, deprecated_member_use

// Task 66 — Admin "Mood Wallpapers" manager.
//
// The poetry/ghazal editor pulls its background wallpapers from the
// `wallpapers` table (grouped by mood). The admin can:
//   • add new wallpapers (pick an image → choose or invent a mood),
//   • pause / resume existing ones (paused = hidden from the editor),
//   • delete them permanently (row + storage file removed).
// Files live under post_media/wallpapers/<mood>/… (public bucket, BGM model).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

class WallpapersAdminPage extends StatefulWidget {
  const WallpapersAdminPage({super.key});

  @override
  State<WallpapersAdminPage> createState() => _WallpapersAdminPageState();
}

class _WallpapersAdminPageState extends State<WallpapersAdminPage> {
  final SupabaseService _service = SupabaseService.instance;
  List<Map<String, dynamic>>? _items;
  bool _uploading = false;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await _service.getAllWallpapers();
    if (mounted) setState(() => _items = rows);
  }

  String _moodEmoji(String mood) =>
      const {
        'Love': '❤️', 'Sad': '😢', 'Motivation': '🔥', 'Night': '🌙',
        'Nature': '🌿', 'Festive': '✨', 'Devotional': '🪔', 'Royal': '👑',
      }[mood] ?? '🎨';

  Future<void> _addWallpaper() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 1440,
      imageQuality: 88,
    );
    if (picked == null || !mounted) return;

    final mood = await _pickMood();
    if (mood == null || !mounted) return;

    setState(() => _uploading = true);
    final err = await _service.addWallpaper(mood: mood, file: File(picked.path));
    if (!mounted) return;
    setState(() => _uploading = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      content: Text(
        err ?? 'Wallpaper added to ${_moodEmoji(mood)} $mood.',
        style: GoogleFonts.dmSans(color: Colors.white),
      ),
      backgroundColor: err == null ? AppConstants.inkColor : Colors.redAccent,
    ));
    if (err == null) _load();
  }

  Future<String?> _pickMood() {
    final col = AppColors.of(context);
    String custom = '';
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Choose the mood',
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
                const SizedBox(height: 4),
                Text('Writers see this as a filter chip in the editor',
                    style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in SupabaseService.kWallpaperMoods)
                      ActionChip(
                        label: Text('${_moodEmoji(m)} $m',
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.w600, color: col.text)),
                        backgroundColor: col.card,
                        side: BorderSide(color: col.border),
                        onPressed: () => Navigator.pop(ctx, m),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  decoration: InputDecoration(
                    hintText: 'Or type a new mood (e.g. Rain)',
                    isDense: true,
                    filled: true,
                    fillColor: col.card,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: col.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: col.border),
                    ),
                  ),
                  style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
                  onChanged: (v) => setSheet(() => custom = v.trim()),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: custom.isEmpty
                        ? null
                        : () => Navigator.pop(ctx, custom),
                    child: Text('Use this custom mood',
                        style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggle(Map<String, dynamic> wp) async {
    final id = wp['id']?.toString() ?? '';
    final active = wp['is_active'] == true;
    setState(() => _busyId = id);
    final err = await _service.setWallpaperActive(id, !active);
    if (!mounted) return;
    setState(() => _busyId = null);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(err, style: GoogleFonts.dmSans(color: Colors.white)),
        backgroundColor: Colors.redAccent,
      ));
      return;
    }
    await _load();
  }

  Future<void> _delete(Map<String, dynamic> wp) async {
    final id = wp['id']?.toString() ?? '';
    final mood = (wp['mood'] ?? '') as String;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete wallpaper?',
            style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: Text(
          'The ${_moodEmoji(mood)} $mood wallpaper will be removed from the editor permanently.',
          style: GoogleFonts.dmSans(fontSize: 13.5, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete',
                style: TextStyle(
                    color: Colors.red.shade600, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busyId = id);
    final err = await _service.deleteWallpaper(
        id, wp['file_path']?.toString());
    if (!mounted) return;
    setState(() => _busyId = null);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(err, style: GoogleFonts.dmSans(color: Colors.white)),
        backgroundColor: Colors.redAccent,
      ));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      content: Text('Wallpaper deleted.',
          style: GoogleFonts.dmSans(color: Colors.white)),
      backgroundColor: AppConstants.inkColor,
    ));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final items = _items;

    // Group by mood (insertion order = alphabetical from the query).
    final grouped = <String, List<Map<String, dynamic>>>{};
    if (items != null) {
      for (final w in items) {
        grouped.putIfAbsent((w['mood'] ?? 'Other') as String, () => []).add(w);
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Mood Wallpapers',
                        style: GoogleFonts.playfairDisplay(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: col.text)),
                    Text(
                        'Backgrounds writers pick in the poetry & ghazal editor, grouped by mood.',
                        style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.goldColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              icon: _uploading
                  ? const SizedBox(
                      width: 16, height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: Text(
                _uploading ? 'Uploading…' : 'Add Wallpaper',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold),
              ),
              onPressed: _uploading ? null : _addWallpaper,
            ),
          ),
        ),
        Expanded(
          child: items == null
              ? const Center(
                  child: CircularProgressIndicator(color: AppConstants.goldColor))
              : items.isEmpty
                  ? Center(
                      child: Text('No wallpapers yet — add the first one.',
                          style: GoogleFonts.dmSans(color: col.muted)),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      children: [
                        for (final entry in grouped.entries) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
                            child: Text(
                              '${_moodEmoji(entry.key)} ${entry.key}  ·  ${entry.value.length}',
                              style: GoogleFonts.dmSans(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.6,
                                color: AppConstants.goldColor,
                              ),
                            ),
                          ),
                          for (final wp in entry.value)
                            _buildWallpaperRow(col, wp),
                        ],
                      ],
                    ),
        ),
      ],
    );
  }

  Widget _buildWallpaperRow(AppColors col, Map<String, dynamic> wp) {
    final id = wp['id']?.toString() ?? '';
    final url = (wp['image_url'] ?? '') as String;
    final title = (wp['title'] ?? '').toString();
    final active = wp['is_active'] == true;
    final busy = _busyId == id;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 56,
              height: 56,
              color: col.border.withOpacity(0.25),
              child: url.isNotEmpty
                  ? Image.network(
                      url,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Icon(
                          Icons.broken_image_outlined,
                          color: Colors.white38),
                    )
                  : const Icon(Icons.image_outlined, color: Colors.white38),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.isNotEmpty ? title : 'Wallpaper',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: col.text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: active
                        ? Colors.green.withOpacity(0.12)
                        : Colors.orange.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    active ? 'Live in editor' : 'Paused',
                    style: GoogleFonts.dmSans(
                      fontSize: 10.5,
                      fontWeight: FontWeight.bold,
                      color: active
                          ? Colors.green.shade600
                          : Colors.orange.shade700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          if (busy)
            const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2))
          else ...[
            IconButton(
              tooltip: active ? 'Pause (hide from editor)' : 'Resume',
              icon: Icon(
                active
                    ? Icons.pause_circle_outline_rounded
                    : Icons.play_circle_outline_rounded,
                color: active ? Colors.orange.shade600 : Colors.green.shade600,
                size: 22,
              ),
              onPressed: () => _toggle(wp),
            ),
            IconButton(
              tooltip: 'Delete permanently',
              icon: Icon(Icons.delete_outline_rounded,
                  color: Colors.red.shade400, size: 21),
              onPressed: () => _delete(wp),
            ),
          ],
        ],
      ),
    );
  }
}
