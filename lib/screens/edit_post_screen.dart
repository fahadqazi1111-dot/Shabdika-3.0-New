// ignore_for_file: use_build_context_synchronously

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../models/post_model.dart';
import '../models/user_model.dart';
import '../services/supabase_service.dart';
import '../utils/constants.dart';
import '../utils/image_util.dart';
import '../utils/app_theme.dart';
import '../widgets/user_avatar.dart';

class EditPostScreen extends StatefulWidget {
  final PostModel post;
  const EditPostScreen({super.key, required this.post});

  @override
  State<EditPostScreen> createState() => _EditPostScreenState();
}

class _EditPostScreenState extends State<EditPostScreen> {
  final _captionController = TextEditingController();
  final _poetryTitleController = TextEditingController();
  final _contentController = TextEditingController();
  final _supabaseService = SupabaseService.instance;


  late String _selectedCategory;
  late bool _isPublic;
  bool _saving = false;

  List<Map<String, dynamic>> _hashtagSuggestions = [];
  List<UserModel> _mentionSuggestions = [];
  bool _showSuggestions = false;
  bool _isSearchingTags = false;
  // Which controller last triggered the suggestion (for correct insertion)
  TextEditingController? _activeController;

  // Pre-fetched trending results — shown instantly on first # or @ keystroke.
  List<Map<String, dynamic>> _cachedTrendingHashtags = [];
  List<UserModel> _cachedTrendingUsers = [];
  Timer? _searchDebounceTimer;

  static const List<String> _textCategories = ['Poetry & Ghazal', 'Story'];
  static const List<String> _audioCategories = ['Poetry & Ghazal', 'Story', 'Audio'];

  List<String> get _categories =>
      widget.post.type == 'audio' ? _audioCategories : _textCategories;

  bool get _isAudio => widget.post.type == 'audio';

  @override
  void initState() {
    super.initState();
    _captionController.text = widget.post.caption ?? '';
    _poetryTitleController.text = widget.post.title ?? '';
    _contentController.text = widget.post.content ?? '';
    _selectedCategory = widget.post.category;
    _isPublic = widget.post.isPublic;
    _prefetchSuggestions();
  }

  Future<void> _prefetchSuggestions() async {
    final tags = await _supabaseService.searchHashtags('');
    final users = await _supabaseService.searchUsersForMention('');
    if (mounted) setState(() { _cachedTrendingHashtags = tags; _cachedTrendingUsers = users; });
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _captionController.dispose();
    _poetryTitleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    // Title/caption is optional. Body content is still required for poetry.
    final caption = _captionController.text.trim();
    if (!_isAudio && _contentController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Content cannot be empty.')),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final updates = <String, dynamic>{
        'caption': caption,
        'title': _poetryTitleController.text.trim(),
        'category': _selectedCategory,
        'isPublic': _isPublic,
      };
      if (!_isAudio) {
        updates['content'] = _contentController.text.trim();
      }
      
      // Update hashtags and mentions from caption
      updates['tags'] = _extractHashtags(caption);
      updates['mentions'] = _extractMentions(caption);

      await _supabaseService.updatePost(widget.post.id, updates);
      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Post transformed successfully.')),
        );
      }
    } catch (e) {
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to save changes.')),
      );
    }
  }

  List<String> _extractHashtags(String text) =>
      RegExp(r'#([\p{L}\p{N}_]+)', unicode: true)
          .allMatches(text)
          .map((m) => m.group(1)!.replaceAll(RegExp(r'[._\-]+$'), '').toLowerCase())
          .toSet()
          .toList();

  /// Unicode-aware so legacy Hindi/Urdu usernames are captured too. The
  /// lookup (getUidByUsername) handles '@'-prefix, casing and spaced
  /// usernames via its fallbacks — keep the raw capture here.
  List<String> _extractMentions(String text) =>
      RegExp(r'@([\p{L}\p{N}_.\-]+)', unicode: true)
          .allMatches(text)
          .map((m) => m.group(1)!.replaceAll(RegExp(r'[._\-]+$'), '').toLowerCase())
          .toSet()
          .toList();

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
    return Scaffold(
      backgroundColor: col.bg,
      // Don't let Flutter resize the body — we handle keyboard inset manually
      // so we can float the suggestion overlay just above the keyboard.
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: _saving ? null : () => Navigator.pop(context),
        ),
        title: Text(
          'Edit Post',
          style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 20),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(
                      'Save',
                      style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: AppConstants.inkColor,
                      ),
                    ),
            ),
          ),
        ],
      ),
      body: Stack(
        children: [
          // Scrollable form — bottom padding accounts for keyboard + suggestion panel
          SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 20, 20, keyboardHeight + 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _label('Social Title / Caption'),
                const SizedBox(height: 8),
                TextField(
                  controller: _captionController,
                  enabled: !_saving,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  onChanged: (_) => _checkAutocompleteTrigger(_captionController),
                  style: GoogleFonts.dmSans(fontSize: 15),
                  decoration: _inputDecoration('e.g. My latest poem #poetry @kami'),
                ),
                const SizedBox(height: 20),
                _label('Internal Poetry Title (Optional)'),
                const SizedBox(height: 4),
                Text(
                  'Use # for hashtags, @ to mention',
                  style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _poetryTitleController,
                  enabled: !_saving,
                  onChanged: (_) => _checkAutocompleteTrigger(_poetryTitleController),
                  style: GoogleFonts.playfairDisplay(fontSize: 16, fontWeight: FontWeight.bold),
                  decoration: _inputDecoration('e.g. THE LOST SOUL #ghazal'),
                ),
                if (!_isAudio) ...[
                  const SizedBox(height: 20),
                  _label('Poetry Content'),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _contentController,
                    enabled: !_saving,
                    maxLines: 12,
                    onChanged: (_) => _checkAutocompleteTrigger(_contentController),
                    style: GoogleFonts.dmSans(fontSize: 14, height: 1.7),
                    decoration: _inputDecoration('Write your piece here...'),
                  ),
                ],
                const SizedBox(height: 20),
                _label('Category'),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: _categories.map((cat) {
                    final selected = _selectedCategory == cat;
                    return FilterChip(
                      label: Text(cat),
                      selected: selected,
                      onSelected: _saving ? null : (_) => setState(() => _selectedCategory = cat),
                      labelStyle: GoogleFonts.dmSans(
                        fontSize: 13,
                        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                        color: selected ? Colors.white : AppConstants.mutedColor,
                      ),
                      backgroundColor: col.surface,
                      selectedColor: AppConstants.inkColor,
                      checkmarkColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                        side: BorderSide(color: selected ? AppConstants.inkColor : AppConstants.borderColor),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 20),
                _label('Visibility'),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: col.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppConstants.borderColor),
                  ),
                  child: SwitchListTile.adaptive(
                    title: Text(
                      _isPublic ? 'Public' : 'Private',
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    subtitle: Text(
                      _isPublic ? 'Visible to everyone' : 'Only visible to you',
                      style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.mutedColor),
                    ),
                    value: _isPublic,
                    onChanged: _saving ? null : (v) => setState(() => _isPublic = v),
                    activeTrackColor: AppConstants.inkColor,
                  ),
                ),
                const SizedBox(height: 40),
              ],
            ),
          ),
          // Suggestion overlay — floats above the keyboard, always visible
          if (_showSuggestions)
            Positioned(
              left: 8,
              right: 8,
              bottom: keyboardHeight + 4,
              child: Material(
                elevation: 12,
                borderRadius: BorderRadius.circular(14),
                shadowColor: Colors.black26,
                child: _buildSuggestionsList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSuggestionsList() {
    final itemCount = _isSearchingTags ? _hashtagSuggestions.length : _mentionSuggestions.length;
    if (itemCount == 0) return const SizedBox.shrink();

    return Container(
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: AppColors.of(context).surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppConstants.borderColor),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 16, offset: const Offset(0, 4))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
            child: Text(
              _isSearchingTags ? 'Trending Hashtags' : 'Suggested Users',
              style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.w700, color: AppConstants.mutedColor, letterSpacing: 0.5),
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: itemCount,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (_isSearchingTags) {
                  final tag = _hashtagSuggestions[index];
                  final name = tag['name'] as String? ?? '';
                  final count = (tag['posts_count'] as num?)?.toInt() ?? 0;
                  return ListTile(
                    dense: true,
                    leading: Container(
                      width: 32, height: 32,
                      decoration: BoxDecoration(color: Colors.blue.withValues(alpha: 0.1), shape: BoxShape.circle),
                      child: const Icon(Icons.tag_rounded, size: 16, color: Colors.blue),
                    ),
                    title: Text('#$name', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: Colors.blue)),
                    trailing: Text(count > 0 ? '$count posts' : '', style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.mutedColor)),
                    onTap: () => _addSuggestion(name),
                  );
                } else {
                  final user = _mentionSuggestions[index];
                  return ListTile(
                    dense: true,
                    leading: UserAvatar(name: user.name, imageUrl: user.profileImageUrl, radius: 16),
                    title: Text(user.name, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13)),
                    subtitle: Text(user.formattedUsername, style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor)),
                    onTap: () => _addSuggestion(user.username),
                  );
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  void _checkAutocompleteTrigger(TextEditingController ctrl) {
    final text = ctrl.text;
    final selection = ctrl.selection;
    if (selection.baseOffset <= 0) {
      if (mounted) setState(() { _showSuggestions = false; _activeController = null; });
      return;
    }

    final String textBeforeCursor = text.substring(0, selection.baseOffset);
    final List<String> words = textBeforeCursor.split(RegExp(r'\s+'));
    if (words.isEmpty) return;
    final String lastWord = words.last;

    if (lastWord.startsWith('#')) {
      setState(() {
        _isSearchingTags = true;
        _showSuggestions = true;
        _activeController = ctrl;
        // Show cached trending results immediately so the list appears on the very first keystroke.
        if (_hashtagSuggestions.isEmpty && _cachedTrendingHashtags.isNotEmpty) {
          _hashtagSuggestions = List.from(_cachedTrendingHashtags);
        }
      });
      _debouncedSearch(lastWord);
    } else if (lastWord.startsWith('@')) {
      setState(() {
        _isSearchingTags = false;
        _showSuggestions = true;
        _activeController = ctrl;
        if (_mentionSuggestions.isEmpty && _cachedTrendingUsers.isNotEmpty) {
          _mentionSuggestions = List.from(_cachedTrendingUsers);
        }
      });
      _debouncedSearch(lastWord);
    } else {
      if (mounted) setState(() { _showSuggestions = false; _activeController = null; });
    }
  }

  void _debouncedSearch(String query) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () => _performSearch(query));
  }

  Future<void> _performSearch(String query) async {
    if (_isSearchingTags) {
      final results = await _supabaseService.searchHashtags(query);
      if (mounted) setState(() => _hashtagSuggestions = results);
    } else {
      final results = await _supabaseService.searchUsersForMention(query);
      if (mounted) setState(() => _mentionSuggestions = results);
    }
  }

  void _addSuggestion(String suggestion) {
    final ctrl = _activeController;
    if (ctrl == null) return;
    final text = ctrl.text;
    final selection = ctrl.selection;
    final textBeforeCursor = text.substring(0, selection.baseOffset);
    final words = textBeforeCursor.split(RegExp(r'\s+'));

    final newWords = List<String>.from(words);
    newWords[newWords.length - 1] = "${_isSearchingTags ? "#" : "@"}${suggestion.replaceAll('#', '').replaceAll('@', '')} ";

    final String newTextBeforeCursor = newWords.join(" ");
    final String newFullText = newTextBeforeCursor + text.substring(selection.baseOffset);

    ctrl.value = TextEditingValue(
      text: newFullText,
      selection: TextSelection.collapsed(offset: newTextBeforeCursor.length),
    );

    if (mounted) setState(() { _showSuggestions = false; _activeController = null; });
  }

  Widget _label(String text) => Text(
        text,
        style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w700, color: AppConstants.mutedColor, letterSpacing: 0.5),
      );

  InputDecoration _inputDecoration(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: GoogleFonts.dmSans(color: AppConstants.mutedColor, fontSize: 14),
        filled: true,
        fillColor: AppColors.of(context).surface,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: AppConstants.borderColor)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: AppConstants.borderColor)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppConstants.inkColor, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      );
}
