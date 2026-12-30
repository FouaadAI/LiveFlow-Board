import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/i18n/i18n.dart';

Map<String, dynamic> _packJson({
  String id = 'pack.test',
  Map<String, dynamic>? titles,
}) {
  return {
    'id': id,
    'type': 'database',
    'channel': 'databases',
    'version': '1.0.0',
    'title': 'Test pack',
    'description': 'test',
    'size_bytes': 1024,
    'min_free_storage_mb': 1,
    'min_free_ram_mb': 0,
    'changelog': 'test',
    'bundled': false,
    'requires': <String>[],
    'archives': <Map<String, dynamic>>[],
    'files': <Map<String, dynamic>>[],
    'titles': ?titles,
  };
}

/// Packs whose canonical title is translatable text (faithful
/// translations are tabled in tools/langpacks/generate_pack_titles.py).
const _translatableBasePacks = {
  'db.content',
  'voice.piper',
  'quran.audio.alafasy',
  'quran.audio.alafasy.archive',
  'pack.core',
  'db.liveflow.schema',
};

/// Documented exception: model packs carry a proper name + technical
/// size label; their title is intentionally identical in every
/// language (a model name is not translated).
const _properNamePacks = {'model.gemma-4-e2b', 'model.whisper'};

void main() {
  group('pack titles parsing (additive schema field)', () {
    test('titles parse and round-trip', () {
      final pack = Pack.fromJson(_packJson(titles: {
        'en': 'Test pack',
        'de': 'Testpaket',
        'en-GB': 'Test pack',
      }));
      expect(pack.titles['de'], 'Testpaket');
      final json = pack.toJson();
      expect(json['titles'], {
        'en': 'Test pack',
        'de': 'Testpaket',
        'en-GB': 'Test pack',
      });
      expect(Pack.fromJson(json).titles, pack.titles);
    });

    test('a pack without titles stays valid and omits the field', () {
      final pack = Pack.fromJson(_packJson());
      expect(pack.titles, isEmpty);
      expect(pack.toJson().containsKey('titles'), isFalse);
      expect(pack.titleFor('de'), 'Test pack');
    });

    test('titles must be an object', () {
      final json = _packJson()..['titles'] = 'Testpaket';
      expect(() => Pack.fromJson(json),
          throwsA(isA<PackManifestException>()));
    });

    test('titles values must be non-empty strings', () {
      expect(
        () => Pack.fromJson(_packJson(titles: {'de': ''})),
        throwsA(isA<PackManifestException>()),
      );
      expect(
        () => Pack.fromJson(_packJson(titles: {'de': 42})),
        throwsA(isA<PackManifestException>()),
      );
    });

    test('titles keys must be one of the 40 app languages', () {
      expect(
        () => Pack.fromJson(_packJson(titles: {'xx': 'Nope'})),
        throwsA(isA<PackManifestException>()),
      );
      // Normalized regional codes are accepted.
      final pack = Pack.fromJson(_packJson(titles: {'en_gb': 'Test pack'}));
      expect(pack.titles, isNotEmpty);
    });
  });

  group('titleFor resolution order', () {
    final pack = Pack.fromJson(_packJson(titles: {
      'en': 'Test pack',
      'de': 'Testpaket',
      'ar': 'حزمة اختبار',
    }));

    test('exact language wins', () {
      expect(pack.titleFor('de'), 'Testpaket');
      expect(pack.titleFor('ar'), 'حزمة اختبار');
    });

    test('codes are normalized (case and underscore)', () {
      expect(pack.titleFor('DE'), 'Testpaket');
      expect(pack.titleFor('de_DE'), 'Testpaket');
    });

    test('base language serves a regional variant', () {
      expect(pack.titleFor('de-AT'), 'Testpaket');
    });

    test('missing language falls back to the en entry, then canonical',
        () {
      expect(pack.titleFor('fr'), 'Test pack');
      final noEn = Pack.fromJson(_packJson(titles: {'de': 'Testpaket'}));
      expect(noEn.titleFor('fr'), 'Test pack');
    });
  });

  group('bundled manifest title coverage', () {
    final raw = File('assets/data/liveflow_manifest.json')
        .readAsStringSync();
    final manifest = PackManifest.parse(raw);
    final i18n = LiveFlowI18n.fromJson(
      jsonDecode(File('assets/data/i18n.json').readAsStringSync())
          as Map<String, dynamic>,
    );

    test('manifest version is the title-localization release', () {
      expect(manifest.manifestVersion, '2026.12.30.1');
      expect(manifest.channelVersions['manifest'], '2026.12.30.1');
      expect(manifest.packs.length, 55);
    });

    test('every pack carries a verified title for all 40 languages',
        () {
      // Gaps are collected and printed in full: a missing or empty
      // localization must fail loudly with its pack/language named,
      // never pass silently.
      final gaps = <String>[];
      for (final pack in manifest.packs) {
        for (final lang in i18n.languages) {
          final value = pack.titles[lang];
          if (value == null || value.trim().isEmpty) {
            gaps.add('${pack.id} [$lang]');
          }
        }
        final extra = pack.titles.keys
            .where((k) => !i18n.languages.contains(k))
            .toList();
        if (extra.isNotEmpty) gaps.add('${pack.id} extra keys: $extra');
      }
      if (gaps.isNotEmpty) {
        // ignore: avoid_print
        print('TITLE GAPS (${gaps.length}): ${gaps.join(', ')}');
      }
      expect(gaps, isEmpty,
          reason: 'packs/languages without a verified title: $gaps');
    });

    test('the en entry always matches the canonical title', () {
      for (final pack in manifest.packs) {
        expect(pack.titles['en'], pack.title,
            reason: '${pack.id}: titles.en must equal the canonical '
                'English title');
        expect(pack.titleFor('en'), pack.title);
      }
    });

    test('language packs are composed: area form + language endonym',
        () {
      String composed(Pack pack, String uiLang) {
        final areaForm = pack.contentArea == 'adhkar' ||
                pack.contentArea == 'recipes'
            ? i18n.resolve('packs.area.${pack.contentArea}', uiLang)
            : null;
        if (areaForm != null) {
          return '$areaForm — ${i18n.languageName(pack.lang!)}';
        }
        return pack.titles[uiLang]!;
      }

      for (final pack in manifest.packs.where((p) => p.isLanguagePack)) {
        for (final uiLang in ['en', 'de', 'ar', 'uk']) {
          final title = pack.titleFor(uiLang);
          // Every composed title ends with the pack language's own
          // name and is not the bare English canonical form (except
          // in English itself, where composition reproduces it).
          expect(title.endsWith(i18n.languageName(pack.lang!)), isTrue,
              reason: '${pack.id} [$uiLang]: $title');
          if (pack.contentArea == 'adhkar' ||
              pack.contentArea == 'recipes') {
            expect(title, composed(pack, uiLang),
                reason: '${pack.id} [$uiLang]');
          }
        }
      }
      // Spot checks with fully known expectations.
      final quranUk = manifest.packById('quran.uk')!;
      expect(quranUk.titleFor('de'), 'Quran-Übersetzung — Українська');
      expect(quranUk.titleFor('ar'), 'ترجمة القرآن — Українська');
      final kidsBg = manifest.packById('kids.bg')!;
      expect(kidsBg.titleFor('de'), 'Kinderwortschatz — Български');
      final adhkarFa = manifest.packById('adhkar.fa')!;
      expect(adhkarFa.titleFor('de'), 'Adhkar (Bittgebete) — فارسی');
    });

    test('purity: no English canonical title leaks into another UI '
        'language where a verified translation exists', () {
      // For every translatable pack and every non-English language,
      // the resolved title must be the verified localized entry —
      // and must differ from the English canonical title. Proper-name
      // model packs are a documented exception (asserted separately
      // below so the exception stays explicit).
      //
      // One further coincidence is exposed, not hidden: in the 14 UI
      // languages whose shipped `packs.area.adhkar` label is the
      // proper term "Adhkar" itself (da, es, fi, fr, hr, it, nl, no,
      // pl, pt, ro, sv, sw, vi), the composed adhkar titles are
      // character-identical to the canonical English ones — because
      // "Adhkar" is the established word in those languages (the
      // app's own maintained i18n says so) and the language endonym
      // is a proper name. The test pins that exact coincidence set
      // (3 adhkar packs x 14 languages = 42): any growth or shrink
      // fails here by name, so the exception can never silently
      // spread to other packs or languages.
      final leaks = <String>[];
      final coincidences = <String>[];
      for (final pack in manifest.packs) {
        final translatable = pack.isLanguagePack ||
            _translatableBasePacks.contains(pack.id);
        if (!translatable) continue;
        for (final lang in i18n.languages) {
          if (lang == 'en' || lang == 'en-GB') continue;
          final resolved = pack.titleFor(lang);
          if (resolved != pack.titles[lang]) {
            leaks.add('${pack.id} [$lang]: $resolved');
          } else if (resolved == pack.title) {
            if (pack.contentArea == 'adhkar' &&
                i18n.resolve('packs.area.adhkar', lang) == 'Adhkar') {
              coincidences.add('${pack.id} [$lang]');
            } else {
              leaks.add('${pack.id} [$lang]: $resolved');
            }
          }
        }
      }
      if (leaks.isNotEmpty) {
        // ignore: avoid_print
        print('TITLE LEAKS (${leaks.length}): ${leaks.join(', ')}');
      }
      // ignore: avoid_print
      print('ADHKAR COINCIDENCES (${coincidences.length}): '
          '${coincidences.join(', ')}');
      expect(leaks, isEmpty,
          reason: 'English titles leaking into other UI languages: '
              '$leaks');
      expect(coincidences.length, 42,
          reason: 'the documented Adhkar proper-term coincidence set '
              'changed: $coincidences');
    });

    test('proper-name model packs keep their name in every language '
        '(documented exception)', () {
      for (final id in _properNamePacks) {
        final pack = manifest.packById(id)!;
        for (final lang in i18n.languages) {
          expect(pack.titleFor(lang), pack.title, reason: '$id [$lang]');
        }
      }
    });
  });

  testWidgets('widget: a pack card in a German UI shows the German '
      'title, not the English canonical one', (tester) async {
    final manifest = PackManifest.parse(
      File('assets/data/liveflow_manifest.json').readAsStringSync(),
    );
    final i18n = LiveFlowI18n.fromJson(
      jsonDecode(File('assets/data/i18n.json').readAsStringSync())
          as Map<String, dynamic>,
    );
    final pack = manifest.packById('db.content')!;

    await tester.pumpWidget(
      MaterialApp(
        home: I18nScope(
          i18n: i18n,
          lang: 'de',
          child: Builder(
            builder: (context) => Scaffold(
              body: ListTile(title: Text(pack.titleFor(context.lang))),
            ),
          ),
        ),
      ),
    );

    expect(find.text('LiveFlow-Inhaltsdatenbanken'), findsOneWidget);
    expect(find.text('LiveFlow content databases'), findsNothing);
  });
}
