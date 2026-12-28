import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

class AudioRecorderException implements Exception {
  AudioRecorderException(this.message);

  final String message;

  @override
  String toString() => 'AudioRecorderException($message)';
}

/// Microphone recorder that writes a WAV file (16 kHz mono PCM16 — the
/// format the local Whisper engine consumes). Recording ends when
/// [stop] is called, when the speaker pauses for `silenceStop` after
/// having spoken, when no speech arrives within `noSpeechTimeout`, or
/// when `maxDuration` is reached — whichever comes first.
abstract class AudioRecorder {
  bool get isRecording;

  /// Whether the RECORD_AUDIO permission is currently granted. Never
  /// shows a dialog; use [requestPermission] for that.
  Future<bool> hasPermission();

  /// Requests the RECORD_AUDIO permission (system dialog) and returns
  /// whether it is granted afterwards.
  Future<bool> requestPermission();

  /// Records into [path] and completes with [path] once recording ends.
  /// Completes with null when the recording was cancelled via [cancel].
  /// Throws [AudioRecorderException] when recording cannot start or
  /// fails midway.
  Future<String?> record({
    required String path,
    required Duration maxDuration,
    required Duration silenceStop,
    required Duration noSpeechTimeout,
  });

  /// Ends the current recording; the pending [record] call completes
  /// with the file path so the captured audio is used.
  Future<void> stop();

  /// Ends the current recording and discards it; the pending [record]
  /// call completes with null.
  Future<void> cancel();
}

/// Android `AudioRecord` backend (`com.fouaadai.liveflow/recorder`).
/// The native side writes the WAV file itself and completes the pending
/// `record` call when recording ends.
class PlatformAudioRecorder implements AudioRecorder {
  PlatformAudioRecorder({MethodChannel? channel})
      : _channel =
            channel ?? const MethodChannel('com.fouaadai.liveflow/recorder');

  final MethodChannel _channel;
  bool _recording = false;

  @override
  bool get isRecording => _recording;

  @override
  Future<bool> hasPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasPermission') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String?> record({
    required String path,
    required Duration maxDuration,
    required Duration silenceStop,
    required Duration noSpeechTimeout,
  }) async {
    if (_recording) {
      throw AudioRecorderException('ALREADY_RECORDING');
    }
    _recording = true;
    try {
      return await _channel.invokeMethod<String>('record', {
        'path': path,
        'maxDurationMs': maxDuration.inMilliseconds,
        'silenceStopMs': silenceStop.inMilliseconds,
        'noSpeechTimeoutMs': noSpeechTimeout.inMilliseconds,
      });
    } on MissingPluginException {
      throw AudioRecorderException('RECORDER_UNAVAILABLE');
    } on PlatformException catch (error) {
      throw AudioRecorderException('${error.code}: ${error.message ?? 'record'}');
    } finally {
      _recording = false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stopRecording');
    } on MissingPluginException {
      // No native recorder in this build; nothing to stop.
    } on PlatformException {
      // Stopping is best-effort; the record call settles on its own.
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancelRecording');
    } on MissingPluginException {
      // See stop().
    } on PlatformException {
      // See stop().
    }
  }
}

/// In-memory recorder for tests. [record] completes on its own after
/// [autoFinish] (simulating a silence/max-duration auto-stop), or when
/// [stop]/[cancel] is called first — whichever happens first. With
/// `autoFinish: null` the test drives completion manually.
class FakeAudioRecorder implements AudioRecorder {
  FakeAudioRecorder({
    this.permissionGranted = true,
    this.grantOnRequest = true,
    this.autoFinish = const Duration(milliseconds: 10),
    this.errorOnRecord,
  });

  bool permissionGranted;
  bool grantOnRequest;
  Duration? autoFinish;
  AudioRecorderException? errorOnRecord;

  int recordCount = 0;
  int stopCount = 0;
  int cancelCount = 0;
  int requestCount = 0;
  String? lastPath;

  bool _recording = false;
  Completer<String?>? _pending;
  Timer? _timer;

  @override
  bool get isRecording => _recording;

  @override
  Future<bool> hasPermission() async => permissionGranted;

  @override
  Future<bool> requestPermission() async {
    requestCount++;
    if (grantOnRequest) permissionGranted = true;
    return permissionGranted;
  }

  @override
  Future<String?> record({
    required String path,
    required Duration maxDuration,
    required Duration silenceStop,
    required Duration noSpeechTimeout,
  }) async {
    final error = errorOnRecord;
    if (error != null) throw error;
    recordCount++;
    lastPath = path;
    _recording = true;
    final completer = Completer<String?>();
    _pending = completer;
    final auto = autoFinish;
    if (auto != null) {
      _timer = Timer(auto, () => _finish(path));
    }
    return completer.future;
  }

  void _finish(String? result) {
    _timer?.cancel();
    _timer = null;
    _recording = false;
    final completer = _pending;
    _pending = null;
    if (completer != null && !completer.isCompleted) {
      if (result != null) {
        // Like the platform recorder, the fake leaves a real WAV file
        // behind — a completed recording without a file would be a
        // broken recorder, not a test shortcut.
        try {
          final file = File(result);
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(_silentWav());
        } catch (_) {}
      }
      completer.complete(result);
    }
  }

  /// A valid 16 kHz mono PCM16 WAV with 0.1 s of silence.
  static Uint8List _silentWav() {
    const samples = 1600;
    final dataBytes = samples * 2;
    final out = ByteData(44 + dataBytes);
    void ascii(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        out.setUint8(offset + i, text.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    out.setUint32(4, 36 + dataBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    out.setUint32(16, 16, Endian.little);
    out.setUint16(20, 1, Endian.little);
    out.setUint16(22, 1, Endian.little);
    out.setUint32(24, 16000, Endian.little);
    out.setUint32(28, 32000, Endian.little);
    out.setUint16(32, 2, Endian.little);
    out.setUint16(34, 16, Endian.little);
    ascii(36, 'data');
    out.setUint32(40, dataBytes, Endian.little);
    return out.buffer.asUint8List();
  }

  @override
  Future<void> stop() async {
    stopCount++;
    if (_recording) _finish(lastPath);
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
    if (_recording) _finish(null);
  }
}
