import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:liveflow/core/audio/audio_recorder.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/runtime/fast_router.dart';
import 'package:liveflow/core/runtime/model_lifecycle_manager.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/runtime/whisper_stt.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';

import 'test_helpers.dart';

/// Test transcriber standing in for the native whisper.cpp resource.
class FakeSttTranscriber implements SttTranscriber {
  FakeSttTranscriber({
    required this.modelPath,
    this.textToReturn = 'erkannter text',
    this.errorOnLoad,
    this.errorOnTranscribe,
  });

  @override
  final String modelPath;
  String textToReturn;
  Object? errorOnLoad;
  Object? errorOnTranscribe;

  bool _loaded = false;
  int loadCount = 0;
  int unloadCount = 0;
  final List<({String path, String? language})> transcribeCalls = [];

  @override
  String get id => 'model.whisper';

  @override
  ResourceKind get kind => ResourceKind.stt;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    loadCount++;
    final error = errorOnLoad;
    if (error != null) throw error;
    _loaded = true;
  }

  @override
  Future<void> unload() async {
    unloadCount++;
    _loaded = false;
  }

  @override
  Future<String> transcribe(String audioPath, {String? language}) async {
    transcribeCalls.add((path: audioPath, language: language));
    final error = errorOnTranscribe;
    if (error != null) throw error;
    return textToReturn;
  }
}

/// Builds a canonical 16-bit PCM mono WAV in memory.
Uint8List buildWav(List<int> samples, {int sampleRate = 16000}) {
  final data = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(i * 2, samples[i], Endian.little);
  }
  final bytes = BytesBuilder();
  void ascii(String s) => bytes.add(s.codeUnits);
  void u32(int v) {
    final b = ByteData(4)..setUint32(0, v, Endian.little);
    bytes.add(b.buffer.asUint8List());
  }

  void u16(int v) {
    final b = ByteData(2)..setUint16(0, v, Endian.little);
    bytes.add(b.buffer.asUint8List());
  }

  ascii('RIFF');
  u32(36 + data.lengthInBytes);
  ascii('WAVE');
  ascii('fmt ');
  u32(16);
  u16(1);
  u16(1);
  u32(sampleRate);
  u32(sampleRate * 2);
  u16(2);
  u16(16);
  ascii('data');
  u32(data.lengthInBytes);
  bytes.add(data.buffer.asUint8List());
  return bytes.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('whisperLanguageFor', () {
    test('maps app languages to whisper codes', () {
      expect(whisperLanguageFor('de'), 'de');
      expect(whisperLanguageFor('ar'), 'ar');
      expect(whisperLanguageFor('en'), 'en');
      expect(whisperLanguageFor('zh'), 'zh');
    });

    test('strips region suffixes', () {
      expect(whisperLanguageFor('en-GB'), 'en');
      expect(whisperLanguageFor('pt_BR'), 'pt');
      expect(whisperLanguageFor('DE'), 'de');
    });

    test('returns null for languages whisper does not carry', () {
      expect(whisperLanguageFor('xx'), isNull);
      expect(whisperLanguageFor('tlh'), isNull);
      expect(whisperLanguageFor(''), isNull);
    });

    test('every shipped app language is carried by whisper', () {
      // The 40 app languages (i18n table) — recognition must be pinnable
      // to the app language for every one of them.
      const appLanguages = [
        'ar', 'bg', 'bn', 'cs', 'da', 'de', 'el', 'en', 'en-GB', 'es',
        'fa', 'fi', 'fr', 'he', 'hi', 'hr', 'hu', 'id', 'it', 'ja', 'ko',
        'ms', 'nl', 'no', 'pl', 'pt', 'ro', 'ru', 'sk', 'sr', 'sv', 'sw',
        'ta', 'te', 'th', 'tr', 'uk', 'ur', 'vi', 'zh',
      ];
      for (final lang in appLanguages) {
        expect(whisperLanguageFor(lang), isNotNull, reason: lang);
      }
    });
  });

  group('WhisperModelLocator', () {
    late Directory temp;

    setUp(() async {
      temp = await makeTempDir('liveflow_whisper_locator_');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('null without a pack, base alone, small preferred', () async {
      final locator = WhisperModelLocator(temp.path);
      expect(locator.locate(), isNull);
      final dir = Directory(p.join(temp.path, 'models', 'whisper'));
      await dir.create(recursive: true);
      await File(p.join(dir.path, 'ggml-base.bin')).writeAsBytes([1]);
      expect(locator.locate(), p.join(dir.path, 'ggml-base.bin'));
      await File(p.join(dir.path, 'ggml-small.bin')).writeAsBytes([1]);
      expect(locator.locate(), p.join(dir.path, 'ggml-small.bin'));
    });
  });

  group('applyWavGain (Python AGC parity)', () {
    late Directory temp;

    setUp(() async {
      temp = await makeTempDir('liveflow_agc_');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    Future<File> writeWav(List<int> samples) async {
      final file = File(p.join(temp.path, 'take.wav'));
      await file.writeAsBytes(buildWav(samples));
      return file;
    }

    List<int> readSamples(File file) {
      final bytes = file.readAsBytesSync();
      final view = ByteData.sublistView(bytes);
      final samples = <int>[];
      for (var i = 44; i + 1 < bytes.length; i += 2) {
        samples.add(view.getInt16(i, Endian.little));
      }
      return samples;
    }

    test('amplifies a quiet take towards -6 dBFS', () async {
      final file = await writeWav([1000, -1000, 500, 0]);
      final gain = applyWavGain(file);
      expect(gain, closeTo(16418 / 1000, 0.01));
      final samples = readSamples(file);
      expect(samples[0], closeTo(16418, 2));
      expect(samples[1], closeTo(-16418, 2));
    });

    test('gain is clamped at x32', () async {
      final file = await writeWav([100, -50]);
      final gain = applyWavGain(file);
      expect(gain, 32.0);
      expect(readSamples(file)[0], 3200);
    });

    test('loud takes and silence are left unchanged', () async {
      final loud = await writeWav([20000, -20000]);
      expect(applyWavGain(loud), 1.0);
      expect(readSamples(loud)[0], 20000);
      final silent = await writeWav([0, 0, 0]);
      expect(applyWavGain(silent), 1.0);
    });

    test('non-PCM16 files pass through untouched', () async {
      final file = File(p.join(temp.path, 'other.wav'));
      final bytes = Uint8List.fromList(List.filled(100, 7));
      await file.writeAsBytes(bytes);
      expect(applyWavGain(file), 1.0);
      expect(file.readAsBytesSync(), bytes);
    });
  });

  group('WhisperSttBackend', () {
    late Directory temp;
    late Directory dataRoot;
    late FakeAudioRecorder recorder;
    late List<FakeSttTranscriber> created;
    late String lang;
    late int releaseCount;
    FakeSttTranscriber Function(String)? transcriberHook;

    setUp(() async {
      temp = await makeTempDir('liveflow_whisper_backend_');
      dataRoot = Directory(p.join(temp.path, 'data'))..createSync();
      recorder = FakeAudioRecorder();
      created = [];
      lang = 'de';
      releaseCount = 0;
      transcriberHook = null;
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    Future<void> installPack({bool small = true}) async {
      final dir = Directory(p.join(dataRoot.path, 'models', 'whisper'));
      await dir.create(recursive: true);
      await File(p.join(dir.path, small ? 'ggml-small.bin' : 'ggml-base.bin'))
          .writeAsBytes([1, 2, 3]);
    }

    WhisperSttBackend buildBackend({
      Future<bool> Function()? nativeProbe,
      Duration idleUnloadDelay = const Duration(seconds: 45),
    }) {
      return WhisperSttBackend(
        modelLocator: WhisperModelLocator(dataRoot.path),
        transcriberFactory: (path) {
          final fake =
              transcriberHook?.call(path) ?? FakeSttTranscriber(modelPath: path);
          created.add(fake);
          return fake;
        },
        recorder: recorder,
        langProvider: () => lang,
        activate: (resource) => resource.load(),
        releaseResource: () async {
          releaseCount++;
          final resource = created.isEmpty ? null : created.last;
          await resource?.unload();
        },
        recordingsDir: () async =>
            Directory(p.join(temp.path, 'recordings')),
        nativeProbe: nativeProbe,
        idleUnloadDelay: idleUnloadDelay,
      );
    }

    test('pack missing: not available, listen reports unavailable',
        () async {
      final backend = buildBackend();
      expect(await backend.initialize(), isFalse);
      expect(backend.isAvailable, isFalse);
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.unavailable);
      expect(outcome.engine, SttEngine.whisper);
      expect(recorder.recordCount, 0);
    });

    test('native probe veto: pack present but engine library missing',
        () async {
      await installPack();
      final backend = buildBackend(nativeProbe: () async => false);
      expect(await backend.initialize(), isFalse);
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.unavailable);
      expect(recorder.recordCount, 0);
    });

    test('happy path: records, transcribes in the app language, cleans up',
        () async {
      await installPack();
      final backend = buildBackend();
      expect(await backend.initialize(), isTrue);
      final outcome = await backend.listen();
      expect(outcome.hasText, isTrue);
      expect(outcome.text, 'erkannter text');
      expect(outcome.engine, SttEngine.whisper);
      final fake = created.single;
      expect(fake.modelPath, endsWith('ggml-small.bin'));
      expect(fake.loadCount, 1);
      expect(fake.transcribeCalls.single.language, 'de');
      expect(recorder.recordCount, 1);
      // The temporary WAV is gone after the listen.
      final recordings = Directory(p.join(temp.path, 'recordings'));
      expect(recordings.listSync(), isEmpty);
    });

    test('region languages are pinned to their base code', () async {
      await installPack();
      lang = 'en-GB';
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.hasText, isTrue);
      expect(created.single.transcribeCalls.single.language, 'en');
    });

    test('arabic app language reaches the engine as ar', () async {
      await installPack();
      lang = 'ar';
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.hasText, isTrue);
      expect(created.single.transcribeCalls.single.language, 'ar');
    });

    test('unsupported language: honest failure, nothing recorded',
        () async {
      await installPack();
      lang = 'xx';
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.languageUnsupported);
      expect(outcome.engine, SttEngine.whisper);
      expect(recorder.recordCount, 0);
      expect(created, isEmpty);
    });

    test('permission denied: no recording, distinct failure', () async {
      await installPack();
      recorder.permissionGranted = false;
      recorder.grantOnRequest = false;
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.permissionDenied);
      expect(recorder.requestCount, 1);
      expect(recorder.recordCount, 0);
    });

    test('permission granted through the request flow', () async {
      await installPack();
      recorder.permissionGranted = false;
      recorder.grantOnRequest = true;
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.hasText, isTrue);
      expect(recorder.recordCount, 1);
    });

    test('empty transcription is noSpeech, not a fake success', () async {
      await installPack();
      transcriberHook = (path) =>
          FakeSttTranscriber(modelPath: path, textToReturn: '   ');
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.noSpeech);
      expect(outcome.engine, SttEngine.whisper);
    });

    test('native load failure reports unavailable', () async {
      await installPack();
      transcriberHook = (path) => FakeSttTranscriber(
            modelPath: path,
            errorOnLoad: NativeAiUnavailable('NATIVE_UNAVAILABLE: loadStt'),
          );
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.unavailable);
      expect(recorder.recordCount, 0);
    });

    test('native transcribe failure reports unavailable', () async {
      await installPack();
      transcriberHook = (path) => FakeSttTranscriber(
            modelPath: path,
            errorOnTranscribe: NativeAiUnavailable('STT_FAILED: boom'),
          );
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.unavailable);
      expect(outcome.engine, SttEngine.whisper);
    });

    test('recorder failure reports unavailable', () async {
      await installPack();
      recorder.errorOnRecord = AudioRecorderException('RECORD_FAILED');
      final backend = buildBackend();
      final outcome = await backend.listen();
      expect(outcome.failure, SttFailure.unavailable);
    });

    test('activity phases: load, record, transcribe — then record only',
        () async {
      await installPack();
      final backend = buildBackend();
      final phases = <SttActivity>[];
      final sub = backend.activity.listen(phases.add);
      await backend.listen();
      await backend.listen();
      await sub.cancel();
      expect(phases, [
        SttActivity.loadingModel,
        SttActivity.recording,
        SttActivity.transcribing,
        // Second listen: the model is still loaded (idle unload is 45 s).
        SttActivity.recording,
        SttActivity.transcribing,
      ]);
      expect(created.single.loadCount, 1);
    });

    test('idle unload releases the resource after the delay', () async {
      await installPack();
      final backend = buildBackend(
        idleUnloadDelay: const Duration(milliseconds: 30),
      );
      await backend.listen();
      expect(created.single.isLoaded, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(releaseCount, 1);
      expect(created.single.isLoaded, isFalse);
      // The next listen loads the model again.
      await backend.listen();
      expect(created.single.loadCount, 2);
    });

    test('stop ends the recording and the listen transcribes it',
        () async {
      await installPack();
      recorder.autoFinish = null; // manual completion
      final backend = buildBackend();
      final outcomeFuture = backend.listen();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(recorder.isRecording, isTrue);
      await backend.stop();
      final outcome = await outcomeFuture;
      expect(outcome.hasText, isTrue);
      expect(recorder.stopCount, 1);
    });
  });

  group('CompositeSttBackend', () {
    late Directory temp;
    late Directory dataRoot;

    setUp(() async {
      temp = await makeTempDir('liveflow_composite_');
      dataRoot = Directory(p.join(temp.path, 'data'))..createSync();
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    Future<WhisperSttBackend> whisperBackend({
      bool pack = true,
      String lang = 'de',
      FakeSttTranscriber Function(String)? hook,
      FakeAudioRecorder? recorder,
    }) async {
      if (pack) {
        final dir = Directory(p.join(dataRoot.path, 'models', 'whisper'));
        await dir.create(recursive: true);
        await File(p.join(dir.path, 'ggml-small.bin')).writeAsBytes([1]);
      }
      return WhisperSttBackend(
        modelLocator: WhisperModelLocator(dataRoot.path),
        transcriberFactory: (path) =>
            hook?.call(path) ?? FakeSttTranscriber(modelPath: path),
        recorder: recorder ?? FakeAudioRecorder(),
        langProvider: () => lang,
        activate: (resource) => resource.load(),
        releaseResource: () async {},
        recordingsDir: () async => Directory(p.join(temp.path, 'rec')),
      );
    }

    test('without the pack the device recognizer serves', () async {
      final fallback = FakeSttBackend(
        nextText: 'vom gerät erkannt',
        engine: SttEngine.device,
      );
      final composite = CompositeSttBackend(
        primary: await whisperBackend(pack: false),
        fallback: fallback,
      );
      expect(await composite.initialize(), isTrue);
      final outcome = await composite.listen();
      expect(outcome.text, 'vom gerät erkannt');
      expect(outcome.engine, SttEngine.device);
      expect(fallback.listenCount, 1);
    });

    test('whisper success: the fallback is never asked', () async {
      final fallback = FakeSttBackend(nextText: 'fallback');
      final composite = CompositeSttBackend(
        primary: await whisperBackend(),
        fallback: fallback,
      );
      final outcome = await composite.listen();
      expect(outcome.engine, SttEngine.whisper);
      expect(fallback.listenCount, 0);
    });

    test('native failure despite the pack falls back to the device',
        () async {
      final fallback = FakeSttBackend(
        nextText: 'fallback text',
        engine: SttEngine.device,
      );
      final composite = CompositeSttBackend(
        primary: await whisperBackend(
          hook: (path) => FakeSttTranscriber(
            modelPath: path,
            errorOnTranscribe: NativeAiUnavailable('STT_FAILED'),
          ),
        ),
        fallback: fallback,
      );
      final outcome = await composite.listen();
      expect(outcome.text, 'fallback text');
      expect(outcome.engine, SttEngine.device);
    });

    test('permission denial from whisper is returned, not retried',
        () async {
      final recorder = FakeAudioRecorder()
        ..permissionGranted = false
        ..grantOnRequest = false;
      final fallback = FakeSttBackend(nextText: 'fallback');
      final composite = CompositeSttBackend(
        primary: await whisperBackend(recorder: recorder),
        fallback: fallback,
      );
      final outcome = await composite.listen();
      expect(outcome.failure, SttFailure.permissionDenied);
      expect(fallback.listenCount, 0);
    });

    test('unsupported language: device recognizer may still serve',
        () async {
      final fallback = FakeSttBackend(
        nextText: 'device text',
        engine: SttEngine.device,
      );
      final composite = CompositeSttBackend(
        primary: await whisperBackend(lang: 'xx'),
        fallback: fallback,
      );
      final outcome = await composite.listen();
      expect(outcome.text, 'device text');
      expect(outcome.engine, SttEngine.device);
    });

    test('unsupported language everywhere: the honest language failure '
        'is the answer', () async {
      final fallback = FakeSttBackend(
        available: true,
        nextFailure: SttFailure.unavailable,
        engine: SttEngine.device,
      );
      final composite = CompositeSttBackend(
        primary: await whisperBackend(lang: 'xx'),
        fallback: fallback,
      );
      final outcome = await composite.listen();
      expect(outcome.failure, SttFailure.languageUnsupported);
      expect(outcome.engine, SttEngine.whisper);
    });
  });

  group('native bridge STT wiring', () {
    const channel = MethodChannel('com.fouaadai.liveflow/ai');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'transcribe' ? 'hallo welt' : null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('transcribe passes the language to the native side', () async {
      final bridge = NativeAiBridge(channel: channel);
      final text = await bridge.transcribe('/tmp/a.wav', language: 'ar');
      expect(text, 'hallo welt');
      expect(calls.single.method, 'transcribe');
      expect(calls.single.arguments, {'audioPath': '/tmp/a.wav', 'language': 'ar'});
    });

    test('transcribe without a language omits the argument', () async {
      final bridge = NativeAiBridge(channel: channel);
      await bridge.transcribe('/tmp/a.wav');
      expect(calls.single.arguments, {'audioPath': '/tmp/a.wav'});
    });

    test('NativeSttResource forwards model path and language', () async {
      final resource = NativeSttResource(
        id: 'model.whisper',
        modelPath: '/data/models/whisper/ggml-small.bin',
        bridge: NativeAiBridge(channel: channel),
      );
      await resource.load();
      expect(resource.isLoaded, isTrue);
      expect(calls[0].method, 'loadStt');
      expect(calls[0].arguments, {
        'modelPath': '/data/models/whisper/ggml-small.bin',
      });
      final text = await resource.transcribe('/tmp/a.wav', language: 'de');
      expect(text, 'hallo welt');
      expect(calls[1].arguments, {'audioPath': '/tmp/a.wav', 'language': 'de'});
      await resource.unload();
      expect(calls[2].method, 'unloadStt');
      expect(resource.isLoaded, isFalse);
    });
  });

  group('PlatformAudioRecorder channel wiring', () {
    const channel = MethodChannel('com.fouaadai.liveflow/recorder');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'hasPermission' || 'requestPermission' => true,
          'record' => '/tmp/take.wav',
          _ => null,
        };
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('record forwards path and timing parameters', () async {
      final recorder = PlatformAudioRecorder(channel: channel);
      final path = await recorder.record(
        path: '/tmp/take.wav',
        maxDuration: const Duration(seconds: 30),
        silenceStop: const Duration(milliseconds: 2500),
        noSpeechTimeout: const Duration(seconds: 8),
      );
      expect(path, '/tmp/take.wav');
      expect(calls.single.method, 'record');
      expect(calls.single.arguments, {
        'path': '/tmp/take.wav',
        'maxDurationMs': 30000,
        'silenceStopMs': 2500,
        'noSpeechTimeoutMs': 8000,
      });
    });

    test('permission and stop/cancel map to the channel', () async {
      final recorder = PlatformAudioRecorder(channel: channel);
      expect(await recorder.hasPermission(), isTrue);
      expect(await recorder.requestPermission(), isTrue);
      await recorder.stop();
      await recorder.cancel();
      expect(
        calls.map((c) => c.method),
        ['hasPermission', 'requestPermission', 'stopRecording', 'cancelRecording'],
      );
    });

    test('a platform error surfaces as AudioRecorderException', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'RECORD_FAILED', message: 'no mic');
      });
      final recorder = PlatformAudioRecorder(channel: channel);
      await expectLater(
        recorder.record(
          path: '/tmp/take.wav',
          maxDuration: const Duration(seconds: 5),
          silenceStop: const Duration(seconds: 1),
          noSpeechTimeout: const Duration(seconds: 2),
        ),
        throwsA(isA<AudioRecorderException>()),
      );
    });
  });

  group('pipeline + services integration', () {
    test('pipeline maps the language failure to its own message key',
        () async {
      final pipeline = VoicePipeline(
        router: await _loadRouter(),
        lifecycle: ModelLifecycleManager(ResourceArbiter()),
        tts: FakeTtsBackend(),
        stt: FakeSttBackend(
          nextFailure: SttFailure.languageUnsupported,
          engine: SttEngine.whisper,
        ),
        lang: 'xx',
      );
      final result = await pipeline.handleVoice(speak: false);
      expect(result.responseKey, 'voice.stt_language_unsupported');
      expect(result.sttEngine, SttEngine.whisper);
    });

    test('default bootstrap wires the composite STT service', () async {
      sqfliteFfiInit();
      final temp = await makeTempDir('liveflow_whisper_services_');
      try {
        final services = await AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: databaseFactoryFfi,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(),
          tts: FakeTtsBackend(),
          restoreActiveModel: false,
        );
        expect(services.stt, isA<CompositeSttBackend>());
        // No whisper pack in the fresh data root: not available, and the
        // shared service is the one the voice pipeline listens through.
        expect(services.stt.isAvailable, isFalse);
        expect(identical(services.voicePipeline.stt, services.stt), isTrue);
        await services.shutdown();
      } finally {
        await temp.delete(recursive: true);
      }
    });

    test('voice, scribe and chat share the one wired STT service',
        () async {
      sqfliteFfiInit();
      final temp = await makeTempDir('liveflow_whisper_shared_');
      try {
        final dataRoot = Directory(p.join(temp.path, 'data'))..createSync();
        final whisperDir =
            Directory(p.join(dataRoot.path, 'models', 'whisper'))
              ..createSync(recursive: true);
        File(p.join(whisperDir.path, 'ggml-small.bin')).writeAsBytes([1]);
        final transcriber = FakeSttTranscriber(
          modelPath: p.join(whisperDir.path, 'ggml-small.bin'),
          textToReturn: 'Schreibe 2 kg Mehl auf die Einkaufsliste',
        );
        final whisper = WhisperSttBackend(
          modelLocator: WhisperModelLocator(dataRoot.path),
          transcriberFactory: (_) => transcriber,
          recorder: FakeAudioRecorder(),
          langProvider: () => 'de',
          activate: (resource) => resource.load(),
          releaseResource: () async {},
          recordingsDir: () async => Directory(p.join(temp.path, 'rec')),
        );
        final composite = CompositeSttBackend(
          primary: whisper,
          fallback: FakeSttBackend(available: false),
        );
        final services = await AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: databaseFactoryFfi,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(),
          tts: FakeTtsBackend(),
          stt: composite,
          restoreActiveModel: false,
        );
        // The exact call Scribe and the chat input make on services.stt:
        final outcome = await services.stt.listen();
        expect(outcome.hasText, isTrue);
        expect(outcome.engine, SttEngine.whisper);
        expect(transcriber.transcribeCalls.single.language, 'de');
        // And the voice pipeline runs through the same service instance:
        await services.settingsController.update(
          services.settings.copyWith(lang: 'de'),
        );
        await services.syncVoiceSettings();
        final result = await services.voicePipeline.handleVoice(speak: false);
        expect(result.intent, 'lists_add');
        expect(result.executed, isTrue);
        expect(result.sttEngine, SttEngine.whisper);
        await services.shutdown();
      } finally {
        await temp.delete(recursive: true);
      }
    });
  });
}

Future<FastRouter> _loadRouter() async {
  final raw = jsonDecode(File('assets/data/intents.json').readAsStringSync());
  return FastRouter.fromJson(raw as Map<String, dynamic>);
}
