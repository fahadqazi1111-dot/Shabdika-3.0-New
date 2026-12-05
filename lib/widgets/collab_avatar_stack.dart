// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Collaboration avatar stack
//
// The shared avatar row shown on collaborative posts / Bytes / detail views:
// the author's avatar first, then the accepted collaborators', overlapping
// with a ring border (max 3 faces + a gold "+N" bubble). A small gold
// "Follow" pill expands an animated panel listing author + collaborators,
// each with its own self-contained Follow / Requested / Following toggle.
// Tapping any avatar opens that writer's profile.
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/user_model.dart';
import '../screens/home_screen.dart'; // ProfileScreen
import '../services/collab_service.dart';
import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import 'user_avatar.dart';

class CollabAvatarStack extends StatefulWidget {
  final String authorUid;
  final String authorName;
  final String? authorImage;
  final List<String> collaboratorUids;
  final double avatarRadius;

  const CollabAvatarStack({
    super.key,
    required this.authorUid,
    required this.authorName,
    this.authorImage,
    this.collaboratorUids = const [],
    this.avatarRadius = 14,
  });

  @override
  State<CollabAvatarStack> createState() => _CollabAvatarStackState();
}

class _CollabAvatarStackState extends State<CollabAvatarStack> {
  /// Faces shown in the row: author + first two collaborators.
  static const int _maxFaces = 3;

  final Map<String, UserModel> _profiles = {};
  bool _profilesLoaded = false;
  bool _panelOpen = false;

  @override
  void initState() {
    super.initState();
    _loadProfiles();
  }

  @override
  void didUpdateWidget(covariant CollabAvatarStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authorUid != widget.authorUid ||
        oldWidget.collaboratorUids.join('|') != widget.collaboratorUids.join('|')) {
      _loadProfiles();
    }
  }

  Future<void> _loadProfiles() async {
    // Errors are silent — an empty result simply falls back to the author.
    try {
      final profiles = await CollabService.instance
          .fetchProfiles({widget.authorUid, ...widget.collaboratorUids}.toList());
      if (!mounted) return;
      setState(() {
        for (final p in profiles) {
          _profiles[p.uid] = p;
        }
        _profilesLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _profilesLoaded = true);
    }
  }

  /// Deduped collaborator list (never re-render the author twice).
  List<String> get _collaborators => widget.collaboratorUids
      .where((c) => c.isNotEmpty && c != widget.authorUid)
      .toList();

  /// fetchProfiles failed / returned nothing → author-only fallback.
  bool get _loadFailed =>
      _profilesLoaded && _profiles.isEmpty && _collaborators.isNotEmpty;

  void _openProfile(String uid) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: uid)));
  }

  @override
  Widget build(BuildContext context) {
    // Clean empty behavior: no collaborators → just the author avatar.
    if (_collaborators.isEmpty || _loadFailed) {
      return UserAvatar(
        name: widget.authorName,
        imageUrl: widget.authorImage,
        radius: widget.avatarRadius,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildStack(context),
            const SizedBox(width: 8),
            _buildFollowPill(),
          ],
        ),
        // Expanding collaborator panel (author + every collaborator).
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOut,
          alignment: Alignment.topLeft,
          child: !_panelOpen
              ? const SizedBox(width: double.infinity)
              : _buildPanel(context),
        ),
      ],
    );
  }

  // ── Overlapping avatar row ────────────────────────────────────────────────

  Widget _buildStack(BuildContext context) {
    final double d = widget.avatarRadius * 2;
    final double ring = (widget.avatarRadius * 0.16).clamp(1.5, 3.0).toDouble();
    final Color ringColor = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : AppColors.of(context).surface;

    final collabs = _collaborators;
    final shown = collabs.take(_maxFaces - 1).toList();
    final remaining = collabs.length - shown.length;
    final hasMore = remaining > 0;
    final double step = d * 0.6; // ~40% overlap
    final int circleCount = shown.length + 1 + (hasMore ? 1 : 0);
    final double width = d + (circleCount - 1) * step;

    return SizedBox(
      width: width,
      height: d,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Author first, then collaborators (later faces paint on top).
          Positioned(
            left: 0,
            child: _faceCircle(context, widget.authorUid, ring, ringColor),
          ),
          for (var i = 0; i < shown.length; i++)
            Positioned(
              left: (i + 1) * step,
              child: _faceCircle(context, shown[i], ring, ringColor),
            ),
          if (hasMore)
            Positioned(
              left: (shown.length + 1) * step,
              child: _moreCircle(context, remaining, d, ring, ringColor),
            ),
        ],
      ),
    );
  }

  Widget _faceCircle(BuildContext context, String uid, double ring, Color ringColor) {
    final user = _profiles[uid];
    final bool isAuthor = uid == widget.authorUid;
    return Container(
      padding: EdgeInsets.all(ring),
      decoration: BoxDecoration(shape: BoxShape.circle, color: ringColor),
      child: UserAvatar(
        name: user?.name ?? (isAuthor ? widget.authorName : 'Writer'),
        imageUrl: user?.profileImageUrl ?? (isAuthor ? widget.authorImage : null),
        radius: widget.avatarRadius - ring,
        onTap: () => _openProfile(uid),
      ),
    );
  }

  Widget _moreCircle(BuildContext context, int n, double d, double ring, Color ringColor) {
    return Container(
      padding: EdgeInsets.all(ring),
      decoration: BoxDecoration(shape: BoxShape.circle, color: ringColor),
      child: Container(
        width: d - ring * 2,
        height: d - ring * 2,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppConstants.goldColor,
        ),
        child: Text(
          '+$n',
          style: GoogleFonts.dmSans(
            fontSize: widget.avatarRadius * 0.6,
            fontWeight: FontWeight.w800,
            color: Colors.black,
          ),
        ),
      ),
    );
  }

  // ── Gold follow pill ──────────────────────────────────────────────────────

  Widget _buildFollowPill() {
    return GestureDetector(
      onTap: () => setState(() => _panelOpen = !_panelOpen),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: AppConstants.goldColor,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _panelOpen ? Icons.keyboard_arrow_up_rounded : Icons.person_add_alt_rounded,
              size: 13,
              color: Colors.black,
            ),
            const SizedBox(width: 4),
            Text(
              'Follow',
              style: GoogleFonts.dmSans(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Colors.black,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Expanding collaborator panel ──────────────────────────────────────────

  Widget _buildPanel(BuildContext context) {
    final uids = [widget.authorUid, ..._collaborators];
    return Container(
      margin: const EdgeInsets.only(top: 8),
      constraints: const BoxConstraints(maxWidth: 300),
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.of(context).surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.of(context).border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final uid in uids)
            _CollabPersonRow(
              key: ValueKey('collab_$uid'),
              uid: uid,
              user: _profiles[uid],
              fallbackName: uid == widget.authorUid ? widget.authorName : 'Writer',
              fallbackImage: uid == widget.authorUid ? widget.authorImage : null,
              onOpenProfile: _openProfile,
            ),
        ],
      ),
    );
  }
}

// One person inside the expanded panel: avatar + name (@username) and a
// self-contained follow toggle (mirrors the pattern in home_screen's
// _FollowButton — cached initial data + optimistic local override).
class _CollabPersonRow extends StatelessWidget {
  final String uid;
  final UserModel? user;
  final String fallbackName;
  final String? fallbackImage;
  final void Function(String uid) onOpenProfile;

  const _CollabPersonRow({
    super.key,
    required this.uid,
    this.user,
    required this.fallbackName,
    this.fallbackImage,
    required this.onOpenProfile,
  });

  @override
  Widget build(BuildContext context) {
    final name = (user?.name.isNotEmpty ?? false) ? user!.name : fallbackName;
    final username = user?.username ?? '';
    final bool isSelf = SupabaseService.instance.currentUid == uid;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          UserAvatar(
            name: name,
            imageUrl: user?.profileImageUrl ?? fallbackImage,
            radius: 13,
            onTap: () => onOpenProfile(uid),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.of(context).text,
                  ),
                ),
                if (username.isNotEmpty)
                  Text(
                    username.startsWith('@') ? username : '@$username',
                    style: GoogleFonts.dmSans(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppConstants.goldColor,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isSelf)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: AppConstants.inkColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'You',
                style: GoogleFonts.dmSans(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: AppConstants.inkColor,
                ),
              ),
            )
          else
            _CollabFollowButton(uid: uid, isPrivate: user?.isPrivate ?? false),
        ],
      ),
    );
  }
}

// Per-person follow toggle: 'none' → Follow (public) or request
// (private accounts), 'requested' → cancel, 'following' → unfollow.
class _CollabFollowButton extends StatefulWidget {
  final String uid;
  final bool isPrivate;
  const _CollabFollowButton({required this.uid, this.isPrivate = false});

  @override
  State<_CollabFollowButton> createState() => _CollabFollowButtonState();
}

class _CollabFollowButtonState extends State<_CollabFollowButton> {
  String? _localOverride; // 'following' | 'requested' | 'none'

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: SupabaseService.instance.getFollowStatusStream(widget.uid),
      initialData: SupabaseService.instance.getCachedFollowStatus(widget.uid) ?? 'none',
      builder: (context, snap) {
        final status = _localOverride ?? snap.data ?? 'none';
        final isFollowing = status == 'following';
        final isRequested = status == 'requested';

        String label;
        Color bg;
        Color fg;
        BorderSide? side;
        if (isFollowing) {
          label = 'Following';
          bg = Colors.transparent;
          fg = AppColors.of(context).ink;
          side = BorderSide(color: AppColors.of(context).ink);
        } else if (isRequested) {
          label = 'Requested';
          bg = Colors.transparent;
          fg = AppConstants.mutedColor;
          side = BorderSide(color: Colors.grey.shade400);
        } else {
          label = 'Follow';
          bg = AppConstants.goldColor;
          fg = Colors.black;
          side = null;
        }

        return GestureDetector(
          onTap: () {
            setState(() {
              if (isFollowing || isRequested) {
                _localOverride = 'none';
              } else {
                _localOverride = widget.isPrivate ? 'requested' : 'following';
              }
            });
            if (isFollowing) {
              SupabaseService.instance.unfollowUser(widget.uid);
            } else if (isRequested) {
              SupabaseService.instance.cancelFollowRequest(widget.uid);
            } else if (widget.isPrivate) {
              SupabaseService.instance.sendFollowRequest(widget.uid);
            } else {
              SupabaseService.instance.followUser(widget.uid);
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: side == null ? null : Border.fromBorderSide(side),
            ),
            child: Text(
              label,
              style: GoogleFonts.dmSans(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: fg,
              ),
            ),
          ),
        );
      },
    );
  }
}
