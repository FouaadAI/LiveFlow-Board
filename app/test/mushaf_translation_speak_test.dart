import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
import 'package:liveflow/core/audio/mushaf_audio_controller.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/common/widgets.dart';
import 'package:liveflow/features/mushaf/mushaf_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// TTS backend that records every call with its language and keeps the
/// utterance "running" until [stop] (or [finishSpeaking]) — mirroring
/// the real backends, where stop() ends the utterance and lets the
/// speak() future return. [FakeTtsBackend] cannot be used here: it does
/// not record the language, which is the point of this feature.
class _RecordingTtsBackend implements TtsBackend {
  final List<({String text, String? lang})> calls = [];
  int stopCount = 0;
  Completer<void>? _pending;

  @override
  Future<void> speak(String text, {String? lang}) {
    calls.add((text: text, lang: lang));
    final completer = Completer<void>();
    _pending = completer;
    return completer.future;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    finishSpeaking();
  }

  @override
  void setRateFactor(double factor) {}

  void finishSpeaking() {
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }
}

class _FakeAudioBackend implements AudioPlaybackBackend {
  final StreamController<void> _completed = StreamController<void>.broadcast();
  final StreamController<String> _errors = StreamController<String>.broadcast();
  final List<String> played = [];

  @override
  Stream<void> get onCompleted => _completed.stream;

  @override
  Stream<String> get onError => _errors.stream;

  @override
  Future<void> play(String path) async => played.add(path);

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
  Future<int> durationMs() async => 2000;

  @override
  Future<void> dispose() async {
    await _completed.close();
    await _errors.close();
  }
}

/// Fixture: surah 2 with three ayahs and audio segments + files for all
/// of them (recitation can play). [translations] maps ayah numbers to
/// their English translation text; ayahs missing from the map have no
/// translation row at all.
Future<void> _createFixture(
  Directory dataRoot, {
  required Map<int, String> translations,
}) async {
  final dbDir = Directory(p.join(dataRoot.path, 'databases'))..createSync(recursive: true);
  final db = await databaseFactoryFfi.openDatabase(
    p.join(dbDir.path, 'sacred_islam.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await db.execute('''
    CREATE TABLE surahs (
      surah_number INTEGER PRIMARY KEY, name_ar TEXT, name_simple TEXT,
      revelation_place TEXT, ayah_count INTEGER, start_page INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE quran_ayahs (
      id INTEGER PRIMARY KEY, surah_number INTEGER, ayah_number INTEGER, ayah_key TEXT,
      text_uthmani TEXT, text_simple TEXT, page_number INTEGER, juz_number INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE quran_translations (ayah_key TEXT, lang_code TEXT, text_translated TEXT)
  ''');
  await db.execute('''
    CREATE TABLE quran_audio_segments (
      reciter_id TEXT, ayah_key TEXT, file_rel_path TEXT, start_ms INTEGER, end_ms INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE reciters (
      reciter_id TEXT PRIMARY KEY, name_ar TEXT, name_en TEXT, style TEXT,
      bitrate_kbps INTEGER, is_downloaded INTEGER
    )
  ''');
  await db.insert('surahs', {
    'surah_number': 2,
    'name_ar': 'البقرة',
    'name_simple': 'Al-Baqara',
    'revelation_place': 'madinah',
    'ayah_count': 3,
    'start_page': 2,
  });
  for (var i = 1; i <= 3; i++) {
    await db.insert('quran_ayahs', {
      'id': i,
      'surah_number': 2,
      'ayah_number': i,
      'ayah_key': '2:$i',
      'text_uthmani': 'آية $i',
      'text_simple': 'ayah $i',
      'page_number': 2,
      'juz_number': 1,
    });
    final translation = translations[i];
    if (translation != null) {
      await db.insert('quran_translations', {
        'ayah_key': '2:$i',
        'lang_code': 'en',
        'text_translated': translation,
      });
    }
    await db.insert('quran_audio_segments', {
      'reciter_id': 'ar.alafasy',
      'ayah_key': '2:$i',
      'file_rel_path': 'quran/audio/ar.alafasy/2/ayat$i.mp3',
      'start_ms': 0,
      'end_ms': 0,
    });
    final file = File(p.join(dataRoot.path, 'quran', 'audio', 'ar.alafasy', '2', 'ayat$i.mp3'));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(List<int>.filled(64, i));
  }
  await db.insert('reciters', {
    'reciter_id': 'ar.alafasy',
    'name_ar': 'مشاري العفاسي',
    'name_en': 'Alafasy',
    'style': 'audio',
    'bitrate_kbps': 64,
    'is_downloaded': 1,
  });
  await db.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;
  late AppServices services;
  late _RecordingTtsBackend tts;
  late _FakeAudioBackend backend;

  Future<void> pumpFrames(
    WidgetTester tester, {
    int frames = 8,
    Duration step = const Duration(milliseconds: 120),
  }) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(step);
    }
  }

  /// Condition-based wait (CS1 pattern, as in mushaf_follow_test.dart):
  /// the screen's load chain runs over real async steps whose latency
  /// exceeds any fixed budget on slow runners. No assertion is weakened —
  /// this only waits until the described state has actually been reached.
  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 100,
  }) async {
    for (var i = 0; i < maxRounds; i++) {
      if (condition()) return;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await pumpFrames(tester, frames: 2);
    }
  }

  Future<void> bootstrapAndPump(
    WidgetTester tester, {
    required Map<int, String> translations,
    String? lang,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dataRoot = Directory(p.join(temp.path, 'data'));
    await tester.runAsync(() => _createFixture(dataRoot, translations: translations));
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: tts,
          stt: FakeSttBackend(),
          audioBackend: backend,
          positionPolling: false,
        )))!;
    if (lang != null) {
      await tester.runAsync(() => services.settingsController.setLanguage(lang));
    }
    addTearDown(() async {
      tts.finishSpeaking();
      await tester.runAsync(() => services.shutdown());
    });

    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          services: services,
          settings: services.settings,
          child: I18nScope(
            i18n: services.i18n,
            lang: services.settings.lang,
            child: const MushafScreen(),
          ),
        ),
      ),
    );
    await settleUntil(
      tester,
      () => find.text('Translation of ayah 1').evaluate().isNotEmpty,
    );
    expect(find.text('Translation of ayah 1'), findsOneWidget);
  }

  Finder cardOf(Finder text) =>
      find.ancestor(of: text, matching: find.byType(SectionCard));

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_mushaf_speak_');
    tts = _RecordingTtsBackend();
    backend = _FakeAudioBackend();
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('listen button: only on cards with a translation; speaks the '
      'shown text in its actual language; second tap stops', (tester) async {
    await bootstrapAndPump(
      tester,
      translations: const {1: 'Translation of ayah 1', 3: 'Translation of ayah 3'},
    );

    final card1 = cardOf(find.text('Translation of ayah 1'));
    final listenButton = find.descendant(of: card1, matching: find.byIcon(Icons.translate));
    expect(listenButton, findsOneWidget);

    // Ayah 2 has no translation: no listen button on its card.
    final card2 = cardOf(find.text('آية 2'));
    expect(
      find.descendant(of: card2, matching: find.byIcon(Icons.translate)),
      findsNothing,
    );

    await tester.tap(listenButton);
    await settleUntil(
      tester,
      () =>
          tts.calls.isNotEmpty &&
          find
              .descendant(of: card1, matching: find.byIcon(Icons.stop_circle_outlined))
              .evaluate()
              .isNotEmpty,
    );
    expect(tts.calls, hasLength(1));
    expect(tts.calls.single.text, 'Translation of ayah 1');
    expect(tts.calls.single.lang, 'en');

    // While speaking, the button on that card is a stop button.
    final stopButton =
        find.descendant(of: card1, matching: find.byIcon(Icons.stop_circle_outlined));
    expect(stopButton, findsOneWidget);
    expect(
      find.descendant(of: card1, matching: find.byIcon(Icons.translate)),
      findsNothing,
    );

    final stopsBefore = tts.stopCount;
    await tester.tap(stopButton);
    await settleUntil(
      tester,
      () => find
          .descendant(of: card1, matching: find.byIcon(Icons.translate))
          .evaluate()
          .isNotEmpty,
    );
    expect(tts.stopCount, stopsBefore + 1);
    expect(
      find.descendant(of: card1, matching: find.byIcon(Icons.translate)),
      findsOneWidget,
    );
  });

  testWidgets('fallback: Persian app language, English-only translation — '
      'note names English and the utterance is spoken in English', (tester) async {
    await bootstrapAndPump(
      tester,
      translations: const {1: 'Translation of ayah 1'},
      lang: 'fa',
    );

    // The card honestly names the language the translation is in.
    final expectedNote = services.i18n.resolve(
      'mushaf.translation_language_note',
      'fa',
      args: {'lang': services.i18n.languageName('en')},
    );
    expect(find.text(expectedNote), findsOneWidget);

    final card1 = cardOf(find.text('Translation of ayah 1'));
    await tester.tap(find.descendant(of: card1, matching: find.byIcon(Icons.translate)));
    await settleUntil(tester, () => tts.calls.isNotEmpty);
    expect(tts.calls.single.text, 'Translation of ayah 1');
    // Never the app language over a foreign text: spoken as English.
    expect(tts.calls.single.lang, 'en');
    tts.finishSpeaking();
  });

  testWidgets('audio focus: translation speech pauses the recitation, and '
      'starting the recitation stops the speech', (tester) async {
    await bootstrapAndPump(
      tester,
      translations: const {1: 'Translation of ayah 1'},
    );
    final player = services.mushafPlayer;
    await settleUntil(tester, () => player.hasSegments);

    await tester.runAsync(() async {
      await player.selectAyah(1);
      await player.play();
    });
    await settleUntil(tester, () => player.isPlaying);
    expect(player.isPlaying, isTrue);

    // Speak the translation: the recitation pauses (position kept), it
    // is not stopped.
    final card1 = cardOf(find.text('Translation of ayah 1'));
    await tester.tap(find.descendant(of: card1, matching: find.byIcon(Icons.translate)));
    await settleUntil(
      tester,
      () => tts.calls.isNotEmpty && player.state == MushafAudioState.paused,
    );
    expect(tts.calls.single.text, 'Translation of ayah 1');
    expect(player.isPlaying, isFalse);
    expect(player.state, MushafAudioState.paused);
    expect(player.currentAyahKey, '2:1');

    // Start the recitation again from the card: the running utterance is
    // stopped and the speaking state clears (button back to "listen").
    final stopsBefore = tts.stopCount;
    await tester.tap(
      find.descendant(of: card1, matching: find.byIcon(Icons.headphones_outlined)),
    );
    await settleUntil(
      tester,
      () =>
          tts.stopCount > stopsBefore &&
          find
              .descendant(of: card1, matching: find.byIcon(Icons.translate))
              .evaluate()
              .isNotEmpty,
    );
    expect(player.isPlaying, isTrue);
    expect(
      find.descendant(of: card1, matching: find.byIcon(Icons.translate)),
      findsOneWidget,
    );

    await tester.runAsync(() => player.stop());
  });
}
