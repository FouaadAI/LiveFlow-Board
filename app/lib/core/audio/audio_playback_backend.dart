import 'dart:async';

import 'package:flutter/services.dart';

class AudioPlaybackUnavailableException implements Exception {
  AudioPlaybackUnavailableException([this.message = 'AUDIO_PLAYBACK_UNAVAILABLE']);

  final String message;

  @override
  String toString() => 'AudioPlaybackUnavailableException($message)';
}

/// Audio playback backend used by the Mushaf player.
abstract class AudioPlaybackBackend {
  Stream<void> get onCompleted;
  Stream<String> get onError;

  Future<void> play(String path);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> seek(int positionMs);
  Future<int> positionMs();
  Future<int> durationMs();

  Future<void> dispose();
}

/// Android MediaPlayer backend (`com.fouaadai.liveflow/audio`).
///
/// Native side emits `completed` and `error` callbacks on the same channel.
class PlatformAudioPlaybackBackend implements AudioPlaybackBackend {
  PlatformAudioPlaybackBackend({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.fouaadai.liveflow/audio') {
    _channel.setMethodCallHandler(_handleCall);
  }

  final MethodChannel _channel;
  final StreamController<void> _completed = StreamController<void>.broadcast();
  final StreamController<String> _errors = StreamController<String>.broadcast();

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'completed':
        if (!_completed.isClosed) _completed.add(null);
        break;
      case 'error':
        final detail = call.arguments is Map
            ? '${(call.arguments as Map)['message'] ?? 'playback error'}'
            : '${call.arguments}';
        if (!_errors.isClosed) _errors.add(detail);
        break;
    }
    return null;
  }

  Future<void> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      throw AudioPlaybackUnavailableException('NO_PLATFORM_AUDIO_CHANNEL');
    } on PlatformException catch (error) {
      throw AudioPlaybackUnavailableException(
        '${error.code}: ${error.message ?? method}',
      );
    }
  }

  @override
  Stream<void> get onCompleted => _completed.stream;

  @override
  Stream<String> get onError => _errors.stream;

  @override
  Future<void> play(String path) => _invoke('play', {'path': path});

  @override
  Future<void> pause() => _invoke('pause');

  @override
  Future<void> resume() => _invoke('resume');

  @override
  Future<void> stop() => _invoke('stop');

  @override
  Future<void> seek(int positionMs) => _invoke('seek', {'positionMs': positionMs});

  @override
  Future<int> positionMs() async {
    try {
      final value = await _channel.invokeMethod<int>('positionMs');
      return value ?? 0;
    } on MissingPluginException {
      throw AudioPlaybackUnavailableException('NO_PLATFORM_AUDIO_CHANNEL');
    } on PlatformException catch (error) {
      throw AudioPlaybackUnavailableException(
        '${error.code}: ${error.message ?? 'positionMs'}',
      );
    }
  }

  @override
  Future<int> durationMs() async {
    try {
      final value = await _channel.invokeMethod<int>('durationMs');
      return value ?? 0;
    } on MissingPluginException {
      throw AudioPlaybackUnavailableException('NO_PLATFORM_AUDIO_CHANNEL');
    } on PlatformException catch (error) {
      throw AudioPlaybackUnavailableException(
        '${error.code}: ${error.message ?? 'durationMs'}',
      );
    }
  }

  @override
  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    await _completed.close();
    await _errors.close();
  }
}
