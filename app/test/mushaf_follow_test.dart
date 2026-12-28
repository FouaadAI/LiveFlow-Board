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

/// Fixture: surah 2 with 25 ayahs (one more page than the screen's page
/// size of 20), an English translation per ayah, audio segments for all
/// ayahs, and every audio file present on disk — the state after the
/// archive pack was installed.
Future<void> _createFixture(Directory dataRoot) async {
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
    await db.insert('quran_translations', {
      'ayah_key': '2:$i',
      'lang_code': 'en',
      'text_translated': 'Translation of ayah $i',
    });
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

  Future<void> settleReal(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await pumpFrames(tester, frames: 4);
    }
  }

  /// Condition-based wait (same pattern as the CS1 onboarding fix in
  /// widget_test.dart): the first page load chains several real async
  /// steps (content DB, translations, audio status), whose combined
  /// latency exceeds settleReal's fixed budget on slow runners. No
  /// assertion is weakened — this only waits until the state the
  /// assertions describe has actually been reached.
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

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_mushaf_');
    backend = _FakeAudioBackend();
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('fully local surah: no mirror warning, no download offers, playback follows the ayah', (tester) async {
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
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
          audioBackend: backend,
          positionPolling: false,
        )))!;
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
      () =>
          find.text('Translation of ayah 1').evaluate().isNotEmpty &&
          find.textContaining('are stored on this device').evaluate().isNotEmpty,
    );

    // First page is loaded (20 of 25 ayahs), the last ayah is not yet.
    expect(find.text('Translation of ayah 1'), findsOneWidget);
    expect(find.text('Translation of ayah 25'), findsNothing);

    // Point 3: everything is local — no download buttons, no red mirror
    // warning, but the "all local" note instead.
    expect(find.text('Download audio'), findsNothing);
    expect(find.text('Download surah audio'), findsNothing);
    expect(
      find.textContaining('No audio mirror configured'),
      findsNothing,
    );
    expect(
      find.textContaining('are stored on this device'),
      findsOneWidget,
    );
    expect(find.textContaining('25 of 25 ayahs downloaded'), findsOneWidget);

    // Point 2: start recitation at the last ayah — beyond the loaded page.
    await tester.runAsync(() async {
      await services.mushafPlayer.selectAyah(25);
      await services.mushafPlayer.play();
    });
    await settleReal(tester);
    await pumpFrames(tester, frames: 10);

    expect(services.mushafPlayer.currentAyahKey, '2:25');
    expect(backend.played, isNotEmpty);

    // The follow logic loaded the next page and scrolled the card in.
    final translation = find.text('Translation of ayah 25');
    expect(translation, findsOneWidget);
    final rect = tester.getRect(translation);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(2400));

    // The whole card of the current ayah is highlighted as one block.
    final card = tester.widget<SectionCard>(
      find.ancestor(of: translation, matching: find.byType(SectionCard)),
    );
    expect(card.highlighted, isTrue);
  });
}
