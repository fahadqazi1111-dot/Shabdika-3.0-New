// ═════════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LiveChunkRecorder
//
// Records a host's OWN published stream (camera + mic) to an MP4 file while
// they are live, using Zego's captured-data recorder (startRecordingCaptured-
// Data — a fully supported Dart API of zego_express_engine 3.23.0).
//
// Every host of a recorded session runs this in parallel; the clips are later
// merged into the host grid by FFmpegService.mergeLiveGrid. Because the clip
// is a raw capture of the camera+mic pipeline it can never contain app UI —
// the merged recording is a clean, perfectly synced discussion video.
//
// The recorder is a singleton because ZegoExpressEngine's data-record event
// callbacks are static, and only one live recording can be active per device.
// ═════════════════════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zego_express_engine/zego_express_engine.dart';

class LiveChunkRecorder {
  LiveChunkRecorder._();
  static final LiveChunkRecorder instance = LiveChunkRecorder._();

  String? _sessionId;
  String? _path;
  bool _recording = false;
  bool _stopping = false;
  bool _handlersBound = false;
  Completer<bool>? _startConfirm;
  Completer<File?>? _stopConfirm;
  File? _lastFile;

  bool get isRecording => _recording;
  String? get sessionId => _sessionId;
  String? lastError;

  void _bindHandlers() {
    if (_handlersBound) return;
    _handlersBound = true;
    ZegoExpressEngine.onCapturedDataRecordStateUpdate =
        (ZegoDataRecordState state, int errorCode, ZegoDataRecordConfig config,
            ZegoPublishChannel channel) {
      debugPrint('LiveChunkRecorder: state=$state errorCode=$errorCode');
      if (errorCode != 0) {
        lastError = 'Recorder error $errorCode';
        _recording = false;
        final s = _startConfirm;
        _startConfirm = null;
        if (s != null && !s.isCompleted) s.complete(false);
        final st = _stopConfirm;
        _stopConfirm = null;
        if (st != null && !st.isCompleted) st.complete(_existingFile());
        return;
      }
      if (state == ZegoDataRecordState.Recording) {
        _recording = true;
        final s = _startConfirm;
        _startConfirm = null;
        if (s != null && !s.isCompleted) s.complete(true);
      } else if (state == ZegoDataRecordState.Success) {
        _recording = false;
        _stopping = false;
        final f = _fileAt(config.filePath);
        if (f != null) _lastFile = f;
        final st = _stopConfirm;
        _stopConfirm = null;
        if (st != null && !st.isCompleted) st.complete(f);
      }
    };
    ZegoExpressEngine.onCapturedDataRecordProgressUpdate =
        (ZegoDataRecordProgress progress, ZegoDataRecordConfig config,
            ZegoPublishChannel channel) {
      // Progress is not surfaced — the file lands when stopAndCollect returns.
    };
  }

  File? _fileAt(String? path) {
    if (path == null || path.isEmpty) return null;
    try {
      final f = File(path);
      return (f.existsSync() && f.lengthSync() > 0) ? f : null;
    } catch (_) {
      return null;
    }
  }

  File? _existingFile() => _fileAt(_path);

  /// Starts recording the main publish channel.
  ///
  /// Shabdika 3.0 fix (both participants' video in the recording): the
  /// record type is chosen from [cameraAllowed] — whether the device was
  /// GRANTED camera permission — not from whether the camera is toggled on
  /// at this instant. A host who enables their camera a moment later (or
  /// toggles it during the session) then still lands in the recording with
  /// video; previously a clip started as OnlyAudio never gained video.
  /// When the A/V start fails the recorder automatically retries as
  /// audio-only so the voice always makes it in.
  /// [offsetSec] is the clip's start on the session timeline — measured by
  /// the caller against the shared `recording_started_at` anchor.
  Future<bool> start({
    required String sessionId,
    required bool cameraAllowed,
    required double offsetSec,
  }) async {
    if (_recording) return true;
    _bindHandlers();
    lastError = null;
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/live_chunks');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final path =
          '${dir.path}/chunk_${sessionId.replaceAll('-', '')}_${DateTime.now().millisecondsSinceEpoch}.mp4';

      _sessionId = sessionId;
      _path = path;
      _lastFile = null;
      _stopping = false;

      // Try full A/V capture whenever the camera is allowed — even if it is
      // currently toggled off (video appears the moment it comes back on).
      if (cameraAllowed &&
          await _startWith(
            path,
            ZegoDataRecordType.AudioAndVideo,
          )) {
        debugPrint('LiveChunkRecorder.start → ok (av, offset=${offsetSec}s)');
        return true;
      }
      // Fallback: audio-only capture (camera not allowed, or the A/V
      // recorder refused to start).
      final ok = await _startWith(path, ZegoDataRecordType.OnlyAudio);
      if (!ok) {
        lastError ??= 'The device recorder did not start in time';
      }
      debugPrint('LiveChunkRecorder.start → $ok '
          '(audio-only fallback, offset=${offsetSec}s)');
      return ok;
    } catch (e) {
      lastError = '$e';
      _recording = false;
      return false;
    }
  }

  /// Starts the captured-data recorder with [type] at [_path] and waits for
  /// the engine's Recording state (6 s). Returns false when it did not start.
  Future<bool> _startWith(String path, ZegoDataRecordType type) async {
    final confirm = Completer<bool>();
    _startConfirm = confirm;
    try {
      await ZegoExpressEngine.instance.startRecordingCapturedData(
        ZegoDataRecordConfig(path, type),
        channel: ZegoPublishChannel.Main,
      );
    } catch (e) {
      debugPrint('LiveChunkRecorder: start($type) threw $e');
      _startConfirm = null;
      return false;
    }
    final ok = await confirm.future
        .timeout(const Duration(seconds: 6), onTimeout: () => false);
    _recording = ok;
    if (!ok) {
      // Clean up the pending request so the engine is not left recording.
      try {
        await ZegoExpressEngine.instance
            .stopRecordingCapturedData(channel: ZegoPublishChannel.Main);
      } catch (_) {}
    }
    return ok;
  }

  /// Stops the recorder (idempotent, safe to call from teardown AND from the
  /// upload job) and returns the finished file — null when nothing usable was
  /// captured.
  Future<File?> stopAndCollect() async {
    if (_stopping) {
      // Another caller is already stopping — wait for the same result.
      final c = _stopConfirm;
      if (c != null) {
        return c.future.timeout(const Duration(seconds: 10),
            onTimeout: () => _existingFile());
      }
      return _lastFile ?? _existingFile();
    }
    if (!_recording) return _lastFile ?? _existingFile();

    _stopping = true;
    final confirm = Completer<File?>();
    _stopConfirm = confirm;
    try {
      await ZegoExpressEngine.instance
          .stopRecordingCapturedData(channel: ZegoPublishChannel.Main);
    } catch (e) {
      debugPrint('LiveChunkRecorder.stop: $e');
    }
    final file = await confirm.future
        .timeout(const Duration(seconds: 8), onTimeout: () => _existingFile());
    _recording = false;
    _stopping = false;
    _sessionId = null;
    return file ?? _lastFile;
  }
}
