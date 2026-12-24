// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE Recordings browser
//
// Grid of saved live sessions (the in-app portion of each recording, per the
// admin-configured duration). Opening one plays it Bytes/Reels-style in the
// full-screen viewer. Failed "ready on cloud" recordings can be re-processed
// by the session hosts and permanently dismissed with the ✕ button.
// Every card shows the recording's real thumbnail; older recordings without
// one are backfilled on the fly (frame extracted from the video), with a
// premium branded default as the fallback. Admins can delete any recording.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_thumbnail/video_thumbnail.dart';

import '../../models/live_session_models.dart';
import '../../services/auth_service.dart';
import '../../services/live_service.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/image_util.dart';
import '../../utils/time_util.dart';
import 'live_recording_viewer_screen.dart';

class LiveRecordingsScreen extends StatefulWidget {
  const LiveRecordingsScreen({super.key});

  @override
  State<LiveRecordingsScreen> createState() => _LiveRecordingsScreenState();
}

class _LiveRecordingsScreenState extends State<LiveRecordingsScreen> {
  List<LiveSession>? _recordings;
  List<LiveSession> _recoverable = [];
  Timer? _pendingPoll;
  bool _processing = false;
  bool get _isAdmin =>
      AuthService.instance.currentProfile?.role == 'admin';
  /// Sessions whose thumbnail extraction was already attempted once —
  /// prevents retry loops for recordings whose video can't yield a frame.
  final Set<String> _thumbTried = {};

  @override
  void initState() {
    super.initState();
    _load();
    _pendingPoll = Timer.periodic(
        const Duration(seconds: 20), (_) => unawaited(_load()));
  }

  Future<void> _load() async {
    final list = await LiveService.instance.savedRecordings();
    final recoverable = await LiveService.instance.myRecoverableRecordings();
    if (!mounted) return;
    setState(() {
      _recordings = list;
      _recoverable = recoverable;
    });
    unawaited(_backfillMissingThumbnails(list));
  }

  /// Older recordings saved before thumbnails were wired up get a real frame
  /// extracted from their video on first visit; the result is persisted via
  /// RPC so every device sees it from then on. Hosts and admins only.
  Future<void> _backfillMissingThumbnails(List<LiveSession> list) async {
    final me = AuthService.instance.currentProfile?.uid;
    var attempted = 0;
    for (final s in list) {
      if (attempted >= 4) return;
      if (_thumbTried.contains(s.id)) continue;
      _thumbTried.add(s.id);
      final hasThumb = s.thumbnailUrl != null && s.thumbnailUrl!.isNotEmpty;
      if (hasThumb) continue;
      if ((s.videoUrl ?? '').isEmpty) continue;
      if (s.hostUid != me && !_isAdmin) continue;
      attempted++;
      final url = await _extractThumbnail(s.videoUrl!);
      if (url == null) continue;
      final ok = await LiveService.instance.setRecordingThumbnail(s.id, url);
      if (ok) {
        await _load();
        return;
      }
    }
  }

  Future<String?> _extractThumbnail(String videoUrl) async {
    try {
      final bytes = await VideoThumbnail.thumbnailData(
        video: videoUrl,
        imageFormat: ImageFormat.JPEG,
        quality: 80,
        maxHeight: 720,
      );
      if (bytes == null || bytes.isEmpty) return null;
      final dir = await getTemporaryDirectory();
      final file = File(
          '${dir.path}/live_thumb_${DateTime.now().millisecondsSinceEpoch}.jpg')
        ..writeAsBytesSync(bytes);
      return await SupabaseService.instance
          .uploadMedia(file: file, path: 'covers', bucket: 'post_media');
    } catch (e) {
      debugPrint('LiveRecordingsScreen._extractThumbnail: $e');
      return null;
    }
  }

  Future<void> _processRecording(LiveSession session) async {
    if (_processing) return;
    _processing = true;
    final progress = ValueNotifier<(int, String)?>((0, 'Preparing…'));
    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog(
        backgroundColor: const Color(0xFF2C1338),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ValueListenableBuilder<(int, String)?>(
          valueListenable: progress,
          builder: (context, v, _) => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.restore_rounded,
                    color: AppConstants.goldColor, size: 36),
                const SizedBox(height: 12),
                Text('Restoring recording',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        fontSize: 15)),
                const SizedBox(height: 18),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: ((v?.$1 ?? 0) / 100).clamp(0.0, 1.0),
                    minHeight: 8,
                    backgroundColor: Colors.white12,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                        AppConstants.goldColor),
                  ),
                ),
                const SizedBox(height: 10),
                Text(v?.$2 ?? 'Working…',
                    style: GoogleFonts.dmSans(fontSize: 12, color: Colors.white70)),
              ],
            ),
          ),
        ),
      ),
    );
    final ok = await LiveService.instance.processRecording(session.id,
        onProgress: (p, s) => progress.value = (p, s));
    if (mounted) {
      final nav = Navigator.of(context, rootNavigator: true);
      if (nav.canPop()) nav.pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'Recording restored'
            : 'Could not restore the recording — try again later'),
        backgroundColor: ok ? AppConstants.inkColor : Colors.redAccent,
      ));
    }
    _processing = false;
    _load();
  }

  /// ✕ on a failed attempt: permanently hides it (server-side flag), so it
  /// never reappears after refresh or app restart. Saved recordings can't be
  /// dismissed this way — the server refuses.
  Future<void> _dismissAttempt(LiveSession s) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Dismiss failed recording?',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, fontSize: 17)),
        content: Text(
            '“${s.title}” will be removed from Recordings permanently and '
            'cannot be retried anymore. Saved recordings are not affected.',
            style: GoogleFonts.dmSans(fontSize: 13.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            child: const Text('Dismiss'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final ok = await LiveService.instance.dismissRecording(s.id);
    if (!mounted) return;
    if (ok) {
      setState(() => _recoverable.removeWhere((e) => e.id == s.id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Failed recording dismissed'),
        backgroundColor: AppConstants.inkColor,
      ));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Could not dismiss this attempt — try again later'),
        backgroundColor: Colors.redAccent,
      ));
    }
  }

  /// Admin control: delete any recording for everyone (video, thumbnail and
  /// chunks are removed server-side too).
  Future<void> _adminDelete(LiveSession s) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete recording?',
            style: GoogleFonts.dmSans(
                fontWeight: FontWeight.w800, fontSize: 17)),
        content: Text(
            '“${s.title}” by ${s.hostName} will be deleted for everyone, '
            'including its video and thumbnail. This cannot be undone.',
            style: GoogleFonts.dmSans(fontSize: 13.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final error = await LiveService.instance.deleteRecordingWithError(s.id);
    final ok = error == null;
    if (!mounted) return;
    if (ok) {
      setState(() => _recordings?.removeWhere((e) => e.id == s.id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Recording deleted'),
        backgroundColor: AppConstants.inkColor,
      ));
    } else {
      // Show the server's actual reason so a permission mismatch (owner vs
      // admin identity) is never hidden behind a generic message.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not delete the recording: $error'),
        backgroundColor: Colors.redAccent,
      ));
    }
  }

  /// Opens a YouTube episode link (deep link when installed, else browser).
  Future<void> _openYouTubeLink(String url) async {
    try {
      final ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open YouTube'),
            backgroundColor: Colors.redAccent));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open YouTube'),
            backgroundColor: Colors.redAccent));
      }
    }
  }

  @override
  void dispose() {
    _pendingPoll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text('Podcast Recordings',
            style: GoogleFonts.playfairDisplay(
                fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
      ),
      body: _recordings == null
          ? const Center(
              child: CircularProgressIndicator(color: AppConstants.goldColor))
          : _recordings!.isEmpty && _recoverable.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(40),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.movie_filter_rounded,
                            size: 56, color: col.ink.withValues(alpha: 0.25)),
                        const SizedBox(height: 16),
                        Text('No recordings yet',
                            style: GoogleFonts.dmSans(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: col.text)),
                        const SizedBox(height: 6),
                        Text(
                            'When a host records a podcast session, the saved episode appears here.',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.dmSans(
                                fontSize: 13, color: col.muted)),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                  children: [
                    // Restore cards for sessions whose cloud recording is
                    // waiting (e.g. the host closed the app before finishing).
                    for (final s in _recoverable)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _restoreCard(col, s),
                      ),
                    GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 0.62,
                      children: [
                        for (final s in _recordings!) _recordingCard(col, s),
                      ],
                    ),
                  ],
                ),
    );
  }

  Widget _restoreCard(AppColors col, LiveSession s) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          const Icon(Icons.restore_rounded, color: Colors.orange, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('"${s.title}" recording is waiting to be saved',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: col.text)),
                const SizedBox(height: 2),
                Text(
                    s.recordingStatus == 'failed'
                        ? 'The last attempt failed — tap retry'
                        : 'Tap to save the in-app portion now',
                    style: GoogleFonts.dmSans(
                        fontSize: 11, color: col.muted)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8)),
            onPressed: _processing ? null : () => _processRecording(s),
            child: Text(s.recordingStatus == 'failed' ? 'Retry' : 'Save',
                style: GoogleFonts.dmSans(
                    fontSize: 12, fontWeight: FontWeight.w800)),
          ),
          // Permanent dismiss (X) for failed attempts.
          const SizedBox(width: 4),
          SizedBox(
            width: 34,
            height: 34,
            child: IconButton(
              onPressed: () => _dismissAttempt(s),
              icon: const Icon(Icons.close_rounded, size: 19),
              color: col.muted,
              visualDensity: VisualDensity.compact,
              tooltip: 'Dismiss permanently',
            ),
          ),
        ],
      ),
    );
  }

  /// Premium branded fallback used whenever a recording has no thumbnail.
  Widget _defaultThumbnail() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3B1D5E), Color(0xFF8B5CF6)],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            right: -18,
            bottom: -14,
            child: Icon(Icons.podcasts_rounded,
                size: 110, color: Colors.white.withValues(alpha: 0.14)),
          ),
          Positioned(
            left: 10,
            bottom: 10,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.graphic_eq_rounded,
                    size: 13, color: Colors.white.withValues(alpha: 0.75)),
                const SizedBox(width: 4),
                Text('Shabdika Podcast',
                    style: GoogleFonts.dmSans(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white.withValues(alpha: 0.8))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _recordingCard(AppColors col, LiveSession s) {
    final date = s.endedAt ?? s.startedAt;
    final dateLabel = date == null
        ? ''
        : DateFormat('d MMM · hh:mm a').format(date);
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LiveRecordingViewerScreen(
            recordings: _recordings!,
            initialIndex: _recordings!.indexOf(s),
          ),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: col.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Thumbnail (real frame, or the branded default).
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (s.thumbnailUrl != null && s.thumbnailUrl!.isNotEmpty)
                    SoulfulImage(imageUrl: s.thumbnailUrl, fit: BoxFit.cover)
                  else
                    _defaultThumbnail(),
                  // Play glyph.
                  Center(
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.play_arrow_rounded,
                          color: Colors.white, size: 32),
                    ),
                  ),
                  // Duration chip.
                  if (s.recordingDurationSeconds != null && s.recordingDurationSeconds! > 0)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                            _fmtDuration(s.recordingDurationSeconds!),
                            style: GoogleFonts.dmSans(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white)),
                      ),
                    ),
                  if (s.hasFullEpisode)
                    Positioned(
                      left: 8,
                      top: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.smart_display_rounded,
                                size: 11, color: Colors.white),
                            const SizedBox(width: 3),
                            Text('Full episode',
                                style: GoogleFonts.dmSans(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white)),
                          ],
                        ),
                      ),
                    ),
                  // Admin control: delete any recording.
                  if (_isAdmin)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: _DeleteBadge(onTap: () => _adminDelete(s)),
                    ),
                ],
              ),
            ),
            // The client's requirement, verbatim: below the thumbnail, the
            // "visit YouTube" button for every episode that lives there.
            if (s.hasFullEpisode)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                child: SizedBox(
                  width: double.infinity,
                  height: 34,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.redAccent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    icon: const Icon(Icons.smart_display_rounded, size: 15),
                    label: Text('To watch the full podcast, visit YouTube',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5, fontWeight: FontWeight.w800)),
                    onPressed: () => _openYouTubeLink(s.youtubeUrl!),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: col.text)),
                  const SizedBox(height: 3),
                  Text('by ${s.hostName} · $dateLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 11, color: col.muted)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.favorite_rounded,
                          size: 13, color: Colors.redAccent),
                      const SizedBox(width: 3),
                      Text('${s.likesCount}',
                          style: GoogleFonts.dmSans(
                              fontSize: 11, color: col.muted)),
                      const SizedBox(width: 10),
                      Icon(Icons.chat_bubble_rounded,
                          size: 13, color: col.muted),
                      const SizedBox(width: 3),
                      Text('${s.commentsCount}',
                          style: GoogleFonts.dmSans(
                              fontSize: 11, color: col.muted)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _fmtDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    if (m >= 60) {
      return '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

/// Small circular delete control for admins, readable over any thumbnail.
class _DeleteBadge extends StatelessWidget {
  const _DeleteBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          shape: BoxShape.circle,
        ),
        child: const Icon(Icons.delete_forever_rounded,
            size: 16, color: Colors.white),
      ),
    );
  }
}
