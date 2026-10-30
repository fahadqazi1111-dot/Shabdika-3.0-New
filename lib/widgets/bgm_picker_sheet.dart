// ignore_for_file: use_build_context_synchronously, avoid_print

// Background Music picker bottom sheet.
// - Mood tabs (All / Happy / Love / Sad / Calm / Energy / Funny)
// - Tap a track to preview it instantly
// - "Upload your own music" tile for custom background music
// - Returns a BgmSelection to the caller (AudioPublishScreen)

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:file_picker/file_picker.dart' as fp;

import '../data/bgm_catalog.dart';
import '../services/bgm_mixer_service.dart'; // hotfix: preview via download+local file
import '../utils/app_theme.dart';
import '../utils/constants.dart';

class BgmPickerSheet extends StatefulWidget {
  final String voicePath;
  final BgmSelection? initial;

  const BgmPickerSheet({super.key, required this.voicePath, this.initial});

  @override
  State<BgmPickerSheet> createState() => _BgmPickerSheetState();
}

class _BgmPickerSheetState extends State<BgmPickerSheet> {
  String _mood = 'all';
  String? _selectedTrackId;
  String? _customPath;
  String? _customName;
  String? _previewingId; // track id or 'custom'
  String? _loadingId; // hotfix: track currently downloading for preview
  bool _isUploading = false;

  final ap.AudioPlayer _preview = ap.AudioPlayer();

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    if (init != null) {
      if (init.isCustom && init.localPath != null) {
        _customPath = init.localPath;
        _customName = init.title;
      } else {
        for (final t in BgmCatalog.tracks) {
          if (t.url == init.url) _selectedTrackId = t.id;
        }
      }
    }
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

  BgmTrack? get _selectedTrack {
    for (final t in BgmCatalog.tracks) {
      if (t.id == _selectedTrackId) return t;
    }
    return null;
  }

  bool get _hasSelection => _customPath != null || _selectedTrackId != null;

  String _fmt(int sec) {
    final m = (sec ~/ 60).toString();
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  String _moodEmoji(String key) {
    for (final m in BgmCatalog.moods) {
      if (m.key == key) return m.emoji;
    }
    return '🎵';
  }

  Future<void> _stopPreview() async {
    try {
      await _preview.stop();
    } catch (_) {}
    if (mounted) setState(() => _previewingId = null);
  }

  /// Hotfix — remote UrlSource streaming was SILENT on some devices
  /// (Cloudflare/CDN + MediaPlayer quirk). Preview now uses the exact same
  /// download+cache → local-file path the mixer uses; local playback is
  /// proven working in this app (voice notes).
  Future<void> _togglePreviewTrack(BgmTrack t) async {
    if (_previewingId == t.id) {
      await _stopPreview();
      return;
    }
    if (_loadingId != null) return; // one download at a time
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
      if (mounted) {
        setState(() {
          _previewingId = t.id;
          _loadingId = null;
        });
      }
    } catch (e) {
      debugPrint('BGM preview error: $e');
      if (mounted) {
        setState(() => _loadingId = null);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                "Couldn't play the preview. Check your internet connection."),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _previewCustom() async {
    final p = _customPath;
    if (p == null) return;
    if (_previewingId == 'custom') {
      await _stopPreview();
      return;
    }
    try {
      await _preview.play(ap.DeviceFileSource(p));
      if (mounted) setState(() => _previewingId = 'custom');
    } catch (e) {
      print('BGM custom preview error: $e');
    }
  }

  Future<void> _pickCustomMusic() async {
    if (_isUploading) return;
    setState(() => _isUploading = true);
    try {
      // FileType.custom (not FileType.audio) — the generic public.audio UTI
      // crashes UIDocumentPicker on iOS 15+ (see AudioRecorderScreen note).
      final result = await fp.FilePicker.platform.pickFiles(
        type: fp.FileType.custom,
        allowedExtensions: ['mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac', 'opus', 'mp4', 'amr', '3gp'],
        allowMultiple: false,
      );
      if (!mounted) return;
      if (result != null) {
        final path = result.files.single.path;
        final name = result.files.single.name;
        if (path == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Could not read the selected file. Try saving it to Files and picking it from there."),
              behavior: SnackBarBehavior.floating,
            ),
          );
        } else {
          await _stopPreview();
          setState(() {
            _customPath = path;
            _customName = name;
            _selectedTrackId = null;
          });
        }
      }
    } catch (e) {
      print('BGM custom pick error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Could not open music picker: ${e.toString().substring(0, e.toString().length.clamp(0, 120))}"),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _apply() {
    if (!_hasSelection) return;
    final track = _selectedTrack;
    final sel = BgmSelection(
      title: _customPath != null
          ? (_customName ?? 'My music')
          : (track?.title ?? 'Track'),
      url: _customPath != null ? null : track?.url,
      localPath: _customPath,
      voiceVolume: widget.initial?.voiceVolume ?? 1.0,
      musicVolume: widget.initial?.musicVolume ?? 0.35,
      isCustom: _customPath != null,
    );
    Navigator.pop(context, sel);
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final tracks = BgmCatalog.byMood(_mood);

    return Container(
      height: MediaQuery.of(context).size.height * 0.86,
      decoration: BoxDecoration(
        color: col.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                color: col.muted.withOpacity(0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppConstants.goldColor.withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.library_music_rounded,
                        color: AppConstants.goldColor, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text("Background Music",
                            style: GoogleFonts.dmSans(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: col.text)),
                        Text(
                          "${BgmCatalog.tracks.length} royalty-free tracks",
                          style: GoogleFonts.dmSans(
                              fontSize: 11, color: col.muted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: col.muted),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // ── Mood chips ──
            SizedBox(
              height: 40,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                scrollDirection: Axis.horizontal,
                itemCount: BgmCatalog.moods.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final m = BgmCatalog.moods[i];
                  final active = _mood == m.key;
                  return GestureDetector(
                    onTap: () => setState(() => _mood = m.key),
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
                      child: Text(
                        '${m.emoji} ${m.label}',
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: active ? Colors.black : col.muted,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            // ── Track list ──
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: tracks.length + 1, // + custom upload tile
                itemBuilder: (context, i) {
                  if (i == tracks.length) return _buildCustomTile(col);
                  return _buildTrackRow(col, tracks[i]);
                },
              ),
            ),
            // ── Footer ──
            Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
              decoration: BoxDecoration(
                color: col.surface,
                border: Border(top: BorderSide(color: col.border)),
              ),
              child: Column(
                children: [
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: _hasSelection ? _apply : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppConstants.goldColor,
                        disabledBackgroundColor:
                            AppConstants.goldColor.withOpacity(0.3),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.check_rounded,
                          color: Colors.black, size: 20),
                      label: Text(
                        _hasSelection ? "Use This Track" : "Select a track",
                        style: GoogleFonts.dmSans(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.black),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    BgmCatalog.attribution,
                    style: GoogleFonts.dmSans(
                        fontSize: 9, color: col.muted.withOpacity(0.7)),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrackRow(AppColors col, BgmTrack t) {
    final selected = _selectedTrackId == t.id;
    final playing = _previewingId == t.id;
    final loading = _loadingId == t.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: selected
            ? AppConstants.goldColor.withOpacity(0.08)
            : col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected
              ? AppConstants.goldColor.withOpacity(0.5)
              : col.border,
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        leading: GestureDetector(
          onTap: () => _togglePreviewTrack(t),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: playing || loading
                  ? AppConstants.goldColor
                  : AppConstants.goldColor.withOpacity(0.12),
              shape: BoxShape.circle,
            ),
            child: loading
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.black),
                  )
                : Icon(
                    playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    color: playing ? Colors.black : AppConstants.goldColor,
                    size: 22,
                  ),
          ),
        ),
        title: Text(
          t.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: col.text),
        ),
        subtitle: Text(
          '${_moodEmoji(t.mood)} ${_fmt(t.durationSec)}',
          style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
        ),
        trailing: selected
            ? const Icon(Icons.check_circle_rounded,
                color: AppConstants.goldColor, size: 22)
            : null,
        onTap: () => setState(() => _selectedTrackId = t.id),
      ),
    );
  }

  Widget _buildCustomTile(AppColors col) {
    final hasCustom = _customPath != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: hasCustom
            ? AppConstants.goldColor.withOpacity(0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hasCustom
              ? AppConstants.goldColor.withOpacity(0.5)
              : col.muted.withOpacity(0.25),
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        leading: GestureDetector(
          onTap: hasCustom ? _previewCustom : _pickCustomMusic,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _previewingId == 'custom'
                  ? AppConstants.goldColor
                  : AppConstants.goldColor.withOpacity(0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              hasCustom
                  ? (_previewingId == 'custom'
                      ? Icons.stop_rounded
                      : Icons.play_arrow_rounded)
                  : Icons.upload_file,
              color: _previewingId == 'custom'
                  ? Colors.black
                  : AppConstants.goldColor,
              size: 22,
            ),
          ),
        ),
        title: Text(
          hasCustom
              ? (_customName ?? 'My music')
              : "Upload your own music",
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: col.text),
        ),
        subtitle: Text(
          hasCustom ? 'Your music • tap to preview' : 'MP3, WAV, M4A & more',
          style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
        ),
        trailing: _isUploading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppConstants.goldColor),
              )
            : (hasCustom
                ? const Icon(Icons.check_circle_rounded,
                    color: AppConstants.goldColor, size: 22)
                : Icon(Icons.add_circle_outline_rounded,
                    color: col.muted, size: 22)),
        onTap: _pickCustomMusic,
      ),
    );
  }
}
