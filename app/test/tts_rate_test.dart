import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/settings/app_settings.dart';

/// The global speech-rate factor (optimization round 2026-12-28): users
/// found the OS TTS default "too fast everywhere, in all languages". The
/// app now pins an explicit, slower rate on the single shared backend.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TtsSpeechRate', () {
    test('default is noticeably slower than neutral but not sluggish', () {
      expect(TtsSpeechRate.defaultFactor, 0.8);
      expect(TtsSpeechRate.defaultFactor, lessThan(1.0));
      expect(TtsSpeechRate.defaultFactor, greaterThan(0.5));
    });

    test('flutter_tts rate scales the neutral 0.5 by the factor', () {
      // flutter_tts doubles the rate on Android, so 0.5 == neutral speed.
      expect(TtsSpeechRate.flutterTtsRateFor(1.0), 0.5);
      expect(TtsSpeechRate.flutterTtsRateFor(0.8), 0.4);
      expect(TtsSpeechRate.flutterTtsRateFor(0.6), 0.3);
    });

    test('piper length_scale is the inverse of the speed factor', () {
      expect(TtsSpeechRate.piperLengthScaleFor(1.0), 1.0);
      expect(TtsSpeechRate.piperLengthScaleFor(0.8), 1.25);
      expect(TtsSpeechRate.piperLengthScaleFor(0.5), 2.0);
    });

    test('factors are clamped to the supported range', () {
      expect(TtsSpeechRate.clampFactor(2.0), TtsSpeechRate.maxFactor);
      expect(TtsSpeechRate.clampFactor(0.0), TtsSpeechRate.minFactor);
      expect(TtsSpeechRate.flutterTtsRateFor(2.0), 0.5);
      expect(TtsSpeechRate.flutterTtsRateFor(0.0), 0.25);
    });
  });

  group('FlutterTtsBackend rate application', () {
    const channel = MethodChannel('flutter_tts');
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    List<double> appliedRates() => [
          for (final call in calls)
            if (call.method == 'setSpeechRate') (call.arguments as num).toDouble(),
        ];

    test('speak applies the slower default rate to the engine', () async {
      final backend = FlutterTtsBackend();
      expect(backend.rateFactor, TtsSpeechRate.defaultFactor);
      await backend.speak('Hello');
      expect(appliedRates(), [0.4]);
    });

    test('changing the factor re-applies on the next speak', () async {
      final backend = FlutterTtsBackend();
      await backend.speak('One');
      backend.setRateFactor(1.0);
      await backend.speak('Two');
      backend.setRateFactor(0.6);
      await backend.speak('Three');
      expect(appliedRates(), [0.4, 0.5, 0.3]);
    });

    test('an unchanged factor is not pushed again', () async {
      final backend = FlutterTtsBackend(rateFactor: 0.9);
      await backend.speak('One');
      backend.setRateFactor(0.9);
      await backend.speak('Two');
      expect(appliedRates(), [0.45]);
    });
  });

  group('AppSettings speechRateFactor', () {
    test('defaults to the slower global factor', () {
      expect(const AppSettings().speechRateFactor, TtsSpeechRate.defaultFactor);
    });

    test('round-trips through the settings map', () {
      final restored = AppSettings.fromMap(
        const AppSettings(speechRateFactor: 0.6).toMap(),
      );
      expect(restored.speechRateFactor, 0.6);
    });

    test('missing or invalid stored values fall back to the default', () {
      expect(AppSettings.fromMap(const {}).speechRateFactor, 0.8);
      expect(
        AppSettings.fromMap(const {'speech_rate_factor': 'fast'}).speechRateFactor,
        0.8,
      );
      expect(
        AppSettings.fromMap(const {'speech_rate_factor': '2.5'}).speechRateFactor,
        TtsSpeechRate.maxFactor,
      );
    });

    test('SettingsController persists factor changes', () async {
      final controller = SettingsController(MemorySettingsStore());
      await controller.load();
      await controller.setSpeechRateFactor(0.7);
      expect(controller.value.speechRateFactor, 0.7);

      final reloaded = SettingsController(
        MemorySettingsStore(controller.value.toMap()),
      );
      await reloaded.load();
      expect(reloaded.value.speechRateFactor, 0.7);
    });
  });
}
