import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart' as ap; // Task 62: live added-audio preview
import 'package:google_fonts/google_fonts.dart';
import 'package:video_player/video_player.dart'; // Task 61: playable reel preview
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/bgm_mixer_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_font_controller.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../widgets/user_avatar.dart';
import '../../data/bgm_catalog.dart'; // Task 60: select audio on finalize reel
import 'reel_sound_picker_sheet.dart'; // Task 60: all users' reel audios
import 'collab_picker_sheet.dart'; // Shabdika 3.0: collaboration picker

class FinalizePostScreen extends StatefulWidget {
  final PostModel post;
  final String authorName;
  final String? authorImage;
  final String? authorUsername;

  const FinalizePostScreen({
    super.key,
    required this.post,
    required this.authorName,
    this.authorImage,
    this.authorUsername,
  });

  @override
  State<FinalizePostScreen> createState() => _FinalizePostScreenState();
}

class _FinalizePostScreenState extends State<FinalizePostScreen> {
  final TextEditingController _captionController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _captionFocusNode = FocusNode();
  String _visibility = 'public';
  bool _isPublishing = false;
  // Task 54 — age-restricted content: author opts in, post goes to review.
  bool _ageRestricted = false;

  // Task 60 — per-post caption font (the profile-wide "Font" pill was
  // removed; the choice now lives here where the text is actually written).
  late String _captionFont = widget.post.fontStyle ?? 'DM Sans';

  // Task 60 — "Select audio" on the finalize reel: any user's reel audio
  // from the sounds library can be attached here.
  BgmSelection? _audio;
  String? _appliedSoundId; // sound already baked into the uploaded video
  bool _processingAudio = false;
  String _audioPhase = '';

  // Task 61 — audio mixer: true once the user moves either volume slider,
  // so publish re-mixes even when the SOUND ITSELF didn't change (adjusting
  // the mix of the same sound still needs a re-mix from the pre-mix file).
  bool _audioTouched = false;

  // Task 61 — TikTok-style preview: the reel actually plays inside the
  // finalize screen (looping, tap to pause, mute button).
  VideoPlayerController? _previewController;
  bool _previewReady = false;
  bool _previewFailed = false;
  bool _previewMuted = false;
  // Drives the progress bar / play-pause icon. A periodic timer avoids any
  // dependency on the controller's notifier hierarchy.
  Timer? _previewUiTimer;

  // Task 62 — live added-audio preview: the SELECTED sound plays together
  // with the reel preview, and both mixer sliders drive the volumes LIVE
  // (full 0-200% values still apply at publish time via ffmpeg).
  ap.AudioPlayer? _previewMusic;
  bool _musicReady = false;
  
  List<Map<String, dynamic>> _matchingChallenges = [];
  String? _selectedChallengeId;

  // Shabdika 3.0 — Collaboration: uids the creator picked for this post.
  // Only carried on the finalized PostModel (pendingCollabUids); the invites
  // themselves fire inside createPost right after the post is inserted.
  List<String> _collabUids = <String>[];

  List<Map<String, dynamic>> _hashtagSuggestions = [];
  List<UserModel> _mentionSuggestions = [];
  bool _showSuggestions = false;
  bool _isSearchingTags = false;

  List<Map<String, dynamic>> _cachedTrendingHashtags = [];
  List<UserModel> _cachedTrendingUsers = [];
  Timer? _searchDebounceTimer;

  @override
  void initState() {
    super.initState();
    _prefetchSuggestions();
    _loadMatchingChallenges();
    _initAudioSelection();
    // Task 61 — autoplay the uploaded reel in the finalize preview.
    if (widget.post.type == 'reel') _initPreviewPlayer();
    // When the caption field gets focus, scroll to top so the suggestion
    // overlay (above the keyboard) is clearly visible.
    _captionFocusNode.addListener(() {
      if (_captionFocusNode.hasFocus) {
        Future.delayed(const Duration(milliseconds: 300), () {
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOut,
            );
          }
        });
      }
    });
  }

  Future<void> _prefetchSuggestions() async {
    final tags = await SupabaseService.instance.searchHashtags('');
    final users = await SupabaseService.instance.searchUsersForMention('');
    if (mounted) setState(() { _cachedTrendingHashtags = tags; _cachedTrendingUsers = users; });
  }

  Future<void> _loadMatchingChallenges() async {
    final challenges = await SupabaseService.instance.getJoinedChallengesByCategory(widget.post.category);
    if (mounted) {
      setState(() {
        _matchingChallenges = challenges;
        if (challenges.isNotEmpty) {
          // Auto-select if there's only one? Or let user choose.
          // For trust, let's auto-select the first one if available.
          _selectedChallengeId = challenges.first['id'];
        }
      });
    }
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _previewUiTimer?.cancel();
    _previewController?.dispose(); // Task 61 — release the preview player
    try { _previewMusic?.dispose(); } catch (_) {} // Task 62 — release music preview
    _captionController.dispose();
    _scrollController.dispose();
    _captionFocusNode.dispose();
    super.dispose();
  }

  /// Task 60 — if the reel already carries a sound (picked inside the reel
  /// studio), show it as the current selection on the finalize screen too.
  Future<void> _initAudioSelection() async {
    final sid = widget.post.soundId;
    if (sid == null || sid.isEmpty) return;
    _appliedSoundId = sid;
    try {
      final sound = await SupabaseService.instance.getSoundById(sid);
      if (!mounted || sound == null) return;
      setState(() {
        _audio = BgmSelection(
          title: sound.title,
          url: sound.audioUrl,
          durationSec: sound.durationSeconds,
          voiceVolume: 1.0,
          musicVolume: 0.35,
          isCustom: false,
          soundId: sound.id,
        );
      });
      // Task 62 — if the reel preview is already running, start the added
      // audio too (this call and _initPreviewPlayer race each other).
      if (_previewReady) _restartPreviewMusic();
    } catch (_) {
      // sound row vanished — the row still shows the default subtitle
    }
  }

  // ── Task 61 — playable TikTok-style preview ──────────────────────────────

  /// Boots the looping preview player from the uploaded reel (falls back to
  /// the pre-mix file when the remote URL is missing). Autoplays with sound;
  /// the user can pause via tap and mute via the button.
  Future<void> _initPreviewPlayer() async {
    final remote = widget.post.videoUrl;
    final local = widget.post.localVideoPath;
    VideoPlayerController? c;
    if (remote != null && remote.isNotEmpty) {
      c = VideoPlayerController.networkUrl(Uri.parse(remote));
    } else if (local != null && local.isNotEmpty && File(local).existsSync()) {
      c = VideoPlayerController.file(File(local));
    } else {
      return; // nothing playable — the static cover stays visible
    }
    try {
      await c.initialize();
      if (!mounted) {
        await c.dispose();
        return;
      }
      await c.setLooping(true);
      await c.play();
      setState(() {
        _previewController = c;
        _previewReady = true;
      });
      // Capture a NON-NULL local: Dart cannot promote the mutable nullable
      // `c` inside a closure, so `c.value` below would be a compile error.
      final player = c;
      _previewUiTimer?.cancel();
      _previewUiTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!mounted || !player.value.isInitialized) return;
        setState(() {}); // refresh progress bar + play/pause icon
        _syncMusicWithVideo(player); // Task 62 — keep the music glued to the video
      });
      // Task 62 — play the SELECTED sound together with the video (live mix).
      _restartPreviewMusic();
    } catch (e) {
      debugPrint('FinalizePost preview player: $e');
      try { await c.dispose(); } catch (_) {}
      if (mounted) setState(() => _previewFailed = true);
    }
  }

  void _togglePreviewPlay() {
    final c = _previewController;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.isPlaying) {
      c.pause();
      try { _previewMusic?.pause(); } catch (_) {} // Task 62 — pause together
    } else {
      c.play();
      if (_musicReady) {
        try { _previewMusic?.resume(); } catch (_) {} // Task 62 — resume together
      }
    }
  }

  void _togglePreviewMute() {
    final c = _previewController;
    if (c == null || !c.value.isInitialized) return;
    setState(() => _previewMuted = !_previewMuted);
    _applyPreviewVolumes(); // Task 62 — mute/unmute BOTH players
  }

  // ── Task 62 — live added-audio preview ────────────────────────────

  /// (Re)starts the selected sound alongside the reel preview. Plays from a
  /// downloaded+cached LOCAL file (the same proven path the publish mixer
  /// uses) and loops on its own while the reel loops. Volume follows the
  /// mixer sliders live.
  Future<void> _restartPreviewMusic() async {
    final a = _audio;
    if (a == null) return;
    try { await _previewMusic?.stop(); } catch (_) {}
    try { await _previewMusic?.dispose(); } catch (_) {}
    _previewMusic = null;
    _musicReady = false;
    final p = ap.AudioPlayer();
    try {
      String? path;
      try {
        path = await BgmMixerService().resolveMusicFile(a);
      } catch (_) {}
      if (!mounted) {
        try { await p.dispose(); } catch (_) {}
        return;
      }
      if (path == null || !File(path).existsSync()) {
        // Sound could not be fetched — the publish-time mixer will retry;
        // the video preview keeps playing its own audio meanwhile.
        try { await p.dispose(); } catch (_) {}
        return;
      }
      await p.setReleaseMode(ap.ReleaseMode.loop);
      await p.setVolume(_previewMuted ? 0.0 : a.musicVolume.clamp(0.0, 1.0).toDouble());
      await p.play(ap.DeviceFileSource(path));
      if (!mounted) {
        try { await p.dispose(); } catch (_) {}
        return;
      }
      setState(() {
        _previewMusic = p;
        _musicReady = true;
      });
      // Stay in step with the video: if the reel is paused right now, the
      // music waits too (resumes together via the sync timer).
      final video = _previewController;
      if (video != null && video.value.isInitialized && !video.value.isPlaying) {
        await p.pause();
      }
    } catch (e) {
      debugPrint('FinalizePost music preview: $e');
      try { await p.dispose(); } catch (_) {}
    }
  }

  /// Keeps the added audio glued to the video: pause/resume together. The
  /// music loops independently (ReleaseMode.loop), so no restart is needed
  /// when the reel wraps around.
  void _syncMusicWithVideo(VideoPlayerController video) {
    final music = _previewMusic;
    if (music == null || !_musicReady) return;
    try {
      if (video.value.isPlaying) {
        if (music.state != ap.PlayerState.playing) music.resume();
      } else {
        if (music.state == ap.PlayerState.playing) music.pause();
      }
    } catch (_) {}
  }

  /// Pushes the current mixer values into BOTH preview players. Flutter
  /// volume caps at 1.0 — slider values above 100% fully apply only in the
  /// publish-time ffmpeg re-mix.
  void _applyPreviewVolumes() {
    final a = _audio;
    final video = _previewController;
    final music = _previewMusic;
    final double vVol = _previewMuted ? 0.0 : (a?.voiceVolume ?? 1.0).clamp(0.0, 1.0).toDouble();
    final double mVol = _previewMuted ? 0.0 : (a?.musicVolume ?? 0.35).clamp(0.0, 1.0).toDouble();
    try {
      if (video != null && video.value.isInitialized) video.setVolume(vVol);
      if (music != null && _musicReady) music.setVolume(mVol);
    } catch (_) {}
  }

  /// Task 61 — TikTok-style tall 9:16 preview box for reels. Shows the
  /// ACTUAL uploaded video playing (looped), not a static cover image.
  Widget _buildReelPreview(AppColors col) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 340,
          width: double.infinity,
          alignment: Alignment.center,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.all(10),
          child: _previewReady && _previewController != null
              ? Stack(
                  alignment: Alignment.center,
                  children: [
                    // Tap target + video, constrained to 9:16-ish like TikTok.
                    GestureDetector(
                      onTap: _togglePreviewPlay,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: AspectRatio(
                          aspectRatio: _previewController!.value.aspectRatio > 0
                              ? _previewController!.value.aspectRatio
                              : 9 / 16,
                          child: VideoPlayer(_previewController!),
                        ),
                      ),
                    ),
                    // Pause indicator (tap anywhere resumes).
                    if (!_previewController!.value.isPlaying)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.45),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.play_arrow_rounded,
                            color: Colors.white, size: 40),
                      ),
                    // Mute toggle.
                    Positioned(
                      right: 14,
                      bottom: 14,
                      child: GestureDetector(
                        onTap: _togglePreviewMute,
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.55),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            _previewMuted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    // Progress bar.
                    Positioned(
                      left: 14,
                      right: 14,
                      bottom: 6,
                      child: Builder(builder: (context) {
                        final value = _previewController!.value;
                        final dur = value.duration.inMilliseconds;
                        final pos = value.position.inMilliseconds;
                        final double progress =
                            dur > 0 ? (pos / dur).clamp(0.0, 1.0).toDouble() : 0.0;
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 3,
                            backgroundColor: Colors.white24,
                            valueColor: const AlwaysStoppedAnimation(AppConstants.goldColor),
                          ),
                        );
                      }),
                    ),
                  ],
                )
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    if (widget.post.coverImageUrl?.isNotEmpty ?? false)
                      Image(
                        image: ImageUtil.getImageProvider(widget.post.coverImageUrl!),
                        fit: BoxFit.cover,
                      ),
                    Center(
                      child: _previewFailed
                          ? const Icon(Icons.play_circle_fill_rounded,
                              color: Colors.white70, size: 42)
                          : const SizedBox(
                              width: 30,
                              height: 30,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.2, color: Colors.white70),
                            ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.movie_creation_rounded, size: 14, color: col.muted),
            const SizedBox(width: 6),
            Text(
              _previewReady
                  ? 'Reel preview — your current mix plays live on a loop'
                  : 'Reel preview loading…',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
            ),
          ],
        ),
      ],
    );
  }

  // ── Task 61 — audio mixer ─────────────────────────────────────────────────

  /// Volume mixer shown under the "Select audio" row: the user balances the
  /// ORIGINAL video sound against the ADDED audio, exactly like the mixer in
  /// the reel studio. Values ride along with the publish-time re-mix.
  Widget _buildAudioMixer(AppColors col) {
    final a = _audio!;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.tune_rounded,
                  size: 16, color: AppConstants.goldColor),
              const SizedBox(width: 6),
              Text('Audio mixer',
                  style: GoogleFonts.dmSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: AppConstants.goldColor,
                      letterSpacing: 0.4)),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            'Balance your original video sound against the added audio.',
            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
          ),
          const SizedBox(height: 4),
          _mixerSlider(
            col: col,
            icon: Icons.videocam_rounded,
            label: 'Video sound',
            value: a.voiceVolume,
            onChanged: (v) {
              setState(() {
                _audio = _audio!.copyWith(voiceVolume: v);
                _audioTouched = true;
              });
              _applyPreviewVolumes(); // Task 62 — preview follows the slider live
            },
          ),
          _mixerSlider(
            col: col,
            icon: Icons.music_note_rounded,
            label: 'Added audio',
            value: a.musicVolume,
            onChanged: (v) {
              setState(() {
                _audio = _audio!.copyWith(musicVolume: v);
                _audioTouched = true;
              });
              _applyPreviewVolumes(); // Task 62 — preview follows the slider live
            },
          ),
        ],
      ),
    );
  }

  Widget _mixerSlider({
    required AppColors col,
    required IconData icon,
    required String label,
    required double value,
    required ValueChanged<double> onChanged,
  }) {
    String pct(double v) => '${(v * 100).round()}%';
    return Row(
      children: [
        Icon(icon, size: 18, color: col.muted),
        const SizedBox(width: 8),
        SizedBox(
          width: 96,
          child: Text(label,
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.text)),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              value: value.clamp(0.0, 2.0).toDouble(),
              min: 0,
              max: 2,
              divisions: 20,
              label: pct(value),
              activeColor: AppConstants.goldColor,
              inactiveColor: col.border,
              onChanged: _processingAudio ? null : onChanged,
            ),
          ),
        ),
        SizedBox(
          width: 42,
          child: Text(pct(value),
              textAlign: TextAlign.right,
              style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted)),
        ),
      ],
    );
  }

  Future<void> _openAudioPicker() async {
    // Task 62 — free the audio path while the picker is open: pause the reel
    // preview (video + music) so the sound previews are clearly audible.
    final video = _previewController;
    final wasPlaying = video?.value.isPlaying ?? false;
    try { video?.pause(); } catch (_) {}
    try { _previewMusic?.pause(); } catch (_) {}
    final sel = await showModalBottomSheet<BgmSelection>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ReelSoundPickerSheet(initial: _audio),
    );
    if (!mounted) return;
    if (sel != null) {
      setState(() => _audio = sel);
      _restartPreviewMusic(); // Task 62 — swap the added audio live
    }
    if (wasPlaying && video != null && video.value.isInitialized) {
      video.play(); // resume where we left off; the music follows via the timer
    }
  }

  Future<void> _openCaptionFontPicker() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CaptionFontPickerSheet(current: _captionFont, previewText: _captionController.text),
    );
    if (picked != null && mounted) setState(() => _captionFont = picked);
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
    return Scaffold(
      backgroundColor: col.bg,
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: Text("Finalize Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: col.text)),
        backgroundColor: col.surface,
        elevation: 0,
        actions: [
          _isPublishing
              ? const Center(child: Padding(padding: EdgeInsets.all(16), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))))
              : TextButton(
                  onPressed: _publish,
                  child: Text("PUBLISH", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
                ),
        ],
      ),
      body: Stack(
        children: [
          // Scrollable form
          SingleChildScrollView(
            controller: _scrollController,
            padding: EdgeInsets.fromLTRB(24, 0, 24, keyboardHeight + 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Preview card — reels get a TikTok-style tall 9:16 box that
                // actually PLAYS the uploaded video (Task 61); photos and
                // text posts keep the compact strip.
                if (widget.post.type == 'reel')
                  _buildReelPreview(col)
                else
                  Container(
                    height: 140,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: _parseBgColor(widget.post.backgroundColor),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.all(8),
                    child: widget.post.type == 'photo' &&
                            (widget.post.coverImageUrl?.isNotEmpty ?? false)
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image(
                                  image: ImageUtil.getImageProvider(widget.post.coverImageUrl!),
                                  fit: BoxFit.cover,
                                ),
                              ],
                            ),
                          )
                        : Center(
                            child: Text(
                              widget.post.content ?? "",
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: GoogleFonts.getFont(widget.post.fontStyle ?? 'DM Sans', color: Colors.white, fontSize: 12),
                            ),
                          ),
                  ),
                const SizedBox(height: 24),
                Text(
                  widget.post.type == 'reel' ? "Description" : "Caption",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 4),
                Text(
                  widget.post.type == 'reel'
                      ? "Describe your reel — use # for hashtags, @ to mention"
                      : "Use # for hashtags, @ to mention",
                  style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                const SizedBox(height: 8),
                TextField(
                  controller: _captionController,
                  focusNode: _captionFocusNode,
                  maxLines: null,
                  minLines: widget.post.type == 'reel' ? 3 : 1,
                  keyboardType: TextInputType.multiline,
                  onChanged: (_) => _checkAutocompleteTrigger(),
                  style: AppFontController.resolveFont(_captionFont, color: col.text, fontSize: 14.5),
                  decoration: InputDecoration(
                    hintText: widget.post.type == 'reel'
                        ? "Write your reel description… #hashtags #mentions"
                        : "Add a title, hashtags (#), and mentions (@)...",
                    hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 14),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: AppConstants.goldColor)),
                  ),
                ),
                const SizedBox(height: 20),
                // Task 60 — per-post font style for the caption/description.
                _buildFontStyleRow(col),
                // Shabdika 3.0 — Collaboration: pick collaborators for this
                // post (same bordered-row style as the font/audio rows).
                const SizedBox(height: 12),
                _buildCollabRow(col),
                // Task 60 — "Select audio" on the finalize reel: attach any
                // user's reel audio from the sounds library.
                if (widget.post.type == 'reel') ...[
                  const SizedBox(height: 12),
                  _buildAudioRow(col),
                  // Task 61 — volume mixer (video sound vs added audio).
                  if (_audio != null) _buildAudioMixer(col),
                ],
                const SizedBox(height: 20),
                Text("Visibility", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: col.border),
                  ),
                  child: Column(
                    children: [
                      _buildVisibilityOption(id: 'public', icon: Icons.public, title: "Public", subtitle: "Everyone can see this piece"),
                      Divider(height: 1, color: col.border, indent: 56),
                      _buildVisibilityOption(id: 'private', icon: Icons.lock_outline, title: "Private", subtitle: "Only you can see this piece"),
                      Divider(height: 1, color: col.border, indent: 56),
                      _buildVisibilityOption(id: 'draft', icon: Icons.edit_note_rounded, title: "Save as Draft", subtitle: "Keep working on it later"),
                    ],
                  ),
                ),

                const SizedBox(height: 20),
                Text("Age restriction", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: _ageRestricted
                          ? AppConstants.goldColor.withOpacity(0.55)
                          : col.border,
                    ),
                  ),
                  child: SwitchListTile(
                    value: _ageRestricted,
                    onChanged: (val) => setState(() => _ageRestricted = val),
                    activeColor: AppConstants.goldColor,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    secondary: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _ageRestricted
                            ? AppConstants.goldColor.withOpacity(0.12)
                            : col.surface,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.no_adult_content_outlined,
                          color: _ageRestricted
                              ? AppConstants.goldColor
                              : col.muted,
                          size: 20),
                    ),
                    title: Text(
                      "Age-restricted content (18+)",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text),
                    ),
                    subtitle: Text(
                      _ageRestricted
                          ? "Our team will review this post before it goes live — usually within 24 hours"
                          : "Mark mature content — it will be reviewed, then blurred for viewers",
                      style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
                    ),
                  ),
                ),
                
                if (_matchingChallenges.isNotEmpty && _visibility != 'draft') ...[
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Text("Submit to Challenge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16)),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), borderRadius: BorderRadius.circular(4)),
                        child: Text("ACTIVE", style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blue)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  ..._matchingChallenges.map((c) {
                    final id = c['id'] as String;
                    final isSelected = _selectedChallengeId == id;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: isSelected ? Colors.blue.withOpacity(0.03) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: isSelected ? Colors.blue.withOpacity(0.3) : Colors.grey.shade200),
                      ),
                      child: CheckboxListTile(
                        value: isSelected,
                        onChanged: (val) {
                          setState(() => _selectedChallengeId = (val == true) ? id : null);
                        },
                        title: Text(c['title'] ?? 'Challenge', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
                        subtitle: Text("Submit this post to enter the contest", style: GoogleFonts.dmSans(fontSize: 11)),
                        secondary: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), shape: BoxShape.circle),
                          child: const Icon(Icons.emoji_events_rounded, color: Colors.blue, size: 20),
                        ),
                        activeColor: Colors.blue,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      ),
                    );
                  }),
                ],
                const SizedBox(height: 40),
              ],
            ),
          ),

          // Suggestion overlay — floats above the keyboard, never hidden by it.
          if (_showSuggestions)
            Positioned(
              left: 8,
              right: 8,
              bottom: keyboardHeight + 4,
              child: Material(
                elevation: 12,
                borderRadius: BorderRadius.circular(14),
                shadowColor: Colors.black26,
                child: _buildSuggestionsList(),
              ),
            ),
        ],
      ),
    );
  }

  /// Task 60 — per-post caption font row (Instagram-style).
  Widget _buildFontStyleRow(AppColors col) {
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: ListTile(
        onTap: _openCaptionFontPicker,
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppConstants.goldColor.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.font_download_rounded,
              color: AppConstants.goldColor, size: 20),
        ),
        title: Text('Font style', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
        subtitle: Text(
          _captionFont,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppFontController.resolveFont(_captionFont, color: col.muted, fontSize: 12),
        ),
        trailing: const Icon(Icons.chevron_right_rounded, color: AppConstants.mutedColor),
      ),
    );
  }

  /// Shabdika 3.0 — Collaboration: opens the multi-select picker pre-filled
  /// with the current selection (backing out keeps it unchanged).
  Future<void> _openCollabPicker() async {
    _captionFocusNode.unfocus();
    final picked = await CollabPickerSheet.show(context, initialUids: _collabUids);
    if (!mounted) return;
    setState(() => _collabUids = picked);
  }

  /// Shabdika 3.0 — Collaboration row: muted until collaborators are picked.
  Widget _buildCollabRow(AppColors col) {
    final hasCollabs = _collabUids.isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hasCollabs
              ? AppConstants.goldColor.withValues(alpha: 0.55)
              : col.border,
        ),
      ),
      child: ListTile(
        onTap: _openCollabPicker,
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: hasCollabs
                ? AppConstants.goldColor.withValues(alpha: 0.12)
                : col.surface,
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.group_add_rounded,
              color: hasCollabs ? AppConstants.goldColor : col.muted, size: 20),
        ),
        title: Text('Add Collaborators', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
        subtitle: Text(
          hasCollabs
              ? '${_collabUids.length} collaborator${_collabUids.length == 1 ? '' : 's'} — they will be invited after publishing'
              : 'This content will appear on their profile too',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
        ),
        trailing: hasCollabs
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${_collabUids.length}/6',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: AppConstants.goldColor),
                ),
              )
            : const Icon(Icons.chevron_right_rounded, color: AppConstants.mutedColor),
      ),
    );
  }

  /// Task 60 — "Select audio" row for reels: shows the current audio and
  /// opens the sounds library (every user's reel audio is listed there).
  Widget _buildAudioRow(AppColors col) {
    final hasAudio = _audio != null;
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hasAudio ? AppConstants.goldColor.withValues(alpha: 0.55) : col.border,
        ),
      ),
      child: ListTile(
        onTap: _processingAudio ? null : _openAudioPicker,
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: hasAudio
                ? AppConstants.goldColor.withValues(alpha: 0.12)
                : col.surface,
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.music_note_rounded,
              color: hasAudio ? AppConstants.goldColor : col.muted, size: 20),
        ),
        title: Text('Select audio', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
        subtitle: Text(
          hasAudio ? _audio!.title : 'Pick from every user’s reel audios',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
        ),
        trailing: _processingAudio
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : hasAudio
                ? IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Remove audio',
                    onPressed: () => setState(() => _audio = null),
                    icon: const Icon(Icons.close_rounded, size: 18, color: AppConstants.mutedColor),
                  )
                : const Icon(Icons.chevron_right_rounded, color: AppConstants.mutedColor),
      ),
    );
  }

  /// Task 60 — non-blocking busy overlay while audio is mixed + re-uploaded.
  void _showAudioBusy() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
            decoration: BoxDecoration(
              color: AppConstants.inkColor,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                const SizedBox(height: 14),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  child: Text(
                    _audioPhase,
                    key: ValueKey(_audioPhase),
                    style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Task 60/61 — when the finalize audio differs from the sound baked into
  /// the uploaded reel (or the user moved the MIXER SLIDERS on the same
  /// sound), mix the chosen audio over the pre-mix file and re-upload.
  Future<PostModel> _applyAudioSelection(PostModel post) async {
    final newSoundId = _audio?.soundId;
    // Volume-only adjustments on the SAME sound still need a re-mix.
    final volumesChanged = _audioTouched && _audio != null;
    if (newSoundId == _appliedSoundId && !volumesChanged) return post;

    final preMix = post.localVideoPath;
    final canRemix = _audio != null &&
        preMix != null && preMix.isNotEmpty &&
        File(preMix).existsSync();

    if (!canRemix) {
      // No clean pre-mix file (or audio removed): tag-only change. The
      // already-uploaded video keeps its baked audio; the library/attribution
      // still follows the selected sound.
      return post.copyWith(soundId: newSoundId);
    }

    if (!mounted) return post;
    setState(() {
      _processingAudio = true;
      _audioPhase = 'Mixing audio…';
    });
    _showAudioBusy();

    try {
      final mixedPath = await BgmMixerService().mixReelAudio(
        videoPath: preMix,
        selection: _audio!,
        videoDurationSec: post.videoDurationSeconds ?? 0,
      );
      if (mixedPath == null || !File(mixedPath).existsSync()) {
        // Mixing failed — publish with the tagged sound, original audio.
        return post.copyWith(soundId: newSoundId);
      }
      if (!mounted) return post;
      setState(() => _audioPhase = 'Uploading reel…');
      final newUrl = await SupabaseService.instance.uploadMedia(
        file: File(mixedPath),
        path: 'reels',
        bucket: 'post_media',
      );
      return post.copyWith(videoUrl: newUrl, soundId: newSoundId);
    } catch (e) {
      debugPrint('FinalizePost audio mix/upload: $e');
      return post.copyWith(soundId: newSoundId);
    } finally {
      if (mounted) setState(() => _processingAudio = false);
      if (Navigator.of(context).canPop()) Navigator.of(context).pop(); // busy dialog
    }
  }

  Color _parseBgColor(String? value) {
    if (value == null || value.isEmpty) return AppConstants.inkColor;
    try {
      final s = value.trim();
      final asInt = int.tryParse(s);
      if (asInt != null) return Color(asInt);
      final hex = s.startsWith('#') ? s : '#$s';
      final parsed = hex.length == 7 ? '0xFF${hex.substring(1)}' : hex.replaceAll('#', '0xFF');
      return Color(int.parse(parsed));
    } catch (_) {
      return AppConstants.inkColor;
    }
  }

  Widget _buildVisibilityOption({required String id, required IconData icon, required String title, required String subtitle}) {
    final isSelected = _visibility == id;
    final col = AppColors.of(context);
    return ListTile(
      onTap: () => setState(() => _visibility = id),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: isSelected ? AppConstants.goldColor.withValues(alpha: 0.1) : col.surface,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: isSelected ? AppConstants.goldColor : col.muted, size: 20),
      ),
      title: Text(title, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
      subtitle: Text(subtitle, style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
      trailing: isSelected ? const Icon(Icons.check_circle, color: AppConstants.goldColor) : null,
    );
  }

  Widget _buildSuggestionsList() {
    final col = AppColors.of(context);
    final itemCount = _isSearchingTags ? _hashtagSuggestions.length : _mentionSuggestions.length;
    if (itemCount == 0) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 16, offset: const Offset(0, 4))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
            child: Text(
              _isSearchingTags ? 'Trending Hashtags' : 'Suggested Users',
              style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.w700, color: col.muted, letterSpacing: 0.5),
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: itemCount,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (_isSearchingTags) {
                  final tag = _hashtagSuggestions[index];
                  final name = tag['name'] as String? ?? '';
                  final count = (tag['posts_count'] as num?)?.toInt() ?? 0;
                  return ListTile(
                    dense: true,
                    leading: Container(
                      width: 32, height: 32,
                      decoration: BoxDecoration(color: Colors.blue.withValues(alpha: 0.1), shape: BoxShape.circle),
                      child: const Icon(Icons.tag_rounded, size: 16, color: Colors.blue),
                    ),
                    title: Text('#$name', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.blue)),
                    trailing: Text(count > 0 ? '$count posts' : '', style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
                    onTap: () => _addSuggestion(name),
                  );
                } else {
                  final user = _mentionSuggestions[index];
                  return ListTile(
                    dense: true,
                    leading: UserAvatar(name: user.name, imageUrl: user.profileImageUrl, radius: 16),
                    title: Text(user.name, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
                    subtitle: Text(user.formattedUsername, style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor)),
                    onTap: () => _addSuggestion(user.username),
                  );
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  void _checkAutocompleteTrigger() {
    final text = _captionController.text;
    final selection = _captionController.selection;
    if (selection.baseOffset <= 0) {
      if (mounted) setState(() => _showSuggestions = false);
      return;
    }

    final String textBeforeCursor = text.substring(0, selection.baseOffset);
    final List<String> words = textBeforeCursor.split(RegExp(r'\s+'));
    if (words.isEmpty) return;
    final String lastWord = words.last;

    if (lastWord.startsWith('#')) {
      setState(() {
        _isSearchingTags = true;
        _showSuggestions = true;
        if (_hashtagSuggestions.isEmpty && _cachedTrendingHashtags.isNotEmpty) {
          _hashtagSuggestions = List.from(_cachedTrendingHashtags);
        }
      });
      _debouncedSearch(lastWord);
    } else if (lastWord.startsWith('@')) {
      setState(() {
        _isSearchingTags = false;
        _showSuggestions = true;
        if (_mentionSuggestions.isEmpty && _cachedTrendingUsers.isNotEmpty) {
          _mentionSuggestions = List.from(_cachedTrendingUsers);
        }
      });
      _debouncedSearch(lastWord);
    } else {
      setState(() => _showSuggestions = false);
    }
  }

  void _debouncedSearch(String query) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () => _performSearch(query));
  }

  Future<void> _performSearch(String query) async {
    if (_isSearchingTags) {
      final results = await SupabaseService.instance.searchHashtags(query);
      if (mounted) setState(() => _hashtagSuggestions = results);
    } else {
      final results = await SupabaseService.instance.searchUsersForMention(query);
      if (mounted) setState(() => _mentionSuggestions = results);
    }
  }

  void _addSuggestion(String suggestion) {
    final text = _captionController.text;
    final selection = _captionController.selection;
    final textBeforeCursor = text.substring(0, selection.baseOffset);
    final words = textBeforeCursor.split(RegExp(r'\s+'));

    final newWords = List<String>.from(words);
    newWords[newWords.length - 1] = "${_isSearchingTags ? "#" : "@"}${suggestion.replaceAll('#', '').replaceAll('@', '')} ";

    final String newTextBeforeCursor = newWords.join(" ");
    final String newFullText = newTextBeforeCursor + text.substring(selection.baseOffset);

    _captionController.value = TextEditingValue(
      text: newFullText,
      selection: TextSelection.collapsed(offset: newTextBeforeCursor.length),
    );

    setState(() => _showSuggestions = false);
  }

  List<String> _extractHashtags(String text) =>
      RegExp(r'#([\p{L}\p{N}_]+)', unicode: true)
          .allMatches(text)
          .map((m) => m.group(1)!.replaceAll(RegExp(r'[._\-]+$'), '').toLowerCase())
          .toSet()
          .toList();

  /// Unicode-aware so legacy Hindi/Urdu usernames are captured too. The
  /// lookup (getUidByUsername) handles '@'-prefix, casing and spaced
  /// usernames via its fallbacks — keep the raw capture here.
  List<String> _extractMentions(String text) =>
      RegExp(r'@([\p{L}\p{N}_.\-]+)', unicode: true)
          .allMatches(text)
          .map((m) => m.group(1)!.replaceAll(RegExp(r'[._\-]+$'), '').toLowerCase())
          .toSet()
          .toList();

  Future<void> _publish() async {
    // Title/caption is optional — empty is fine.
    final caption = _captionController.text.trim();
    final tags = _extractHashtags(caption);
    final mentions = _extractMentions(caption);

    if (tags.length > 10 || mentions.length > 10) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Maximum 10 hashtags and 10 mentions allowed.")));
      return;
    }

    setState(() => _isPublishing = true);

    PostModel finalPost = widget.post.copyWith(
      caption: caption,
      tags: tags,
      mentions: mentions,
      isPublic: _visibility == 'public',
      status: _visibility == 'draft' ? 'draft' : 'published',
      challengeId: _visibility == 'draft' ? null : _selectedChallengeId,
      // Task 54 — age-restricted posts enter the review queue when published.
      ageRestricted: _ageRestricted,
      reviewStatus: (_ageRestricted && _visibility != 'draft') ? 'pending' : null,
      // Task 60 — per-post caption/description font.
      fontStyle: _captionFont,
      // Shabdika 3.0 — Collaboration: picked uids ride on the finalized
      // model; createPost sends the invites right after the insert.
      pendingCollabUids: _collabUids,
    );

    // Task 60 — honor a changed audio selection before leaving the screen.
    if (_visibility != 'draft' && widget.post.type == 'reel') {
      try {
        finalPost = await _applyAudioSelection(finalPost);
      } catch (e) {
        debugPrint('FinalizePost _applyAudioSelection: $e');
      }
    }

    if (!mounted) return;
    Navigator.pop(context, finalPost);
  }
}

/// Task 60 — per-post font picker for the caption/description. Unlike the
/// old app-wide picker, choosing here only affects THIS post's text.
class _CaptionFontPickerSheet extends StatelessWidget {
  final String current;
  final String previewText;
  const _CaptionFontPickerSheet({required this.current, required this.previewText});

  /// Per-font preview text: Hindi (Devanagari) fonts preview in their own
  /// script; when the writer already typed something it is shown as-is.
  String sampleFor(String fontName) {
    final t = previewText.trim();
    if (t.isNotEmpty) return t.length > 48 ? '${t.substring(0, 48)}…' : t;
    if (AppFontController.devanagariFonts.contains(fontName)) {
      return 'अपने दिल से लिखें…';
    }
    return 'Likhein apna dil se…';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.72,
      ),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text("Font style",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(
                  "Pick how your caption or description looks",
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              itemCount: AppFontController.availableFonts.length,
              itemBuilder: (context, i) {
                final fontName = AppFontController.availableFonts[i];
                final selected = current == fontName;
                return GestureDetector(
                  onTap: () => Navigator.pop(context, fontName),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? AppConstants.goldColor.withValues(alpha: 0.08)
                          : col.card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? AppConstants.goldColor.withValues(alpha: 0.6)
                            : col.border,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                fontName,
                                style: GoogleFonts.dmSans(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.4,
                                  color: selected
                                      ? AppConstants.goldColor
                                      : col.subtext,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                sampleFor(fontName),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppFontController.resolveFont(
                                  fontName,
                                  fontSize: 15,
                                  color: col.text,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (selected)
                          const Icon(Icons.check_circle_rounded,
                              color: AppConstants.goldColor, size: 20),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
