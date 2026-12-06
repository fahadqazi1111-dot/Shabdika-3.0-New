// lib/screens/live/live_bgm_sheet.dart
//
// Shabdika 3.0 LIVE — host Background Music picker (redesigned).
//
// Lets any host/co-host pick a track from the admin-managed `bgm_tracks`
// catalog or any file on their device and play it during the session.
// Playback goes through VoiceBgmService (Zego media player aux mixing) so
// EVERYONE in the room hears the music; the slider here adjusts only the
// music level — microphone audio is untouched.
//
// Layout: gradient header → now-playing card (equalizer + volume) → device
// pick card → category chips → track cards. Fully theme-aware.

import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../data/bgm_catalog.dart';
import '../../services/supabase_service.dart';
import '../../services/voice_bgm_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

class LiveBgmSheet extends StatefulWidget {
  const LiveBgmSheet({super.key});

  @override
  State<LiveBgmSheet> createState() => _LiveBgmSheetState();
}

class _LiveBgmSheetState extends State<LiveBgmSheet> {
  String _filterCategory = 'All';

  static String _fmt(int sec) {
    if (sec <= 0) return '';
    return '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';
  }

  /// Lets the host play their OWN music: opens the system picker
  /// (Gallery / Files — audio) and plays the chosen file room-wide via the
  /// same aux mixer the catalog tracks use. Nothing is uploaded.
  Future<void> _pickDeviceMusic() async {
    final bgm = VoiceBgmService.instance;
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.audio,
        withData: false,
      );
      final file = res?.files.single;
      final path = file?.path;
      if (path == null || path.isEmpty) return; // user cancelled
      final ok = await bgm.playLocal(file!.name, path);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(bgm.error.value ?? 'Could not play this file'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not open the file picker'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final bgm = VoiceBgmService.instance;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.82),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(col),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Now playing + volume — shown only while a track is
                    // selected.
                    ValueListenableBuilder<BgmTrack?>(
                      valueListenable: bgm.track,
                      builder: (_, t, __) =>
                          t == null
                              ? const SizedBox.shrink()
                              : _buildNowPlaying(col, t),
                    ),
                    const SizedBox(height: 12),
                    _buildDevicePickCard(col),
                    const SizedBox(height: 4),
                    _buildErrorLine(col),
                    const SizedBox(height: 4),
                    _buildCatalog(col),
                    const SizedBox(height: 10),
                  ],
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: SizedBox(
                  height: MediaQuery.of(context).padding.bottom),
            ),
          ],
        ),
      ),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────
  Widget _buildHeader(AppColors col) {
    final bgm = VoiceBgmService.instance;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 14, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppConstants.inkColor.withValues(alpha: 0.94),
            const Color(0xFF8B1FC7).withValues(alpha: 0.88),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.music_note_rounded,
                    color: AppConstants.goldColor, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Background Music',
                        style: GoogleFonts.dmSans(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w900,
                            color: Colors.white)),
                    const SizedBox(height: 2),
                    Text(
                        'Everyone in the room hears it — your mic stays clear.',
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color:
                                Colors.white.withValues(alpha: 0.75))),
                  ],
                ),
              ),
              // Stop while active.
              ValueListenableBuilder<BgmTrack?>(
                valueListenable: bgm.track,
                builder: (_, t, __) => t == null
                    ? const SizedBox.shrink()
                    : _HeaderPillButton(
                        icon: Icons.stop_rounded,
                        label: 'Stop',
                        color: Colors.white,
                        onTap: () async {
                          await bgm.stop();
                          if (mounted && context.mounted) {
                            Navigator.of(context).pop();
                          }
                        },
                      ),
              ),
              const SizedBox(width: 6),
              _HeaderPillButton(
                icon: Icons.close_rounded,
                label: '',
                color: Colors.white,
                onTap: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Now playing card (equalizer + volume) ────────────────────────────────
  Widget _buildNowPlaying(AppColors col, BgmTrack t) {
    final bgm = VoiceBgmService.instance;
    final isDevice = t.id.startsWith('device:');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              AppConstants.goldColor.withValues(alpha: 0.16),
              AppConstants.goldColor.withValues(alpha: 0.06),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
              color: AppConstants.goldColor.withValues(alpha: 0.45)),
        ),
        child: Column(
          children: [
            Row(
              children: [
                const AnimatedEqualizer(color: AppConstants.goldColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                            color: col.text),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isDevice
                            ? 'Your file · plays on loop for the room'
                            : [
                                if (t.artist.isNotEmpty) t.artist,
                                t.category,
                                if (_fmt(t.durationSec).isNotEmpty)
                                  _fmt(t.durationSec),
                              ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: col.muted),
                      ),
                    ],
                  ),
                ),
                // Play / pause toggle.
                ValueListenableBuilder<bool>(
                  valueListenable: bgm.playing,
                  builder: (_, playing, __) => Material(
                    color: AppConstants.goldColor,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => playing ? bgm.pause() : bgm.resume(),
                      child: Padding(
                        padding: const EdgeInsets.all(9),
                        child: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 22,
                          color: const Color(0xFF3A2500),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            // Volume — music only; the mic is never touched.
            ValueListenableBuilder<int>(
              valueListenable: bgm.volume,
              builder: (_, vol, __) => Row(
                children: [
                  Icon(
                      vol == 0
                          ? Icons.volume_off_rounded
                          : vol < 80
                              ? Icons.volume_down_rounded
                              : Icons.volume_up_rounded,
                      size: 18,
                      color: col.muted),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        activeTrackColor: AppConstants.goldColor,
                        inactiveTrackColor: col.inputFill,
                        thumbColor: AppConstants.goldColor,
                        thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 7),
                        overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 14),
                      ),
                      child: Slider(
                        value: vol.toDouble(),
                        min: 0,
                        max: 200,
                        onChanged: (v) => bgm.setVolume(v.round()),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 34,
                    child: Text('${(vol / 2).round()}%',
                        textAlign: TextAlign.end,
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: col.muted)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Device pick card ─────────────────────────────────────────────────────
  Widget _buildDevicePickCard(AppColors col) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _pickDeviceMusic,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                  color: AppConstants.goldColor.withValues(alpha: 0.55),
                  width: 1.2),
              color: AppConstants.goldColor.withValues(alpha: 0.07),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.library_music_rounded,
                      size: 19, color: AppConstants.goldColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Pick music from your device',
                          style: GoogleFonts.dmSans(
                              fontSize: 13,
                              fontWeight: FontWeight.w900,
                              color: col.text)),
                      const SizedBox(height: 2),
                      Text('Gallery / Files · MP3, M4A, WAV…',
                          style: GoogleFonts.dmSans(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: col.muted)),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded,
                    color: AppConstants.goldColor),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Error line ───────────────────────────────────────────────────────────
  Widget _buildErrorLine(AppColors col) {
    final bgm = VoiceBgmService.instance;
    return ValueListenableBuilder<String?>(
      valueListenable: bgm.error,
      builder: (_, err, __) => err == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: Colors.redAccent.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded,
                        size: 16, color: Colors.redAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(err,
                          style: GoogleFonts.dmSans(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.redAccent)),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  // ── Catalog ──────────────────────────────────────────────────────────────
  Widget _buildCatalog(AppColors col) {
    return StreamBuilder<List<BgmTrack>>(
      stream: SupabaseService.instance.getBgmTracksStream(),
      initialData: SupabaseService.instance.getCachedBgmTracks(),
      builder: (context, snap) {
        final allTracks = (snap.data ?? const <BgmTrack>[])
            .toList()
          ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

        // Dynamic category chips (only categories that actually have tracks).
        final categories = <String>{'All'};
        for (final t in allTracks) {
          if (t.category.trim().isNotEmpty) categories.add(t.category);
        }
        // Keep the filter valid when the catalog shrinks.
        if (!categories.contains(_filterCategory)) _filterCategory = 'All';
        final tracks = _filterCategory == 'All'
            ? allTracks
            : allTracks
                .where((t) => t.category == _filterCategory)
                .toList(growable: false);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (allTracks.isEmpty) ...[
              const SizedBox(height: 22),
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.library_music_rounded,
                        size: 36, color: col.muted.withValues(alpha: 0.55)),
                    const SizedBox(height: 10),
                    Text('No tracks yet',
                        style: GoogleFonts.dmSans(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: col.text)),
                    const SizedBox(height: 4),
                    Text('An admin can add music in the dashboard — or play '
                        'a file from your device above.',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: col.muted)),
                  ],
                ),
              ),
            ] else ...[
              const SizedBox(height: 14),
              // Category chips.
              SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final c = categories.elementAt(i);
                    final sel = _filterCategory == c;
                    return GestureDetector(
                      onTap: () => setState(() => _filterCategory = c),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 13, vertical: 6),
                        decoration: BoxDecoration(
                          color: sel
                              ? AppConstants.inkColor
                              : col.inputFill,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: sel
                                  ? AppConstants.inkColor
                                  : col.border,
                              width: 1),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(bgmCategoryEmoji(c), style:
                                const TextStyle(fontSize: 11)),
                            const SizedBox(width: 5),
                            Text(c,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: sel ? Colors.white : col.text)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              // Track cards.
              if (tracks.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(18),
                  child: Text('Nothing in this category yet.',
                      style: GoogleFonts.dmSans(
                          fontSize: 12, color: col.muted)),
                )
              else
                ...tracks.map((t) => _TrackCard(
                      track: t,
                      fmt: _fmt,
                    )),
            ],
          ],
        );
      },
    );
  }
}

// ── Header pill button ───────────────────────────────────────────────────────
class _HeaderPillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  const _HeaderPillButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: color),
              if (label.isNotEmpty) ...[
                const SizedBox(width: 4),
                Text(label,
                    style: GoogleFonts.dmSans(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: color)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ── Track card ───────────────────────────────────────────────────────────────
class _TrackCard extends StatelessWidget {
  final BgmTrack track;
  final String Function(int) fmt;
  const _TrackCard({required this.track, required this.fmt});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final bgm = VoiceBgmService.instance;
    final subtitle = [
      if (track.artist.isNotEmpty) track.artist,
      track.category,
      if (fmt(track.durationSec).isNotEmpty) fmt(track.durationSec),
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: ValueListenableBuilder<BgmTrack?>(
        valueListenable: bgm.track,
        builder: (_, cur, __) {
          final isCur = cur?.id == track.id;
          return ValueListenableBuilder<bool>(
            valueListenable: bgm.playing,
            builder: (_, playing, ___) {
              final isPlaying = isCur && playing;
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: isCur
                      ? AppConstants.goldColor.withValues(alpha: 0.1)
                      : col.inputFill,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: isCur
                          ? AppConstants.goldColor.withValues(alpha: 0.5)
                          : col.border,
                      width: isCur ? 1.3 : 1),
                ),
                child: Row(
                  children: [
                    // Play / pause button.
                    Material(
                      color: isPlaying
                          ? AppConstants.goldColor
                          : col.surface,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () =>
                            isCur && playing ? bgm.pause() : bgm.play(track),
                        child: Padding(
                          padding: const EdgeInsets.all(7),
                          child: isPlaying
                              ? const AnimatedEqualizer(
                                  color: Color(0xFF3A2500), compact: true)
                              : ValueListenableBuilder<bool>(
                                  valueListenable: bgm.preparing,
                                  builder: (_, preparing, ____) =>
                                      (isCur && preparing)
                                          ? const SizedBox(
                                              width: 14,
                                              height: 14,
                                              child:
                                                  CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color: AppConstants
                                                          .goldColor))
                                          : Icon(
                                              isCur
                                                  ? Icons
                                                      .play_arrow_rounded
                                                  : Icons
                                                      .play_circle_outline_rounded,
                                              size: 19,
                                              color: isCur
                                                  ? AppConstants.goldColor
                                                  : col.muted),
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: col.text)),
                          if (subtitle.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: col.muted)),
                          ],
                        ],
                      ),
                    ),
                    if (isCur)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppConstants.goldColor.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Text(isPlaying ? 'PLAYING' : 'PAUSED',
                            style: GoogleFonts.dmSans(
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.6,
                                color: AppConstants.goldColor)),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// ── Animated equalizer ───────────────────────────────────────────────────────

/// Four dancing bars — the "music is playing" signature of the sheet.
class AnimatedEqualizer extends StatefulWidget {
  final Color color;
  final bool compact;
  const AnimatedEqualizer(
      {super.key, required this.color, this.compact = false});

  @override
  State<AnimatedEqualizer> createState() => _AnimatedEqualizerState();
}

class _AnimatedEqualizerState extends State<AnimatedEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat();

  static const _heights = [0.55, 0.95, 0.4, 0.8, 0.65, 0.9];

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final barW = widget.compact ? 2.6 : 3.4;
    final maxH = widget.compact ? 15.0 : 20.0;
    return SizedBox(
      width: barW * _heights.length + (_heights.length - 1) * 2.5,
      height: maxH,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = 0; i < _heights.length; i++)
                Transform.scale(
                  scale: 0.6 +
                      0.4 *
                          (0.5 +
                              0.5 *
                                  math.sin(
                                      _ctrl.value * 2 * math.pi + i * 1.1)),
                  alignment: Alignment.center,
                  child: Container(
                    width: barW,
                    height: maxH * _heights[i],
                    decoration: BoxDecoration(
                      color: widget.color,
                      borderRadius: BorderRadius.circular(barW),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
