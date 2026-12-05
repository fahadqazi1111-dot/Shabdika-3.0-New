// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — SHABDIKA PODCAST co-host invite sheet
//
// Main-host tool: smart search by partial name or @username — suggestions
// appear while typing, exact username matches rank first, and every result
// carries profile info (username, avatar, Gold badge) so people who share a
// name are easy to tell apart. Server RPC enforces capacity + duplicates.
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
  /// Free seats left on the stage (0 → search-only mode with a full-stage note).
  final int remainingSeats;
  /// Whether the MAIN HOST has an active Shabdika Gold (decides the seat cap).
  final bool goldStage;

  const LiveInviteSheet({
    super.key,
    required this.sessionId,
    required this.existingHostUids,
    this.remainingSeats = 4,
    this.goldStage = false,
  });

  @override
  State<LiveInviteSheet> createState() => _LiveInviteSheetState();
}

class _LiveInviteSheetState extends State<LiveInviteSheet> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focus = FocusNode();
  Timer? _debounce;
  List<Map<String, dynamic>>? _results;
  final Set<String> _invited = {};
  bool _busy = false;
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onChanged);
  }

  void _onChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), _search);
  }

  Future<void> _search() async {
    final q = _ctrl.text.trim();
    if (q.isEmpty) {
      setState(() {
        _results = null;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    final rows = await LiveService.instance.searchUsers(q, limit: 24);
    if (!mounted) return;
    setState(() {
      _searching = false;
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

  String _nameOf(Map<String, dynamic> user) =>
      (user['display_name'] ?? 'Writer').toString();

  String? _usernameOf(Map<String, dynamic> user) {
    final u = user['username']?.toString() ?? '';
    return u.isEmpty ? null : u;
  }

  String? _imageOf(Map<String, dynamic> user) =>
      (user['photo_url'] ?? user['profile_image_url'])?.toString();

  bool _isGold(Map<String, dynamic> user) =>
      user['is_gold'] == true;

  bool _exactMatch(Map<String, dynamic> user) =>
      user['exact_match'] == true;

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final stageFull = widget.remainingSeats <= 0;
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
            Text(
                stageFull
                    ? 'The stage is full — no more co-host seats'
                    : '${widget.remainingSeats} seat${widget.remainingSeats == 1 ? '' : 's'} left · search by name or @username',
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: col.muted)),
            if (!stageFull && widget.remainingSeats + _invited.length > 2)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.workspace_premium_rounded,
                      size: 12, color: AppConstants.goldColor),
                  const SizedBox(width: 4),
                  Text('Seats 3–4 are Shabdika Gold seats',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: col.muted)),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: TextField(
                controller: _ctrl,
                focusNode: _focus,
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
                  : _searching && _results!.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(32),
                          child: CircularProgressIndicator(
                              color: AppConstants.inkColor, strokeWidth: 2),
                        )
                      : _results!.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.all(32),
                              child: Text(
                                  'No writers found for this search',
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
                                final username = _usernameOf(user);
                                final stageFull = widget.remainingSeats - _invited.length <= 0;
                                return ListTile(
                                  leading: UserAvatar(
                                      name: _nameOf(user),
                                      imageUrl: _imageOf(user),
                                      radius: 20),
                                  title: Row(
                                    children: [
                                      Flexible(
                                        child: Text(_nameOf(user),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: GoogleFonts.dmSans(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w700)),
                                      ),
                                      if (_isGold(user)) ...[
                                        const SizedBox(width: 5),
                                        Icon(Icons.workspace_premium_rounded,
                                            size: 14,
                                            color: AppConstants.goldColor),
                                      ],
                                      if (_exactMatch(user)) ...[
                                        const SizedBox(width: 5),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(
                                            color: Colors.green
                                                .withValues(alpha: 0.14),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text('exact',
                                              style: GoogleFonts.dmSans(
                                                  fontSize: 9.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.green)),
                                        ),
                                      ],
                                    ],
                                  ),
                                  // The username is ALWAYS shown — same-name
                                  // users are distinguished by their handle.
                                  subtitle: username != null
                                      ? Text('@$username',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.dmSans(
                                              fontSize: 11.5,
                                              color: col.muted))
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
                                            backgroundColor:
                                                AppConstants.inkColor,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 16, vertical: 8),
                                          ),
                                          onPressed:
                                              (_busy || stageFull) ? null : () => _invite(user),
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
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }
}
