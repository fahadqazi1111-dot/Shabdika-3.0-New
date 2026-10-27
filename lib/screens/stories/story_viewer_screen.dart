// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/post_model.dart';
import '../../services/stories_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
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
  static const List<String> _reactions = ['❤️', '🔥', '😂', '😮', '🙏'];

  int _groupIndex = 0;
  int _storyIndex = 0;

  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _storyDuration,
  );

  final Set<String> _markedStoryIds = <String>{};
  String? _sentReaction;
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
    _sentReaction = story.myReaction;
    if (story.isExpired) {
      _goNext(); // defensive — the feed already filters expired stories
      return;
    }
    _startProgress();
    _markViewedSilently(story);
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

  Future<void> _react(String emoji) async {
    if (_reacting) return;
    final story = _currentStory;
    setState(() {
      _reacting = true;
      _sentReaction = emoji;
    });
    try {
      await StoriesService.instance.markViewed(story.id, reaction: emoji);
    } on StoriesException catch (e) {
      if (!mounted) return;
      setState(() => _sentReaction = story.myReaction);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message, style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _sentReaction = story.myReaction);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not send reaction. Please try again.',
              style: GoogleFonts.dmSans()),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _reacting = false);
    }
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
    final postId = _currentStory.linkPostId;
    if (postId == null || postId.isEmpty) return;
    _sheetOpen = true;
    _progress.stop();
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
          },
          onLongPressEnd: (_) {
            _holding = false;
            _resumeProgress();
          },
          child: Container(
            decoration:
                BoxDecoration(gradient: StoryBackgrounds.gradient(story.backgroundKey)),
            child: SafeArea(
              child: Stack(
                children: [
                  // Story text
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 36),
                      child: Text(
                        story.content,
                        textAlign: TextAlign.center,
                        style: GoogleFonts.playfairDisplay(
                          fontSize: _textFontSize(story.content),
                          fontWeight: FontWeight.w600,
                          height: 1.7,
                          color: Colors.white,
                        ),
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

                  // Bottom: linked-post chip + reaction row.
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Column(
                      children: [
                        if (story.linkPostId != null &&
                            story.linkPostId!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: _buildLinkChip(),
                          ),
                        _buildReactionRow(),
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
          '🔗 Post dekhein',
          style: GoogleFonts.dmSans(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  // ── Reactions ───────────────────────────────────────────────────────────

  Widget _buildReactionRow() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: _reactions.map((emoji) {
        final sent = _sentReaction == emoji;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: GestureDetector(
            onTap: () => _react(emoji),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: sent
                    ? Colors.white.withValues(alpha: 0.32)
                    : Colors.white.withValues(alpha: 0.10),
                border: Border.all(
                  color: sent
                      ? Colors.white.withValues(alpha: 0.7)
                      : Colors.white.withValues(alpha: 0.18),
                ),
              ),
              child: Center(
                child: Text(
                  emoji,
                  style: TextStyle(
                    fontSize: sent ? 21 : 19,
                    color: _reacting ? Colors.white38 : Colors.white,
                  ),
                ),
              ),
            ),
          ),
        );
      }).toList(),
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
