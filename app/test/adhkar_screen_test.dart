import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/adhkar/adhkar_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// TTS backend that records every call with its language (the point of
/// the speak test: the dhikr must be spoken as Arabic).
class _RecordingTtsBackend implements TtsBackend {
  final List<({String text, String? lang})> calls = [];
  Completer<void>? _pending;

  @override
  Future<void> speak(String text, {String? lang}) {
    calls.add((text: text, lang: lang));
    final completer = Completer<void>();
    _pending = completer;
    return completer.future;
  }

  @override
  Future<void> stop() async => finishSpeaking();

  @override
  void setRateFactor(double factor) {}

  void finishSpeaking() {
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }
}

const _dhikr1 = 'سُبْحَانَ اللهِ وَبِحَمْدِهِ';
const _dhikr2 = 'أَعُوذُ بِاللهِ مِنَ الشَّيْطَانِ الرَّجِيمِ';
const _dhikr3 = 'اللَّهُمَّ بِكَ أَمْسَيْنَا';
const _dhikr1De = 'Preis sei Allah und Lob Ihm';
const _dhikr3En = 'O Allah, by You we enter the evening';
const _dhikr2PackEn = 'I seek refuge in Allah (from the pack)';

/// Fixture sacred DB in the SHIPPED shape (categories with title_ar +
/// titles_json): item 1 has a German translation and a transliteration,
/// item 2 has NO translation anywhere (nulls), item 3 has English only.
/// With [withEnPack], an `adhkar.en` language pack additionally covers
/// item 2 — the stage-0 routing case.
Future<void> _createFixture(Directory dataRoot, {bool withEnPack = false}) async {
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
    CREATE TABLE adhkar_categories (
      id INTEGER PRIMARY KEY, slug TEXT UNIQUE NOT NULL, title_ar TEXT NOT NULL,
      titles_json TEXT NOT NULL, sort_order INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await db.execute('''
    CREATE TABLE adhkar_items (
      id INTEGER PRIMARY KEY, category_id INTEGER, sort_order INTEGER, text_ar TEXT,
      transliteration TEXT, translations_json TEXT, reference_source TEXT,
      repeat_count INTEGER, audio_rel_path TEXT
    )
  ''');
  await db.insert('adhkar_categories', {
    'id': 1,
    'slug': 'morning',
    'title_ar': 'أذكار الصباح',
    'titles_json': '{"ar": "أذكار الصباح", "de": "Morgens", "en": "Morning"}',
    'sort_order': 1,
  });
  await db.insert('adhkar_categories', {
    'id': 2,
    'slug': 'evening',
    'title_ar': 'أذكار المساء',
    'titles_json': '{"ar": "أذكار المساء", "de": "Abends", "en": "Evening"}',
    'sort_order': 2,
  });
  await db.insert('adhkar_items', {
    'id': 1,
    'category_id': 1,
    'sort_order': 1,
    'text_ar': _dhikr1,
    'transliteration': 'Subhanallahi wa bihamdihi',
    'translations_json': '{"de": "$_dhikr1De", "en": null}',
    'reference_source': 'Muslim',
    'repeat_count': 3,
  });
  await db.insert('adhkar_items', {
    'id': 2,
    'category_id': 1,
    'sort_order': 2,
    'text_ar': _dhikr2,
    'transliteration': null,
    'translations_json': '{"de": null, "en": null}',
    'reference_source': null,
    'repeat_count': 1,
  });
  await db.insert('adhkar_items', {
    'id': 3,
    'category_id': 2,
    'sort_order': 1,
    'text_ar': _dhikr3,
    'transliteration': null,
    'translations_json': '{"en": "$_dhikr3En"}',
    'reference_source': 'Abu Dawud',
    'repeat_count': 2,
  });
  await db.close();

  if (withEnPack) {
    final langDir = Directory(p.join(dbDir.path, 'lang'))
      ..createSync(recursive: true);
    final pack = await databaseFactoryFfi.openDatabase(
      p.join(langDir.path, 'adhkar.en.db'),
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await pack.execute(
      'CREATE TABLE adhkar_translations (item_id INTEGER PRIMARY KEY, text TEXT)',
    );
    await pack.insert('adhkar_translations', {'item_id': 2, 'text': _dhikr2PackEn});
    await pack.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;
  late AppServices services;
  late _RecordingTtsBackend tts;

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
    required String lang,
    bool withEnPack = false,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dataRoot = Directory(p.join(temp.path, 'data'));
    await tester.runAsync(
      () => _createFixture(dataRoot, withEnPack: withEnPack),
    );
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: tts,
          stt: FakeSttBackend(),
        )))!;
    await tester.runAsync(() => services.settingsController.setLanguage(lang));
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
            child: const AdhkarScreen(),
          ),
        ),
      ),
    );
    await settleUntil(tester, () => find.text(_dhikr1).evaluate().isNotEmpty);
    expect(find.text(_dhikr1), findsOneWidget);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_adhkar_');
    tts = _RecordingTtsBackend();
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets(
      'German UI: categories and translations in German, missing '
      'translations honestly noted — never silent English', (tester) async {
    await bootstrapAndPump(tester, lang: 'de');

    // Category titles from titles_json in the app language.
    expect(find.text('Morgens'), findsOneWidget);
    expect(find.text('Abends'), findsOneWidget);

    // Item 1: German translation + transliteration + reference shown.
    expect(find.text(_dhikr1De), findsOneWidget);
    expect(find.text('Subhanallahi wa bihamdihi'), findsOneWidget);
    expect(find.text('Muslim'), findsOneWidget);

    // Items 2 and 3 have no German translation: the honest note shows
    // (twice), and the English text of item 3 must NOT leak into the
    // German UI.
    final missingNote = services.i18n.resolve(
      'adhkar.translation_missing',
      'de',
    );
    expect(find.text(missingNote), findsNWidgets(2));
    expect(find.text(_dhikr3En), findsNothing);
    expect(find.text(_dhikr3), findsOneWidget);
  });

  testWidgets('repeat counter counts taps toward the data target and '
      'stops there; reset clears it', (tester) async {
    await bootstrapAndPump(tester, lang: 'de');

    expect(find.text('0 / 3'), findsOneWidget);
    await tester.tap(find.text(_dhikr1));
    await tester.pump();
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.tap(find.text(_dhikr1));
    await tester.pump();
    await tester.tap(find.text(_dhikr1));
    await tester.pump();
    expect(find.text('3 / 3'), findsOneWidget);
    // Tapping past the target does not wrap or overshoot.
    await tester.tap(find.text(_dhikr1));
    await tester.pump();
    expect(find.text('3 / 3'), findsOneWidget);

    // The AppBar reset clears all counters.
    await tester.tap(find.byIcon(Icons.restart_alt).first);
    await tester.pump();
    expect(find.text('0 / 3'), findsOneWidget);
  });

  testWidgets('speak button reads the dhikr in Arabic via the shared '
      'speech service', (tester) async {
    await bootstrapAndPump(tester, lang: 'de');

    final card = find.ancestor(
      of: find.text(_dhikr1),
      matching: find.byType(Card),
    );
    await tester.tap(
      find.descendant(of: card, matching: find.byIcon(Icons.volume_up_outlined)),
    );
    await settleUntil(tester, () => tts.calls.isNotEmpty);
    expect(tts.calls, hasLength(1));
    expect(tts.calls.single.text, _dhikr1);
    expect(tts.calls.single.lang, 'ar');
    tts.finishSpeaking();
  });

  testWidgets('English UI with the adhkar.en pack: the pack translation '
      'is routed in, base-DB English still wins where present', (
    tester,
  ) async {
    await bootstrapAndPump(tester, lang: 'en', withEnPack: true);

    expect(find.text('Morning'), findsOneWidget);
    // Item 2: only the pack has an English text -> pack text shown.
    expect(find.text(_dhikr2PackEn), findsOneWidget);
    // Item 3: base-DB English translation shown.
    expect(find.text(_dhikr3En), findsOneWidget);
    // Item 1: English is null in the base data and the pack has no row
    // -> the honest missing note, in English.
    final missingNote = services.i18n.resolve(
      'adhkar.translation_missing',
      'en',
    );
    expect(find.text(missingNote), findsOneWidget);
    expect(find.text(_dhikr1De), findsNothing);
  });
}
