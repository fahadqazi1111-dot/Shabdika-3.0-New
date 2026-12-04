// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:video_player/video_player.dart';

import '../../models/post_model.dart';
import '../../services/chat_service.dart'; // Task 63 — story replies go to DMs
import '../../services/stories_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart'; // Task 63 — AppConstants.goldColor/inkColor
import '../../widgets/relative_time_text.dart';
import '../../widgets/user_avatar.dart';
import '../post_detail_screen.dart';
import '../home_screen.dart';
import 'story_backgrounds.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Phase 3: fullscreen story viewer.
///
///   • segmented 6-second progress bars, one per story in the group
///   • tap: left third = previous, right two thirds = next
///   • swipe down = close · long-press = pause
///   • auto markViewed (guarded by story id — never re-marks on rebuilds)
///   • quick emoji reactions (markViewed with reaction)
///   • own stories: viewers sheet (fetchViewers) + delete (deleteStory)
///   • linked posts open through the app's PostDetailScreen flow
///
/// Input: the full grouped feed + the group index to start from, so swiping
/// flows across groups exactly like the tray ordered them.
/// ─────────────────────────────────────────────────────────────────────────
class StoryViewerScreen extends StatefulWidget {
  final List<StoryGroupModel> groups;
  final int initialGroupIndex;
  final int initialStoryIndex;

  const StoryViewerScreen({
    super.key,
    required this.groups,
    required this.initialGroupIndex,
    this.initialStoryIndex = 0,
  });

  @override
  State<StoryViewerScreen> createState() => _StoryViewerScreenState();
}

class _StoryViewerScreenState extends State<StoryViewerScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _storyDuration = Duration(seconds: 6);

  int _groupIndex = 0;
  int _storyIndex = 0;

  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _storyDuration,
  );

  // Task 59 — inline player for embedded shared reels / audio posts.
  VideoPlayerController? _videoCtrl;
  bool _videoReady = false;

  final Set<String> _markedStoryIds = <String>{};
  String? _sentReaction;
  // Revision 2 — per-story reaction overlay. The heart is a toggle now, so
  // the stale myReaction from the feed model must NEVER resurrect it when
  // the user swipes away and back within the same viewing session.
  final Map<String, String?> _reactionOverrides = <String, String?>{};
  bool _advancing = false;
  bool _reacting = false;
  bool _holding = false; // long-press pause
  bool _sheetOpen = false; // viewers sheet / post navigation pause

  @override
  void initState() {
    super.initState();
    if (widget.groups.isNotEmpty) {
      _groupIndex =
          widget.initialGroupIndex.clamp(0, widget.groups.length - 1);
      _storyIndex = widget.initialStoryIndex.clamp(
          0, widget.groups[_groupIndex].stories.length - 1);
    }
    _progress.addListener(_onProgressChanged);
    _enterCurrentStory();
  }

  @override
  void dispose() {
    _progress.removeListener(_onProgressChanged);
    _progress.dispose();
    _disposeVideo();
    super.dispose();
  }

  // ── Current-position helpers ────────────────────────────────────────────

  StoryGroupModel get _currentGroup => widget.groups[_groupIndex];
  StoryModel get _currentStory => _currentGroup.stories[_storyIndex];

  bool get _isOwnGroup =>
      _currentGroup.authorUid == StoriesService.instance.currentUid;

  void _onProgressChanged() {
    if (_progress.value >= 1.0 && !_advancing) _goNext();
  }

  /// Applies the "current story" to the animation + view ledger.
  /// Callers either just initState'd (build follows) or setState'd already.
  void _enterCurrentStory() {
    if (widget.groups.isEmpty ||
        _groupIndex >= widget.groups.length ||
        _currentGroup.stories.isEmpty) {
      // Defensive: nothing left to show — close gracefully after first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
      return;
    }
    final story = _currentStory;
    // Revision 2 — session-local override wins over the (possibly stale)
    // feed snapshot so like/unlike state stays in sync while browsing.
    _sentReaction = _reactionOverrides.containsKey(story.id)
        ? _reactionOverrides[story.id]
        : story.myReaction;
    if (story.isExpired) {
      _goNext(); // defensive — the feed already filters expired stories
      return;
    }
    // Task 59 — shared-post stories get a longer window (reels/audio play
    // inline and loop until the timer runs out).
    _progress.duration = _durationFor(story);
    _startProgress();
    _markViewedSilently(story);
    _initMediaFor(story);
  }

  void _startProgress() {
    if (_sheetOpen) {
      _progress.value = 0;
    } else {
      _progress.forward(from: 0);
    }
  }

  void _resumeProgress() {
    if (_sheetOpen || _holding) return;
    if (_progress.value >= 1.0) {
      _goNext();
    } else {
      _progress.forward();
    }
  }

  /// Fire-and-forget view ledger write. Guards:
  ///   • own stories are never self-counted
  ///   • stories the server already counts as viewed are skipped
  ///   • one write per story id per session (no rebuild-loop re-marks)
  Future<void> _markViewedSilently(StoryModel story) async {
    if (_isOwnGroup) return;
    if (story.hasViewed) return;
    if (!_markedStoryIds.add(story.id)) return;
    try {
      await StoriesService.instance.markViewed(story.id);
    } catch (_) {
      // silent — viewing must never interrupt the experience
    }
  }

  // ── Embedded shared-post media (Task 59) ────────────────────────────

  Duration _durationFor(StoryModel s) {
    if (s.sharedPostType == 'reel' || s.sharedPostType == 'audio') {
      return const Duration(seconds: 15);
    }
    if (s.hasSharedPost) return const Duration(seconds: 8);
    return _storyDuration;
  }

  /// The playable URL of a shared post — reels play their video, audio
  /// posts play their track. Photos/poetry render without a player.
  String? _playableUrlFor(StoryModel s) {
    if (s.sharedPostType == 'reel') {
      final v = s.sharedPostVideo;
      return (v != null && v.isNotEmpty) ? v : null;
    }
    if (s.sharedPostType == 'audio') {
      final a = s.sharedPostAudio;
      return (a != null && a.isNotEmpty) ? a : null;
    }
    return null;
  }

  bool _isCurrentStory(StoryModel s) =>
      widget.groups.isNotEmpty &&
      _groupIndex < widget.groups.length &&
      _currentGroup.stories.isNotEmpty &&
      _currentStory.id == s.id;

  /// Teardown of the previous story's player + init of the current one.
  Future<void> _initMediaFor(StoryModel story) async {
    _videoReady = false;
    final old = _videoCtrl;
    _videoCtrl = null;
    if (old != null) {
      try {
        await old.dispose();
      } catch (_) {}
    }
    final url = _playableUrlFor(story);
    if (url == null || !_isCurrentStory(story) || !mounted) {
      if (mounted) setState(() {});
      return;
    }
    final ctrl = VideoPlayerController.networkUrl(Uri.parse(url));
    _videoCtrl = ctrl;
    try {
      await ctrl.initialize();
      if (mounted && _videoCtrl == ctrl && _isCurrentStory(story)) {
        ctrl.setLooping(true);
        await ctrl.play();
        if (mounted) setState(() => _videoReady = true);
      }
    } catch (e) {
      debugPrint('Story embedded media init: $e');
      if (mounted && _videoCtrl == ctrl) {
        setState(() => _videoReady = false);
      }
    }
  }

  void _disposeVideo() {
    final ctrl = _videoCtrl;
    _videoCtrl = null;
    _videoReady = false;
    try {
      ctrl?.dispose();
    } catch (_) {}
  }

  /// Keeps the embedded player in sync with the story pause states
  /// (long-press hold, open sheet, post navigation).
  void _syncVideoPlayback() {
    final ctrl = _videoCtrl;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final shouldPlay = !_holding && !_sheetOpen;
    if (shouldPlay && !ctrl.value.isPlaying) {
      ctrl.play();
    } else if (!shouldPlay && ctrl.value.isPlaying) {
      ctrl.pause();
    }
  }

  Future<void> _toggleEmbeddedPlay() async {
    final ctrl = _videoCtrl;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    try {
      if (ctrl.value.isPlaying) {
        _progress.stop();
        await ctrl.pause();
      } else {
        _progress.forward();
        await ctrl.play();
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  // ── Navigation between stories / groups ─────────────────────────────────

  void _goNext() {
    if (_advancing) return;
    _advancing = true;
    var nextGroup = _groupIndex;
    var nextStory = _storyIndex + 1;
    if (nextStory >= widget.groups[nextGroup].stories.length) {
      nextStory = 0;
      nextGroup += 1;
      while (nextGroup < widget.groups.length &&
          widget.groups[nextGroup].stories.isEmpty) {
        nextGroup += 1;
      }
    }
    if (nextGroup >= widget.groups.length) {
      _advancing = false;
      Navigator.of(context).pop(); // last story of last group
      return;
    }
    setState(() {
      _groupIndex = nextGroup;
      _storyIndex = nextStory;
    });
    _advancing = false;
    _enterCurrentStory();
  }

  void _goPrevious() {
    if (_advancing) return;
    _advancing = true;
    var prevGroup = _groupIndex;
    var prevStory = _storyIndex - 1;
    if (prevStory < 0) {
      prevGroup -= 1;
      while (prevGroup >= 0 && widget.groups[prevGroup].stories.isEmpty) {
        prevGroup -= 1;
      }
      if (prevGroup < 0) {
        // Nothing before — restart the current story.
        _advancing = false;
        _enterCurrentStory();
        return;
      }
      prevStory = widget.groups[prevGroup].stories.length - 1;
    }
    setState(() {
      _groupIndex = prevGroup;
      _storyIndex = prevStory;
    });
    _advancing = false;
    _enterCurrentStory();
  }

  // ── Gestures ────────────────────────────────────────────────────────────

  void _onVerticalDragEnd(DragEndDetails details) {
    if (details.velocity.pixelsPerSecond.dy > 250) {
      Navigator.of(context).pop(); // swipe down = close
    }
  }

  // ── Reactions ───────────────────────────────────────────────────────────

  /// Revision 2 — the heart is a REAL TOGGLE now:
  ///   • first tap  → reaction saved, heart goes red, count +1 (server)
  ///   • second tap → reaction REMOVED, heart back to white, count -1
  ///   • other emojis → switch the reaction (still one reaction per viewer)
  /// State stays synchronised with the server on every path; errors revert
  /// the optimistic change, so multiple devices always converge.
  Future<void> _react(String emoji) async {
    if (_reacting) return;
    final story = _currentStory;
    final isUnlike = _sentReaction == emoji;
    setState(() {
      _reacting = true;
      _sentReaction = isUnlike ? null : emoji;
    });
    _reactionOverrides[story.id] = _sentReaction;
    try {
      if (isUnlike) {
        await StoriesService.instance
            .markViewed(story.id, clearReaction: true);
      } else {
        await StoriesService.instance.markViewed(story.id, reaction: emoji);
      }
    } on StoriesException catch (e) {
      if (!mounted) return;
      setState(() => _sentReaction = _reactionOverrides[story.id] = story.myReaction);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message, style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _sentReaction = _reactionOverrides[story.id] = story.myReaction);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update the like. Please try again.',
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _reacting = false);
    }
  }

  // ── Task 63 — Instagram-style reply bar / story repost ──────

  /// Bottom bar on OTHER people's stories: pretty reply pill (opens the
  /// message composer), a quick heart, and share-to-my-story. The old
  /// 5-emoji row is gone (emojis now live inside the reply composer).
  Widget _buildStoryActionBar(StoryModel story) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: _openStoryReply,
              child: Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                      color: Colors.white.withValues(alpha: 0.28)),
                ),
                alignment: Alignment.centerLeft,
                child: Text(
                  'Reply to ${_currentGroup.authorName ?? 'writer'}…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                    fontSize: 13.5,
                    color: Colors.white.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          _storyRoundAction(
            icon: Icons.favorite_rounded,
            // Task 68 — a liked story shows a RED heart (Instagram). The old
            // active state only lightened the circle, so the tap looked dead.
            active: _sentReaction == '❤️',
            activeColor: const Color(0xFFFF3040),
            onTap: () => _react('❤️'),
          ),
          const SizedBox(width: 8),
          _storyRoundAction(
            icon: Icons.repeat_rounded,
            onTap: _shareStoryToMyStory,
          ),
        ],
      ),
    );
  }

  Widget _storyRoundAction({
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    Color? activeColor,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: active
              ? Colors.white.withValues(alpha: 0.34)
              : Colors.white.withValues(alpha: 0.12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
        ),
        child: Icon(
          icon,
          size: 20,
          // Task 68 — active actions tint the icon (heart goes red).
          color: active ? (activeColor ?? Colors.white) : Colors.white,
        ),
      ),
    );
  }

  Future<void> _openStoryReply() async {
    if (_isOwnGroup) return;
    _sheetOpen = true;
    _progress.stop();
    _syncVideoPlayback();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _StoryReplySheet(
        ownerUid: _currentGroup.authorUid,
        ownerName: _currentGroup.authorName ?? 'writer',
        // Task 68 — snapshot this story into the DM so the chat shows the
        // Instagram-style quoted story card above the reply.
        story: _currentStory,
      ),
    );
    if (!mounted) return;
    _sheetOpen = false;
    _resumeProgress();
    _syncVideoPlayback();
  }

  /// Task 63 — repost this story into the viewer's own story (Instagram
  /// behaviour). Server snapshots the original and notifies its author.
  Future<void> _shareStoryToMyStory() async {
    if (_isOwnGroup) return;
    final story = _currentStory;
    try {
      await StoriesService.instance.shareStoryToMyStory(story.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          content: Text('Added to your story — it disappears after 24 hours.',
              style: GoogleFonts.dmSans()),
          backgroundColor: AppConstants.inkColor,
        ),
      );
    } on StoriesException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message, style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not share this story. Please try again.',
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  // ── Task 63 — mention chips + repost attribution ──────────

  /// Task 71 — Instagram-style attribution header for story reposts: the
  /// ORIGINAL author's avatar + name + 'Original story' label, rendered
  /// above the embedded story content (and above the embedded post/reel
  /// card for reshares of linked-post stories). The reshare row already
  /// carries the original's content + background, so together this shows
  /// the other writer's story fully — not just a 'shared by' note.
  Widget _buildRepostHeader(StoryModel story) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          UserAvatar(
            name: story.sharedStoryAuthorName ?? 'Writer',
            imageUrl: story.sharedStoryAuthorImage,
            radius: 12,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Original story',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white70,
                  ),
                ),
                Text(
                  story.sharedStoryAuthorName ?? 'Writer',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          const Icon(Icons.repeat_rounded, size: 14, color: Colors.white),
        ],
      ),
    );
  }

  Widget _buildMentionChips(StoryModel story) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: story.mentions.map((m) {
        // Task 68 — usernames were once saved with a leading '@' (they showed
        // as '@@name'); strip it before prepending our own.
        final rawUser = (m.username ?? '').trim();
        final cleanUser = rawUser.startsWith('@') ? rawUser.substring(1) : rawUser;
        final label = cleanUser.isNotEmpty
            ? '@$cleanUser'
            : (m.name ?? 'writer');
        return GestureDetector(
          onTap: () => _openMentionProfile(m.uid),
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.alternate_email_rounded,
                    size: 13, color: Colors.white),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  void _openMentionProfile(String uid) {
    if (uid.isEmpty) return;
    _sheetOpen = true;
    _progress.stop();
    _syncVideoPlayback();
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ProfileScreen(uid: uid)),
    ).then((_) {
      if (!mounted) return;
      _sheetOpen = false;
      _resumeProgress();
      _syncVideoPlayback();
    });
  }

  // ── Own-story tools ─────────────────────────────────────────────────────

  Future<void> _openViewers() async {
    if (!_isOwnGroup) return;
    final story = _currentStory;
    _sheetOpen = true;
    _progress.stop();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _StoryViewersSheet(
        storyId: story.id,
        viewsCount: story.viewsCount,
      ),
    );
    if (!mounted) return;
    _sheetOpen = false;
    _resumeProgress();
    _syncVideoPlayback();
  }

  Future<void> _deleteStory() async {
    if (!_isOwnGroup) return;
    final story = _currentStory;
    _progress.stop();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.of(ctx).surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Delete story?',
          style: GoogleFonts.playfairDisplay(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: AppColors.of(ctx).text,
          ),
        ),
        content: Text(
          'This story will be removed immediately and cannot be restored.',
          style: GoogleFonts.dmSans(
            fontSize: 13.5,
            height: 1.5,
            color: AppColors.of(ctx).subtext,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('CANCEL',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    color: AppColors.of(ctx).muted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('DELETE',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold, color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      _resumeProgress();
      return;
    }
    try {
      await StoriesService.instance.deleteStory(story.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } on StoriesException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message, style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
      _resumeProgress();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not delete the story. Please try again.',
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
      _resumeProgress();
    }
  }

  // ── Linked post ─────────────────────────────────────────────────────────

  Future<void> _openLinkedPost() async {
    // Shared-post stories (Task 59) always carry the id in linkPostId, but
    // fall back to sharedPostId for safety.
    final String? postId = (_currentStory.linkPostId?.isNotEmpty ?? false)
        ? _currentStory.linkPostId!
        : _currentStory.sharedPostId;
    if (postId == null || postId.isEmpty) return;
    _sheetOpen = true;
    _progress.stop();
    _syncVideoPlayback();
    PostModel? post;
    try {
      post = await SupabaseService.instance.getPost(postId);
    } catch (_) {
      post = null;
    }
    if (!mounted) return;
    if (post == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('That post is no longer available.',
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
      _sheetOpen = false;
      _resumeProgress();
      return;
    }
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PostDetailScreen(post: post!)),
      );
    } catch (_) {
      // navigation hiccup — never break the viewer
    }
    if (!mounted) return;
    _sheetOpen = false;
    _resumeProgress();
    _syncVideoPlayback();
  }

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (widget.groups.isEmpty ||
        _groupIndex >= widget.groups.length ||
        _currentGroup.stories.isEmpty) {
      return const Scaffold(body: SizedBox.expand());
    }
    final story = _currentStory;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          onVerticalDragEnd: _onVerticalDragEnd,
          onLongPressStart: (_) {
            _holding = true;
            _progress.stop();
            _syncVideoPlayback();
          },
          onLongPressEnd: (_) {
            _holding = false;
            _resumeProgress();
            _syncVideoPlayback();
          },
          child: Container(
            decoration:
                BoxDecoration(gradient: StoryBackgrounds.gradient(story.backgroundKey)),
            child: SafeArea(
              child: Stack(
                children: [
                  // Story text (hidden for shared-post stories — the
                  // embedded card carries the content)
                  if (!story.hasSharedPost)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 36),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Task 71 — Instagram-style attribution header on
                            // story reposts (original author avatar + name).
                            if (story.hasSharedStory)
                              _buildRepostHeader(story),
                            Text(
                              story.content,
                              textAlign: TextAlign.center,
                              style: GoogleFonts.playfairDisplay(
                                fontSize: _textFontSize(story.content),
                                fontWeight: FontWeight.w600,
                                height: 1.7,
                                color: Colors.white,
                              ),
                            ),
                            // Task 63 — Instagram-style tagged-people chips.
                            if (story.mentions.isNotEmpty) ...[
                              const SizedBox(height: 20),
                              _buildMentionChips(story),
                            ],
                          ],
                        ),
                      ),
                    ),

                  // Tap zones: left third = previous, middle + right = next.
                  Positioned.fill(
                    child: Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _goPrevious,
                          ),
                        ),
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _goNext,
                          ),
                        ),
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _goNext,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Task 59 — embedded shared post/reel (playable card).
                  // Rendered ABOVE the tap zones so the card itself is
                  // tappable (opens the original post).
                  if (story.hasSharedPost) _buildSharedPostCard(story),

                  // Header: progress bars + author row.
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Column(
                      children: [
                        _buildProgressBars(),
                        const SizedBox(height: 10),
                        _buildHeader(story),
                      ],
                    ),
                  ),

                  // Bottom: linked-post chip + Instagram-style reply/share
                  // bar (Task 63 — the old 5-emoji row is gone).
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Column(
                      children: [
                        if (!story.hasSharedPost &&
                            story.linkPostId != null &&
                            story.linkPostId!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: _buildLinkChip(),
                          ),
                        if (!_isOwnGroup) _buildStoryActionBar(story),
                        const SizedBox(height: 14),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  double _textFontSize(String content) {
    if (content.length > 380) return 17;
    if (content.length > 260) return 20;
    if (content.length > 140) return 23;
    return 27;
  }

  // ── Segmented progress bars ─────────────────────────────────────────────

  Widget _buildProgressBars() {
    final count = _currentGroup.stories.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      child: Row(
        children: List.generate(count, (i) {
          Widget segment = Container(height: 2.5, color: Colors.white24);
          if (i < _storyIndex) {
            segment = Container(height: 2.5, color: Colors.white);
          } else if (i == _storyIndex) {
            segment = AnimatedBuilder(
              animation: _progress,
              builder: (context, _) => Container(
                height: 2.5,
                color: Colors.white24,
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: _progress.value.clamp(0.0, 1.0).toDouble(),
                  child: Container(color: Colors.white),
                ),
              ),
            );
          }
          return Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: i == count - 1 ? 0 : 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: segment,
              ),
            ),
          );
        }),
      ),
    );
  }

  // ── Header row ──────────────────────────────────────────────────────────

  Widget _buildHeader(StoryModel story) {
    // Shabdika 2.0 — tap avatar/name → open that writer's profile
    // (Instagram behaviour). Own profile has no nav target.
    final VoidCallback? openProfile = _isOwnGroup
        ? null
        : () {
            final uid = _currentGroup.authorUid;
            if (uid == null || uid.isEmpty) return;
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ProfileScreen(uid: uid)),
            );
          };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          GestureDetector(
            onTap: openProfile,
            child: UserAvatar(
              name: _currentGroup.authorName ?? 'Writer',
              imageUrl: _currentGroup.authorImage,
              radius: 17,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: openProfile,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _currentGroup.authorName?.isNotEmpty == true
                        ? _currentGroup.authorName!
                        : 'Writer',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  Row(
                    children: [
                      RelativeTimeText(
                        dateTime: story.createdAt,
                        style: GoogleFonts.dmSans(
                            fontSize: 11, color: Colors.white60),
                      ),
                      const SizedBox(width: 8),
                      Icon(Icons.schedule_rounded,
                          size: 11, color: Colors.white60),
                      const SizedBox(width: 3),
                      Text(
                        _formatRemaining(story.remaining),
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, color: Colors.white60),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_isOwnGroup) ...[
            GestureDetector(
              onTap: _openViewers,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.visibility_outlined,
                        size: 15, color: Colors.white),
                    const SizedBox(width: 4),
                    Text(
                      '${story.viewsCount}',
                      style: GoogleFonts.dmSans(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _deleteStory,
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.delete_outline_rounded,
                    size: 16, color: Colors.white),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _formatRemaining(Duration d) {
    if (d.inHours >= 1) return '${d.inHours}h ${d.inMinutes % 60}m';
    return '${d.inMinutes}m';
  }

  // ── Embedded shared post card (Task 59) ────────────────────────────────

  Widget _buildSharedPostCard(StoryModel story) {
    final type = story.sharedPostType ?? 'poetry';
    final double cardWidth = type == 'reel' ? 280 : 320;
    // Task 60 — bound the whole card to the space between the top bars and
    // the bottom actions. Before this cap, tall reels / long posts overflowed
    // the screen and the author strip (profile name) got clipped away.
    final double maxCardHeight =
        MediaQuery.of(context).size.height - 84 - 132;

    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 84, 20, 132),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Task 71 — reshares of linked-post stories keep the original
            // author attribution above the playable embed.
            if (story.hasSharedStory) _buildRepostHeader(story),
            Flexible(
              child: GestureDetector(
                onTap: _openLinkedPost,
                child: Container(
                  width: cardWidth,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                        color: Colors.white.withValues(alpha: 0.35), width: 1),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black38,
                        blurRadius: 24,
                        offset: Offset(0, 10),
                      ),
                    ],
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxCardHeight),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Media shrinks to fit; the author strip below is measured
                        // first (inflexible) so it can never be pushed off-screen.
                        Flexible(child: _buildSharedMedia(story, type)),
                        _buildSharedAuthorStrip(story),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSharedMedia(StoryModel story, String type) {
    // Reel / audio posts — inline playback through one player pipeline.
    final playable = _playableUrlFor(story);
    if (playable != null) {
      final ctrl = _videoCtrl;
      final bool ready =
          ctrl != null && _videoReady && ctrl.value.isInitialized;

      if (type == 'audio') {
        // Audio posts: themed stage with a big play/pause control.
        return GestureDetector(
          onTap: _toggleEmbeddedPlay,
          // Task 60 — clamp the stage to the space the bounded card allows.
          child: LayoutBuilder(builder: (context, bc) {
            final double h = bc.maxHeight.isFinite && bc.maxHeight < 210
                ? bc.maxHeight
                : 210.0;
            return Container(
              height: h,
              width: double.infinity,
              decoration: BoxDecoration(
                gradient: StoryBackgrounds.gradient(story.backgroundKey),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(Icons.graphic_eq_rounded,
                      size: 64,
                      color: Colors.white.withValues(alpha: 0.30)),
                  Container(
                    width: 62,
                    height: 62,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.22),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      ready && (ctrl?.value.isPlaying ?? false)
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 34,
                      color: Colors.white,
                    ),
                  ),
                  if (!ready)
                    const Positioned(
                      bottom: 10,
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white70),
                      ),
                    ),
                ],
              ),
            );
          }),
        );
      }

      if (ready && ctrl != null) {
        return GestureDetector(
          onTap: _toggleEmbeddedPlay,
          child: AspectRatio(
            aspectRatio: ctrl.value.aspectRatio,
            child: VideoPlayer(ctrl),
          ),
        );
      }

      // Buffering — cover image behind a spinner.
      return AspectRatio(
        aspectRatio: 9 / 16,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _sharedCoverImage(story),
            const Center(
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Colors.white70),
            ),
          ],
        ),
      );
    }

    // Photo post — cover/image at a portrait ratio.
    if (type == 'photo') {
      return AspectRatio(
        aspectRatio: 4 / 5,
        child: _sharedCoverImage(story),
      );
    }

    // Poetry / text — themed panel carrying the piece itself.
    final title = story.sharedPostTitle?.trim() ?? '';
    final content = story.sharedPostContent?.trim() ?? '';
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 170),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: StoryBackgrounds.gradient(story.backgroundKey),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title.isNotEmpty) ...[
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: GoogleFonts.playfairDisplay(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                height: 1.4,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (content.isNotEmpty)
            Text(
              content,
              maxLines: 7,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                fontSize: 13.5,
                height: 1.6,
                color: Colors.white.withValues(alpha: 0.92),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sharedCoverImage(StoryModel story) {
    final url = _firstNonEmpty([story.sharedPostCover, story.sharedPostImage]);
    if (url == null) {
      return Container(
        color: Colors.black12,
        alignment: Alignment.center,
        child: const Icon(Icons.image_outlined,
            size: 42, color: Colors.white38),
      );
    }
    return Image.network(
      url,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(
        color: Colors.black12,
        alignment: Alignment.center,
        child: const Icon(Icons.image_outlined,
            size: 42, color: Colors.white38),
      ),
    );
  }

  String? _firstNonEmpty(List<String?> urls) {
    for (final u in urls) {
      if (u != null && u.isNotEmpty) return u;
    }
    return null;
  }

  Widget _buildSharedAuthorStrip(StoryModel story) {
    final username = story.sharedPostAuthorUsername?.trim() ?? '';
    final String name =
        (story.sharedPostAuthorName?.trim().isNotEmpty ?? false)
            ? story.sharedPostAuthorName!.trim()
            : (username.isNotEmpty ? username : 'Writer');

    String typeLabel;
    switch (story.sharedPostType) {
      case 'reel':
        typeLabel = 'Reel';
        break;
      case 'audio':
        typeLabel = 'Audio post';
        break;
      case 'photo':
        typeLabel = 'Photo post';
        break;
      default:
        typeLabel = 'Post';
    }

    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Row(
        children: [
          // Task 60 — tapping the uploader's avatar opens their profile.
          GestureDetector(
            onTap: () => _openSharedAuthorProfile(story),
            child: UserAvatar(
              name: name,
              imageUrl: story.sharedPostAuthorImage,
              radius: 15,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // Task 60 — tapping the uploader's name opens their profile.
              onTap: () => _openSharedAuthorProfile(story),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                        ),
                      ),
                      // Task 71 fix — embedded post author who is a moderator
                      // wears the GREEN tick; verified writers stay blue.
                      if (story.sharedPostAuthorIsModerator) ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.verified_rounded,
                            size: 15, color: Colors.green),
                      ] else if (story.sharedPostAuthorVerified) ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.verified_rounded,
                            size: 15, color: Color(0xFF1D9BF0)),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$typeLabel · tap to view',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                      fontSize: 10.5,
                      color: Colors.black45,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.85),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.arrow_outward_rounded,
                size: 14, color: Colors.white),
          ),
        ],
      ),
    );
  }

  /// Task 60 — open the shared post's uploader profile from the story embed.
  Future<void> _openSharedAuthorProfile(StoryModel story) async {
    final uid = story.sharedPostAuthorUid;
    if (uid == null || uid.isEmpty) return;
    _sheetOpen = true;
    _progress.stop();
    _syncVideoPlayback();
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ProfileScreen(uid: uid)),
      );
    } catch (_) {
      // navigation hiccup — never break the viewer
    }
    if (!mounted) return;
    _sheetOpen = false;
    _resumeProgress();
    _syncVideoPlayback();
  }

  // ── Linked post chip ────────────────────────────────────────────────────

  Widget _buildLinkChip() {
    return GestureDetector(
      onTap: _openLinkedPost,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
        ),
        child: Text(
          '🔗 View post',
          style: GoogleFonts.dmSans(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

}

// ═══════════════════════════════════════════════════════════════════════════
// Viewers bottom sheet — author only (enforced server-side by get_story_viewers).
// ═══════════════════════════════════════════════════════════════════════════

class _StoryViewersSheet extends StatefulWidget {
  final String storyId;
  final int viewsCount;

  const _StoryViewersSheet({
    required this.storyId,
    required this.viewsCount,
  });

  @override
  State<_StoryViewersSheet> createState() => _StoryViewersSheetState();
}

class _StoryViewersSheetState extends State<_StoryViewersSheet> {
  late final Future<List<Map<String, dynamic>>> _future =
      StoriesService.instance.fetchViewers(widget.storyId);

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
          const SizedBox(height: 14),
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: col.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Story viewers',
            style: GoogleFonts.playfairDisplay(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: col.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '${widget.viewsCount} view${widget.viewsCount == 1 ? '' : 's'}',
            style: GoogleFonts.dmSans(fontSize: 12.5, color: col.subtext),
          ),
          const SizedBox(height: 8),
          Flexible(
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: SizedBox(
                        width: 26,
                        height: 26,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    ),
                  );
                }
                if (snapshot.hasError) {
                  return Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.visibility_off_outlined,
                            size: 40, color: col.muted),
                        const SizedBox(height: 12),
                        Text(
                          'Could not load viewers.',
                          style: GoogleFonts.dmSans(
                              fontSize: 13.5, color: col.subtext),
                        ),
                      ],
                    ),
                  );
                }
                final viewers = snapshot.data ?? const [];
                if (viewers.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.remove_red_eye_outlined,
                            size: 40, color: col.muted),
                        const SizedBox(height: 12),
                        Text(
                          'No views yet',
                          style: GoogleFonts.playfairDisplay(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: col.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'When someone sees your story, they appear here.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.dmSans(
                              fontSize: 12.5, color: col.subtext),
                        ),
                      ],
                    ),
                  );
                }
                return ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                  itemCount: viewers.length,
                  itemBuilder: (context, index) {
                    final v = viewers[index];
                    final name = v['viewer_name']?.toString();
                    final reaction = v['reaction']?.toString();
                    final viewedAt =
                        DateTime.tryParse(v['created_at']?.toString() ?? '') ??
                            DateTime.now();
                    return Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                              color: col.border.withValues(alpha: 0.5)),
                        ),
                      ),
                      child: Row(
                        children: [
                          UserAvatar(
                            name: (name != null && name.isNotEmpty)
                                ? name
                                : 'Writer',
                            imageUrl: v['viewer_image']?.toString(),
                            radius: 17,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  (name != null && name.isNotEmpty)
                                      ? name
                                      : 'Writer',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: col.text,
                                  ),
                                ),
                                RelativeTimeText(
                                  dateTime: viewedAt,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11, color: col.subtext),
                                ),
                              ],
                            ),
                          ),
                          if (reaction != null && reaction.isNotEmpty)
                            Text(
                              reaction,
                              style: const TextStyle(fontSize: 19),
                            )
                          else
                            Icon(Icons.remove_red_eye_outlined,
                                size: 15, color: col.subtext),
                        ],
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
}

// ═══════════════════════════════════════════════════════════════════════════
// Task 63 — Instagram-style story reply composer. Sends the message (or a
// quick emoji) straight to the story owner's DMs via request_dm — the same
// mutual-follow + block guards as the chat screen apply server-side.
// ═══════════════════════════════════════════════════════════════════════════

class _StoryReplySheet extends StatefulWidget {
  final String ownerUid;
  final String ownerName;
  final StoryModel? story;

  const _StoryReplySheet({
    required this.ownerUid,
    required this.ownerName,
    this.story,
  });

  @override
  State<_StoryReplySheet> createState() => _StoryReplySheetState();
}

class _StoryReplySheetState extends State<_StoryReplySheet> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _sending = false;

  // Quick emojis — tap with an empty field to send instantly (Instagram).
  static const List<String> _emojis = [
    '❤️', '🔥', '😂', '😮', '🙏', '✨', '👏', '😍',
  ];

  bool get _canSend => _ctrl.text.trim().isNotEmpty && !_sending;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      content: Text(message, style: GoogleFonts.dmSans()),
      backgroundColor: Colors.redAccent,
    ));
  }

  String _friendly(Object e) {
    final msg = e.toString().toLowerCase();
    if (msg.contains('who follow you back')) {
      return 'You can only message writers who follow you back.';
    }
    if (msg.contains('cannot message')) {
      return 'You cannot message this writer.';
    }
    if (msg.contains('not authenticated')) {
      return 'Please sign in again and try.';
    }
    return 'Could not send the reply. Please try again.';
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    setState(() => _sending = true);
    try {
      // Task 66 — replies ALWAYS reach the owner now: mutuals get the message
      // directly in the chat, non-mutuals get it in their DM Requests folder
      // (Instagram behaviour) — never a silent failure.
      // Task 68 — the story id rides along so the DM renders the quoted
      // story card above the reply text.
      final kind = await ChatService.instance.requestStoryReply(
        widget.ownerUid,
        text,
        storyId: widget.story?.id,
      );
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Text(
          kind == 'request'
              ? 'Reply sent — ${widget.ownerName} will find it in their message requests.'
              : 'Reply sent to ${widget.ownerName}.',
          style: GoogleFonts.dmSans(),
        ),
        backgroundColor: AppConstants.inkColor,
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      _snack(_friendly(e));
    }
  }

  void _onEmojiTap(String emoji) {
    // Instagram behaviour: quick-tap sends the emoji alone.
    if (_ctrl.text.trim().isEmpty && !_sending) {
      _ctrl.text = emoji;
      _send();
      return;
    }
    _ctrl.text = '${_ctrl.text}$emoji';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: col.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Reply to ${widget.ownerName}',
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    color: col.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Goes straight to their messages',
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
                ),
                const SizedBox(height: 14),
                // Quick emoji strip (Instagram-style, above the field).
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _emojis.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 6),
                    itemBuilder: (context, i) {
                      return GestureDetector(
                        onTap: () => _onEmojiTap(_emojis[i]),
                        child: Container(
                          width: 40,
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: col.card,
                            shape: BoxShape.circle,
                            border: Border.all(color: col.border),
                          ),
                          child: Text(
                            _emojis[i],
                            style: const TextStyle(fontSize: 19),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ctrl,
                        focusNode: _focus,
                        autofocus: true,
                        maxLines: 1,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                        style: GoogleFonts.dmSans(
                            fontSize: 14, color: col.text),
                        decoration: InputDecoration(
                          hintText: 'Write a message…',
                          hintStyle: GoogleFonts.dmSans(
                              fontSize: 13,
                              color: col.subtext.withValues(alpha: 0.6)),
                          isDense: true,
                          filled: true,
                          fillColor: col.card,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide(color: col.border),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide(color: col.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide(
                                color: AppConstants.goldColor, width: 1.4),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      onTap: _canSend ? _send : null,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _canSend
                              ? AppConstants.goldColor
                              : col.card,
                          border: Border.all(
                            color: _canSend
                                ? AppConstants.goldColor
                                : col.border,
                          ),
                        ),
                        child: _sending
                            ? const Padding(
                                padding: EdgeInsets.all(11),
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : Icon(Icons.send_rounded,
                                size: 19,
                                color: _canSend
                                    ? Colors.white
                                    : col.muted),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
