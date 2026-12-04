// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Growth & Earnings Management
//
// Mirrors BoostPlansAdminPage conventions. Wired to the deployed growth RPCs:
//   • Simulated engagement (clearly labeled TEST DATA):
//       admin_add_engagement_boost(p_post_id, p_likes, p_views) /
//       admin_deduct_engagement_boost(p_post_id, p_likes, p_views)
//       admin_add_followers_boost(p_uid, p_count) /
//       admin_deduct_followers_boost(p_uid, p_count)
//     Posts are picked by pasting an ID or searching the posts table by
//     title; users are picked with the same ilike search as the Gold grant
//     dialog.
//   • Simulated metrics log — admin_list_injections(p_limit): every row is
//     always labeled SIMULATED (never shown to users as genuine engagement).
//   • Earnings & growth analytics — admin_finance_overview(),
//     admin_writer_earnings() and admin_earnings_summary() rendered
//     defensively (scalars → stat chips, lists → tables, maps → sections).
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

  bool _loadingInjections = true;
  List<Map<String, dynamic>> _injections = const [];

  Map<String, dynamic>? _financeOverview;
  Map<String, dynamic>? _writerEarnings;
  Map<String, dynamic>? _earningsSummary;
  String? _writerEarningsError;
  String? _earningsSummaryError;
  bool _loadingFinance = true;

  bool _applyingPost = false;
  bool _applyingFollowers = false;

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
    // Optional RPCs — render what comes back, surface a quiet note otherwise.
    try {
      final res = await _sb.rpc('admin_writer_earnings');
      if (!mounted) return;
      setState(() => _writerEarnings =
          res is Map ? Map<String, dynamic>.from(res) : null);
    } catch (e) {
      if (mounted) {
        setState(() => _writerEarningsError = e.toString());
      }
    }
    try {
      final res = await _sb.rpc('admin_earnings_summary');
      if (!mounted) return;
      setState(() => _earningsSummary =
          res is Map ? Map<String, dynamic>.from(res) : null);
    } catch (e) {
      if (mounted) {
        setState(() => _earningsSummaryError = e.toString());
      }
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // POST PICKER — paste an ID or search posts by title (posts table select)
  // ─────────────────────────────────────────────────────────────────────────

  Future<Map<String, dynamic>?> _pickPost() async {
    final qCtrl = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? error;
    Map<String, dynamic>? picked;

    final uuidRe = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> search() async {
            final q = qCtrl.text.trim();
            if (q.isEmpty) {
              setD(() => error = 'Paste a post ID or type a title');
              return;
            }
            setD(() {
              searching = true;
              error = null;
            });
            try {
              if (uuidRe.hasMatch(q)) {
                final rows = await _sb
                    .from('posts')
                    .select('id,title,type,likes_count,views_count,user_id')
                    .eq('id', q)
                    .limit(1);
                setD(() {
                  results = (rows as List)
                      .map((r) => Map<String, dynamic>.from(r))
                      .toList();
                  searching = false;
                  if (results.isEmpty) error = 'No post with this ID';
                });
              } else {
                final rows = await _sb
                    .from('posts')
                    .select('id,title,type,likes_count,views_count,user_id')
                    .ilike('title', '%$q%')
                    .limit(10);
                setD(() {
                  results = (rows as List)
                      .map((r) => Map<String, dynamic>.from(r))
                      .toList();
                  searching = false;
                  if (results.isEmpty) error = 'No posts matched that title';
                });
              }
            } catch (e) {
              setD(() {
                searching = false;
                error = 'Search failed: $e';
              });
            }
          }

          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text('Pick a post',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19, fontWeight: FontWeight.bold)),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(
                    controller: qCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Post ID or title',
                      helperText:
                          'Paste the post ID for an exact match, or search by title',
                      suffixIcon: Icon(Icons.search_rounded),
                    ),
                    onSubmitted: (_) => search(),
                  ),
                  const SizedBox(height: 8),
                  if (searching)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else if (error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(error!,
                          style: GoogleFonts.dmSans(
                              fontSize: 12, color: Colors.redAccent)),
                    )
                  else
                    ...results.map((r) => ListTile(
                          dense: true,
                          leading: Icon(
                            (r['type']?.toString() == 'reel')
                                ? Icons.movie_rounded
                                : Icons.article_rounded,
                            size: 20,
                            color: AppConstants.goldColor,
                          ),
                          title: Text(
                            (r['title']?.toString().isNotEmpty == true)
                                ? r['title'].toString()
                                : 'Untitled ${r['type'] ?? 'post'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 13, fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            '${r['id']} · ${(r['likes_count'] as num?)?.toInt() ?? 0} likes · ${(r['views_count'] as num?)?.toInt() ?? 0} views',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 10.5, color: Colors.grey),
                          ),
                          onTap: () {
                            picked = r;
                            Navigator.pop(ctx, true);
                          },
                        )),
                ]),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
            ],
          );
        },
      ),
    );
    if (ok != true) return null;
    return picked;
  }

  Future<void> _postBoostDialog({required bool add}) async {
    final post = await _pickPost();
    if (post == null || !mounted) return;
    final postId = post['id']?.toString() ?? '';
    final title = (post['title']?.toString().isNotEmpty == true)
        ? post['title'].toString()
        : 'Untitled post';

    final likesCtrl = TextEditingController();
    final viewsCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(add ? 'Simulate engagement' : 'Remove simulated engagement',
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
              'Current: ${(post['likes_count'] as num?)?.toInt() ?? 0} likes · ${(post['views_count'] as num?)?.toInt() ?? 0} views',
              style: GoogleFonts.dmSans(fontSize: 11, color: Colors.grey)),
          const SizedBox(height: 12),
          TextField(
            controller: likesCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
                labelText: 'Likes to ${add ? 'add' : 'deduct'} (0 = none)'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: viewsCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
                labelText: 'Views to ${add ? 'add' : 'deduct'} (0 = none)'),
          ),
          const SizedBox(height: 10),
          Text(
            'SIMULATED / TEST DATA — recorded in the admin metrics log, never shown to users as genuine engagement.',
            style: GoogleFonts.dmSans(
                fontSize: 10.5,
                color: Colors.orange,
                fontWeight: FontWeight.w600),
          ),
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
            child: Text(add ? 'Apply' : 'Deduct'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final likes = int.tryParse(likesCtrl.text.trim()) ?? 0;
    final views = int.tryParse(viewsCtrl.text.trim()) ?? 0;
    if (likes < 0 || views < 0 || (likes == 0 && views == 0)) {
      _toast('Enter a positive likes / views amount', error: true);
      return;
    }

    setState(() => _applyingPost = true);
    try {
      await _sb.rpc(
        add ? 'admin_add_engagement_boost' : 'admin_deduct_engagement_boost',
        params: {
          'p_post_id': postId,
          'p_likes': likes,
          'p_views': views,
        },
      );
      _toast(
          '${add ? 'Added' : 'Deducted'} $likes likes / $views views — logged as simulated');
      await _loadInjections();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applyingPost = false);
    }
  }

  Future<void> _followersBoostDialog({required bool add}) async {
    // User search — same pattern as the Gold grant dialog.
    final qCtrl = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? error;
    Map<String, dynamic>? picked;

    final pickedUser = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> search() async {
            final q = qCtrl.text.trim().replaceAll(',', ' ').trim();
            if (q.length < 2) {
              setD(() => error = 'Type at least 2 characters');
              return;
            }
            setD(() {
              searching = true;
              error = null;
            });
            try {
              final rows = await _sb
                  .from('users')
                  .select('uid,display_name,username,email,photo_url')
                  .or('username.ilike.%$q%,email.ilike.%$q%,display_name.ilike.%$q%')
                  .limit(10);
              setD(() {
                results = (rows as List)
                    .map((r) => Map<String, dynamic>.from(r))
                    .toList();
                searching = false;
                if (results.isEmpty) error = 'No users matched';
              });
            } catch (e) {
              setD(() {
                searching = false;
                error = 'Search failed: $e';
              });
            }
          }

          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text('Pick a user',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19, fontWeight: FontWeight.bold)),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(
                    controller: qCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Find user — username / email / name',
                      suffixIcon: Icon(Icons.search_rounded),
                    ),
                    onSubmitted: (_) => search(),
                  ),
                  const SizedBox(height: 8),
                  if (searching)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else if (error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(error!,
                          style: GoogleFonts.dmSans(
                              fontSize: 12, color: Colors.redAccent)),
                    )
                  else
                    ...results.map((r) => ListTile(
                          dense: true,
                          leading: const Icon(Icons.person_rounded, size: 20),
                          title: Text(
                              r['display_name']?.toString() ??
                                  r['username']?.toString() ??
                                  'User',
                              style: GoogleFonts.dmSans(
                                  fontSize: 13, fontWeight: FontWeight.bold)),
                          subtitle: Text(
                              '@${r['username'] ?? ''} · ${r['email'] ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 11, color: Colors.grey)),
                          onTap: () {
                            picked = r;
                            Navigator.pop(ctx, true);
                          },
                        )),
                ]),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
            ],
          );
        },
      ),
    );
    if (pickedUser != true || picked == null || !mounted) return;

    // `picked` is mutated inside the dialog closure, so Dart cannot promote
    // it — assert non-null into a local copy first.
    final user = picked!;
    final uid = user['uid']?.toString() ?? '';
    final name = user['display_name']?.toString() ??
        user['username']?.toString() ??
        'User';
    final countCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
            add ? 'Simulate followers' : 'Remove simulated followers',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name,
              style: GoogleFonts.dmSans(
                  fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          TextField(
            controller: countCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
                labelText: 'Followers to ${add ? 'add' : 'deduct'}'),
          ),
          const SizedBox(height: 10),
          Text(
            'SIMULATED / TEST DATA — recorded in the admin metrics log, never shown to users as genuine engagement.',
            style: GoogleFonts.dmSans(
                fontSize: 10.5,
                color: Colors.orange,
                fontWeight: FontWeight.w600),
          ),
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
            child: Text(add ? 'Add' : 'Deduct'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final count = int.tryParse(countCtrl.text.trim()) ?? 0;
    if (count <= 0) {
      _toast('Enter a positive follower count', error: true);
      return;
    }

    setState(() => _applyingFollowers = true);
    try {
      await _sb.rpc(
        add ? 'admin_add_followers_boost' : 'admin_deduct_followers_boost',
        params: {'p_uid': uid, 'p_count': count},
      );
      _toast(
          '${add ? 'Added' : 'Deducted'} $count followers — logged as simulated');
      await _loadInjections();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _applyingFollowers = false);
    }
  }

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
          Text('Simulated metrics (test data) • earnings analytics',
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
          Tab(text: 'Simulated Engagement'),
          Tab(text: 'Metrics Log'),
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
  // TAB 1 — simulated engagement
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildEngagementTab(AppColors col) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      _simulatedBanner(),
      const SizedBox(height: 14),
      _simCard(
        col,
        icon: Icons.thumb_up_alt_rounded,
        title: 'Post engagement',
        subtitle:
            'Add or remove simulated likes / views on any post. Test data only.',
        busy: _applyingPost,
        actions: [
          ('Apply likes / views', Icons.add_rounded, () => _postBoostDialog(add: true)),
          ('Deduct likes / views', Icons.remove_rounded,
              () => _postBoostDialog(add: false)),
        ],
      ),
      const SizedBox(height: 12),
      _simCard(
        col,
        icon: Icons.person_add_alt_rounded,
        title: 'Followers',
        subtitle:
            'Add or remove simulated followers for a user. Test data only.',
        busy: _applyingFollowers,
        actions: [
          ('Add followers', Icons.person_add_rounded,
              () => _followersBoostDialog(add: true)),
          ('Deduct followers', Icons.person_remove_rounded,
              () => _followersBoostDialog(add: false)),
        ],
      ),
      const SizedBox(height: 14),
      Text(
        'Every action is written to the admin metrics log with a simulated flag so administrative records always identify simulated engagement and it is never presented to users as genuine.',
        style: GoogleFonts.dmSans(fontSize: 11, color: col.muted, height: 1.5),
      ),
    ]);
  }

  Widget _simCard(AppColors col,
      {required IconData icon,
      required String title,
      required String subtitle,
      required bool busy,
      required List<(String, IconData, VoidCallback)> actions}) {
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
              color: Colors.orange.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: Colors.orange, size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: GoogleFonts.dmSans(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: col.text)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: GoogleFonts.dmSans(
                          fontSize: 11, color: col.muted)),
                ]),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: i == 0 ? AppConstants.goldColor : Colors.redAccent,
                  side: BorderSide(
                      color: (i == 0
                              ? AppConstants.goldColor
                              : Colors.redAccent)
                          .withValues(alpha: 0.5)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: busy ? null : actions[i].$3,
                icon: Icon(actions[i].$2, size: 17),
                label: Text(actions[i].$1,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        ]),
      ]),
    );
  }

  Widget _simulatedBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.55)),
      ),
      child: Row(children: [
        const Icon(Icons.science_rounded, color: Colors.orange, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'SIMULATED / TEST DATA — everything in this section is synthetic. It is clearly identified in administrative records and never shown to users as genuine engagement.',
            style: GoogleFonts.dmSans(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Colors.orange.shade800,
                height: 1.4),
          ),
        ),
      ]),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TAB 2 — simulated metrics log (admin_list_injections)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildInjectionsTab(AppColors col) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: _simulatedBanner(),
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
                          'No simulated metrics logged yet — actions you take above appear here'),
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
    final isLikes = kind.toLowerCase().contains('like');
    final isViews = kind.toLowerCase().contains('view');
    final isFollower = kind.toLowerCase().contains('follow');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: Colors.orange.withValues(alpha: 0.35), width: 1.1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(
            isFollower
                ? Icons.person_add_alt_rounded
                : (isViews
                    ? Icons.visibility_rounded
                    : (isLikes
                        ? Icons.thumb_up_rounded
                        : Icons.science_rounded)),
            size: 17,
            color: Colors.orange,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(kind.isEmpty ? 'Simulated metric' : kind,
                style: GoogleFonts.dmSans(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: col.text),
                overflow: TextOverflow.ellipsis),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text('SIMULATED',
                style: GoogleFonts.dmSans(
                    fontSize: 8.5,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.6,
                    color: Colors.orange.shade800)),
          ),
        ]),
        const SizedBox(height: 5),
        Text(
            '${amount >= 0 ? '+' : ''}$amount ${isFollower ? 'followers' : 'engagement'}'
            '${target.isNotEmpty ? ' → target ${target.length > 24 ? '${target.substring(0, 24)}…' : target}' : ''}',
            style: GoogleFonts.dmSans(fontSize: 11.5, color: col.subtext)),
        const SizedBox(height: 3),
        Text(
          'By ${createdBy.isEmpty ? 'admin' : createdBy}'
          '${createdAt != null ? ' · ${TimeUtil.formatRelative(createdAt)}' : ''}'
          '${note.isNotEmpty ? ' · $note' : ''}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
        ),
      ]),
    );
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
