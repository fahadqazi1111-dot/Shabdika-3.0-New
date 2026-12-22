// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE recording viewer (Bytes-style full-screen pager)
//
// Vertical snap pager over saved live recordings. Rev 16 (client's YouTube
// plan): a recording that has its full episode on YouTube shows a THUMBNAIL
// ONLY — the video player never even initialises (zero in-app video
// bandwidth) — with the prominent "To Watch Full Podcast, Visit YouTube."
// button that opens the episode directly. Like + comment rails keep
// working. Recordings WITHOUT a YouTube URL keep the full in-app player
// (the fallback when an upload did not land).
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../models/live_session_models.dart';
import '../../services/auth_service.dart';
import '../../services/live_service.dart';
import '../../utils/constants.dart';
import '../../utils/image_util.dart';
import '../../widgets/user_avatar.dart';

class LiveRecordingViewerScreen extends StatefulWidget {
  final List<LiveSession> recordings;
  final int initialIndex;

  const LiveRecordingViewerScreen({
    super.key,
    required this.recordings,
    this.initialIndex = 0,
  });

  @override
  State<LiveRecordingViewerScreen> createState() =>
      _LiveRecordingViewerScreenState();
}

class _LiveRecordingViewerScreenState extends State<LiveRecordingViewerScreen> {
  late final PageController _pageController =
      PageController(initialPage: widget.initialIndex.clamp(0, widget.recordings.length - 1));
  int _activeIndex = 0;
  bool _muted = false;

  @override
  void initState() {
    super.initState();
    _activeIndex = _pageController.initialPage;
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _openYouTube(String url) async {
    final uri = Uri.parse(url);
    // YouTube links open in the app/deep link when installed, else browser.
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Could not open YouTube'),
        backgroundColor: Colors.redAccent,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: PageView.builder(
        controller: _pageController,
        scrollDirection: Axis.vertical,
        allowImplicitScrolling: true,
        itemCount: widget.recordings.length,
        onPageChanged: (i) => setState(() => _activeIndex = i),
        itemBuilder: (context, i) {
          final rec = widget.recordings[i];
          return _RecordingPage(
            key: ValueKey(rec.id),
            session: rec,
            isActive: i == _activeIndex,
            muted: _muted,
            onToggleMute: () => setState(() => _muted = !_muted),
            onOpenYouTube: _openYouTube,
          );
        },
      ),
    );
  }
}

class _RecordingPage extends StatefulWidget {
  final LiveSession session;
  final bool isActive;
  final bool muted;
  final VoidCallback onToggleMute;
  final void Function(String url) onOpenYouTube;

  const _RecordingPage({
    super.key,
    required this.session,
    required this.isActive,
    required this.muted,
    required this.onToggleMute,
    required this.onOpenYouTube,
  });

  @override
  State<_RecordingPage> createState() => _RecordingPageState();
}

class _RecordingPageState extends State<_RecordingPage> {
  VideoPlayerController? _controller;
  bool _liked = false;
  int _likes = 0;
  bool _showPlayGlyph = false;
  Timer? _glyphTimer;

  LiveSession get _session => widget.session;

  /// Rev 16 — YouTube mode: the full episode lives on YouTube, so this page
  /// shows the thumbnail + the "Visit YouTube" button instead of a player.
  bool get _youtubeMode =>
      _session.hasFullEpisode && (_session.youtubeUrl?.isNotEmpty ?? false);

  @override
  void initState() {
    super.initState();
    _likes = _session.likesCount;
    if (!_youtubeMode) _initPlayer();
    _loadLike();
  }

  @override
  void didUpdateWidget(covariant _RecordingPage old) {
    super.didUpdateWidget(old);
    if (widget.isActive != old.isActive ||
        widget.muted != old.muted) {
      _applyPlaybackState();
    }
  }

  Future<void> _initPlayer() async {
    if (_youtubeMode) return; // Thumbnail + YouTube button — no player.
    final url = _session.videoUrl;
    if (url == null || url.isEmpty) return;
    final c = VideoPlayerController.networkUrl(Uri.parse(url));
    _controller = c;
    await c.initialize();
    await c.setLooping(true);
    await c.setVolume(widget.muted ? 0.0 : 1.0);
    if (mounted) {
      setState(() {});
      _applyPlaybackState();
    }
  }

  void _applyPlaybackState() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (widget.isActive) {
      c.play();
      c.setVolume(widget.muted ? 0.0 : 1.0);
    } else {
      c.pause();
      c.seekTo(Duration.zero);
    }
  }

  Future<void> _loadLike() async {
    final liked = await LiveService.instance.isLikedByMe(_session.id);
    if (mounted) setState(() => _liked = liked);
  }

  Future<void> _toggleLike() async {
    final liked = await LiveService.instance.toggleRecordingLike(_session.id);
    if (!mounted) return;
    setState(() {
      _liked = liked;
      _likes += liked ? 1 : -1;
      if (_likes < 0) _likes = 0;
    });
    if (liked) _flashGlyph(Icons.favorite_rounded);
  }

  void _flashGlyph(IconData icon) {
    _glyphTimer?.cancel();
    setState(() => _showPlayGlyph = true);
    _glyphTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _showPlayGlyph = false);
    });
  }

  void _togglePlay() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.isPlaying) {
      c.pause();
    } else {
      c.play();
    }
    _flashGlyph(c.value.isPlaying
        ? Icons.play_arrow_rounded
        : Icons.pause_rounded);
  }

  Future<void> _openComments() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RecordingCommentsSheet(sessionId: _session.id),
    );
  }

  Future<void> _share() async {
    await Share.share(
      'Watch "${_session.title}" — a live recording on Shabdika'
      '${_session.hasFullEpisode ? '\nFull episode: ${_session.youtubeUrl}' : ''}',
    );
  }

  @override
  void dispose() {
    _glyphTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Rev 16 — YouTube mode: the THUMBNAIL only (no player, no video
        // bandwidth). Tapping the button below opens the full episode.
        if (_youtubeMode)
          _thumbnailLayer()
        else if (c != null && c.value.isInitialized)
          GestureDetector(
            onTap: _togglePlay,
            child: Center(
              child: AspectRatio(
                aspectRatio: c.value.aspectRatio,
                child: VideoPlayer(c),
              ),
            ),
          )
        else
          const Center(
            child: CircularProgressIndicator(color: AppConstants.goldColor),
          ),

        // Transient play/pause glyph.
        if (_showPlayGlyph)
          Center(
            child: Icon(_glyphIcon,
                size: 84,
                color: Colors.white.withValues(alpha: 0.85)),
          ),

        // Scrub bar.
        if (c != null && c.value.isInitialized && widget.isActive)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: VideoProgressIndicator(
              c,
              allowScrubbing: true,
              colors: const VideoProgressColors(
                  playedColor: AppConstants.goldColor,
                  bufferedColor: Colors.white24,
                  backgroundColor: Colors.white12),
            ),
          ),

        // Top bar.
        Positioned(
          top: MediaQuery.of(context).padding.top + 8,
          left: 12,
          right: 12,
          child: Row(
            children: [
              Material(
                color: Colors.black.withValues(alpha: 0.4),
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.of(context).maybePop(),
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child:
                        Icon(Icons.arrow_back_rounded, color: Colors.white, size: 20),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_session.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: Colors.white)),
                    Text(
                        _youtubeMode
                            ? 'Full podcast · ${_session.hostName}'
                            : 'Live recording · ${_session.hostName}',
                        style: GoogleFonts.dmSans(
                            fontSize: 11, color: Colors.white70)),
                  ],
                ),
              ),
              // Mute only exists with the in-app player.
              if (!_youtubeMode)
                Material(
                  color: Colors.black.withValues(alpha: 0.4),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: widget.onToggleMute,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Icon(
                          widget.muted
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          color: Colors.white,
                          size: 20),
                    ),
                  ),
                ),
            ],
          ),
        ),

        // Right action rail.
        Positioned(
          right: 10,
          bottom: 96,
          child: Column(
            children: [
              _railButton(
                icon: _liked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                label: '$_likes',
                color: _liked ? const Color(0xFFFF3B5C) : Colors.white,
                onTap: _toggleLike,
              ),
              const SizedBox(height: 18),
              _railButton(
                icon: Icons.chat_bubble_rounded,
                label: '${_session.commentsCount}',
                color: Colors.white,
                onTap: _openComments,
              ),
              const SizedBox(height: 18),
              _railButton(
                icon: Icons.share_rounded,
                label: 'Share',
                color: Colors.white,
                onTap: _share,
              ),
            ],
          ),
        ),

        // Host row + YouTube CTA.
        Positioned(
          left: 14,
          right: 70,
          bottom: 28,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  UserAvatar(
                      name: _session.hostName,
                      imageUrl: _session.hostImage,
                      radius: 17),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(_session.hostName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white)),
                  ),
                ],
              ),
              if (_youtubeMode) ...[
                // THE client-requested CTA — exactly the agreed wording.
                const SizedBox(height: 12),
                GestureDetector(
                  onTap: () => widget.onOpenYouTube(_session.youtubeUrl!),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 13),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFFE52D27), Color(0xFFB31217)],
                      ),
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFE52D27)
                              .withValues(alpha: 0.35),
                          blurRadius: 18,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.smart_display_rounded,
                            color: Colors.white, size: 21),
                        const SizedBox(width: 9),
                        Flexible(
                          child: Text(
                            'To Watch Full Podcast, Visit YouTube.',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ] else if (_session.hasFullEpisode &&
                  (_session.youtubeUrl?.isNotEmpty ?? false)) ...[
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () => widget.onOpenYouTube(_session.youtubeUrl!),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.smart_display_rounded,
                            size: 15, color: Colors.white),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                              'Watch the full episode on YouTube',
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white)),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  IconData get _glyphIcon =>
      _controller != null && _controller!.value.isPlaying
          ? Icons.play_arrow_rounded
          : Icons.pause_rounded;

  /// Rev 16 — the YouTube-mode visual: the podcast's captured thumbnail,
  /// centered and aspect-fit over the dark stage (exactly one preview —
  /// never the video itself). Falls back to a branded gradient when the
  /// recording has no stored thumbnail.
  Widget _thumbnailLayer() {
    final hasThumb =
        _session.thumbnailUrl != null && _session.thumbnailUrl!.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 76, 76, 150),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: AspectRatio(
            aspectRatio: 0.5625,
            child: hasThumb
                ? SoulfulImage(
                    imageUrl: _session.thumbnailUrl,
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                  )
                : _brandedPlaceholder(),
          ),
        ),
      ),
    );
  }

  /// Branded fallback while the thumbnail loads or was never captured.
  Widget _brandedPlaceholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3B1D5E), Color(0xFF8B5CF6)],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.podcasts_rounded,
                size: 54, color: Colors.white.withValues(alpha: 0.85)),
            const SizedBox(height: 10),
            Text('Shabdika Podcast',
                style: GoogleFonts.dmSans(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: Colors.white.withValues(alpha: 0.85))),
          ],
        ),
      ),
    );
  }

  Widget _railButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Column(
      children: [
        Material(
          color: Colors.black.withValues(alpha: 0.35),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Icon(icon, size: 26, color: color),
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(label,
            style: GoogleFonts.dmSans(
                fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white)),
      ],
    );
  }
}

// ── Recording comments sheet ────────────────────────────────────────────────

class _RecordingCommentsSheet extends StatefulWidget {
  final String sessionId;
  const _RecordingCommentsSheet({required this.sessionId});

  @override
  State<_RecordingCommentsSheet> createState() =>
      _RecordingCommentsSheetState();
}

class _RecordingCommentsSheetState extends State<_RecordingCommentsSheet> {
  List<LiveComment>? _comments;
  final TextEditingController _ctrl = TextEditingController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await LiveService.instance.recordingComments(widget.sessionId);
    if (!mounted) return;
    setState(() => _comments = list);
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await LiveService.instance.sendRecordingComment(widget.sessionId, text);
      _ctrl.clear();
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    }
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final myName = AuthService.instance.currentProfile?.name ?? 'You';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.7),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 14),
            Text('Comments',
                style: GoogleFonts.dmSans(
                    fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Flexible(
              child: _comments == null
                  ? const Center(
                      child: CircularProgressIndicator(
                          color: AppConstants.inkColor))
                  : _comments!.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(30),
                          child: Text('No comments yet — start the discussion!',
                              style: GoogleFonts.dmSans(
                                  fontSize: 13, color: Colors.grey)),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: _comments!.length,
                          itemBuilder: (context, i) {
                            final c = _comments![i];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  UserAvatar(
                                      name: c.name, imageUrl: c.image, radius: 15),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(c.name,
                                            style: GoogleFonts.dmSans(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800)),
                                        const SizedBox(height: 2),
                                        Text(c.content,
                                            style: GoogleFonts.dmSans(
                                                fontSize: 13.5)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ctrl,
                        decoration: InputDecoration(
                          hintText: 'Add a comment as $myName…',
                          filled: true,
                          fillColor: Colors.grey.shade100,
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: BorderSide.none),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                        ),
                        onSubmitted: (_) => _send(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Material(
                      color: AppConstants.inkColor,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _sending ? null : _send,
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: _sending
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.send_rounded,
                                  size: 18, color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }
}
