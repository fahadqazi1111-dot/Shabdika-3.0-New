// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../screens/stories/create_story_screen.dart';
import '../screens/stories/story_viewer_screen.dart';
import '../services/auth_service.dart';
import '../services/stories_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import 'user_avatar.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Phase 3: stories rail for the home feed.
///
/// Self-contained StatefulWidget: fetches the grouped story feed itself on
/// init and re-fetches after every viewer / create round-trip. The parent can
/// also trigger a refresh (e.g. from pull-to-refresh) via a
/// GlobalKey<StoryTrayState> → state.refresh().
///
/// Layout: "Your story" tile first (avatar + "+" badge when no active own
/// story, gold-ring avatar when there is), then one ringed circle per other
/// author — gold sweep for groups with unseen stories, muted grey when fully
/// viewed. Errors are silent by design: on failure the rail simply shows
/// "Your story" and nothing else.
/// ─────────────────────────────────────────────────────────────────────────
class StoryTray extends StatefulWidget {
  const StoryTray({super.key});

  @override
  State<StoryTray> createState() => StoryTrayState();
}

class StoryTrayState extends State<StoryTray> {
  List<StoryGroupModel> _groups = const [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  /// Re-fetch the story feed. Silent on failure (keeps whatever is shown).
  Future<void> refresh() async {
    try {
      final groups = await StoriesService.instance.fetchStoryFeed();
      if (mounted) {
        setState(() {
          _groups = groups;
          _loaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  StoryGroupModel? get _ownGroup {
    final uid = StoriesService.instance.currentUid;
    if (uid == null) return null;
    for (final group in _groups) {
      if (group.authorUid == uid) return group;
    }
    return null;
  }

  Future<void> _openViewer(int groupIndex) async {
    if (groupIndex < 0 || groupIndex >= _groups.length) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StoryViewerScreen(
          groups: _groups,
          initialGroupIndex: groupIndex,
        ),
      ),
    );
    if (mounted) refresh(); // viewed flags changed → update the rings
  }

  Future<void> _openCreate() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const CreateStoryScreen()),
    );
    if (mounted) refresh();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final profile = AuthService.instance.currentProfile;
    final own = _ownGroup;
    final ownIndex = own == null ? -1 : _groups.indexOf(own);
    final uid = StoriesService.instance.currentUid;
    final others = <MapEntry<int, StoryGroupModel>>[];
    for (var i = 0; i < _groups.length; i++) {
      if (_groups[i].authorUid != uid) others.add(MapEntry(i, _groups[i]));
    }

    return Container(
      width: double.infinity,
      color: col.surface,
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: SizedBox(
        height: 104,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: 1 + others.length,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(right: 14),
                child: _YourStoryTile(
                  name: profile?.name ?? 'You',
                  imageUrl: profile?.profileImageUrl,
                  hasStory: own != null,
                  unviewed: own?.hasUnviewed ?? false,
                  onTap: own == null
                      ? _openCreate
                      : () => _openViewer(ownIndex),
                  onAddTap: _openCreate,
                ),
              );
            }
            final entry = others[index - 1];
            final group = entry.value;
            return Padding(
              padding: const EdgeInsets.only(right: 14),
              child: _StoryGroupTile(
                name:
                    (group.authorName != null && group.authorName!.isNotEmpty)
                        ? group.authorName!
                        : 'Writer',
                imageUrl: group.authorImage,
                unviewed: group.hasUnviewed,
                onTap: () => _openViewer(entry.key),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Tiles
// ═══════════════════════════════════════════════════════════════════════════

class _YourStoryTile extends StatelessWidget {
  final String name;
  final String? imageUrl;
  final bool hasStory;
  final bool unviewed;
  final VoidCallback onTap;
  final VoidCallback onAddTap;

  const _YourStoryTile({
    required this.name,
    required this.imageUrl,
    required this.hasStory,
    required this.unviewed,
    required this.onTap,
    required this.onAddTap,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            GestureDetector(
              onTap: onTap,
              child: _StoryRing(
                unviewed: hasStory && unviewed,
                child: UserAvatar(name: name, imageUrl: imageUrl, radius: 25),
              ),
            ),
            Positioned(
              right: -2,
              bottom: -2,
              child: GestureDetector(
                onTap: onAddTap,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: hasStory
                        ? AppConstants.goldColor
                        : AppConstants.inkColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: col.surface, width: 2),
                  ),
                  child: const Icon(Icons.add_rounded,
                      size: 13, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: 68,
          child: Text(
            'Your story',
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: col.text,
            ),
          ),
        ),
      ],
    );
  }
}

class _StoryGroupTile extends StatelessWidget {
  final String name;
  final String? imageUrl;
  final bool unviewed;
  final VoidCallback onTap;

  const _StoryGroupTile({
    required this.name,
    required this.imageUrl,
    required this.unviewed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(
      children: [
        GestureDetector(
          onTap: onTap,
          child: _StoryRing(
            unviewed: unviewed,
            child: UserAvatar(name: name, imageUrl: imageUrl, radius: 25),
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: 68,
          child: Text(
            name,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: col.text,
            ),
          ),
        ),
      ],
    );
  }
}

/// Avatar ring: animated gold sweep while the group has unseen stories,
/// muted grey sweep once everything is viewed. The gold ring does a one-shot
/// reveal spin (implicit tween — no repeating timers to dispose).
class _StoryRing extends StatelessWidget {
  final bool unviewed;
  final Widget child;

  const _StoryRing({required this.unviewed, required this.child});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final ring = Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: unviewed
            ? const SweepGradient(colors: [
                Color(0xFFD4AF37), // gold
                Color(0xFFF1E3A3), // pale gold
                Color(0xFFD4AF37), // gold
              ])
            : const SweepGradient(colors: [
                Color(0xFF9CA3AF), // grey-400
                Color(0xFF6B7280), // grey-500
              ]),
      ),
    );

    final Widget ringLayer = unviewed
        ? TweenAnimationBuilder<double>(
            tween: Tween(begin: 1.6, end: 0.0),
            duration: const Duration(milliseconds: 900),
            curve: Curves.easeOutCubic,
            builder: (context, angle, cachedRing) =>
                Transform.rotate(angle: angle, child: cachedRing),
            child: ring,
          )
        : ring;

    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        alignment: Alignment.center,
        children: [
          ringLayer,
          // Gap ring — matches the card surface so the avatar "floats".
          Container(
            width: 55,
            height: 55,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: col.surface,
            ),
          ),
          SizedBox(
            width: 51,
            height: 51,
            child: child,
          ),
        ],
      ),
    );
  }
}
