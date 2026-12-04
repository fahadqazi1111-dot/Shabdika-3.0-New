// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audioplayers/audioplayers.dart' as ap;

import '../../data/bgm_catalog.dart';
import '../../models/post_model.dart';
import '../../models/sound_model.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../reels/reels_viewer_screen.dart';
import 'media_upload_flow.dart';

/// Task 58 — TikTok-style sound page.
///
/// Shows the sound's creator (avatar + username), full attribution, a
/// preview player and a grid of the public reels that use this sound.
/// "Use This Sound" launches the reel composer with the audio preselected.
class SoundPageScreen extends StatefulWidget {
  final String soundId;
  const SoundPageScreen({super.key, required this.soundId});

  @override
  State<SoundPageScreen> createState() => _SoundPageScreenState();
}

class _SoundPageScreenState extends State<SoundPageScreen> {
  final SupabaseService _service = SupabaseService.instance;
  final ap.AudioPlayer _player = ap.AudioPlayer();
  SoundModel? _sound;
  bool _loading = true;
  bool _playing = false;
  StreamSubscription<void>? _doneSub;

  @override
  void initState() {
    super.initState();
    _doneSub = _player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = false);
    });
    _load();
  }

  @override
  void dispose() {
    _doneSub?.cancel();
    try {
      _player.stop();
      _player.dispose();
    } catch (_) {}
    super.dispose();
  }

  Future<void> _load() async {
    final sound = await _service.getSoundById(widget.soundId);
    if (!mounted) return;
    setState(() {
      _sound = sound;
      _loading = false;
    });
  }

  Future<void> _togglePlay() async {
    final sound = _sound;
    if (sound == null || sound.audioUrl.isEmpty) return;
    try {
      if (_playing) {
        await _player.pause();
        if (mounted) setState(() => _playing = false);
      } else {
        await _player.play(ap.UrlSource(sound.audioUrl));
        if (mounted) setState(() => _playing = true);
      }
    } catch (e) {
      debugPrint('SoundPage play: $e');
      if (mounted) setState(() => _playing = false);
    }
  }

  Future<void> _useThisSound() async {
    final sound = _sound;
    if (sound == null || !mounted) return;
    // Stop preview audio before navigating.
    try {
      await _player.stop();
    } catch (_) {}

    final selection = BgmSelection(
      title: sound.title,
      url: sound.audioUrl,
      durationSec: sound.durationSeconds,
      voiceVolume: 1.0,
      musicVolume: 0.35,
      isCustom: false,
      // NOTE: original sounds pass soundId = null on purpose — publishing the
      // new reel creates a FRESH "original audio" sound attributed to THIS
      // user (TikTok behaviour). The audio URL is still preselected for
      // mixing, so the reel keeps the chosen sound.
      soundId: sound.isOriginal ? null : sound.id,
    );

    // Full reel flow: pick video → studio (sound preloaded) → finalize →
    // publish — everything happens on top of this page.
    await startReelPost(context, initialSound: selection);
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    if (_loading) {
      return Scaffold(
        backgroundColor: col.bg,
        appBar: AppBar(
          backgroundColor: col.surface,
          title: Text('Sound',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold, color: col.text)),
        ),
        body: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    final sound = _sound;
    if (sound == null) {
      return Scaffold(
        backgroundColor: col.bg,
        appBar: AppBar(
          backgroundColor: col.surface,
          title: Text('Sound',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold, color: col.text)),
        ),
        body: Center(
          child: Text('This sound is no longer available.',
              style: GoogleFonts.dmSans(color: col.subtext)),
        ),
      );
    }

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text('Sound',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold, color: col.text)),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ── Sound header ────────────────────────────────────────────
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: col.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: col.border.withValues(alpha: 0.6)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    // Creator DP
                    CircleAvatar(
                      radius: 28,
                      backgroundColor:
                          AppConstants.goldColor.withValues(alpha: 0.12),
                      backgroundImage:
                          (sound.authorImage != null && sound.authorImage!.isNotEmpty)
                              ? NetworkImage(sound.authorImage!)
                              : null,
                      child: (sound.authorImage == null || sound.authorImage!.isEmpty)
                          ? Text(
                              (sound.authorName ?? 'W').isNotEmpty
                                  ? sound.authorName![0].toUpperCase()
                                  : 'W',
                              style: GoogleFonts.dmSans(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: AppConstants.goldColor))
                          : null,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            sound.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: col.text),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            sound.attribution,
                            style: GoogleFonts.dmSans(
                                fontSize: 12.5, color: col.subtext),
                          ),
                          if (sound.usesCount > 0) ...[
                            const SizedBox(height: 2),
                            Text(
                              '${sound.usesCount} reel${sound.usesCount == 1 ? '' : 's'} use this sound',
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5,
                                  color: AppConstants.goldColor,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ],
                      ),
                    ),
                    // Preview play button
                    GestureDetector(
                      onTap: _togglePlay,
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: AppConstants.goldColor.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: AppConstants.goldColor,
                          size: 28,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                // Attribution note + timestamp of the source reel
                Row(
                  children: [
                    Icon(
                      sound.isOriginal
                          ? Icons.copyright_rounded
                          : Icons.library_music_rounded,
                      size: 14,
                      color: col.subtext,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        sound.isOriginal
                            ? 'Original sound by @${sound.authorUsername ?? sound.authorName ?? 'writer'} — published ${TimeUtil.formatExactShort(sound.createdAt)}'
                            : 'From the Shabdika music library',
                        style: GoogleFonts.dmSans(
                            fontSize: 11, color: col.subtext),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                      minimumSize: const Size.fromHeight(46),
                    ),
                    onPressed: _useThisSound,
                    icon: const Icon(Icons.videocam_rounded, size: 20),
                    label: Text('Use This Sound',
                        style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold, fontSize: 15)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // ── Reels using this sound ──────────────────────────────────
          Text(
            'Bytes with this sound',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold, fontSize: 15, color: col.text),
          ),
          const SizedBox(height: 10),
          StreamBuilder<List<PostModel>>(
            stream: _service.getReelsBySoundStream(sound.id),
            builder: (context, snap) {
              final reels = snap.data ?? const <PostModel>[];
              if (reels.isEmpty) {
                return Container(
                  padding: const EdgeInsets.all(28),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    'No Bytes use this sound yet — be the first!',
                    style: GoogleFonts.dmSans(
                        fontSize: 13, color: col.subtext),
                  ),
                );
              }
              return GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: reels.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                  childAspectRatio: 0.62,
                ),
                itemBuilder: (context, i) {
                  final reel = reels[i];
                  final hasCover = reel.coverImageUrl != null &&
                      reel.coverImageUrl!.isNotEmpty;
                  return GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => ReelsViewerScreen(initialPostId: reel.id)),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          hasCover
                              ? Image.network(reel.coverImageUrl!,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Container(
                                      color: Colors.black12))
                              : Container(color: Colors.black12),
                          const Align(
                            alignment: Alignment.center,
                            child: Icon(Icons.play_circle_fill_rounded,
                                size: 34,
                                color: Colors.white70),
                          ),
                          Positioned(
                            left: 6,
                            bottom: 6,
                            child: Text(
                              TimeUtil.formatExactShort(reel.createdAt),
                              style: GoogleFonts.dmSans(
                                  fontSize: 9,
                                  color: Colors.white,
                                  shadows: const [
                                    Shadow(
                                        color: Colors.black54, blurRadius: 4)
                                  ]),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }
}
