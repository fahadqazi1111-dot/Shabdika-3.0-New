import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/post_model.dart';
import '../../models/user_model.dart';
import '../../services/chat_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';

/// Task 46 — Instagram-style "Send in Message" picker. Lists your FOLLOWERS +
/// FOLLOWING (deduped, blocked users already filtered by the service streams),
/// lets you multi-select people, and delivers the post as a rich DM card.
///
/// People you already have an ACTIVE conversation with get the post via
/// sendDm; everyone else gets a DM request whose intro carries the post link
/// (delivered the moment they accept — same rule the rest of the app uses).
class ShareTargetPickerScreen extends StatefulWidget {
  final PostModel post;
  final String postUrl;

  const ShareTargetPickerScreen({
    super.key,
    required this.post,
    required this.postUrl,
  });

  @override
  State<ShareTargetPickerScreen> createState() =>
      _ShareTargetPickerScreenState();
}

class _ShareTargetPickerScreenState extends State<ShareTargetPickerScreen> {
  final ChatService _chat = ChatService.instance;
  final SupabaseService _svc = SupabaseService.instance;
  final TextEditingController _searchController = TextEditingController();

  List<UserModel> _people = [];
  Map<String, DmConversation> _convosByUid = {};
  bool _loading = true;
  bool _sending = false;
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    _loadPeople();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPeople() async {
    final uid = _svc.currentUid;
    if (uid == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final results = await Future.wait<List<UserModel>>([
        _svc.getFollowersStream(uid).first,
        _svc.getFollowingStream(uid).first,
      ]);
      final merged = <String, UserModel>{};
      for (final u in results[1]) {
        merged[u.uid] = u; // following first (most likely share targets)
      }
      for (final u in results[0]) {
        merged.putIfAbsent(u.uid, () => u);
      }
      final convos = await _chat.getConversations();
      if (!mounted) return;
      setState(() {
        _people = merged.values.toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
        _convosByUid = {for (final c in convos) c.otherUid: c};
        _loading = false;
      });
    } catch (e) {
      debugPrint('ShareTargetPicker load: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  List<UserModel> get _filtered {
    final q = _searchController.text.trim().toLowerCase();
    if (q.isEmpty) return _people;
    return _people
        .where(
          (u) =>
              u.name.toLowerCase().contains(q) ||
              u.username.toLowerCase().contains(q),
        )
        .toList();
  }

  Future<void> _send() async {
    if (_selected.isEmpty || _sending) return;
    setState(() => _sending = true);
    final targetId = widget.post.originalPostId ?? widget.post.id;
    int sent = 0;
    int requested = 0;
    int failed = 0;
    for (final uid in _selected) {
      try {
        final convo = _convosByUid[uid];
        if (convo != null && convo.isActive) {
          await _chat.sendDm(convo.id, widget.postUrl);
          sent++;
        } else {
          await _chat.requestDm(uid, intro: widget.postUrl);
          requested++;
        }
        SupabaseService.instance.incrementShareCount(targetId);
      } catch (e) {
        debugPrint('ShareTargetPicker send to $uid: $e');
        failed++;
      }
    }
    if (!mounted) return;
    Navigator.pop(context, failed == 0);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failed == 0
              ? (sent > 0 && requested > 0
                    ? 'Shared with $sent and request sent to $requested 💌'
                    : sent > 0
                    ? 'Post shared with $sent ${sent == 1 ? 'person' : 'people'} 💌'
                    : 'Request sent to $requested ${requested == 1 ? 'person' : 'people'} 💌')
              : 'Shared, but $failed could not be delivered. Try again.',
          style: GoogleFonts.dmSans(),
        ),
        backgroundColor: failed == 0 ? AppConstants.inkColor : Colors.red,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        title: Text(
          'Send in Message',
          style: GoogleFonts.dmSans(
            fontWeight: FontWeight.bold,
            fontSize: 17,
            color: col.text,
          ),
        ),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: col.ink),
          onPressed: () => Navigator.pop(context, false),
        ),
      ),
      body: Column(
        children: [
          // Search
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              style: GoogleFonts.dmSans(color: col.text),
              decoration: InputDecoration(
                hintText: 'Search followers & following…',
                hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 14),
                prefixIcon: Icon(Icons.search_rounded, color: col.muted),
                isDense: true,
                filled: true,
                fillColor: col.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: col.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: col.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: AppConstants.goldColor),
                ),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppConstants.inkColor,
                    ),
                  )
                : _filtered.isEmpty
                ? Center(
                    child: Text(
                      'No people found.\nFollow someone or share via WhatsApp / X below!',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        color: col.muted,
                        height: 1.6,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 96),
                    itemCount: _filtered.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: col.border, indent: 72),
                    itemBuilder: (context, i) {
                      final user = _filtered[i];
                      final isSel = _selected.contains(user.uid);
                      final convo = _convosByUid[user.uid];
                      final hasChat = convo != null && convo.isActive;
                      return ListTile(
                        onTap: () {
                          setState(() {
                            if (isSel) {
                              _selected.remove(user.uid);
                            } else {
                              _selected.add(user.uid);
                            }
                          });
                          HapticFeedback.selectionClick();
                        },
                        leading: Stack(
                          children: [
                            UserAvatar(
                              name: user.name,
                              imageUrl: user.profileImageUrl,
                              radius: 22,
                            ),
                            if (hasChat)
                              Positioned(
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  width: 14,
                                  height: 14,
                                  decoration: BoxDecoration(
                                    color: AppConstants.goldColor,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: col.bg,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        title: Text(
                          user.name,
                          style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold,
                            fontSize: 14.5,
                            color: col.text,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          hasChat ? 'Active chat' : 'Will send as request',
                          style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            color: hasChat ? AppConstants.goldColor : col.muted,
                          ),
                        ),
                        trailing: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isSel
                                ? AppConstants.inkColor
                                : Colors.transparent,
                            border: Border.all(
                              color: isSel ? AppConstants.inkColor : col.border,
                              width: 2,
                            ),
                          ),
                          child: isSel
                              ? const Icon(
                                  Icons.check_rounded,
                                  size: 15,
                                  color: Colors.white,
                                )
                              : null,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
          decoration: BoxDecoration(
            color: col.surface,
            border: Border(top: BorderSide(color: col.border)),
          ),
          child: ElevatedButton(
            onPressed: _selected.isEmpty || _sending ? null : _send,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.inkColor,
              foregroundColor: Colors.white,
              disabledBackgroundColor: AppConstants.inkColor.withValues(
                alpha: 0.35,
              ),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              minimumSize: const Size.fromHeight(48),
            ),
            child: _sending
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(
                    _selected.isEmpty
                        ? 'Select people'
                        : 'Send to ${_selected.length} ${_selected.length == 1 ? 'person' : 'people'}',
                    style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
