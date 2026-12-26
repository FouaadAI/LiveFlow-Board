import 'package:flutter/services.dart';

import 'llm_prompt_policy.dart';
import 'resource_arbiter.dart';

class NativeAiUnavailable implements Exception {
  NativeAiUnavailable(this.message);

  final String message;

  @override
  String toString() => 'NativeAiUnavailable($message)';
}

/// MethodChannel bridge to the native AI runtime
/// (`com.fouaadai.liveflow/ai`).
///
/// The Kotlin side (`NativeAi.kt`) loads `libliveflow_ai.so` (JNI wrapper
/// around llama.cpp and whisper.cpp; Piper is not bundled yet). When the
/// library is missing or fails to load, the channel answers with the honest
/// error code `NATIVE_UNAVAILABLE`; the app never fakes a native call.
class NativeAiBridge {
  NativeAiBridge({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.fouaadai.liveflow/ai');

  final MethodChannel _channel;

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

  Future<String> chat(String prompt) async {
    final result = await _invoke<String>('chat', {'prompt': prompt});
    return result ?? '';
  }

  Future<void> unloadLlm() => _invoke<void>('unloadLlm');

  Future<void> loadStt({required String modelPath}) =>
      _invoke<void>('loadStt', {'modelPath': modelPath});

  Future<String> transcribe(String audioPath) async {
    final result = await _invoke<String>('transcribe', {'audioPath': audioPath});
    return result ?? '';
  }

  Future<void> unloadStt() => _invoke<void>('unloadStt');

  Future<void> loadTts({required String voicePath}) =>
      _invoke<void>('loadTts', {'voicePath': voicePath});

  Future<String> synthesize({required String text, required String outputPath}) async {
    final result = await _invoke<String>('synthesize', {'text': text, 'outputPath': outputPath});
    return result ?? outputPath;
  }

  Future<void> unloadTts() => _invoke<void>('unloadTts');
}

abstract class LlmResource implements RuntimeResource {
  Future<String> chat(String prompt);
}

class NativeLlmResource implements LlmResource {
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
}

class NativeSttResource implements RuntimeResource {
  NativeSttResource({
    required this.id,
    required this.modelPath,
    NativeAiBridge? bridge,
  }) : _bridge = bridge ?? NativeAiBridge();

  @override
  final String id;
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

  Future<String> transcribe(String audioPath) => _bridge.transcribe(audioPath);
}

class NativeTtsResource implements RuntimeResource {
  NativeTtsResource({
    required this.id,
    required this.voicePath,
    NativeAiBridge? bridge,
  }) : _bridge = bridge ?? NativeAiBridge();

  @override
  final String id;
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

  Future<String> synthesize({required String text, required String outputPath}) =>
      _bridge.synthesize(text: text, outputPath: outputPath);
}
