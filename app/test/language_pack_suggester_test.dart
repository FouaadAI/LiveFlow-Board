import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/update/language_pack_suggester.dart';

Pack _langPack(String area, String lang, {int sizeBytes = 1024}) {
  return Pack.fromJson({
    'id': '$area.$lang',
    'type': 'database',
    'channel': 'databases',
    'version': '1.0.0',
    'title': '$area $lang',
    'size_bytes': sizeBytes,
    'min_free_storage_mb': 1,
    'min_free_ram_mb': 0,
    'lang': lang,
    'content_area': area,
  });
}

List<Pack> _packsFor(String area, List<String> langs) =>
    [for (final lang in langs) _langPack(area, lang)];

void main() {
  const suggester = LanguagePackSuggester();

  LangSuggestionInput input({
    required String appLang,
    String? systemLang,
    Set<String> installed = const {},
    required List<Pack> packs,
    double freeStorageMb = 100000,
  }) {
    return LangSuggestionInput(
      appLang: appLang,
      systemLang: systemLang,
      installedPackIds: installed,
      availablePacks: packs,
      freeStorageMb: freeStorageMb,
    );
  }

  List<String> ids(List<LangSuggestion> s) => [for (final e in s) e.pack.id];
  List<SuggestionReason> reasons(List<LangSuggestion> s) =>
      [for (final e in s) e.reason];

  test('case 1: app ar + system de -> ar, de, en for recipes (no sacred)',
      () {
    final result = suggester.suggest(input(
      appLang: 'ar',
      systemLang: 'de',
      packs: _packsFor('recipes', ['ar', 'de', 'en', 'fa']),
    ));
    expect(ids(result['recipes']!), ['recipes.ar', 'recipes.de', 'recipes.en']);
    expect(reasons(result['recipes']!), [
      SuggestionReason.chosenLanguage,
      SuggestionReason.systemLanguage,
      SuggestionReason.referenceEn,
    ]);
  });

  test('case 2: app ar in the quran area gets no arabic companion (is primary)',
      () {
    final result = suggester.suggest(input(
      appLang: 'ar',
      systemLang: 'de',
      packs: _packsFor('quran', ['ar', 'de', 'en']),
    ));
    expect(ids(result['quran']!), ['quran.ar', 'quran.de', 'quran.en']);
    expect(reasons(result['quran']!), [
      SuggestionReason.chosenLanguage,
      SuggestionReason.systemLanguage,
      SuggestionReason.referenceEn,
    ]);
  });

  test('case 3: sacred areas add arabic as companion within the cap', () {
    final result = suggester.suggest(input(
      appLang: 'fa',
      systemLang: 'fa',
      packs: _packsFor('quran', ['fa', 'en', 'ar']),
    ));
    expect(ids(result['quran']!), ['quran.fa', 'quran.en', 'quran.ar']);
    expect(reasons(result['quran']!), [
      SuggestionReason.chosenLanguage,
      SuggestionReason.referenceEn,
      SuggestionReason.sacredAr,
    ]);
  });

  test('case 4: exact regional variant wins and suppresses the en reference',
      () {
    final result = suggester.suggest(input(
      appLang: 'en-GB',
      packs: _packsFor('kids', ['en', 'en-gb', 'de']),
    ));
    expect(ids(result['kids']!), ['kids.en-gb']);
    expect(reasons(result['kids']!), [SuggestionReason.chosenLanguage]);
  });

  test('case 5: installed packs are never suggested again', () {
    final result = suggester.suggest(input(
      appLang: 'de',
      installed: {'recipes.de'},
      packs: _packsFor('recipes', ['de', 'en', 'ar']),
    ));
    expect(ids(result['recipes']!), ['recipes.en']);
  });

  test('case 6: no pack for the app language -> companions only, no crash',
      () {
    final result = suggester.suggest(input(
      appLang: 'ko',
      packs: _packsFor('adhkar', ['de', 'en', 'ar']),
    ));
    expect(ids(result['adhkar']!), ['adhkar.en', 'adhkar.ar']);
    expect(reasons(result['adhkar']!), [
      SuggestionReason.referenceEn,
      SuggestionReason.sacredAr,
    ]);
  });

  test('case 7: the per-area cap of 3 is never exceeded', () {
    final result = suggester.suggest(input(
      appLang: 'fa',
      systemLang: 'de',
      packs: _packsFor('quran', ['fa', 'de', 'en', 'ar']),
    ));
    expect(result['quran']!, hasLength(LanguagePackSuggester.maxPerArea));
    expect(ids(result['quran']!), ['quran.fa', 'quran.de', 'quran.en']);
  });

  test('non-language packs are ignored entirely', () {
    final plain = Pack.fromJson({
      'id': 'db.content',
      'type': 'database',
      'channel': 'databases',
      'version': '1.0.0',
      'title': 'base',
      'size_bytes': 1,
      'min_free_storage_mb': 0,
      'min_free_ram_mb': 0,
    });
    final result = suggester.suggest(input(
      appLang: 'de',
      packs: [plain, ..._packsFor('recipes', ['de'])],
    ));
    expect(result.keys, ['recipes']);
  });

  group('assessBulk', () {
    test('small selection does not warn', () {
      final packs = _packsFor('quran', ['de', 'en']);
      final a = suggester.assessBulk(packs, freeStorageMb: 100000);
      expect(a.warn, isFalse);
      expect(a.totalBytes, 2048);
    });

    test('more than 1 GiB warns via the absolute threshold', () {
      final packs = [
        _langPack('recipes', 'de', sizeBytes: 700 * 1024 * 1024),
        _langPack('recipes', 'ar', sizeBytes: 700 * 1024 * 1024),
      ];
      final a = suggester.assessBulk(packs, freeStorageMb: 1000000);
      expect(a.exceedsAbsolute, isTrue);
      expect(a.warn, isTrue);
    });

    test('more than 25% of free storage warns via the fraction', () {
      final packs = [
        _langPack('recipes', 'de', sizeBytes: 300 * 1024 * 1024),
      ];
      final a = suggester.assessBulk(packs, freeStorageMb: 1000);
      expect(a.exceedsAbsolute, isFalse);
      expect(a.exceedsFreeFraction, isTrue);
      expect(a.warn, isTrue);
    });
  });
}
