import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/post_model.dart';
import '../services/reel_download_service.dart';
import '../utils/constants.dart';

/// Task 49 — TikTok-style global Byte-download progress pill.
///
/// [ReelDownloadController] is an app-wide singleton that runs the download
/// and exposes state; [ReelDownloadBanner] is mounted once at the app root
/// (MaterialApp builder) so the progress pill floats above EVERY screen —
/// exactly like TikTok's bottom download indicator.
class ReelDownloadController extends ChangeNotifier {
  ReelDownloadController._();
  static final ReelDownloadController instance = ReelDownloadController._();

  ReelDownloadUiState uiState = ReelDownloadUiState.hidden;
  String? reelId; // post currently downloading (null once finished)
  double progress = 0; // 0.0–1.0, negative = indeterminate
  ReelDownloadPhase phase = ReelDownloadPhase.downloading;
  String? message; // final success / failure text

  /// Task 51 — kept so a failed pill can RETRY the exact same Byte on tap.
  PostModel? _lastPost;

  /// Shabdika 3.0 — true while an audio→video save runs (drives the pill's
  /// labels); a failed audio job retries as an audio job.
  ///
  /// Rev 14 — generalised: [jobKind] says WHICH download the pill is
  /// running ('video' Byte · 'audio' audio→video · 'image' photo post ·
  /// 'post' rendered post PNG) and drives the labels + the retry type.
  bool isAudio = false;
  String jobKind = 'video';

  /// Rev 14 — the captured post PNG is kept so a failed 'post' job can
  /// retry without re-rendering the post detail view.
  Uint8List? _lastPostPng;

  /// Shabdika 3.0 — true while the native share sheet opens for the last
  /// download (drives the "Share to other apps" button's spinner).
  bool shareBusy = false;

  Timer? _hideTimer;

  bool get busy =>
      uiState == ReelDownloadUiState.running && reelId != null;

  /// Kicks off a download. Safe to spam — a busy controller ignores taps.
  Future<void> start(PostModel post) async {
    if (busy) return;
    _lastPost = post;
    _lastPostPng = null;
    _hideTimer?.cancel();
    isAudio = false;
    jobKind = 'video';
    uiState = ReelDownloadUiState.running;
    reelId = post.id;
    progress = 0;
    phase = ReelDownloadPhase.downloading;
    message = null;
    notifyListeners();
    try {
      await ReelDownloadService.instance.download(
        post,
        onProgress: (p, ph) {
          if (!busy) return;
          progress = p;
          phase = ph;
          notifyListeners();
        },
      );
      _finish(ReelDownloadUiState.done, 'Byte saved to your gallery 🎉');
    } on ReelDownloadException catch (e) {
      _finish(ReelDownloadUiState.failed, e.message);
    } catch (_) {
      _finish(ReelDownloadUiState.failed, 'Download failed — please try again');
    }
  }

  /// Shabdika 3.0 — audio posts save as a branded MP4 VIDEO (cover image or
  /// Shabdika logo background, audio as soundtrack, same watermark as Bytes)
  /// into the gallery. Same global progress pill, audio-specific labels.
  Future<void> startAudio(PostModel post) async {
    if (busy) return;
    _lastPost = post;
    _lastPostPng = null;
    _hideTimer?.cancel();
    isAudio = true;
    jobKind = 'audio';
    uiState = ReelDownloadUiState.running;
    reelId = post.id;
    progress = 0;
    phase = ReelDownloadPhase.downloading;
    message = null;
    notifyListeners();
    try {
      await ReelDownloadService.instance.downloadAudioAsVideo(
        post,
        onProgress: (p, ph) {
          if (!busy) return;
          progress = p;
          phase = ph;
          notifyListeners();
        },
      );
      _finish(ReelDownloadUiState.done, 'Audio saved as video to your gallery 🎉');
    } on ReelDownloadException catch (e) {
      _finish(ReelDownloadUiState.failed, e.message);
    } catch (_) {
      _finish(ReelDownloadUiState.failed, 'Download failed — please try again');
    }
  }

  /// Rev 14 — photo posts: fetches the ORIGINAL image, saves it to the
  /// Shabdika gallery album and keeps the persistent share copy — the SAME
  /// global pill and "Share to other apps" button as Byte downloads.
  Future<void> startImage(PostModel post) async {
    if (busy) return;
    _lastPost = post;
    _lastPostPng = null;
    _hideTimer?.cancel();
    isAudio = false;
    jobKind = 'image';
    uiState = ReelDownloadUiState.running;
    reelId = post.id;
    progress = 0;
    phase = ReelDownloadPhase.downloading;
    message = null;
    notifyListeners();
    try {
      await ReelDownloadService.instance.downloadImageFile(
        post,
        onProgress: (p, ph) {
          if (!busy) return;
          progress = p;
          phase = ph;
          notifyListeners();
        },
      );
      _finish(ReelDownloadUiState.done, 'Photo saved to your gallery 🎉');
    } on ReelDownloadException catch (e) {
      _finish(ReelDownloadUiState.failed, e.message);
    } catch (_) {
      _finish(ReelDownloadUiState.failed, 'Download failed — please try again');
    }
  }

  /// Rev 14 — text/poetry posts: the post detail screen renders the branded
  /// PNG ([png], gold logo badge burned in) and hands it here; it goes to
  /// the gallery AND the persistent share copy. A fast job — indeterminate
  /// pill progress, then the usual done state with the share button.
  Future<void> startPostPng(PostModel post, Uint8List png) async {
    if (busy) return;
    _lastPost = post;
    _lastPostPng = png;
    _hideTimer?.cancel();
    isAudio = false;
    jobKind = 'post';
    uiState = ReelDownloadUiState.running;
    reelId = post.id;
    progress = -1; // indeterminate
    phase = ReelDownloadPhase.saving;
    message = null;
    notifyListeners();
    try {
      await ReelDownloadService.instance.saveImageToGallery(png,
          name: 'shabdika_${post.id}.png');
      await ReelDownloadService.instance.persistShareBytes(png, 'png');
      _finish(ReelDownloadUiState.done, 'Post saved to your gallery 🎉');
    } on ReelDownloadException catch (e) {
      _finish(ReelDownloadUiState.failed, e.message);
    } catch (_) {
      _finish(ReelDownloadUiState.failed, 'Download failed — please try again');
    }
  }

  /// Task 51 — tap-to-retry on the failed pill (retries the same job type).
  Future<void> retry() async {
    final post = _lastPost;
    if (post == null || busy) return;
    switch (jobKind) {
      case 'audio':
        await startAudio(post);
        break;
      case 'image':
        await startImage(post);
        break;
      case 'post':
        final png = _lastPostPng;
        if (png != null) await startPostPng(post, png);
        break;
      default:
        await start(post);
    }
  }

  /// Shabdika 3.0 — "Share to other apps" on the finished pill: hands the
  /// ACTUAL downloaded file (watermarked MP4) to the native share sheet with
  /// the auto caption + clipboard copy. Never a link. Errors surface as a
  /// short hint on the pill instead of a snackbar (the banner has no
  /// Scaffold context — it floats at the app root).
  Future<void> shareDownloaded() async {
    if (shareBusy || uiState == ReelDownloadUiState.running) return;
    shareBusy = true;
    notifyListeners();
    try {
      await ReelDownloadService.instance.shareLastDownload();
      // Some apps drop pre-filled captions — tell the user the caption is
      // already on the clipboard so they can paste it there.
      _showHintThenHide('Caption copied — long-press to paste in the app');
    } on ReelDownloadException catch (e) {
      _showHintThenHide(e.message);
    } catch (_) {
      _showHintThenHide("Couldn't open the share sheet — please try again");
    } finally {
      shareBusy = false;
      notifyListeners();
    }
  }

  /// Swaps the pill's message for [hint], then hides the pill shortly after
  /// (cancelled instantly when a new download starts).
  void _showHintThenHide(String hint) {
    _hideTimer?.cancel();
    message = hint;
    notifyListeners();
    _hideTimer = Timer(const Duration(milliseconds: 3200), () {
      if (uiState != ReelDownloadUiState.running) {
        uiState = ReelDownloadUiState.hidden;
        notifyListeners();
      }
    });
  }

  void _finish(ReelDownloadUiState s, String msg) {
    uiState = s;
    message = msg;
    reelId = null;
    notifyListeners();
    _hideTimer?.cancel();
    _hideTimer = Timer(
      // Task 51: failures stay visible longer (7 s) so the user can read the
      // reason and tap the pill to retry — silent 3.8 s disappearance felt
      // like "nothing happens".
      // Shabdika 3.0: success stays 8 s — the "Share to other apps" option
      // needs to be noticed (and tappable) right after the download.
      Duration(milliseconds: s == ReelDownloadUiState.done ? 8000 : 7000),
      () {
        if (uiState == s) {
          uiState = ReelDownloadUiState.hidden;
          notifyListeners();
        }
      },
    );
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }
}

enum ReelDownloadUiState { hidden, running, done, failed }

class ReelDownloadBanner extends StatelessWidget {
  const ReelDownloadBanner({super.key});

  String _phaseLabel(ReelDownloadPhase phase) {
    final kind = ReelDownloadController.instance.jobKind;
    switch (phase) {
      case ReelDownloadPhase.downloading:
        switch (kind) {
          case 'audio':
            return 'Downloading audio…';
          case 'image':
            return 'Downloading photo…';
          case 'post':
            return 'Creating post image…';
          default:
            return 'Downloading Byte…';
        }
      case ReelDownloadPhase.watermarking:
        switch (kind) {
          case 'audio':
            return 'Creating Shabdika video…';
          case 'image':
            return 'Preparing photo…';
          case 'post':
            return 'Creating post image…';
          default:
            return 'Adding Shabdika watermark…';
        }
      case ReelDownloadPhase.saving:
        return 'Saving to gallery…';
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ReelDownloadController.instance,
      builder: (context, _) {
        final c = ReelDownloadController.instance;
        final visible = c.uiState != ReelDownloadUiState.hidden;
        final failed = c.uiState == ReelDownloadUiState.failed;
        final done = c.uiState == ReelDownloadUiState.done;
        final bottomInset = MediaQuery.of(context).padding.bottom;

        // NOTE: the app root (main.dart) already wraps this widget in a
        // Positioned(left/right/bottom) inside the global Stack — returning
        // another Positioned here would crash (ParentDataWidget error).
        // Task 51: the pill stops ignoring pointers ONLY in the failed state
        // so a tap retries the download; while running it never blocks swipes.
        // Shabdika 3.0: the DONE state also accepts pointers — the
        // "Share to other apps" button lives on the pill.
        return IgnorePointer(
          ignoring: !(failed || done),
          child: GestureDetector(
            onTap: failed ? () => c.retry() : null,
            child: SafeArea(
              top: false,
              child: AnimatedSlide(
                offset: visible ? Offset.zero : const Offset(0, 1.6),
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, bottomInset + 14),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: _pill(context, c),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _pill(BuildContext context, ReelDownloadController c) {
    final running = c.uiState == ReelDownloadUiState.running;
    final done = c.uiState == ReelDownloadUiState.done;
    final failed = c.uiState == ReelDownloadUiState.failed;

    final Color accent = done
        ? const Color(0xFF4ADE80)
        : failed
            ? const Color(0xFFFF6B6B)
            : AppConstants.goldColor;

    final String title = running
        ? _phaseLabel(c.phase)
        : (c.message ?? '');

    final showBar = running && c.progress >= 0;
    final showBarIndeterminate = running && c.progress < 0;

    return Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF1D1026).withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (running)
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                value: c.progress >= 0
                    ? c.progress.clamp(0.0, 1.0).toDouble()
                    : null,
                strokeWidth: 2.4,
                color: accent,
                backgroundColor: Colors.white24,
              ),
            )
          else
            Icon(
              done
                  ? Icons.check_circle_rounded
                  : Icons.error_outline_rounded,
              color: accent,
              size: 24,
            ),
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.dmSans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                if (showBar || showBarIndeterminate) ...[
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: LinearProgressIndicator(
                            value: showBar
                                ? c.progress.clamp(0.0, 1.0).toDouble()
                                : null,
                            minHeight: 4.5,
                            color: accent,
                            backgroundColor: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                      ),
                      if (showBar) ...[
                        const SizedBox(width: 10),
                        Text(
                          '${(c.progress.clamp(0.0, 1.0) * 100).round()}%',
                          style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                // Task 51 — the failed pill is tappable: tell the user.
                if (failed) ...[
                  const SizedBox(height: 5),
                  Text(
                    'Tap to try again',
                    style: GoogleFonts.dmSans(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ],
                // Shabdika 3.0 — right after a finished download: share the
                // ACTUAL watermarked file (never a link) to other apps with
                // the auto caption; the caption is also copied to the
                // clipboard for apps that ignore pre-filled text.
                if (done) ...[
                  const SizedBox(height: 9),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap:
                        c.shareBusy ? null : () => c.shareDownloaded(),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppConstants.goldColor
                              .withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (c.shareBusy)
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppConstants.goldColor,
                              ),
                            )
                          else
                            const Icon(
                              Icons.ios_share_rounded,
                              size: 15,
                              color: AppConstants.goldColor,
                            ),
                          const SizedBox(width: 7),
                          Text(
                            'Share to other apps',
                            style: GoogleFonts.dmSans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: AppConstants.goldColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
