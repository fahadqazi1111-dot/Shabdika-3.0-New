// ignore_for_file: deprecated_member_use, unused_import

import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:audio_video_progress_bar/audio_video_progress_bar.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import '../../utils/transliteration_util.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import '../../models/post_model.dart';
import '../../models/user_model.dart';
import 'package:image_picker/image_picker.dart';

class AudioPublishScreen extends StatefulWidget {
  final String audioPath;
  const AudioPublishScreen({super.key, required this.audioPath});

  @override
  State<AudioPublishScreen> createState() => _AudioPublishScreenState();
}

class _AudioPublishScreenState extends State<AudioPublishScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final AuthService _authService = AuthService.instance;
  final ImagePicker _imagePicker = ImagePicker();

  // Use audioplayers (not just_audio) so it doesn't conflict with just_audio_background
  final ap.AudioPlayer _previewPlayer = ap.AudioPlayer();

  late TextEditingController _captionController;
  String? _coverImagePath;
  bool _isPublic = true;
  bool _isHindiMode = false;
  bool _isProcessing = false;
  String _uploadStatus = "Preparing soulful piece...";
  String _authorName = "Soulful Voice";
  String? _authorImage;
  String? _authorUsername;
  bool _authorIsVerified = false;
  bool _authorIsAdmin = false;
  int? _audioDurationSeconds;

  List<Map<String, dynamic>> _hashtagSuggestions = [];
  List<UserModel> _mentionSuggestions = [];
  bool _showSuggestions = false;
  bool _isSearchingTags = false;

  final List<String> _categories = AppConstants.categories;
  late String _selectedCategory;
  
  List<Map<String, dynamic>> _matchingChallenges = [];
  String? _selectedChallengeId;

  @override
  void initState() {
    super.initState();
    _captionController = TextEditingController();
    _selectedCategory = _categories.isNotEmpty ? _categories.first : 'Audio';
    _loadAuthorInfo();
    _initPreviewPlayer();
    _loadMatchingChallenges();
  }

  Future<void> _loadMatchingChallenges() async {
    final challenges = await _supabaseService.getJoinedChallengesByCategory(_selectedCategory);
    if (mounted) {
      setState(() {
        _matchingChallenges = challenges;
        // Auto-select if there's only one
        if (challenges.isNotEmpty) {
          _selectedChallengeId = challenges.first['id'];
        } else {
          _selectedChallengeId = null;
        }
      });
    }
  }

  Future<void> _initPreviewPlayer() async {
    try {
      await _previewPlayer.setSource(ap.DeviceFileSource(widget.audioPath));
      final dur = await _previewPlayer.getDuration();
      if (mounted) {
        setState(() => _audioDurationSeconds = (dur != null && dur.inSeconds > 0) ? dur.inSeconds : 0);
      }
    } catch (e) {
      debugPrint('Preview init error: $e');
      if (mounted) setState(() => _audioDurationSeconds = 0);
    }
  }

  Future<void> _loadAuthorInfo() async {
    final uid = _authService.currentUid;
    if (uid == null) return;
    try {
      final profile = await _supabaseService.getUserProfile(uid);
      if (profile != null && mounted) {
        setState(() {
          _authorName = profile.name.isNotEmpty ? profile.name : "Soulful Voice";
          _authorImage = profile.profileImageUrl;
          _authorUsername = profile.username.isNotEmpty ? profile.username : null;
          _authorIsVerified = profile.isVerified;
          _authorIsAdmin = profile.role == 'admin';
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _captionController.dispose();
    _previewPlayer.dispose();
    super.dispose();
  }

  void _onCaptionChanged(String val) {
    _checkAutocompleteTrigger();
    if (_isHindiMode) {
      final text = _captionController.text;
      final selection = _captionController.selection;

      if (selection.baseOffset <= 0) return;

      int start = selection.baseOffset - 1;
      while (start > 0 && !RegExp(r'\s').hasMatch(text[start - 1])) {
        start--;
      }

      int end = selection.baseOffset;
      while (end < text.length && !RegExp(r'\s').hasMatch(text[end])) {
        end++;
      }

      final word = text.substring(start, end);

      if (RegExp(r'[a-zA-Z]').hasMatch(word)) {
        final converted = TransliterationUtil.englishToHindi(word);
        if (converted != word) {
          final newText = text.replaceRange(start, end, converted);
          _captionController.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(offset: start + converted.length),
          );
        }
      }
    }
  }

  Future<void> _pickCoverImage() async {
    final XFile? image = await _imagePicker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1080,
      maxHeight: 1080,
      imageQuality: 85,
    );
    if (image != null) {
      setState(() => _coverImagePath = image.path);
    }
  }

  Future<void> _handlePublish(String status) async {
    final uid = _authService.currentUid;
    if (uid == null) return;

    if (_audioDurationSeconds != null && _audioDurationSeconds! > 7 * 60) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Audio too long. Maximum allowed is 7 minutes."), duration: Duration(seconds: 4)),
      );
      return;
    }

    // Release file handle before upload
    await _previewPlayer.stop();

    setState(() {
      _isProcessing = true;
      _uploadStatus = status == 'draft' ? "Saving draft..." : "Publishing to the cloud...";
    });

    try {
      final audioFile = File(widget.audioPath);
      final audioBytes = await audioFile.length();
      const maxBytes = 75 * 1024 * 1024;
      if (audioBytes > maxBytes) {
        if (!mounted) return;
        setState(() => _isProcessing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Audio file too large (max 75 MB)."), duration: Duration(seconds: 4)),
        );
        return;
      }

      final String audioUrl = await _supabaseService.uploadMedia(
        file: audioFile,
        path: 'audio',
        bucket: 'post_media',
        onStatus: (msg) { if (mounted) setState(() => _uploadStatus = "Audio: $msg"); },
      );

      String? coverUrl;
      if (_coverImagePath != null) {
        coverUrl = await _supabaseService.uploadMedia(
          file: File(_coverImagePath!),
          path: 'covers',
          bucket: 'post_media',
          onStatus: (msg) { if (mounted) setState(() => _uploadStatus = "Cover: $msg"); },
        );
      }

      // Title/caption is optional — users can post audio with no caption.
      final caption = _captionController.text.trim();
      final tags = _extractHashtags(caption);
      final mentions = _extractMentions(caption);

      setState(() => _uploadStatus = "Finalizing...");
      final post = PostModel(
        id: '',
        authorUid: uid,
        authorName: _authorName,
        authorUsername: _authorUsername ?? _authService.currentEmail?.split('@').first,
        authorImage: _authorImage,
        type: 'audio',
        audioUrl: audioUrl,
        title: caption,
        caption: caption,
        tags: tags,
        mentions: mentions,
        category: _selectedCategory,
        coverImageUrl: coverUrl,
        status: status,
        isPublic: _isPublic,
        createdAt: DateTime.now(),
        audioDurationSeconds: _audioDurationSeconds,
        authorIsVerified: _authorIsVerified,
        authorIsAdmin: _authorIsAdmin,
        challengeId: status == 'draft' ? null : _selectedChallengeId,
      );

      if (status == 'draft') {
        await _supabaseService.saveDraft(post);
      } else {
        await _supabaseService.createPost(post);
      }

      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessing = false);
      final msg = e.toString().replaceAll('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 5), behavior: SnackBarBehavior.floating, backgroundColor: Colors.red.shade700),
      );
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
          onPressed: () => Navigator.pop(context, false),
        ),
        title: Text("PUBLISH AUDIO", style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, letterSpacing: 2, color: col.text)),
        centerTitle: true,
      ),
      body: _isProcessing
        ? _buildProcessingUI()
        : SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHeader(),
                const SizedBox(height: 24),
                _buildPreviewPlayer(),
                const SizedBox(height: 24),
                _buildCaptionField(),
                if (_showSuggestions) ...[
                  const SizedBox(height: 8),
                  _buildSuggestionsList(),
                ],
                const SizedBox(height: 24),
                _buildCategorySelector(),
                const SizedBox(height: 24),
                _buildPrivacyToggle(),
                const SizedBox(height: 24),
                if (_matchingChallenges.isNotEmpty) ...[
                  Row(
                    children: [
                      Text("SUBMIT TO CHALLENGE", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1, color: col.muted)),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: Colors.blue.withOpacity(0.1), borderRadius: BorderRadius.circular(4)),
                        child: Text("ACTIVE", style: GoogleFonts.dmSans(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.blue)),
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
                        color: isSelected ? Colors.blue.withValues(alpha: 0.06) : col.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: isSelected ? Colors.blue.withValues(alpha: 0.3) : col.border),
                      ),
                      child: CheckboxListTile(
                        value: isSelected,
                        onChanged: (val) {
                          setState(() => _selectedChallengeId = (val == true) ? id : null);
                        },
                        title: Text(c['title'] ?? 'Challenge', style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
                        subtitle: Text("Enter this recording into the contest", style: GoogleFonts.dmSans(fontSize: 11)),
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
                  const SizedBox(height: 24),
                ],
                _buildActionButtons(),
              ],
            ),
          ),
    );
  }

  Widget _buildProcessingUI() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(color: AppConstants.goldColor),
          const SizedBox(height: 24),
          Text(_uploadStatus, style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.of(context).muted)),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return GestureDetector(
      onTap: _pickCoverImage,
      child: AspectRatio(
        aspectRatio: 1.5,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.of(context).card,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.1)),
            image: _coverImagePath != null
              ? DecorationImage(image: FileImage(File(_coverImagePath!)), fit: BoxFit.cover)
              : null,
          ),
          child: _coverImagePath == null
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.add_photo_alternate_outlined, size: 48, color: AppConstants.goldColor),
                  const SizedBox(height: 12),
                  Text("Add Cover Image", style: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.goldColor, fontWeight: FontWeight.bold)),
                ],
              )
            : Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: CircleAvatar(
                    backgroundColor: AppColors.of(context).surface,
                    radius: 18,
                    child: IconButton(
                      icon: const Icon(Icons.edit, size: 16, color: AppConstants.goldColor),
                      onPressed: _pickCoverImage,
                    ),
                  ),
                ),
              ),
        ),
      ),
    );
  }

  Widget _buildPreviewPlayer() {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.headphones, color: AppConstants.goldColor, size: 16),
              const SizedBox(width: 8),
              Text("PREVIEW RECORDING", style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1, color: col.muted)),
            ],
          ),
          const SizedBox(height: 12),
          // Show spinner until source is loaded (_audioDurationSeconds set)
          if (_audioDurationSeconds == null)
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: CircularProgressIndicator(color: AppConstants.goldColor, strokeWidth: 2),
              ),
            )
          else
            StreamBuilder<ap.PlayerState>(
              stream: _previewPlayer.onPlayerStateChanged,
              builder: (context, stateSnap) {
                final state = stateSnap.data ?? ap.PlayerState.stopped;
                final playing = state == ap.PlayerState.playing;
                final completed = state == ap.PlayerState.completed;

                return StreamBuilder<Duration>(
                  stream: _previewPlayer.onPositionChanged,
                  builder: (context, posSnap) {
                    final position = posSnap.data ?? Duration.zero;
                    final total = _audioDurationSeconds! > 0
                        ? Duration(seconds: _audioDurationSeconds!)
                        : Duration.zero;

                    return Column(
                      children: [
                        ProgressBar(
                          progress: position,
                          total: total,
                          onSeek: (d) => _previewPlayer.seek(d),
                          baseBarColor: AppConstants.goldColor.withOpacity(0.1),
                          progressBarColor: AppConstants.goldColor,
                          thumbColor: AppConstants.goldColor,
                          thumbRadius: 5,
                          timeLabelTextStyle: GoogleFonts.dmSans(fontSize: 10, color: col.muted),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              icon: Icon(Icons.replay_10, color: col.ink),
                              onPressed: () => _previewPlayer.seek(Duration(
                                milliseconds: (position.inMilliseconds - 10000).clamp(0, position.inMilliseconds),
                              )),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () async {
                                if (completed) {
                                  await _previewPlayer.play(ap.DeviceFileSource(widget.audioPath));
                                } else if (playing) {
                                  await _previewPlayer.pause();
                                } else {
                                  await _previewPlayer.resume();
                                }
                              },
                              child: Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(color: col.ink, shape: BoxShape.circle),
                                child: Icon(
                                  completed ? Icons.replay_rounded : playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 30,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              icon: Icon(Icons.forward_10, color: col.ink),
                              onPressed: () => _previewPlayer.seek(Duration(
                                milliseconds: (position.inMilliseconds + 10000).clamp(0, total.inMilliseconds),
                              )),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCaptionField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("TITLE & CAPTION", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1, color: AppColors.of(context).muted)),
            Row(
              children: [
                Text("HINDI MODE", style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: _isHindiMode ? AppConstants.goldColor : AppColors.of(context).muted)),
                Transform.scale(
                  scale: 0.7,
                  child: Switch(
                    value: _isHindiMode,
                    onChanged: (v) => setState(() => _isHindiMode = v),
                    activeColor: AppConstants.goldColor,
                  ),
                ),
              ],
            ),
          ],
        ),
        TextField(
          controller: _captionController,
          onChanged: _onCaptionChanged,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          style: GoogleFonts.dmSans(fontSize: 18, fontWeight: FontWeight.bold),
          decoration: InputDecoration(
            hintText: "Enter title, hashtags (#) and mentions (@)...",
            hintStyle: GoogleFonts.dmSans(color: AppColors.of(context).muted, fontSize: 16),
            border: InputBorder.none,
            filled: false,
          ),
        ),
        const Divider(),
      ],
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
        border: Border.all(color: AppConstants.goldColor.withValues(alpha: 0.2)),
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
              style: GoogleFonts.dmSans(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.of(context).muted, letterSpacing: 0.5),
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
      setState(() { _isSearchingTags = true; _showSuggestions = true; });
      _performSearch(lastWord);
    } else if (lastWord.startsWith('@')) {
      setState(() { _isSearchingTags = false; _showSuggestions = true; });
      _performSearch(lastWord);
    } else {
      if (mounted) setState(() => _showSuggestions = false);
    }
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
    
    if (mounted) setState(() => _showSuggestions = false);
  }

  List<String> _extractHashtags(String text) =>
      RegExp(r'#(\w+)').allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();

  List<String> _extractMentions(String text) =>
      RegExp(r'@(\w+)').allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet().toList();

  Widget _buildCategorySelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text("CATEGORY", style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1, color: AppColors.of(context).muted)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: _categories.map((cat) {
            final isSelected = _selectedCategory == cat;
            return FilterChip(
              selected: isSelected,
              label: Text(cat),
              onSelected: (val) {
                setState(() => _selectedCategory = cat);
                _loadMatchingChallenges();
              },
              selectedColor: AppConstants.goldColor.withValues(alpha: 0.1),
              labelStyle: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: isSelected ? AppConstants.goldColor : AppColors.of(context).muted),
              side: BorderSide(color: isSelected ? AppConstants.goldColor : AppColors.of(context).border),
              backgroundColor: AppColors.of(context).surface,
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildPrivacyToggle() {
    final col = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(_isPublic ? Icons.public : Icons.lock_outline, color: AppConstants.goldColor),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_isPublic ? "Public Post" : "Private Post", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14, color: col.text)),
                Text(_isPublic ? "Visible to everyone" : "Only you can see this", style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
              ],
            ),
          ),
          Switch(value: _isPublic, onChanged: (v) => setState(() => _isPublic = v), activeColor: AppConstants.goldColor),
        ],
      ),
    );
  }

  Widget _buildActionButtons() {
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: () => _handlePublish('published'),
            style: ElevatedButton.styleFrom(backgroundColor: AppConstants.inkColor, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
            child: Text("PUBLISH NOW", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, letterSpacing: 1, color: Colors.white)),
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: OutlinedButton(
            onPressed: () => _handlePublish('draft'),
            style: OutlinedButton.styleFrom(side: const BorderSide(color: AppConstants.goldColor), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
            child: Text("SAVE AS DRAFT", style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, color: AppConstants.goldColor)),
          ),
        ),
      ],
    );
  }
}
