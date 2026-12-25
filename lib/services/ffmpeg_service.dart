// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_video/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_video/return_code.dart';
import 'package:path_provider/path_provider.dart';

/// One host clip of a recorded live session.
///
/// [offsetSec] is the clip's start on the session timeline (0 = the moment the
/// main host pressed Record). [audioOnly] clips (camera was off) contribute
/// audio only — they get no grid cell.
class LiveChunkInput {
  final String path;
  final double offsetSec;
  final bool audioOnly;

  const LiveChunkInput({
    required this.path,
    required this.offsetSec,
    this.audioOnly = false,
  });
}

class FFmpegService {
  static final FFmpegService _instance = FFmpegService._internal();
  factory FFmpegService() => _instance;
  FFmpegService._internal();

  bool _isProcessing = false;

  /// Waits up to [stealAfter] for the running FFmpeg job to finish; if it is
  /// still busy after that (a crashed/stuck session), the running session is
  /// force-cancelled and the lock is taken. Without this, a stuck trim of one
  /// clip would block the recording merge forever (`_isProcessing` held).
  Future<void> _acquire({Duration stealAfter = const Duration(seconds: 10)}) async {
    final sw = Stopwatch()..start();
    while (_isProcessing && sw.elapsed < stealAfter) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (_isProcessing) {
      try {
        await FFmpegKit.cancel();
      } catch (_) {}
      _isProcessing = false;
    }
    _isProcessing = true;
  }

  /// Runs [command] with a hard [timeout]: on timeout the session is
  /// cancelled and `false` returned — an FFmpeg session can silently never
  /// complete on some devices, which used to freeze the recording pipeline
  /// with no way out.
  Future<bool> _runSession(String command, Duration timeout) async {
    final session = await FFmpegKit.execute(command);
    try {
      final code = await session
          .getReturnCode()
          .timeout(timeout, onTimeout: () {
        try {
          FFmpegKit.cancel(session.getSessionId());
        } catch (_) {}
        throw TimeoutException('FFmpeg session exceeded $timeout');
      });
      return ReturnCode.isSuccess(code);
    } catch (e) {
      print('FFmpeg: session failed/timed out: $e');
      return false;
    }
  }

  // ── Shabdika 3.0 LIVE — video helpers for the recording pipeline ──────────

  /// Duration of a media file in seconds (0 when it cannot be probed).
  ///
  /// FFprobeKit's MediaInformation.getDuration() already returns SECONDS
  /// (the same reading reel_download_service uses for its burn progress —
  /// verified against real device probes). Dividing it by 1000 used to turn
  /// every 60-second clip into "0 seconds", which made the live-recording
  /// chunk uploader silently drop EVERY clip and fail all podcast recordings
  /// with "No host clips were received".
  Future<int> probeDurationSeconds(String path) async {
    try {
      final session = await FFprobeKit.getMediaInformation(path);
      final info = await session.getMediaInformation();
      final seconds = double.tryParse(info?.getDuration() ?? '');
      if (seconds == null || seconds <= 0) return 0;
      return seconds.round();
    } catch (e) {
      print('FFmpeg: probeDurationSeconds failed: $e');
      return 0;
    }
  }

  /// Shabdika 3.0 — TRUE when [path] really contains a video stream,
  /// FALSE when it does not, NULL when the probe itself failed (callers then
  /// fall back to the camera flag they already have).
  ///
  /// The recording merge used to trust each host's "camera was on" flag.
  /// A clip recorded while the camera was off (or that Zego wrote without
  /// usable video) was still treated as a video input — the grid merge then
  /// failed and the recording fell back to a single host, so one
  /// participant's video silently vanished. Probing the FILE makes the
  /// merge layout always match reality, in both directions.
  Future<bool?> hasVideoStream(String path) async {
    try {
      final session = await FFprobeKit.getMediaInformation(path);
      final info = await session.getMediaInformation();
      final streams = info?.getStreams();
      if (streams == null) return null;
      return streams.any((s) => s.getType() == 'video');
    } catch (e) {
      print('FFmpeg: hasVideoStream probe failed: $e');
      return null;
    }
  }

  /// Shabdika 3.0 rev 14 (green-line fix, layer 2) — FULL DECODE TEST.
  ///
  /// Decodes every frame of [path] into a null sink with `-v error` and
  /// reports whether the bitstream is CLEAN. This catches the corruption
  /// class that a plain container probe misses: broken/truncated GOPs,
  /// missing reference frames and packet-level damage — exactly the
  /// artifacts that turn into green/grey bands when the clip is later
  /// stream-copied (`-c copy`) or re-encoded (the decoder renders the
  /// damaged GOPs and the encoder bakes them into the output).
  ///
  /// Returns TRUE when the file decodes without errors, FALSE when decode
  /// errors were found, NULL when the test itself could not run (callers
  /// then keep their existing fallback order).
  ///
  /// [timeout] bounds the decode test — the default 60 s is fine for short
  /// clips; long recordings (a 60-min single-host chunk) need a longer bound
  /// or the gate would silently time out and skip, exactly the recordings
  /// where a damaged bitstream matters the most.
  Future<bool?> validateVideo(String path,
      {Duration timeout = const Duration(seconds: 60)}) async {
    try {
      final session = await FFmpegKit.execute('-v error -i "$path" -f null -')
          .timeout(timeout, onTimeout: () {
        throw TimeoutException('validateVideo exceeded $timeout');
      });
      final code = await session.getReturnCode();
      if (!ReturnCode.isSuccess(code)) return false;
      final output = (await session.getAllLogsAsString()) ?? '';
      // `-v error` prints ONLY decode problems — any output means damage.
      return output.trim().isEmpty;
    } catch (e) {
      print('FFmpeg: validateVideo failed: $e');
      return null;
    }
  }

  /// Merges the per-host clips of one live session into the final grid video.
  ///
  /// Layout mirrors the live room exactly:
  ///   1 host  → full frame · 2 hosts → full-width halves (top/bottom)
  ///   3 hosts → 2x2 grid, bottom-right empty · 4 hosts → 2x2 grid
  /// Audio-only clips are mixed into the soundtrack without a cell.
  ///
  /// Every clip is aligned on the session timeline via [LiveChunkInput.
  /// offsetSec]: video gets a black lead-in, audio gets silence lead-in, so
  /// all hosts stay in perfect sync regardless of when they joined.
  ///
  /// IMPORTANT: the inputs are raw camera/mic captures — the merged file can
  /// never contain app UI, buttons or comments by construction.
  ///
  /// [maxSeconds] caps the output length (the admin-configured in-app
  /// portion); pass null to keep everything (the full YouTube episode).
  ///
  /// [onProgress] receives 0.0..1.0 from the encoder's actual processed-time
  /// statistics while the session runs (0 when unknown).
  ///
  /// Filter graph (validated on FFmpeg 7.1 — the app bundles 7.1.1):
  ///  video: scale→pad→setsar→fps→tpad(lead)→tpad(clone tail)→setpts
  ///  audio: aresample→stereo→adelay(lead silence)→apad
  ///  grid:  xstack (fill=black) · mix: amix(normalize=0)
  Future<bool> mergeLiveGrid({
    required List<LiveChunkInput> chunks,
    required String outputPath,
    int outW = 720,
    int outH = 1280,
    int? maxSeconds,
    void Function(double fraction)? onProgress,
  }) async {
    await _acquire();
    if (chunks.isEmpty) return false;
    _isProcessing = true;
    try {
      final videoChunks =
          chunks.where((c) => !c.audioOnly).toList();

      // Cell geometry per the live-room grid.
      int cellW = outW, cellH = outH;
      String? layout;
      if (videoChunks.length == 2) {
        cellW = outW;
        cellH = outH ~/ 2;
        layout = '0_0|0_h0';
      } else if (videoChunks.length >= 3) {
        cellW = outW ~/ 2;
        cellH = outH ~/ 2;
        layout = videoChunks.length == 3
            ? '0_0|w0_0|0_h0'
            : '0_0|w0_0|0_h0|w0_h0';
      }

      final chains = <String>[];
      final videoLabels = <String>[];
      final audioLabels = <String>[];

      // Shabdika 3.0 rev 15 (green-line fix) — MERGE INPUT GATE. The chunk
      // that reaches this merge may have been encoded by ANY app version,
      // including builds that ran device hardware encoders (the Samsung
      // Galaxy A52s 5G / Android 14 class produces damaged GOPs there — the
      // green horizontal bands). submitMyChunk already gates the host's own
      // upload; THIS gate covers every other path (legacy chunks, restored
      // sessions, co-host clips uploaded before the upgrade): any video
      // input that fails the full decode test is re-encoded clean BEFORE the
      // filter graph, so damaged frames can never be baked into the final
      // recording. Audio-only inputs are pure containers for the soundtrack.
      final tmpDir = (await getTemporaryDirectory()).path;
      final effectivePaths = <String>[];
      for (var i = 0; i < chunks.length; i++) {
        var path = chunks[i].path;
        if (!chunks[i].audioOnly) {
          final cleaned = await _sanitizeMergeInput(
              chunks[i].path, '$tmpDir/live_merge_clean_${i}_${DateTime.now().millisecondsSinceEpoch}.mp4');
          if (cleaned != null) path = cleaned;
        }
        effectivePaths.add(path);
      }
      int vIdx = 0;
      int aIdx = 0;
      for (var i = 0; i < chunks.length; i++) {
        final c = chunks[i];
        final off = c.offsetSec < 0 ? 0.0 : c.offsetSec;
        if (!c.audioOnly) {
          // Shabdika 3.0 green-line fix: `force_divisible_by=2` guarantees
          // EVEN intermediate dimensions (a source like 1280x720 scaled into
          // a 720x640 cell lands at 720x405 — an odd height that yuv420p
          // cannot represent cleanly; the broken chroma shows up as the
          // infamous green line on many decoders while others tolerate it).
          // `format=yuv420p` also normalizes full-range yuvj420p captures
          // before the heavy filters run.
          chains.add(
              '[$i:v]scale=$cellW:$cellH:force_original_aspect_ratio=decrease:force_divisible_by=2:out_range=tv,'
              'pad=$cellW:$cellH:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p,'
              'fps=15,'
              'tpad=start_mode=add:start_duration=$off,'
              'tpad=stop_mode=clone:stop_duration=7200,'
              'setpts=PTS-STARTPTS[v$vIdx]');
          videoLabels.add('[v$vIdx]');
          vIdx++;
        }
        chains.add(
            '[$i:a]aresample=44100,'
            'aformat=sample_fmts=fltp:channel_layouts=stereo,'
            'adelay=${(off * 1000).round()}:all=1,apad[a$aIdx]');
        audioLabels.add('[a$aIdx]');
        aIdx++;
      }

      // Compose the video output.
      if (videoChunks.length >= 2) {
        chains.add('${videoLabels.join()}'
            'xstack=inputs=${videoChunks.length}:layout=$layout:fill=black[vout]');
      } else if (videoChunks.length == 1) {
        chains.add('${videoLabels.first}null[vout]');
      } else {
        // No camera on anywhere — black video with the mixed soundtrack.
        chains.add('color=black:s=$outW:$outH:r=15[bg]');
        chains.add('[bg]null[vout]');
      }

      // Compose the audio output.
      if (audioLabels.length == 1) {
        chains.add('${audioLabels.first}anull[aout]');
      } else {
        chains.add('${audioLabels.join()}'
            'amix=inputs=${audioLabels.length}:duration=longest:'
            'dropout_transition=0:normalize=0[aout]');
      }

      final filter = chains.join(';');
      final trimArg =
          (maxSeconds != null && maxSeconds > 0) ? '-t $maxSeconds ' : '';

      // Encoder ladder — libx264 when present, then openh264, then the
      // always-available native mpeg4 encoder.
      // Shabdika 3.0 bandwidth work: the old encode (ultrafast, fixed
      // 1600k) produced ~12.7 MB per minute of podcast. CRF 27 with a
      // 1200k cap keeps talking-heads content visually identical at 15 fps
      // while roughly HALVING the merged file — and the recording is what
      // every viewer downloads, so this is the biggest in-app egress lever.
      // Green-line fix (rev 14): the libx264 entry is pinned to H.264
      // BASELINE profile — baseline forbids B-frames, which is the flavor
      // every Android hardware decoder (including the buggy Samsung A52s
      // class of chipsets) decodes cleanly. High-profile B-frame streams
      // are what certain gallery players / device decoders render with
      // green horizontal corruption bands.
      final encoders = [
        '-c:v libx264 -preset superfast -profile:v baseline -level 3.1 '
            '-g 30 -crf 27 -maxrate 1200k -bufsize 2400k',
        '-c:v libopenh264 -b:v 1200k',
        '-c:v mpeg4 -b:v 1400k',
      ];
      for (final enc in encoders) {
        final command = '-y ${effectivePaths.map((p) => '-i "$p"').join(' ')} '
            '-filter_complex "$filter" '
            '-map "[vout]" -map "[aout]" -r 15 $enc -pix_fmt yuv420p '
            '-color_range tv '
            '-c:a aac -b:a 96k -ar 44100 '
            '-movflags +faststart $trimArg"$outputPath"';
        print('FFmpeg: mergeLiveGrid → ${videoChunks.length} video / '
            '${chunks.length - videoChunks.length} audio-only clips');

        final session = await FFmpegKit.execute(command);
        final capMs = (maxSeconds != null && maxSeconds > 0)
            ? maxSeconds * 1000
            : 0;
        Timer? progressTimer;
        if (onProgress != null) {
          progressTimer = Timer.periodic(const Duration(milliseconds: 700),
              (_) async {
            try {
              // getStatistics() returns one Statistics per stream; the first
              // carries the processed output time (ms).
              final stats = await session.getStatistics();
              final t = stats.isNotEmpty ? stats.first.getTime() : 0;
              if (capMs > 0 && t > 0) {
                onProgress((t / capMs).clamp(0.0, 0.95));
              }
            } catch (_) {}
          });
        }
        try {
          final code = await session.getReturnCode().timeout(
                const Duration(minutes: 12),
                onTimeout: () {
                  try {
                    FFmpegKit.cancel(session.getSessionId());
                  } catch (_) {}
                  throw TimeoutException('mergeLiveGrid exceeded 12 min');
                },
              );
          if (ReturnCode.isSuccess(code) &&
              await File(outputPath).exists() &&
              await File(outputPath).length() > 0) {
            // Rev 15 (green-line fix) — OUTPUT DECODE GATE: the merged file
            // is the thing every viewer downloads; never accept an output
            // that does not decode perfectly clean. A failure here means the
            // encoder attempt itself produced a damaged stream — fall through
            // to the next encoder in the ladder instead of shipping it.
            final outClean = await validateVideo(outputPath,
                timeout: const Duration(minutes: 5));
            if (outClean != false) {
              return true;
            }
            print('FFmpeg: merged output failed the decode gate — '
                'trying the next encoder');
          }
        } catch (e) {
          print('FFmpeg: merge session failed/timed out: $e');
        } finally {
          progressTimer?.cancel();
        }
        final logs = (await session.getAllLogsAsString()) ?? '';
        print('FFmpeg: merge attempt failed ($enc): '
            '${logs.length > 600 ? logs.substring(logs.length - 600) : logs}');
      }
      return false;
    } catch (e) {
      print('FFmpeg: mergeLiveGrid failed: $e');
      return false;
    } finally {
      _isProcessing = false;
    }
  }

  /// Rev 15 (green-line fix) — merge-input sanitizer. Runs the full decode
  /// gate on [srcPath]; a chunk with decode damage is re-encoded through the
  /// SAME clean ladder the merge itself uses (baseline H.264 / openh264 /
  /// mpeg4, macroblock-aligned dimensions, yuv420p) and the clean copy's
  /// path is returned. Returns NULL when the source is already clean (or the
  /// test could not run) — the caller then keeps the original file.
  Future<String?> _sanitizeMergeInput(String srcPath, String cleanedPath) async {
    try {
      // 300 s — merge inputs can be full-session chunks; the gate must not
      // give up on exactly the long recordings where damage matters most.
      final clean = await validateVideo(srcPath,
          timeout: const Duration(minutes: 5));
      if (clean != false) return null;
      print('FFmpeg: merge input has decode errors — re-encoding clean: '
          '$srcPath');
      final attempts = [
        '-c:v libx264 -preset superfast -profile:v baseline -g 30 '
            '-crf 26 -maxrate 1200k -bufsize 2400k',
        '-c:v libopenh264 -b:v 1200k',
        '-c:v mpeg4 -b:v 1400k',
      ];
      for (final enc in attempts) {
        final command = '-y -i "$srcPath" '
            '-vf "scale=trunc(iw/16)*16:trunc(ih/16)*16:out_range=tv,'
            'format=yuv420p" '
            '$enc -color_range tv -c:a aac -b:a 96k '
            '-movflags +faststart "$cleanedPath"';
        if (await _runSession(command, const Duration(minutes: 6)) &&
            await File(cleanedPath).exists() &&
            await File(cleanedPath).length() > 0) {
          return cleanedPath;
        }
      }
    } catch (e) {
      print('FFmpeg: _sanitizeMergeInput failed: $e');
    }
    return null;
  }

  /// Fast container-level trim of the first [seconds] of a video (stream copy,
  /// no re-encode — instant even for large recordings).
  Future<bool> trimVideoCopy(String inputPath, String outputPath, int seconds) async {
    await _acquire(stealAfter: const Duration(seconds: 4));
    _isProcessing = true;
    try {
      // Try a copy first (fast, exact bitrate). Some encodings shift keyframes
      // slightly — acceptable for the in-app preview portion.
      final command =
          '-y -ss 0 -i "$inputPath" -t $seconds -c copy -movflags +faststart "$outputPath"';
      final ok = await _runSession(command, const Duration(minutes: 4));
      return ok && await File(outputPath).exists() && await File(outputPath).length() > 0;
    } catch (e) {
      print('FFmpeg: trimVideoCopy failed: $e');
      return false;
    } finally {
      _isProcessing = false;
    }
  }

  /// Re-encode trim fallback (slower, always produces a valid MP4).
  Future<bool> trimVideoReencode(String inputPath, String outputPath, int seconds) async {
    await _acquire();
    _isProcessing = true;
    try {
      // Same CRF ladder as mergeLiveGrid — the trimmed clip either becomes
      // the saved recording directly (single-host fallback) or a merge
      // input; both end up smaller than the old fixed 1200k ultrafast.
      final attempts = [
        '-c:v libx264 -preset superfast -profile:v baseline -level 3.1 '
            '-g 30 -crf 26 -maxrate 1200k -bufsize 2400k',
        '-c:v libopenh264 -b:v 1200k',
        '-c:v mpeg4 -b:v 1400k',
      ];
      for (final enc in attempts) {
        // Shabdika 3.0 green-line fix — MACROBLOCK-ALIGNED dimensions +
        // yuv420p on the re-encode path: a re-encode is the only chance to
        // normalize a raw capture whose stride/geometry confuses decoders.
        // rev 15: trunc-to-16 (from trunc-to-2) — Samsung/MediaTek gallery
        // decoders show a thin green bottom strip for any dimension that is
        // not a multiple of 16, and this output can become the FINAL saved
        // recording on the single-host fallback path.
        // rev 20 — glitch-line hardening: out_range=tv + -color_range tv
        // normalizes FULL-RANGE captures (yuvj420p, emitted by several
        // camera/SDK encoders) to standard limited-range yuv420p — the
        // full-range flag is another class of strict-decoder rendering
        // artifacts (washed bands / line-looking stripes).
        final command = '-y -ss 0 -i "$inputPath" -t $seconds '
            '-vf "scale=trunc(iw/16)*16:trunc(ih/16)*16:out_range=tv,'
            'format=yuv420p" '
            '$enc -color_range tv -c:a aac -b:a 96k '
            '-movflags +faststart "$outputPath"';
        if (await _runSession(command, const Duration(minutes: 6)) &&
            await File(outputPath).exists()) {
          return true;
        }
      }
      return false;
    } catch (e) {
      print('FFmpeg: trimVideoReencode failed: $e');
      return false;
    } finally {
      _isProcessing = false;
    }
  }

  /// Bandwidth tier for Bytes/Reels — single-input quality-preserving
  /// compression at 720p (x264 CRF 24 with a 2500k cap, AAC 128k audio,
  /// faststart). Used when the native transcoder fails so the RAW camera
  /// file (up to 30 MB) never reaches storage; a 60 s Byte lands at
  /// roughly a quarter of the raw size with no visible quality loss.
  ///
  /// Returns the compressed path, or null on failure — the caller then
  /// applies its own last-resort fallback. [onProgress] reports 0..1 from
  /// the encoder's processed-time statistics ([durationSec] is the cap).
  Future<String?> compressVideo720(String inputPath, String outputPath,
      {int? durationSec, void Function(double)? onProgress}) async {
    await _acquire();
    _isProcessing = true;
    try {
      final attempts = [
        '-c:v libx264 -preset veryfast -profile:v baseline -level 3.1 '
            '-g 30 -crf 24 -maxrate 2500k -bufsize 5000k',
        '-c:v libopenh264 -b:v 2200k',
        '-c:v mpeg4 -b:v 2500k',
      ];
      for (final enc in attempts) {
        final command = '-y -i "$inputPath" '
            '-map 0:v:0 -map 0:a:0? '
            '-vf "scale=720:720:force_original_aspect_ratio=decrease:'
            'force_divisible_by=16:out_range=tv,format=yuv420p" '
            '$enc -pix_fmt yuv420p -color_range tv '
            '-c:a aac -b:a 128k -ar 44100 '
            '-movflags +faststart "$outputPath"';

        final session = await FFmpegKit.execute(command);
        final capMs = (durationSec != null && durationSec > 0)
            ? durationSec * 1000
            : 0;
        Timer? progressTimer;
        if (onProgress != null) {
          progressTimer = Timer.periodic(const Duration(milliseconds: 700),
              (_) async {
            try {
              final stats = await session.getStatistics();
              final t = stats.isNotEmpty ? stats.first.getTime() : 0;
              if (capMs > 0 && t > 0) {
                onProgress((t / capMs).clamp(0.0, 0.95));
              }
            } catch (_) {}
          });
        }
        try {
          final code = await session.getReturnCode().timeout(
                const Duration(minutes: 10),
                onTimeout: () {
                  try {
                    FFmpegKit.cancel(session.getSessionId());
                  } catch (_) {}
                  throw TimeoutException('compressVideo720 exceeded 10 min');
                },
              );
          if (ReturnCode.isSuccess(code) &&
              await File(outputPath).exists() &&
              await File(outputPath).length() > 0) {
            return outputPath;
          }
        } catch (e) {
          print('FFmpeg: compress attempt failed/timed out: $e');
        } finally {
          progressTimer?.cancel();
        }
        final logs = (await session.getAllLogsAsString()) ?? '';
        print('FFmpeg: compressVideo720 attempt failed ($enc): '
            '${logs.length > 400 ? logs.substring(logs.length - 400) : logs}');
      }
      return null;
    } catch (e) {
      print('FFmpeg: compressVideo720 failed: $e');
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Grabs a poster frame from a video for the recordings grid.
  /// Frames are capped to 720 px (portrait and landscape both keep their
  /// aspect) — full-resolution camera frames are 3–4× larger and are
  /// re-downloaded by every device that renders the grid.
  Future<String?> videoSnapshot(String videoPath, String outputPath,
      {int atSecond = 1}) async {
    await _acquire(stealAfter: const Duration(seconds: 4));
    _isProcessing = true;
    try {
      const scale =
          '-vf "scale=720:720:force_original_aspect_ratio=decrease:force_divisible_by=2"';
      // Rev 16: ladder [atSecond, 1, 0] — the caller passes the MIDDLE of the
      // recording; if the probe over-reported the duration, 1 s and then the
      // first frame still produce a usable thumbnail.
      for (final t in [atSecond, 1, 0]) {
        if (t < 0) continue;
        if (await _runSession(
                '-y -ss $t -i "$videoPath" -frames:v 1 $scale -q:v 5 "$outputPath"',
                const Duration(minutes: 1)) &&
            await File(outputPath).exists() &&
            await File(outputPath).length() > 0) {
          return outputPath;
        }
      }
      return null;
    } catch (e) {
      print('FFmpeg: videoSnapshot failed: $e');
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Applies basic noise reduction to an audio file
  Future<String?> applyNoiseReduction(String inputPath) async {
    await _acquire();
    _isProcessing = true;
    try {
      final directory = await getTemporaryDirectory();
      final outputPath = '${directory.path}/nr_${DateTime.now().millisecondsSinceEpoch}.m4a';
      
      // Command for simple noise reduction (highpass + afftdn)
      // Optimized for low memory (-preset superfast -threads 1)
      final command = '-y -i "$inputPath" -af "highpass=f=200, lowpass=f=3000, afftdn=nr=10:nf=-25:tn=1" -preset superfast -threads 1 "$outputPath"';
      
      print("FFmpeg: Executing Noise Reduction...");
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final logs = await session.getLogs();
      
      if (ReturnCode.isSuccess(returnCode)) {
        print("FFmpeg: Noise reduction successful: $outputPath");
        return outputPath;
      } else {
        print("FFmpeg: Noise reduction failed. Code: $returnCode");
        for (var log in logs) { print("FFmpeg Log: ${log.getMessage()}"); }
        return null;
      }
    } catch (e) {
      print("FFmpeg: Error during noise reduction: $e");
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Mixes voice recording with a background music track
  Future<String?> mixBackgroundMusic(String voicePath, String musicPath, {double musicVolume = 0.2}) async {
    await _acquire();
    _isProcessing = true;
    try {
      final directory = await getTemporaryDirectory();
      final outputPath = '${directory.path}/mixed_${DateTime.now().millisecondsSinceEpoch}.m4a';
      
      // amix=inputs=2:duration=shortest mixes based on shortest track.
      // Optimized for low memory (-preset superfast -threads 1)
      final command = '-y -i "$voicePath" -i "$musicPath" -filter_complex "[0:a]volume=1.0[v];[1:a]volume=$musicVolume[m];[v][m]amix=inputs=2:duration=shortest" -preset superfast -threads 1 "$outputPath"';
      
      print("FFmpeg: Executing Mix...");
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      final logs = await session.getLogs();
      
      if (ReturnCode.isSuccess(returnCode)) {
        print("FFmpeg: Mix successful: $outputPath");
        return outputPath;
      } else {
        print("FFmpeg: Mix failed. Code: $returnCode");
        for (var log in logs) { print("FFmpeg Log: ${log.getMessage()}"); }
        return null;
      }
    } catch (e) {
      print("FFmpeg: Error during mix: $e");
      return null;
    } finally {
      _isProcessing = false;
    }
  }

  /// Extreme compression for Base64 storage (32kbps mono)
  Future<String?> compressAudio(String inputPath) async {
    await _acquire();
    _isProcessing = true;
    try {
      final directory = await getTemporaryDirectory();
      final outputPath = '${directory.path}/compressed_${DateTime.now().millisecondsSinceEpoch}.m4a';
      
      // -b:a 32k: Extreme compression for speech
      // -ac 1: Mono (reduces size)
      // -ar 22050: Lower sample rate (sufficient for voice)
      final command = '-y -i "$inputPath" -b:a 32k -ac 1 -ar 22050 -preset superfast -threads 1 "$outputPath"';
      
      print("FFmpeg: Executing Extreme Compression...");
      final session = await FFmpegKit.execute(command);
      final returnCode = await session.getReturnCode();
      
      if (ReturnCode.isSuccess(returnCode)) {
        print("FFmpeg: Compression successful: $outputPath");
        return outputPath;
      }
      return null;
    } catch (e) {
      print("FFmpeg: Error during compression: $e");
      return null;
    } finally {
      _isProcessing = false;
    }
  }
}
