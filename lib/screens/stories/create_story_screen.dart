// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/post_model.dart';
import '../../models/user_model.dart'; // Task 63: tag people in stories
import '../../services/auth_service.dart';
import '../../services/collab_service.dart';
import '../../services/email_service.dart';
import '../../services/stories_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';
import '../create/collab_picker_sheet.dart';
import 'story_backgrounds.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Phase 3: compose a 24-hour text story.
///
///   • story text (max 500 chars, live counter)
///   • 8 themed gradient backgrounds with a live preview
///   • optional link to one of the caller's published posts
///   • optional collaborators (Shabdika 3.0 — up to 6 writers get a
///     collaboration invite + branded email after the story is created)
///   • Share → StoriesService.createStory → success snackbar → pop(true)
///
/// All authorization lives server-side; failures surface as friendly
/// StoriesException messages (service handles the mapping).
/// ─────────────────────────────────────────────────────────────────────────
class CreateStoryScreen extends StatefulWidget {
  const CreateStoryScreen({super.key});

  @override
  State<CreateStoryScreen> createState() => _CreateStoryScreenState();
}

class _CreateStoryScreenState extends State<CreateStoryScreen> {
  final TextEditingController _textController = TextEditingController();
  final FocusNode _textFocus = FocusNode();
  String _backgroundKey = 'midnight';
  PostModel? _linkedPost;
  bool _sharing = false;

  // Task 63 — Instagram-style tagged people (max 10, like post tags).
  final List<UserModel> _mentions = <UserModel>[];

  // Shabdika 3.0 — Collaboration: picked story collaborators (uids; the
  // picker sheet caps at 6, invites go out after the story is created).
  final List<String> _collabUids = <String>[];

  bool get _canShare => _textController.text.trim().isNotEmpty && !_sharing;

  @override
  void initState() {
    super.initState();
    // Live counter + Share-button state.
    _textController.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _textController.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: GoogleFonts.dmSans()),
        backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  // ── Share ───────────────────────────────────────────────────────────────

  Future<void> _share() async {
    if (_sharing) return;
    final content = _textController.text.trim();
    if (content.isEmpty) {
      _snack('Write something first — a story cannot be empty.', error: true);
      return;
    }
    setState(() => _sharing = true);
    try {
      final storyId = await StoriesService.instance.createStory(
        content: content,
        backgroundKey: _backgroundKey,
        linkPostId: _linkedPost?.id,
        // Task 63 — tag people: each tagged user gets a notification.
        mentions: _mentions
            .map((u) => {
                  'uid': u.uid,
                  'name': u.name,
                  'username': u.username,
                })
            .toList(),
      );
      // Shabdika 3.0 — Collaboration: invite the writers the creator picked
      // (in-app notification server-side + branded invitation email
      // client-side). Fire-and-forget: publishing must not fail or stall
      // because an invite did.
      if (storyId.isNotEmpty && _collabUids.isNotEmpty) {
        unawaited(_inviteCollaborators(storyId));
      }
      if (!mounted) return;
      _snack('Story shared! It will disappear after 24 hours.');
      Navigator.of(context).pop(true);
    } on StoriesException catch (e) {
      if (!mounted) return;
      setState(() => _sharing = false);
      _snack(e.message, error: true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _sharing = false);
      _snack('Something went wrong. Please try again.', error: true);
    }
  }

  /// Shabdika 3.0 — Collaboration: send one invite per picked collaborator.
  /// The RPC validates the caller (author only), writes the in-app
  /// notification and returns the invitee's email; the branded email goes
  /// out client-side, the same pattern as the post composer. Runs after the
  /// screen has popped — no setState/context use here.
  Future<void> _inviteCollaborators(String storyId) async {
    final me = AuthService.instance.currentProfile;
    for (final inviteeUid in _collabUids) {
      if (inviteeUid == StoriesService.instance.currentUid) continue; // skip self
      final res = await CollabService.instance.inviteCollaborator(
          targetType: 'story', targetId: storyId, inviteeUid: inviteeUid);
      if (res == null) continue; // silent — invite failures never surface
      final email = res.inviteeEmail;
      if (email != null && email.isNotEmpty) {
        try {
          await EmailService.instance.sendCollabInviteEmail(
            recipientEmail: email,
            inviteeName: res.inviteeName ?? 'there',
            inviterName: me?.name ?? res.inviterName ?? 'A Shabdika writer',
            postTitle: res.targetTitle ?? 'their story',
          );
        } catch (e) {
          debugPrint('CreateStoryScreen._inviteCollaborators email: $e');
        }
      }
    }
  }

  // ── Link a post ─────────────────────────────────────────────────────────

  Future<void> _pickLinkedPost() async {
    _textFocus.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PostLinkSheet(
        currentLinkedId: _linkedPost?.id,
        onPicked: (post) => setState(() => _linkedPost = post),
        onCleared: () => setState(() => _linkedPost = null),
      ),
    );
  }

  // ── Tag people (Task 63 — Instagram-style mentions) ──────────────────

  Future<void> _pickMentions() async {
    _textFocus.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MentionPickerSheet(
        initial: List<UserModel>.from(_mentions),
        onDone: (picked) => setState(() {
          _mentions
            ..clear()
            ..addAll(picked);
        }),
      ),
    );
  }

  Widget _buildMentionRow(AppColors col) {
    final tagged = _mentions.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'TAG PEOPLE (OPTIONAL)',
          style: GoogleFonts.dmSans(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
            color: col.subtext,
          ),
        ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: _pickMentions,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: col.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: (tagged
                            ? AppConstants.goldColor
                            : AppConstants.inkColor)
                        .withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.alternate_email_rounded,
                    size: 19,
                    color: tagged
                        ? AppConstants.goldColor
                        : AppConstants.inkColor.withValues(alpha: 0.75),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    tagged
                        ? _mentions.map((u) => u.formattedUsername).join(', ')
                        : 'Tag writers — they get notified about your story',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                      fontSize: 13.5,
                      fontWeight: tagged ? FontWeight.w600 : FontWeight.w500,
                      color: tagged ? col.text : col.subtext,
                    ),
                  ),
                ),
                Text(
                  tagged ? '${_mentions.length}/10' : 'Add',
                  style: GoogleFonts.dmSans(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: tagged
                        ? AppConstants.goldColor
                        : col.subtext,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ── Add collaborators (Shabdika 3.0 — co-created stories) ─────────────

  Future<void> _pickCollaborators() async {
    _textFocus.unfocus();
    final picked = await CollabPickerSheet.show(context);
    if (!mounted) return;
    setState(() => _collabUids
      ..clear()
      // Defensive cap — the picker sheet enforces 6 as well.
      ..addAll(picked.take(6)));
  }

  Widget _buildCollabRow(AppColors col) {
    final picked = _collabUids.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'ADD COLLABORATORS (OPTIONAL)',
          style: GoogleFonts.dmSans(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
            color: col.subtext,
          ),
        ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: _pickCollaborators,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: col.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: (picked
                            ? AppConstants.goldColor
                            : AppConstants.inkColor)
                        .withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.group_add_rounded,
                    size: 19,
                    color: picked
                        ? AppConstants.goldColor
                        : AppConstants.inkColor.withValues(alpha: 0.75),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    picked
                        ? '${_collabUids.length} writer${_collabUids.length == 1 ? '' : 's'} will be invited to co-create'
                        : 'Invite up to 6 writers to co-create this story',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                      fontSize: 13.5,
                      fontWeight: picked ? FontWeight.w600 : FontWeight.w500,
                      color: picked ? col.text : col.subtext,
                    ),
                  ),
                ),
                Text(
                  picked ? '${_collabUids.length}/6' : 'Add',
                  style: GoogleFonts.dmSans(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: picked ? AppConstants.goldColor : col.subtext,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String get _linkedPreviewLabel {
    final post = _linkedPost;
    if (post == null) return '';
    final title = post.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    final content = post.content?.trim();
    if (content != null && content.isNotEmpty) {
      return content.length > 48 ? '${content.substring(0, 48)}…' : content;
    }
    return post.type == 'audio' ? 'Audio post' : 'Untitled post';
  }

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final charCount = _textController.text.length;

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        title: Text('New Story'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildPreview(),
            const SizedBox(height: 20),
            _buildTextField(col, charCount),
            const SizedBox(height: 20),
            _buildBackgroundPicker(col),
            const SizedBox(height: 20),
            _buildLinkRow(col),
            const SizedBox(height: 20),
            _buildMentionRow(col),
            const SizedBox(height: 20),
            _buildCollabRow(col),
            const SizedBox(height: 28),
            _buildShareButton(),
          ],
        ),
      ),
    );
  }

  // Preview — renders the story exactly as the viewer will (same gradient
  // mapping, same display font, link chip at the bottom).
  Widget _buildPreview() {
    final hasText = _textController.text.trim().isNotEmpty;
    return AspectRatio(
      aspectRatio: 0.82,
      child: Container(
        decoration: BoxDecoration(
          gradient: StoryBackgrounds.gradient(_backgroundKey),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Stack(
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Text(
                  hasText
                      ? _textController.text.trim()
                      : 'Your words will appear here…',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
                    height: 1.7,
                    fontStyle:
                        hasText ? FontStyle.normal : FontStyle.italic,
                    color: hasText ? Colors.white : Colors.white54,
                  ),
                ),
              ),
            ),
            if (_linkedPost != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 14,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    constraints: const BoxConstraints(maxWidth: 280),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.link_rounded,
                            size: 14, color: Colors.white),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _linkedPreviewLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // Branding watermark — mirrors the poetry cards on the feed.
            Positioned(
              bottom: 12,
              left: 14,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.auto_awesome,
                      size: 10, color: Colors.white.withValues(alpha: 0.35)),
                  const SizedBox(width: 4),
                  Text(
                    'शब्दिका',
                    style: GoogleFonts.dmSans(
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 2,
                      color: Colors.white.withValues(alpha: 0.35),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField(AppColors col, int charCount) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _textController,
          focusNode: _textFocus,
          maxLength: StoriesService.maxContentLength,
          minLines: 3,
          maxLines: 6,
          textInputAction: TextInputAction.newline,
          style: GoogleFonts.dmSans(fontSize: 15, color: col.text, height: 1.5),
          decoration: InputDecoration(
            counterText: '',
            hintText: 'Write what you feel…',
            hintStyle:
                GoogleFonts.dmSans(fontSize: 14, color: col.subtext),
            filled: true,
            fillColor: col.inputFill,
            contentPadding: const EdgeInsets.all(16),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: col.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide:
                  const BorderSide(color: AppConstants.inkColor, width: 1.5),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: Text(
            '$charCount / ${StoriesService.maxContentLength}',
            style: GoogleFonts.dmSans(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: charCount >= StoriesService.maxContentLength
                  ? Colors.redAccent
                  : col.subtext,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBackgroundPicker(AppColors col) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'BACKGROUND',
          style: GoogleFonts.dmSans(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
            color: col.subtext,
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 78,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.zero,
            itemCount: StoriesService.backgroundKeys.length,
            itemBuilder: (context, index) {
              final key = StoriesService.backgroundKeys[index];
              final selected = key == _backgroundKey;
              return Padding(
                padding: EdgeInsets.only(
                    right: index == StoriesService.backgroundKeys.length - 1
                        ? 0
                        : 12),
                child: GestureDetector(
                  onTap: () => setState(() => _backgroundKey = key),
                  child: Column(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          gradient: StoryBackgrounds.gradient(key),
                          shape: BoxShape.circle,
                          border: selected
                              ? Border.all(
                                  color: AppConstants.goldColor, width: 2.5)
                              : Border.all(
                                  color: col.border.withValues(alpha: 0.6),
                                  width: 1),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.15),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        StoryBackgrounds.label(key),
                        style: GoogleFonts.dmSans(
                          fontSize: 10,
                          fontWeight: selected
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color:
                              selected ? col.text : col.subtext,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildLinkRow(AppColors col) {
    final linked = _linkedPost != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'LINK A POST (OPTIONAL)',
          style: GoogleFonts.dmSans(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
            color: col.subtext,
          ),
        ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: _pickLinkedPost,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: col.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: col.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: (linked
                            ? AppConstants.goldColor
                            : AppConstants.inkColor)
                        .withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.link_rounded,
                    size: 19,
                    color: linked
                        ? AppConstants.goldColor
                        : AppConstants.inkColor,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: linked
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Linked post',
                              style: GoogleFonts.dmSans(
                                  fontSize: 10.5, color: col.subtext),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              _linkedPreviewLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: col.text,
                              ),
                            ),
                          ],
                        )
                      : Text(
                          'Link one of your published posts',
                          style: GoogleFonts.dmSans(
                              fontSize: 13.5, color: col.text),
                        ),
                ),
                if (linked)
                  GestureDetector(
                    onTap: () => setState(() => _linkedPost = null),
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(Icons.close_rounded,
                          size: 18, color: col.muted),
                    ),
                  ),
                Icon(Icons.chevron_right_rounded,
                    size: 18, color: col.muted),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildShareButton() {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: _canShare ? _share : null,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppConstants.inkColor,
          foregroundColor: Colors.white,
          disabledBackgroundColor:
              AppConstants.inkColor.withValues(alpha: 0.35),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        child: _sharing
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2.4, color: Colors.white),
              )
            : Text(
                'Share Story',
                style: GoogleFonts.dmSans(
                    fontSize: 15, fontWeight: FontWeight.bold),
              ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Post-link bottom sheet — the caller's recent published posts.
// ═══════════════════════════════════════════════════════════════════════════

class _PostLinkSheet extends StatefulWidget {
  final String? currentLinkedId;
  final ValueChanged<PostModel> onPicked;
  final VoidCallback onCleared;

  const _PostLinkSheet({
    required this.currentLinkedId,
    required this.onPicked,
    required this.onCleared,
  });

  @override
  State<_PostLinkSheet> createState() => _PostLinkSheetState();
}

class _PostLinkSheetState extends State<_PostLinkSheet> {
  List<PostModel>? _posts;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final uid = SupabaseService.instance.currentUid;
    if (uid == null) {
      if (mounted) setState(() => _error = 'Please sign in to continue.');
      return;
    }
    try {
      // Same contract as the create_story RPC: published, not deleted.
      final posts = await SupabaseService.instance.fetchUserPostsPage(
        uid,
        status: 'published',
        limit: 30,
      );
      if (mounted) setState(() => _posts = posts);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not load your posts. Please try again.');
      }
    }
  }

  String _postTitle(PostModel post) {
    final title = post.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    final content = post.content?.trim();
    if (content != null && content.isNotEmpty) {
      return content.length > 52 ? '${content.substring(0, 52)}…' : content;
    }
    return post.type == 'audio' ? 'Audio post' : 'Untitled post';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.75,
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
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Link a post',
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: col.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Pick one of your published posts — readers can jump to it from your story.',
                  style: GoogleFonts.dmSans(
                      fontSize: 12.5, color: col.subtext, height: 1.4),
                ),
              ],
            ),
          ),
          if (widget.currentLinkedId != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    widget.onCleared();
                    Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.link_off_rounded,
                      size: 16, color: Colors.redAccent),
                  label: Text(
                    'Remove current link',
                    style: GoogleFonts.dmSans(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 6),
          Flexible(
            child: _buildBody(col),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(AppColors col) {
    if (_posts == null && _error == null) {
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
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 40, color: col.muted),
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 13.5, color: col.subtext),
            ),
          ],
        ),
      );
    }
    if (_posts!.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_stories_outlined, size: 40, color: col.muted),
            const SizedBox(height: 12),
            Text(
              'No published posts yet',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 16, fontWeight: FontWeight.bold, color: col.text),
            ),
            const SizedBox(height: 4),
            Text(
              'Publish a post first, then link it to your story.',
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.subtext),
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      itemCount: _posts!.length,
      itemBuilder: (context, index) {
        final post = _posts![index];
        final selected = post.id == widget.currentLinkedId;
        return InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            widget.onPicked(post);
            Navigator.of(context).pop();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: col.border.withValues(alpha: 0.5)),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppConstants.inkColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    post.type == 'audio'
                        ? Icons.music_note_rounded
                        : Icons.auto_stories_rounded,
                    size: 20,
                    color: AppConstants.inkColor,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _postTitle(post),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: col.text,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        post.type == 'audio' ? 'Audio' : 'Text',
                        style: GoogleFonts.dmSans(
                            fontSize: 11, color: col.subtext),
                      ),
                    ],
                  ),
                ),
                if (selected)
                  const Icon(Icons.check_circle_rounded,
                      size: 20, color: AppConstants.goldColor),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Task 63 — "Tag people" picker (Instagram-style story mentions).
// Search writers by @username, select up to 10, Done applies the selection.
// ═══════════════════════════════════════════════════════════════════════════

class _MentionPickerSheet extends StatefulWidget {
  final List<UserModel> initial;
  final void Function(List<UserModel> picked) onDone;

  const _MentionPickerSheet({
    required this.initial,
    required this.onDone,
  });

  @override
  State<_MentionPickerSheet> createState() => _MentionPickerSheetState();
}

class _MentionPickerSheetState extends State<_MentionPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  late final List<UserModel> _picked = List<UserModel>.from(widget.initial);
  List<UserModel> _results = const <UserModel>[];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _runSearch('');
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _runSearch(String query) async {
    setState(() => _loading = true);
    try {
      final users =
          await SupabaseService.instance.searchUsersForMention(query);
      if (!mounted) return;
      setState(() {
        _results = users;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _results = const <UserModel>[];
        _loading = false;
      });
    }
  }

  void _toggle(UserModel u) {
    setState(() {
      final i = _picked.indexWhere((p) => p.uid == u.uid);
      if (i >= 0) {
        _picked.removeAt(i);
      } else {
        if (_picked.length >= 10) return; // same cap as the server
        _picked.add(u);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      height: MediaQuery.of(context).size.height * 0.72,
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 14),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: col.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Tag people',
            style: GoogleFonts.playfairDisplay(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: col.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'They will be notified that you mentioned them.',
            style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: TextField(
              controller: _searchCtrl,
              onChanged: _runSearch,
              style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
              decoration: InputDecoration(
                hintText: 'Search by @username…',
                hintStyle: GoogleFonts.dmSans(
                    fontSize: 13, color: col.subtext.withValues(alpha: 0.6)),
                prefixIcon:
                    Icon(Icons.search_rounded, size: 20, color: col.subtext),
                isDense: true,
                filled: true,
                fillColor: col.card,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: col.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: col.border),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _loading
                ? const Center(
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                  )
                : _results.isEmpty
                    ? Center(
                        child: Text(
                          'No writers found',
                          style: GoogleFonts.dmSans(
                              fontSize: 13, color: col.subtext),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        itemCount: _results.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 2),
                        itemBuilder: (context, i) {
                          final u = _results[i];
                          final selected =
                              _picked.any((p) => p.uid == u.uid);
                          return ListTile(
                            leading: UserAvatar(
                              name: u.name,
                              imageUrl: u.profileImageUrl,
                              radius: 19,
                            ),
                            title: Text(
                              u.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: col.text,
                              ),
                            ),
                            subtitle: Text(
                              u.formattedUsername,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 11.5, color: col.subtext),
                            ),
                            trailing: Icon(
                              selected
                                  ? Icons.check_circle_rounded
                                  : Icons.add_circle_outline_rounded,
                              color: selected
                                  ? AppConstants.goldColor
                                  : col.muted,
                            ),
                            onTap: () => _toggle(u),
                          );
                        },
                      ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () {
                    widget.onDone(List<UserModel>.from(_picked));
                    Navigator.pop(context);
                  },
                  child: Text(
                    _picked.isEmpty
                        ? 'DONE'
                        : 'DONE — ${_picked.length} TAGGED',
                    style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
