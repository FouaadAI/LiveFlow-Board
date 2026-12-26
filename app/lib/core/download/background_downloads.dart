import 'package:flutter/services.dart';

/// Keeps the app process alive while a pack/update download is running so
/// Android does not kill the Dart downloader when the app is minimized.
///
/// The Android side (`com.fouaadai.liveflow/background_download`) starts a
/// foreground service with an ongoing notification (`dataSync` type) and stops
/// it when [end] is called. On platforms without the channel (tests, desktop)
/// the calls are safe no-ops.
abstract class BackgroundDownloads {
  Future<void> begin({required String title, required String text});

  Future<void> update({required String text, int? progressPercent});

  Future<void> end();
}

class PlatformBackgroundDownloads implements BackgroundDownloads {
  PlatformBackgroundDownloads({MethodChannel? channel})
      : _channel = channel ??
            const MethodChannel('com.fouaadai.liveflow/background_download');

  final MethodChannel _channel;

  Future<void> _invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // No native foreground service on this platform.
    } on PlatformException {
      // Notifications may be denied; downloads still continue in-process.
    }
  }

  @override
  Future<void> begin({required String title, required String text}) =>
      _invoke('start', {'title': title, 'text': text});

  @override
  Future<void> update({required String text, int? progressPercent}) =>
      _invoke('update', {'text': text, 'progressPercent': progressPercent});

  @override
  Future<void> end() => _invoke('stop');
}

class MemoryBackgroundDownloads implements BackgroundDownloads {
  final List<String> calls = [];
  int active = 0;
  int maxActive = 0;

  @override
  Future<void> begin({required String title, required String text}) async {
    active++;
    if (active > maxActive) maxActive = active;
    calls.add('begin:$title');
  }

  @override
  Future<void> update({required String text, int? progressPercent}) async {
    calls.add('update:${progressPercent ?? -1}');
  }

  @override
  Future<void> end() async {
    if (active > 0) active--;
    calls.add('end');
  }
}
