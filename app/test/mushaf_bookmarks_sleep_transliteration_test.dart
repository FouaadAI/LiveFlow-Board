import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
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

class _FakeTtsBackend implements TtsBackend {
  @override
  Future<void> speak(String text, {String? lang}) async {}

  @override
  Future<void> stop() async {}

  @override
  void setRateFactor(double factor) {}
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

/// Fixture: surah 2 with 25 ayahs (two list pages of 20 + 5, so the
/// bookmark jump must load more), a translations table WITH the kind
/// column — English translation for ayah 1, English transliteration
/// for ayahs 1-2, nothing for German — and playable audio segments.
Future<void> _createFixture(Directory dataRoot) async {
  final dbDir = Directory(p.join(dataRoot.path, 'databases'))
    ..createSync(recursive: true);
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
    CREATE TABLE quran_translations (
      ayah_key TEXT, lang_code TEXT, text_translated TEXT, kind TEXT
    )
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
    'ayah_count': 25,
    'start_page': 2,
  });
  for (var i = 1; i <= 25; i++) {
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
    await db.insert('quran_audio_segments', {
      'reciter_id': 'ar.alafasy',
      'ayah_key': '2:$i',
      'file_rel_path': 'quran/audio/ar.alafasy/2/ayat$i.mp3',
      'start_ms': 0,
      'end_ms': 0,
    });
    final file = File(
      p.join(dataRoot.path, 'quran', 'audio', 'ar.alafasy', '2', 'ayat$i.mp3'),
    );
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(List<int>.filled(64, i));
  }
  await db.insert('quran_translations', {
    'ayah_key': '2:1',
    'lang_code': 'en',
    'text_translated': 'Translation of ayah 1',
    'kind': 'translation',
  });
  await db.insert('quran_translations', {
    'ayah_key': '2:1',
    'lang_code': 'en',
    'text_translated': 'Transliteration of ayah 1',
    'kind': 'transliteration',
  });
  await db.insert('quran_translations', {
    'ayah_key': '2:2',
    'lang_code': 'en',
    'text_translated': 'Transliteration of ayah 2',
    'kind': 'transliteration',
  });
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
  late _FakeAudioBackend backend;

  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 100,
  }) async {
    for (var i = 0; i < maxRounds; i++) {
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> bootstrapAndPump(
    WidgetTester tester, {
    String lang = 'en',
    Future<void> Function(AppServices services)? beforePump,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dataRoot = Directory(p.join(temp.path, 'data'));
    await tester.runAsync(() => _createFixture(dataRoot));
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: _FakeTtsBackend(),
          stt: FakeSttBackend(),
          audioBackend: backend,
          positionPolling: false,
        )))!;
    if (lang != 'en') {
      await tester.runAsync(() => services.settingsController.setLanguage(lang));
    }
    if (beforePump != null) {
      await tester.runAsync(() => beforePump(services));
    }
    addTearDown(() async {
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
    temp = await Directory.systemTemp.createTemp('liveflow_mushaf_cs6_');
    backend = _FakeAudioBackend();
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('bookmark toggle on the ayah card persists to the user DB '
      'and toggles back off', (tester) async {
    await bootstrapAndPump(tester);

    final card1 = cardOf(find.text('Translation of ayah 1'));
    final addButton = find.descendant(
      of: card1,
      matching: find.byIcon(Icons.bookmark_border),
    );
    expect(addButton, findsOneWidget);

    await tester.tap(addButton);
    await settleUntil(
      tester,
      () => find
          .descendant(of: card1, matching: find.byIcon(Icons.bookmark))
          .evaluate()
          .isNotEmpty,
    );
    final rows = await tester.runAsync(() => services.db.listQuranBookmarks());
    expect(rows, hasLength(1));
    expect(rows!.single['surah_number'], 2);
    expect(rows.single['ayah_number'], 1);
    expect(rows.single['page_number'], 2);

    await tester.tap(
      find.descendant(of: card1, matching: find.byIcon(Icons.bookmark)),
    );
    await settleUntil(
      tester,
      () => find
          .descendant(of: card1, matching: find.byIcon(Icons.bookmark_border))
          .evaluate()
          .isNotEmpty,
    );
    expect(await tester.runAsync(() => services.db.listQuranBookmarks()),
        isEmpty);
  });

  testWidgets('bookmark list shows the bookmark and tapping it jumps '
      'across pages to the ayah', (tester) async {
    await bootstrapAndPump(
      tester,
      beforePump: (services) =>
          services.db.addQuranBookmark(surahNumber: 2, ayahNumber: 25),
    );

    // Ayah 25 is on the second page: not loaded yet.
    expect(find.text('آية 25'), findsNothing);

    await tester.tap(find.byIcon(Icons.bookmarks_outlined));
    // Wait until the sheet has animated in and the entry is actually
    // on screen — the entry exists in the tree from the first sheet
    // frame, still translated below the viewport.
    await settleUntil(tester, () {
      final entry = find.textContaining('2:25');
      if (entry.evaluate().isEmpty) return false;
      final center = tester.getCenter(entry);
      return center.dy >= 0 && center.dy < 2400;
    });
    // The entry names its surah (scoped to the sheet — the surah
    // dropdown behind it shows the same name).
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.textContaining('Al-Baqara'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.textContaining('2:25'));
    await settleUntil(
      tester,
      () => find.text('آية 25').evaluate().isNotEmpty,
    );
    expect(find.text('آية 25'), findsOneWidget);
  });

  testWidgets('sleep timer control: chips start the shared sleep timer, '
      'Off cancels it', (tester) async {
    await bootstrapAndPump(tester);

    final playerCard = cardOf(find.text('Sleep timer'));
    expect(
      find.descendant(of: playerCard, matching: find.text('10 min')),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(of: playerCard, matching: find.text('10 min')),
    );
    await settleUntil(tester, () => services.timers.sleepActive);
    expect(services.timers.sleepActive, isTrue);
    expect(services.timers.sleepRemaining, isNotNull);
    expect(
      services.timers.sleepRemaining!,
      greaterThan(const Duration(minutes: 9)),
    );

    // startSleepTimer persists its end time before notifying; in the
    // fake-async test zone that real DB write only completes during
    // runAsync, so flush once or the row never rebuilds into its
    // active state (production code runs in the real zone throughout).
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();

    // Two "Off" texts live in the player card (repeat mode + sleep
    // row); the sleep row's is the later one in tree order.
    final offButtons = find.descendant(
      of: playerCard,
      matching: find.widgetWithText(TextButton, 'Off'),
    );
    await tester.tap(offButtons.last);
    await settleUntil(tester, () => !services.timers.sleepActive);
    expect(services.timers.sleepActive, isFalse);
  });

  testWidgets('sleep timer expiry stops the playing recitation through '
      'the shared TimerService mechanism', (tester) async {
    await bootstrapAndPump(tester);
    final player = services.mushafPlayer;
    await settleUntil(tester, () => player.hasSegments);

    await tester.runAsync(() async {
      await player.selectAyah(1);
      await player.play();
    });
    await settleUntil(tester, () => player.isPlaying);
    expect(player.isPlaying, isTrue);

    await tester.runAsync(
      () => services.timers.startSleepTimer(
        const Duration(milliseconds: 50),
      ),
    );
    await settleUntil(tester, () => !player.isPlaying);
    expect(player.isPlaying, isFalse);
    expect(services.timers.sleepActive, isFalse);
  });

  testWidgets('transliteration toggle appears for English (data exists), '
      'shows the transliteration when enabled and persists the choice',
      (tester) async {
    await bootstrapAndPump(tester);

    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(find.text('Transliteration of ayah 1'), findsNothing);

    await tester.tap(find.byType(SwitchListTile));
    await settleUntil(
      tester,
      () => find.text('Transliteration of ayah 1').evaluate().isNotEmpty,
    );
    expect(find.text('Transliteration of ayah 1'), findsOneWidget);
    expect(find.text('Transliteration of ayah 2'), findsOneWidget);
    expect(services.settings.showTransliteration, isTrue);
  });

  testWidgets('no transliteration toggle for German — no data, no dead '
      'switch', (tester) async {
    await bootstrapAndPump(tester, lang: 'de');
    expect(find.byType(SwitchListTile), findsNothing);
  });
}
