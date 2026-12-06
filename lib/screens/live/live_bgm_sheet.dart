// lib/screens/live/live_bgm_sheet.dart
//
// Shabdika 3.0 LIVE — host Background Music picker.
//
// Lets any host/co-host pick a track from the admin-managed `bgm_tracks`
// catalog and play it during the session. Playback goes through
// VoiceBgmService (Zego media player aux mixing) so EVERYONE in the room
// hears the music; the slider here adjusts only the music level — micro
// audio is untouched.

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../data/bgm_catalog.dart';
import '../../services/supabase_service.dart';
import '../../services/voice_bgm_service.dart';
import '../../utils/constants.dart';

class LiveBgmSheet extends StatefulWidget {
  const LiveBgmSheet({super.key});

  @override
  State<LiveBgmSheet> createState() => _LiveBgmSheetState();
}

class _LiveBgmSheetState extends State<LiveBgmSheet> {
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
    final col = Theme.of(context).colorScheme;
    final bgm = VoiceBgmService.instance;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.72),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            // Header + live error line.
            Row(
              children: [
                const SizedBox(width: 16),
                Icon(Icons.music_note_rounded,
                    color: AppConstants.goldColor, size: 20),
                const SizedBox(width: 8),
                Text('Background music',
                    style: GoogleFonts.dmSans(
                        fontSize: 15, fontWeight: FontWeight.w800)),
                const Spacer(),
                ValueListenableBuilder<BgmTrack?>(
                  valueListenable: bgm.track,
                  builder: (_, t, __) => t == null
                      ? const SizedBox.shrink()
                      : TextButton(
                          onPressed: () async {
                            await bgm.stop();
                            if (context.mounted) Navigator.of(context).pop();
                          },
                          child: Text('Stop',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.redAccent)),
                        ),
                ),
                const SizedBox(width: 6),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ValueListenableBuilder<String?>(
                valueListenable: bgm.error,
                builder: (_, err, __) => err == null
                    ? const SizedBox(height: 10)
                    : Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 6),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(err,
                              style: GoogleFonts.dmSans(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.redAccent)),
                        ),
                      ),
              ),
            ),
            // Volume — music only; the mic is never touched.
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
              child: ValueListenableBuilder<int>(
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
                        color: Colors.white.withValues(alpha: 0.75)),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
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
                              fontWeight: FontWeight.w700,
                              color:
                                  Colors.white.withValues(alpha: 0.7))),
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
            Divider(
                height: 10,
                thickness: 0.6,
                color: Colors.white.withValues(alpha: 0.08)),
            // Play your own music — picks a file from Gallery / Files.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: OutlinedButton.icon(
                onPressed: _pickDeviceMusic,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppConstants.goldColor,
                  side: BorderSide(
                      color: AppConstants.goldColor.withOpacity(0.5)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
                icon: const Icon(Icons.library_music_rounded, size: 18),
                label: Text(
                    'Pick music from your device (Gallery / Files)',
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5, fontWeight: FontWeight.w800)),
              ),
            ),
            // Banner for a device-picked file (not part of the catalog).
            ValueListenableBuilder<BgmTrack?>(
              valueListenable: bgm.track,
              builder: (_, t, __) {
                if (t == null || !t.id.startsWith('device:')) {
                  return const SizedBox.shrink();
                }
                return ValueListenableBuilder<bool>(
                  valueListenable: bgm.playing,
                  builder: (_, playing, ___) => Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: AppConstants.goldColor.withOpacity(0.35)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                              playing
                                  ? Icons.graphic_eq_rounded
                                  : Icons.music_note_rounded,
                              size: 18,
                              color: AppConstants.goldColor),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('Your file — ${t.title}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white)),
                          ),
                          InkWell(
                            onTap: () =>
                                playing ? bgm.pause() : bgm.resume(),
                            customBorder: const CircleBorder(),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                  playing
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 20,
                                  color: Colors.white),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
            Flexible(
              child: StreamBuilder<List<BgmTrack>>(
                stream: SupabaseService.instance.getBgmTracksStream(),
                initialData: SupabaseService.instance.getCachedBgmTracks(),
                builder: (context, snap) {
                  final tracks = (snap.data ?? const <BgmTrack>[])
                      .toList()
                      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
                  if (tracks.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.library_music_rounded,
                              size: 34,
                              color: Colors.white.withValues(alpha: 0.35)),
                          const SizedBox(height: 10),
                          Text(
                            'No tracks yet',
                            style: GoogleFonts.dmSans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color:
                                    Colors.white.withValues(alpha: 0.8)),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'An admin can add music in the dashboard.',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                                fontSize: 12,
                                color:
                                    Colors.white.withValues(alpha: 0.55)),
                          ),
                        ],
                      ),
                    );
                  }
                  return ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                    itemCount: tracks.length,
                    itemBuilder: (context, i) {
                      final t = tracks[i];
                      return ValueListenableBuilder<BgmTrack?>(
                        valueListenable: bgm.track,
                        builder: (_, cur, __) => ValueListenableBuilder<bool>(
                          valueListenable: bgm.playing,
                          builder: (_, playing, ___) {
                            final isCur = cur?.id == t.id;
                            final isPlaying = isCur && playing;
                            return ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              leading: Material(
                                color: isPlaying
                                    ? AppConstants.goldColor
                                    : Colors.white.withValues(alpha: 0.1),
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: () =>
                                      isCur && playing ? bgm.pause() : bgm.play(t),
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: AnimatedSwitcher(
                                      duration:
                                          const Duration(milliseconds: 250),
                                      child: isPlaying
                                          ? const _EqualizerIcon(
                                              key: ValueKey('eq'),
                                            )
                                          : Icon(
                                              isCur
                                                  ? Icons
                                                      .play_arrow_rounded
                                                  : Icons
                                                      .play_circle_outline_rounded,
                                              key: const ValueKey('play'),
                                              size: 18,
                                              color: isCur
                                                  ? const Color(0xFF3A2500)
                                                  : Colors.white,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                              title: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white),
                              ),
                              subtitle: Text(
                                [
                                  if (t.artist.isNotEmpty) t.artist,
                                  t.category,
                                  if (_fmt(t.durationSec).isNotEmpty)
                                    _fmt(t.durationSec),
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11.5,
                                    color: Colors.white
                                        .withValues(alpha: 0.55)),
                              ),
                              trailing: isCur && !playing
                                  ? TextButton(
                                      onPressed: bgm.resume,
                                      child: Text('Resume',
                                          style: GoogleFonts.dmSans(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w800,
                                              color:
                                                  AppConstants.goldColor)),
                                    )
                                  : null,
                            );
                          },
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            SizedBox(
                height:
                    MediaQuery.of(context).padding.bottom + 10),
          ],
        ),
      ),
    );
  }
}

/// Tiny three-bar equalizer shown on the currently playing row.
class _EqualizerIcon extends StatelessWidget {
  const _EqualizerIcon({super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 18,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final h in [0.55, 0.9, 0.7])
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.3, end: h),
              duration: const Duration(milliseconds: 420),
              curve: Curves.easeInOut,
              builder: (context, v, _) => Container(
                width: 3,
                height: 18 * v.clamp(0.2, 1.0),
                decoration: BoxDecoration(
                  color: const Color(0xFF3A2500),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              onEnd: () {},
            ),
        ],
      ),
    );
  }
}
