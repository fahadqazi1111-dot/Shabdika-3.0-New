// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Growth & Earnings Management (revision 1 rewrite)
//
// This is REAL growth management for actual accounts — not a demo. The admin
// can manually add followers / likes / views / ghost comments to any user or
// post, see exactly how much engagement has been added, and remove or reset
// it at any time. Everything added is tracked SEPARATELY from genuine
// engagement (admin_followers_count / admin_likes_count / admin_views_count
// columns + the admin_injections log), so:
//   • displayed counts include the admin-added amounts
//   • genuine engagement is never modified
//   • Reset Individual / Reset All restore the original values
//
// Wired RPCs:
//   admin_engagement_search(p_query)      — Revision 3: ALL matching accounts
//                                         (partial name/username/email, ranked,
//                                         exact matches flagged) — never one.
//   admin_user_posts(p_uid, p_search,     — Revision 3: EVERY post of the user,
//     p_limit, p_offset)                    paginated + searchable + true total.
//   admin_engagement_lookup(p_query)      — full breakdown for one chosen account
//   admin_add_engagement_boost(p_post_id, p_likes, p_views)
//   admin_deduct_engagement_boost(p_post_id, p_likes, p_views)  (-1 = all)
//   admin_add_followers_boost(p_uid, p_count)
//   admin_deduct_followers_boost(p_uid, p_count)                (<=0 = all)
//   admin_add_custom_comment(p_post_id, p_username, p_content) — custom comments
//   admin_reset_post_engagement(p_post_id)
//   admin_reset_user_engagement(p_uid)
//   admin_reset_all_engagement()
//   admin_list_injections(p_limit)        — full add/deduct/reset history
// ═══════════════════════════════════════════════════════════════════════════

class GrowthAdminPage extends StatefulWidget {
  const GrowthAdminPage({super.key});

  @override
  State<GrowthAdminPage> createState() => _GrowthAdminPageState();
}

class _GrowthAdminPageState extends State<GrowthAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);

  final _sb = Supabase.instance.client;

  // Engagement tab state
  final _searchCtrl = TextEditingController();
  bool _searching = false;
  String? _searchError;
  // Revision 3 — FULL account search: every matching account is shown, not
  // just one. The admin taps the correct one to load its breakdown.
  List<Map<String, dynamic>> _candidates = const [];
  Map<String, dynamic>? _lookup; // admin_engagement_lookup result
  String _selectedUid = ''; // uid of the currently loaded account

  // Revision 3 — paginated posts. The old code showed at most the 50 posts
  // embedded in the lookup payload (Pratima Mishra: 1,602 posts → 50 shown).
  // Now every post is reachable: accurate total + search + Load more.
  List<Map<String, dynamic>> _posts = const [];
  int _postsTotal = 0;
  int _postsOffset = 0;
  bool _loadingPosts = false;
  bool _postsHasMore = false;
  String _appliedPostSearch = '';
  final _postSearchCtrl = TextEditingController();

  // Injections log state
  bool _loadingInjections = true;
  List<Map<String, dynamic>> _injections = const [];

  // Finance analytics state
  Map<String, dynamic>? _financeOverview;
  Map<String, dynamic>? _writerEarnings;
  Map<String, dynamic>? _earningsSummary;
  String? _writerEarningsError;
  String? _earningsSummaryError;
  bool _loadingFinance = true;

  bool _applying = false; // any mutation in flight

  @override
  void initState() {
    super.initState();
    _loadInjections();
    _loadFinance();
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _searchCtrl.dispose();
    _postSearchCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  // ─────────────────────────────────────────────────────────────────────────
  // DATA
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _loadInjections() async {
    setState(() => _loadingInjections = true);
    try {
      final res = await _sb.rpc('admin_list_injections', params: {'p_limit': 200});
      if (!mounted) return;
      setState(() {
        _injections = res is List
            ? res
                .whereType<Map>()
                .map((r) => Map<String, dynamic>.from(r))
                .toList()
            : [];
        _loadingInjections = false;
      });
    } catch (e) {
      debugPrint('GrowthAdmin injections: $e');
      if (mounted) setState(() => _loadingInjections = false);
    }
  }

  Future<void> _loadFinance() async {
    setState(() => _loadingFinance = true);
    try {
      final res = await _sb.rpc('admin_finance_overview');
      if (!mounted) return;
      setState(() {
        _financeOverview =
            res is Map ? Map<String, dynamic>.from(res) : null;
        _loadingFinance = false;
      });
    } catch (e) {
      debugPrint('GrowthAdmin finance: $e');
      if (mounted) setState(() => _loadingFinance = false);
    }
    try {
      final res = await _sb.rpc('admin_writer_earnings');
      if (!mounted) return;
      setState(() => _writerEarnings =
          res is Map ? Map<String, dynamic>.from(res) : null);
    } catch (e) {
      if (mounted) setState(() => _writerEarningsError = e.toString());
    }
    try {
      final res = await _sb.rpc('admin_earnings_summary');
      if (!mounted) return;
      setState(() => _earningsSummary =
          res is Map ? Map<String, dynamic>.from(res) : null);
    } catch (e) {
      if (mounted) setState(() => _earningsSummaryError = e.toString());
    }
  }

  /// Revision 3 — account search now returns EVERY matching account (exact
  /// uid / exact username first, then partial username, display name and
  /// email matches) so two writers named "Fahad" both appear and the admin
  /// picks the right one. One result auto-selects; several results show the
  /// pick list.
  Future<void> _searchUser() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() => _searchError = 'Enter a user ID, @username, email or name');
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final res = await _sb.rpc('admin_engagement_search', params: {'p_query': q});
      final list = res is List
          ? res
              .whereType<Map>()
              .map((r) => Map<String, dynamic>.from(r))
              .toList()
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      if (list.isEmpty) {
        setState(() {
          _searching = false;
          _searchError = 'No user matched "$q"';
          _candidates = const [];
          _lookup = null;
          _selectedUid = '';
          _posts = const [];
          _postsTotal = 0;
          _postsOffset = 0;
          _postsHasMore = false;
        });
        return;
      }
      setState(() {
        _searching = false;
        _candidates = list;
      });
      if (list.length == 1) {
        await _selectUser(list.first);
      } else {
        // Multiple matches — clear any previously selected account so the
        // pick list is front and center.
        setState(() {
          _lookup = null;
          _selectedUid = '';
          _posts = const [];
          _postsTotal = 0;
          _postsOffset = 0;
          _postsHasMore = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = 'Search failed: $e';
      });
    }
  }

  /// Loads the full engagement breakdown for one chosen account (exact uid)
  /// and starts the paginated post list.
  Future<void> _selectUser(Map<String, dynamic> user) async {
    final uid = user['uid']?.toString() ?? '';
    if (uid.isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = null;
    });
    await _loadSelectedUser(uid);
  }

  Future<void> _loadSelectedUser(String uid) async {
    try {
      final res = await _sb.rpc('admin_engagement_lookup', params: {'p_query': uid});
      if (!mounted) return;
      final map = res is Map ? Map<String, dynamic>.from(res) : null;
      if (map == null || map['found'] != true) {
        setState(() {
          _searching = false;
          _searchError = 'Could not load that account';
        });
        return;
      }
      setState(() {
        _lookup = map;
        _selectedUid = uid;
        _searching = false;
        _posts = const [];
        _postsTotal = 0;
        _postsOffset = 0;
        _postsHasMore = false;
        _appliedPostSearch = '';
        _postSearchCtrl.clear();
      });
      await _loadPostsPage(reset: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = 'Search failed: $e';
      });
    }
  }

  /// Revision 3 — after a mutation, reload the CURRENTLY selected account
  /// (never re-run the free-text search, which with multiple matches would
  /// kick the admin back to the pick list).
  Future<void> _refreshAfterMutation() async {
    if (_selectedUid.isNotEmpty) {
      await _loadSelectedUser(_selectedUid);
    }
    _loadInjections();
  }

  /// Loads one page of this account's posts (50 at a time, ALL of them
  /// reachable) with an accurate total and an optional title/content filter.
  Future<void> _loadPostsPage({bool reset = false}) async {
    if (_selectedUid.isEmpty || _loadingPosts) return;
    final offset = reset ? 0 : _postsOffset;
    setState(() => _loadingPosts = true);
    try {
      final res = await _sb.rpc('admin_user_posts', params: {
        'p_uid': _selectedUid,
        'p_search': _appliedPostSearch,
        'p_limit': 50,
        'p_offset': offset,
      });
      if (!mounted) return;
      final map = res is Map ? Map<String, dynamic>.from(res) : null;
      final newPosts = ((map?['posts'] as List? ?? []))
          .whereType<Map>()
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
      final total = (map?['total'] as num?)?.toInt() ?? 0;
      setState(() {
        _loadingPosts = false;
        _posts = reset ? newPosts : [..._posts, ...newPosts];
        _postsTotal = total;
        _postsOffset = offset + newPosts.length;
        _postsHasMore = _posts.length < total;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingPosts = false);
      _toast('Could not load posts: $e', error: true);
    }
  }

  /// Applies the post search box (title / content filter) from page one.
  Future<void> _applyPostSearch() async {
    setState(() => _appliedPostSearch = _postSearchCtrl.text.trim());
    await _loadPostsPage(reset: true);
  }

  int _parseCount(String text, {bool allowZero = false}) {
    final cleaned = text.trim().replaceAll(RegExp(r'[,\s]'), '');
    return int.tryParse(cleaned) ?? (allowZero ? 0 : -1);
  }

  /// Add / deduct likes+views on a post. When [removeAll] is true the server
  /// deducts every admin-added amount (-1) instead of a fixed number.
  Future<void> _postEngagementDialog(Map<String, dynamic> post,
      {required bool add}) async {
    final postId = post['id']?.toString() ?? '';
    final title = (post['title']?.toString().isNotEmpty == true)
        ? post['title'].toString()
        : 'Untitled ${post['type'] ?? 'post'}';

    final likesCtrl = TextEditingController();
    final viewsCtrl = TextEditingController();
    bool removeAll = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(add ? 'Add engagement' : 'Remove added engagement',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.bold)),
          content: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                      fontSize: 12.5, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 4),
            Text(
                'Current: ${_fmt(post['total_likes'])} likes · ${_fmt(post['total_views'])} views · added ${_fmt(post['added_likes'])} / ${_fmt(post['added_views'])}',
                style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 12),
            TextField(
              controller: likesCtrl,
              keyboardType: TextInputType.number,
              enabled: add || !removeAll,
              decoration: InputDecoration(
                  labelText:
                      'Likes to ${add ? 'add' : 'remove'} (0 = none)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: viewsCtrl,
              keyboardType: TextInputType.number,
              enabled: add || !removeAll,
              decoration: InputDecoration(
                  labelText:
                      'Views to ${add ? 'add' : 'remove'} (0 = none)'),
            ),
            if (!add) ...[
              const SizedBox(height: 10),
              CheckboxListTile(
                value: removeAll,
                onChanged: (v) => setD(() => removeAll = v == true),
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('Remove ALL admin-added likes & views',
                    style: GoogleFonts.dmSans(fontSize: 12.5)),
              ),
            ],
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor:
                      add ? AppConstants.goldColor : Colors.redAccent,
                  foregroundColor: add ? Colors.black : Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(add ? 'Add' : 'Remove'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _applying = true);
    try {
      final res = await _sb.rpc(
        add ? 'admin_add_engagement_boost' : 'admin_deduct_engagement_boost',
        params: {
          'p_post_id': postId,
          'p_likes': removeAll && !add
              ? -1
              : _parseCount(likesCtrl.text, allowZero: true),
          'p_views': removeAll && !add
              ? -1
              : _parseCount(viewsCtrl.text, allowZero: true),
        },
      );
      final map =
          res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (add) {
        _toast('Engagement added to the post');
      } else {
        _toast(
            'Removed ${_fmt(map['deducted_likes'])} likes / ${_fmt(map['deducted_views'])} views');
      }
      await _refreshAfterMutation();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// Add / deduct ghost followers for a user. [removeAll] deducts every
  /// admin-added follower (server semantics: p_count <= 0 removes all).
  Future<void> _followersDialog(Map<String, dynamic> user,
      {required bool add}) async {
    final uid = user['uid']?.toString() ?? '';
    final name = user['display_name']?.toString() ?? 'User';
    final countCtrl = TextEditingController();
    bool removeAll = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(add ? 'Add followers' : 'Remove added followers',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.bold)),
          content: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name,
                style: GoogleFonts.dmSans(
                    fontSize: 13, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
                'Followers: ${_fmt(user['real_followers'])} real · ${_fmt(user['added_followers'])} added · ${_fmt(user['total_followers'])} shown',
                style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 12),
            TextField(
              controller: countCtrl,
              keyboardType: TextInputType.number,
              enabled: add || !removeAll,
              decoration: InputDecoration(
                  labelText: 'Followers to ${add ? 'add' : 'remove'}'),
            ),
            if (!add) ...[
              const SizedBox(height: 10),
              CheckboxListTile(
                value: removeAll,
                onChanged: (v) => setD(() => removeAll = v == true),
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('Remove ALL admin-added followers',
                    style: GoogleFonts.dmSans(fontSize: 12.5)),
              ),
            ],
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor:
                      add ? AppConstants.goldColor : Colors.redAccent,
                  foregroundColor: add ? Colors.black : Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(add ? 'Add' : 'Remove'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _applying = true);
    try {
      await _sb.rpc(
        add ? 'admin_add_followers_boost' : 'admin_deduct_followers_boost',
        params: {
          'p_uid': uid,
          'p_count': removeAll && !add
              ? -1
              : _parseCount(countCtrl.text, allowZero: true),
        },
      );
      _toast(add ? 'Followers added' : 'Added followers removed');
      await _refreshAfterMutation();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// Revision 2 — Comments management (requirement 6): the admin writes REAL
  /// comments with a CUSTOM username + custom text, added to the selected
  /// post's normal comments section. Stay-in-dialog design lets the admin
  /// add multiple comments quickly; every comment is tracked (is_ghost) and
  /// logged, so Reset Individual / Reset All remove them again.
  Future<void> _ghostCommentsDialog(Map<String, dynamic> post) async {
    final postId = post['id']?.toString() ?? '';
    final title = (post['title']?.toString().isNotEmpty == true)
        ? post['title'].toString()
        : 'Untitled ${post['type'] ?? 'post'}';
    final nameCtrl = TextEditingController();
    final textCtrl = TextEditingController();
    int addedThisSession = 0;
    String? inlineError;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('Add comments',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.bold)),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppConstants.goldColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nameCtrl,
                maxLength: 40,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                    labelText: 'Commenter username',
                    hintText: 'e.g. Ayesha Khan',
                    counterText: ''),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: textCtrl,
                maxLength: 1000,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                    labelText: 'Comment text',
                    hintText: 'What should the comment say?',
                    alignLabelWithHint: true,
                    counterText: ''),
              ),
              const SizedBox(height: 6),
              if (inlineError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(inlineError!,
                      style: GoogleFonts.dmSans(
                          fontSize: 11.5, color: Colors.redAccent)),
                ),
              Text(
                'Comments appear in the post\'s normal comments section under the username you enter. Each comment is tracked and removed by Reset.\n${addedThisSession > 0 ? '\n$addedThisSession comment${addedThisSession == 1 ? '' : 's'} added just now.' : ''}',
                style: GoogleFonts.dmSans(
                    fontSize: 10.5,
                    color: addedThisSession > 0
                        ? Colors.green.shade700
                        : Colors.grey),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dlgCtx, false),
                child: const Text('Done')),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppConstants.goldColor,
                side: BorderSide(
                    color: AppConstants.goldColor.withValues(alpha: 0.5)),
              ),
              icon: const Icon(Icons.add_comment_rounded, size: 16),
              label: const Text('Add comment'),
              onPressed: () async {
                final name = nameCtrl.text.trim();
                final text = textCtrl.text.trim();
                if (name.isEmpty) {
                  setDlgState(() => inlineError = 'Enter the commenter username');
                  return;
                }
                if (text.isEmpty) {
                  setDlgState(() => inlineError = 'Enter the comment text');
                  return;
                }
                setDlgState(() => inlineError = null);
                try {
                  await _sb.rpc('admin_add_custom_comment', params: {
                    'p_post_id': postId,
                    'p_username': name,
                    'p_content': text,
                  });
                  addedThisSession++;
                  textCtrl.clear(); // stay in the dialog → quick multi-add
                  setDlgState(() {});
                } catch (e) {
                  setDlgState(() => inlineError =
                      e.toString().replaceFirst(RegExp(r'^\w+\('), '').replaceFirst(RegExp(r'\)$'), ''));
                }
              },
            ),
          ],
        ),
      ),
    );
    if (ok == null || !mounted) return; // Done pressed (or dismissed)
    if (addedThisSession > 0) {
      _toast('$addedThisSession comment${addedThisSession == 1 ? '' : 's'} added — visible on the post now');
      await _refreshAfterMutation();
    }
  }

  Future<void> _resetPost(Map<String, dynamic> post) async {
    final confirmed = await _confirmDangerDialog(
      title: 'Reset this post?',
      body:
          'All admin-added likes, views and ghost comments on this post will be removed and the original values restored. Genuine engagement is never touched.',
      confirmLabel: 'Reset post',
    );
    if (confirmed != true || !mounted) return;

    setState(() => _applying = true);
    try {
      await _sb.rpc('admin_reset_post_engagement',
          params: {'p_post_id': post['id']?.toString()});
      _toast('Post reset to its original engagement');
      await _refreshAfterMutation();
    } catch (e) {
      _toast('Reset failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _resetUser() async {
    final user = _lookup?['user'];
    if (user == null) return;
    final confirmed = await _confirmDangerDialog(
      title: 'Reset this user?',
      body:
          'All admin-added followers, likes, views and ghost comments across this user\'s posts will be removed and the original values restored. Genuine engagement is never touched.',
      confirmLabel: 'Reset user',
    );
    if (confirmed != true || !mounted) return;

    setState(() => _applying = true);
    try {
      await _sb.rpc('admin_reset_user_engagement',
          params: {'p_uid': user['uid']?.toString()});
      _toast('User reset to their original engagement');
      await _refreshAfterMutation();
    } catch (e) {
      _toast('Reset failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// Revision 2 — Reset ALL now demands the admin to TYPE the exact word
  /// DELETE before the destructive button unlocks. The simple tap-confirm
  /// dialog was too easy to hit by accident for a platform-wide reset.
  ///
  ///   • The dialog explains everything that will be permanently removed.
  ///   • The confirm button stays disabled until the typed text matches
  ///     "DELETE" exactly (case-sensitive, trimmed).
  ///   • Only admin-added engagement is removed — genuine user engagement is
  ///     never modified (enforced server-side by admin_reset_all_engagement,
  ///     which also writes a full reset record into admin_injections).
  Future<void> _resetAll() async {
    final confirmed = await _confirmDeleteTextDialog(
      title: 'Reset ALL admin engagement?',
      body:
          'All admin-added followers, likes, views and comments across the whole platform will be PERMANENTLY removed and every original value restored.\n\nGenuine user engagement is never touched. A full reset record will be written to the admin history. This action cannot be undone.\n\nType DELETE below to confirm.',
      confirmLabel: 'Reset everything',
    );
    if (confirmed != true || !mounted) return;

    setState(() => _applying = true);
    try {
      await _sb.rpc('admin_reset_all_engagement');
      _toast('All admin-added engagement removed platform-wide');
      await _refreshAfterMutation();
    } catch (e) {
      _toast('Reset failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// Revision 2 — destructive confirmation that requires typing the exact
  /// word DELETE. The final button enables ONLY on an exact match.
  Future<bool?> _confirmDeleteTextDialog(
      {required String title,
      required String body,
      required String confirmLabel}) {
    const requiredWord = 'DELETE';
    final ctrl = TextEditingController();
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          backgroundColor: col_surface(),
          title: Text(title,
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.redAccent)),
          content: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(body,
                style: GoogleFonts.dmSans(fontSize: 12.5, height: 1.5)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.text,
              textCapitalization: TextCapitalization.characters,
              onChanged: (_) => setDlgState(() {}),
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold, letterSpacing: 2),
              decoration: InputDecoration(
                hintText: 'Type DELETE',
                counterText: '',
                filled: true,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor:
                      ctrl.text.trim() == requiredWord
                          ? Colors.redAccent
                          : Colors.redAccent.withValues(alpha: 0.3),
                  foregroundColor: Colors.white),
              // Exact-word gate: only the verbatim word DELETE unlocks it.
              onPressed: ctrl.text.trim() == requiredWord
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
  }

  Color col_surface() => Theme.of(context).colorScheme.surface;

  Future<bool?> _confirmDangerDialog(
      {required String title,
      required String body,
      required String confirmLabel}) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.redAccent)),
        content: Text(body,
            style: GoogleFonts.dmSans(fontSize: 13, height: 1.5)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  String _fmt(dynamic v) => NumberFormat.decimalPattern()
      .format((v as num?)?.toInt() ?? 0);

  // ─────────────────────────────────────────────────────────────────────────
  // BUILD
  // ─────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Growth & Earnings',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Manage followers, likes, views & ghost comments • earnings analytics',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        ]),
      ),
      TabBar(
        controller: _tabs,
        isScrollable: true,
        labelColor: col.text,
        unselectedLabelColor: col.muted,
        indicatorColor: AppConstants.goldColor,
        labelStyle:
            GoogleFonts.dmSans(fontSize: 12.5, fontWeight: FontWeight.bold),
        tabs: const [
          Tab(text: 'Engagement'),
          Tab(text: 'Tracking Log'),
          Tab(text: 'Earnings & Analytics'),
        ],
      ),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: [
            _buildEngagementTab(col),
            _buildInjectionsTab(col),
            _buildEarningsTab(col),
          ],
        ),
      ),
    ]);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 1 — engagement management (user-centric)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildEngagementTab(AppColors col) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _searchCard(col),
        const SizedBox(height: 14),
        // Revision 3 — multiple matching accounts: show them ALL so the admin
        // always picks the right writer ("Fahad" must not collapse to one).
        if (_lookup == null && _candidates.isNotEmpty) ...[
          Text('Matching accounts (${_candidates.length}) — tap to open',
              style: GoogleFonts.dmSans(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: col.text)),
          const SizedBox(height: 8),
          ..._candidates.map((c) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _candidateCard(col, c),
              )),
        ],
        if (_searching && _lookup == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(
                child: CircularProgressIndicator(color: AppConstants.goldColor)),
          ),
        if (_lookup != null) ...[
          _userCard(col, Map<String, dynamic>.from(_lookup!['user'] as Map)),
          const SizedBox(height: 14),
          _postsHeader(col),
          const SizedBox(height: 8),
          if (_posts.isEmpty && !_loadingPosts)
            _emptyBox(col,
                _appliedPostSearch.isEmpty
                    ? 'This user has no posts or Bytes yet'
                    : 'No posts match "${_appliedPostSearch}"')
          else
            ..._posts.map((p) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _postCard(col, p),
                )),
          if (_loadingPosts)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                  child: CircularProgressIndicator(color: AppConstants.goldColor)),
            ),
          if (_postsHasMore && !_loadingPosts)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              child: Center(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppConstants.goldColor,
                    side: BorderSide(
                        color: AppConstants.goldColor.withValues(alpha: 0.5)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  ),
                  onPressed: _loadPostsPage,
                  icon: const Icon(Icons.unfold_more_rounded, size: 17),
                  label: Text(
                      'Load more (${_fmt(_posts.length)} of ${_fmt(_postsTotal)})',
                      style: GoogleFonts.dmSans(
                          fontSize: 12.5, fontWeight: FontWeight.bold)),
                ),
              ),
            ),
        ],
        const SizedBox(height: 14),
        _resetAllCard(col),
        const SizedBox(height: 24),
      ],
    );
  }

  /// One matching account in the pick list — avatar, name, @username, email,
  /// follower breakdown and the TRUE total post count.
  Widget _candidateCard(AppColors col, Map<String, dynamic> user) {
    final name = user['display_name']?.toString() ?? 'User';
    final username = user['username']?.toString() ?? '';
    final email = user['email']?.toString() ?? '';
    final photo = user['photo_url']?.toString();
    final totalFollowers = (user['total_followers'] as num?)?.toInt() ?? 0;
    final postsTotal = (user['posts_total'] as num?)?.toInt() ?? 0;
    final exact = user['exact_match'] == true;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _searching ? null : () => _selectUser(user),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: col.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: exact
                    ? AppConstants.goldColor.withValues(alpha: 0.55)
                    : col.border,
                width: exact ? 1.4 : 1),
          ),
          child: Row(children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: AppConstants.goldColor.withValues(alpha: 0.14),
              backgroundImage: (photo != null && photo.isNotEmpty)
                  ? NetworkImage(photo)
                  : null,
              child: (photo == null || photo.isEmpty)
                  ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: GoogleFonts.dmSans(
                          fontWeight: FontWeight.bold,
                          color: AppConstants.goldColor))
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.bold,
                                color: col.text)),
                      ),
                      if (exact) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppConstants.goldColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text('EXACT',
                              style: GoogleFonts.dmSans(
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.6,
                                  color: AppConstants.goldColor)),
                        ),
                      ],
                    ]),
                    if (username.isNotEmpty)
                      Text(username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 11, color: col.muted)),
                    if (email.isNotEmpty)
                      Text(email,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 10, color: col.muted)),
                    const SizedBox(height: 4),
                    Text(
                      '${_fmt(totalFollowers)} followers · ${_fmt(postsTotal)} post${postsTotal == 1 ? '' : 's'}',
                      style: GoogleFonts.dmSans(
                          fontSize: 10.5, color: col.subtext),
                    ),
                  ]),
            ),
            const Icon(Icons.chevron_right_rounded,
                size: 18, color: Colors.grey),
          ]),
        ),
      ),
    );
  }

  /// Posts & Bytes header — the TRUE total (not the page size), plus a search
  /// box so the admin can find any post without scrolling through hundreds.
  Widget _postsHeader(AppColors col) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text('Posts & Bytes (${_fmt(_postsTotal)})',
              style: GoogleFonts.dmSans(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: col.text)),
        ),
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: Colors.redAccent,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 34),
          ),
          onPressed: _searching
              ? null
              : () => setState(() {
                    _lookup = null;
                    _selectedUid = '';
                    _posts = const [];
                    _postsTotal = 0;
                    _postsOffset = 0;
                    _postsHasMore = false;
                  }),
          icon: const Icon(Icons.swap_horiz_rounded, size: 15),
          label: Text('Change account',
              style: GoogleFonts.dmSans(fontSize: 11.5)),
        ),
      ]),
      const SizedBox(height: 8),
      TextField(
        controller: _postSearchCtrl,
        onSubmitted: (_) => _applyPostSearch(),
        onChanged: (_) => setState(() {}),
        style: GoogleFonts.dmSans(fontSize: 12.5, color: col.text),
        decoration: InputDecoration(
          hintText: "Search this user's posts by title or text…",
          hintStyle: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
          isDense: true,
          prefixIcon: const Icon(Icons.search_rounded, size: 18),
          suffixIcon: _postSearchCtrl.text.isNotEmpty
              ? IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 16),
                  onPressed: () {
                    _postSearchCtrl.clear();
                    _applyPostSearch();
                  })
              : null,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          filled: true,
          fillColor: col.inputFill,
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: col.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: AppConstants.goldColor),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        'Showing ${_fmt(_posts.length)} of ${_fmt(_postsTotal)} — use Load more for older posts',
        style: GoogleFonts.dmSans(fontSize: 10, color: col.muted),
      ),
    ]);
  }

  Widget _searchCard(AppColors col) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.person_search_rounded,
                color: AppConstants.goldColor, size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Find an account',
                      style: GoogleFonts.dmSans(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: col.text)),
                  const SizedBox(height: 2),
                  Text(
                      'Search by user ID, @username, email or name — every matching account is listed',
                      style: GoogleFonts.dmSans(
                          fontSize: 11, color: col.muted)),
                ]),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              onSubmitted: (_) => _searchUser(),
              style: GoogleFonts.dmSans(fontSize: 13.5, color: col.text),
              decoration: InputDecoration(
                hintText: 'e.g. @ayesha · user uuid · name',
                hintStyle:
                    GoogleFonts.dmSans(fontSize: 12.5, color: col.muted),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 12),
                filled: true,
                fillColor: col.inputFill,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: col.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide:
                      const BorderSide(color: AppConstants.goldColor),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppConstants.goldColor,
              foregroundColor: Colors.black,
              elevation: 0,
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _searching ? null : _searchUser,
            child: _searching
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.black))
                : Text('Search',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, fontSize: 13)),
          ),
        ]),
        if (_searchError != null) ...[
          const SizedBox(height: 8),
          Text(_searchError!,
              style: GoogleFonts.dmSans(
                  fontSize: 11.5, color: Colors.redAccent)),
        ],
      ]),
    );
  }

  Widget _userCard(AppColors col, Map<String, dynamic> user) {
    final name = user['display_name']?.toString() ?? 'User';
    final username = user['username']?.toString() ?? '';
    final email = user['email']?.toString() ?? '';
    final photo = user['photo_url']?.toString();
    final real = (user['real_followers'] as num?)?.toInt() ?? 0;
    final added = (user['added_followers'] as num?)?.toInt() ?? 0;
    final total = (user['total_followers'] as num?)?.toInt() ?? 0;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.4), width: 1.2),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: AppConstants.goldColor.withValues(alpha: 0.14),
            backgroundImage:
                (photo != null && photo.isNotEmpty) ? NetworkImage(photo) : null,
            child: (photo == null || photo.isEmpty)
                ? Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        color: AppConstants.goldColor))
                : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 14.5,
                          fontWeight: FontWeight.bold,
                          color: col.text)),
                  if (username.isNotEmpty)
                    Text(username,
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5, color: col.muted)),
                  if (email.isNotEmpty)
                    Text(email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, color: col.muted)),
                ]),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _followerChip(col, 'Real', real, col.subtext),
          const SizedBox(width: 8),
          _followerChip(col, 'Admin-added', added, AppConstants.goldColor),
          const SizedBox(width: 8),
          _followerChip(col, 'Displayed', total, col.text),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppConstants.goldColor,
                side: BorderSide(
                    color: AppConstants.goldColor.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _applying
                  ? null
                  : () => _followersDialog(user, add: true),
              icon: const Icon(Icons.person_add_alt_rounded, size: 17),
              label: Text('Add followers',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.redAccent,
                side:
                    BorderSide(color: Colors.redAccent.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _applying
                  ? null
                  : () => _followersDialog(user, add: false),
              icon: const Icon(Icons.person_remove_rounded, size: 17),
              label: Text('Remove followers',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.redAccent,
              side:
                  BorderSide(color: Colors.redAccent.withValues(alpha: 0.5)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _applying ? null : _resetUser,
            icon: const Icon(Icons.restart_alt_rounded, size: 17),
            label: const Text('Reset'),
          ),
        ]),
      ]),
    );
  }

  Widget _followerChip(AppColors col, String label, int value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: col.inputFill,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(children: [
          Text(_fmt(value),
              style: GoogleFonts.dmSans(
                  fontSize: 14.5, fontWeight: FontWeight.bold, color: color)),
          const SizedBox(height: 1),
          Text(label,
              style: GoogleFonts.dmSans(fontSize: 9.5, color: col.muted)),
        ]),
      ),
    );
  }

  Widget _postCard(AppColors col, Map<String, dynamic> post) {
    final isReel = post['type']?.toString() == 'reel';
    final title = (post['title']?.toString().isNotEmpty == true)
        ? post['title'].toString()
        : 'Untitled ${post['type'] ?? 'post'}';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(isReel ? Icons.flash_on_rounded : Icons.article_rounded,
              size: 17, color: AppConstants.goldColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
          ),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          _statPill(col, 'Likes',
              '${_fmt(post['real_likes'])} + ${_fmt(post['added_likes'])} = ${_fmt(post['total_likes'])}'),
          const SizedBox(width: 8),
          _statPill(col, 'Views',
              '${_fmt(post['real_views'])} + ${_fmt(post['added_views'])} = ${_fmt(post['total_views'])}'),
          const SizedBox(width: 8),
          _statPill(col, 'Added comments', _fmt(post['ghost_comments'])),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppConstants.goldColor,
                side: BorderSide(
                    color: AppConstants.goldColor.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(vertical: 8),
              ),
              onPressed: _applying
                  ? null
                  : () => _postEngagementDialog(post, add: true),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: Text('Likes / views',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 11.5)),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.redAccent,
                side: BorderSide(
                    color: Colors.redAccent.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(vertical: 8),
              ),
              onPressed: _applying
                  ? null
                  : () => _postEngagementDialog(post, add: false),
              icon: const Icon(Icons.remove_rounded, size: 16),
              label: Text('Remove',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 11.5)),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppConstants.goldColor,
                side: BorderSide(
                    color: AppConstants.goldColor.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(vertical: 8),
              ),
              onPressed:
                  _applying ? null : () => _ghostCommentsDialog(post),
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 15),
              label: Text('Add comments',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(fontSize: 11.5)),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: 'Reset this post',
            visualDensity: VisualDensity.compact,
            onPressed: _applying ? null : () => _resetPost(post),
            icon: const Icon(Icons.restart_alt_rounded,
                size: 19, color: Colors.redAccent),
          ),
        ]),
      ]),
    );
  }

  Widget _statPill(AppColors col, String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 6),
        decoration: BoxDecoration(
          color: col.inputFill,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Column(children: [
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  color: col.text)),
          Text(label,
              style: GoogleFonts.dmSans(
                  fontSize: 8.5, color: col.muted)),
        ]),
      ),
    );
  }

  Widget _resetAllCard(AppColors col) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.redAccent.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.redAccent.withValues(alpha: 0.4)),
      ),
      child: Row(children: [
        const Icon(Icons.restart_alt_rounded,
            color: Colors.redAccent, size: 22),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Reset all admin-added engagement',
                    style: GoogleFonts.dmSans(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const SizedBox(height: 2),
                Text(
                    'Restores every account and post platform-wide to its original engagement values. Genuine engagement is never modified. Requires typing DELETE to confirm.',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5, color: col.muted, height: 1.4)),
              ]),
        ),
        const SizedBox(width: 10),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.redAccent,
            foregroundColor: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          onPressed: _applying ? null : _resetAll,
          child: Text('Reset All',
              style: GoogleFonts.dmSans(
                  fontWeight: FontWeight.bold, fontSize: 12.5)),
        ),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 2 — tracking log (every add / removal / reset, by admin, with time)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildInjectionsTab(AppColors col) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Row(children: [
          const Icon(Icons.history_rounded,
              size: 18, color: AppConstants.goldColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Every admin action on engagement is recorded: what was added or removed, on which account or post, when, and by which admin.',
              style: GoogleFonts.dmSans(
                  fontSize: 11, color: col.muted, height: 1.4),
            ),
          ),
        ]),
      ),
      Expanded(
        child: _loadingInjections
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : _injections.isEmpty
                ? ListView(children: [
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: _emptyBox(col,
                          'Nothing logged yet — actions you take appear here'),
                    ),
                  ])
                : RefreshIndicator(
                    color: AppConstants.goldColor,
                    onRefresh: _loadInjections,
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      itemCount: _injections.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) =>
                          _buildInjectionRow(col, _injections[i]),
                    ),
                  ),
      ),
    ]);
  }

  Widget _buildInjectionRow(AppColors col, Map<String, dynamic> r) {
    final kind = r['kind']?.toString() ?? '';
    final target = r['target']?.toString() ?? '';
    final amount = (r['amount'] as num?)?.toInt() ?? 0;
    final note = r['note']?.toString() ?? '';
    final createdBy = r['created_by']?.toString() ?? '';
    final createdAt = DateTime.tryParse(r['created_at']?.toString() ?? '');

    final isDeduct = kind.contains('deduct');
    final isReset = kind.startsWith('reset');
    final isGhost = kind.contains('ghost');
    final isFollower = kind.contains('follow');
    final isViews = !isGhost && kind.contains('view');

    final color = isReset
        ? Colors.redAccent
        : isDeduct
            ? Colors.deepOrangeAccent
            : AppConstants.goldColor;

    final icon = isReset
        ? Icons.restart_alt_rounded
        : isFollower
            ? Icons.person_add_alt_rounded
            : isGhost
                ? Icons.chat_bubble_outline_rounded
                : isViews
                    ? Icons.visibility_rounded
                    : Icons.thumb_up_rounded;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 1.1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 17, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_prettyKind(kind),
                style: GoogleFonts.dmSans(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: col.text),
                overflow: TextOverflow.ellipsis),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
                isReset
                    ? 'RESET'
                    : (isDeduct ? '− $amount' : '+ $amount'),
                style: GoogleFonts.dmSans(
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.4,
                    color: color)),
          ),
        ]),
        const SizedBox(height: 5),
        if (target.isNotEmpty && target != '*')
          Text('Target: $target',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(fontSize: 11, color: col.subtext)),
        if (note.isNotEmpty)
          Text(note,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
        const SizedBox(height: 3),
        Text(
          'By ${createdBy.isEmpty ? 'admin' : createdBy}'
          '${createdAt != null ? ' · ${TimeUtil.formatRelative(createdAt)}' : ''}',
          style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
        ),
      ]),
    );
  }

  String _prettyKind(String kind) {
    switch (kind) {
      case 'likes':
        return 'Added likes';
      case 'views':
        return 'Added views';
      case 'followers':
        return 'Added followers';
      case 'ghost_comments':
        return 'Added ghost comments';
      case 'likes_deduct':
        return 'Removed likes';
      case 'views_deduct':
        return 'Removed views';
      case 'followers_deduct':
        return 'Removed followers';
      case 'reset_post':
        return 'Post reset';
      case 'reset_user':
        return 'User reset';
      case 'reset_all':
        return 'Global reset';
      default:
        return kind;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 3 — earnings & growth analytics (defensive jsonb rendering)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildEarningsTab(AppColors col) {
    if (_loadingFinance) {
      return const Center(
          child: CircularProgressIndicator(color: AppConstants.goldColor));
    }
    return ListView(padding: const EdgeInsets.all(16), children: [
      _financeSection(
          col, 'Platform finance overview', 'admin_finance_overview()',
          _financeOverview, null),
      const SizedBox(height: 16),
      _financeSection(
          col, 'Writer earnings', 'admin_writer_earnings()',
          _writerEarnings, _writerEarningsError),
      const SizedBox(height: 16),
      _financeSection(
          col, 'Earnings summary', 'admin_earnings_summary()',
          _earningsSummary, _earningsSummaryError),
      const SizedBox(height: 24),
    ]);
  }

  Widget _financeSection(AppColors col, String title, String rpcLabel,
      Map<String, dynamic>? data, String? error) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 15.5,
                fontWeight: FontWeight.bold,
                color: col.text)),
        const SizedBox(height: 2),
        Text(rpcLabel,
            style: GoogleFonts.dmSans(
                fontSize: 9.5, color: col.muted, fontStyle: FontStyle.italic)),
        const SizedBox(height: 12),
        if (error != null)
          _emptyBox(col,
              'Not available right now — the RPC did not respond to a parameterless call.')
        else if (data == null || data.isEmpty)
          _emptyBox(col, 'No data returned')
        else
          _JsonbBlock(data: data, col: col, depth: 0),
      ]),
    );
  }

  Widget _emptyBox(AppColors col, String msg) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: col.border)),
      child: Center(
          child: Text(msg,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 12, color: col.muted))),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Defensive jsonb renderer — scalars become stat chips, maps become nested
// sections, lists become simple tables. Unknown shapes still render.
// ═══════════════════════════════════════════════════════════════════════════

class _JsonbBlock extends StatelessWidget {
  final Map<String, dynamic> data;
  final AppColors col;
  final int depth;

  const _JsonbBlock({required this.data, required this.col, this.depth = 0});

  String _prettyKey(String key) {
    final withSpaces = key.replaceAll('_', ' ').trim();
    return withSpaces.isEmpty
        ? key
        : withSpaces[0].toUpperCase() + withSpaces.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final scalars = <MapEntry<String, dynamic>>[];
    final maps = <MapEntry<String, dynamic>>[];
    final lists = <MapEntry<String, dynamic>>[];

    for (final e in data.entries) {
      final v = e.value;
      if (v is Map) {
        maps.add(e);
      } else if (v is List) {
        lists.add(e);
      } else if (v is num || v is bool || v is String) {
        scalars.add(e);
      }
      // null / exotic types are skipped defensively
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (scalars.isNotEmpty)
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: scalars.map(_scalarChip).toList(),
        ),
      for (final e in lists) ...[
        if (scalars.isNotEmpty) const SizedBox(height: 12),
        _listSection(e),
      ],
      for (final e in maps) ...[
        const SizedBox(height: 12),
        _mapSection(e),
      ],
    ]);
  }

  Widget _scalarChip(MapEntry<String, dynamic> e) {
    final v = e.value;
    final valueText = v is bool
        ? (v ? 'Yes' : 'No')
        : (v is num
            ? _fmtNum(v)
            : (v.toString().length > 40
                ? '${v.toString().substring(0, 40)}…'
                : v.toString()));
    return Container(
      constraints: const BoxConstraints(minWidth: 120),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: AppConstants.goldColor.withValues(alpha: 0.35)),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(valueText,
                style: GoogleFonts.dmSans(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: AppConstants.goldColor)),
            const SizedBox(height: 2),
            Text(_prettyKey(e.key),
                style: GoogleFonts.dmSans(
                    fontSize: 10, color: col.muted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ]),
    );
  }

  String _fmtNum(num v) {
    if (v == v.roundToDouble()) {
      return NumberFormat.decimalPattern().format(v.toInt());
    }
    return v.toStringAsFixed(2);
  }

  Widget _listSection(MapEntry<String, dynamic> e) {
    final list = (e.value as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    final scalarsOnly = e.value is List && list.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_prettyKey(e.key),
          style: GoogleFonts.dmSans(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: col.text)),
      const SizedBox(height: 6),
      if (scalarsOnly)
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: (e.value as List)
              .take(30)
              .map((v) => Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: col.inputFill,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(v.toString(),
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, color: col.subtext)),
                  ))
              .toList(),
        )
      else if (list.isEmpty)
        Text('Empty list',
            style: GoogleFonts.dmSans(
                fontSize: 10.5, color: col.muted, fontStyle: FontStyle.italic))
      else
        _JsonbTable(rows: list, col: col),
    ]);
  }

  Widget _mapSection(MapEntry<String, dynamic> e) {
    final map = Map<String, dynamic>.from(e.value as Map);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: col.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_prettyKey(e.key),
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: col.text)),
        const SizedBox(height: 8),
        _JsonbBlock(data: map, col: col, depth: depth + 1),
      ]),
    );
  }
}

class _JsonbTable extends StatelessWidget {
  final List<Map<String, dynamic>> rows;
  final AppColors col;

  const _JsonbTable({required this.rows, required this.col});

  @override
  Widget build(BuildContext context) {
    // Column set = union of the first few rows' keys (limited for sanity).
    final columns = <String>[];
    for (final r in rows.take(5)) {
      for (final k in r.keys) {
        if (!columns.contains(k)) columns.add(k);
      }
    }
    final shown = columns.take(6).toList();

    String cellText(dynamic v) {
      if (v == null) return '—';
      if (v is Map) return '${v.length} items';
      if (v is List) return '${v.length} items';
      final s = v.toString();
      final dt = DateTime.tryParse(s);
      if (dt != null) return DateFormat('d MMM y').format(dt.toLocal());
      return s.length > 28 ? '${s.substring(0, 28)}…' : s;
    }

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: col.border),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 34,
          dataRowMinHeight: 32,
          dataRowMaxHeight: 40,
          headingTextStyle: GoogleFonts.dmSans(
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: col.muted),
          dataTextStyle: GoogleFonts.dmSans(
              fontSize: 10.5, color: col.subtext),
          columnSpacing: 18,
          columns: [
            for (final c in shown)
              DataColumn(label: Text(c.replaceAll('_', ' '))),
          ],
          rows: [
            for (final r in rows.take(50))
              DataRow(cells: [
                for (final c in shown)
                  DataCell(Text(cellText(r[c]))),
              ]),
          ],
        ),
      ),
    );
  }
}
