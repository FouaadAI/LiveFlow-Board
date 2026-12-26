import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

import 'fast_router.dart';
import 'model_lifecycle_manager.dart';
import 'native_ai_bridge.dart';

abstract class TtsBackend {
  Future<void> speak(String text, {String? lang});
  Future<void> stop();
}

abstract class SttBackend {
  bool get isAvailable;
  Future<bool> initialize();
  Future<String?> listen();
  Future<void> stop();
}

/// OS TTS fallback via `flutter_tts`. Used when the native Piper runtime is
/// not available.
class FlutterTtsBackend implements TtsBackend {
  FlutterTtsBackend({FlutterTts? tts}) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;
  bool _configured = false;

  Future<void> _configure(String? lang) async {
    if (!_configured) {
      await _tts.awaitSpeakCompletion(true);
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
class SpeechToTextBackend implements SttBackend {
  SpeechToTextBackend({stt.SpeechToText? speech}) : _speech = speech ?? stt.SpeechToText();

  final stt.SpeechToText _speech;
  bool _initialized = false;
  bool _available = false;

  @override
  bool get isAvailable => _available;

  @override
  Future<bool> initialize() async {
    if (_initialized) return _available;
    try {
      _available = await _speech.initialize();
    } catch (_) {
      _available = false;
    }
    _initialized = true;
    return _available;
  }

  @override
  Future<String?> listen() async {
    if (!_available) return null;
    final completer = Completer<String?>();
    try {
      await _speech.listen(
        onResult: (result) {
          if (result.finalResult && !completer.isCompleted) {
            completer.complete(result.recognizedWords);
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
      return null;
    }
    return completer.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () async {
        await _speech.stop();
        return null;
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
  int stopCount = 0;

  @override
  Future<void> speak(String text, {String? lang}) async {
    spoken.add(text);
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }
}

class FakeSttBackend implements SttBackend {
  FakeSttBackend({this.available = true, this.nextText});

  bool available;
  String? nextText;
  int listenCount = 0;

  @override
  bool get isAvailable => available;

  @override
  Future<bool> initialize() async => available;

  @override
  Future<String?> listen() async {
    listenCount++;
    return nextText;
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
      return const VoiceResult(
        intent: 'unknown',
        confidence: 0,
        params: {},
        responseKey: 'voice.unavailable',
      );
    }
    final text = await stt.listen();
    if (text == null || text.trim().isEmpty) {
      return const VoiceResult(
        intent: 'unknown',
        confidence: 0,
        params: {},
        responseKey: 'voice.mic_denied',
      );
    }
    return handleText(text, speak: speak);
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
