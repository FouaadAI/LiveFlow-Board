// Change-set 8 unit tests: the revived accessibility switches'
// plumbing (caption controller + utterance reporting + blind
// announcer), the user-data backup (roundtrip, merge, validation,
// exclusion guard) and the briefing composer against the REAL i18n
// table in three languages.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/accessibility.dart';
import 'package:liveflow/core/services/briefing_composer.dart';
import 'package:liveflow/core/services/prayer_service.dart';
import 'package:liveflow/core/services/user_backup.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('CaptionController', () {
    test('show replaces, clearSpeech only clears its own text', () {
      final captions = CaptionController();
      expect(captions.hasCaption, isFalse);
      captions.show('  Hello world  ', source: CaptionSource.speech);
      expect(captions.text, 'Hello world');
      expect(captions.source, CaptionSource.speech);

      // A different utterance ending must not clear this caption.
      captions.clearSpeech('Something else');
      expect(captions.hasCaption, isTrue);
      captions.clearSpeech('Hello world');
      expect(captions.hasCaption, isFalse);
    });

    test('sources are independent: recitation survives speech clears',
        () {
      final captions = CaptionController();
      captions.show('Ayah text', source: CaptionSource.recitation);
      captions.clearSource(CaptionSource.speech);
      expect(captions.hasCaption, isTrue);
      captions.clearSource(CaptionSource.recitation);
      expect(captions.hasCaption, isFalse);
    });

    test('empty text shows nothing', () {
      final captions = CaptionController();
      captions.show('   ', source: CaptionSource.speech);
      expect(captions.hasCaption, isFalse);
    });
  });

  group('utterance reporting (the bootstrap caption wiring)', () {
    // Mirrors AppServices.bootstrap: the shared backend's reporter
    // callbacks feed the caption controller, gated by the setting.
    CaptionController wire(TtsBackend tts, {required bool enabled}) {
      final captions = CaptionController();
      if (tts is TtsUtteranceReporter) {
        final reporter = tts as TtsUtteranceReporter;
        reporter.onSpeakStart = (text) {
          if (enabled) {
            captions.show(text, source: CaptionSource.speech);
          }
        };
        reporter.onSpeakEnd = captions.clearSpeech;
      }
      return captions;
    }

    test('caption appears with the spoken text and clears after', () async {
      final tts = FakeTtsBackend();
      final captions = wire(tts, enabled: true);
      String? during;
      tts.onSpeakStart = (text) {
        captions.show(text, source: CaptionSource.speech);
        during = captions.text;
      };
      await tts.speak('Read this aloud', lang: 'en');
      expect(during, 'Read this aloud');
      expect(captions.hasCaption, isFalse, reason: 'cleared on end');
    });

    test('captions disabled: nothing is shown', () async {
      final tts = FakeTtsBackend();
      final captions = wire(tts, enabled: false);
      await tts.speak('Read this aloud', lang: 'en');
      expect(tts.spoken, ['Read this aloud']);
      expect(captions.hasCaption, isFalse);
    });
  });

  group('BlindAnnouncer', () {
    test('silent while off, speaks while on, force speaks while off',
        () async {
      final tts = FakeTtsBackend();
      var enabled = false;
      final announcer = BlindAnnouncer(
        tts: tts,
        enabled: () => enabled,
        lang: () => 'en',
      );
      await announcer.announce('Recipes');
      expect(tts.spoken, isEmpty);
      enabled = true;
      await announcer.announce('Recipes');
      expect(tts.spoken, ['Recipes']);
      enabled = false;
      await announcer.announce('Blind-first mode off', force: true);
      expect(tts.spoken, ['Recipes', 'Blind-first mode off']);
    });

    test('a failing TTS never breaks the caller', () async {
      final announcer = BlindAnnouncer(
        tts: _ThrowingTts(),
        enabled: () => true,
        lang: () => 'en',
      );
      await announcer.announce('Anything'); // must not throw
    });
  });

  group('UserBackupService', () {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('liveflow_backup_');
    });

    tearDown(() async {
      try {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<AppDatabase> openDb(String name) => AppDatabase.open(
          path: p.join(temp.path, name),
          factory: factory,
        );

    Future<void> seed(AppDatabase db) async {
      final raw = db.db;
      await raw.insert('diary_entries', {
        'lang_code': 'de',
        'content': 'Ein guter Tag.',
        'created_at': '2026-12-29T08:00:00.000Z',
      });
      final entryId = (await raw.query('diary_entries')).single['id'];
      await raw.insert('diary_embeddings', {
        'entry_id': entryId,
        'model_name': 'test-model',
        'dim': 3,
        'vector_blob': Uint8List.fromList([1, 2, 3, 250]),
        'norm': 1.5,
      });
      await raw.insert('lists_items', {
        'list_type': 'shopping',
        'title': 'Milch',
        'created_at': '2026-12-29T08:00:00.000Z',
        'updated_at': '2026-12-29T08:00:00.000Z',
      });
      await db.addQuranBookmark(surahNumber: 2, ayahNumber: 255);
      await db.addChatMessage(role: 'user', text: 'Hallo Welt');
      await db.saveSettings({'ui_lang': 'de', 'senior_mode': '1'});
    }

    /// Canonical, comparable form of a parsed backup's rows.
    String canonical(ParsedBackup parsed) {
      final tables = parsed.rows.keys.toList()..sort();
      final doc = <String, Object?>{};
      for (final table in tables) {
        doc[table] = [
          for (final row in parsed.rows[table]!)
            {
              for (final e in (row.entries.toList()
                    ..sort((a, b) => a.key.compareTo(b.key))))
                e.key: e.value is Uint8List
                    ? base64Encode(e.value as Uint8List)
                    : e.value,
            },
        ];
      }
      return jsonEncode(doc);
    }

    test('roundtrip: export -> fresh DB -> replace-import is identical',
        () async {
      final source = await openDb('source.db');
      await seed(source);
      final serviceA = UserBackupService(source);
      final bytes = await serviceA.buildArchive(
        createdAt: DateTime.utc(2026, 12, 29, 9),
      );

      final target = await openDb('target.db');
      final serviceB = UserBackupService(target);
      final inspection = serviceB.inspect(bytes);
      expect(inspection.appSchemaVersion, AppDatabase.schemaVersion);
      expect(inspection.rowCounts['diary_entries'], 1);
      expect(inspection.rowCounts['chat_messages'], 1);

      final report = await serviceB.import(
        bytes,
        mode: BackupImportMode.replace,
      );
      expect(report.unknownTables, isEmpty);
      expect(report.insertedRows, inspection.totalRows);

      // The strongest check: re-export the restored DB and compare
      // the full documents (including the BLOB embedding).
      final restoredBytes = await serviceB.buildArchive(
        createdAt: DateTime.utc(2026, 12, 29, 9),
      );
      expect(
        canonical(serviceB.parse(restoredBytes)),
        canonical(serviceA.parse(bytes)),
      );

      final blob = (await target.db.query('diary_embeddings'))
          .single['vector_blob'] as Uint8List;
      expect(blob, Uint8List.fromList([1, 2, 3, 250]));
      expect((await target.loadSettings())['senior_mode'], '1');
      await source.close();
      await target.close();
    });

    test('merge keeps existing rows and adds only the missing ones',
        () async {
      final source = await openDb('merge_source.db');
      await seed(source);
      final bytes = await UserBackupService(source).buildArchive();

      final target = await openDb('merge_target.db');
      // Same diary id + same chat id already present with other text:
      // merge must keep the target's rows (INSERT OR IGNORE).
      await target.db.insert('diary_entries', {
        'id': 1,
        'lang_code': 'en',
        'content': 'Existing entry wins.',
        'created_at': '2026-12-28T08:00:00.000Z',
      });
      final service = UserBackupService(target);
      final report = await service.import(
        bytes,
        mode: BackupImportMode.merge,
      );
      final diary = await target.db.query('diary_entries');
      expect(diary, hasLength(1));
      expect(diary.single['content'], 'Existing entry wins.');
      final diaryReport =
          report.tables.firstWhere((t) => t.table == 'diary_entries');
      expect(diaryReport.insertedRows, 0);
      expect(diaryReport.skippedRows, 1);
      // Rows the target did not have were added.
      expect(await target.db.query('lists_items'), hasLength(1));
      expect(await target.listQuranBookmarks(), hasLength(1));
      await source.close();
      await target.close();
    });

    test('validation: garbage, tampered payload, newer version', () async {
      final source = await openDb('valid.db');
      await seed(source);
      final service = UserBackupService(source);
      final bytes = await service.buildArchive();

      // Garbage bytes are rejected (the ZIP reader either refuses
      // them outright or finds no manifest inside — both are the
      // precise rejection categories for "not a backup").
      expect(
        () => service.parse(Uint8List.fromList([1, 2, 3, 4])),
        throwsA(isA<BackupException>().having(
          (e) => e.error,
          'error',
          isIn([BackupError.notArchive, BackupError.badManifest]),
        )),
      );
      // A well-formed ZIP without the backup manifest is a bad
      // manifest, deterministically.
      final noManifest = Archive()
        ..addFile(ArchiveFile('readme.txt', 2, utf8.encode('hi')));
      expect(
        () => service.parse(
          Uint8List.fromList(ZipEncoder().encode(noManifest)),
        ),
        throwsA(isA<BackupException>().having(
          (e) => e.error,
          'error',
          BackupError.badManifest,
        )),
      );

      // Tamper with one table payload without fixing the manifest.
      final archive = ZipDecoder().decodeBytes(bytes);
      final tampered = Archive();
      for (final file in archive.files) {
        var content = file.content as List<int>;
        if (file.name == 'tables/diary_entries.json') {
          content = utf8.encode(
            utf8.decode(content).replaceAll('guter', 'schlechter'),
          );
        }
        tampered.addFile(ArchiveFile(file.name, content.length, content));
      }
      expect(
        () => service.parse(
          Uint8List.fromList(ZipEncoder().encode(tampered)),
        ),
        throwsA(isA<BackupException>().having(
          (e) => e.error,
          'error',
          BackupError.checksumMismatch,
        )),
      );

      // A backup from a newer format version is refused, not guessed.
      final newer = Archive();
      for (final file in archive.files) {
        var content = file.content as List<int>;
        if (file.name == 'manifest.json') {
          final manifest =
              jsonDecode(utf8.decode(content)) as Map<String, dynamic>;
          manifest['format_version'] = 99;
          content = utf8.encode(jsonEncode(manifest));
        }
        newer.addFile(ArchiveFile(file.name, content.length, content));
      }
      expect(
        () => service.parse(Uint8List.fromList(ZipEncoder().encode(newer))),
        throwsA(isA<BackupException>().having(
          (e) => e.error,
          'error',
          BackupError.unsupportedVersion,
        )),
      );
      await source.close();
    });

    test('every schema table is exported or explicitly excluded',
        () async {
      final db = await openDb('guard.db');
      final service = UserBackupService(db);
      final all = await db.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final exported = (await service.backupTables()).toSet();
      for (final row in all) {
        final name = row['name'] as String;
        if (name.startsWith('sqlite_')) continue;
        expect(
          exported.contains(name) ||
              UserBackupService.excludedTables.contains(name),
          isTrue,
          reason: 'table $name is neither exported nor excluded',
        );
      }
      // The named user content is definitely in.
      for (final table in [
        'diary_entries',
        'lists_items',
        'quran_bookmarks',
        'chat_messages',
        'app_settings',
        'kids_progress',
      ]) {
        expect(exported, contains(table));
      }
      await db.close();
    });
  });

  group('BriefingComposer (real i18n)', () {
    late LiveFlowI18n i18n;
    setUpAll(() {
      i18n = LiveFlowI18n.fromJson(
        jsonDecode(File('assets/data/i18n.json').readAsStringSync())
            as Map<String, dynamic>,
      );
    });

    PrayerTimes times(Map<String, int> minutes) => PrayerTimes(
          date: DateTime(2026, 12, 29),
          tzOffsetHours: 1,
          minutesByName: minutes,
        );

    final todayTimes = {
      'fajr': 360,
      'sunrise': 480,
      'dhuhr': 720,
      'asr': 900,
      'maghrib': 1080,
      'isha': 1200,
    };

    ComposedBriefing compose(String lang, BriefingInput input) =>
        BriefingComposer.compose(
          input,
          resolve: (key, [args]) => i18n.resolve(key, lang, args: args),
          lang: lang,
        );

    test('composes next prayer, event, tasks, due med and timer (en)',
        () {
      final result = compose(
        'en',
        BriefingInput(
          now: DateTime(2026, 12, 29, 10, 30),
          todayTimes: times(todayTimes),
          todaysEvents: [
            (title: 'Dentist', startAt: DateTime(2026, 12, 29, 14, 0)),
          ],
          openTaskCount: 3,
          dueMeds: const ['Aspirin'],
          countdownRemaining: const Duration(minutes: 12, seconds: 5),
        ),
      );
      expect(result.nextPrayerName, 'Dhuhr');
      expect(result.lines[0], contains('Dhuhr'));
      expect(result.lines[0], contains('12:00'));
      expect(result.lines[1], '14:00 · Dentist');
      expect(result.lines[2], '3 open tasks');
      expect(result.lines[3], 'Medication due: Aspirin');
      expect(result.lines[4], 'Timer running: 13 min left');
      expect(result.spokenText, startsWith('Good day. '));
      expect(result.spokenText, contains('Medication due: Aspirin'));
    });

    test('after the last prayer, the next is tomorrow\u2019s fajr', () {
      final result = compose(
        'en',
        BriefingInput(
          now: DateTime(2026, 12, 29, 21, 30),
          todayTimes: times(todayTimes),
          tomorrowTimes: times({...todayTimes, 'fajr': 355}),
        ),
      );
      expect(result.nextPrayerName, 'Fajr');
      expect(result.nextPrayerClock, '05:55');
    });

    test('german and arabic lines are language-pure', () {
      final de = compose(
        'de',
        BriefingInput(
          now: DateTime(2026, 12, 29, 10, 30),
          todayTimes: times(todayTimes),
          openTaskCount: 2,
          medsConfirmedToday: true,
        ),
      );
      expect(de.lines[0], contains('Nächstes Gebet'));
      expect(de.lines, contains('2 offene Aufgaben'));
      expect(de.lines, contains('Alle Medikamente für heute bestätigt'));

      final ar = compose(
        'ar',
        BriefingInput(
          now: DateTime(2026, 12, 29, 10, 30),
          todayTimes: times(todayTimes),
          openTaskCount: 2,
        ),
      );
      // Arabic-Indic digits, no Latin digits anywhere in the lines.
      expect(ar.lines.join(' '), isNot(contains(RegExp(r'[0-9]'))));
      expect(ar.lines[2], contains('٢')); // tasks count localized
    });

    test('no prayer times: the section is skipped, not faked', () {
      final result = compose(
        'en',
        BriefingInput(now: DateTime(2026, 12, 29, 10, 30)),
      );
      expect(result.nextPrayerName, isNull);
      expect(result.lines, ['No appointments today', 'No open tasks']);
    });
  });
}

class _ThrowingTts implements TtsBackend {
  @override
  Future<void> speak(String text, {String? lang}) =>
      throw StateError('no engine');

  @override
  Future<void> stop() async {}

  @override
  void setRateFactor(double factor) {}
}
