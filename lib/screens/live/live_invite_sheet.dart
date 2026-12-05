// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE co-host invite sheet
//
// Main-host tool: search people by name or @username and invite them onto
// the 4-seat live stage directly. Server RPC enforces capacity + duplicates.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../services/live_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';

class LiveInviteSheet extends StatefulWidget {
  final String sessionId;
  final Set<String> existingHostUids;

  const LiveInviteSheet({
    super.key,
    required this.sessionId,
    required this.existingHostUids,
  });

  @override
  State<LiveInviteSheet> createState() => _LiveInviteSheetState();
}

class _LiveInviteSheetState extends State<LiveInviteSheet> {
  final TextEditingController _ctrl = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>>? _results;
  final Set<String> _invited = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onChanged);
  }

  void _onChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 260), _search);
  }

  Future<void> _search() async {
    final q = _ctrl.text.trim();
    if (q.isEmpty) {
      setState(() => _results = null);
      return;
    }
    final rows = await LiveService.instance.searchUsers(q, limit: 24);
    if (!mounted) return;
    setState(() {
      _results = rows
          .where((r) => r['uid'] != null)
          .where((r) => !widget.existingHostUids.contains(r['uid'].toString()))
          .toList();
    });
  }

  Future<void> _invite(Map<String, dynamic> user) async {
    final uid = user['uid'].toString();
    if (_busy || _invited.contains(uid)) return;
    setState(() => _busy = true);
    try {
      await LiveService.instance.inviteHost(widget.sessionId, uid);
      if (mounted) {
        setState(() {
          _invited.add(uid);
          _busy = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Invite sent to ${_nameOf(user)}'),
          backgroundColor: AppConstants.inkColor,
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.redAccent,
        ));
      }
    }
  }

  String _nameOf(Map<String, dynamic> user) {
    final name = (user['display_name'] ?? user['name'] ?? 'Writer').toString();
    final username = user['username']?.toString();
    return username != null && username.isNotEmpty ? name : name;
  }

  String? _imageOf(Map<String, dynamic> user) =>
      (user['photo_url'] ?? user['profile_image_url'])?.toString();

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.72),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Text('Invite a co-host',
                style: GoogleFonts.dmSans(
                    fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('Search by name or @username — up to 4 hosts go live together',
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: col.muted)),
            Padding(
              padding: const EdgeInsets.all(14),
              child: TextField(
                controller: _ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'Name or @username',
                  prefixIcon:
                      Icon(Icons.search_rounded, size: 20, color: col.muted),
                  filled: true,
                  fillColor: col.inputFill,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            Flexible(
              child: _results == null
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.person_search_rounded,
                              size: 44,
                              color: col.ink.withValues(alpha: 0.25)),
                          const SizedBox(height: 10),
                          Text(
                              'Type a name to search who to bring on stage',
                              textAlign: TextAlign.center,
                              style: GoogleFonts.dmSans(
                                  fontSize: 12.5, color: col.muted)),
                        ],
                      ),
                    )
                  : _results!.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text('No writers found for this search',
                              style: GoogleFonts.dmSans(
                                  fontSize: 12.5, color: col.muted)),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                          itemCount: _results!.length,
                          itemBuilder: (context, i) {
                            final user = _results![i];
                            final uid = user['uid'].toString();
                            final invited = _invited.contains(uid);
                            return ListTile(
                              leading: UserAvatar(
                                  name: _nameOf(user),
                                  imageUrl: _imageOf(user),
                                  radius: 20),
                              title: Text(_nameOf(user),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.dmSans(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700)),
                              subtitle:
                                  (user['username']?.toString().isNotEmpty ?? false)
                                      ? Text(user['username'].toString(),
                                          style: GoogleFonts.dmSans(
                                              fontSize: 11.5, color: col.muted))
                                      : null,
                              trailing: invited
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: Colors.green.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.check_rounded,
                                              size: 14, color: Colors.green),
                                          const SizedBox(width: 4),
                                          Text('Invited',
                                              style: GoogleFonts.dmSans(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.green)),
                                        ],
                                      ),
                                    )
                                  : FilledButton(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: AppConstants.inkColor,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 16, vertical: 8),
                                      ),
                                      onPressed:
                                          _busy ? null : () => _invite(user),
                                      child: Text('Invite',
                                          style: GoogleFonts.dmSans(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w800)),
                                    ),
                            );
                          },
                        ),
            ),
            SafeArea(top: false, child: const SizedBox(height: 8)),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }
}
