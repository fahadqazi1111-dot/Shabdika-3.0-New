// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audio_video_progress_bar/audio_video_progress_bar.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../models/post_model.dart';
import '../services/audio_manager.dart';

class SoulfulAudioPlayer extends StatefulWidget {
  final PostModel post;
  const SoulfulAudioPlayer({super.key, required this.post});

  @override
  State<SoulfulAudioPlayer> createState() => _SoulfulAudioPlayerState();
}

class _SoulfulAudioPlayerState extends State<SoulfulAudioPlayer>
    with AutomaticKeepAliveClientMixin {
  final AudioManager _manager = AudioManager.instance;
  double _speed = 1.0;
  Duration? _probedDuration;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _probeDurationIfNeeded();
  }

  // Fetches duration metadata from the URL without playing, so the
  // progress bar shows the correct end time before the user taps play.
  Future<void> _probeDurationIfNeeded() async {
    final d = widget.post.audioDurationSeconds;
    if ((d != null && d > 0) || widget.post.audioUrl == null || widget.post.audioUrl!.isEmpty) return;
    final probe = AudioPlayer();
    try {
      await probe.setUrl(widget.post.audioUrl!);
      final dur = probe.duration;
      if (dur != null && dur.inSeconds > 0 && mounted) {
        setState(() => _probedDuration = dur);
      }
    } catch (_) {} finally {
      probe.dispose();
    }
  }

  Duration get _totalDuration {
    if (_probedDuration != null) return _probedDuration!;
    final d = widget.post.audioDurationSeconds;
    if (d != null && d > 0) return Duration(seconds: d);
    return Duration.zero;
  }

  void _handlePlay() {
    if (widget.post.audioUrl == null || widget.post.audioUrl!.isEmpty) return;
    _manager.play(widget.post);
  }

  void _toggleSpeed() {
    if (!_manager.isActive(widget.post.id)) return;
    setState(() {
      _speed = _speed == 1.0 ? 1.5 : 1.0;
      _manager.player.setSpeed(_speed);
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return StreamBuilder<PlayerState>(
      stream: _manager.player.playerStateStream,
      builder: (context, stateSnap) {
        final isActive = _manager.isActive(widget.post.id);
        final playerState = stateSnap.data;
        final processing = playerState?.processingState;
        final playing = playerState?.playing ?? false;

        return Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: AppColors.of(context).card,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            children: [
              // Progress bar — live when active, empty when inactive
              if (isActive)
                StreamBuilder<Duration?>(
                  stream: _manager.player.positionStream,
                  builder: (context, posSnap) {
                    final position = posSnap.data ?? Duration.zero;
                    final duration = _manager.player.duration ?? Duration.zero;
                    return ProgressBar(
                      progress: position,
                      total: duration,
                      buffered: _manager.player.bufferedPosition,
                      onSeek: _manager.player.seek,
                      baseBarColor: AppConstants.goldColor.withOpacity(0.1),
                      progressBarColor: AppConstants.goldColor,
                      thumbColor: AppConstants.goldColor,
                      thumbRadius: 6,
                      timeLabelTextStyle: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(context).muted),
                    );
                  },
                )
              else
                ProgressBar(
                  progress: Duration.zero,
                  total: _totalDuration,
                  baseBarColor: AppConstants.goldColor.withOpacity(0.1),
                  progressBarColor: AppConstants.goldColor,
                  thumbColor: AppConstants.goldColor,
                  thumbRadius: 6,
                  timeLabelTextStyle: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(context).muted),
                ),

              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    iconSize: 28,
                    icon: Icon(Icons.replay_10, color: AppColors.of(context).ink),
                    onPressed: isActive
                        ? () => _manager.player.seek(_manager.player.position - const Duration(seconds: 10))
                        : null,
                  ),
                  const SizedBox(width: 20),
                  _buildCenterButton(isActive, processing, playing),
                  const SizedBox(width: 20),
                  IconButton(
                    iconSize: 28,
                    icon: Icon(Icons.forward_10, color: AppColors.of(context).ink),
                    onPressed: isActive
                        ? () => _manager.player.seek(_manager.player.position + const Duration(seconds: 10))
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              GestureDetector(
                onTap: _toggleSpeed,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppConstants.goldColor.withOpacity(0.2)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.speed_rounded, size: 16, color: AppConstants.goldColor),
                      const SizedBox(width: 8),
                      Text(
                        "Speed: ${isActive ? _speed : 1.0}x",
                        style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.bold, color: AppConstants.goldColor),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCenterButton(bool isActive, ProcessingState? processing, bool playing) {
    if (isActive && (processing == ProcessingState.loading || processing == ProcessingState.buffering)) {
      return const SizedBox(
        width: 64, height: 64,
        child: Padding(
          padding: EdgeInsets.all(16),
          child: CircularProgressIndicator(color: AppConstants.goldColor, strokeWidth: 3),
        ),
      );
    }

    if (isActive && playing && processing != ProcessingState.completed) {
      return _btn(Icons.pause_rounded, _manager.pause);
    }

    if (isActive && processing == ProcessingState.completed) {
      return _btn(Icons.replay_rounded, () => _manager.player.seek(Duration.zero));
    }

    return _btn(Icons.play_arrow_rounded, _handlePlay);
  }

  Widget _btn(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 64, height: 64,
        decoration: BoxDecoration(color: AppColors.of(context).ink, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: 36),
      ),
    );
  }
}
