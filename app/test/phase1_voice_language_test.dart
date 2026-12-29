import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:liveflow/core/i18n/language_coverage.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/piper_tts.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/settings/app_settings.dart';

import 'test_helpers.dart';

/// Test synthesizer standing in for the native Piper resource (same
/// fake pattern as piper_tts_test.dart).
class FakeTtsSynthesizer implements TtsSynthesizer {
  FakeTtsSynthesizer({required this.voicePath});

  @override
  final String voicePath;

  bool _loaded = false;
  int loadCount = 0;
  final List<String> synthTexts = [];

  @override
  String get id => 'voice.piper';

  @override
  ResourceKind get kind => ResourceKind.tts;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    loadCount++;
    _loaded = true;
  }

  @override
  Future<void> unload() async {
    _loaded = false;
  }

  @override
  Future<String> synthesize({
    required String text,
    required String outputPath,
    double? lengthScale,
  }) async {
    synthTexts.add(text);
    final file = File(outputPath);
    await file.create(recursive: true);
    await file.writeAsBytes(const [0x52, 0x49, 0x46, 0x46]);
    return outputPath;
  }
}

/// Test player for the synthesized segment files (same fake pattern
/// as piper_tts_test.dart).
class FakeTtsPlayer implements AudioPlaybackBackend {
  final StreamController<void> _completed =
      StreamController<void>.broadcast();
  final StreamController<String> _errors =
      StreamController<String>.broadcast();
  final List<String> played = [];

  @override
  Stream<void> get onCompleted => _completed.stream;

  @override
  Stream<String> get onError => _errors.stream;

  @override
  Future<void> play(String path) async {
    played.add(path);
    scheduleMicrotask(() {
      if (!_completed.isClosed) _completed.add(null);
    });
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {}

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

/// Device-voice stand-in recording every utterance with its language.
class RecordingDeviceTts implements TtsBackend {
  final List<({String text, String? lang})> spoken = [];

  @override
  Future<void> speak(String text, {String? lang}) async {
    spoken.add((text: text, lang: lang));
  }

  @override
  void setRateFactor(double factor) {}

  @override
  Future<void> stop() async {}
}

void _installVoice(Directory root, String dir, String fileName) {
  final voiceDir = Directory(p.join(root.path, 'models', 'piper', dir))
    ..createSync(recursive: true);
  File(p.join(voiceDir.path, fileName)).writeAsBytesSync(const [1, 2, 3]);
  File(p.join(voiceDir.path, '$fileName.json')).writeAsStringSync('{}');
}

void main() {
  group('piperPinnedToDevice (Phase 1)', () {
    test('ja and zh pin, including regional variants', () {
      expect(piperPinnedToDevice('ja'), isTrue);
      expect(piperPinnedToDevice('zh'), isTrue);
      expect(piperPinnedToDevice('ja-JP'), isTrue);
      expect(piperPinnedToDevice('zh_CN'), isTrue);
      expect(piperPinnedToDevice('ZH'), isTrue);
    });

    test('all other pack languages do not pin', () {
      for (final lang in ['de', 'ar', 'en', 'en-GB', 'ko', 'hr', 'ms']) {
        expect(piperPinnedToDevice(lang), isFalse, reason: lang);
      }
    });
  });

  group('Piper pinning happens before probe, load and gate', () {
    late Directory root;
    late FakeTtsPlayer player;
    late List<FakeTtsSynthesizer> created;
    late ResourceArbiter arbiter;
    var probeCalls = 0;

    setUp(() async {
      root = await makeTempDir('liveflow_phase1_pin_');
      player = FakeTtsPlayer();
      created = [];
      arbiter = ResourceArbiter();
      probeCalls = 0;
      // The ja voice IS installed — without the pin it would run into
      // the native phonemizer gate on load.
      _installVoice(root, 'ja', 'ja_JP-hi_fi_captain-medium.onnx');
      _installVoice(root, 'de', 'de_DE-thorsten-medium.onnx');
    });

    tearDown(() async {
      await player.dispose();
      if (root.existsSync()) await root.delete(recursive: true);
    });

    PiperTtsBackend buildBackend() => PiperTtsBackend(
          voiceLocator: PiperVoiceLocator(root.path),
          synthesizerFactory: (path) {
            final synth = FakeTtsSynthesizer(voicePath: path);
            created.add(synth);
            return synth;
          },
          player: player,
          langProvider: () => 'de',
          activate: (resource) => arbiter.activate(resource),
          synthDir: () async {
            final dir = Directory(p.join(root.path, '.staging', 'tts'));
            await dir.create(recursive: true);
            return dir;
          },
          nativeProbe: () async {
            probeCalls++;
            return true;
          },
        );

    test('speak(ja) is unavailable BEFORE any probe or synthesizer', () async {
      await expectLater(
        buildBackend().speak('こんにちは。', lang: 'ja'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(probeCalls, 0,
          reason: 'the pin decision precedes the native probe');
      expect(created, isEmpty,
          reason: 'no synthesizer is even created for a pinned language');
      expect(player.played, isEmpty);
    });

    test('speak(zh) pins the same way', () async {
      await expectLater(
        buildBackend().speak('你好。', lang: 'zh'),
        throwsA(isA<PiperUnavailableException>()),
      );
      expect(probeCalls, 0);
      expect(created, isEmpty);
    });

    test('an unpinned language still reaches the synthesizer', () async {
      await buildBackend().speak('Hallo Welt.', lang: 'de');
      expect(created, hasLength(1));
      expect(created.single.synthTexts, ['Hallo Welt.']);
    });
  });

  group('ttsEngineOverrideFor', () {
    test('exact tag wins over base, base covers regional variants', () {
      const overrides = {'de': 'device', 'en-GB': 'device', 'en': 'piper'};
      expect(ttsEngineOverrideFor('de', overrides), TtsEngine.device);
      expect(ttsEngineOverrideFor('de-DE', overrides), TtsEngine.device);
      expect(ttsEngineOverrideFor('en-GB', overrides), TtsEngine.device);
      expect(ttsEngineOverrideFor('en', overrides), TtsEngine.piper);
      expect(ttsEngineOverrideFor('en-US', overrides), TtsEngine.piper);
      expect(ttsEngineOverrideFor('fr', overrides), isNull);
      expect(ttsEngineOverrideFor('de', const {}), isNull);
    });

    test('unknown stored values resolve to no override', () {
      expect(ttsEngineOverrideFor('de', const {'de': 'loud'}), isNull);
      expect(ttsEngineOverrideFor('', const {'de': 'device'}), isNull);
    });
  });

  group('CompositeTtsBackend per-language preference (Phase 1)', () {
    late Directory root;
    late FakeTtsPlayer player;
    late List<FakeTtsSynthesizer> created;
    late ResourceArbiter arbiter;
    late RecordingDeviceTts device;
    String appLang = 'de';
    Map<String, String> overrides = const {};

    setUp(() async {
      root = await makeTempDir('liveflow_phase1_composite_');
      player = FakeTtsPlayer();
      created = [];
      arbiter = ResourceArbiter();
      device = RecordingDeviceTts();
      appLang = 'de';
      overrides = const {};
      _installVoice(root, 'de', 'de_DE-thorsten-medium.onnx');
      _installVoice(root, 'fr', 'fr_FR-upmc-medium.onnx');
    });

    tearDown(() async {
      await player.dispose();
      if (root.existsSync()) await root.delete(recursive: true);
    });

    CompositeTtsBackend buildComposite() => CompositeTtsBackend(
          primary: PiperTtsBackend(
            voiceLocator: PiperVoiceLocator(root.path),
            synthesizerFactory: (path) {
              final synth = FakeTtsSynthesizer(voicePath: path);
              created.add(synth);
              return synth;
            },
            player: player,
            langProvider: () => appLang,
            activate: (resource) => arbiter.activate(resource),
            synthDir: () async {
              final dir = Directory(p.join(root.path, '.staging', 'tts'));
              await dir.create(recursive: true);
              return dir;
            },
            nativeProbe: () async => true,
          ),
          fallback: device,
          langProvider: () => appLang,
          preferenceProvider: (lang) =>
              ttsEngineOverrideFor(lang, overrides),
        );

    test('device choice routes straight to the device voice', () async {
      overrides = const {'de': 'device'};
      final composite = buildComposite();
      await composite.speak('Hallo Welt.', lang: 'de');
      expect(device.spoken, [(text: 'Hallo Welt.', lang: 'de')]);
      expect(created, isEmpty,
          reason: 'the offline voice is not even attempted');
      expect(composite.lastSpokenEngine, TtsEngine.device);
    });

    test('piper choice (and no choice) keep the offline voice first',
        () async {
      overrides = const {'de': 'piper'};
      final composite = buildComposite();
      await composite.speak('Hallo Welt.', lang: 'de');
      expect(device.spoken, isEmpty);
      expect(created.single.synthTexts, ['Hallo Welt.']);
      expect(composite.lastSpokenEngine, TtsEngine.piper);
    });

    test('the choice of ANOTHER language does not leak', () async {
      overrides = const {'fr': 'device'};
      final composite = buildComposite();
      await composite.speak('Hallo Welt.', lang: 'de');
      expect(device.spoken, isEmpty);
      expect(composite.lastSpokenEngine, TtsEngine.piper);
    });

    test('without an utterance language the app language decides',
        () async {
      overrides = const {'de': 'device'};
      final composite = buildComposite();
      await composite.speak('Hallo Welt.');
      expect(device.spoken, [(text: 'Hallo Welt.', lang: null)]);
      expect(composite.lastSpokenEngine, TtsEngine.device);
    });

    test('a piper choice cannot conjure a pinned language (ja)', () async {
      overrides = const {'ja': 'piper'};
      final composite = buildComposite();
      await composite.speak('こんにちは。', lang: 'ja');
      expect(device.spoken, [(text: 'こんにちは。', lang: 'ja')]);
      expect(composite.lastSpokenEngine, TtsEngine.device);
    });
  });

  group('AppSettings ttsEngineOverrides persistence', () {
    test('round-trips through toMap/fromMap', () {
      const settings = AppSettings(
        ttsEngineOverrides: {'de': 'device', 'fr': 'piper'},
      );
      final restored = AppSettings.fromMap(settings.toMap());
      expect(restored.ttsEngineOverrides,
          {'de': 'device', 'fr': 'piper'});
    });

    test('a missing or corrupt stored value yields no overrides', () {
      expect(AppSettings.fromMap(const {}).ttsEngineOverrides, isEmpty);
      expect(
        AppSettings.fromMap(const {'tts_engine_overrides': 'not json'})
            .ttsEngineOverrides,
        isEmpty,
      );
      expect(
        AppSettings.fromMap(const {
          'tts_engine_overrides': '{"de":"loud","fr":"device"}',
        }).ttsEngineOverrides,
        {'fr': 'device'},
        reason: 'unknown engine values are dropped, known ones survive',
      );
    });

    test('the controller sets, persists and clears overrides', () async {
      final store = MemorySettingsStore();
      final controller = SettingsController(store);
      await controller.setTtsEngineOverride('de', 'device');
      expect(controller.value.ttsEngineOverrides, {'de': 'device'});

      final reloaded = SettingsController(store);
      await reloaded.load();
      expect(reloaded.value.ttsEngineOverrides, {'de': 'device'},
          reason: 'the choice survives a reload from the store');

      await reloaded.setTtsEngineOverride('de', null);
      expect(reloaded.value.ttsEngineOverrides, isEmpty);

      await reloaded.setTtsEngineOverride('de', 'loud');
      expect(reloaded.value.ttsEngineOverrides, isEmpty,
          reason: 'invalid engine values are never stored');
    });
  });

  group('language coverage derivation (Phase 1)', () {
    late Directory temp;
    late ContentRepository repo;

    setUp(() async {
      sqfliteFfiInit();
      temp = await makeTempDir('liveflow_phase1_coverage_');
      final contentDir = p.join(temp.path, 'databases');
      await _buildCoverageFixtures(contentDir, databaseFactoryFfi);
      repo = await ContentRepository.open(
        contentDir: contentDir,
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await repo.close();
      if (temp.existsSync()) await temp.delete(recursive: true);
    });

    test('probes report exactly what the data contains', () async {
      expect(await repo.quranTranslationLanguages(), {'de', 'en', 'fa'},
          reason: 'base de/en translations + fa pack; the ru '
              'transliteration and the empty fr row never count');
      expect(await repo.adhkarTranslationLanguages(), {'de', 'en'},
          reason: 'base de value + en pack; null JSON values never count');
      expect(await repo.recipeLanguages(), {'de', 'en', 'tr'});
    });

    test('coverage map: badges follow the data, incl. base chains',
        () async {
      final coverage = await computeLanguageCoverage(
        languages: const ['de', 'en', 'en-GB', 'fa', 'tr', 'fr', 'ru'],
        uiLanguages: const {'de', 'en', 'en-GB', 'fa', 'tr', 'fr', 'ru'},
        content: repo,
      );
      final de = coverage['de']!;
      expect(
        [de.ui, de.quran, de.adhkar, de.kids, de.recipes],
        [true, true, true, true, true],
      );
      final en = coverage['en']!;
      expect(
        [en.quran, en.adhkar, en.kids, en.recipes],
        [true, true, true, true],
      );
      final enGb = coverage['en-GB']!;
      expect(
        [enGb.quran, enGb.kids, enGb.recipes],
        [true, true, true],
        reason: 'en-GB is covered by the en data (base chain)',
      );
      final fa = coverage['fa']!;
      expect(
        [fa.quran, fa.adhkar, fa.kids, fa.recipes],
        [true, false, false, false],
        reason: 'fa has only the Quran pack in the fixture',
      );
      final tr = coverage['tr']!;
      expect(
        [tr.quran, tr.recipes],
        [false, true],
        reason: 'tr has only the recipes pack in the fixture',
      );
      final fr = coverage['fr']!;
      expect(
        [fr.ui, fr.quran, fr.adhkar, fr.kids, fr.recipes],
        [true, false, false, false, false],
        reason: 'the empty fr translation row must not light the badge',
      );
      final ru = coverage['ru']!;
      expect(ru.quran, isFalse,
          reason: 'a transliteration is not a translation');
    });
  });
}

/// Fixture stock for the coverage probes: base DBs + three language
/// packs, with deliberate traps (a transliteration-only language, an
/// empty translation text, null JSON translation values).
Future<void> _buildCoverageFixtures(
  String dir,
  DatabaseFactory factory,
) async {
  Directory(dir).createSync(recursive: true);

  final recipes = await factory.openDatabase(
    p.join(dir, 'recipes.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await recipes.execute('''
    CREATE TABLE recipes (
      id INTEGER PRIMARY KEY, title TEXT, summary TEXT, cuisine TEXT,
      category TEXT, prep_minutes INTEGER, cook_minutes INTEGER,
      servings INTEGER, difficulty TEXT, lang_code TEXT,
      ingredients_json TEXT, steps_json TEXT, nutrition_json TEXT,
      source_name TEXT
    )
  ''');
  await recipes.insert('recipes', {'id': 1, 'title': 'Suppe', 'lang_code': 'de'});
  await recipes.insert('recipes', {'id': 2, 'title': 'Soup', 'lang_code': 'en'});
  await recipes.close();

  final sacred = await factory.openDatabase(
    p.join(dir, 'sacred_islam.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await sacred.execute('''
    CREATE TABLE quran_translations (
      id INTEGER PRIMARY KEY AUTOINCREMENT, ayah_key TEXT NOT NULL,
      lang_code TEXT NOT NULL, translator_name TEXT NOT NULL,
      text_translated TEXT NOT NULL,
      kind TEXT NOT NULL DEFAULT 'translation'
    )
  ''');
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'de', 'translator_name': 'T',
    'text_translated': 'Allah – kein Gott außer Ihm', 'kind': 'translation',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'en', 'translator_name': 'T',
    'text_translated': 'Allah - there is no deity except Him',
    'kind': 'translation',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'ru', 'translator_name': 'T',
    'text_translated': 'Allahu la ilyaha illa huwa',
    'kind': 'transliteration',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'fr', 'translator_name': 'T',
    'text_translated': '', 'kind': 'translation',
  });
  await sacred.execute(
    'CREATE TABLE adhkar_categories (id INTEGER PRIMARY KEY, slug TEXT)',
  );
  await sacred.execute('''
    CREATE TABLE adhkar_items (
      id INTEGER PRIMARY KEY, category_id INTEGER, sort_order INTEGER,
      text_ar TEXT, transliteration TEXT, translations_json TEXT,
      reference_source TEXT, repeat_count INTEGER
    )
  ''');
  await sacred.insert('adhkar_items', {
    'id': 1, 'category_id': 1, 'sort_order': 1, 'text_ar': 'سبحان الله',
    'translations_json': jsonEncode({'de': 'Gepriesen sei Allah'}),
    'repeat_count': 33,
  });
  await sacred.insert('adhkar_items', {
    'id': 2, 'category_id': 1, 'sort_order': 2, 'text_ar': 'الحمد لله',
    'translations_json': jsonEncode({'de': null, 'en': null}),
    'repeat_count': 33,
  });
  await sacred.close();

  final kids = await factory.openDatabase(
    p.join(dir, 'kids_learn.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await kids.execute('''
    CREATE TABLE kids_vocabulary (
      id INTEGER PRIMARY KEY, concept_key TEXT, category TEXT,
      lang_code TEXT, word TEXT, article TEXT, syllabified TEXT,
      tts_text TEXT, emoji_char TEXT
    )
  ''');
  await kids.execute('''
    CREATE TABLE kids_alphabet (
      id INTEGER PRIMARY KEY, lang_code TEXT, letter TEXT,
      letter_order INTEGER, example_word TEXT, sound_value TEXT
    )
  ''');
  await kids.insert('kids_vocabulary', {
    'id': 1, 'concept_key': 'apple', 'category': 'fruit',
    'lang_code': 'en', 'word': 'apple',
  });
  await kids.insert('kids_vocabulary', {
    'id': 2, 'concept_key': 'apple', 'category': 'fruit',
    'lang_code': 'de', 'word': 'Apfel',
  });
  await kids.close();

  final langDir = p.join(dir, 'lang');
  Directory(langDir).createSync(recursive: true);

  final quranFa = await factory.openDatabase(
    p.join(langDir, 'quran.fa.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await quranFa.execute('''
    CREATE TABLE quran_translations (
      id INTEGER PRIMARY KEY AUTOINCREMENT, ayah_key TEXT NOT NULL,
      lang_code TEXT NOT NULL, translator_name TEXT NOT NULL,
      text_translated TEXT NOT NULL,
      kind TEXT NOT NULL DEFAULT 'translation'
    )
  ''');
  await quranFa.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'fa', 'translator_name': 'Ansarian',
    'text_translated': 'Pack Persian text', 'kind': 'translation',
  });
  await quranFa.close();

  final adhkarEn = await factory.openDatabase(
    p.join(langDir, 'adhkar.en.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await adhkarEn.execute('''
    CREATE TABLE adhkar_translations (
      item_id INTEGER PRIMARY KEY, lang_code TEXT NOT NULL,
      text TEXT, transliteration TEXT
    )
  ''');
  await adhkarEn.insert('adhkar_translations', {
    'item_id': 1, 'lang_code': 'en', 'text': 'Glory be to Allah',
  });
  await adhkarEn.close();

  final recipesTr = await factory.openDatabase(
    p.join(langDir, 'recipes.tr.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await recipesTr.execute('''
    CREATE TABLE recipes (
      id INTEGER PRIMARY KEY, title TEXT, summary TEXT, cuisine TEXT,
      category TEXT, prep_minutes INTEGER, cook_minutes INTEGER,
      servings INTEGER, difficulty TEXT, lang_code TEXT,
      ingredients_json TEXT, steps_json TEXT, nutrition_json TEXT,
      source_name TEXT
    )
  ''');
  await recipesTr.insert('recipes', {
    'id': 101, 'title': 'Paket Çorbası', 'lang_code': 'tr',
  });
  await recipesTr.close();
}
