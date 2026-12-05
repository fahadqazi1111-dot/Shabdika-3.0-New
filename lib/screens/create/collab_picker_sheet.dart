// ignore_for_file: deprecated_member_use

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — "Add Collaborators" composer sheet
//
// Creator-side multi-select picker used by the post/voice composers: search
// writers by name or @username, pick up to 6 collaborators, and pop with the
// chosen uids. The invites themselves are NOT sent here — the picked uids
// ride on PostModel.pendingCollabUids and SupabaseService.createPost fires
// them right after the post is inserted. Interaction patterns follow the
// story mention picker (debounced search, tap-to-toggle, cap, Done button).
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/user_model.dart';
import '../../services/collab_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../widgets/user_avatar.dart';

class CollabPickerSheet extends StatefulWidget {
  /// Uids already picked in a previous pass — shown as pinned chips.
  final List<String> initialUids;

  const CollabPickerSheet({super.key, this.initialUids = const []});

  /// Opens the sheet and resolves with the picked uids. Backing out pops
  /// null — the caller's previous selection is returned unchanged then;
  /// confirming with nothing picked clears it (empty list).
  static Future<List<String>> show(BuildContext context,
      {List<String> initialUids = const []}) async {
    final res = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CollabPickerSheet(initialUids: initialUids),
    );
    return res ?? List<String>.from(initialUids);
  }

  @override
  State<CollabPickerSheet> createState() => _CollabPickerSheetState();
}

class _CollabPickerSheetState extends State<CollabPickerSheet> {
  static const int _maxCollaborators = 6;

  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  final List<UserModel> _picked = <UserModel>[];
  List<UserModel> _results = const <UserModel>[];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  /// Resolve the pre-picked uids into profiles (chips need names/avatars),
  /// then seed the list with the trending writers.
  Future<void> _bootstrap() async {
    setState(() => _loading = true);
    if (widget.initialUids.isNotEmpty) {
      try {
        final profiles =
            await CollabService.instance.fetchProfiles(widget.initialUids);
        if (!mounted) return;
        // Keep the caller's order; drop uids the lookup could not resolve.
        final byUid = {for (final u in profiles) u.uid: u};
        setState(() {
          _picked.addAll(
            widget.initialUids.map((uid) => byUid[uid]).whereType<UserModel>(),
          );
        });
      } catch (_) {
        // Silent — the picker just opens without pre-pinned chips.
      }
    }
    await _runSearch('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _runSearch(query));
  }

  Future<void> _runSearch(String query) async {
    _debounce?.cancel();
    setState(() => _loading = true);
    try {
      final users = await SupabaseService.instance.searchUsersForMention(query);
      if (!mounted) return;
      setState(() {
        // Already-selected writers stay out of the result rows — they live
        // in the pinned chips above (removing a chip brings them back on
        // the next search).
        _results = users
            .where((u) => !_picked.any((p) => p.uid == u.uid))
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _results = const <UserModel>[];
        _loading = false;
      });
    }
  }

  void _toggle(UserModel u) {
    setState(() {
      final i = _picked.indexWhere((p) => p.uid == u.uid);
      if (i >= 0) {
        _picked.removeAt(i);
      } else {
        if (_picked.length >= _maxCollaborators) return; // same cap as the RPC
        _picked.add(u);
      }
    });
  }

  void _removePicked(UserModel u) {
    setState(() => _picked.removeWhere((p) => p.uid == u.uid));
  }

  void _confirm() {
    Navigator.pop(context, List<String>.from(_picked.map((u) => u.uid)));
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 14),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: col.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Add Collaborators',
              style: GoogleFonts.playfairDisplay(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: col.text,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'This content will appear on their profile too',
              style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
            ),
            const SizedBox(height: 10),
            _counterChip(col),
            if (_picked.isNotEmpty) ...[
              const SizedBox(height: 10),
              _pickedChips(col),
            ],
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                controller: _searchCtrl,
                onChanged: _onSearchChanged,
                style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
                decoration: InputDecoration(
                  hintText: 'Search by name or @username…',
                  hintStyle: GoogleFonts.dmSans(
                      fontSize: 13, color: col.subtext.withValues(alpha: 0.6)),
                  prefixIcon:
                      Icon(Icons.search_rounded, size: 20, color: col.subtext),
                  isDense: true,
                  filled: true,
                  fillColor: col.card,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: col.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: col.border),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: _loading
                  ? const Center(
                      child: SizedBox(
                        width: 26,
                        height: 26,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    )
                  : _results.isEmpty
                      ? Center(
                          child: Text(
                            'No writers found',
                            style: GoogleFonts.dmSans(
                                fontSize: 13, color: col.subtext),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                          itemCount: _results.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 2),
                          itemBuilder: (context, i) {
                            final u = _results[i];
                            final selected =
                                _picked.any((p) => p.uid == u.uid);
                            final atCap = _picked.length >= _maxCollaborators;
                            return ListTile(
                              leading: UserAvatar(
                                name: u.name,
                                imageUrl: u.profileImageUrl,
                                radius: 19,
                              ),
                              title: Text(
                                u.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: col.text,
                                ),
                              ),
                              subtitle: Text(
                                u.formattedUsername,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11.5, color: col.subtext),
                              ),
                              trailing: Icon(
                                selected
                                    ? Icons.check_circle_rounded
                                    : Icons.add_circle_outline_rounded,
                                color: selected
                                    ? AppConstants.goldColor
                                    : (atCap ? col.border : col.muted),
                              ),
                              onTap: () => _toggle(u),
                            );
                          },
                        ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: _confirm,
                    child: Text(
                      'ADD ${_picked.length} COLLABORATOR${_picked.length == 1 ? '' : 'S'}',
                      style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// "N/6 selected" counter chip — communicates the cap at a glance.
  Widget _counterChip(AppColors col) {
    final active = _picked.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: active
            ? AppConstants.goldColor.withValues(alpha: 0.12)
            : col.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: active
              ? AppConstants.goldColor.withValues(alpha: 0.45)
              : col.border,
        ),
      ),
      child: Text(
        '${_picked.length}/$_maxCollaborators selected',
        style: GoogleFonts.dmSans(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: active ? AppConstants.goldColor : col.muted,
        ),
      ),
    );
  }

  /// Pinned chips for the current selection — tap the × to remove.
  Widget _pickedChips(AppColors col) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 92),
        child: SingleChildScrollView(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final u in _picked)
                Container(
                  padding:
                      const EdgeInsets.fromLTRB(5, 4, 8, 4),
                  decoration: BoxDecoration(
                    color: AppConstants.goldColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: AppConstants.goldColor.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      UserAvatar(
                          name: u.name, imageUrl: u.profileImageUrl, radius: 11),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          u.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: col.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => _removePicked(u),
                        child: Icon(Icons.close_rounded,
                            size: 14, color: col.muted),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
