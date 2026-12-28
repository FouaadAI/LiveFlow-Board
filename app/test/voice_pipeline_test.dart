import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/runtime/fast_router.dart';
import 'package:liveflow/core/runtime/model_lifecycle_manager.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';

class _FakeLlm implements LlmResource {
  _FakeLlm({this.answer = 'Antwort vom lokalen Modell', this.fail = false});

  final String answer;
  final bool fail;
  bool _loaded = false;
  int loadCount = 0;
  int unloadCount = 0;
  int chatCount = 0;
  final List<String> prompts = [];

  @override
  ResourceKind get kind => ResourceKind.llm;

  @override
  String get id => 'fake-llm';

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    loadCount++;
    _loaded = true;
  }

  @override
  Future<void> unload() async {
    unloadCount++;
    _loaded = false;
  }

  @override
  Future<String> chat(String prompt) async {
    chatCount++;
    prompts.add(prompt);
    if (fail) throw StateError('llm exploded');
    return answer;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FastRouter router;

  setUpAll(() {
    final raw = jsonDecode(File('assets/data/intents.json').readAsStringSync());
    router = FastRouter.fromJson(raw as Map<String, dynamic>);
  });

  VoicePipeline buildPipeline({
    FakeTtsBackend? tts,
    FakeSttBackend? stt,
    LlmResource? llm,
    ModelLifecycleManager? lifecycle,
    bool cloudFallbackOptIn = false,
    String lang = 'en',
  }) {
    return VoicePipeline(
      router: router,
      lifecycle: lifecycle ?? ModelLifecycleManager(ResourceArbiter()),
      tts: tts ?? FakeTtsBackend(),
      stt: stt ?? FakeSttBackend(),
      llm: llm,
      cloudFallbackOptIn: cloudFallbackOptIn,
      lang: lang,
    );
  }

  test('fixed intents without an executor answer honestly not-available instead of echoing the classification', () async {
    final tts = FakeTtsBackend();
    final llm = _FakeLlm();
    final pipeline = buildPipeline(tts: tts, llm: llm, lang: 'de');

    final result = await pipeline.handleText('Timer 5 Minuten');
    expect(result.intent, 'timer_set');
    expect(result.params['duration_sec'], 300);
    expect(result.routerOnly, isTrue);
    expect(result.usedLlm, isFalse);
    expect(result.executed, isFalse);
    expect(result.spoken, isTrue);
    // The old facade spoke the classification back ("timer_set
    // (duration_sec=300)") as if the timer had been set. Without an
    // executor the only honest answer is "not available".
    expect(result.responseKey, 'voice.not_available');
    expect(result.responseText, isNot(contains('timer_set')));
    expect(result.responseText, isNot(contains('duration_sec')));
    expect(result.cloudFallbackHint, isFalse);
    expect(tts.spoken, [result.responseText]);
    expect(llm.chatCount, 0);
    expect(llm.loadCount, 0);
  });

  test('speak: false suppresses TTS output', () async {
    final tts = FakeTtsBackend();
    final pipeline = buildPipeline(tts: tts);
    final result = await pipeline.handleText('mute the sound', speak: false);
    expect(result.routerOnly, isTrue);
    expect(result.spoken, isFalse);
    expect(tts.spoken, isEmpty);
  });

  test('TTS failures never break the response', () async {
    final pipeline = VoicePipeline(
      router: router,
      lifecycle: ModelLifecycleManager(ResourceArbiter()),
      tts: _ThrowingTts(),
      stt: FakeSttBackend(),
    );
    final result = await pipeline.handleText('timer 1 minute');
    expect(result.intent, 'timer_set');
    expect(result.spoken, isFalse);
  });

  test('unknown utterance without local model returns no_model and no cloud hint by default', () async {
    final tts = FakeTtsBackend();
    final pipeline = buildPipeline(tts: tts);
    final result = await pipeline.handleText('Wie ist das Wetter morgen?');
    expect(result.intent, 'unknown');
    expect(result.usedLlm, isFalse);
    expect(result.routerOnly, isFalse);
    expect(result.responseKey, 'voice.no_model');
    expect(result.cloudFallbackHint, isFalse);
    expect(result.spoken, isFalse);
    expect(tts.spoken, isEmpty);
  });

  test('cloud hint only appears with explicit opt-in', () async {
    final pipeline = buildPipeline(cloudFallbackOptIn: true);
    final result = await pipeline.handleText('Wie ist das Wetter morgen?');
    expect(result.responseKey, 'voice.no_model');
    expect(result.cloudFallbackHint, isTrue);
  });

  test('unknown utterance escalates to the active local LLM and speaks the answer', () async {
    final tts = FakeTtsBackend();
    final llm = _FakeLlm(answer: 'Morgen wird es sonnig.');
    final lifecycle = ModelLifecycleManager(ResourceArbiter());
    final pipeline = buildPipeline(tts: tts, llm: llm, lifecycle: lifecycle, lang: 'de');

    final result = await pipeline.handleText('Wie ist das Wetter morgen?');
    expect(result.usedLlm, isTrue);
    expect(result.routerOnly, isFalse);
    expect(result.responseText, 'Morgen wird es sonnig.');
    expect(result.responseKey, isNull);
    expect(result.spoken, isTrue);
    expect(llm.prompts, ['Wie ist das Wetter morgen?']);
    expect(llm.isLoaded, isTrue);
    expect(lifecycle.active, same(llm), reason: 'LLM is registered with the arbiter');
    expect(tts.spoken, ['Morgen wird es sonnig.']);
  });

  test('LLM failure falls back honestly to no_model', () async {
    final llm = _FakeLlm(fail: true);
    final pipeline = buildPipeline(llm: llm);
    final result = await pipeline.handleText('Wie ist das Wetter morgen?');
    expect(result.usedLlm, isFalse);
    expect(result.responseKey, 'voice.no_model');
    expect(result.spoken, isFalse);
  });

  test('native LLM without bundled runtime reports NATIVE_UNAVAILABLE -> no_model', () async {
    final resource = NativeLlmResource(
      id: 'gemma-4-e2b-q4_k_m',
      modelPath: '/missing/model.gguf',
      ctx: 2048,
    );
    final pipeline = buildPipeline(llm: resource);
    final result = await pipeline.handleText('Wie ist das Wetter morgen?');
    expect(result.usedLlm, isFalse);
    expect(result.responseKey, 'voice.no_model');
    expect(resource.isLoaded, isFalse);
  });

  test('switching to another runtime resource unloads the LLM via the arbiter', () async {
    final arbiter = ResourceArbiter();
    final lifecycle = ModelLifecycleManager(arbiter);
    final llm = _FakeLlm();
    await lifecycle.activate(llm);
    expect(llm.isLoaded, isTrue);

    final ttsResource = FakeRuntimeResource(kind: ResourceKind.tts, id: 'piper');
    await lifecycle.activate(ttsResource);
    expect(llm.isLoaded, isFalse);
    expect(llm.unloadCount, 1);
    expect(ttsResource.isLoaded, isTrue);
    expect(lifecycle.activeKind, ResourceKind.tts);
  });

  test('handleVoice: unavailable STT, denied mic and successful recognition', () async {
    final unavailable = buildPipeline(stt: FakeSttBackend(available: false));
    final r1 = await unavailable.handleVoice();
    expect(r1.responseKey, 'voice.unavailable');
    expect(r1.intent, 'unknown');

    final denied = buildPipeline(
      stt: FakeSttBackend(nextFailure: SttFailure.permissionDenied),
    );
    final r2 = await denied.handleVoice();
    expect(r2.responseKey, 'voice.mic_denied');

    final tts = FakeTtsBackend();
    final stt = FakeSttBackend(nextText: 'Timer 5 Minuten');
    final ok = buildPipeline(tts: tts, stt: stt);
    final r3 = await ok.handleVoice();
    expect(stt.listenCount, 1);
    expect(r3.intent, 'timer_set');
    expect(r3.routerOnly, isTrue);
    expect(r3.executed, isFalse);
    expect(r3.responseKey, 'voice.not_available');
    expect(tts.spoken, hasLength(1));
  });

  test('handleVoice: failure causes stay distinct (permission vs silence vs outage)', () async {
    // Recognizer failed to initialize AND the permission is missing:
    // the permission is the actionable reason.
    final initDenied = buildPipeline(
      stt: FakeSttBackend(available: false, permissionGranted: false),
    );
    expect((await initDenied.handleVoice()).responseKey, 'voice.mic_denied');

    // Recognizer initialized, but the permission was revoked meanwhile.
    final listenDenied = buildPipeline(
      stt: FakeSttBackend(nextFailure: SttFailure.permissionDenied),
    );
    expect((await listenDenied.handleVoice()).responseKey, 'voice.mic_denied');

    // The user simply said nothing: NOT a permission problem — this used
    // to be reported as "microphone denied" as well.
    final silent = buildPipeline(stt: FakeSttBackend(nextText: null));
    expect((await silent.handleVoice()).responseKey, 'voice.not_recognized');

    final silentExplicit = buildPipeline(
      stt: FakeSttBackend(nextFailure: SttFailure.noSpeech),
    );
    expect(
      (await silentExplicit.handleVoice()).responseKey,
      'voice.not_recognized',
    );

    // Backend died mid-listen.
    final outage = buildPipeline(
      stt: FakeSttBackend(nextFailure: SttFailure.unavailable),
    );
    expect((await outage.handleVoice()).responseKey, 'voice.unavailable');
  });

  group('NativeAiBridge', () {
    const deviceChannel = MethodChannel('com.fouaadai.liveflow/ai');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(deviceChannel, null);
    });

    test('without native implementation it reports unavailable instead of faking success', () async {
      final bridge = NativeAiBridge();
      final status = await bridge.runtimeStatus();
      expect(status['available'], isFalse);
      expect(status['reason'], 'NATIVE_UNAVAILABLE');
      await expectLater(
        bridge.loadLlm(modelPath: '/x.gguf', ctx: 2048),
        throwsA(isA<NativeAiUnavailable>()),
      );
    });

    test('forwards calls to the platform channel', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(deviceChannel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'runtimeStatus' => {'available': true, 'reason': 'ok', 'llama': true, 'whisper': true, 'piper': true},
          'chat' => 'Hallo von llama.cpp',
          'synthesize' => '/tmp/out.wav',
          _ => null,
        };
      });
      final bridge = NativeAiBridge();
      expect((await bridge.runtimeStatus())['available'], isTrue);
      await bridge.loadLlm(modelPath: '/models/gemma.gguf', ctx: 4096);
      expect(await bridge.chat('Hi'), 'Hallo von llama.cpp');
      await bridge.unloadLlm();
      expect(await bridge.synthesize(text: 'Hallo', outputPath: '/tmp/out.wav'), '/tmp/out.wav');

      expect(calls.map((c) => c.method), ['runtimeStatus', 'loadLlm', 'chat', 'unloadLlm', 'synthesize']);
      expect(calls[1].arguments, {'modelPath': '/models/gemma.gguf', 'ctx': 4096});
      expect(calls[2].arguments, {'prompt': 'Hi'});
      expect(calls[4].arguments, {'text': 'Hallo', 'outputPath': '/tmp/out.wav'});
    });

    test('platform errors are converted to NativeAiUnavailable', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(deviceChannel, (call) async {
        throw PlatformException(code: 'NATIVE_UNAVAILABLE', message: 'not bundled');
      });
      final bridge = NativeAiBridge();
      final status = await bridge.runtimeStatus();
      expect(status['available'], isFalse);
      expect(status['reason'], 'NATIVE_UNAVAILABLE');
      await expectLater(bridge.loadStt(modelPath: '/x.bin'), throwsA(isA<NativeAiUnavailable>()));
    });

    test('NativeLlmResource loads and unloads through the channel', () async {
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(deviceChannel, (call) async {
        calls.add(call.method);
        return call.method == 'chat' ? 'ok' : null;
      });
      final resource = NativeLlmResource(id: 'm', modelPath: '/m.gguf', ctx: 1024);
      expect(resource.kind, ResourceKind.llm);
      expect(resource.isLoaded, isFalse);
      await resource.load();
      expect(resource.isLoaded, isTrue);
      expect(await resource.chat('ping'), 'ok');
      await resource.unload();
      expect(resource.isLoaded, isFalse);
      await resource.unload(); // no double unload call
      expect(calls, ['loadLlm', 'chat', 'unloadLlm']);
    });
  });
}

class _ThrowingTts implements TtsBackend {
  @override
  Future<void> speak(String text, {String? lang}) async => throw StateError('tts failed');

  @override
  void setRateFactor(double factor) {}

  @override
  Future<void> stop() async {}
}
