// ignore_for_file: deprecated_member_use, use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE Recordings browser
//
// Grid of saved live sessions (the in-app portion of each recording, per the
// admin-configured duration). Opening one plays it Bytes/Reels-style in the
// full-screen viewer. Failed "ready on cloud" recordings can be re-processed
// by the session hosts.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../../models/live_session_models.dart';
import '../../services/auth_service.dart';
import '../../services/live_service.dart';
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
          : _recordings!.isEmpty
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
            // Thumbnail.
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (s.thumbnailUrl != null && s.thumbnailUrl!.isNotEmpty)
                    SoulfulImage(imageUrl: s.thumbnailUrl, fit: BoxFit.cover)
                  else
                    Container(
                      color: col.inputFill,
                      child: Icon(Icons.videocam_rounded,
                          size: 40, color: col.ink.withValues(alpha: 0.25)),
                    ),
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
                ],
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
