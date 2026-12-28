import 'dart:async';

import 'package:flutter/services.dart';

import 'llm_prompt_policy.dart';
import 'resource_arbiter.dart';

class NativeAiUnavailable implements Exception {
  NativeAiUnavailable(this.message);

  final String message;

  @override
  String toString() => 'NativeAiUnavailable($message)';
}

/// One event of a streaming chat generation (see
/// [NativeAiBridge.chatEvents]). The native side generates on a
/// background thread; pieces are UTF-8-complete text fragments.
sealed class NativeChatEvent {
  const NativeChatEvent();
}

/// A generated text piece; append to the text received so far.
class NativeChatToken extends NativeChatEvent {
  const NativeChatToken(this.text);

  final String text;
}

/// The generation ended. [text] is the authoritative full answer (it can
/// differ from the concatenated pieces when generation was stopped or
/// the native side flushed a held-back tail). [stopped] is true when the
/// user asked to stop.
class NativeChatDone extends NativeChatEvent {
  const NativeChatDone({required this.text, required this.stopped});

  final String text;
  final bool stopped;
}

/// The generation failed; [code] is the native error code (e.g.
/// `NATIVE_UNAVAILABLE`, `LLM_FAILED`).
class NativeChatError extends NativeChatEvent {
  const NativeChatError({required this.code, required this.message});

  final String code;
  final String message;
}

/// MethodChannel bridge to the native AI runtime
/// (`com.fouaadai.liveflow/ai`).
///
/// The Kotlin side (`NativeAi.kt`) loads `libliveflow_ai.so` (JNI wrapper
/// around llama.cpp and whisper.cpp; the Piper entry points resolve an
/// optional `libliveflow_piper.so` through the same facade). When a
/// library is missing or fails to load, the channel answers with the
/// honest error code `NATIVE_UNAVAILABLE`; the app never fakes a native
/// call.
class NativeAiBridge {
  NativeAiBridge({MethodChannel? channel, EventChannel? chatEventChannel})
      : _channel = channel ?? const MethodChannel('com.fouaadai.liveflow/ai'),
        _chatEventChannel = chatEventChannel ??
            const EventChannel('com.fouaadai.liveflow/ai_chat_events');

  final MethodChannel _channel;
  final EventChannel _chatEventChannel;
  Stream<NativeChatEvent>? _chatEvents;

  Future<Map<String, dynamic>> runtimeStatus() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('runtimeStatus');
      return result ?? const {'available': false, 'reason': 'NATIVE_UNAVAILABLE'};
    } on MissingPluginException {
      return const {'available': false, 'reason': 'NATIVE_UNAVAILABLE'};
    } on PlatformException catch (error) {
      return {'available': false, 'reason': error.code};
    }
  }

  Future<T?> _invoke<T>(String method, [Map<String, dynamic>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      throw NativeAiUnavailable('NATIVE_UNAVAILABLE: $method');
    } on PlatformException catch (error) {
      throw NativeAiUnavailable('${error.code}: ${error.message ?? method}');
    }
  }

  Future<void> loadLlm({required String modelPath, required int ctx}) =>
      _invoke<void>('loadLlm', {'modelPath': modelPath, 'ctx': ctx});

  Future<String> chat(String prompt, {int? maxTokens, double? temperature}) async {
    final args = <String, dynamic>{'prompt': prompt};
    if (maxTokens != null) args['maxTokens'] = maxTokens;
    if (temperature != null) args['temperature'] = temperature;
    final result = await _invoke<String>('chat', args);
    return result ?? '';
  }

  /// Broadcast stream of streaming-chat events. The native side runs at
  /// most one generation at a time (`chatStreamStart` answers
  /// `CHAT_BUSY` otherwise), so events never interleave between answers.
  Stream<NativeChatEvent> get chatEvents {
    return _chatEvents ??= _chatEventChannel.receiveBroadcastStream().map(
      (raw) {
        if (raw is Map) {
          final map = raw.map((key, value) => MapEntry('$key', value));
          switch (map['type']) {
            case 'token':
              return NativeChatToken('${map['text'] ?? ''}');
            case 'done':
              return NativeChatDone(
                text: '${map['text'] ?? ''}',
                stopped: map['stopped'] == true,
              );
            case 'error':
              return NativeChatError(
                code: '${map['code'] ?? 'LLM_FAILED'}',
                message: '${map['message'] ?? ''}',
              );
          }
        }
        return NativeChatError(
          code: 'LLM_FAILED',
          message: 'unknown event: $raw',
        );
      },
    ).transform(
      StreamTransformer<NativeChatEvent, NativeChatEvent>.fromHandlers(
        handleError: (error, stack, sink) {
          if (error is PlatformException) {
            sink.add(NativeChatError(
              code: error.code,
              message: error.message ?? 'chat stream failed',
            ));
          } else {
            sink.addError(error, stack);
          }
        },
      ),
    );
  }

  /// Starts a streaming generation. Events arrive on [chatEvents];
  /// exactly one [NativeChatDone] or [NativeChatError] ends the run.
  Future<void> startChatStream(
    String prompt, {
    required int maxTokens,
    double temperature = 0.3,
  }) =>
      _invoke<void>('chatStreamStart', {
        'prompt': prompt,
        'maxTokens': maxTokens,
        'temperature': temperature,
      });

  /// Asks the running streaming generation to stop at the next token.
  /// The partial answer still arrives as a final [NativeChatDone] with
  /// `stopped: true`.
  Future<void> stopChatStream() => _invoke<void>('chatStop');

  Future<void> unloadLlm() => _invoke<void>('unloadLlm');

  Future<void> loadStt({required String modelPath}) =>
      _invoke<void>('loadStt', {'modelPath': modelPath});

  /// Transcribes a WAV file. [language] is an ISO code understood by
  /// whisper.cpp (e.g. `de`, `ar`); when omitted the native side falls
  /// back to its `auto` language detection.
  Future<String> transcribe(String audioPath, {String? language}) async {
    final args = <String, dynamic>{'audioPath': audioPath};
    if (language != null) args['language'] = language;
    final result = await _invoke<String>('transcribe', args);
    return result ?? '';
  }

  Future<void> unloadStt() => _invoke<void>('unloadStt');

  Future<void> loadTts({required String voicePath}) =>
      _invoke<void>('loadTts', {'voicePath': voicePath});

  /// Synthesizes [text] with the loaded Piper voice into a WAV file at
  /// [outputPath] and returns the path. [lengthScale] is Piper's
  /// duration scale (see `TtsSpeechRate.piperLengthScaleFor`): values
  /// above 1 speak slower. When omitted the native side uses 1.0.
  Future<String> synthesize({
    required String text,
    required String outputPath,
    double? lengthScale,
  }) async {
    final args = <String, dynamic>{'text': text, 'outputPath': outputPath};
    if (lengthScale != null) args['lengthScale'] = lengthScale;
    final result = await _invoke<String>('synthesize', args);
    return result ?? outputPath;
  }

  Future<void> unloadTts() => _invoke<void>('unloadTts');
}

abstract class LlmResource implements RuntimeResource {
  Future<String> chat(String prompt);
}

/// An [LlmResource] that can also generate incrementally: [chatStreamed]
/// emits the answer as a series of snapshots (each one the full answer
/// text so far, sanitized), so a UI bubble can grow token by token, and
/// [stopGeneration] ends a running generation early, keeping the text
/// produced so far.
abstract class StreamingLlmResource implements LlmResource {
  /// Context window (tokens) this resource loaded the model with.
  int get contextSize;

  /// Model family from the registry (e.g. `Qwen`, `Gemma`).
  String get modelFamily;

  Stream<String> chatStreamed(String prompt, {required int maxTokens});

  Future<void> stopGeneration();
}

class NativeLlmResource implements StreamingLlmResource {
  NativeLlmResource({
    required this.id,
    required this.modelPath,
    required this.ctx,
    this.family = '',
    NativeAiBridge? bridge,
  }) : _bridge = bridge ?? NativeAiBridge();

  @override
  final String id;
  final String modelPath;
  final int ctx;

  /// Model family from the registry (e.g. `Qwen`, `Gemma`). Controls the
  /// `/no_think` prefix and output sanitising.
  final String family;
  final NativeAiBridge _bridge;
  bool _loaded = false;

  @override
  ResourceKind get kind => ResourceKind.llm;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    await _bridge.loadLlm(modelPath: modelPath, ctx: ctx);
    _loaded = true;
  }

  @override
  Future<void> unload() async {
    if (!_loaded) return;
    try {
      await _bridge.unloadLlm();
    } finally {
      _loaded = false;
    }
  }

  @override
  Future<String> chat(String prompt) async {
    final prepared = prepareLlmPrompt(prompt: prompt, family: family);
    final raw = await _bridge.chat(prepared);
    return sanitizeLlmOutput(raw);
  }

  @override
  int get contextSize => ctx;

  @override
  String get modelFamily => family;

  @override
  Stream<String> chatStreamed(String prompt, {required int maxTokens}) {
    final prepared = prepareLlmPrompt(prompt: prompt, family: family);
    late StreamController<String> controller;
    StreamSubscription<NativeChatEvent>? subscription;
    var rawText = '';
    var lastEmitted = '';
    var finished = false;

    void finish(void Function() complete) {
      if (finished) return;
      finished = true;
      unawaited(subscription?.cancel());
      complete();
    }

    void fail(Object error) {
      finish(() {
        controller.addError(
          error is NativeAiUnavailable ? error : NativeAiUnavailable('$error'),
        );
        unawaited(controller.close());
      });
    }

    controller = StreamController<String>(
      onListen: () async {
        subscription = _bridge.chatEvents.listen(
          (event) {
            switch (event) {
              case NativeChatToken(:final text):
                rawText += text;
                final sanitized = sanitizeLlmOutput(rawText);
                if (sanitized != lastEmitted) {
                  lastEmitted = sanitized;
                  controller.add(sanitized);
                }
              case NativeChatDone(:final text):
                // The done event carries the authoritative full text
                // (the concatenation of pieces can differ when the
                // native side flushed a held-back UTF-8 tail).
                final sanitized = sanitizeLlmOutput(text);
                if (sanitized != lastEmitted) {
                  lastEmitted = sanitized;
                  controller.add(sanitized);
                }
                finish(controller.close);
              case NativeChatError(:final code, :final message):
                fail(NativeAiUnavailable('$code: $message'));
            }
          },
          onError: fail,
        );
        try {
          await _bridge.startChatStream(prepared, maxTokens: maxTokens);
        } catch (error) {
          fail(error);
        }
      },
      onCancel: () async {
        // The consumer went away mid-generation: stop the native side
        // instead of generating into the void.
        if (!finished) {
          finished = true;
          await subscription?.cancel();
          try {
            await _bridge.stopChatStream();
          } catch (_) {}
        }
      },
    );
    return controller.stream;
  }

  @override
  Future<void> stopGeneration() => _bridge.stopChatStream();
}

/// A loadable speech-to-text engine: a [RuntimeResource] that
/// transcribes recorded WAV files, optionally pinned to a [language]
/// (ISO code; null = native auto-detection).
abstract class SttTranscriber implements RuntimeResource {
  String get modelPath;

  Future<String> transcribe(String audioPath, {String? language});
}

class NativeSttResource implements SttTranscriber {
  NativeSttResource({
    required this.id,
    required this.modelPath,
    NativeAiBridge? bridge,
  }) : _bridge = bridge ?? NativeAiBridge();

  @override
  final String id;

  @override
  final String modelPath;
  final NativeAiBridge _bridge;
  bool _loaded = false;

  @override
  ResourceKind get kind => ResourceKind.stt;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    await _bridge.loadStt(modelPath: modelPath);
    _loaded = true;
  }

  @override
  Future<void> unload() async {
    if (!_loaded) return;
    try {
      await _bridge.unloadStt();
    } finally {
      _loaded = false;
    }
  }

  @override
  Future<String> transcribe(String audioPath, {String? language}) =>
      _bridge.transcribe(audioPath, language: language);
}

/// A loadable text-to-speech engine: a [RuntimeResource] that renders
/// text with one installed voice into WAV files.
abstract class TtsSynthesizer implements RuntimeResource {
  String get voicePath;

  /// Renders [text] into a WAV file at [outputPath] and returns the
  /// path. [lengthScale] is the engine's duration scale (Piper:
  /// `1 / speed factor`); null keeps the engine default of 1.0.
  Future<String> synthesize({
    required String text,
    required String outputPath,
    double? lengthScale,
  });
}

class NativeTtsResource implements TtsSynthesizer {
  NativeTtsResource({
    required this.id,
    required this.voicePath,
    NativeAiBridge? bridge,
  }) : _bridge = bridge ?? NativeAiBridge();

  @override
  final String id;

  @override
  final String voicePath;
  final NativeAiBridge _bridge;
  bool _loaded = false;

  @override
  ResourceKind get kind => ResourceKind.tts;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    await _bridge.loadTts(voicePath: voicePath);
    _loaded = true;
  }

  @override
  Future<void> unload() async {
    if (!_loaded) return;
    try {
      await _bridge.unloadTts();
    } finally {
      _loaded = false;
    }
  }

  @override
  Future<String> synthesize({
    required String text,
    required String outputPath,
    double? lengthScale,
  }) =>
      _bridge.synthesize(
        text: text,
        outputPath: outputPath,
        lengthScale: lengthScale,
      );
}
