// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// Task 54 — Admin review queue for age-restricted posts.
// Pending tab: preview + Approve / Reject (writes posts.review_status via the
// admin_review_post RPC, which also notifies the author).
// History tab: already-reviewed posts with their outcome.

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../models/post_model.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/image_util.dart';

class AgeReviewAdminPage extends StatefulWidget {
  const AgeReviewAdminPage({super.key});

  @override
  State<AgeReviewAdminPage> createState() => _AgeReviewAdminPageState();
}

class _AgeReviewAdminPageState extends State<AgeReviewAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tab;
  List<PostModel> _pending = [];
  List<PostModel> _reviewed = [];
  bool _loading = true;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final pending = await SupabaseService.instance.fetchPendingReviewPosts();
      final reviewed = await SupabaseService.instance.fetchReviewedPosts();
      if (!mounted) return;
      setState(() {
        _pending = pending;
        _reviewed = reviewed;
        _loading = false;
      });
    } catch (e) {
      debugPrint('AgeReviewAdmin load: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _review(PostModel post, bool approve) async {
    if (_busyId != null) return;
    setState(() => _busyId = post.id);
    try {
      await SupabaseService.instance.adminReviewPost(post.id, approve: approve);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            approve
                ? 'Post approved — the author has been notified 🎉'
                : 'Post rejected — the author has been notified.',
            style: GoogleFonts.dmSans(),
          ),
          behavior: SnackBarBehavior.floating,
          backgroundColor:
              approve ? Colors.green.shade700 : Colors.red.shade700,
        ),
      );
      await _load();
    } catch (e) {
      debugPrint('AgeReviewAdmin review: $e');
      if (!mounted) return;
      // Surface the REAL reason (PostgREST/RPC message) so failures are
      // diagnosable from the screen instead of a generic retry loop.
      final detail = e.toString().replaceAll('Exception: ', '').trim();
      final clipped =
          detail.length > 140 ? '${detail.substring(0, 140)}…' : detail;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Review action failed: $clipped',
              style: GoogleFonts.dmSans()),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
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
        title: Text('Age-restricted review',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold, color: col.text)),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh_rounded, color: col.text),
            onPressed: _load,
          ),
        ],
        bottom: TabBar(
          controller: _tab,
          labelColor: AppConstants.goldColor,
          unselectedLabelColor: col.muted,
          indicatorColor: AppConstants.goldColor,
          tabs: [
            Tab(text: 'Pending (${_pending.length})'),
            const Tab(text: 'History'),
          ],
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: AppConstants.goldColor))
          : TabBarView(
              controller: _tab,
              children: [
                _buildList(_pending, pending: true),
                _buildList(_reviewed, pending: false),
              ],
            ),
    );
  }

  Widget _buildList(List<PostModel> posts, {required bool pending}) {
    final col = AppColors.of(context);
    if (posts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
                pending
                    ? Icons.verified_rounded
                    : Icons.history_rounded,
                size: 44,
                color: col.muted.withOpacity(0.5)),
            const SizedBox(height: 10),
            Text(
              pending
                  ? 'No posts waiting for review'
                  : 'Nothing reviewed yet',
              style: GoogleFonts.dmSans(fontSize: 13, color: col.muted),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: AppConstants.goldColor,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: posts.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, i) =>
            _buildReviewCard(posts[i], pending: pending),
      ),
    );
  }

  Widget _buildReviewCard(PostModel post, {required bool pending}) {
    final col = AppColors.of(context);
    final hasImage = post.coverImageUrl != null &&
        post.coverImageUrl!.isNotEmpty;
    final busy = _busyId == post.id;

    return Container(
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Preview ──
          ClipRRect(
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(16)),
            child: SizedBox(
              height: 170,
              width: double.infinity,
              child: hasImage
                  ? Image(
                      image: ImageUtil.getImageProvider(post.coverImageUrl!),
                      fit: BoxFit.cover)
                  : Container(
                      color: AppConstants.inkColor,
                      padding: const EdgeInsets.all(16),
                      alignment: Alignment.center,
                      child: Text(
                        (post.content ?? '').isEmpty
                            ? (post.title ?? '(no text)')
                            : (post.content ?? ''),
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            height: 1.6,
                            color: Colors.white70),
                      ),
                    ),
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Author + meta row ──
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        post.authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: col.text),
                      ),
                    ),
                    _chip(_typeLabel(post.type), col),
                    const SizedBox(width: 6),
                    _chip('18+', col, accent: AppConstants.goldColor),
                  ],
                ),
                if ((post.caption ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    post.caption!.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        GoogleFonts.dmSans(fontSize: 12, color: col.muted),
                  ),
                ],
                if (!pending) ...[
                  const SizedBox(height: 8),
                  _chip(
                    post.isRejected ? 'Rejected' : 'Approved',
                    col,
                    accent: post.isRejected
                        ? const Color(0xFFEF5350)
                        : Colors.green.shade600,
                  ),
                ],
                if (pending) ...[
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 42,
                          child: ElevatedButton.icon(
                            onPressed:
                                busy ? null : () => _review(post, true),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green.shade600,
                              disabledBackgroundColor:
                                  Colors.green.shade300,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                            icon: busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white))
                                : const Icon(Icons.check_rounded,
                                    size: 18, color: Colors.white),
                            label: Text('Approve',
                                style: GoogleFonts.dmSans(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 42,
                          child: OutlinedButton.icon(
                            onPressed:
                                busy ? null : () => _review(post, false),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                  color: Colors.red.shade400, width: 1.4),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                            icon: Icon(Icons.close_rounded,
                                size: 18, color: Colors.red.shade400),
                            label: Text('Reject',
                                style: GoogleFonts.dmSans(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.red.shade400)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, AppColors col, {Color? accent}) {
    final c = accent ?? col.muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withOpacity(0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: GoogleFonts.dmSans(
            fontSize: 10, fontWeight: FontWeight.bold, color: c),
      ),
    );
  }

  String _typeLabel(String type) {
    switch (type) {
      case 'photo':
        return 'Photo';
      case 'reel':
        return 'Reel';
      case 'audio':
        return 'Voice';
      case 'poetry':
        return 'Poetry';
      default:
        return type;
    }
  }
}
