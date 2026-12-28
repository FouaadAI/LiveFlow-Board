import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/piper_tts.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';

import 'test_helpers.dart';

/// Test synthesizer standing in for the native Piper resource. Writes a
/// small dummy WAV file per synthesis (a completed synthesis without a
/// file would be a broken engine, not a test shortcut).
class FakeTtsSynthesizer implements TtsSynthesizer {
  FakeTtsSynthesizer({
    required this.voicePath,
    this.errorOnLoad,
    this.errorsByCall = const {},
    this.writeFile = true,
  });

  @override
  final String voicePath;
  Object? errorOnLoad;

  /// Errors thrown by synthesize, keyed by zero-based call index.
  Map<int, Object> errorsByCall;
  bool writeFile;

  bool _loaded = false;
  int loadCount = 0;
  int unloadCount = 0;
  final List<({String text, String outputPath, double? lengthScale})>
      synthCalls = [];

  @override
  String get id => 'voice.piper';

  @override
  ResourceKind get kind => ResourceKind.tts;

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
  Future<String> synthesize({
    required String text,
    required String outputPath,
    double? lengthScale,
  }) async {
    synthCalls.add((
      text: text,
      outputPath: outputPath,
      lengthScale: lengthScale,
    ));
    final error = errorsByCall[synthCalls.length - 1];
    if (error != null) throw error;
    if (writeFile) {
      final file = File(outputPath);
      await file.create(recursive: true);
      await file.writeAsBytes(const [0x52, 0x49, 0x46, 0x46]); // 'RIFF'
    }
    return outputPath;
  }
}

/// Test player for the synthesized segment files.
class FakeTtsPlayer implements AudioPlaybackBackend {
  final StreamController<void> _completed =
      StreamController<void>.broadcast();
  final StreamController<String> _errors =
      StreamController<String>.broadcast();
  final List<String> played = [];
  int playAttempts = 0;
  int stopCount = 0;
  bool autoComplete = true;

  /// Zero-based play index from which play() throws
  /// [AudioPlaybackUnavailableException]; -1 disables.
  int throwFromPlayIndex = -1;

  @override
  Stream<void> get onCompleted => _completed.stream;

  @override
  Stream<String> get onError => _errors.stream;

  @override
  Future<void> play(String path) async {
    final index = playAttempts++;
    if (index == throwFromPlayIndex) {
      throw AudioPlaybackUnavailableException('NO_TTS_PLAYER');
    }
    played.add(path);
    if (autoComplete) {
      scheduleMicrotask(() {
        if (!_completed.isClosed) _completed.add(null);
      });
    }
  }

  void completeCurrent() {
    if (!_completed.isClosed) _completed.add(null);
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<int> positionMs() async => 0;

  @override
  Future<int> durationMs() async => 1000;

  @override
  Future<void> dispose() async {
    await _completed.close();
    await _errors.close();
  }
}

void installVoice(
  Directory root,
  String dir, {
  String fileName = 'voice-medium.onnx',
  bool withConfig = true,
  bool withModel = true,
}) {
  final voiceDir = Directory(p.join(root.path, 'models', 'piper', dir))
    ..createSync(recursive: true);
  if (withModel) {
    File(p.join(voiceDir.path, fileName)).writeAsBytesSync(const [1, 2, 3]);
  }
  if (withConfig) {
    File(p.join(voiceDir.path, '$fileName.json')).writeAsStringSync('{}');
  }
}

void main() {
  group('piperVoiceDirFor', () {
    test('every shipped app language maps to its documented voice', () {
      const expected = <String, String?>{
        'ar': 'ar', 'bg': 'bg', 'bn': 'bn', 'cs': 'cs', 'da': 'da',
        'de': 'de', 'el': 'el', 'en': 'en', 'en-GB': 'en-GB', 'es': 'es',
        'fa': 'fa', 'fi': 'fi', 'fr': 'fr', 'he': 'he', 'hi': 'hi',
        'hr': null, 'hu': 'hu', 'id': 'id', 'it': 'it', 'ja': 'ja',
        'ko': 'ko', 'ms': null, 'nl': 'nl', 'no': 'no', 'pl': 'pl',
        'pt': 'pt', 'ro': 'ro', 'ru': 'ru', 'sk': 'sk', 'sr': 'sr',
        'sv': 'sv', 'sw': 'sw', 'ta': 'ta', 'te': 'te', 'th': 'th',
        'tr': 'tr', 'uk': 'uk', 'ur': 'ur', 'vi': 'vi', 'zh': 'zh',
      };
      expect(expected.length, 40);
      for (final entry in expected.entries) {
        expect(piperVoiceDirFor(entry.key), entry.value,
            reason: 'language ${entry.key}');
      }
    });

    test('region variants resolve to the exact or base voice', () {
      expect(piperVoiceDirFor('en-gb'), 'en-GB');
      expect(piperVoiceDirFor('en-US'), 'en');
      expect(piperVoiceDirFor('pt-BR'), 'pt');
      expect(piperVoiceDirFor('de-DE'), 'de');
      expect(piperVoiceDirFor('fr_FR'), 'fr');
      expect(piperVoiceDirFor('DE'), 'de');
      expect(piperVoiceDirFor(''), isNull);
      expect(piperVoiceDirFor('xx'), isNull);
    });
  });

  group('PiperVoiceLocator', () {
    late Directory root;

    setUp(() async {
      root = await makeTempDir('liveflow_piper_locator_');
    });

    tearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });

    test('no pack installed -> null', () {
      expect(PiperVoiceLocator(root.path).locate('de'), isNull);
    });

    test('voice with config is found with its paths', () {
      installVoice(root, 'de', fileName: 'de_DE-thorsten-medium.onnx');
      final voice = PiperVoiceLocator(root.path).locate('de');
      expect(voice, isNotNull);
      expect(voice!.dir, 'de');
      expect(voice.modelPath,
          p.join(root.path, 'models', 'piper', 'de', 'de_DE-thorsten-medium.onnx'));
      expect(voice.configPath, '${voice.modelPath}.json');
    });

    test('model without its config does not count as a voice', () {
      installVoice(root, 'de', withConfig: false);
      expect(PiperVoiceLocator(root.path).locate('de'), isNull);
    });

    test('config without a model does not count as a voice', () {
      installVoice(root, 'de', withModel: false);
      expect(PiperVoiceLocator(root.path).locate('de'), isNull);
    });

    test('the en-GB voice wins for en-GB, the en voice for en', () {
      installVoice(root, 'en', fileName: 'en_US-amy-medium.onnx');
      installVoice(root, 'en-GB', fileName: 'en_GB-alba-medium.onnx');
      final locator = PiperVoiceLocator(root.path);
      expect(locator.locate('en-GB')!.modelPath, contains('en_GB-alba'));
      expect(locator.locate('en')!.modelPath, contains('en_US-amy'));
      expect(locator.locate('en-US')!.modelPath, contains('en_US-amy'));
    });

    test('a stray hr folder is still not a pack voice (documented gap)',
        () {
      installVoice(root, 'hr', fileName: 'hr_HR-medium.onnx');
      expect(PiperVoiceLocator(root.path).locate('hr'), isNull);
    });

    test('two models in one directory resolve deterministically', () {
      installVoice(root, 'de', fileName: 'b-voice.onnx');
      installVoice(root, 'de', fileName: 'a-voice.onnx');
      final voice = PiperVoiceLocator(root.path).locate('de');
      expect(voice!.modelPath, contains('a-voice.onnx'));
    });
  });

  group('PiperTtsBackend', () {
    late Directory root;
    late FakeTtsPlayer player;
    late List<FakeTtsSynthesizer> created;
    late ResourceArbiter arbiter;
    String lang = 'de';
    FakeTtsSynthesizer Function(String path)? factoryHook;
    Future<bool> Function()? probe;

    setUp(() async {
      root = await makeTempDir('liveflow_piper_backend_');
      player = FakeTtsPlayer();
      created = [];
      arbiter = ResourceArbiter();
      lang = 'de';
      factoryHook = null;
      probe = null;
      installVoice(root, 'de', fileName: 'de_DE-thorsten-medium.onnx');
      installVoice(root, 'ar', fileName: 'ar_JO-kareem-medium.onnx');
    });

    tearDown(() async {
      await player.dispose();
      if (root.existsSync()) await root.delete(recursive: true);
    });

    PiperTtsBackend buildBackend() {
      return PiperTtsBackend(
        voiceLocator: PiperVoiceLocator(root.path),
        synthesizerFactory: (path) {
          final synth = factoryHook?.call(path) ??
              FakeTtsSynthesizer(voicePath: path);
          created.add(synth);
          return synth;
        },
        player: player,
        langProvider: () => lang,
        activate: (resource) => arbiter.activate(resource),
        synthDir: () async {
          final dir = Directory(p.join(root.path, '.staging', 'tts'));
          await dir.create(recursive: true);
          return dir;
        },
        nativeProbe: probe,
      );
    }

    test('no voice installed -> PiperUnavailable, nothing synthesized',
        () async {
      final empty = await makeTempDir('liveflow_piper_empty_');
      try {
        final backend = PiperTtsBackend(
          voiceLocator: PiperVoiceLocator(empty.path),
          synthesizerFactory: (path) => FakeTtsSynthesizer(voicePath: path),
          player: player,
          langProvider: () => lang,
          activate: (resource) => arbiter.activate(resource),
          synthDir: () async => empty,
        );
        await expectLater(
          backend.speak('Hallo Welt.'),
          throwsA(isA<PiperUnavailableException>()),
        );
        expect(created, isEmpty);
        expect(player.played, isEmpty);
      } finally {
        await empty.delete(recursive: true);
      }
    });

    test('language without a pack voice -> PiperUnavailable', () async {
      lang = 'hr';
      await expectLater(
        buildBackend().speak('Dobar dan.'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(created, isEmpty);
    });

    test('native probe veto -> PiperUnavailable despite installed pack',
        () async {
      probe = () async => false;
      await expectLater(
        buildBackend().speak('Hallo Welt.'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(created, isEmpty);
      expect(player.played, isEmpty);
    });

    test('native probe error -> PiperUnavailable', () async {
      probe = () async => throw StateError('channel gone');
      await expectLater(
        buildBackend().speak('Hallo Welt.'),
        throwsA(isA<PiperUnavailableException>()),
      );
    });

    test('happy path: sentences synthesized in order and played', () async {
      final backend = buildBackend();
      await backend.speak('Hallo Welt. Wie geht es dir?');
      expect(created, hasLength(1));
      final synth = created.single;
      expect(synth.voicePath, contains('de_DE-thorsten'));
      expect(synth.loadCount, 1);
      expect(arbiter.active, same(synth));
      expect(arbiter.activeKind, ResourceKind.tts);
      expect(
        synth.synthCalls.map((c) => c.text),
        ['Hallo Welt.', 'Wie geht es dir?'],
      );
      // Default factor 0.8 -> length_scale 1.25 on every segment.
      expect(
        synth.synthCalls.map((c) => c.lengthScale),
        everyElement(TtsSpeechRate.piperLengthScaleFor(0.8)),
      );
      expect(player.played, hasLength(2));
      expect(player.played[0], endsWith('-0.wav'));
      expect(player.played[1], endsWith('-1.wav'));
      // Segment files are cleaned up after playback.
      final staging = Directory(p.join(root.path, '.staging', 'tts'));
      expect(staging.listSync(), isEmpty);
    });

    test('segmentation protects abbreviations and decimals (Python parity)',
        () async {
      final backend = buildBackend();
      await backend.speak('Dr. Schmidt zahlt 3.5 Euro. Er kommt um 5 Uhr.');
      expect(
        created.single.synthCalls.map((c) => c.text),
        ['Dr. Schmidt zahlt 3.5 Euro.', 'Er kommt um 5 Uhr.'],
      );
    });

    test('speak lang overrides the app language; Arabic picks the ar voice',
        () async {
      final backend = buildBackend();
      await backend.speak('مرحبا بالعالم.', lang: 'ar');
      expect(created.single.voicePath, contains('ar_JO-kareem'));
    });

    test('app language Arabic is used without an explicit lang', () async {
      lang = 'ar';
      final backend = buildBackend();
      await backend.speak('مرحبا بالعالم.');
      expect(created.single.voicePath, contains('ar_JO-kareem'));
    });

    test('the rate factor reaches Piper as the inverse length scale',
        () async {
      final backend = buildBackend();
      backend.setRateFactor(0.5);
      await backend.speak('Langsamer bitte.');
      expect(created.single.synthCalls.single.lengthScale, 2.0);
      backend.setRateFactor(2.0); // clamps to 1.0
      await backend.speak('Normal.');
      expect(created.single.synthCalls.last.lengthScale, 1.0);
    });

    test('the loaded voice is reused across utterances', () async {
      final backend = buildBackend();
      await backend.speak('Erstens.');
      await backend.speak('Zweitens.');
      expect(created, hasLength(1));
      expect(created.single.loadCount, 1);
    });

    test('switching the language loads the other voice via the arbiter',
        () async {
      final backend = buildBackend();
      await backend.speak('Hallo Welt.');
      lang = 'ar';
      await backend.speak('مرحبا بالعالم.');
      expect(created, hasLength(2));
      expect(created[0].unloadCount, 1);
      expect(created[1].voicePath, contains('ar_JO-kareem'));
      expect(created[1].isLoaded, isTrue);
    });

    test('stop during playback ends the utterance and silences the player',
        () async {
      player.autoComplete = false;
      final backend = buildBackend();
      final speaking = backend.speak('Eins. Zwei. Drei.');
      // Wait until the first segment is actually playing.
      for (var i = 0; i < 100 && player.played.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(player.played, hasLength(1));
      await backend.stop();
      await speaking.timeout(const Duration(seconds: 5));
      expect(player.stopCount, 1);
      expect(created.single.synthCalls, hasLength(1));
      expect(player.played, hasLength(1));
    });

    test('first-segment synthesis failure (native) -> PiperUnavailable',
        () async {
      factoryHook = (path) => FakeTtsSynthesizer(
            voicePath: path,
            errorsByCall: {0: NativeAiUnavailable('NATIVE_UNAVAILABLE')},
          );
      await expectLater(
        buildBackend().speak('Hallo Welt. Noch eins.'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(player.played, isEmpty);
    });

    test('first-segment synthesis failure (generic) -> PiperUnavailable',
        () async {
      factoryHook = (path) => FakeTtsSynthesizer(
            voicePath: path,
            errorsByCall: {0: StateError('engine died')},
          );
      await expectLater(
        buildBackend().speak('Hallo Welt.'),
        throwsA(isA<PiperUnavailableException>()),
      );
    });

    test('later-segment failure ends the utterance without throwing',
        () async {
      factoryHook = (path) => FakeTtsSynthesizer(
            voicePath: path,
            errorsByCall: {1: NativeAiUnavailable('NATIVE_UNAVAILABLE')},
          );
      await buildBackend().speak('Eins. Zwei. Drei.');
      expect(created.single.synthCalls, hasLength(2));
      expect(player.played, hasLength(1));
    });

    test('voice load failure -> PiperUnavailable', () async {
      factoryHook = (path) => FakeTtsSynthesizer(
            voicePath: path,
            errorOnLoad: NativeAiUnavailable('NATIVE_UNAVAILABLE'),
          );
      await expectLater(
        buildBackend().speak('Hallo Welt.'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(player.played, isEmpty);
    });

    test('synthesis without an output file -> PiperUnavailable', () async {
      factoryHook = (path) =>
          FakeTtsSynthesizer(voicePath: path, writeFile: false);
      await expectLater(
        buildBackend().speak('Hallo Welt.'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(player.played, isEmpty);
    });

    test('player failure on the first segment -> PiperUnavailable', () async {
      player.throwFromPlayIndex = 0;
      await expectLater(
        buildBackend().speak('Hallo Welt. Noch eins.'),
        throwsA(isA<PiperUnavailableException>()),
      );
    });

    test('player failure on a later segment ends the utterance', () async {
      player.throwFromPlayIndex = 1;
      await buildBackend().speak('Eins. Zwei.');
      expect(player.played, hasLength(1));
    });

    test('empty text is a no-op', () async {
      await buildBackend().speak('   ');
      expect(created, isEmpty);
      expect(player.played, isEmpty);
    });
  });

  group('CompositeTtsBackend', () {
    late Directory root;
    late FakeTtsPlayer player;
    late FakeTtsBackend fallback;
    late List<FakeTtsSynthesizer> created;
    String lang = 'de';

    setUp(() async {
      root = await makeTempDir('liveflow_piper_composite_');
      player = FakeTtsPlayer();
      fallback = FakeTtsBackend();
      created = [];
      lang = 'de';
      installVoice(root, 'de', fileName: 'de_DE-thorsten-medium.onnx');
    });

    tearDown(() async {
      await player.dispose();
      if (root.existsSync()) await root.delete(recursive: true);
    });

    CompositeTtsBackend buildComposite({
      Future<bool> Function()? probe,
      FakeTtsSynthesizer Function(String path)? factoryHook,
    }) {
      final arbiter = ResourceArbiter();
      final primary = PiperTtsBackend(
        voiceLocator: PiperVoiceLocator(root.path),
        synthesizerFactory: factoryHook ??
            ((path) {
              final synth = FakeTtsSynthesizer(voicePath: path);
              created.add(synth);
              return synth;
            }),
        player: player,
        langProvider: () => lang,
        activate: (resource) => arbiter.activate(resource),
        synthDir: () async {
          final dir = Directory(p.join(root.path, '.staging', 'tts'));
          await dir.create(recursive: true);
          return dir;
        },
        nativeProbe: probe,
      );
      return CompositeTtsBackend(primary: primary, fallback: fallback);
    }

    test('Piper serves and is stamped as the spoken engine', () async {
      final composite = buildComposite();
      final engines = <TtsEngine>[];
      final sub = composite.spokenEngines.listen(engines.add);
      await composite.speak('Hallo Welt.');
      expect(player.played, hasLength(1));
      expect(fallback.spoken, isEmpty);
      expect(composite.lastSpokenEngine, TtsEngine.piper);
      await Future<void>.delayed(Duration.zero);
      expect(engines, [TtsEngine.piper]);
      await sub.cancel();
    });

    test('missing pack -> device voice serves and is stamped', () async {
      final empty = await makeTempDir('liveflow_piper_composite_empty_');
      try {
        final arbiter = ResourceArbiter();
        final composite = CompositeTtsBackend(
          primary: PiperTtsBackend(
            voiceLocator: PiperVoiceLocator(empty.path),
            synthesizerFactory: (path) =>
                FakeTtsSynthesizer(voicePath: path),
            player: player,
            langProvider: () => lang,
            activate: (resource) => arbiter.activate(resource),
            synthDir: () async => empty,
          ),
          fallback: fallback,
        );
        await composite.speak('Hallo Welt.');
        expect(fallback.spoken, ['Hallo Welt.']);
        expect(composite.lastSpokenEngine, TtsEngine.device);
      } finally {
        await empty.delete(recursive: true);
      }
    });

    test('native veto -> device voice serves (Piper is never claimed)',
        () async {
      final composite = buildComposite(probe: () async => false);
      await composite.speak('Hallo Welt.');
      expect(fallback.spoken, ['Hallo Welt.']);
      expect(player.played, isEmpty);
      expect(composite.lastSpokenEngine, TtsEngine.device);
    });

    test('language without a pack voice -> device voice serves', () async {
      lang = 'ms';
      final composite = buildComposite();
      await composite.speak('Selamat pagi.');
      expect(fallback.spoken, ['Selamat pagi.']);
      expect(composite.lastSpokenEngine, TtsEngine.device);
    });

    test('the rate factor is forwarded to both engines', () async {
      final composite = buildComposite();
      composite.setRateFactor(0.6);
      expect(fallback.rateFactors, [0.6]);
      await composite.speak('Hallo Welt.');
      // Piper saw the same factor, converted to its length scale.
      expect(created.single.synthCalls.single.lengthScale,
          TtsSpeechRate.piperLengthScaleFor(0.6));
      expect(composite.lastSpokenEngine, TtsEngine.piper);
    });

    test('stop stops both engines', () async {
      final composite = buildComposite();
      await composite.stop();
      expect(player.stopCount, 1);
      expect(fallback.stopCount, 1);
    });

    test('empty text speaks nowhere and stamps nothing', () async {
      final composite = buildComposite();
      await composite.speak('  ');
      expect(fallback.spoken, isEmpty);
      expect(player.played, isEmpty);
      expect(composite.lastSpokenEngine, isNull);
    });
  });

  group('bridge + NativeTtsResource', () {
    const channel = MethodChannel('com.fouaadai.liveflow/ai');
    late TestDefaultBinaryMessenger messenger;
    late List<MethodCall> calls;
    Object? handlerError;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      calls = [];
      handlerError = null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        final error = handlerError;
        if (error != null) throw error;
        if (call.method == 'synthesize') {
          return (call.arguments as Map)['outputPath'];
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('synthesize passes text, output path and length scale', () async {
      final bridge = NativeAiBridge(channel: channel);
      final result = await bridge.synthesize(
        text: 'Hallo.',
        outputPath: '/tmp/a.wav',
        lengthScale: 1.25,
      );
      expect(result, '/tmp/a.wav');
      final call = calls.single;
      expect(call.method, 'synthesize');
      expect(call.arguments, {
        'text': 'Hallo.',
        'outputPath': '/tmp/a.wav',
        'lengthScale': 1.25,
      });
    });

    test('synthesize omits the length scale when not given', () async {
      final bridge = NativeAiBridge(channel: channel);
      await bridge.synthesize(text: 'Hallo.', outputPath: '/tmp/a.wav');
      expect(calls.single.arguments, {
        'text': 'Hallo.',
        'outputPath': '/tmp/a.wav',
      });
    });

    test('NativeTtsResource delegates load, synthesize and unload',
        () async {
      final resource = NativeTtsResource(
        id: 'voice.piper',
        voicePath: '/data/models/piper/de/de.onnx',
        bridge: NativeAiBridge(channel: channel),
      );
      expect(resource.kind, ResourceKind.tts);
      expect(resource.isLoaded, isFalse);
      await resource.load();
      expect(resource.isLoaded, isTrue);
      expect(calls.last.method, 'loadTts');
      expect(calls.last.arguments, {
        'voicePath': '/data/models/piper/de/de.onnx',
      });
      final out = await resource.synthesize(
        text: 'Hallo.',
        outputPath: '/tmp/b.wav',
        lengthScale: 2.0,
      );
      expect(out, '/tmp/b.wav');
      await resource.unload();
      expect(resource.isLoaded, isFalse);
      expect(calls.last.method, 'unloadTts');
    });

    test('a native load refusal surfaces as NativeAiUnavailable', () async {
      handlerError =
          PlatformException(code: 'NATIVE_UNAVAILABLE', message: 'not bundled');
      final resource = NativeTtsResource(
        id: 'voice.piper',
        voicePath: '/data/models/piper/de/de.onnx',
        bridge: NativeAiBridge(channel: channel),
      );
      await expectLater(
        resource.load(),
        throwsA(isA<NativeAiUnavailable>()),
      );
      expect(resource.isLoaded, isFalse);
    });
  });

  group('services integration', () {
    test('default bootstrap wires the composite TTS service', () async {
      sqfliteFfiInit();
      final temp = await makeTempDir('liveflow_piper_services_');
      try {
        final services = await AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: databaseFactoryFfi,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(),
          stt: FakeSttBackend(),
          restoreActiveModel: false,
        );
        expect(services.tts, isA<CompositeTtsBackend>());
        // Every speaking path shares this one service instance.
        expect(identical(services.voicePipeline.tts, services.tts), isTrue);
        // The panic sweep addresses the shared TTS service through the
        // composite. In the test environment the OS backends report
        // their missing platform channels as honest per-component
        // failures (the pre-existing media_player component behaves
        // the same way); on device the plugin channels exist.
        final report = await services.panicStopAll();
        expect(
          [...report.stopped, ...report.failed],
          contains('tts'),
        );
        await services.shutdown();
      } finally {
        await temp.delete(recursive: true);
      }
    });

    test('an injected TTS backend still wins over the composite', () async {
      sqfliteFfiInit();
      final temp = await makeTempDir('liveflow_piper_services_injected_');
      try {
        final fake = FakeTtsBackend();
        final services = await AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: databaseFactoryFfi,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(),
          tts: fake,
          stt: FakeSttBackend(),
          restoreActiveModel: false,
        );
        expect(identical(services.tts, fake), isTrue);
        await services.shutdown();
      } finally {
        await temp.delete(recursive: true);
      }
    });
  });
}
