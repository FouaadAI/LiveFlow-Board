import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/diary_service.dart';
import 'package:liveflow/core/services/scribe_pins.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late ScribePinsService pins;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_scribe_pins_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    pins = ScribePinsService(db.db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  Future<int> pinCount() async {
    final rows = await db.db.rawQuery('SELECT COUNT(*) AS c FROM scribe_pins');
    return (rows.first['c'] as num).toInt();
  }

  group('pinText validation (Python pin_text)', () {
    test('empty / blank content throws', () async {
      expect(() => pins.pinText(content: ''), throwsArgumentError);
      expect(() => pins.pinText(content: '   '), throwsArgumentError);
      expect(await pinCount(), 0);
    });

    test('content over 4000 chars throws, exactly 4000 is accepted',
        () async {
      expect(() => pins.pinText(content: 'a' * 4001), throwsArgumentError);
      final pin = await pins.pinText(content: 'a' * 4000);
      expect(pin.content.runes.length, 4000);
    });

    test('bad kind / mode / design throw', () async {
      expect(() => pins.pinText(content: 'x', kind: 'note'),
          throwsArgumentError);
      expect(() => pins.pinText(content: 'x', mode: 'fancy'),
          throwsArgumentError);
      expect(() => pins.pinText(content: 'x', design: 'neon'),
          throwsArgumentError);
      expect(await pinCount(), 0);
    });

    test('defaults: text kind uses board default design + handwriting',
        () async {
      final pin = await pins.pinText(content: '  hello board  ');
      expect(pin.id, greaterThan(0));
      expect(pin.content, 'hello board'); // trimmed, as Python strips
      expect(pin.kind, 'text');
      expect(pin.mode, 'handwriting');
      expect(pin.design, 'editorial_clean');
      expect(pin.source, 'board');
      expect(pin.displayDim, isFalse);
      expect(pin.textDir, 'ltr');
      expect(pin.subContent, isNull);
    });

    test('aya kind defaults to quran_calligraphy design', () async {
      final pin = await pins.pinText(content: 'بسم الله', kind: 'aya');
      expect(pin.design, 'quran_calligraphy');
    });

    test('RTL direction for Arabic lang, LTR otherwise', () async {
      final ar = await pins.pinText(content: 'مرحبا', lang: 'ar');
      expect(ar.textDir, 'rtl');
      final arEg = await pins.pinText(content: 'مرحبا', lang: 'ar-EG');
      expect(arEg.textDir, 'rtl');
      final de = await pins.pinText(content: 'Hallo', lang: 'de');
      expect(de.textDir, 'ltr');
    });
  });

  group('pinAya (Python pin_aya)', () {
    Future<({String text, String? translation})?> goodLookup(
        int surah, int ayah, String lang) async {
      if (surah == 112 && ayah == 1) {
        return (
          text: 'قُلْ هُوَ اللَّهُ أَحَدٌ',
          translation: 'Sag: Er ist Allah, der Eine',
        );
      }
      return null;
    }

    test('success: fields incl. sub_content, dirs and clean source',
        () async {
      final result = await pins.pinAya(surah: 112, ayah: 1, lookup: goodLookup);
      expect(result.ok, isTrue);
      expect(result.reason, isNull);
      final pin = result.pin!;
      expect(pin.kind, 'aya');
      expect(pin.content, 'قُلْ هُوَ اللَّهُ أَحَدٌ');
      expect(pin.textDir, 'rtl');
      expect(pin.subContent, 'Sag: Er ist Allah, der Eine');
      expect(pin.subTextDir, 'ltr'); // translation lang de
      // Python stores "112:1\naya" (INSERT quirk) but returns "112:1";
      // the port stores the clean value.
      expect(pin.source, '112:1');
      expect(pin.mode, 'handwriting');
      expect(pin.design, 'quran_calligraphy');
      expect(await pinCount(), 1);
    });

    test('without translation: sub_content stays null', () async {
      final result = await pins.pinAya(
        surah: 112,
        ayah: 1,
        lookup: goodLookup,
        withTranslation: false,
      );
      expect(result.ok, isTrue);
      expect(result.pin!.subContent, isNull);
      expect(result.pin!.subTextDir, isNull);
    });

    test('RTL translation lang gives rtl sub_text_dir', () async {
      final result = await pins.pinAya(
        surah: 112,
        ayah: 1,
        lookup: goodLookup,
        translationLang: 'ar',
      );
      expect(result.pin!.subTextDir, 'rtl');
    });

    test('null lookup -> sacred_missing result, no row inserted', () async {
      final result = await pins.pinAya(
        surah: 1,
        ayah: 1,
        lookup: (s, a, l) async => null,
      );
      expect(result.ok, isFalse);
      expect(result.reason, 'sacred_missing');
      expect(result.pin, isNull);
      expect(await pinCount(), 0);
    });
  });

  group('pins / unpin / reorder / display_dim', () {
    test('pins orders by sort_order ASC, id DESC and clamps the limit',
        () async {
      for (var i = 0; i < 15; i++) {
        await pins.pinText(content: 'pin $i');
      }
      final listed = await pins.pins();
      expect(listed, hasLength(scribePinMax)); // default limit = PIN_MAX
      // Inserts take descending sort_order -> newest (highest id) first,
      // exactly the Python board's ORDER BY id DESC.
      expect(listed.first.content, 'pin 14');
      expect(listed.last.content, 'pin 3');
      final one = await pins.pins(limit: 0); // clamped up to 1
      expect(one, hasLength(1));
      final many = await pins.pins(limit: 999); // clamped down to PIN_MAX
      expect(many, hasLength(scribePinMax));
    });

    test('unpin returns true once, then false', () async {
      final pin = await pins.pinText(content: 'gone soon');
      expect(await pins.unpin(pin.id), isTrue);
      expect(await pins.unpin(pin.id), isFalse);
      expect(await pinCount(), 0);
    });

    test('reorder persists sort_order across service instances', () async {
      final a = await pins.pinText(content: 'a');
      final b = await pins.pinText(content: 'b');
      final c = await pins.pinText(content: 'c');
      await pins.reorder([c.id, a.id, b.id]);
      final fresh = ScribePinsService(db.db);
      final listed = await fresh.pins();
      expect([for (final pin in listed) pin.content], ['c', 'a', 'b']);
      expect([for (final pin in listed) pin.sortOrder], [0, 1, 2]);
    });

    test(
        'phase 4 alignment: a pin created after a manual reorder lands '
        'on top and the manual order of the rest is preserved', () async {
      final a = await pins.pinText(content: 'a');
      final b = await pins.pinText(content: 'b');
      final c = await pins.pinText(content: 'c');
      // Default order is Python's id DESC (newest first).
      expect(
        [for (final pin in await pins.pins()) pin.content],
        ['c', 'b', 'a'],
      );
      await pins.reorder([a.id, b.id, c.id]);
      final d = await pins.pinText(content: 'd');
      expect(d.sortOrder, -1);
      expect(
        [for (final pin in await pins.pins()) pin.content],
        ['d', 'a', 'b', 'c'],
      );
      // Aya pins follow the same contract.
      final aya = await pins.pinAya(
        surah: 112,
        ayah: 1,
        lookup: (s, a2, l) async => (text: 'aya text', translation: null),
      );
      expect(aya.pin!.sortOrder, -2);
      expect((await pins.pins()).first.content, 'aya text');
    });

    test('updateDisplayDim toggles and reports unknown ids', () async {
      final pin = await pins.pinText(content: 'dim me');
      expect(pin.displayDim, isFalse);
      expect(await pins.updateDisplayDim(pin.id, true), isTrue);
      final listed = await pins.pins();
      expect(listed.single.displayDim, isTrue);
      expect(await pins.updateDisplayDim(99999, true), isFalse);
    });
  });

  group('dailyImpulse (Python daily_impulse)', () {
    test('aya path: dayOfYear picks the pool index, dim pin created',
        () async {
      final seen = <(int, int)>[];
      Future<({String text, String? translation})?> lookup(
          int surah, int ayah, String lang) async {
        seen.add((surah, ayah));
        return (text: 'aya text $surah:$ayah', translation: null);
      }

      // dayOfYear 4 -> 4 % 3 = 1 -> pool[1] = (112, 2).
      final result = await pins.dailyImpulse(
        lang: 'de',
        kind: 'aya',
        impulseDefaultText: 'Guten Morgen',
        openTaskTitles: const ['ignored'],
        ayaLookup: lookup,
        dayOfYear: 4,
      );
      expect(seen, [(112, 2)]);
      expect(result.usedAya, isTrue);
      expect(result.text, 'aya text 112:2');
      expect(result.pin.kind, 'aya');
      expect(result.pin.design, 'quran_calligraphy');
      expect(result.pin.mode, 'handwriting');
      expect(result.pin.displayDim, isTrue);
    });

    test('aya kind without lookup falls back to advice with tasks',
        () async {
      final result = await pins.dailyImpulse(
        lang: 'en',
        kind: 'aya',
        impulseDefaultText: 'Good morning.',
        openTaskTitles: const ['one', 'two', 'three', 'four'],
        dayOfYear: 1,
      );
      expect(result.usedAya, isFalse);
      // Only the first three tasks are joined (Python [:3]).
      expect(result.text, 'Good morning. one | two | three');
      expect(result.pin.kind, 'advice');
      expect(result.pin.displayDim, isTrue);
    });

    test('advice path without tasks is the default text alone', () async {
      final result = await pins.dailyImpulse(
        lang: 'en',
        impulseDefaultText: 'Good morning.',
        openTaskTitles: const [],
      );
      expect(result.usedAya, isFalse);
      expect(result.text, 'Good morning.');
      expect(result.pin.content, 'Good morning.');
      expect(result.pin.displayDim, isTrue);
    });

    test('failing aya lookup falls back to advice', () async {
      final result = await pins.dailyImpulse(
        lang: 'en',
        kind: 'aya',
        impulseDefaultText: 'Good morning.',
        openTaskTitles: const [],
        ayaLookup: (s, a, l) async => null,
        dayOfYear: 3,
      );
      expect(result.usedAya, isFalse);
      expect(result.pin.kind, 'advice');
    });
  });

  group('exportBoardTextToDiary (Python export_to_diary)', () {
    test('empty board -> empty_board, no diary entry', () async {
      final diary = DiaryService(db.db);
      final result = await exportBoardTextToDiary(
        diary: diary,
        text: '   ',
        lang: 'en',
        textDir: 'ltr',
      );
      expect(result.ok, isFalse);
      expect(result.reason, 'empty_board');
      expect(result.entryId, isNull);
      expect(await diary.recent(), isEmpty);
    });

    test('success: entry exists AND its embedding row exists', () async {
      final diary = DiaryService(db.db);
      final result = await exportBoardTextToDiary(
        diary: diary,
        text: 'Ein ruhiger Gedanke von der Tafel.',
        lang: 'de',
        textDir: 'ltr',
      );
      expect(result.ok, isTrue);
      final entry = await diary.get(result.entryId!);
      expect(entry.content, 'Ein ruhiger Gedanke von der Tafel.');
      expect(entry.sourceType, 'keyboard');
      expect(entry.langCode, 'de');
      final embeddings = await db.db.query(
        'diary_embeddings',
        where: 'entry_id = ?',
        whereArgs: [result.entryId],
      );
      expect(embeddings, hasLength(1));
    });

    test('text over 4000 chars is truncated to 4000', () async {
      final diary = DiaryService(db.db);
      final result = await exportBoardTextToDiary(
        diary: diary,
        text: 'x' * 5000,
        lang: 'en',
        textDir: 'ltr',
      );
      expect(result.ok, isTrue);
      final entry = await diary.get(result.entryId!);
      expect(entry.content.runes.length, 4000);
    });
  });
}
