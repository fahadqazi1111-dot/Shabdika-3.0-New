// ignore_for_file: deprecated_member_use, unused_import, prefer_final_fields

import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../services/auth_service.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../utils/time_util.dart';
import '../utils/image_util.dart';
import '../services/supabase_service.dart';
import '../models/comment_model.dart';
import '../models/user_model.dart';
import '../screens/home_screen.dart';
import '../widgets/skeleton_loading.dart';
import '../utils/format_util.dart';
import '../utils/sound_util.dart';
import '../widgets/badge_icon.dart';

class CommentsBottomSheet extends StatefulWidget {
  final String postId;
  final int commentsCount;
  const CommentsBottomSheet({super.key, required this.postId, this.commentsCount = -1});

  @override
  State<CommentsBottomSheet> createState() => _CommentsBottomSheetState();
}

class _CommentsBottomSheetState extends State<CommentsBottomSheet> {
  final TextEditingController _commentController = TextEditingController();
  bool _isSending = false;

  // Optimistic local comments — displayed instantly after posting, before the
  // stream's next poll includes them (avoids the 3-10 s blank window).
  final List<CommentModel> _localNewComments = [];

  String? _replyingToId;
  String? _replyingToName;
  String? _editingCommentId;
  String? _toastMessage;
  String? _sendingText;
  FocusNode _focusNode = FocusNode();
  Map<String, int> _expandedRepliesCount = {};
  final ScrollController _scrollController = ScrollController();
  UserModel? _cachedCurrentUser;
  final Map<String, UserModel> _userCache = {};

  @override
  void initState() {
    super.initState();
    final uid = AuthService.instance.currentUid;
    if (uid != null) {
      SupabaseService.instance.getUserStream(uid).listen((user) {
        if (mounted) setState(() => _cachedCurrentUser = user);
      });
    }
  }

  @override
  void dispose() {
    _commentController.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _showToast(String message) {
    if (!mounted) return;
    setState(() => _toastMessage = message);
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && _toastMessage == message) setState(() => _toastMessage = null);
    });
  }

  // ── Comment Moderation ────────────────────────────────────────────────────
  static final _phoneRegex = RegExp(
    r'(\+?(\d[\s\-.]?){7,15}\d)',
  );

  static const _blockedWords = <String>[
    // English
    'fuck', 'shit', 'bitch', 'asshole', 'bastard', 'cunt', 'whore', 'slut',
    'nigger', 'faggot', 'retard', 'dick', 'pussy', 'cock', 'motherfucker',
    'porn', 'rape', 'pedophile', 'incest',
    // Hinglish
    'chutiya', 'madarchod', 'bhenchod', 'gaandu', 'randi', 'harami', 'kamina', 
    'kutta', 'suar', 'bhosadike', 'laude', 'lund', 'bhosdi', 'jhantu', 
    'chhinara', 'hijda', 'chakka', 'raand'
  ];

  String? _checkViolationFlags(String text) {
    if (_phoneRegex.hasMatch(text)) {
      return 'Phone numbers and physical contact details are strictly prohibited.';
    }
    return null;
  }

  /// Automatically obfuscates profanities across English & Hinglish
  String _autoHideProfanity(String text) {
    String sanitized = text;
    for (final word in _blockedWords) {
      // Use regex to catch whole word matches and simple pluralizations, ignoring case
      final regex = RegExp('\\b${word}s?\\b', caseSensitive: false);
      if (regex.hasMatch(sanitized)) {
        // If the comment has severe profanity, we hide the text automatically natively.
        // Instead of replacing just the word (which users might try to bypass), 
        // we replace the entire comment with a community guideline placeholder.
        return '[This comment has been automatically hidden due to community guidelines violations.]';
      }
    }
    return sanitized;
  }

  void _submitComment() async {
    final rawText = _commentController.text.trim();
    if (rawText.isEmpty || AuthService.instance.currentUid == null) return;

    // 1. Strict Error Throws (Phones/Numbers)
    final violation = _checkViolationFlags(rawText);
    if (violation != null) {
      _showToast(violation);
      return;
    }

    // 2. Auto-Hide System (Profanity)
    final text = _autoHideProfanity(rawText);

    final isEditing = _editingCommentId != null;
    final editId = _editingCommentId;
    final parentIdBackup = _replyingToId;

    setState(() {
      _isSending = true;
      _sendingText = text;
      _replyingToId = null;
      _replyingToName = null;
      _editingCommentId = null;
    });
    
    _commentController.clear();
    _focusNode.unfocus();

    // Automatically jump to top so user sees their optimistic posting UI natively
    if (_scrollController.hasClients) {
      _scrollController.animateTo(0.0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }

    if (isEditing && editId != null) {
      await SupabaseService.instance.updateComment(widget.postId, editId, text).catchError((_) {});
      if (mounted) {
        setState(() { _isSending = false; _sendingText = null; });
        _showToast("Your comment was updated.");
      }
    } else {
      final uid = AuthService.instance.currentUid;
      if (uid == null) return;
      final comment = CommentModel(
        id: '',
        authorUid: uid,
        authorName: _cachedCurrentUser?.name ?? AuthService.instance.currentProfile?.name ?? "Someone",
        authorImage: _cachedCurrentUser?.profileImageUrl ?? AuthService.instance.currentProfile?.profileImageUrl,
        content: text,
        createdAt: DateTime.now(),
        parentId: parentIdBackup,
      );

      await SupabaseService.instance.addComment(widget.postId, comment).catchError((_) {});

      if (mounted) {
        setState(() {
          _isSending = false;
          _sendingText = null;
          // Add optimistic comment so it appears instantly — stream will confirm it.
          _localNewComments.add(comment);
        });
        SoundUtil.playCommentSound();
        _showToast("Your comment was posted.");
      }
    }
  }
  
  void _setReply(String topicId, String authorName) {
    setState(() {
      _replyingToId = topicId;
      _replyingToName = authorName;
      _editingCommentId = null;
    });
    FocusScope.of(context).requestFocus(_focusNode);
  }

  void _likeComment(String commentId) {
    SoundUtil.playLikeSound();
    SupabaseService.instance.toggleCommentLike(widget.postId, commentId);
  }

  Future<String?> _showAdminReasonDialog(BuildContext ctx, {required String title, required String hint}) {
    final controller = TextEditingController();
    return showDialog<String?>(
      context: ctx,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDlgState) => AlertDialog(
          title: Text(title, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Enter the reason for this action. The user will be notified.',
                  style: GoogleFonts.dmSans(fontSize: 13, color: Colors.grey.shade700)),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                maxLines: 3,
                autofocus: true,
                onChanged: (_) => setDlgState(() {}),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: GoogleFonts.dmSans(color: Colors.grey.shade400, fontSize: 13),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, null),
              child: Text('CANCEL', style: GoogleFonts.dmSans(color: Colors.grey)),
            ),
            TextButton(
              onPressed: controller.text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(dialogCtx, controller.text.trim()),
              child: Text('CONFIRM', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.red)),
            ),
          ],
        ),
      ),
    );
  }

  void _showCommentOptions(CommentModel comment) {
    final currentUid = AuthService.instance.currentUid;
    final isAdmin = AuthService.instance.currentProfile?.role == 'admin';
    final isSelf = comment.authorUid == currentUid;

    final col = AppColors.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => Container(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Own-comment actions
            if (isSelf) ...[
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text("Edit Comment", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _commentController.text = comment.content;
                  setState(() {
                    _editingCommentId = comment.id;
                    _replyingToId = null;
                    _replyingToName = null;
                  });
                  FocusScope.of(context).requestFocus(_focusNode);
                },
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline, color: AppConstants.roseColor),
                title: Text("Delete", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.roseColor)),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text("Delete Comment?"),
                      content: const Text("Are you sure you want to delete this comment?"),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("CANCEL")),
                        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text("DELETE", style: TextStyle(color: Colors.red))),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    await SupabaseService.instance.deleteComment(widget.postId, comment.id);
                    if (mounted) _showToast("Your comment was deleted.");
                  }
                },
              ),
            ],

            // Admin-only actions (shown for other users' comments)
            if (isAdmin && !isSelf) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  children: [
                    const Icon(Icons.admin_panel_settings_rounded, size: 14, color: Colors.orange),
                    const SizedBox(width: 6),
                    Text("Admin Actions", style: GoogleFonts.dmSans(fontSize: 11, color: Colors.orange, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.delete_sweep_rounded, color: Colors.red),
                title: Text("Delete Comment", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.red)),
                subtitle: Text("Remove comment and notify the user with a reason", style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  final reason = await _showAdminReasonDialog(
                    context,
                    title: 'Delete Comment',
                    hint: 'e.g. Spam, off-topic, inappropriate language…',
                  );
                  if (reason == null || !mounted) return;
                  await SupabaseService.instance.deleteComment(widget.postId, comment.id);
                  await SupabaseService.instance.adminWarnUser(
                    targetUid: comment.authorUid,
                    reason: 'Your comment was removed by a moderator. Reason: $reason',
                  );
                  if (mounted) _showToast("Comment removed. User notified.");
                },
              ),
              ListTile(
                leading: const Icon(Icons.warning_amber_rounded, color: Colors.orange),
                title: Text("Delete & Warn User", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.orange)),
                subtitle: Text("Remove comment and issue a formal community-guidelines warning", style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  final reason = await _showAdminReasonDialog(
                    context,
                    title: 'Delete & Warn User',
                    hint: 'e.g. Hate speech, harassment, explicit content…',
                  );
                  if (reason == null || !mounted) return;
                  await SupabaseService.instance.deleteComment(widget.postId, comment.id);
                  await SupabaseService.instance.adminWarnUser(
                    targetUid: comment.authorUid,
                    reason: 'Warning: Your comment was removed for violating community guidelines. Reason: $reason. Repeated violations may result in account suspension.',
                  );
                  if (mounted) _showToast("Comment deleted and formal warning sent.");
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      height: MediaQuery.of(context).size.height * 0.75,
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(width: 40, height: 4, decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text("Comments", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
          ),
          const Divider(height: 1),
          Expanded(
            child: StreamBuilder<List<CommentModel>>(
              stream: SupabaseService.instance.getCommentsStream(widget.postId),
              initialData: SupabaseService.instance.getCachedComments(widget.postId),
              builder: (context, snapshot) {
                final bool pollDone = snapshot.connectionState == ConnectionState.active;
                final streamComments = snapshot.data ?? [];

                // Merge local optimistic comments that aren't yet in the stream.
                final localUnconfirmed = _localNewComments.where((lc) =>
                    !streamComments.any((sc) =>
                        sc.authorUid == lc.authorUid && sc.content == lc.content)).toList();
                final comments = [...streamComments, ...localUnconfirmed];

                // Once the stream includes a local comment, remove it from the local list.
                if (_localNewComments.isNotEmpty && localUnconfirmed.length < _localNewComments.length) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      setState(() {
                        _localNewComments.removeWhere((lc) =>
                            streamComments.any((sc) => sc.authorUid == lc.authorUid && sc.content == lc.content));
                      });
                    }
                  });
                }

                // Show skeleton while waiting for the first real poll result.
                // Skip skeleton only if the post is known to have zero comments.
                if (!pollDone && comments.isEmpty) {
                  if (widget.commentsCount == 0) return _buildEmptyState();
                  return ListView.builder(
                    padding: const EdgeInsets.all(20),
                    itemCount: 4,
                    itemBuilder: (_, __) => const SkeletonCommentItem(),
                  );
                }

                // Show "Posting..." dummy only while the DB call is in flight.
                final bool shouldShowDummy = _isSending && _sendingText != null;

                if (comments.isEmpty && !shouldShowDummy) {
                  return _buildEmptyState();
                }

                // Sort threaded comments to naturally flow under their parent triggers
                final roots = comments.where((c) => c.parentId == null).toList();
                final replies = comments.where((c) => c.parentId != null).toList();
                
                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(20),
                  itemCount: roots.length + (shouldShowDummy ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (shouldShowDummy && index == 0) {
                      return _buildPostingDummy();
                    }
                    
                    final root = roots[shouldShowDummy ? index - 1 : index];
                    var rootReplies = replies.where((r) => r.parentId == root.id).toList();
                    rootReplies.sort((a, b) => a.createdAt.compareTo(b.createdAt));
                    
                    final visibleCount = _expandedRepliesCount[root.id] ?? 0;

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildCommentItem(root),
                        if (rootReplies.isNotEmpty) ...[
                          if (visibleCount == 0)
                            Padding(
                              padding: const EdgeInsets.only(left: 48.0, bottom: 24.0),
                              child: GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _expandedRepliesCount[root.id] = (rootReplies.length <= 5) ? rootReplies.length : 5;
                                  });
                                },
                                child: Text("View ${rootReplies.length} replies", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.goldColor)),
                              ),
                            )
                          else ...[
                            ...rootReplies.take(visibleCount).map((r) => _buildCommentItem(r)),
                            Padding(
                              padding: const EdgeInsets.only(left: 48.0, bottom: 24.0),
                              child: Row(
                                children: [
                                  if (visibleCount < rootReplies.length)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 16.0),
                                      child: GestureDetector(
                                        onTap: () {
                                          setState(() => _expandedRepliesCount[root.id] = rootReplies.length);
                                        },
                                        child: Text("Show more", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppConstants.goldColor)),
                                      ),
                                    ),
                                  GestureDetector(
                                    onTap: () {
                                      setState(() => _expandedRepliesCount[root.id] = 0);
                                    },
                                    child: Text("Hide", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.of(context).muted)),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ]
                      ],
                    );
                  },
                );
              },
            ),
          ),
          if (_toastMessage != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 20),
              color: AppConstants.goldColor,
              child: Text(_toastMessage!, style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13), textAlign: TextAlign.center),
            ),
          _buildInputBar(),
        ],
      ),
    );
  }

  Widget _buildPostingDummy() {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return const SizedBox.shrink();

    final imageUrl = _cachedCurrentUser?.profileImageUrl;
    final name = _cachedCurrentUser?.name ?? AuthService.instance.currentProfile?.name ?? "Someone";

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Opacity(
        opacity: 0.7, // Professional subtle loading state
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            UserAvatar(
              name: name,
              imageUrl: imageUrl,
              radius: 16,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(name, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: AppColors.of(context).text)),
                      const SizedBox(width: 8),
                      Text("Posting...", style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor, fontStyle: FontStyle.italic)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(_sendingText ?? "", style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(context).text, height: 1.4)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Text("Reply", style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.of(context).muted, fontWeight: FontWeight.bold)),
                      const SizedBox(width: 24),
                      Icon(Icons.favorite_border, size: 14, color: AppColors.of(context).muted),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCommentItem(CommentModel comment) {
    final col = AppColors.of(context);
    final isReply = comment.parentId != null;
    final uid = comment.authorUid;

    // Use stored comment author data directly to avoid per-comment stream blink.
    // For the current user's own comments, use the cached live profile for the
    // latest avatar — all others use the data stored with the comment.
    final isSelf = uid == AuthService.instance.currentUid;
    final imageUrl = isSelf
        ? (_cachedCurrentUser?.profileImageUrl ?? comment.authorImage)
        : (_userCache[uid]?.profileImageUrl ?? comment.authorImage);
    final currentName = isSelf
        ? (_cachedCurrentUser?.name ?? comment.authorName)
        : (_userCache[uid]?.name ?? comment.authorName);

    return Padding(
      padding: EdgeInsets.only(bottom: 24, left: isReply ? 40.0 : 0.0),
      child: GestureDetector(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (context) => ProfileScreen(uid: uid)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: isReply ? 14 : 16,
              backgroundColor: AppConstants.goldColor.withOpacity(0.1),
              backgroundImage: (imageUrl != null && imageUrl.isNotEmpty)
                  ? ImageUtil.getImageProvider(imageUrl)
                  : null,
              child: (imageUrl == null || imageUrl.isEmpty)
                  ? Icon(Icons.person, size: isReply ? 14 : 16, color: AppConstants.goldColor)
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(currentName, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13, color: col.text)),
                      const SizedBox(width: 6),
                      Text(TimeUtil.formatNotification(comment.createdAt), style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                      const Spacer(),
                      if (isSelf || (AuthService.instance.currentProfile?.role == 'admin'))
                        GestureDetector(
                          onTap: () => _showCommentOptions(comment),
                          child: Padding(
                            padding: const EdgeInsets.only(left: 8.0, bottom: 8.0),
                            child: Icon(Icons.more_vert, size: 16, color: col.muted),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(comment.content, style: GoogleFonts.dmSans(fontSize: 14, color: col.text, height: 1.4)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () => _setReply(comment.parentId ?? comment.id, currentName),
                        child: Text("Reply", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, fontWeight: FontWeight.bold)),
                      ),
                      const SizedBox(width: 24),
                      // Only attach liked-stream if the comment has a real DB id
                      if (comment.id.isNotEmpty)
                        GestureDetector(
                          onTap: () => _likeComment(comment.id),
                          child: StreamBuilder<bool>(
                            stream: SupabaseService.instance.isCommentLikedStream(widget.postId, comment.id),
                            builder: (context, snapshot) {
                              final isLiked = snapshot.data ?? false;
                              return Row(
                                children: [
                                  Icon(isLiked ? Icons.favorite : Icons.favorite_border, size: 14, color: isLiked ? AppConstants.roseColor : col.muted),
                                  const SizedBox(width: 4),
                                  if (comment.likesCount > 0)
                                    Text(FormatUtil.formatCount(comment.likesCount), style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                                ],
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputBar() {
    final col = AppColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_replyingToId != null || _editingCommentId != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: col.card,
            width: double.infinity,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _editingCommentId != null ? "Editing comment" : "Replying to $_replyingToName",
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.text, fontWeight: FontWeight.bold)
                ),
                GestureDetector(
                  onTap: () {
                    setState(() { _replyingToId = null; _replyingToName = null; _editingCommentId = null; });
                    _commentController.clear();
                  },
                  child: Icon(Icons.close, size: 16, color: col.muted),
                ),
              ],
            ),
          ),
        Container(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.of(context).viewInsets.bottom),
          decoration: BoxDecoration(
            color: col.surface,
            border: Border(top: BorderSide(color: col.border)),
          ),
          child: Row(
            children: [
              Builder(builder: (_) {
                final imageUrl = _cachedCurrentUser?.profileImageUrl
                    ?? AuthService.instance.currentProfile?.profileImageUrl;
                return CircleAvatar(
                  radius: 18,
                  backgroundColor: AppConstants.goldColor.withValues(alpha: 0.1),
                  backgroundImage: (imageUrl != null && imageUrl.isNotEmpty)
                      ? ImageUtil.getImageProvider(imageUrl)
                      : null,
                  child: (imageUrl == null || imageUrl.isEmpty)
                      ? const Icon(Icons.person, color: AppConstants.goldColor, size: 20)
                      : null,
                );
              }),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _commentController,
                  focusNode: _focusNode,
                  maxLines: null,
                  style: GoogleFonts.dmSans(color: col.text),
                  decoration: InputDecoration(
                    hintText: _editingCommentId != null ? "Edit your comment..." : (_replyingToId != null ? "Add a reply..." : "Add a soul-stirring comment..."),
                    hintStyle: GoogleFonts.dmSans(fontSize: 14, color: col.muted.withValues(alpha: 0.5)),
                    border: InputBorder.none,
                  ),
                ),
              ),
              TextButton(
                onPressed: _isSending ? null : _submitComment,
                child: Text(
                  "Post",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState() {
    final col = AppColors.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.chat_bubble_outline, size: 48, color: AppConstants.goldColor.withValues(alpha: 0.2)),
          const SizedBox(height: 16),
          Text("No comments yet", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 4),
          Text("Be the first to comment on this soulful piece.", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
        ],
      ),
    );
  }
}
