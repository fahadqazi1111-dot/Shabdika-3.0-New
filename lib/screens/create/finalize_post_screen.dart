import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../widgets/user_avatar.dart';

class FinalizePostScreen extends StatefulWidget {
  final PostModel post;
  final String authorName;
  final String? authorImage;
  final String? authorUsername;

  const FinalizePostScreen({
    super.key,
    required this.post,
    required this.authorName,
    this.authorImage,
    this.authorUsername,
  });

  @override
  State<FinalizePostScreen> createState() => _FinalizePostScreenState();
}

class _FinalizePostScreenState extends State<FinalizePostScreen> {
  final TextEditingController _captionController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _captionFocusNode = FocusNode();
  String _visibility = 'public';
  bool _isPublishing = false;
  // Task 54 — age-restricted content: author opts in, post goes to review.
  bool _ageRestricted = false;
  
  List<Map<String, dynamic>> _matchingChallenges = [];
  String? _selectedChallengeId;

  List<Map<String, dynamic>> _hashtagSuggestions = [];
  List<UserModel> _mentionSuggestions = [];
  bool _showSuggestions = false;
  bool _isSearchingTags = false;

  List<Map<String, dynamic>> _cachedTrendingHashtags = [];
  List<UserModel> _cachedTrendingUsers = [];
  Timer? _searchDebounceTimer;

  @override
  void initState() {
    super.initState();
    _prefetchSuggestions();
    _loadMatchingChallenges();
    // When the caption field gets focus, scroll to top so the suggestion
    // overlay (above the keyboard) is clearly visible.
    _captionFocusNode.addListener(() {
      if (_captionFocusNode.hasFocus) {
        Future.delayed(const Duration(milliseconds: 300), () {
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOut,
            );
          }
        });
      }
    });
  }

  Future<void> _prefetchSuggestions() async {
    final tags = await SupabaseService.instance.searchHashtags('');
    final users = await SupabaseService.instance.searchUsersForMention('');
    if (mounted) setState(() { _cachedTrendingHashtags = tags; _cachedTrendingUsers = users; });
  }

  Future<void> _loadMatchingChallenges() async {
    final challenges = await SupabaseService.instance.getJoinedChallengesByCategory(widget.post.category);
    if (mounted) {
      setState(() {
        _matchingChallenges = challenges;
        if (challenges.isNotEmpty) {
          // Auto-select if there's only one? Or let user choose.
          // For trust, let's auto-select the first one if available.
          _selectedChallengeId = challenges.first['id'];
        }
      });
    }
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _captionController.dispose();
    _scrollController.dispose();
    _captionFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
    return Scaffold(
      backgroundColor: col.bg,
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: Text("Finalize Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: col.text)),
        backgroundColor: col.surface,
        elevation: 0,
        actions: [
          _isPublishing
              ? const Center(child: Padding(padding: EdgeInsets.all(16), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))))
              : TextButton(
                  onPressed: _publish,
                  child: Text("PUBLISH", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
                ),
        ],
      ),
      body: Stack(
        children: [
          // Scrollable form
          SingleChildScrollView(
            controller: _scrollController,
            padding: EdgeInsets.fromLTRB(24, 0, 24, keyboardHeight + 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Preview card — photo/reel posts preview their media;
                // text posts preview the poem body.
                Container(
                  height: 140,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: _parseBgColor(widget.post.backgroundColor),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.all(8),
                  child: (widget.post.type == 'photo' || widget.post.type == 'reel') &&
                          (widget.post.coverImageUrl?.isNotEmpty ?? false)
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Image(
                                image: ImageUtil.getImageProvider(widget.post.coverImageUrl!),
                                fit: BoxFit.cover,
                              ),
                              if (widget.post.type == 'reel')
                                const Center(
                                  child: Icon(Icons.play_circle_fill_rounded,
                                      color: Colors.white70, size: 42),
                                ),
                            ],
                          ),
                        )
                      : Center(
                          child: Text(
                            widget.post.content ?? "",
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.getFont(widget.post.fontStyle ?? 'DM Sans', color: Colors.white, fontSize: 12),
                          ),
                        ),
                ),
                const SizedBox(height: 24),
                Text(
                  widget.post.type == 'reel' ? "Description" : "Caption",
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 4),
                Text(
                  widget.post.type == 'reel'
                      ? "Describe your reel — use # for hashtags, @ to mention"
                      : "Use # for hashtags, @ to mention",
                  style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                const SizedBox(height: 8),
                TextField(
                  controller: _captionController,
                  focusNode: _captionFocusNode,
                  maxLines: null,
                  minLines: widget.post.type == 'reel' ? 3 : 1,
                  keyboardType: TextInputType.multiline,
                  onChanged: (_) => _checkAutocompleteTrigger(),
                  style: GoogleFonts.dmSans(color: col.text),
                  decoration: InputDecoration(
                    hintText: widget.post.type == 'reel'
                        ? "Write your reel description… #hashtags #mentions"
                        : "Add a title, hashtags (#), and mentions (@)...",
                    hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 14),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: col.border)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: AppConstants.goldColor)),
                  ),
                ),
                const SizedBox(height: 20),
                Text("Visibility", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: col.border),
                  ),
                  child: Column(
                    children: [
                      _buildVisibilityOption(id: 'public', icon: Icons.public, title: "Public", subtitle: "Everyone can see this piece"),
                      Divider(height: 1, color: col.border, indent: 56),
                      _buildVisibilityOption(id: 'private', icon: Icons.lock_outline, title: "Private", subtitle: "Only you can see this piece"),
                      Divider(height: 1, color: col.border, indent: 56),
                      _buildVisibilityOption(id: 'draft', icon: Icons.edit_note_rounded, title: "Save as Draft", subtitle: "Keep working on it later"),
                    ],
                  ),
                ),

                const SizedBox(height: 20),
                Text("Age restriction", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16, color: col.text)),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: col.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: _ageRestricted
                          ? AppConstants.goldColor.withOpacity(0.55)
                          : col.border,
                    ),
                  ),
                  child: SwitchListTile(
                    value: _ageRestricted,
                    onChanged: (val) => setState(() => _ageRestricted = val),
                    activeColor: AppConstants.goldColor,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    secondary: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _ageRestricted
                            ? AppConstants.goldColor.withOpacity(0.12)
                            : col.surface,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.no_adult_content_outlined,
                          color: _ageRestricted
                              ? AppConstants.goldColor
                              : col.muted,
                          size: 20),
                    ),
                    title: Text(
                      "Age-restricted content (18+)",
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text),
                    ),
                    subtitle: Text(
                      _ageRestricted
                          ? "Our team will review this post before it goes live — usually within 24 hours"
                          : "Mark mature content — it will be reviewed, then blurred for viewers",
                      style: GoogleFonts.dmSans(fontSize: 11, color: col.muted),
                    ),
                  ),
                ),
                
                if (_matchingChallenges.isNotEmpty && _visibility != 'draft') ...[
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Text("Submit to Challenge", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 16)),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), borderRadius: BorderRadius.circular(4)),
                        child: Text("ACTIVE", style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blue)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  ..._matchingChallenges.map((c) {
                    final id = c['id'] as String;
                    final isSelected = _selectedChallengeId == id;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: isSelected ? Colors.blue.withOpacity(0.03) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: isSelected ? Colors.blue.withOpacity(0.3) : Colors.grey.shade200),
                      ),
                      child: CheckboxListTile(
                        value: isSelected,
                        onChanged: (val) {
                          setState(() => _selectedChallengeId = (val == true) ? id : null);
                        },
                        title: Text(c['title'] ?? 'Challenge', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
                        subtitle: Text("Submit this post to enter the contest", style: GoogleFonts.dmSans(fontSize: 11)),
                        secondary: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), shape: BoxShape.circle),
                          child: const Icon(Icons.emoji_events_rounded, color: Colors.blue, size: 20),
                        ),
                        activeColor: Colors.blue,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      ),
                    );
                  }),
                ],
                const SizedBox(height: 40),
              ],
            ),
          ),

          // Suggestion overlay — floats above the keyboard, never hidden by it.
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

  Color _parseBgColor(String? value) {
    if (value == null || value.isEmpty) return AppConstants.inkColor;
    try {
      final s = value.trim();
      final asInt = int.tryParse(s);
      if (asInt != null) return Color(asInt);
      final hex = s.startsWith('#') ? s : '#$s';
      final parsed = hex.length == 7 ? '0xFF${hex.substring(1)}' : hex.replaceAll('#', '0xFF');
      return Color(int.parse(parsed));
    } catch (_) {
      return AppConstants.inkColor;
    }
  }

  Widget _buildVisibilityOption({required String id, required IconData icon, required String title, required String subtitle}) {
    final isSelected = _visibility == id;
    final col = AppColors.of(context);
    return ListTile(
      onTap: () => setState(() => _visibility = id),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: isSelected ? AppConstants.goldColor.withValues(alpha: 0.1) : col.surface,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: isSelected ? AppConstants.goldColor : col.muted, size: 20),
      ),
      title: Text(title, style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
      subtitle: Text(subtitle, style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
      trailing: isSelected ? const Icon(Icons.check_circle, color: AppConstants.goldColor) : null,
    );
  }

  Widget _buildSuggestionsList() {
    final col = AppColors.of(context);
    final itemCount = _isSearchingTags ? _hashtagSuggestions.length : _mentionSuggestions.length;
    if (itemCount == 0) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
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
              style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.w700, color: col.muted, letterSpacing: 0.5),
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
                    trailing: Text(count > 0 ? '$count posts' : '', style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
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

  void _checkAutocompleteTrigger() {
    final text = _captionController.text;
    final selection = _captionController.selection;
    if (selection.baseOffset <= 0) {
      if (mounted) setState(() => _showSuggestions = false);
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
        if (_hashtagSuggestions.isEmpty && _cachedTrendingHashtags.isNotEmpty) {
          _hashtagSuggestions = List.from(_cachedTrendingHashtags);
        }
      });
      _debouncedSearch(lastWord);
    } else if (lastWord.startsWith('@')) {
      setState(() {
        _isSearchingTags = false;
        _showSuggestions = true;
        if (_mentionSuggestions.isEmpty && _cachedTrendingUsers.isNotEmpty) {
          _mentionSuggestions = List.from(_cachedTrendingUsers);
        }
      });
      _debouncedSearch(lastWord);
    } else {
      setState(() => _showSuggestions = false);
    }
  }

  void _debouncedSearch(String query) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () => _performSearch(query));
  }

  Future<void> _performSearch(String query) async {
    if (_isSearchingTags) {
      final results = await SupabaseService.instance.searchHashtags(query);
      if (mounted) setState(() => _hashtagSuggestions = results);
    } else {
      final results = await SupabaseService.instance.searchUsersForMention(query);
      if (mounted) setState(() => _mentionSuggestions = results);
    }
  }

  void _addSuggestion(String suggestion) {
    final text = _captionController.text;
    final selection = _captionController.selection;
    final textBeforeCursor = text.substring(0, selection.baseOffset);
    final words = textBeforeCursor.split(RegExp(r'\s+'));

    final newWords = List<String>.from(words);
    newWords[newWords.length - 1] = "${_isSearchingTags ? "#" : "@"}${suggestion.replaceAll('#', '').replaceAll('@', '')} ";

    final String newTextBeforeCursor = newWords.join(" ");
    final String newFullText = newTextBeforeCursor + text.substring(selection.baseOffset);

    _captionController.value = TextEditingValue(
      text: newFullText,
      selection: TextSelection.collapsed(offset: newTextBeforeCursor.length),
    );

    setState(() => _showSuggestions = false);
  }

  List<String> _extractHashtags(String text) =>
      RegExp(r'#(\w+)').allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();

  List<String> _extractMentions(String text) =>
      RegExp(r'@(\w+)').allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();

  Future<void> _publish() async {
    // Title/caption is optional — empty is fine.
    final caption = _captionController.text.trim();
    final tags = _extractHashtags(caption);
    final mentions = _extractMentions(caption);

    if (tags.length > 10 || mentions.length > 10) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Maximum 10 hashtags and 10 mentions allowed.")));
      return;
    }

    setState(() => _isPublishing = true);

    final finalPost = widget.post.copyWith(
      caption: caption,
      tags: tags,
      mentions: mentions,
      isPublic: _visibility == 'public',
      status: _visibility == 'draft' ? 'draft' : 'published',
      challengeId: _visibility == 'draft' ? null : _selectedChallengeId,
      // Task 54 — age-restricted posts enter the review queue when published.
      ageRestricted: _ageRestricted,
      reviewStatus: (_ageRestricted && _visibility != 'draft') ? 'pending' : null,
    );

    Navigator.pop(context, finalPost);
  }
}
