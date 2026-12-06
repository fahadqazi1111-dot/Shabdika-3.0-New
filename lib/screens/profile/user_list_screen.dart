// ignore_for_file: deprecated_member_use, unused_import

import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../models/user_model.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import '../home_screen.dart';
import '../../utils/image_util.dart';
import '../../widgets/badge_icon.dart';

/// [listType] controls which trailing action is shown:
///   'followers' + isOwner → three-dots → "Remove follower" (instant removal)
///   'following' + isOwner → Follow/Unfollow toggle (defaults to Following)
///   null / others         → Follow/Unfollow toggle
class UserListScreen extends StatefulWidget {
  final String title;
  final Stream<List<UserModel>> userStream;
  final String? listType;
  final bool isOwner;

  /// Shabdika 3.0 revision 1 — how many admin-added (ghost) followers the
  /// list owner has. They count toward the displayed follower number but
  /// never appear as profiles; the list shows a privacy note instead.
  final int hiddenFollowersCount;

  const UserListScreen({
    super.key,
    required this.title,
    required this.userStream,
    this.listType,
    this.isOwner = false,
    this.hiddenFollowersCount = 0,
  });

  @override
  State<UserListScreen> createState() => _UserListScreenState();
}

class _UserListScreenState extends State<UserListScreen> {
  // Per-user optimistic override so taps feel instant without waiting for poll.
  final Map<String, bool?> _localFollowOverrides = {};
  // UIDs instantly removed from the followers list before the stream re-polls.
  final Set<String> _removedUids = {};

  /// Revision 1 — show the privacy note only on Followers lists where the
  /// owner has admin-added (ghost) followers that are hidden from the list.
  bool get _showPrivacyFooter =>
      widget.listType == 'followers' && widget.hiddenFollowersCount > 0;

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        title: Text(
          widget.title.toUpperCase(),
          style: GoogleFonts.dmSans(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            letterSpacing: 2,
            color: col.text,
          ),
        ),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: StreamBuilder<List<UserModel>>(
        stream: widget.userStream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(
                child: CircularProgressIndicator(color: AppConstants.goldColor));
          }

          final users = (snapshot.data ?? [])
              .where((u) => !_removedUids.contains(u.uid))
              .toList();

          if (users.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.people_outline,
                      size: 48,
                      color: AppConstants.goldColor.withValues(alpha: 0.2)),
                  const SizedBox(height: 16),
                  Text(
                    "No soulful connections yet",
                    style: GoogleFonts.dmSans(color: AppColors.of(context).muted),
                  ),
                ],
              ),
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            // Revision 1 — one extra footer row carries the privacy note for
            // the hidden (admin-added) follower portion when present.
            itemCount:
                users.length + (_showPrivacyFooter ? 1 : 0),
            itemBuilder: (context, index) {
              if (_showPrivacyFooter && index == users.length) {
                return Container(
                  margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.of(context)
                        .inputFill
                        .withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: AppColors.of(context)
                            .border
                            .withValues(alpha: 0.7)),
                  ),
                  child: Row(children: [
                    Icon(Icons.lock_outline_rounded,
                        size: 15,
                        color: AppColors.of(context).muted),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Some followers are not visible due to privacy settings.',
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            color: AppColors.of(context).muted,
                            height: 1.4),
                      ),
                    ),
                  ]),
                );
              }
              final user = users[index];
              return _buildUserTile(context, user);
            },
          );
        },
      ),
    );
  }

  Widget _buildUserTile(BuildContext context, UserModel user) {
    final currentUid = AuthService.instance.currentUid;
    final isMe = user.uid == currentUid;

    return ListTile(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (context) => ProfileScreen(uid: user.uid)),
        );
      },
      leading: UserAvatar(
        name: user.name,
        imageUrl: user.profileImageUrl,
        radius: 24,
      ),
      title: Row(
        children: [
          Flexible(
              child: Text(user.name,
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      color: AppColors.of(context).text),
                  overflow: TextOverflow.ellipsis)),
          // Task 68 — moderators wear the GREEN tick ONLY (their isVerified
          // is true, which used to draw the blue tick next to the green one).
          if (!(user.role == 'moderator' || user.badges.contains('moderator')) &&
              user.isVerified)
            const BadgeIcon(badgeId: 'verified', size: 15),
          if (user.role == 'moderator' || user.badges.contains('moderator'))
            const BadgeIcon(badgeId: 'moderator', size: 15),
          ...user.badges
              .where((b) => b != 'verified' && b != 'moderator')
              .map((b) => BadgeIcon(badgeId: b, size: 15)),
        ],
      ),
      subtitle: Text(
        user.username.startsWith('@') ? user.username : "@${user.username}",
        style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.goldColor),
      ),
      trailing: isMe
          ? const SizedBox(width: 40)
          : _buildTrailing(user),
    );
  }

  Widget _buildTrailing(UserModel user) {
    // Own followers list → three-dots popup with "Remove follower"
    if (widget.listType == 'followers' && widget.isOwner) {
      return SizedBox(
        width: 40,
        child: PopupMenuButton<String>(
          icon: Icon(Icons.more_vert_rounded,
              color: AppColors.of(context).ink, size: 20),
          onSelected: (value) {
            if (value == 'remove') {
              setState(() => _removedUids.add(user.uid));
              SupabaseService.instance.removeFollower(user.uid);
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'remove',
              child: Row(
                children: [
                  const Icon(Icons.person_remove_outlined,
                      size: 18, color: AppConstants.roseColor),
                  const SizedBox(width: 10),
                  Text('Remove follower',
                      style: GoogleFonts.dmSans(
                          fontSize: 13,
                          color: AppConstants.roseColor,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // Own following list → Unfollow toggle (initialData defaults to true
    // since every user in this list is someone we already follow).
    // Other lists → Follow/Unfollow toggle using cached initial state.
    final cachedState =
        SupabaseService.instance.getCachedFollowState(user.uid);
    final initialFollowing =
        widget.listType == 'following' && widget.isOwner
            ? (cachedState ?? true)
            : cachedState;

    return SizedBox(
      width: 90,
      height: 32,
      child: StreamBuilder<bool>(
        stream: SupabaseService.instance.isFollowingStream(user.uid),
        initialData: initialFollowing,
        builder: (context, snapshot) {
          final isFollowing =
              _localFollowOverrides[user.uid] ?? snapshot.data ?? false;
          return OutlinedButton(
            onPressed: () {
              final newVal = !isFollowing;
              setState(() => _localFollowOverrides[user.uid] = newVal);
              if (newVal) {
                SupabaseService.instance.followUser(user.uid);
              } else {
                SupabaseService.instance.unfollowUser(user.uid);
              }
            },
            style: OutlinedButton.styleFrom(
              backgroundColor:
                  isFollowing ? Colors.transparent : AppColors.of(context).ink,
              foregroundColor:
                  isFollowing ? AppColors.of(context).ink : Colors.white,
              side: BorderSide(color: AppColors.of(context).ink, width: 1),
              padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: Text(
              isFollowing ? "Unfollow" : "Follow",
              style: GoogleFonts.dmSans(
                  fontSize: 10, fontWeight: FontWeight.bold),
            ),
          );
        },
      ),
    );
  }
}
