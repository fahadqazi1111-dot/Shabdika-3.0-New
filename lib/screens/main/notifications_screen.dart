// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../../services/collab_service.dart'; // Shabdika 3.0 — collaboration invites
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../../models/notification_model.dart';
import '../../utils/image_util.dart';
import '../post_detail_screen.dart';
import '../../widgets/comments_bottom_sheet.dart';
import '../home_screen.dart';
import '../../models/user_model.dart';
import '../../widgets/user_avatar.dart';
import '../audio/live_room_screen.dart';
import '../live/live_explore_screen.dart'; // Shabdika 3.0 — video live invites
import '../../services/voice_call_service.dart';
import '../call/voice_call_screen.dart';
import '../../utils/app_theme.dart';
import '../reels/reels_viewer_screen.dart';
import '../chat/dm_list_screen.dart';



class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final AuthService _auth = AuthService.instance;

  // ── Task 64 — selection mode (bulk delete) ────────────────────────────────
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};
  bool _deleting = false;
  List<NotificationModel> _currentNotifications = const [];

  bool get _allSelected =>
      _currentNotifications.isNotEmpty &&
      _selectedIds.length == _currentNotifications.length;

  void _toggleSelectionMode() {
    setState(() {
      _selectionMode = !_selectionMode;
      _selectedIds.clear();
    });
  }

  void _toggleSelect(NotificationModel n) {
    setState(() {
      if (_selectedIds.contains(n.id)) {
        _selectedIds.remove(n.id);
      } else {
        _selectedIds.add(n.id);
      }
    });
  }

  void _selectAllOrNone() {
    setState(() {
      if (_allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(_currentNotifications.map((n) => n.id));
      }
    });
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty || _deleting) return;
    final count = _allSelected ? _currentNotifications.length : _selectedIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete notifications?', style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold)),
        content: Text(
          _allSelected
              ? 'This will permanently remove all $count notifications from your inbox.'
              : 'This will permanently remove $count notification${count == 1 ? '' : 's'}.',
          style: GoogleFonts.dmSans(fontSize: 13.5, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: TextStyle(color: Colors.red.shade600, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _deleting = true);
    try {
      if (_allSelected) {
        await SupabaseService.instance.deleteAllNotifications();
      } else {
        await SupabaseService.instance.deleteNotifications(_selectedIds.toList());
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not delete right now — check your connection and try again.',
              style: GoogleFonts.dmSans(color: Colors.white)),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _selectionMode = false;
      _selectedIds.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$count notification${count == 1 ? '' : 's'} deleted', style: GoogleFonts.dmSans(color: Colors.white)),
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppConstants.inkColor,
      ),
    );
  }

  @override
  void dispose() {
    // Task 64 — Instagram-style: leaving the inbox marks everything as read so
    // the home-screen bell resets instantly (refreshNotificationBadge runs
    // inside markAllNotificationsRead — no more stale "90" after going back).
    SupabaseService.instance.markAllNotificationsRead();
    super.dispose();
  }

  String _badgeLabel(String badgeId) {
    const labels = {
      'hot_writer':       'Hot Writer',
      'beloved':          'Beloved',
      'spark':            'Spark',
      'active_commenter': 'Active Commenter',
      'connector':        'Connector',
      'verified':         'Verified Creator',
      'top_voice':        'Top Voice',
      'contest_winner':   'Contest Winner',
      'rising':           'Rising Star',
    };
    return labels[badgeId] ?? badgeId;
  }

  Stream<List<NotificationModel>> _getNotifications() {
    return _supabaseService.getNotificationsStream();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        title: Text(
          _selectionMode ? 'SELECT ITEMS' : 'ACTIVITIES',
          style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, letterSpacing: 2, color: col.ink),
        ),
        leading: IconButton(
          icon: Icon(_selectionMode ? Icons.close_rounded : Icons.arrow_back, color: col.ink),
          onPressed: () {
            if (_selectionMode) {
              _toggleSelectionMode();
            } else {
              Navigator.pop(context);
            }
          },
        ),
        actions: [
          IconButton(
            tooltip: _selectionMode ? 'Exit selection' : 'Select notifications',
            icon: Icon(
              _selectionMode ? Icons.deselect_rounded : Icons.checklist_rounded,
              color: col.ink,
            ),
            onPressed: _toggleSelectionMode,
          ),
          const SizedBox(width: 4),
        ],
        bottom: _selectionMode
            ? PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: Container(
                  decoration: BoxDecoration(
                    color: col.surface,
                    border: Border(bottom: BorderSide(color: col.border, width: 0.6)),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 40,
                        height: 40,
                        child: Checkbox(
                          value: _allSelected,
                          activeColor: AppConstants.goldColor,
                          onChanged: (_) => _selectAllOrNone(),
                        ),
                      ),
                      GestureDetector(
                        onTap: _selectAllOrNone,
                        behavior: HitTestBehavior.opaque,
                        child: Text(
                          _allSelected ? 'Deselect all' : 'Select all',
                          style: GoogleFonts.dmSans(fontSize: 13.5, fontWeight: FontWeight.w700, color: col.text),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${_selectedIds.length} selected',
                        style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: (_selectedIds.isEmpty || _deleting) ? null : _deleteSelected,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.red.shade600,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        icon: _deleting
                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.delete_outline_rounded, size: 18),
                        label: Text('Delete', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
                      ),
                    ],
                  ),
                ),
              )
            : null,
      ),
      body: StreamBuilder<List<NotificationModel>>(
        stream: _getNotifications(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            String errorMsg = snapshot.error.toString();
            bool isIndexError = errorMsg.contains("failed-precondition") || errorMsg.contains("index");
            
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.error_outline, size: 48, color: Colors.red),
                    const SizedBox(height: 16),
                    Text(
                      isIndexError 
                        ? "Platform Syncing Required" 
                        : "Connectivity Issue",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 18),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      isIndexError 
                        ? "Administrative updates have been optimized. Please wait a few moments or contact support if this persists."
                        : "Unable to retrieve activities. Please check your internet connection.",
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(color: Colors.grey),
                    ),
                    const SizedBox(height: 24),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: AppConstants.goldColor),
                      onPressed: () => setState(() {}),
                      child: const Text("RETRY SYNC", style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ),
              ),
            );
          }

          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(color: AppConstants.goldColor));
          }
          
          final notifications = snapshot.data ?? [];
          // Keep the latest list for the selection bar (select all / delete).
          _currentNotifications = notifications;
          if (notifications.isEmpty) {
            return _buildEmptyState();
          }


          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: notifications.length,
            itemBuilder: (context, index) => _buildNotificationItem(notifications[index]),
          );
        },
      ),
    );
  }

  Widget _buildNotificationItem(NotificationModel notification) {
    IconData icon = Icons.notifications;
    Color iconColor = AppConstants.goldColor;

    // actionText = the part that comes AFTER the sender name in bold.
    // systemMessage = standalone text for notifications without a human sender.
    String? actionText;
    String? systemMessage;

    switch (notification.type) {
      case 'like':
        actionText = notification.count > 1
            ? 'and ${notification.count - 1} other${notification.count - 1 == 1 ? '' : 's'} liked your post'
            : 'liked your post';
        icon = Icons.favorite;
        iconColor = AppConstants.roseColor;
        break;
      case 'story_share':
        actionText = 'shared your post to their story';
        icon = Icons.auto_awesome;
        iconColor = AppConstants.goldColor;
        break;
      case 'story_mention':
        // Task 63 — Instagram-style story mention.
        actionText = 'mentioned you in their story';
        icon = Icons.alternate_email_rounded;
        iconColor = AppConstants.goldColor;
        break;
      case 'story_reply':
        // Task 66 — someone replied to your story (lands in your DMs/Requests).
        actionText = notification.content ?? 'replied to your story';
        icon = Icons.mark_chat_read_rounded;
        iconColor = Colors.teal.shade600;
        break;
      case 'story_repost':
        // Task 63 — someone shared your story into their story.
        actionText = 'shared your story';
        icon = Icons.repeat_rounded;
        iconColor = Colors.teal.shade600;
        break;
      case 'comment':
        actionText = 'commented: "${notification.content ?? ''}"';
        icon = Icons.chat_bubble;
        break;
      case 'follow':
        actionText = 'started following you';
        icon = Icons.person_add;
        break;
      case 'follow_request':
        actionText = 'wants to follow you';
        icon = Icons.person_add_alt_1_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'follow_accepted':
        actionText = 'accepted your follow request';
        icon = Icons.how_to_reg_rounded;
        iconColor = Colors.green.shade600;
        break;
      case 'mention':
        final total = int.tryParse(notification.content ?? '1') ?? 1;
        actionText = total > 1
            ? 'tagged you and ${total - 1} other${total - 1 == 1 ? '' : 's'} in a post'
            : 'tagged you in a post';
        icon = Icons.alternate_email_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'repost':
        actionText = 'reposted your post';
        icon = Icons.repeat;
        iconColor = Colors.green.shade600;
        break;
      case 'repost_activity':
        actionText = notification.content != null && notification.content!.isNotEmpty
            ? 'shared a post'
            : 'shared a post';
        icon = Icons.repeat_rounded;
        iconColor = Colors.teal.shade600;
        break;
      case 'new_post':
        actionText = notification.content != null && notification.content!.isNotEmpty
            ? 'posted: "${notification.content}"'
            : 'posted something new';
        icon = Icons.article_rounded;
        iconColor = AppConstants.inkColor;
        break;
      // Task 64 — a reel/photo is not "a post": accurate wording everywhere.
      case 'new_reel':
        actionText = notification.content != null && notification.content!.isNotEmpty
            ? 'posted a new reel: "${notification.content}"'
            : 'posted a new reel 🎬';
        icon = Icons.movie_filter_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'new_photo':
        actionText = notification.content != null && notification.content!.isNotEmpty
            ? 'posted a new photo: "${notification.content}"'
            : 'posted a new photo 📸';
        icon = Icons.photo_camera_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'reply':
        actionText = 'replied: "${notification.content ?? ''}"';
        icon = Icons.reply_rounded;
        break;
      case 'comment_like':
        actionText = notification.count > 1
            ? 'and ${notification.count - 1} other${notification.count - 1 == 1 ? '' : 's'} liked your comment'
            : 'liked your comment';
        icon = Icons.favorite;
        iconColor = AppConstants.roseColor;
        break;
      case 'room_request':
        actionText = notification.content ?? 'requested to join your audio room';
        icon = Icons.mic_rounded;
        iconColor = Colors.orange;
        break;
      case 'co_host':
        actionText = notification.content ?? 'made you co-host';
        icon = Icons.workspace_premium_rounded;
        break;
      case 'room_accepted':
        systemMessage = notification.content ?? 'Your room request was accepted';
        icon = Icons.check_circle_rounded;
        iconColor = Colors.green;
        break;
      case 'room_declined':
        systemMessage = notification.content ?? 'Your room request was not approved';
        icon = Icons.cancel_rounded;
        iconColor = Colors.red;
        break;
      case 'live_room':
        systemMessage = '${notification.senderName} is live now 🎙️'
            '${notification.content != null && notification.content!.isNotEmpty ? ': ${notification.content}' : ''}';
        icon = Icons.radio_rounded;
        iconColor = Colors.red;
        break;
      case 'room_invite':
        actionText = 'invited you to join a live room'
            '${notification.content != null && notification.content!.isNotEmpty ? ': ${notification.content}' : ''}';
        icon = Icons.mic_external_on_rounded;
        iconColor = Colors.orange;
        break;
      case 'system':
        systemMessage = notification.content ?? 'You have a new administrative update';
        icon = Icons.security_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'challenge_upcoming':
        systemMessage = notification.content ?? 'A new poetry challenge is coming soon!';
        icon = Icons.hourglass_top_rounded;
        break;
      case 'challenge_start':
        systemMessage = notification.content ?? 'A poetry challenge has started! Submit your work.';
        icon = Icons.flag_rounded;
        iconColor = Colors.green.shade600;
        break;
      case 'challenge_end':
        systemMessage = notification.content ?? 'The challenge has ended. Winners announced soon.';
        icon = Icons.timer_off_rounded;
        iconColor = Colors.orange;
        break;
      case 'challenge_result':
        systemMessage = notification.content ?? 'Challenge results have been announced!';
        icon = Icons.emoji_events_rounded;
        break;
      case 'challenge_update':
        systemMessage = notification.content ?? "There's an update on the challenge.";
        icon = Icons.campaign_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'winner_badge':
        systemMessage = notification.content ?? "You've earned a badge for winning a challenge!";
        icon = Icons.workspace_premium_rounded;
        break;
      case 'streak_milestone':
        final days = notification.content ?? '7';
        systemMessage = '$days-day writing streak! Keep the fire burning 🔥';
        icon = Icons.local_fire_department_rounded;
        iconColor = AppConstants.goldColor;
        break;
      case 'badge_earned':
        final badgeLabel = _badgeLabel(notification.content ?? '');
        systemMessage = 'You earned the "$badgeLabel" badge! 🏅';
        icon = Icons.workspace_premium_rounded;
        iconColor = AppConstants.goldColor;
        break;
      case 'points':
        systemMessage = notification.content ?? 'You earned reward points ⭐';
        icon = Icons.stars_rounded;
        iconColor = AppConstants.goldColor;
        break;
      case 'certificate':
        systemMessage = notification.content ?? 'Your certificate is ready 🏆';
        icon = Icons.workspace_premium_rounded;
        iconColor = AppConstants.goldColor;
        break;
      case 'leaderboard':
        systemMessage = notification.content ?? 'Leaderboard update — check your rank 🏅';
        icon = Icons.leaderboard_rounded;
        iconColor = AppConstants.inkColor;
        break;
      case 'call':
        systemMessage = notification.content ?? 'Incoming voice call 📞';
        icon = Icons.phone_rounded;
        iconColor = AppConstants.goldColor;
        break;
      case 'post_review':
        systemMessage = notification.content ?? 'Your post review is complete';
        icon = Icons.verified_rounded;
        iconColor = Colors.green.shade600;
        break;
      default:
        // Defensive fallback for future notification types — always renders
        // a safe generic system row instead of crashing.
        systemMessage = notification.content ?? 'You have a new notification';
    }

    return FutureBuilder<UserModel?>(
      future: SupabaseService.instance.getUserProfile(notification.senderUid),
      builder: (context, userSnap) {
        final user = userSnap.data;
        // Always use the live resolved name — never the stale stored name.
        final senderName = user?.name ?? notification.senderName;
        final senderImage = user?.profileImageUrl ?? notification.senderImage;
        final isVerified = user?.isVerified ?? false;
        // Task 64 — moderators wear the GREEN tick, admins/verified wear blue.
        final isModerator =
            user?.role == 'moderator' || (user?.badges.contains('moderator') ?? false);
        final selected = _selectedIds.contains(notification.id);

        void navigateToSenderProfile() {
          if (_selectionMode) {
            _toggleSelect(notification);
            return;
          }
          if (!notification.isRead) {
            SupabaseService.instance.markNotificationAsRead(notification.id);
          }
          Navigator.push(context, MaterialPageRoute(builder: (_) => ProfileScreen(uid: notification.senderUid)));
        }

        Future<void> navigateToTarget() async {
          // Task 64 — in selection mode tapping toggles the checkbox instead
          // of navigating.
          if (_selectionMode) {
            _toggleSelect(notification);
            return;
          }
          if (!notification.isRead) {
            SupabaseService.instance.markNotificationAsRead(notification.id);
          }
          if (notification.type == 'follow' ||
              notification.type == 'follow_request' ||
              notification.type == 'follow_accepted') {
            navigateToSenderProfile();
            return;
          }
          // Task 66 — story replies & DM pings open the messages inbox.
          if (notification.type == 'story_reply' || notification.type == 'dm_request') {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const DmListScreen()));
            return;
          }
          // Shabdika 3.0 — video live co-host invitations open the Live hub,
          // which shows the accept/decline banner (capacity is enforced by RPC).
          if (notification.type == 'live_invite') {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const LiveExploreScreen()));
            return;
          }
          if (notification.type == 'live_room' || notification.type == 'room_invite') {
            if (notification.targetId == null) return;
            final roomData = await SupabaseService.instance.getLiveRoom(notification.targetId!);
            if (!context.mounted) return;
            if (roomData == null || roomData['is_live'] != true) {
              showDialog(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Room Has Ended'),
                  content: Text('The live room "${roomData?['title'] ?? 'Live Room'}" is no longer active.'),
                  actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
                ),
              );
              return;
            }
            final uid = AuthService.instance.currentUid;
            if (uid == null || !context.mounted) return;
            final profile = await SupabaseService.instance.getUserProfile(uid);
            if (!context.mounted) return;
            Navigator.pushNamedAndRemoveUntil(context, '/main', (_) => false);
            Navigator.push(context, MaterialPageRoute(
              builder: (_) => LiveRoomScreen(
                roomId: notification.targetId!,
                isHost: roomData['host_uid'] == uid,
                userName: profile?.name ?? 'User',
                userId: uid,
                roomTitle: roomData['title'] as String?,
              ),
            ));
            return;
          }
          if (notification.type == 'call') {
            // PRD §10 — tap an incoming-call notification to answer.
            if (notification.targetId == null) return;
            final uid = AuthService.instance.currentUid;
            if (uid == null || !context.mounted) return;
            final VoiceCallModel? call;
            try {
              call = await VoiceCallService.instance.getCall(notification.targetId!);
            } on VoiceCallException {
              if (!context.mounted) return;
              _callToast(context, 'Call purani ho chuki hai');
              return;
            }
            if (!context.mounted) return;
            if (call == null || !call.isActive) {
              _callToast(context, 'Call purani ho chuki hai');
              return;
            }
            if (call.isRinging && call.calleeUid == uid) {
              // Closure-safe non-null local: type promotion does not carry
              // into the builder closure for a try/catch-assigned variable.
              final activeCall = call;
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => VoiceCallScreen(call: activeCall, myUid: uid, isCaller: false),
                ),
              );
              return;
            }
            if (call.isAccepted) {
              _callToast(context, 'The call is already connected');
              return;
            }
            _callToast(context, 'The call has ended');
            return;
          }
          if (notification.targetId == null) return;
          // Shabdika 3.0 — collaboration invites / outcomes open the post.
          if (notification.type == 'collab_invite' ||
              notification.type == 'collab_accepted' ||
              notification.type == 'collab_declined') {
            final post =
                await SupabaseService.instance.getPost(notification.targetId!);
            if (post == null || !context.mounted) return;
            Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => PostDetailScreen(post: post)));
            return;
          }
          // Task 54 — review outcome: open the post (author sees the banner).
          if (notification.type == 'post_review') {
            final post = await SupabaseService.instance.getPost(notification.targetId!);
            if (post == null || !context.mounted) return;
            Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
            return;
          }
          if (notification.type == 'repost_activity' || notification.type == 'new_post' || notification.type == 'new_photo') {
            final post = await SupabaseService.instance.getPost(notification.targetId!);
            if (post == null || !context.mounted) return;
            Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
            return;
          }
          // Task 64 — new-reel pings open the immersive reels feed directly.
          if (notification.type == 'new_reel') {
            Navigator.push(context, MaterialPageRoute(builder: (_) => ReelsViewerScreen(initialPostId: notification.targetId)));
            return;
          }
          if (notification.type == 'mention') {
            final post = await SupabaseService.instance.getPost(notification.targetId!);
            if (post == null || !context.mounted) return;
            Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
            return;
          }
          final post = await SupabaseService.instance.getPost(notification.targetId!);
          if (post == null || !context.mounted) return;
          if (notification.type == 'like' || notification.type == 'repost') {
            Navigator.push(context, MaterialPageRoute(builder: (_) => PostDetailScreen(post: post)));
          } else if (notification.type == 'comment' || notification.type == 'reply' || notification.type == 'comment_like') {
            showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) => CommentsBottomSheet(postId: post.id, postAuthorUid: post.authorUid));
          }
        }

        // Build the rich text span once — no string manipulation needed.
        final textSpan = systemMessage != null
            ? TextSpan(text: systemMessage)
            : TextSpan(children: [
                TextSpan(text: senderName, style: const TextStyle(fontWeight: FontWeight.bold)),
                if (isVerified || isModerator)
                  WidgetSpan(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 2),
                      child: Icon(
                        Icons.verified,
                        // Task 64 — moderator = green tick, admin/verified = blue.
                        color: isModerator ? Colors.green.shade600 : Colors.blue,
                        size: 14,
                      ),
                    ),
                  ),
                TextSpan(text: '  $actionText'),
              ]);

        final col = AppColors.of(context);
        return GestureDetector(
          onTap: navigateToTarget,
          onLongPress: _selectionMode ? null : () {
            // Task 64 — long-press is the shortcut into selection mode.
            setState(() {
              _selectionMode = true;
              _selectedIds.add(notification.id);
            });
          },
          child: Container(
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: _selectionMode
                  ? (selected
                      ? AppConstants.goldColor.withValues(alpha: 0.10)
                      : Colors.transparent)
                  : (notification.isRead ? Colors.transparent : AppConstants.goldColor.withValues(alpha: 0.05)),
              borderRadius: BorderRadius.circular(12),
              border: _selectionMode && selected
                  ? Border.all(color: AppConstants.goldColor.withValues(alpha: 0.45), width: 1)
                  : null,
            ),
            padding: (_selectionMode || !notification.isRead)
                ? const EdgeInsets.symmetric(horizontal: 8, vertical: 8)
                : const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: [
                if (_selectionMode) ...[
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: Checkbox(
                      value: selected,
                      activeColor: AppConstants.goldColor,
                      onChanged: (_) => _toggleSelect(notification),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                GestureDetector(
                  onTap: navigateToSenderProfile,
                  child: Stack(
                    children: [
                      UserAvatar(name: senderName, imageUrl: senderImage, radius: 24),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                              color: iconColor,
                              shape: BoxShape.circle,
                              border: Border.all(color: col.surface, width: 2)),
                          child: Icon(icon, size: 8, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RichText(
                        text: TextSpan(
                          style: GoogleFonts.dmSans(
                              fontSize: 14, color: col.text, height: 1.4),
                          children: [textSpan],
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        TimeUtil.formatNotification(notification.createdAt),
                        style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                      ),
                    ],
                  ),
                ),
                if (!_selectionMode && notification.type == 'follow')
                  _FollowButton(targetUid: notification.senderUid),
                if (!_selectionMode && notification.type == 'follow_request')
                  _FollowRequestButtons(requesterUid: notification.senderUid),
                // Shabdika 3.0 — collaboration invitation Accept / Decline.
                if (!_selectionMode && notification.type == 'collab_invite' &&
                    notification.targetId != null)
                  _CollabInviteButtons(targetId: notification.targetId!),
              ],
            ),
          ),
        );
      },
    );
  }

  void _callToast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.dmSans()),
        backgroundColor: AppConstants.inkColor,
      ),
    );
  }

  Widget _buildEmptyState() {
    final col = AppColors.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.notifications_none_rounded, size: 64, color: AppConstants.goldColor.withValues(alpha: 0.2)),
          const SizedBox(height: 16),
          Text("No Soulful Updates", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 8),
          Text("Your interactions will appear here.", style: GoogleFonts.dmSans(color: col.muted)),
        ],
      ),
    );
  }
}

// Shabdika 3.0 — Accept / Decline for collaboration invitations. The invite
// id is looked up from the notification's post id (one pending invite per
// post + user), then answered via the respond_collab_invite RPC.
class _CollabInviteButtons extends StatefulWidget {
  final String targetId;
  const _CollabInviteButtons({required this.targetId});

  @override
  State<_CollabInviteButtons> createState() => _CollabInviteButtonsState();
}

class _CollabInviteButtonsState extends State<_CollabInviteButtons> {
  bool _loading = true;
  bool _done = false;
  String? _doneLabel;
  String? _inviteId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final inviteId = await CollabService.instance.pendingInviteId(
        targetType: 'post', targetId: widget.targetId);
    if (mounted) setState(() { _inviteId = inviteId; _loading = false; });
  }

  Future<void> _respond(bool accept) async {
    if (_inviteId == null) return;
    setState(() => _loading = true);
    final ok = await CollabService.instance.respond(_inviteId!, accept: accept);
    if (mounted) {
      setState(() {
        _loading = false;
        _done = true;
        _doneLabel = ok ? (accept ? 'Accepted' : 'Declined') : 'Error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SizedBox(width: 20, height: 20,
          child: CircularProgressIndicator(strokeWidth: 2, color: AppConstants.inkColor));
    }
    if (_done || _inviteId == null) {
      return Text(_doneLabel ?? '',
          style: GoogleFonts.dmSans(
              fontSize: 12, fontWeight: FontWeight.bold,
              color: _doneLabel == 'Accepted'
                  ? Colors.green.shade600
                  : AppConstants.mutedColor));
    }
    return Row(mainAxisSize: MainAxisSize.min, children: [
      ElevatedButton(
        onPressed: () => _respond(true),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppConstants.inkColor,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          elevation: 0,
        ),
        child: Text('Accept', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
      ),
      const SizedBox(width: 8),
      OutlinedButton(
        onPressed: () => _respond(false),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppConstants.mutedColor,
          side: BorderSide(color: Colors.grey.shade400),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text('Decline', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
      ),
    ]);
  }
}

// Accept / Decline buttons for incoming follow requests.
class _FollowRequestButtons extends StatefulWidget {
  final String requesterUid;
  const _FollowRequestButtons({required this.requesterUid});

  @override
  State<_FollowRequestButtons> createState() => _FollowRequestButtonsState();
}

class _FollowRequestButtonsState extends State<_FollowRequestButtons> {
  bool _loading = false;
  bool _done = false;
  String? _doneLabel;

  Future<void> _accept() async {
    setState(() => _loading = true);
    await SupabaseService.instance.acceptFollowRequest(widget.requesterUid);
    if (mounted) setState(() { _loading = false; _done = true; _doneLabel = 'Accepted'; });
  }

  Future<void> _decline() async {
    setState(() => _loading = true);
    await SupabaseService.instance.declineFollowRequest(widget.requesterUid);
    if (mounted) setState(() { _loading = false; _done = true; _doneLabel = 'Declined'; });
  }

  @override
  Widget build(BuildContext context) {
    if (_done) {
      return Text(
        _doneLabel!,
        style: GoogleFonts.dmSans(
          fontSize: 12, fontWeight: FontWeight.bold,
          color: _doneLabel == 'Accepted' ? Colors.green.shade600 : AppConstants.mutedColor,
        ),
      );
    }
    if (_loading) {
      return const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: AppConstants.inkColor));
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ElevatedButton(
          onPressed: _accept,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppConstants.inkColor,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            elevation: 0,
          ),
          child: Text('Accept', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          onPressed: _decline,
          style: OutlinedButton.styleFrom(
            foregroundColor: AppConstants.mutedColor,
            side: BorderSide(color: Colors.grey.shade400),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
          child: Text('Decline', style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}

// Stateful follow button that reads current follow state and toggles it.
class _FollowButton extends StatefulWidget {
  final String targetUid;
  const _FollowButton({required this.targetUid});

  @override
  State<_FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends State<_FollowButton> {
  bool? _isFollowing;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    SupabaseService.instance
        .isFollowingStream(widget.targetUid)
        .first
        .then((v) { if (mounted) setState(() => _isFollowing = v); });
  }

  @override
  Widget build(BuildContext context) {
    if (_isFollowing == null) return const SizedBox(width: 80, height: 32);
    final following = _isFollowing!;
    return OutlinedButton(
      onPressed: _loading ? null : () async {
        setState(() { _loading = true; _isFollowing = !following; });
        try {
          if (!following) {
            await SupabaseService.instance.followUser(widget.targetUid);
          } else {
            await SupabaseService.instance.unfollowUser(widget.targetUid);
          }
        } catch (_) {
          if (mounted) setState(() => _isFollowing = following);
        } finally {
          if (mounted) setState(() => _loading = false);
        }
      },
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        backgroundColor: following ? AppConstants.goldColor : null,
        foregroundColor: following ? Colors.white : AppConstants.inkColor,
        side: BorderSide(color: following ? AppConstants.goldColor : AppConstants.inkColor),
      ),
      child: Text(
        following ? "Following" : "Follow",
        style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold),
      ),
    );
  }
}
