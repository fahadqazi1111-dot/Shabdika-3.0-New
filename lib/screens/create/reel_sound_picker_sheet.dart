// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audioplayers/audioplayers.dart' as ap;

import '../../data/bgm_catalog.dart';
import '../../models/sound_model.dart';
import '../../services/bgm_mixer_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

/// Task 58 — TikTok-style music/sound library for reels.
///
/// Lists every available sound (curated library tracks + original reel
/// audio), lets the user PREVIEW a sound before choosing it, search by
/// title/creator, and returns a `BgmSelection` (with `soundId`) that the
/// reel composer uses for mixing + attribution.
class ReelSoundPickerSheet extends StatefulWidget {
  final BgmSelection? initial;

  const ReelSoundPickerSheet({super.key, this.initial});

  @override
  State<ReelSoundPickerSheet> createState() => _ReelSoundPickerSheetState();
}

class _ReelSoundPickerSheetState extends State<ReelSoundPickerSheet> {
  final SupabaseService _service = SupabaseService.instance;
  final ap.AudioPlayer _preview = ap.AudioPlayer();
  final TextEditingController _searchCtrl = TextEditingController();

  String? _previewingId;
  String? _loadingId; // Task 62 — sound currently downloading for preview
  StreamSubscription<Duration?>? _posSub;
  StreamSubscription<void>? _doneSub;

  String _kind = ''; // '' = all, 'library', 'original'

  @override
  void initState() {
    super.initState();
    _preview.onPlayerStateChanged.listen((state) {
      if (state == ap.PlayerState.stopped || state == ap.PlayerState.completed) {
        if (mounted) setState(() => _previewingId = null);
      }
    });
    _doneSub = _preview.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _previewingId = null);
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _doneSub?.cancel();
    try {
      _preview.stop();
      _preview.dispose();
    } catch (_) {}
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _togglePreview(SoundModel sound) async {
    try {
      if (_previewingId == sound.id) {
        await _preview.stop();
        if (mounted) setState(() => _previewingId = null);
        return;
      }
      if (_loadingId != null) return; // one download at a time
      await _preview.stop();
      if (sound.audioUrl.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text('This sound has no audio file to preview.'),
          ));
        }
        return;
      }
      if (mounted) setState(() => _loadingId = sound.id);
      // Task 62 — download+cache → LOCAL playback (the same proven path the
      // studio mixer uses). Streaming the URL directly failed on device —
      // this fixes "can't play sounds before using them".
      final path = await BgmMixerService().resolveMusicFile(
        BgmSelection(title: sound.title, url: sound.audioUrl),
      );
      if (!mounted) return;
      if (path == null || !File(path).existsSync()) {
        throw Exception('Could not download the sound.');
      }
      await _preview.play(ap.DeviceFileSource(path));
      if (mounted) {
        setState(() {
          _previewingId = sound.id;
          _loadingId = null;
        });
      }
    } catch (e) {
      debugPrint('ReelSoundPicker preview: $e');
      if (mounted) {
        setState(() => _loadingId = null);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Could not play this sound. Try another one.'),
        ));
      }
    }
  }

  void _useSound(SoundModel sound) async {
    // Stop preview before leaving so audio doesn't keep playing on the
    // composer screen.
    try {
      await _preview.stop();
    } catch (_) {}
    final selection = BgmSelection(
      title: sound.title,
      url: sound.audioUrl,
      durationSec: sound.durationSeconds,
      voiceVolume: widget.initial?.voiceVolume ?? 1.0,
      musicVolume: widget.initial?.musicVolume ?? 0.35,
      isCustom: false,
      soundId: sound.id,
    );
    Navigator.pop(context, selection);
  }

  String _fmtDuration(int sec) {
    if (sec <= 0) return '--:--';
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      height: MediaQuery.of(context).size.height * 0.82,
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
            child: Row(
              children: [
                const Icon(Icons.music_note_rounded,
                    color: AppConstants.goldColor, size: 22),
                const SizedBox(width: 10),
                Text("Music library",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: col.text)),
                const Spacer(),
                Text("Tap ▶ to preview",
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: col.subtext)),
              ],
            ),
          ),
          // Search
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                hintText: 'Search sounds and creators…',
                hintStyle: GoogleFonts.dmSans(
                    fontSize: 13, color: col.subtext.withValues(alpha: 0.6)),
                prefixIcon: Icon(Icons.search_rounded,
                    size: 20, color: col.subtext),
                isDense: true,
                filled: true,
                fillColor: col.card,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: col.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: col.border),
                ),
              ),
            ),
          ),
          // Kind tabs
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                _kindChip('All', ''),
                const SizedBox(width: 8),
                _kindChip('Library', 'library'),
                const SizedBox(width: 8),
                _kindChip('Original sounds', 'original'),
              ],
            ),
          ),
          const Divider(height: 16),
          // Sound list
          Expanded(
            child: StreamBuilder<List<SoundModel>>(
              stream: _service.getSoundsStream(
                  kind: _kind.isEmpty ? null : _kind,
                  search: _searchCtrl.text),
              builder: (context, snapshot) {
                final sounds = snapshot.data ?? const <SoundModel>[];
                if (sounds.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.library_music_rounded,
                            size: 44,
                            color: AppConstants.goldColor.withValues(alpha: 0.35)),
                        const SizedBox(height: 12),
                        Text('No sounds yet',
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold, color: col.text)),
                        const SizedBox(height: 4),
                        Text(
                          'Library tracks and original reel sounds appear here.',
                          style:
                              GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
                        ),
                      ],
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                  itemCount: sounds.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 4),
                  itemBuilder: (context, i) {
                    final sound = sounds[i];
                    final isPlaying = _previewingId == sound.id;
                    final isSelected = widget.initial?.soundId == sound.id;
                    return Container(
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppConstants.goldColor.withValues(alpha: 0.08)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: isSelected
                                ? AppConstants.goldColor.withValues(alpha: 0.5)
                                : Colors.transparent),
                      ),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 0),
                        leading: GestureDetector(
                          onTap: () => _togglePreview(sound),
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: AppConstants.goldColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: _loadingId == sound.id
                                ? const SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: AppConstants.goldColor),
                                  )
                                : isPlaying
                                    ? const Icon(Icons.stop_rounded,
                                        color: AppConstants.goldColor, size: 22)
                                    : const Icon(Icons.play_arrow_rounded,
                                        color: AppConstants.goldColor, size: 26),
                          ),
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                sound.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                    color: col.text),
                              ),
                            ),
                            if (sound.isOriginal)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.deepOrangeAccent
                                      .withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text('ORIGINAL',
                                    style: GoogleFonts.dmSans(
                                        fontSize: 8.5,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.deepOrangeAccent,
                                        letterSpacing: 0.5)),
                              ),
                          ],
                        ),
                        subtitle: Text(
                          '${sound.attribution}'
                          '  •  ${_fmtDuration(sound.durationSeconds)}'
                          '${sound.usesCount > 0 ? '  •  ${sound.usesCount} reels' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 11.5, color: col.subtext),
                        ),
                        trailing: TextButton(
                          onPressed: () => _useSound(sound),
                          child: Text('Use',
                              style: GoogleFonts.dmSans(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                  color: AppConstants.goldColor)),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _kindChip(String label, String kind) {
    final selected = _kind == kind;
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: () => setState(() => _kind = kind),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? AppConstants.goldColor.withValues(alpha: 0.15)
              : col.card,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
              color: selected
                  ? AppConstants.goldColor.withValues(alpha: 0.6)
                  : col.border),
        ),
        child: Text(
          label,
          style: GoogleFonts.dmSans(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: selected ? AppConstants.goldColor : col.subtext),
        ),
      ),
    );
  }
}
