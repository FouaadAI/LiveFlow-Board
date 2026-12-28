import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

import 'fast_router.dart';
import 'model_lifecycle_manager.dart';
import 'native_ai_bridge.dart';

/// Central speech-rate control for every TTS path in the app.
///
/// The factor is a plain speed multiplier: 1.0 is the engine's neutral
/// speed, 0.8 is 20 % slower. The app-wide default is deliberately slower
/// than neutral — the OS TTS default rate on many devices is too fast to
/// follow comfortably (user feedback 2026-12-28: speech output was "too
/// fast everywhere, in all languages"). Every screen speaks through the
/// single shared [TtsBackend], so applying the factor there covers Kids,
/// Reader, Diary, Senior/Health, Emergency, Recipes, Mushaf TTS and the
/// voice pipeline alike.
abstract final class TtsSpeechRate {
  /// Default speed factor: clearly slower than neutral, still natural.
  static const double defaultFactor = 0.8;

  static const double minFactor = 0.5;
  static const double maxFactor = 1.0;

  static double clampFactor(double factor) =>
      factor.clamp(minFactor, maxFactor).toDouble();

  /// flutter_tts multiplies the rate by 2 on Android before handing it to
  /// the platform TTS engine, so the neutral rate is 0.5 and the speed
  /// factor scales it linearly.
  static double flutterTtsRateFor(double factor) => 0.5 * clampFactor(factor);

  /// Piper's `length_scale` stretches the generated audio instead: slower
  /// speech means a larger value, i.e. the inverse of the speed factor.
  /// Kept here so a future native Piper backend uses the same factor.
  static double piperLengthScaleFor(double factor) =>
      1.0 / clampFactor(factor);
}

abstract class TtsBackend {
  Future<void> speak(String text, {String? lang});
  Future<void> stop();

  /// Applies the global speed factor (see [TtsSpeechRate]). Backends that
  /// cannot change rate may ignore it; the shared OS-TTS backend honors it
  /// for every utterance.
  void setRateFactor(double factor) {}
}

/// Why a speech-to-text listen produced no usable text. Kept distinct so
/// the UI can tell the user the real reason instead of one dead-end
/// message for every failure.
enum SttFailure { permissionDenied, noSpeech, unavailable }

/// Result of one listen attempt: either recognized [text] or a [failure].
class SttOutcome {
  const SttOutcome.success(this.text) : failure = null;
  const SttOutcome.failed(this.failure) : text = null;

  final String? text;
  final SttFailure? failure;

  bool get hasText => text != null && text!.trim().isNotEmpty;
}

abstract class SttBackend {
  bool get isAvailable;
  Future<bool> initialize();

  /// Whether the RECORD_AUDIO permission is currently granted. The
  /// permission itself is requested by [initialize] (the platform plugin
  /// shows the system dialog); this only reports the state so callers can
  /// distinguish "denied" from "recognizer unavailable".
  Future<bool> hasPermission();

  Future<SttOutcome> listen();
  Future<void> stop();
}

/// OS TTS fallback via `flutter_tts`. Used when the native Piper runtime is
/// not available.
class FlutterTtsBackend implements TtsBackend {
  FlutterTtsBackend({FlutterTts? tts, double rateFactor = TtsSpeechRate.defaultFactor})
      : _tts = tts ?? FlutterTts(),
        _rateFactor = TtsSpeechRate.clampFactor(rateFactor);

  final FlutterTts _tts;
  bool _configured = false;
  double _rateFactor;

  /// The currently applied global speed factor.
  double get rateFactor => _rateFactor;

  @override
  void setRateFactor(double factor) {
    final next = TtsSpeechRate.clampFactor(factor);
    if (next == _rateFactor) return;
    _rateFactor = next;
    // Force the next speak() to push the new rate to the engine.
    _configured = false;
  }

  Future<void> _configure(String? lang) async {
    if (!_configured) {
      await _tts.awaitSpeakCompletion(true);
      await _tts.setSpeechRate(TtsSpeechRate.flutterTtsRateFor(_rateFactor));
      _configured = true;
    }
    if (lang != null && lang.isNotEmpty) {
      try {
        await _tts.setLanguage(lang);
      } catch (_) {}
    }
  }

  @override
  Future<void> speak(String text, {String? lang}) async {
    await _configure(lang);
    await _tts.speak(text);
  }

  @override
  Future<void> stop() async {
    await _tts.stop();
  }
}

/// OS STT fallback via `speech_to_text`. Requires RECORD_AUDIO permission.
///
/// The platform plugin requests the permission during [initialize] (it
/// shows the system dialog when an activity is present). A denied
/// permission used to surface as the same "not understood" outcome as
/// plain silence; this backend keeps the causes apart: it checks
/// [hasPermission] before listening and records `error_permission`
/// notifications, so callers can report the real reason.
class SpeechToTextBackend implements SttBackend {
  SpeechToTextBackend({stt.SpeechToText? speech}) : _speech = speech ?? stt.SpeechToText();

  final stt.SpeechToText _speech;
  bool _initialized = false;
  bool _available = false;
  bool _permissionError = false;

  @override
  bool get isAvailable => _available;

  @override
  Future<bool> initialize() async {
    if (_initialized) return _available;
    try {
      _available = await _speech.initialize(
        onError: (error) {
          if (error.errorMsg == 'error_permission') {
            _permissionError = true;
          }
        },
      );
    } catch (_) {
      _available = false;
    }
    _initialized = true;
    return _available;
  }

  @override
  Future<bool> hasPermission() async {
    try {
      return await _speech.hasPermission;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<SttOutcome> listen() async {
    if (!_available) return const SttOutcome.failed(SttFailure.unavailable);
    // initialize() already triggered the system permission request; if the
    // permission is still missing here it was denied — say so instead of
    // listening into a guaranteed failure.
    if (!await hasPermission()) {
      return const SttOutcome.failed(SttFailure.permissionDenied);
    }
    _permissionError = false;
    final completer = Completer<SttOutcome>();
    try {
      await _speech.listen(
        onResult: (result) {
          if (result.finalResult && !completer.isCompleted) {
            final words = result.recognizedWords;
            completer.complete(
              words.trim().isEmpty
                  ? const SttOutcome.failed(SttFailure.noSpeech)
                  : SttOutcome.success(words),
            );
          }
        },
        listenOptions: stt.SpeechListenOptions(
          listenFor: const Duration(seconds: 10),
          pauseFor: const Duration(seconds: 3),
          partialResults: false,
          onDevice: true,
        ),
      );
    } catch (_) {
      return SttOutcome.failed(
        _permissionError ? SttFailure.permissionDenied : SttFailure.noSpeech,
      );
    }
    return completer.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () async {
        await _speech.stop();
        return SttOutcome.failed(
          _permissionError ? SttFailure.permissionDenied : SttFailure.noSpeech,
        );
      },
    );
  }

  @override
  Future<void> stop() async {
    try {
      await _speech.stop();
    } catch (_) {}
  }
}

class FakeTtsBackend implements TtsBackend {
  final List<String> spoken = [];
  final List<double> rateFactors = [];
  int stopCount = 0;

  @override
  Future<void> speak(String text, {String? lang}) async {
    spoken.add(text);
  }

  @override
  void setRateFactor(double factor) {
    rateFactors.add(TtsSpeechRate.clampFactor(factor));
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }
}

class FakeSttBackend implements SttBackend {
  FakeSttBackend({
    this.available = true,
    this.nextText,
    this.nextFailure,
    this.permissionGranted = true,
  });

  bool available;
  String? nextText;

  /// When set, [listen] fails with this reason regardless of [nextText].
  SttFailure? nextFailure;

  bool permissionGranted;
  int listenCount = 0;

  @override
  bool get isAvailable => available;

  @override
  Future<bool> initialize() async => available;

  @override
  Future<bool> hasPermission() async => permissionGranted;

  @override
  Future<SttOutcome> listen() async {
    listenCount++;
    final failure = nextFailure;
    if (failure != null) return SttOutcome.failed(failure);
    final text = nextText;
    if (text == null || text.trim().isEmpty) {
      return const SttOutcome.failed(SttFailure.noSpeech);
    }
    return SttOutcome.success(text);
  }

  @override
  Future<void> stop() async {}
}

class VoiceResult {
  const VoiceResult({
    required this.intent,
    required this.confidence,
    required this.params,
    this.responseKey,
    this.responseText,
    this.responseArgs = const {},
    this.usedLlm = false,
    this.routerOnly = false,
    this.cloudFallbackHint = false,
    this.spoken = false,
  });

  final String intent;
  final double confidence;
  final Map<String, dynamic> params;
  final String? responseKey;
  final String? responseText;
  final Map<String, String> responseArgs;
  final bool usedLlm;
  final bool routerOnly;
  final bool cloudFallbackHint;
  final bool spoken;
}

/// Voice pipeline: OS-STT -> FastRouter -> (optional local LLM) -> OS-TTS.
///
/// The FastRouter handles all fixed intents locally without an LLM. Only
/// unknown utterances escalate to the active local LLM. Cloud fallback is
/// never called automatically; it is only surfaced as a hint when the user
/// explicitly opted in.
class VoicePipeline {
  VoicePipeline({
    required this.router,
    required this.lifecycle,
    required this.tts,
    required this.stt,
    this.llm,
    this.cloudFallbackOptIn = false,
    this.lang = 'en',
  });

  final FastRouter router;
  final ModelLifecycleManager lifecycle;
  final TtsBackend tts;
  final SttBackend stt;
  LlmResource? llm;
  bool cloudFallbackOptIn;
  String lang;

  Future<VoiceResult> handleText(String text, {bool speak = true}) async {
    final decision = router.route(text);
    if (!decision.isUnknown) {
      final summary = _describe(decision);
      var spoken = false;
      if (speak) {
        try {
          await tts.speak(summary, lang: lang);
          spoken = true;
        } catch (_) {}
      }
      return VoiceResult(
        intent: decision.intent,
        confidence: decision.confidence,
        params: decision.params,
        responseKey: 'voice.router_only',
        responseText: summary,
        usedLlm: false,
        routerOnly: true,
        spoken: spoken,
      );
    }

    final localLlm = llm;
    if (localLlm != null) {
      try {
        await lifecycle.activate(localLlm);
        final answer = await localLlm.chat(text);
        var spoken = false;
        if (speak && answer.isNotEmpty) {
          try {
            await tts.speak(answer, lang: lang);
            spoken = true;
          } catch (_) {}
        }
        return VoiceResult(
          intent: decision.intent,
          confidence: decision.confidence,
          params: decision.params,
          responseText: answer,
          usedLlm: true,
          spoken: spoken,
        );
      } on NativeAiUnavailable {
        // Fall through to the honest "no local model" response.
      } catch (_) {
        // Fall through as well; never pretend the LLM answered.
      }
    }

    return VoiceResult(
      intent: decision.intent,
      confidence: decision.confidence,
      params: decision.params,
      responseKey: 'voice.no_model',
      cloudFallbackHint: cloudFallbackOptIn,
    );
  }

  Future<VoiceResult> handleVoice({bool speak = true}) async {
    final available = await stt.initialize();
    if (!available) {
      // initialize() also triggers the system permission request. If the
      // permission is missing afterwards, that — not an unavailable
      // recognizer — is the reason to report.
      final permitted = await stt.hasPermission();
      return VoiceResult(
        intent: 'unknown',
        confidence: 0,
        params: const {},
        responseKey: permitted ? 'voice.unavailable' : 'voice.mic_denied',
      );
    }
    final outcome = await stt.listen();
    if (!outcome.hasText) {
      return VoiceResult(
        intent: 'unknown',
        confidence: 0,
        params: const {},
        responseKey: switch (outcome.failure) {
          SttFailure.permissionDenied => 'voice.mic_denied',
          SttFailure.unavailable => 'voice.unavailable',
          _ => 'voice.not_recognized',
        },
      );
    }
    return handleText(outcome.text!, speak: speak);
  }

  String _describe(RouteDecision decision) {
    if (decision.params.isEmpty) return decision.intent;
    final parts = decision.params.entries
        .where((e) => e.value != null)
        .map((e) => '${e.key}=${e.value}')
        .join(', ');
    return parts.isEmpty ? decision.intent : '${decision.intent} ($parts)';
  }
}
