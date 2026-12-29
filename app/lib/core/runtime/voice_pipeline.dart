import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

import 'fast_router.dart';
import 'intent_executor.dart';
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

/// Optional surface of a [TtsBackend] that reports utterance boundaries:
/// [onSpeakStart] fires with the text when an utterance begins,
/// [onSpeakEnd] with the same text when it completes (or is cut short by
/// an error). The composition root hooks the live-captions mirror into
/// the ONE shared backend through this surface — the Python core does
/// the same by wrapping `AccessibilityVoiceEngine.announce` in its
/// VisualAlertEngine, so every spoken line also appears as a caption.
/// Inner backends of a composite keep the callbacks unset, so an
/// utterance is reported exactly once, by the outermost backend.
abstract class TtsUtteranceReporter {
  void Function(String text)? onSpeakStart;
  void Function(String text)? onSpeakEnd;
}

/// Which engine produced an utterance: the local Piper voice from the
/// installed voice pack or the device (OS) speech engine. Surfaced so
/// the UI can state honestly which voice spoke — the offline voice is
/// never claimed when the device engine did the work.
enum TtsEngine { piper, device }

/// Optional surface of a [TtsBackend] that reports which engine spoke
/// (see [TtsEngine]). The settings screen labels the spoken voice next
/// to the speech-rate control with it; backends that do not report
/// simply show nothing.
abstract class TtsEngineReporter {
  /// The engine that produced the most recent utterance, when known.
  TtsEngine? get lastSpokenEngine;

  /// Emits the engine of every finished utterance.
  Stream<TtsEngine> get spokenEngines;
}

/// Why a speech-to-text listen produced no usable text. Kept distinct so
/// the UI can tell the user the real reason instead of one dead-end
/// message for every failure.
enum SttFailure { permissionDenied, noSpeech, unavailable, languageUnsupported }

/// Which engine produced (or answered) a listen outcome: the local
/// Whisper model or the device (OS) recognizer. Surfaced so the UI can
/// state honestly which path ran — the offline model is never claimed
/// when the device service did the work.
enum SttEngine { whisper, device }

/// Phase of an in-flight listen, for visible progress in the UI: the
/// offline model may need a moment to load before recording starts, and
/// transcription runs after the recording ends.
enum SttActivity { loadingModel, recording, transcribing }

/// Result of one listen attempt: either recognized [text] or a [failure].
class SttOutcome {
  const SttOutcome.success(this.text, {this.engine}) : failure = null;
  const SttOutcome.failed(this.failure, {this.engine}) : text = null;

  final String? text;
  final SttFailure? failure;

  /// The engine that produced this outcome, when known.
  final SttEngine? engine;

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

  /// Progress phases of an in-flight [listen]. Backends that cannot
  /// report phases emit nothing; the Whisper backend reports model
  /// loading, recording and transcribing so the UI never sits silent
  /// while the offline engine works.
  Stream<SttActivity> get activity => const Stream.empty();
}

/// OS TTS fallback via `flutter_tts`. Used when the native Piper runtime is
/// not available.
class FlutterTtsBackend implements TtsBackend, TtsUtteranceReporter {
  FlutterTtsBackend({FlutterTts? tts, double rateFactor = TtsSpeechRate.defaultFactor})
      : _tts = tts ?? FlutterTts(),
        _rateFactor = TtsSpeechRate.clampFactor(rateFactor);

  final FlutterTts _tts;
  bool _configured = false;
  double _rateFactor;

  @override
  void Function(String text)? onSpeakStart;

  @override
  void Function(String text)? onSpeakEnd;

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
    onSpeakStart?.call(text);
    try {
      await _configure(lang);
      await _tts.speak(text);
    } finally {
      onSpeakEnd?.call(text);
    }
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
  final StreamController<SttActivity> _activity =
      StreamController<SttActivity>.broadcast();

  @override
  bool get isAvailable => _available;

  @override
  Stream<SttActivity> get activity => _activity.stream;

  void _emit(SttActivity phase) {
    if (!_activity.isClosed) _activity.add(phase);
  }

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
    if (!_available) {
      return const SttOutcome.failed(SttFailure.unavailable,
          engine: SttEngine.device);
    }
    // initialize() already triggered the system permission request; if the
    // permission is still missing here it was denied — say so instead of
    // listening into a guaranteed failure.
    if (!await hasPermission()) {
      return const SttOutcome.failed(SttFailure.permissionDenied,
          engine: SttEngine.device);
    }
    _permissionError = false;
    _emit(SttActivity.recording);
    final completer = Completer<SttOutcome>();
    try {
      await _speech.listen(
        onResult: (result) {
          if (result.finalResult && !completer.isCompleted) {
            final words = result.recognizedWords;
            completer.complete(
              words.trim().isEmpty
                  ? const SttOutcome.failed(SttFailure.noSpeech,
                      engine: SttEngine.device)
                  : SttOutcome.success(words, engine: SttEngine.device),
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
        engine: SttEngine.device,
      );
    }
    return completer.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () async {
        await _speech.stop();
        return SttOutcome.failed(
          _permissionError ? SttFailure.permissionDenied : SttFailure.noSpeech,
          engine: SttEngine.device,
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

class FakeTtsBackend implements TtsBackend, TtsUtteranceReporter {
  final List<String> spoken = [];
  final List<double> rateFactors = [];
  int stopCount = 0;

  @override
  void Function(String text)? onSpeakStart;

  @override
  void Function(String text)? onSpeakEnd;

  @override
  Future<void> speak(String text, {String? lang}) async {
    onSpeakStart?.call(text);
    spoken.add(text);
    onSpeakEnd?.call(text);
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
    this.engine,
  });

  bool available;
  String? nextText;

  /// When set, [listen] fails with this reason regardless of [nextText].
  SttFailure? nextFailure;

  bool permissionGranted;

  /// Engine stamped onto outcomes, mirroring a real backend.
  SttEngine? engine;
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
    if (failure != null) return SttOutcome.failed(failure, engine: engine);
    final text = nextText;
    if (text == null || text.trim().isEmpty) {
      return SttOutcome.failed(SttFailure.noSpeech, engine: engine);
    }
    return SttOutcome.success(text, engine: engine);
  }

  @override
  Stream<SttActivity> get activity => const Stream.empty();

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
    this.executed = false,
    this.cloudFallbackHint = false,
    this.spoken = false,
    this.sttEngine,
  });

  final String intent;
  final double confidence;
  final Map<String, dynamic> params;
  final String? responseKey;
  final String? responseText;
  final Map<String, String> responseArgs;
  final bool usedLlm;
  final bool routerOnly;

  /// True only when the intent executor really carried the intent out
  /// (a write happened, playback started, a screen opened, ...). False
  /// for "not available yet" and for failed executions.
  final bool executed;
  final bool cloudFallbackHint;
  final bool spoken;

  /// Which speech engine recognized the utterance that led to this
  /// result (null for typed input and for listens that never reached an
  /// engine). Lets the UI state honestly whether the offline model or
  /// the device service did the recognition.
  final SttEngine? sttEngine;

  VoiceResult withSttEngine(SttEngine? engine) {
    if (engine == null || engine == sttEngine) return this;
    return VoiceResult(
      intent: intent,
      confidence: confidence,
      params: params,
      responseKey: responseKey,
      responseText: responseText,
      responseArgs: responseArgs,
      usedLlm: usedLlm,
      routerOnly: routerOnly,
      executed: executed,
      cloudFallbackHint: cloudFallbackHint,
      spoken: spoken,
      sttEngine: engine,
    );
  }
}

/// Resolves an i18n key + args into display text for executor outcomes
/// (the app binds this to its i18n table in `AppServices.bootstrap`).
typedef VoiceTextResolver = String Function(
  String key,
  String lang,
  Map<String, String> args,
);

/// Voice pipeline: STT -> FastRouter -> IntentExecutor -> OS-TTS.
///
/// Speech input comes from the shared [SttBackend] (the local Whisper
/// model when its pack is installed, the device recognizer otherwise).
/// The FastRouter classifies all fixed intents locally without an LLM;
/// the [IntentExecutor] then carries them out against the real app
/// services (or answers honestly that a feature is not available yet).
/// Only unknown utterances escalate to the active local LLM. Cloud
/// fallback is never called automatically; it is only surfaced as a hint
/// when the user explicitly opted in.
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

  /// Executes the router's fixed intents. Wired in
  /// `AppServices.bootstrap`; when null (bare test pipelines), known
  /// intents answer honestly "not available" — the classification is
  /// never echoed back as if it were an execution.
  IntentExecutor? executor;

  /// Localizes executor outcome keys for display and speech.
  VoiceTextResolver? resolver;

  String _resolve(String key, Map<String, String> args) {
    final resolve = resolver;
    if (resolve == null) return key;
    try {
      return resolve(key, lang, args);
    } catch (_) {
      return key;
    }
  }

  Future<VoiceResult> handleText(String text, {bool speak = true}) async {
    final decision = router.route(text);
    if (!decision.isUnknown) {
      final exec = executor;
      if (exec != null) {
        final outcome = await exec.execute(
          decision,
          utterance: text,
          lang: lang,
        );
        final resolved = _resolve(outcome.responseKey, outcome.responseArgs);
        var spoken = false;
        if (speak && !outcome.suppressSpeech) {
          try {
            await tts.speak(resolved, lang: lang);
            spoken = true;
          } catch (_) {}
        }
        return VoiceResult(
          intent: decision.intent,
          confidence: decision.confidence,
          params: decision.params,
          responseKey: outcome.responseKey,
          responseText: resolved,
          responseArgs: outcome.responseArgs,
          usedLlm: false,
          routerOnly: true,
          executed: outcome.executed,
          spoken: spoken,
        );
      }
      // No executor wired: never echo the classification as if it were
      // an answer — report the intent as not available instead.
      final resolved = _resolve('voice.not_available', const {});
      var spoken = false;
      if (speak) {
        try {
          await tts.speak(resolved, lang: lang);
          spoken = true;
        } catch (_) {}
      }
      return VoiceResult(
        intent: decision.intent,
        confidence: decision.confidence,
        params: decision.params,
        responseKey: 'voice.not_available',
        responseText: resolved,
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
          SttFailure.languageUnsupported => 'voice.stt_language_unsupported',
          _ => 'voice.not_recognized',
        },
        sttEngine: outcome.engine,
      );
    }
    final result = await handleText(outcome.text!, speak: speak);
    return result.withSttEngine(outcome.engine);
  }
}
