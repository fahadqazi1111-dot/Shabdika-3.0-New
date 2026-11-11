import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../models/user_model.dart';
import '../../services/supabase_service.dart';
import '../../services/chat_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';
import '../../utils/image_util.dart' show UserAvatar;
import '../../widgets/badge_icon.dart';
import '../profile_screen.dart'; // ProfileScreen (exported from home_screen)

/// Task 61 — WhatsApp-style "Contact info" page.
///
/// Opened by tapping the peer's avatar or name in the DM AppBar. The chat
/// header shows a SHORT presence line ("Active 3:45 PM") because the full
/// sentence used to overflow; THIS page is where the complete, untruncated
/// line lives ("Active today at 3:45 PM"), WhatsApp-style, together with
/// bio and quick actions.
class ContactInfoScreen extends StatefulWidget {
  final DmConversation conversation;
  // Optional pre-warm: chat screen may already have fetched the peer profile
  // for the calls toggle — passing it avoids a second round-trip.
  final UserModel? preloadedProfile;

  const ContactInfoScreen({
    super.key,
    required this.conversation,
    this.preloadedProfile,
  });

  @override
  State<ContactInfoScreen> createState() => _ContactInfoScreenState();
}

class _ContactInfoScreenState extends State<ContactInfoScreen> {
  late Future<UserModel?> _profileFuture;
  // Fresh presence fetched on open — the conversation snapshot can be
  // minutes old by the time the user reaches this page.
  DateTime? _freshLastSeen;

  @override
  void initState() {
    super.initState();
    _profileFuture = SupabaseService.instance.getUserProfile(widget.conversation.otherUid);
    _refreshPresence();
  }

  Future<void> _refreshPresence() async {
    final seen = await SupabaseService.instance
        .fetchLastSeen(widget.conversation.otherUid);
    if (mounted && seen != null) setState(() => _freshLastSeen = seen);
  }

  DateTime? get _effectiveLastSeen =>
      _freshLastSeen ?? widget.conversation.otherLastSeen;

  void _openFullProfile() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProfileScreen(uid: widget.conversation.otherUid),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final conv = widget.conversation;
    final seen = _effectiveLastSeen;
    final activeNow = seen != null &&
        DateTime.now().toUtc().difference(seen.toUtc()).inMinutes < 2;
    // FULL presence sentence — never truncated on this page.
    final presence = TimeUtil.formatLastSeen(seen);

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: col.text),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Contact info',
            style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16.5, color: col.text)),
        centerTitle: true,
      ),
      body: FutureBuilder<UserModel?>(
        // Prewarmed profile renders instantly; the future only fills gaps.
        initialData: widget.preloadedProfile,
        future: _profileFuture,
        builder: (context, snap) {
          final user = snap.data;
          final name = user?.name ?? conv.otherName ?? 'Writer';
          final username = user?.username ?? conv.otherUsername;
          final photo = user?.profileImageUrl ?? conv.otherPhoto;
          final bio = user?.bio;

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // ── Big avatar with WhatsApp-style story-free ring ──
                GestureDetector(
                  onTap: _openFullProfile,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: AppConstants.goldColor, width: 2),
                    ),
                    child: UserAvatar(
                      imageUrl: photo,
                      name: name,
                      radius: 62,
                      onTap: _openFullProfile,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // ── Name + verified badge ──
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: GoogleFonts.dmSans(
                            fontSize: 21, fontWeight: FontWeight.w800, color: col.text),
                      ),
                    ),
                    // Task 71 fix — moderators wear the GREEN tick everywhere
                    // (matches their profile); blue stays for verified writers.
                    if (user?.isModerator ?? false) ...[
                      const SizedBox(width: 6),
                      const BadgeIcon(badgeId: 'moderator', size: 20),
                    ] else if (user?.isVerified ?? false) ...[
                      const SizedBox(width: 6),
                      // Task 67 — verified tick is blue (was gold).
                      const Icon(Icons.verified_rounded,
                          size: 20, color: Color(0xFF1D9BF0)),
                    ],
                  ],
                ),
                if (username != null && username.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text('@$username',
                      style: GoogleFonts.dmSans(fontSize: 13.5, color: col.muted)),
                ],
                const SizedBox(height: 10),
                // ── FULL presence line (WhatsApp-style) ──
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: activeNow
                        ? Colors.green.withValues(alpha: 0.08)
                        : col.card,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: activeNow
                          ? Colors.green.withValues(alpha: 0.35)
                          : col.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        activeNow
                            ? Icons.circle_rounded
                            : Icons.schedule_rounded,
                        size: 10,
                        color: activeNow ? Colors.green : col.muted,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          presence,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: activeNow ? FontWeight.w700 : FontWeight.w500,
                            color: activeNow ? Colors.green : col.subtext,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // ── About / bio card ──
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: col.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('About',
                          style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: AppConstants.goldColor,
                              letterSpacing: 0.4)),
                      const SizedBox(height: 8),
                      Text(
                        (bio != null && bio.trim().isNotEmpty)
                            ? bio
                            : 'No bio yet.',
                        style: GoogleFonts.dmSans(
                            fontSize: 14, height: 1.45, color: col.text),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // ── Quick actions ──
                Container(
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: col.border),
                  ),
                  child: Column(
                    children: [
                      ListTile(
                        onTap: () => Navigator.pop(context), // back to the chat
                        leading: const Icon(Icons.chat_bubble_rounded,
                            color: AppConstants.goldColor),
                        title: Text('Message',
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.w700, fontSize: 14.5, color: col.text)),
                        subtitle: Text('Continue this conversation',
                            style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                      ),
                      Divider(height: 1, color: col.border, indent: 16, endIndent: 16),
                      ListTile(
                        onTap: _openFullProfile,
                        leading: const Icon(Icons.person_rounded,
                            color: AppConstants.goldColor),
                        title: Text('View full profile',
                            style: GoogleFonts.dmSans(
                                fontWeight: FontWeight.w700, fontSize: 14.5, color: col.text)),
                        subtitle: Text('Posts, reels and pinned work',
                            style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                        trailing: Icon(Icons.chevron_right_rounded, color: col.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
