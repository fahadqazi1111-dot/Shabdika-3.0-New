// ignore_for_file: deprecated_member_use, unused_import, prefer_final_fields

import 'dart:async';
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
import '../services/translation_service.dart';
import '../widgets/badge_icon.dart';
import '../widgets/emoji_picker_grid.dart';

class CommentsBottomSheet extends StatefulWidget {
  final String postId;
  final int commentsCount;

  /// Task 58: uid of the post's author — enables pinned comments and
  /// owner moderation (delete others' comments on your own post).
  final String? postAuthorUid;

  const CommentsBottomSheet({
    super.key,
    required this.postId,
    this.commentsCount = -1,
    this.postAuthorUid,
  });

  @override
  State<CommentsBottomSheet> createState() => _CommentsBottomSheetState();
}

class _CommentsBottomSheetState extends State<CommentsBottomSheet> {
  final TextEditingController _commentController = TextEditingController();

  String? _replyingToId;
  String? _replyingToName;
  String? _editingCommentId;
  String? _toastMessage;
  FocusNode _focusNode = FocusNode();
  Map<String, int> _expandedRepliesCount = {};
  final ScrollController _scrollController = ScrollController();

  // Revision 2 — per-comment TRANSLATION state (comment id → translated
  // text / target label). The original comment is never modified; the
  // translation renders below it and can be switched or hidden at will.
  // Same detection + options pipeline as written posts (TranslationService),
  // so Roman Hindi / Roman Urdu comments are recognised correctly.
  final Map<String, String> _translations = {};
  final Map<String, String> _translationLangLabels = {};
  bool _translating = false;
  bool _showEmojiPicker = false;
  UserModel? _cachedCurrentUser;
  final Map<String, UserModel> _userCache = {};
  // Cancelled in dispose — a bare .listen() here used to leak one polling
  // controller PER sheet open (they accumulated and kept hitting the DB).
  StreamSubscription<UserModel?>? _meSub;

  // Stable stream instances — created ONCE per sheet. The liked-ids stream
  // replaces the old per-comment isCommentLikedStream (N poll loops → 1).
  // Keeping both as late-final fields matters: the outer liked-ids
  // StreamBuilder rebuilds on every like tap, and a stream re-created in
  // build() would resubscribe (and re-fetch) on each of those rebuilds.
  late final Stream<List<String>> _likedIdsStream =
      SupabaseService.instance.getLikedCommentIdsStream(widget.postId);
  late final Stream<List<CommentModel>> _commentsStream =
      SupabaseService.instance.getCommentsStream(widget.postId);

  @override
  void initState() {
    super.initState();
    final uid = AuthService.instance.currentUid;
    if (uid != null) {
      _meSub = SupabaseService.instance.getUserStream(uid).listen((user) {
        if (mounted) setState(() => _cachedCurrentUser = user);
      });
    }
  }

  @override
  void dispose() {
    _meSub?.cancel();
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

  // ── Task 58 — pinned comments + owner moderation + emoji ------------------

  bool get _isPostOwner {
    final uid = AuthService.instance.currentUid;
    final owner = widget.postAuthorUid;
    return uid != null && owner != null && owner.isNotEmpty && owner == uid;
  }

  /// Inserts an emoji at the current cursor position (or appends).
  void _insertEmoji(String emoji) {
    final sel = _commentController.selection;
    final text = _commentController.text;
    final int insertAt = (sel.isValid && sel.baseOffset >= 0) ? sel.baseOffset : text.length;
    final int end = (sel.isValid && sel.extentOffset >= insertAt) ? sel.extentOffset : insertAt;
    final String newText = text.replaceRange(insertAt, end, emoji);
    _commentController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: insertAt + emoji.length),
    );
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

    // Instant UX: input clears and the optimistic comment (managed by
    // SupabaseService.addComment via the poll-stream cache) appears without
    // waiting for any network round-trip.
    setState(() {
      _replyingToId = null;
      _replyingToName = null;
      _editingCommentId = null;
      // Replying? Auto-expand that thread so the new reply is visible at once.
      if (parentIdBackup != null) _expandedRepliesCount[parentIdBackup] = 9999;
    });
    _commentController.clear();
    _focusNode.unfocus();

    if (_scrollController.hasClients) {
      _scrollController.animateTo(0.0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }

    if (isEditing && editId != null) {
      try {
        await SupabaseService.instance.updateComment(widget.postId, editId, text);
        if (mounted) _showToast("Your comment was updated.");
      } catch (_) {
        if (mounted) {
          _commentController.text = rawText;
          _showToast("Couldn't update your comment. Please try again.");
        }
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

      SoundUtil.playCommentSound();
      final ok = await SupabaseService.instance.addComment(widget.postId, comment);
      if (!mounted) return;
      if (ok) {
        _showToast("Your comment was posted.");
      } else {
        // Restore the typed text so the user never loses their words.
        _commentController.text = rawText;
        _showToast("Couldn't post your comment. Please try again.");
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

  /// [comment] — the comment being toggled. [isLiked] — the UI's current
  /// truth from the batched liked-ids stream (no DB round-trip needed).
  void _likeComment(CommentModel comment, bool isLiked) {
    SoundUtil.playLikeSound();
    SupabaseService.instance.toggleCommentLike(widget.postId, comment.id, currentlyLiked: isLiked);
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
    // Moderators get the same comment-moderation actions as admins.
    final profile = AuthService.instance.currentProfile;
    final isAdmin = profile?.role == 'admin' || profile?.isModerator == true;
    final isSelf = comment.authorUid == currentUid;
    final isPostOwner = _isPostOwner;

    // Only real, top-level comments can be pinned (max 3 per post).
    final canPin = (isSelf || isPostOwner) &&
        comment.parentId == null &&
        comment.id.isNotEmpty &&
        !comment.id.startsWith('temp_');

    final col = AppColors.of(context);
    final showingTranslation = _translations[comment.id] != null;
    showModalBottomSheet(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => Container(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Revision 2 — TRANSLATE is available for EVERY comment (own or
            // other people's). Small, clean entry consistent with the rest
            // of this menu; the language options open in a compact sheet.
            ListTile(
              leading: Icon(Icons.translate_rounded,
                  color: AppConstants.goldColor, size: 22),
              title: Text(showingTranslation ? "Show / change translation" : "Translate",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
              subtitle: Text(
                showingTranslation
                    ? "Now showing ${_translationLangLabels[comment.id] ?? 'translation'}"
                    : "Hindi · Urdu · English · Roman Hindi/Urdu",
                style: GoogleFonts.dmSans(
                    fontSize: 11,
                    color: showingTranslation ? AppConstants.goldColor : Colors.grey),
              ),
              onTap: () {
                Navigator.pop(sheetCtx);
                _openTranslateSheet(comment);
              },
            ),
            if (showingTranslation)
              ListTile(
                leading: const Icon(Icons.visibility_off_outlined, size: 22),
                title: Text("Hide translation",
                    style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  setState(() {
                    _translations.remove(comment.id);
                    _translationLangLabels.remove(comment.id);
                  });
                },
              ),
            const Divider(height: 16),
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

            // Task 58 — pin / unpin (post owner or comment author, top-level only)
            if (canPin) ...[
              ListTile(
                leading: Icon(
                  comment.pinnedAt != null ? Icons.push_pin_outlined : Icons.push_pin,
                  color: AppConstants.goldColor,
                ),
                title: Text(
                  comment.pinnedAt != null ? "Unpin Comment" : "Pin Comment",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold),
                ),
                subtitle: comment.pinnedAt == null
                    ? Text("Pinned comments show at the top (max 3)",
                        style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey))
                    : null,
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  final wasPinned = comment.pinnedAt != null;
                  final (ok, pinned, error) =
                      await SupabaseService.instance.togglePinComment(comment.id);
                  if (!mounted) return;
                  if (ok) {
                    _showToast(pinned ? "Comment pinned." : "Comment unpinned.");
                  } else {
                    _showToast(error ?? (wasPinned ? 'Could not unpin.' : 'Could not pin.'));
                  }
                },
              ),
            ],

            // Task 58 — owner moderation: delete others' comments on your post
            if (isPostOwner && !isSelf) ...[
              ListTile(
                leading: const Icon(Icons.delete_outline, color: AppConstants.roseColor),
                title: Text("Delete",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, color: AppConstants.roseColor)),
                subtitle: Text("You own this post — you can remove any comment",
                    style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text("Delete Comment?"),
                      content: const Text(
                          "This comment will be removed from your post. Replies under it will also be deleted."),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("CANCEL")),
                        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text("DELETE", style: TextStyle(color: Colors.red))),
                      ],
                    ),
                  );
                  if (confirm != true) return;
                  final (ok, error) =
                      await SupabaseService.instance.deleteCommentAsOwner(comment.id);
                  if (!mounted) return;
                  if (ok) {
                    _showToast("Comment deleted.");
                  } else {
                    _showToast(error ?? 'Could not delete the comment.');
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
                    Text(profile?.role == 'admin' ? "Admin Actions" : "Moderator Actions", style: GoogleFonts.dmSans(fontSize: 11, color: Colors.orange, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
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

  /// Revision 2 — comment translation. Uses the SAME detection + options
  /// pipeline as written posts: Devanagari → Hindi options, Arabic-Urdu
  /// script → Urdu options, Roman text → Roman-Hindi/Urdu heuristics (NEVER
  /// auto-treated as plain English), with a graceful fallback for short or
  /// mixed comments where detection is uncertain.
  void _openTranslateSheet(CommentModel comment) {
    final col = AppColors.of(context);
    final lang = TranslationService.detect(comment.content);
    var options = TranslationService.optionsFor(lang);
    if (options.isEmpty) {
      // Detection uncertain (very short / heavily mixed comment) — offer all
      // three meaningful targets so translation is always reachable.
      options = const [
        TranslationOption('English', 'en'),
        TranslationOption('हिन्दी (Hindi)', 'hi'),
        TranslationOption('اردو (Urdu)', 'ur'),
      ];
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Translate comment',
                style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: col.text)),
            const SizedBox(height: 4),
            Text(
              'Detected: ${TranslationService.detectedLabel(lang)}',
              style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
            ),
            const SizedBox(height: 10),
            ...options.map((opt) => ListTile(
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  leading: Icon(Icons.translate_rounded,
                      color: AppConstants.goldColor, size: 20),
                  title: Text(opt.label,
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold, fontSize: 14)),
                  trailing: _translationLangLabels[comment.id] == opt.label &&
                          _translations[comment.id] != null
                      ? const Icon(Icons.check_rounded,
                          color: AppConstants.goldColor, size: 18)
                      : null,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _translateComment(comment, opt);
                  },
                )),
          ]),
        ),
      ),
    );
  }

  Future<void> _translateComment(
      CommentModel comment, TranslationOption opt) async {
    if (_translating) return;
    setState(() => _translating = true);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 30),
      backgroundColor: AppConstants.inkColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      content: Text('Translating…', style: GoogleFonts.dmSans()),
    ));
    try {
      final text =
          await TranslationService.translate(comment.content, opt.targetCode);
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      setState(() {
        _translations[comment.id] = text;
        _translationLangLabels[comment.id] = opt.label;
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Colors.redAccent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Text('Translation failed. Please try again.',
            style: GoogleFonts.dmSans()),
      ));
    } finally {
      if (mounted) setState(() => _translating = false);
    }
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
            child: StreamBuilder<List<String>>(
              stream: _likedIdsStream,
              initialData: SupabaseService.instance.getCachedLikedCommentIds(widget.postId),
              builder: (context, likedSnap) {
                final likedIds = Set<String>.from(likedSnap.data ?? const <String>[]);
                return StreamBuilder<List<CommentModel>>(
                  stream: _commentsStream,
                  initialData: SupabaseService.instance.getCachedComments(widget.postId),
                  builder: (context, snapshot) {
                final streamComments = snapshot.data ?? [];
                final comments = streamComments;

                // "Empty" only counts once the first real fetch completed —
                // before that show the skeleton, never "No comments yet"
                // (kills the empty-state flash on slow connections).
                final hydrated = SupabaseService.instance
                    .isCacheHydrated(SupabaseService.commentsCacheKey(widget.postId));
                if (comments.isEmpty && !hydrated) {
                  if (widget.commentsCount == 0) return _buildEmptyState();
                  return ListView.builder(
                    padding: const EdgeInsets.all(20),
                    itemCount: 4,
                    itemBuilder: (_, __) => const SkeletonCommentItem(),
                  );
                }

                if (comments.isEmpty) {
                  return _buildEmptyState();
                }

                // Sort threaded comments to naturally flow under their parent triggers
                final roots = comments.where((c) => c.parentId == null).toList();
                // Task 58: pinned comments first (newest pin on top), then chronological
                roots.sort((a, b) {
                  final ap = a.pinnedAt;
                  final bp = b.pinnedAt;
                  if (ap != null && bp != null) return bp.compareTo(ap);
                  if (ap != null) return -1;
                  if (bp != null) return 1;
                  return a.createdAt.compareTo(b.createdAt);
                });
                final replies = comments.where((c) => c.parentId != null).toList();
                
                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(20),
                  itemCount: roots.length,
                  itemBuilder: (context, index) {
                    final root = roots[index];
                    var rootReplies = replies.where((r) => r.parentId == root.id).toList();
                    rootReplies.sort((a, b) => a.createdAt.compareTo(b.createdAt));
                    
                    final visibleCount = _expandedRepliesCount[root.id] ?? 0;

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildCommentItem(root, likedIds),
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
                            ...rootReplies.take(visibleCount).map((r) => _buildCommentItem(r, likedIds)),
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

  Widget _buildCommentItem(CommentModel comment, Set<String> likedIds) {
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
                      // Task 58: pinned badge
                      if (comment.pinnedAt != null) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.push_pin, size: 11, color: AppConstants.goldColor),
                        const SizedBox(width: 2),
                        Text("Pinned", style: GoogleFonts.dmSans(fontSize: 10, color: AppConstants.goldColor, fontWeight: FontWeight.bold)),
                      ],
                      const SizedBox(width: 6),
                      Text(TimeUtil.formatNotification(comment.createdAt), style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                      const Spacer(),
                      // Revision 2 — the three-dot menu (with Translate) is
                      // reachable for EVERY comment now; the entries inside
                      // stay permission-gated (edit/delete for author, pin
                      // for owner, moderation for admins).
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
                  // Revision 2 — the translated comment renders below the
                  // original (original preserved verbatim). Compact gold
                  // card so it reads as an overlay, not a new comment.
                  if (_translations[comment.id] != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withOpacity(0.07),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: AppConstants.goldColor.withOpacity(0.3)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _translationLangLabels[comment.id] ?? 'Translation',
                            style: GoogleFonts.dmSans(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.4,
                                color: AppConstants.goldColor),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _translations[comment.id]!,
                            style: GoogleFonts.dmSans(
                                fontSize: 13.5, color: col.text, height: 1.45),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () => _setReply(comment.parentId ?? comment.id, currentName),
                        child: Text("Reply", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, fontWeight: FontWeight.bold)),
                      ),
                      const SizedBox(width: 24),
                      // Real DB id required — optimistic temp rows are not likeable yet
                      if (comment.id.isNotEmpty && !comment.id.startsWith('temp_'))
                        GestureDetector(
                          onTap: () => _likeComment(comment, likedIds.contains(comment.id)),
                          child: Row(
                            children: [
                              Icon(likedIds.contains(comment.id) ? Icons.favorite : Icons.favorite_border, size: 14, color: likedIds.contains(comment.id) ? AppConstants.roseColor : col.muted),
                              const SizedBox(width: 4),
                              if (comment.likesCount > 0)
                                Text(FormatUtil.formatCount(comment.likesCount), style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                            ],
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
              // Task 58: emoji picker toggle
              GestureDetector(
                onTap: () {
                  if (_showEmojiPicker) {
                    FocusScope.of(context).requestFocus(_focusNode);
                  } else {
                    _focusNode.unfocus();
                  }
                  setState(() => _showEmojiPicker = !_showEmojiPicker);
                },
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(
                    _showEmojiPicker ? Icons.keyboard_rounded : Icons.emoji_emotions_outlined,
                    color: AppConstants.goldColor,
                    size: 24,
                  ),
                ),
              ),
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
                onPressed: _submitComment,
                child: Text(
                  "Post",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor),
                ),
              ),
            ],
          ),
        ),
        if (_showEmojiPicker)
          EmojiPickerGrid(onEmojiSelected: _insertEmoji),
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
