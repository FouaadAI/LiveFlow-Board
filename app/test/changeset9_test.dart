import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/emergency_info.dart';
import 'package:liveflow/core/services/quick_finder.dart';
import 'package:liveflow/core/services/quick_notes_calc.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Change-set 9 coverage: the two Phase-8 core modules.
///
/// * QuickFinder: remember/where over the core's documented sentence
///   forms in de/en/ar, the exact/fuzzy/unknown three-way result and
///   the remember-upsert (one row per item).
/// * Quick notes: CRUD strictly separate from the diary, with the
///   read-aloud counter.
/// * Calculator: cooking units, percent and manual-factor currency
///   conversion (EUR pivot) against the core's example forms, plus
///   plain arithmetic; garbage is honestly unparseable.
/// * Guest allowlist (audit finding ⑮): every entry resolves to a
///   module the app actually has; 'travel' is gone, 'calculator' is
///   the real module.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late QuickFinderService finder;
  late QuickNotesCalcService notesCalc;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_cs9_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    finder = QuickFinderService(db.db);
    notesCalc = QuickNotesCalcService(db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // Never mask the real error.
    }
  });

  group('QuickFinder utterance parsing (core forms, de/en/ar)', () {
    test('German: "Merke: Reisepass in der blauen Mappe"', () {
      final parsed =
          QuickFinderService.parseRemember('Merke: Reisepass in der blauen Mappe');
      expect(parsed, isNotNull);
      expect(parsed!.item, 'Reisepass');
      expect(parsed.place, 'der blauen Mappe');
      expect(
        QuickFinderService.parseWhere('Wo liegt der Reisepass?'),
        'der Reisepass',
      );
    });

    test('English: "Remember: passport in the blue folder"', () {
      final parsed = QuickFinderService.parseRemember(
        'Remember: passport in the blue folder',
      );
      expect(parsed, isNotNull);
      expect(parsed!.item, 'passport');
      expect(parsed.place, 'blue folder');
      expect(
        QuickFinderService.parseWhere('Where is the passport?'),
        'the passport',
      );
    });

    test('Arabic: "تذكر: جواز السفر في الحقيبة الزرقاء"', () {
      final parsed = QuickFinderService.parseRemember(
        'تذكر: جواز السفر في الحقيبة الزرقاء',
      );
      expect(parsed, isNotNull);
      expect(parsed!.item, 'جواز السفر');
      expect(parsed.place, 'الحقيبة الزرقاء');
      expect(QuickFinderService.parseWhere('أين جواز السفر؟'), 'جواز السفر');
    });

    test('non-forms parse to null instead of guessing', () {
      expect(QuickFinderService.parseRemember('Reisepass'), isNull);
      expect(QuickFinderService.parseRemember(''), isNull);
      expect(QuickFinderService.parseWhere('Wie geht es dir?'), isNull);
      expect(QuickFinderService.parseWhere('Reisepass'), isNull);
    });
  });

  group('QuickFinder remember / where', () {
    test('utterances round-trip in all three core languages', () async {
      await finder.rememberUtterance('Merke: Reisepass in der blauen Mappe');
      await finder.rememberUtterance('Remember: keys in the kitchen drawer');
      await finder.rememberUtterance('تذكر: جواز السفر في الحقيبة الزرقاء');
      expect(await finder.listAll(), hasLength(3));

      final de = await finder.answerUtterance('Wo liegt der Reisepass?');
      expect(de!.kind, FinderMatchKind.exact);
      expect(de.entry!.place, 'der blauen Mappe');

      final en = await finder.answerUtterance('Where are the keys?');
      expect(en!.kind, FinderMatchKind.exact);
      expect(en.entry!.place, 'kitchen drawer');

      final ar = await finder.answerUtterance('أين جواز السفر؟');
      expect(ar!.kind, FinderMatchKind.exact);
      expect(ar.entry!.place, 'الحقيبة الزرقاء');
    });

    test('remember is an upsert: one row per item, newest place wins',
        () async {
      await finder.remember(item: 'Reisepass', place: 'blaue Mappe');
      final second =
          await finder.remember(item: 'reisepass', place: 'Schreibtisch');
      final all = await finder.listAll();
      expect(all, hasLength(1));
      expect(all.single.id, second.id);
      expect(all.single.place, 'Schreibtisch');
    });

    test('where: exact, fuzzy and unknown stay distinct', () async {
      await finder.remember(item: 'Reisepass', place: 'blaue Mappe');

      final exact = await finder.where('Reisepass');
      expect(exact.kind, FinderMatchKind.exact);
      expect(exact.entry!.place, 'blaue Mappe');

      // A partial word still finds the entry, but as a fuzzy hit.
      final fuzzy = await finder.where('Pass');
      expect(fuzzy.kind, FinderMatchKind.fuzzy);
      expect(fuzzy.entry!.item, 'Reisepass');

      final unknown = await finder.where('Fahrradschlüssel');
      expect(unknown.kind, FinderMatchKind.unknown);
      expect(unknown.entry, isNull);
      expect(unknown.found, isFalse);
    });

    test('edit and delete work on the stored entries', () async {
      final entry = await finder.remember(item: 'Brille', place: 'Nachttisch');
      final edited =
          await finder.updateEntry(entry.id, item: 'Brille', place: 'Bad');
      expect(edited.place, 'Bad');
      expect((await finder.where('Brille')).entry!.place, 'Bad');

      await finder.deleteEntry(entry.id);
      expect(await finder.listAll(), isEmpty);
      expect((await finder.where('Brille')).kind, FinderMatchKind.unknown);
    });

    test('empty item or place is rejected', () async {
      await expectLater(
        finder.remember(item: ' ', place: 'Mappe'),
        throwsArgumentError,
      );
      await expectLater(
        finder.remember(item: 'Pass', place: ''),
        throwsArgumentError,
      );
    });

    test('phase 4: a typo finds the entry as fuzzy, ranked below real '
        'word matches', () async {
      await finder.remember(item: 'Reisepass', place: 'blaue Mappe');
      await finder.remember(item: 'Passfoto', place: 'Schublade');

      // One wrong letter (not a substring): the typo tier finds
      // Reisepass as a fuzzy hit.
      final typo = await finder.where('Reisepax');
      expect(typo.kind, FinderMatchKind.fuzzy);
      expect(typo.entry!.item, 'Reisepass');

      // Transposed letters are one Damerau step away.
      final swapped = await finder.where('Reiseapss');
      expect(swapped.kind, FinderMatchKind.fuzzy);
      expect(swapped.entry!.item, 'Reisepass');

      // A substring query still outranks the typo tier: "Pass" is a
      // real substring of both, Reisepass wins by the longer overlap
      // rule (same score class, then most recently updated first).
      final partial = await finder.where('Pass');
      expect(partial.kind, FinderMatchKind.fuzzy);
      expect(partial.matches.map((e) => e.item),
          containsAll(['Reisepass', 'Passfoto']));

      // A word far from everything stays unknown.
      final unknown = await finder.where('Winterreifen');
      expect(unknown.kind, FinderMatchKind.unknown);
    });

    test('phase 4: Damerau-Levenshtein distances are exact', () {
      expect(QuickFinderService.damerauLevenshtein('pass', 'pass'), 0);
      expect(QuickFinderService.damerauLevenshtein('pas', 'pass'), 1);
      expect(QuickFinderService.damerauLevenshtein('psas', 'pass'), 1);
      expect(QuickFinderService.damerauLevenshtein('pxss', 'pass'), 1);
      expect(QuickFinderService.damerauLevenshtein('hund', 'katze'), 5);
      expect(QuickFinderService.damerauLevenshtein('', 'ab'), 2);
    });

    test('phase 4: utterances are language-tagged (heuristic), the tag '
        'survives and never filters', () async {
      final de = await finder.rememberUtterance(
        'Merke: Reisepass in der blauen Mappe',
      );
      expect(de!.langCode, 'de');
      final en = await finder.rememberUtterance(
        'Remember: keys in the kitchen drawer',
      );
      expect(en!.langCode, 'en');
      final ar = await finder.rememberUtterance(
        'تذكر: جواز السفر في الحقيبة الزرقاء',
      );
      expect(ar!.langCode, 'ar');
      // Field-based remember without a language keeps the tag empty,
      // and a language-less upsert does not erase a known tag.
      final manual = await finder.remember(item: 'Brille', place: 'Bad');
      expect(manual.langCode, '');
      final reRemembered =
          await finder.remember(item: 'Reisepass', place: 'Schreibtisch');
      expect(reRemembered.langCode, 'de');
      expect(QuickFinderService.detectUtteranceLang(''), '');
      expect(QuickFinderService.detectUtteranceLang('أين المفتاح'), 'ar');
    });
  });

  group('Quick notes (separate from the diary)', () {
    test('CRUD + read counter; diary stays untouched', () async {
      final note = await notesCalc.addNote(
        text: 'Milch kaufen',
        langCode: 'de',
      );
      expect(note.readCount, 0);
      await notesCalc.addNote(text: 'Call the dentist', langCode: 'en');

      final notes = await notesCalc.listNotes();
      expect(notes, hasLength(2));
      // Newest first.
      expect(notes.first.text, 'Call the dentist');

      // The core's read-aloud counter increments per read.
      expect((await notesCalc.markRead(note.id)).readCount, 1);
      expect((await notesCalc.markRead(note.id)).readCount, 2);
      expect((await notesCalc.getNote(note.id)).readCount, 2);

      // Strictly separate stores: nothing leaked into the diary, and
      // the Scribe board is a different table too.
      expect(await db.db.query('diary_entries'), isEmpty);
      expect(await db.db.query('scribe_notes'), isEmpty);

      await notesCalc.deleteNote(note.id);
      expect(await notesCalc.listNotes(), hasLength(1));
      await expectLater(notesCalc.getNote(note.id), throwsArgumentError);
    });

    test('empty note text is rejected', () async {
      await expectLater(
        notesCalc.addNote(text: '  ', langCode: 'de'),
        throwsArgumentError,
      );
    });
  });

  group('Calculator (offline, manual factors)', () {
    const rates = CurrencyRates.seed;

    test('cooking units: the core example "200 g in Tassen"', () {
      final result = CalcEngine.evaluate('200 g in Tassen', rates: rates)!;
      expect(result.kind, CalcKind.unitConversion);
      expect(result.fromUnit, 'g');
      expect(result.toUnit, 'cup');
      expect(result.value, closeTo(200 / 240, 0.0001));
    });

    test('unit conversions both ways and via aliases', () {
      expect(
        CalcEngine.evaluate('1 kg in g', rates: rates)!.value,
        closeTo(1000, 0.0001),
      );
      expect(
        CalcEngine.evaluate('2 EL in ml', rates: rates)!.value,
        closeTo(30, 0.0001),
      );
      expect(
        CalcEngine.evaluate('240 ml in cups', rates: rates)!.value,
        closeTo(1, 0.0001),
      );
      expect(
        CalcEngine.evaluate('3 teaspoons in tbsp', rates: rates)!.value,
        closeTo(1, 0.0001),
      );
    });

    test('percent: "20 % von 80" and "20% of 80" are both 16', () {
      final de = CalcEngine.evaluate('20 % von 80', rates: rates)!;
      expect(de.kind, CalcKind.percent);
      expect(de.value, closeTo(16, 0.0001));
      expect(de.percent, 20);
      expect(de.inputAmount, 80);
      final en = CalcEngine.evaluate('20% of 80', rates: rates)!;
      expect(en.value, closeTo(16, 0.0001));
    });

    test('currency runs over the manual factors with the EUR pivot', () {
      // Seed stand-in: 1 EUR = 1.04 USD.
      final eurUsd = CalcEngine.evaluate('50 EUR in USD', rates: rates)!;
      expect(eurUsd.kind, CalcKind.currencyConversion);
      expect(eurUsd.value, closeTo(52, 0.0001));
      // Back-conversion divides through the same pivot.
      final usdEur = CalcEngine.evaluate('104 USD in EUR', rates: rates)!;
      expect(usdEur.value, closeTo(100, 0.0001));
      // Cross rate USD -> GBP goes through EUR: 104 USD = 100 EUR = 83 GBP.
      final usdGbp = CalcEngine.evaluate('104 USD in GBP', rates: rates)!;
      expect(usdGbp.value, closeTo(83, 0.0001));

      // User-maintained factors replace the seed values.
      const custom = CurrencyRates(perEur: {'EUR': 1, 'USD': 2});
      expect(
        CalcEngine.evaluate('10 EUR in USD', rates: custom)!.value,
        closeTo(20, 0.0001),
      );
    });

    test('plain arithmetic, decimal comma, honest failures', () {
      expect(CalcEngine.evaluate('3 + 4 * 2', rates: rates)!.value, 11);
      expect(CalcEngine.evaluate('10 / 4', rates: rates)!.value, 2.5);
      expect(CalcEngine.evaluate('2,5 * 4', rates: rates)!.value, 10);
      expect(CalcEngine.evaluate('(3 + 2) * 4', rates: rates)!.value, 20);
      expect(CalcEngine.evaluate('1 / 0', rates: rates), isNull);
      expect(CalcEngine.evaluate('hello world', rates: rates), isNull);
      expect(CalcEngine.evaluate('', rates: rates), isNull);
    });

    test('rates persist as user data and degrade honestly', () async {
      // Nothing saved yet: the seed applies and carries no set-date.
      final seed = await notesCalc.loadRates();
      expect(seed.updatedAt, isNull);
      expect(seed.rateFor('USD'), CurrencyRates.seedPerEur['USD']);

      final saved = await notesCalc.saveRates({'USD': 1.5});
      expect(saved.rateFor('USD'), 1.5);
      expect(saved.updatedAt, isNotNull);

      final loaded = await notesCalc.loadRates();
      expect(loaded.rateFor('USD'), 1.5);
      expect(loaded.updatedAt, isNotNull);
      // Untouched currencies keep their seed values.
      expect(loaded.rateFor('GBP'), CurrencyRates.seedPerEur['GBP']);

      // A corrupt stored document degrades to the seed, never a crash.
      await db.setUpdateState(QuickNotesCalcService.ratesKvKey, 'not json');
      final degraded = await notesCalc.loadRates();
      expect(degraded.rateFor('USD'), CurrencyRates.seedPerEur['USD']);

      // Non-positive factors are refused.
      await expectLater(notesCalc.saveRates({'USD': 0}), throwsArgumentError);
      await expectLater(notesCalc.saveRates({'USD': -2}), throwsArgumentError);
    });
  });

  group('Guest allowlist resolves to real modules (finding ⑮)', () {
    // The module ids the app actually opens: the route switch in
    // AppIntentNavigator (screen modules) plus its tab modules, with
    // the home screen's guest alias 'prayer_times' -> 'prayer'.
    const realModules = {
      'mushaf', 'adhkar', 'recipes', 'kids', 'scribe', 'diary',
      'flashcards', 'health', 'prayer', 'reader', 'briefing',
      'emergency', 'chat', 'finder', 'quick_notes', 'calculator',
      'models', 'updates', 'storage', 'settings',
    };
    const aliases = {'prayer_times': 'prayer'};

    test('every allowlist entry resolves to an existing module', () {
      expect(guestModules, isNotEmpty);
      for (final module in guestModules) {
        final resolved = aliases[module] ?? module;
        expect(
          realModules,
          contains(resolved),
          reason: 'guest module "$module" must resolve to a real module',
        );
      }
    });

    test("'travel' is gone, 'calculator' is the real module", () {
      expect(guestModules, isNot(contains('travel')));
      expect(guestCanAccess('travel'), isFalse);
      expect(guestCanAccess('calculator'), isTrue);
      // The new personal modules stay out of the guest allowlist.
      expect(guestCanAccess('finder'), isFalse);
      expect(guestCanAccess('quick_notes'), isFalse);
    });
  });
}
