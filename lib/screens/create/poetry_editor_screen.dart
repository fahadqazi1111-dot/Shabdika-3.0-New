// ignore_for_file: deprecated_member_use, unused_element, use_super_parameters, await_only_futures

import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'finalize_post_screen.dart';
import '../../services/auth_service.dart';
import '../../services/supabase_service.dart';
import '../../services/restriction_service.dart'; // Shabdika 3.0: restriction pre-check
import '../../widgets/restriction_popup.dart'; // Shabdika 3.0: restriction popup
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../widgets/badge_icon.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../utils/transliteration_util.dart';

class PoetryEditorScreen extends StatefulWidget {
  final PostModel? draft;
  final String? initialCategory;

  const PoetryEditorScreen({
    Key? key,
    this.draft,
    this.initialCategory,
  }) : super(key: key);

  @override
  State<PoetryEditorScreen> createState() => _PoetryEditorScreenState();
}

class _PoetryEditorScreenState extends State<PoetryEditorScreen> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _contentController = TextEditingController();
  final SupabaseService _supabaseService = SupabaseService.instance;
  final AuthService _auth = AuthService.instance;
  final SpeechToText _speechToText = SpeechToText();

  // Task 64 — Instagram-style @mention autocomplete (same engine the photo /
  // reel finalize screen uses): type "@" anywhere in the title or body and a
  // suggestion strip slides up above the toolbar.
  Timer? _mentionDebounce;
  List<UserModel> _mentionSuggestions = [];
  String? _mentionQuery; // null = strip hidden
  TextEditingController? _mentionSource;

  bool _isSaving = false;
  bool _isListening = false;
  bool _isHindiMode = false;
  String _selectedFont = 'DM Sans';
  // Shabdika 3.0 — text alignment for the piece ('left' | 'center' | 'right'),
  // picked in the toolbar next to the font dropdown and saved with the post
  // (posts.text_align). Defaults to center — existing posts render centered.
  String _selectedAlign = 'center';
  // Urdu keyboard input auto-switches to right alignment (RTL). Once the
  // writer manually picks an alignment, the manual choice wins until the
  // text is cleared again.
  bool _alignManuallySet = false;
  late String _selectedCategory;
  bool _isPublic = true;
  Timer? _debounceTimer;
  String? _postId;
  String _authorName = "Writer";
  String? _authorImage;
  String? _authorUsername;
  bool _isVerified = false;
  bool _isAdmin = false;
  bool _isModerator = false; // Task 71 — green tick on the author's posts
  String _backgroundColor = '#000000';
  double _fontSize = 18.0;
  File? _customBgImageFile;

  // Task 68 — user-changeable TEXT color (was hardcoded white). Selected
  // from the swatch strip that lives after the background controls; travels
  // through PostModel.textColor → posts.text_color like before.
  String _selectedTextColor = '#FFFFFF';

  // Curated text colors — all readable over the dark bg palette and the
  // wallpaper scrim. White stays first (default).
  static const List<Color> _textColors = [
    Color(0xFFFFFFFF), // White (default)
    Color(0xFFF5E6C8), // Cream
    Color(0xFFFFD700), // Gold
    Color(0xFFFFD9C0), // Peach
    Color(0xFFFFC1CC), // Soft pink
    Color(0xFFE0BBE4), // Lavender
    Color(0xFFBDE0FE), // Sky
    Color(0xFFB8E0D2), // Mint
    Color(0xFFFDFD96), // Lemon
    Color(0xFF111111), // Ink black (for light wallpapers)
  ];

  // Task 66 — mood wallpapers (admin-managed, DB-driven). A selected
  // wallpaper rides the exact same coverImageUrl path custom gallery
  // images already use, so feed / detail / reels render it untouched.
  String? _bgWallpaperUrl;
  List<Map<String, dynamic>> _wallpapers = const [];
  String? _wallpaperMood; // null = solid-colors mode
  static const Map<String, String> _moodEmoji = {
    'Love': '❤️', 'Sad': '😢', 'Motivation': '🔥', 'Night': '🌙',
    'Nature': '🌿', 'Festive': '✨', 'Devotional': '🪔', 'Royal': '👑',
  };

  // Text is always white — no per-user color selection

  static const List<Color> _bgColors = [
    Color(0xFF000000), // Black (default)
    AppConstants.inkColor, // Deep Purple
    Color(0xFF4A145C), // Rich Plum
    Color(0xFF1A1A2E), // Midnight Navy
    Color(0xFF2E4057), // Slate Blue
    Color(0xFF1B4332), // Forest Green
    Color(0xFF7B2D00), // Burnt Sienna
    Color(0xFF0D1B2A), // Obsidian
    Color(0xFF6D1B7B), // Violet
    Color(0xFF880E4F), // Crimson Rose
    Color(0xFF1C1C1E), // Charcoal
    Color(0xFF2C2C2E), // Dark grey
    Color(0xFF3A3A3C), // Medium grey
    Color(0xFF1D3461), // Royal blue
    Color(0xFF800000), // Maroon
    Color(0xFF004D40), // Dark teal
    Color(0xFF33691E), // Olive green
    Color(0xFFB71C1C), // Deep red
    Color(0xFF01579B), // Ocean blue
    Color(0xFF4A4A4A), // Graphite
  ];

  final List<String> _fonts = [
    'DM Sans',
    'Playfair Display',
    'Roboto',
    'Lora',
    'Oswald',
    // Shabdika 3.0 — Hindi (Devanagari) fonts, rendered in their own script
    // instead of the OS fallback (same picker pattern as the Latin fonts).
    'Hind',
    'Mukta',
    'Noto Sans Devanagari',
    'Rozha One',
    'Kalam',
  ];
  final List<String> _categories = AppConstants.categories.where((c) => c != 'Audio').toList();

  @override
  void initState() {
    super.initState();
    _selectedCategory = widget.initialCategory ?? 'Poetry';
    if (widget.draft != null) {
      _postId = widget.draft!.id;
      _titleController.text = widget.draft!.title ?? '';
      _contentController.text = widget.draft!.content ?? '';
      _selectedCategory = widget.draft!.category;
      _selectedFont = widget.draft!.fontStyle ?? 'DM Sans';
      _selectedAlign = widget.draft!.textAlign ?? 'center';
      if (_selectedAlign != 'center') _alignManuallySet = true;
      _isPublic = widget.draft!.isPublic;
      // Task 68 — restore the saved text color on draft edit.
      if (widget.draft!.textColor != null && widget.draft!.textColor!.isNotEmpty) {
        _selectedTextColor = widget.draft!.textColor!;
      }
      // Task 66 — a draft saved with a background image (wallpaper or custom
      // upload) restores it as the hosted-URL background.
      if (widget.draft!.coverImageUrl != null && widget.draft!.coverImageUrl!.isNotEmpty) {
        _bgWallpaperUrl = widget.draft!.coverImageUrl;
      }
    }
    _initSpeech();
    _loadAuthorInfo();
    _loadWallpapers();
    // Task 64 — title field gets a lightweight listener (no rebuild per key —
    // only when the mention picker actually opens/closes).
    _titleController.addListener(() => _checkMention(_titleController));
  }

  // ── Task 64 — mention autocomplete ─────────────────────────────────────────
  String? _extractMentionQuery(TextEditingController controller) {
    final sel = controller.selection;
    final text = controller.text;
    if (!sel.isValid || sel.baseOffset < 0 || sel.baseOffset > text.length) return null;
    final offset = sel.baseOffset;
    int start = offset;
    while (start > 0 && !RegExp(r'\s').hasMatch(text[start - 1])) {
      start--;
    }
    final word = text.substring(start, offset);
    if (!word.startsWith('@') || word.contains('#')) return null;
    return word.substring(1).toLowerCase();
  }

  void _checkMention(TextEditingController controller) {
    final q = _extractMentionQuery(controller);
    if (q == null) {
      if (_mentionQuery != null || _mentionSuggestions.isNotEmpty) {
        setState(() {
          _mentionQuery = null;
          _mentionSuggestions = [];
          _mentionSource = null;
        });
      }
      return;
    }
    if (q == _mentionQuery && identical(_mentionSource, controller)) return;
    _mentionQuery = q;
    _mentionSource = controller;
    _mentionDebounce?.cancel();
    _mentionDebounce = Timer(const Duration(milliseconds: 220), () => _loadMentionSuggestions(q));
    if (mounted) setState(() {}); // open the strip immediately
  }

  Future<void> _loadMentionSuggestions(String q) async {
    try {
      final users = await SupabaseService.instance.searchUsersForMention(q);
      if (!mounted || q != _mentionQuery) return; // stale response
      setState(() => _mentionSuggestions = users);
    } catch (_) {
      if (mounted && q == _mentionQuery) setState(() => _mentionSuggestions = []);
    }
  }

  void _applyMention(UserModel user) {
    final controller = _mentionSource;
    if (controller == null || _mentionQuery == null) return;
    final sel = controller.selection;
    final text = controller.text;
    if (!sel.isValid || sel.baseOffset < 0 || sel.baseOffset > text.length) return;
    final offset = sel.baseOffset;
    int start = offset;
    while (start > 0 && !RegExp(r'\s').hasMatch(text[start - 1])) {
      start--;
    }
    final raw = user.username;
    final uname = (raw.startsWith('@') ? raw.substring(1) : raw).trim();
    final replacement = '@$uname ';
    final newText = text.replaceRange(start, offset, replacement);
    final newOffset = start + replacement.length;
    controller.value = TextEditingValue(text: newText, selection: TextSelection.collapsed(offset: newOffset));
    setState(() {
      _mentionQuery = null;
      _mentionSuggestions = [];
      _mentionSource = null;
    });
  }

  Widget _buildMentionSuggestions() {
    final col = AppColors.of(context);
    final open = _mentionQuery != null;
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      alignment: Alignment.bottomCenter,
      child: !open
          ? const SizedBox(width: double.infinity)
          : Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: col.surface,
                border: Border(top: BorderSide(color: col.border)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: _mentionSuggestions.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(
                        'Searching writers for "@${_mentionQuery ?? ''}"…',
                        style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                      ),
                    )
                  : SizedBox(
                      height: 82,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _mentionSuggestions.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (context, i) => _buildMentionChip(_mentionSuggestions[i]),
                      ),
                    ),
            ),
    );
  }

  Widget _buildMentionChip(UserModel u) {
    final col = AppColors.of(context);
    final raw = u.username;
    final uname = (raw.startsWith('@') ? raw.substring(1) : raw).trim();
    return GestureDetector(
      onTap: () => _applyMention(u),
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppConstants.goldColor.withValues(alpha: 0.18),
              backgroundImage: (u.profileImageUrl != null && u.profileImageUrl!.isNotEmpty)
                  ? NetworkImage(u.profileImageUrl!)
                  : null,
              child: (u.profileImageUrl == null || u.profileImageUrl!.isEmpty)
                  ? Text(u.name.isNotEmpty ? u.name[0].toUpperCase() : '?',
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor))
                  : null,
            ),
            const SizedBox(height: 5),
            Text(u.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontSize: 10.5, fontWeight: FontWeight.w700, color: col.text)),
            Text(uname.isEmpty ? '' : '@$uname', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontSize: 9, color: col.muted)),
          ],
        ),
      ),
    );
  }

  Future<void> _loadAuthorInfo() async {
    final uid = _auth.currentUid;
    if (uid == null) return;
    try {
      final profile = await _supabaseService.getUserProfile(uid);
      if (profile != null && mounted) {
        setState(() {
          _authorName = profile.name.isNotEmpty ? profile.name : "Writer";
          _authorImage = profile.profileImageUrl;
          _authorUsername = profile.username.isNotEmpty ? profile.username : null;
          _isVerified = profile.isVerified;
          _isAdmin = profile.role == 'admin';
          _isModerator = profile.isModerator; // Task 71 fix — role OR badge
        });
      }
    } catch (_) {}
  }

  Future<void> _pickBackgroundImage() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 1080,
      maxHeight: 1080,
      imageQuality: 90,
    );
    if (picked != null && mounted) {
      setState(() {
        _customBgImageFile = File(picked.path);
        _bgWallpaperUrl = null; // gallery pick replaces any wallpaper
      });
    }
  }

  // ── Task 66 — mood wallpapers ────────────────────────────────────────────
  Future<void> _loadWallpapers() async {
    final rows = await SupabaseService.instance.getWallpapers();
    if (mounted) setState(() => _wallpapers = rows);
  }

  /// Moods that actually contain wallpapers (known moods first, then any
  /// custom mood the admin added).
  List<String> get _moodChips {
    final moods = <String>[];
    for (final m in SupabaseService.kWallpaperMoods) {
      if (_wallpapers.any((w) => (w['mood'] ?? '') == m)) moods.add(m);
    }
    for (final w in _wallpapers) {
      final m = (w['mood'] ?? '') as String;
      if (m.isNotEmpty && !moods.contains(m)) moods.add(m);
    }
    return moods;
  }

  List<Map<String, dynamic>> get _moodWallpapers =>
      _wallpapers.where((w) => (w['mood'] ?? '') == _wallpaperMood).toList();

  Widget _bgChip(BuildContext context, {
    IconData? icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? AppConstants.goldColor.withOpacity(0.16) : col.card,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: selected ? AppConstants.goldColor : col.border,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: selected ? AppConstants.goldColor : col.muted),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: GoogleFonts.dmSans(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: selected ? AppConstants.goldColor : col.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _initSpeech() async {
    await _speechToText.initialize();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _mentionDebounce?.cancel();
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  void _onContentChanged(String val) {
    if (_isHindiMode) {
      _transliterateActiveWord(_contentController);
    }
    // Shabdika 3.0 — Urdu keyboard support: Arabic-script (Urdu) input
    // automatically switches the editor to right alignment (RTL). A manual
    // alignment pick always wins until the text is cleared again.
    _autoAlignForScript(val);
    // Task 64 — mention picker check for the body (same lag-free contract:
    // only rebuilds when the suggestion strip opens/closes).
    _checkMention(_contentController);
    // NOTE: deliberately NO setState here. Nothing in build() depends on the
    // content text — a full-screen rebuild per keystroke was the main source
    // of typing lag in the editor (the TextField repaints itself).

    // Removed auto-draft saving timer to prevent spam and ensure 
    // only user-submitted drafts are saved.
  }

  // ── Shabdika 3.0 — text alignment + Urdu RTL ────────────────────────────

  /// The alignment currently applied to the editor body and the preview.
  TextAlign get _editorTextAlign {
    switch (_selectedAlign) {
      case 'left':
        return TextAlign.left;
      case 'right':
        return TextAlign.right;
      default:
        return TextAlign.center;
    }
  }

  /// RTL direction for Urdu (Arabic-script) content that is right-aligned.
  /// Left/center-aligned text keeps the inherited direction.
  TextDirection? get _editorTextDirection {
    if (_selectedAlign == 'right' && _isArabicScript(_contentController.text)) {
      return TextDirection.rtl;
    }
    return null;
  }

  /// Auto-switches to right alignment when the writer types Urdu
  /// (Arabic-script) characters — [manual changes always win] until the
  /// text is cleared, exactly per the requirement.
  void _autoAlignForScript(String text) {
    if (_alignManuallySet) return;
    if (text.trim().isEmpty) {
      if (_selectedAlign != 'center') {
        setState(() {
          _selectedAlign = 'center';
          _alignManuallySet = false;
        });
      }
      return;
    }
    if (_isArabicScript(text) && _selectedAlign != 'right') {
      setState(() => _selectedAlign = 'right');
    }
  }

  /// True when at least half of the meaningful characters are from the
  /// Arabic script (Urdu/Arabic/Persian, incl. presentation forms).
  static bool _isArabicScript(String text) {
    var arabic = 0;
    var total = 0;
    for (final rune in text.runes) {
      // Skip whitespace, digits and line breaks — they say nothing about
      // the script and would dilute the ratio on short lines.
      if (rune == 0x20 || rune == 0x0A || rune == 0x09 || rune == 0x0D) continue;
      if (rune >= 0x30 && rune <= 0x39) continue;
      total++;
      if ((rune >= 0x0600 && rune <= 0x06FF) ||
          (rune >= 0x0750 && rune <= 0x077F) ||
          (rune >= 0xFB50 && rune <= 0xFDFF) ||
          (rune >= 0xFE70 && rune <= 0xFEFF)) {
        arabic++;
      }
    }
    return total > 0 && arabic * 2 >= total;
  }

  /// Left / Center / Right alignment picker — sits next to the font dropdown
  /// in the toolbar. Tapping any option is a MANUAL choice (auto-RTL stops
  /// overriding it until the text is cleared).
  Widget _buildAlignPicker(AppColors col) {
    Widget opt(String value, IconData icon) {
      final selected = _selectedAlign == value;
      return GestureDetector(
        onTap: () => setState(() {
          _selectedAlign = value;
          _alignManuallySet = true;
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? AppConstants.goldColor.withOpacity(0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? AppConstants.goldColor.withOpacity(0.55)
                  : Colors.transparent,
            ),
          ),
          child: Icon(
            icon,
            size: 18,
            color: selected ? AppConstants.goldColor : col.muted,
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        border: Border.all(color: col.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          opt('left', Icons.format_align_left_rounded),
          const SizedBox(width: 2),
          opt('center', Icons.format_align_center_rounded),
          const SizedBox(width: 2),
          opt('right', Icons.format_align_right_rounded),
        ],
      ),
    );
  }

  void _transliterateActiveWord(TextEditingController controller) {
    final text = controller.text;
    final selection = controller.selection;
    
    if (selection.baseOffset <= 0) return;

    // Find the word bounds around the cursor
    int start = selection.baseOffset - 1;
    while (start > 0 && !RegExp(r'\s').hasMatch(text[start - 1])) {
      start--;
    }
    
    int end = selection.baseOffset;
    while (end < text.length && !RegExp(r'\s').hasMatch(text[end])) {
      end++;
    }

    final word = text.substring(start, end);
    
    // Only transliterate if it contains English characters
    if (RegExp(r'[a-zA-Z]').hasMatch(word)) {
      final converted = TransliterationUtil.englishToHindi(word);
      if (converted != word) {
        final newText = text.replaceRange(start, end, converted);
        final newOffset = start + converted.length;
        
        controller.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(offset: newOffset),
        );
      }
    }
  }

  Widget _buildOptionItem({required IconData icon, required String title, required String subtitle, required VoidCallback onTap}) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: AppConstants.goldColor.withOpacity(0.1), shape: BoxShape.circle),
        child: Icon(icon, color: AppConstants.goldColor, size: 20),
      ),
      title: Text(title, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15)),
      subtitle: Text(subtitle, style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor)),
      onTap: onTap,
    );
  }

  Future<void> _goToFinalize() async {
    final content = _contentController.text.trim();
    if (content.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("A soul-stirring piece requires words.")),
      );
      return;
    }

    // Upload custom background image if the user picked one
    String? bgImageUrl;
    if (_customBgImageFile != null) {
      setState(() => _isSaving = true);
      try {
        final uid = _auth.currentUid!;
        bgImageUrl = await _supabaseService.uploadMedia(
          file: _customBgImageFile!,
          path: '$uid/post_bg/${DateTime.now().millisecondsSinceEpoch}',
          bucket: 'post_media',
        );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Failed to upload background: $e")),
          );
          setState(() => _isSaving = false);
        }
        return;
      }
      if (mounted) setState(() => _isSaving = false);
    } else if (_bgWallpaperUrl != null) {
      // Task 66 — mood wallpapers are already hosted on Supabase Storage:
      // attach the URL directly, no upload needed.
      bgImageUrl = _bgWallpaperUrl;
    }

    final post = PostModel(
      id: _postId ?? '',
      authorUid: _auth.currentUid!,
      authorName: _authorName,
      authorUsername: _authorUsername,
      authorImage: _authorImage,
      type: 'poetry',
      title: _titleController.text.trim(),
      content: content,
      category: _selectedCategory,
      fontStyle: _selectedFont,
      textAlign: _selectedAlign,
      backgroundColor: _backgroundColor,
      textColor: _textColorHex(),
      coverImageUrl: bgImageUrl,
      createdAt: DateTime.now(),
      authorIsVerified: _isVerified,
      authorIsAdmin: _isAdmin,
      authorIsModerator: _isModerator,
    );

    if (!mounted) return;
    final finalizedPost = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => FinalizePostScreen(
          post: post,
          authorName: _authorName,
          authorImage: _authorImage,
          authorUsername: _authorUsername,
        ),
      ),
    );

    if (finalizedPost != null && mounted) {
      _showPreview(finalizedPost);
    }
  }

  void _showPreview(PostModel finalPost) {
    final bgColor = Color(int.parse(finalPost.backgroundColor?.replaceAll('#', '0xFF') ?? '0xFF000000'));
    final textColor = Color(int.parse(finalPost.textColor?.replaceAll('#', '0xFF') ?? '0xFFFFFFFF'));
    final hasBgImage = finalPost.coverImageUrl != null && finalPost.coverImageUrl!.isNotEmpty;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.92,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => Container(
          decoration: BoxDecoration(
            color: AppColors.of(ctx).surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text("Final Preview", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: AppColors.of(ctx).text)),
                    TextButton(
                      onPressed: () async {
                        if (finalPost.challengeId != null && finalPost.status != 'draft') {
                          final confirm = await showDialog<bool>(
                            context: ctx,
                            builder: (dctx) => AlertDialog(
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                              title: Row(
                                children: [
                                  const Icon(Icons.emoji_events_rounded, color: Colors.blue),
                                  const SizedBox(width: 12),
                                  Text("Submit Entry?", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
                                ],
                              ),
                              content: Text(
                                "Would you like to officially submit this piece to the active challenge? Your entry will be visible to judges and voters.",
                                style: GoogleFonts.dmSans(fontSize: 14),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dctx, false),
                                  child: Text("CANCEL", style: GoogleFonts.dmSans(color: Colors.grey, fontWeight: FontWeight.bold)),
                                ),
                                ElevatedButton(
                                  onPressed: () => Navigator.pop(dctx, true),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.blue,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                  ),
                                  child: Text("SUBMIT ENTRY", style: GoogleFonts.dmSans(color: Colors.white, fontWeight: FontWeight.bold)),
                                ),
                              ],
                            ),
                          );
                          if (confirm != true) return;
                        }
                        
                        // Close Bottom Sheet
                        Navigator.pop(ctx);
                        // Close Editor and return result
                        Navigator.pop(context, finalPost);
                      },
                      child: Text(
                        finalPost.status == 'draft' ? "SAVE DRAFT" : "PUBLISH",
                        style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold,
                            color: AppConstants.goldColor,
                            letterSpacing: 1)),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: SingleChildScrollView(
                  controller: scrollCtrl,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Stack(
                              children: [
                                UserAvatar(name: finalPost.authorName, imageUrl: finalPost.authorImage, radius: 20),
                                if (finalPost.authorIsVerified)
                                  Positioned(
                                    right: 0,
                                    bottom: 0,
                                    child: Icon(Icons.verified,
                                        // Task 71 fix — moderator preview wears green
                                        color: finalPost.authorIsModerator
                                            ? Colors.green.shade600
                                            : Colors.blue,
                                        size: 14),
                                  ),
                              ],
                            ),
                            const SizedBox(width: 12),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(finalPost.authorName, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
                                    if (finalPost.authorIsVerified) ...[
                                      const SizedBox(width: 4),
                                      Icon(Icons.verified,
                                          // Task 71 fix — moderator preview wears green
                                          color: finalPost.authorIsModerator
                                              ? Colors.green.shade600
                                              : Colors.blue,
                                          size: 14),
                                    ],
                                  ],
                                ),
                                if (finalPost.authorUsername != null)
                                  Text(finalPost.authorUsername!.startsWith('@') ? finalPost.authorUsername! : "@${finalPost.authorUsername}", style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor, fontWeight: FontWeight.w600)),
                                Text("Just now • ${finalPost.category}", style: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(ctx).muted)),
                              ],
                            ),
                          ],
                        ),
                      ),
                      AspectRatio(
                        aspectRatio: 1.0,
                        child: Container(
                          width: double.infinity,
                          decoration: hasBgImage
                              ? BoxDecoration(
                                  image: DecorationImage(
                                    image: NetworkImage(finalPost.coverImageUrl!),
                                    fit: BoxFit.cover,
                                  ),
                                )
                              : BoxDecoration(color: bgColor),
                          child: Container(
                          decoration: hasBgImage
                              ? BoxDecoration(color: Colors.black.withOpacity(0.35))
                              : null,
                          padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 60),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (finalPost.title != null && finalPost.title!.isNotEmpty) ...[
                                Text(
                                  finalPost.title!.toUpperCase(),
                                  textAlign: _editorTextAlign,
                                  textDirection: _editorTextDirection,
                                  style: _getPostStyle(finalPost.fontStyle, true, textColor).copyWith(
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 2,
                                  ),
                                ),
                                const SizedBox(height: 24),
                              ],
                              Expanded(
                                child: Center(
                                  child: Text(
                                    finalPost.content ?? "",
                                    textAlign: _editorTextAlign,
                                    textDirection: _editorTextDirection,
                                    style: _getPostStyle(finalPost.fontStyle, false, textColor).copyWith(fontSize: 16, height: 1.8),
                                  ),
                                ),
                              ),
                              if (finalPost.authorUsername != null)
                                Align(
                                  alignment: Alignment.bottomRight,
                                  child: Text(
                                    "— ${finalPost.authorUsername!.startsWith('@') ? finalPost.authorUsername : '@${finalPost.authorUsername}'}",
                                    style: GoogleFonts.dmSans(fontSize: 11, color: textColor.withOpacity(0.6), fontWeight: FontWeight.w600),
                                  ),
                                ),
                            ],
                          ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (finalPost.caption != null && finalPost.caption!.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(finalPost.caption!, style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(ctx).text)),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          "This is how your post will appear in the feed.",
                          style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.of(ctx).muted),
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(height: 32),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _startListening() async {
    bool available = await _speechToText.initialize();
    if (available) {
      setState(() => _isListening = true);
      _speechToText.listen(onResult: (result) {
        setState(() {
          if (result.finalResult) {
            _contentController.text += " ${result.recognizedWords}";
            _isListening = false;
          }
        });
      });
    }
  }

  Future<void> _stopListening() async {
    await _speechToText.stop();
    setState(() => _isListening = false);
  }

  Future<void> _applyTransliteration() async {
    final text = _contentController.text;
    if (text.isEmpty) return;

    setState(() => _isSaving = true); // Using as processing indicator
    try {
      final converted = await TransliterationUtil.englishToHindi(text);
      setState(() {
        _contentController.text = converted;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Conversion Error: $e")));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _finalPublish(String status, bool isPublic) async {
    // Shabdika 3.0 — restriction pre-flight (requirement #4/#5): the server
    // blocks posts inserts for restricted accounts with ACCOUNT_RESTRICTED.
    // Failing at the END of the editor loses the writer's work context, so
    // check FIRST and surface the premium restriction popup instead of
    // proceeding. Fetch failure never blocks publishing (defaults to
    // not-restricted, and the createPost catch below is the authority).
    try {
      final restriction = await RestrictionService.instance.fetchMyRestriction();
      if (restriction['restricted'] == true && mounted) {
        final expiresRaw = restriction['expires_at']?.toString();
        await RestrictionPopup.show(
          context,
          message: restriction['reason']?.toString(),
          expiresAt: expiresRaw == null
              ? null
              : (DateTime.tryParse(expiresRaw) ??
                  DateTime.tryParse('${expiresRaw}Z')),
        );
        return; // do not pop the post — publishing stays blocked
      }
    } catch (e) {
      debugPrint('restriction pre-check: $e');
    }

    Navigator.pop(context); // Close sheet

    final uid = _auth.currentUid!;
    final content = _contentController.text.trim();
    final post = PostModel(
      id: _postId ?? '',
      authorUid: uid,
      authorName: _authorName,
      authorUsername: _authorUsername,
      authorImage: _authorImage,
      type: 'poetry',
      title: _titleController.text.trim(),
      content: content,
      category: _selectedCategory,
      fontStyle: _selectedFont,
      textAlign: _selectedAlign,
      status: status,
      isPublic: isPublic,
      createdAt: DateTime.now(),
      backgroundColor: _backgroundColor,
      textColor: _textColorHex(),
      authorIsVerified: _isVerified,
      authorIsAdmin: _isAdmin,
      tags: _extractHashtags('${_titleController.text} ${_contentController.text}'),
      // Task 64 — mentions work from BOTH the title and the body.
      mentions: {
        ..._extractMentions(_titleController.text),
        ..._extractMentions(_contentController.text),
      }.toList(),
    );

    Navigator.pop(context, post); 
  }

  // Task 68 — the user's chosen text color (was hardcoded white).
  String? _textColorHex() => _selectedTextColor;

  Color _computeTextColor() {
    try {
      return Color(int.parse(_selectedTextColor.replaceAll('#', '0xFF')));
    } catch (_) {
      return Colors.white;
    }
  }

  TextStyle _getEditorStyle() {
    final textColor = _computeTextColor();
    switch (_selectedFont) {
      case 'Playfair Display': return GoogleFonts.playfairDisplay(fontSize: _fontSize, color: textColor, height: 1.8);
      case 'Roboto': return GoogleFonts.roboto(fontSize: _fontSize, color: textColor, height: 1.6);
      case 'Lora': return GoogleFonts.lora(fontSize: _fontSize, color: textColor, height: 1.8);
      case 'Oswald': return GoogleFonts.oswald(fontSize: _fontSize, color: textColor, height: 1.5);
      // Shabdika 3.0 — Hindi (Devanagari) fonts.
      case 'Hind': return GoogleFonts.hind(fontSize: _fontSize, color: textColor, height: 1.8);
      case 'Mukta': return GoogleFonts.mukta(fontSize: _fontSize, color: textColor, height: 1.8);
      case 'Noto Sans Devanagari': return GoogleFonts.notoSansDevanagari(fontSize: _fontSize, color: textColor, height: 1.8);
      case 'Rozha One': return GoogleFonts.rozhaOne(fontSize: _fontSize, color: textColor, height: 1.8);
      case 'Kalam': return GoogleFonts.kalam(fontSize: _fontSize, color: textColor, height: 1.8);
      default: return GoogleFonts.dmSans(fontSize: _fontSize, color: textColor, height: 1.8);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.close, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          "Draft Mode",
          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted, fontWeight: FontWeight.bold)
        ),
        actions: [
          TextButton(
            onPressed: _isSaving ? null : _goToFinalize,
            child: Text(
              "NEXT",
              style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold,
                color: AppConstants.goldColor,
                letterSpacing: 1.5,
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          // Toolbar
          Column(
            children: [
              Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: col.border)),
                ),
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _buildToolbarDropdown(_categories, _selectedCategory, (val) => setState(() => _selectedCategory = val!)),
                    const SizedBox(width: 12),
                    _buildToolbarDropdown(_fonts, _selectedFont, (val) => setState(() => _selectedFont = val!)),
                    const SizedBox(width: 12),
                    _buildAlignPicker(col),
                    const SizedBox(width: 16),
                    _buildFontSizePicker(),
                  ],
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: col.border)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // ── Row 1: Colors chip + mood chips + gallery pick ──
                    SizedBox(
                      height: 44,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                        children: [
                          _bgChip(
                            context,
                            icon: Icons.palette_outlined,
                            label: 'Colors',
                            selected: _wallpaperMood == null,
                            onTap: () => setState(() => _wallpaperMood = null),
                          ),
                          for (final mood in _moodChips)
                            _bgChip(
                              context,
                              label: '${_moodEmoji[mood] ?? '🎨'} $mood',
                              selected: _wallpaperMood == mood,
                              onTap: () => setState(() => _wallpaperMood = mood),
                            ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: _pickBackgroundImage,
                            child: Container(
                              margin: const EdgeInsets.only(right: 8),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                              decoration: BoxDecoration(
                                color: _customBgImageFile != null
                                    ? AppConstants.goldColor.withOpacity(0.16)
                                    : col.card,
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(
                                  color: _customBgImageFile != null
                                      ? AppConstants.goldColor
                                      : col.border,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.add_photo_alternate_outlined,
                                      size: 14,
                                      color: _customBgImageFile != null
                                          ? AppConstants.goldColor
                                          : col.muted),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Gallery',
                                    style: GoogleFonts.dmSans(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: _customBgImageFile != null
                                          ? AppConstants.goldColor
                                          : col.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // ── Row 2: background (color swatches / wallpapers)
                    // followed by the Task 68 text-color swatches ("Aa")
                    // — one continuous scrollable strip ──
                    SizedBox(
                      height: 58,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                        children: [
                          if (_wallpaperMood == null)
                            for (final color in _bgColors)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: _bgSwatchDot(
                                  color: color,
                                  isSelected: _customBgImageFile == null &&
                                      _bgWallpaperUrl == null &&
                                      _backgroundColor ==
                                          '#${color.value.toRadixString(16).substring(2).toUpperCase()}',
                                  onTap: () => setState(() {
                                    _backgroundColor =
                                        '#${color.value.toRadixString(16).substring(2).toUpperCase()}';
                                    _customBgImageFile = null;
                                    _bgWallpaperUrl = null;
                                  }),
                                ),
                              )
                          else if (_moodWallpapers.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Center(
                                child: Text(
                                  'No $_wallpaperMood wallpapers yet',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 12, color: col.muted),
                                ),
                              ),
                            )
                          else
                            for (final wp in _moodWallpapers)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Builder(builder: (context) {
                                  final url =
                                      (wp['image_url'] ?? '') as String;
                                  if (url.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
                                  final selected = _bgWallpaperUrl == url &&
                                      _customBgImageFile == null;
                                  return GestureDetector(
                                    onTap: () => setState(() {
                                      _bgWallpaperUrl = url;
                                      _customBgImageFile = null;
                                    }),
                                    child: Container(
                                      width: 42,
                                      height: 42,
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(10),
                                        border: Border.all(
                                          color: selected
                                              ? AppConstants.goldColor
                                              : col.border,
                                          width: selected ? 2.5 : 1,
                                        ),
                                        image: DecorationImage(
                                          image: NetworkImage(url),
                                          fit: BoxFit.cover,
                                        ),
                                        boxShadow: selected
                                            ? [
                                                BoxShadow(
                                                    color: AppConstants
                                                        .goldColor
                                                        .withValues(
                                                            alpha: 0.4),
                                                    blurRadius: 6)
                                              ]
                                            : null,
                                      ),
                                      child: selected
                                          ? const Icon(Icons.check,
                                              size: 14, color: Colors.white)
                                          : null,
                                    ),
                                  );
                                }),
                              ),
                          // ── Task 68 — text color swatches (always
                          // available, in both Colors and mood mode) ──
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Center(
                              child: Container(
                                width: 1,
                                height: 30,
                                color: col.border,
                              ),
                            ),
                          ),
                          Center(
                            child: Text(
                              'Aa',
                              style: GoogleFonts.dmSans(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: AppConstants.goldColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          for (final color in _textColors)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: _textSwatchDot(color),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Expanded(
            child: Container(
              decoration: _customBgImageFile != null
                  ? BoxDecoration(
                      image: DecorationImage(
                        image: FileImage(_customBgImageFile!),
                        fit: BoxFit.cover,
                      ),
                    )
                  : _bgWallpaperUrl != null
                      ? BoxDecoration(
                          image: DecorationImage(
                            image: NetworkImage(_bgWallpaperUrl!),
                            fit: BoxFit.cover,
                          ),
                        )
                      : BoxDecoration(
                          color: Color(int.parse(_backgroundColor.replaceAll('#', '0xFF'))),
                        ),
              // Task 66 — soft scrim behind the text when a wallpaper is on,
              // so white poetry text stays readable on bright backgrounds.
              foregroundDecoration:
                  _customBgImageFile == null && _bgWallpaperUrl != null
                      ? BoxDecoration(color: Colors.black.withOpacity(0.28))
                      : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: ListView(
                  children: [
                    SizedBox(height: 20),
                    TextField(
                      controller: _titleController,
                      style: GoogleFonts.playfairDisplay(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: _computeTextColor(),
                      ),
                      // No onChanged setState — nothing in the tree depends on
                      // the title text; rebuilding the whole editor on every
                      // keystroke caused visible typing lag.
                      decoration: InputDecoration(
                        hintText: "Piece Title (Optional)",
                        hintStyle: TextStyle(color: _computeTextColor().withOpacity(0.35), fontSize: 14),
                        border: InputBorder.none,
                        fillColor: Colors.transparent,
                        filled: true,
                      ),
                    ),
                    Divider(color: Colors.white.withOpacity(0.15)),
                    TextField(
                      controller: _contentController,
                      maxLines: null,
                      onChanged: _onContentChanged,
                      keyboardType: TextInputType.multiline,
                      // Shabdika 3.0 — writer-chosen alignment (and RTL
                      // direction for Urdu keyboard input) applied live.
                      textAlign: _editorTextAlign,
                      textDirection: _editorTextDirection,
                      style: _getEditorStyle(),
                      decoration: InputDecoration(
                        hintText: "Let the words flow like ink on paper...",
                        hintStyle: TextStyle(color: _computeTextColor().withOpacity(0.4)),
                        border: InputBorder.none,
                        filled: true,
                        fillColor: Colors.transparent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildMentionSuggestions(),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            decoration: BoxDecoration(
              color: col.surface,
              border: Border(top: BorderSide(color: col.border)),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, -2))],
            ),
            child: Row(
          children: [
            _buildToolIcon(
              icon: _isListening ? Icons.mic : Icons.mic_none,
              label: "Dictate",
              color: _isListening ? Colors.red : col.ink,
              onTap: _isListening ? _stopListening : _startListening,
            ),
            const SizedBox(width: 20),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text("EN", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: _isHindiMode ? FontWeight.normal : FontWeight.bold, color: _isHindiMode ? col.muted : col.ink)),
                Switch(
                  value: _isHindiMode,
                  onChanged: (val) {
                    setState(() {
                      _isHindiMode = val;
                      // Removed _applyTransliteration() to prevent converting existing text
                    });
                  },
                  activeColor: AppConstants.goldColor,
                ),
                Text("HI", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: _isHindiMode ? FontWeight.bold : FontWeight.normal, color: _isHindiMode ? col.ink : col.muted)),
              ],
            ),
            const Spacer(),
            Text(
              "AUTOSAVED",
              style: GoogleFonts.dmSans(fontSize: 10, color: Colors.green.withOpacity(0.5), fontWeight: FontWeight.bold),
            ),
          ],
        ),
          ),
        ],
      ),
    );
  }


  /// Task 68 — one background color dot in the Row 2 strip.
  Widget _bgSwatchDot({
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: isSelected ? AppConstants.goldColor : col.border,
            width: isSelected ? 2.5 : 1,
          ),
          boxShadow: isSelected
              ? [BoxShadow(color: AppConstants.goldColor.withValues(alpha: 0.4), blurRadius: 6)]
              : null,
        ),
        child: isSelected
            ? const Icon(Icons.check, size: 14, color: Colors.white)
            : null,
      ),
    );
  }

  /// Task 68 — one text color dot ("Aa" strip). Selected = gold ring with a
  /// check; unselected = subtle border so even the white dot stays visible.
  Widget _textSwatchDot(Color color) {
    final col = AppColors.of(context);
    final hexStr =
        '#${color.value.toRadixString(16).substring(2).toUpperCase()}';
    final isSelected = _selectedTextColor.toUpperCase() ==
        hexStr.toUpperCase();
    return GestureDetector(
      onTap: () => setState(() => _selectedTextColor = hexStr),
      child: Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: isSelected ? AppConstants.goldColor : col.border,
            width: isSelected ? 2.5 : 1,
          ),
          boxShadow: isSelected
              ? [BoxShadow(color: AppConstants.goldColor.withValues(alpha: 0.4), blurRadius: 6)]
              : null,
        ),
        child: isSelected
            ? const Icon(Icons.check, size: 14, color: Colors.black54)
            : null,
      ),
    );
  }

  Widget _buildToolIcon({required IconData icon, required String label, required Color color, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(height: 2),
          Text(label, style: GoogleFonts.dmSans(fontSize: 9, color: color, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildFontSizePicker() {
    const sizes = <double>[14, 18, 22, 26];
    const labels = <String>['S', 'M', 'L', 'XL'];
    final col = AppColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(sizes.length, (i) {
        final selected = _fontSize == sizes[i];
        return GestureDetector(
          onTap: () => setState(() => _fontSize = sizes[i]),
          child: Container(
            margin: const EdgeInsets.only(right: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: selected ? AppConstants.goldColor.withValues(alpha: 0.12) : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? AppConstants.goldColor : col.border,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Text(
              labels[i],
              style: GoogleFonts.dmSans(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: selected ? AppConstants.goldColor : col.muted,
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildToolbarDropdown(List<String> items, String current, ValueChanged<String?> onChanged) {
    final col = AppColors.of(context);
    return DropdownButton<String>(
      value: current,
      underline: const SizedBox(),
      icon: Icon(Icons.arrow_drop_down, size: 16, color: col.ink),
      style: GoogleFonts.dmSans(fontSize: 12, color: col.ink, fontWeight: FontWeight.bold),
      dropdownColor: col.surface,
      items: items.map((e) => DropdownMenuItem(value: e, child: Text(e, style: GoogleFonts.dmSans(color: col.text)))).toList(),
      onChanged: onChanged,
    );
  }

  Widget _buildVisibilityToggle() {
    return Row(
      children: [
        Icon(_isPublic ? Icons.public : Icons.lock_outline, size: 14, color: AppConstants.mutedColor),
        const SizedBox(width: 4),
        Switch(
          value: _isPublic,
          onChanged: (val) => setState(() => _isPublic = val),
          activeColor: AppConstants.goldColor,
        ),
      ],
    );
  }

  TextStyle _getPostStyle(String? font, bool isDetail, Color color) {
    final double baseSize = isDetail ? 18 : 16;
    const double height = 1.8;
    switch (font) {
      case 'Playfair Display':
        return GoogleFonts.playfairDisplay(
            fontSize: baseSize + 2,
            color: color,
            height: height,
            fontWeight: FontWeight.w500);
      case 'Roboto':
        return GoogleFonts.roboto(fontSize: baseSize, color: color, height: height);
      case 'Lora':
        return GoogleFonts.lora(
            fontSize: baseSize + 1, color: color, height: height);
      case 'Oswald':
        return GoogleFonts.oswald(fontSize: baseSize, color: color, height: height);
      // Shabdika 3.0 — Hindi (Devanagari) fonts.
      case 'Hind':
        return GoogleFonts.hind(fontSize: baseSize, color: color, height: height);
      case 'Mukta':
        return GoogleFonts.mukta(fontSize: baseSize, color: color, height: height);
      case 'Noto Sans Devanagari':
        return GoogleFonts.notoSansDevanagari(fontSize: baseSize, color: color, height: height);
      case 'Rozha One':
        return GoogleFonts.rozhaOne(fontSize: baseSize + 2, color: color, height: height);
      case 'Kalam':
        return GoogleFonts.kalam(fontSize: baseSize, color: color, height: height);
      default:
        return GoogleFonts.dmSans(fontSize: baseSize, color: color, height: height);
    }
  }

  List<String> _extractHashtags(String text) =>
      RegExp(r'#(\w+)').allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();

  List<String> _extractMentions(String text) =>
      RegExp(r'@(\w+)').allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();
}
