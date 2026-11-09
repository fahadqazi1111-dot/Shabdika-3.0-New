import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/bgm_mixer_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_font_controller.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../widgets/user_avatar.dart';
import '../../data/bgm_catalog.dart'; // Task 60: select audio on finalize reel
import 'reel_sound_picker_sheet.dart'; // Task 60: all users' reel audios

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

  // Task 60 — per-post caption font (the profile-wide "Font" pill was
  // removed; the choice now lives here where the text is actually written).
  late String _captionFont = widget.post.fontStyle ?? 'DM Sans';

  // Task 60 — "Select audio" on the finalize reel: any user's reel audio
  // from the sounds library can be attached here.
  BgmSelection? _audio;
  String? _appliedSoundId; // sound already baked into the uploaded video
  bool _processingAudio = false;
  String _audioPhase = '';
  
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
    _initAudioSelection();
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

  /// Task 60 — if the reel already carries a sound (picked inside the reel
  /// studio), show it as the current selection on the finalize screen too.
  Future<void> _initAudioSelection() async {
    final sid = widget.post.soundId;
    if (sid == null || sid.isEmpty) return;
    _appliedSoundId = sid;
    try {
      final sound = await SupabaseService.instance.getSoundById(sid);
      if (!mounted || sound == null) return;
      setState(() {
        _audio = BgmSelection(
          title: sound.title,
          url: sound.audioUrl,
          durationSec: sound.durationSeconds,
          voiceVolume: 1.0,
          musicVolume: 0.35,
          isCustom: false,
          soundId: sound.id,
        );
      });
    } catch (_) {
      // sound row vanished — the row still shows the default subtitle
    }
  }

  Future<void> _openAudioPicker() async {
    final sel = await showModalBottomSheet<BgmSelection>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ReelSoundPickerSheet(initial: _audio),
    );
    if (sel != null && mounted) setState(() => _audio = sel);
  }

  Future<void> _openCaptionFontPicker() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CaptionFontPickerSheet(current: _captionFont, previewText: _captionController.text),
    );
    if (picked != null && mounted) setState(() => _captionFont = picked);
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
                  style: AppFontController.resolveFont(_captionFont, color: col.text, fontSize: 14.5),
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
                // Task 60 — per-post font style for the caption/description.
                _buildFontStyleRow(col),
                // Task 60 — "Select audio" on the finalize reel: attach any
                // user's reel audio from the sounds library.
                if (widget.post.type == 'reel') ...[
                  const SizedBox(height: 12),
                  _buildAudioRow(col),
                ],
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

  /// Task 60 — per-post caption font row (Instagram-style).
  Widget _buildFontStyleRow(AppColors col) {
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: ListTile(
        onTap: _openCaptionFontPicker,
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppConstants.goldColor.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.font_download_rounded,
              color: AppConstants.goldColor, size: 20),
        ),
        title: Text('Font style', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
        subtitle: Text(
          _captionFont,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppFontController.resolveFont(_captionFont, color: col.muted, fontSize: 12),
        ),
        trailing: const Icon(Icons.chevron_right_rounded, color: AppConstants.mutedColor),
      ),
    );
  }

  /// Task 60 — "Select audio" row for reels: shows the current audio and
  /// opens the sounds library (every user's reel audio is listed there).
  Widget _buildAudioRow(AppColors col) {
    final hasAudio = _audio != null;
    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hasAudio ? AppConstants.goldColor.withValues(alpha: 0.55) : col.border,
        ),
      ),
      child: ListTile(
        onTap: _processingAudio ? null : _openAudioPicker,
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: hasAudio
                ? AppConstants.goldColor.withValues(alpha: 0.12)
                : col.surface,
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.music_note_rounded,
              color: hasAudio ? AppConstants.goldColor : col.muted, size: 20),
        ),
        title: Text('Select audio', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
        subtitle: Text(
          hasAudio ? _audio!.title : 'Pick from every user’s reel audios',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(fontSize: 12, color: col.muted),
        ),
        trailing: _processingAudio
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : hasAudio
                ? IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Remove audio',
                    onPressed: () => setState(() => _audio = null),
                    icon: const Icon(Icons.close_rounded, size: 18, color: AppConstants.mutedColor),
                  )
                : const Icon(Icons.chevron_right_rounded, color: AppConstants.mutedColor),
      ),
    );
  }

  /// Task 60 — non-blocking busy overlay while audio is mixed + re-uploaded.
  void _showAudioBusy() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
            decoration: BoxDecoration(
              color: AppConstants.inkColor,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                const SizedBox(height: 14),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  child: Text(
                    _audioPhase,
                    key: ValueKey(_audioPhase),
                    style: GoogleFonts.dmSans(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Task 60 — when the finalize audio differs from the sound baked into the
  /// uploaded reel, mix the chosen audio over the pre-mix file and re-upload.
  Future<PostModel> _applyAudioSelection(PostModel post) async {
    final newSoundId = _audio?.soundId;
    if (newSoundId == _appliedSoundId) return post; // nothing changed

    final preMix = post.localVideoPath;
    final canRemix = _audio != null &&
        preMix != null && preMix.isNotEmpty &&
        File(preMix).existsSync();

    if (!canRemix) {
      // No clean pre-mix file (or audio removed): tag-only change. The
      // already-uploaded video keeps its baked audio; the library/attribution
      // still follows the selected sound.
      return post.copyWith(soundId: newSoundId);
    }

    if (!mounted) return post;
    setState(() {
      _processingAudio = true;
      _audioPhase = 'Mixing audio…';
    });
    _showAudioBusy();

    try {
      final mixedPath = await BgmMixerService().mixReelAudio(
        videoPath: preMix,
        selection: _audio!,
        videoDurationSec: post.videoDurationSeconds ?? 0,
      );
      if (mixedPath == null || !File(mixedPath).existsSync()) {
        // Mixing failed — publish with the tagged sound, original audio.
        return post.copyWith(soundId: newSoundId);
      }
      if (!mounted) return post;
      setState(() => _audioPhase = 'Uploading reel…');
      final newUrl = await SupabaseService.instance.uploadMedia(
        file: File(mixedPath),
        path: 'reels',
        bucket: 'post_media',
      );
      return post.copyWith(videoUrl: newUrl, soundId: newSoundId);
    } catch (e) {
      debugPrint('FinalizePost audio mix/upload: $e');
      return post.copyWith(soundId: newSoundId);
    } finally {
      if (mounted) setState(() => _processingAudio = false);
      if (Navigator.of(context).canPop()) Navigator.of(context).pop(); // busy dialog
    }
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

    PostModel finalPost = widget.post.copyWith(
      caption: caption,
      tags: tags,
      mentions: mentions,
      isPublic: _visibility == 'public',
      status: _visibility == 'draft' ? 'draft' : 'published',
      challengeId: _visibility == 'draft' ? null : _selectedChallengeId,
      // Task 54 — age-restricted posts enter the review queue when published.
      ageRestricted: _ageRestricted,
      reviewStatus: (_ageRestricted && _visibility != 'draft') ? 'pending' : null,
      // Task 60 — per-post caption/description font.
      fontStyle: _captionFont,
    );

    // Task 60 — honor a changed audio selection before leaving the screen.
    if (_visibility != 'draft' && widget.post.type == 'reel') {
      try {
        finalPost = await _applyAudioSelection(finalPost);
      } catch (e) {
        debugPrint('FinalizePost _applyAudioSelection: $e');
      }
    }

    if (!mounted) return;
    Navigator.pop(context, finalPost);
  }
}

/// Task 60 — per-post font picker for the caption/description. Unlike the
/// old app-wide picker, choosing here only affects THIS post's text.
class _CaptionFontPickerSheet extends StatelessWidget {
  final String current;
  final String previewText;
  const _CaptionFontPickerSheet({required this.current, required this.previewText});

  String get _sample {
    final t = previewText.trim();
    if (t.isNotEmpty) return t.length > 48 ? '${t.substring(0, 48)}…' : t;
    return 'Likhein apna dil se…';
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.72,
      ),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text("Font style",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(
                  "Pick how your caption or description looks",
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              itemCount: AppFontController.availableFonts.length,
              itemBuilder: (context, i) {
                final fontName = AppFontController.availableFonts[i];
                final selected = current == fontName;
                return GestureDetector(
                  onTap: () => Navigator.pop(context, fontName),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? AppConstants.goldColor.withValues(alpha: 0.08)
                          : col.card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? AppConstants.goldColor.withValues(alpha: 0.6)
                            : col.border,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                fontName,
                                style: GoogleFonts.dmSans(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.4,
                                  color: selected
                                      ? AppConstants.goldColor
                                      : col.subtext,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _sample,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppFontController.resolveFont(
                                  fontName,
                                  fontSize: 15,
                                  color: col.text,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (selected)
                          const Icon(Icons.check_circle_rounded,
                              color: AppConstants.goldColor, size: 20),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
