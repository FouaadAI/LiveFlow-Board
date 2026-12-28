import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _createContentDatabases(String dir, DatabaseFactory factory) async {
  Directory(dir).createSync(recursive: true);

  final recipes = await factory.openDatabase(
    p.join(dir, 'recipes.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await recipes.execute('''
    CREATE TABLE recipes (
      id INTEGER PRIMARY KEY, title TEXT, summary TEXT, cuisine TEXT, category TEXT,
      prep_minutes INTEGER, cook_minutes INTEGER, servings INTEGER, difficulty TEXT,
      lang_code TEXT, ingredients_json TEXT, steps_json TEXT, nutrition_json TEXT, source_name TEXT
    )
  ''');
  await recipes.insert('recipes', {
    'id': 1,
    'title': 'Linsensuppe',
    'summary': 'Wärmende Suppe',
    'cuisine': 'deutsch',
    'category': 'suppe',
    'prep_minutes': 10,
    'cook_minutes': 30,
    'servings': 4,
    'difficulty': 'easy',
    'lang_code': 'de',
    'ingredients_json': jsonEncode([
      {'name': 'Linsen', 'amount': 250, 'unit': 'g'},
      {'name': 'Karotten', 'amount': 2, 'unit': 'pc'},
    ]),
    'steps_json': jsonEncode(['Zwiebeln anbraten', 'Alles kochen']),
    'nutrition_json': jsonEncode({'kcal': 320}),
    'source_name': 'Oma',
  });
  await recipes.insert('recipes', {
    'id': 2,
    'title': 'Chicken Soup',
    'summary': 'Comfort food',
    'lang_code': 'en',
    'ingredients_json': 'not-json',
  });
  await recipes.close();

  final sacred = await factory.openDatabase(
    p.join(dir, 'sacred_islam.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await sacred.execute('''
    CREATE TABLE surahs (
      surah_number INTEGER PRIMARY KEY, name_ar TEXT, name_simple TEXT,
      revelation_place TEXT, ayah_count INTEGER, start_page INTEGER
    )
  ''');
  await sacred.execute('''
    CREATE TABLE quran_ayahs (
      id INTEGER PRIMARY KEY, surah_number INTEGER, ayah_number INTEGER, ayah_key TEXT,
      text_uthmani TEXT, text_simple TEXT, page_number INTEGER, juz_number INTEGER
    )
  ''');
  await sacred.execute('''
    CREATE TABLE quran_translations (
      ayah_key TEXT, lang_code TEXT, text_translated TEXT
    )
  ''');
  await sacred.execute('''
    CREATE TABLE adhkar_categories (id INTEGER PRIMARY KEY, slug TEXT)
  ''');
  await sacred.execute('''
    CREATE TABLE adhkar_items (
      id INTEGER PRIMARY KEY, category_id INTEGER, sort_order INTEGER, text_ar TEXT,
      transliteration TEXT, translations_json TEXT, reference_source TEXT, repeat_count INTEGER
    )
  ''');
  await sacred.execute('''
    CREATE TABLE quran_audio_segments (
      reciter_id TEXT, ayah_key TEXT, file_rel_path TEXT, start_ms INTEGER, end_ms INTEGER
    )
  ''');
  await sacred.insert('surahs', {
    'surah_number': 2, 'name_ar': 'البقرة', 'name_simple': 'Al-Baqara',
    'revelation_place': 'madinah', 'ayah_count': 286, 'start_page': 2,
  });
  await sacred.insert('surahs', {
    'surah_number': 1, 'name_ar': 'الفاتحة', 'name_simple': 'Al-Fatiha',
    'revelation_place': 'makkah', 'ayah_count': 7, 'start_page': 1,
  });
  await sacred.insert('quran_ayahs', {
    'id': 1, 'surah_number': 2, 'ayah_number': 255, 'ayah_key': '2:255',
    'text_uthmani': 'اللَّهُ لَا إِلَٰهَ إِلَّا هُوَ', 'text_simple': 'Allahu la ilaha illa huwa',
    'page_number': 42, 'juz_number': 3,
  });
  await sacred.insert('quran_ayahs', {
    'id': 2, 'surah_number': 2, 'ayah_number': 1, 'ayah_key': '2:1',
    'text_uthmani': 'الم', 'text_simple': 'Alif Lam Mim', 'page_number': 2, 'juz_number': 1,
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'de', 'text_translated': 'Allah – kein Gott außer Ihm',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255', 'lang_code': 'en', 'text_translated': 'Allah - there is no deity except Him',
  });
  await sacred.insert('adhkar_categories', {'id': 1, 'slug': 'morning'});
  await sacred.insert('adhkar_items', {
    'id': 1, 'category_id': 1, 'sort_order': 1, 'text_ar': 'سبحان الله',
    'transliteration': 'SubhanAllah', 'translations_json': jsonEncode({'de': 'Gepriesen sei Allah'}),
    'reference_source': 'Bukhari', 'repeat_count': 33,
  });
  await sacred.insert('quran_audio_segments', {
    'reciter_id': 'afasy', 'ayah_key': '2:255', 'file_rel_path': 'audio/002255.mp3',
    'start_ms': 0, 'end_ms': 5200,
  });
  await sacred.close();

  final kids = await factory.openDatabase(
    p.join(dir, 'kids_learn.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await kids.execute('''
    CREATE TABLE kids_vocabulary (
      id INTEGER PRIMARY KEY, concept_key TEXT, category TEXT, lang_code TEXT, word TEXT,
      article TEXT, syllabified TEXT, tts_text TEXT, emoji_char TEXT
    )
  ''');
  await kids.execute('''
    CREATE TABLE kids_alphabet (
      id INTEGER PRIMARY KEY, lang_code TEXT, letter TEXT, letter_order INTEGER,
      example_word TEXT, sound_value TEXT
    )
  ''');
  await kids.insert('kids_vocabulary', {
    'id': 1, 'concept_key': 'apple', 'category': 'fruit', 'lang_code': 'en',
    'word': 'apple', 'article': 'an', 'emoji_char': '🍎',
  });
  await kids.insert('kids_vocabulary', {
    'id': 2, 'concept_key': 'apple', 'category': 'fruit', 'lang_code': 'de',
    'word': 'Apfel', 'article': 'der', 'emoji_char': '🍎',
  });
  await kids.insert('kids_vocabulary', {
    'id': 3, 'concept_key': 'cat', 'category': 'animal', 'lang_code': 'en',
    'word': 'cat', 'article': 'a', 'emoji_char': '🐱',
  });
  await kids.insert('kids_alphabet', {
    'id': 1, 'lang_code': 'de', 'letter': 'A', 'letter_order': 1,
    'example_word': 'Apfel', 'sound_value': 'ah',
  });
  await kids.insert('kids_alphabet', {
    'id': 2, 'lang_code': 'de', 'letter': 'B', 'letter_order': 2, 'example_word': 'Ball',
  });
  await kids.close();
}

Future<void> _createSacredOnly(
  String dir,
  DatabaseFactory factory, {
  required bool withPrayerSettingsTable,
  bool withPrayerSettingsRow = false,
}) async {
  Directory(dir).createSync(recursive: true);
  final sacred = await factory.openDatabase(
    p.join(dir, 'sacred_islam.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await sacred.execute('''
    CREATE TABLE surahs (
      surah_number INTEGER PRIMARY KEY, name_ar TEXT, name_simple TEXT,
      revelation_place TEXT, ayah_count INTEGER, start_page INTEGER
    )
  ''');
  if (withPrayerSettingsTable) {
    await sacred.execute('''
      CREATE TABLE prayer_settings (
        id INTEGER PRIMARY KEY CHECK(id=1),
        latitude REAL, longitude REAL, city_name TEXT,
        method TEXT NOT NULL DEFAULT 'MWL',
        asr_juristic TEXT NOT NULL DEFAULT 'Standard',
        fajr_alert TEXT NOT NULL DEFAULT 'adhan',
        dhuhr_alert TEXT NOT NULL DEFAULT 'adhan',
        asr_alert TEXT NOT NULL DEFAULT 'adhan',
        maghrib_alert TEXT NOT NULL DEFAULT 'adhan',
        isha_alert TEXT NOT NULL DEFAULT 'adhan',
        selected_adhan TEXT NOT NULL DEFAULT 'adhan_makkah'
      )
    ''');
    if (withPrayerSettingsRow) {
      await sacred.insert('prayer_settings', {
        'id': 1,
        'latitude': 30.0444,
        'longitude': 31.2357,
        'city_name': 'Cairo',
        'method': 'Egypt',
        'asr_juristic': 'Hanafi',
        'fajr_alert': 'silent',
        'dhuhr_alert': 'adhan',
        'asr_alert': 'beep',
        'maghrib_alert': 'adhan',
        'isha_alert': 'silent',
        'selected_adhan': 'adhan_madinah',
      });
    }
  }
  await sacred.close();
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late String contentDir;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_content_');
    contentDir = p.join(temp.path, 'databases');
  });

  tearDown(() async {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('opens offline without content databases and returns empty results', () async {
    final repo = await ContentRepository.open(
      contentDir: p.join(temp.path, 'missing'),
      factory: factory,
    );
    expect(repo.hasRecipes, isFalse);
    expect(repo.hasSacred, isFalse);
    expect(repo.hasKids, isFalse);
    expect(repo.availableDatabases, isEmpty);
    expect(await repo.searchRecipes('suppe'), isEmpty);
    expect(await repo.getRecipe(1), isNull);
    expect(await repo.listSurahs(), isEmpty);
    expect(await repo.getAyahs(2), isEmpty);
    expect(await repo.getTranslation('2:255', 'de'), isNull);
    expect(await repo.listAdhkar(), isEmpty);
    expect(await repo.getAudioSegments('2:255'), isEmpty);
    expect(await repo.searchKidsWords('en'), isEmpty);
    expect(await repo.listAlphabet('de'), isEmpty);
    expect(await repo.kidsCategories('en'), isEmpty);
    expect(await repo.getPrayerSettings(), isNull);
    await repo.close();
  });

  test('getPrayerSettings returns all fields of the prayer_settings row', () async {
    await _createSacredOnly(
      contentDir,
      factory,
      withPrayerSettingsTable: true,
      withPrayerSettingsRow: true,
    );
    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    final settings = await repo.getPrayerSettings();
    expect(settings, isNotNull);
    expect(settings!.latitude, 30.0444);
    expect(settings.longitude, 31.2357);
    expect(settings.cityName, 'Cairo');
    expect(settings.method, 'Egypt');
    expect(settings.asrJuristic, 'Hanafi');
    expect(settings.fajrAlert, 'silent');
    expect(settings.dhuhrAlert, 'adhan');
    expect(settings.asrAlert, 'beep');
    expect(settings.maghribAlert, 'adhan');
    expect(settings.ishaAlert, 'silent');
    expect(settings.selectedAdhan, 'adhan_madinah');
    await repo.close();
  });

  test('getPrayerSettings returns null when the table is missing', () async {
    await _createSacredOnly(contentDir, factory, withPrayerSettingsTable: false);
    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    expect(repo.hasSacred, isTrue);
    expect(await repo.getPrayerSettings(), isNull);
    await repo.close();
  });

  test('getPrayerSettings returns null when the table has no row', () async {
    await _createSacredOnly(contentDir, factory, withPrayerSettingsTable: true);
    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    expect(await repo.getPrayerSettings(), isNull);
    await repo.close();
  });

  test('reads recipes, sacred content and kids content from the content DBs', () async {
    await _createContentDatabases(contentDir, factory);
    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    expect(repo.availableDatabases, ['recipes.db', 'sacred_islam.db', 'kids_learn.db']);

    final all = await repo.searchRecipes('');
    expect(all.map((r) => r.id), [1, 2]);
    final search = await repo.searchRecipes('Linsensuppe');
    expect(search.single.title, 'Linsensuppe');
    expect(search.single.cookMinutes, 30);
    expect(search.single.servings, 4);
    final english = await repo.searchRecipes('Chicken');
    expect(english.single.id, 2);

    final detail = await repo.getRecipe(1);
    expect(detail, isNotNull);
    expect(detail!.summary.title, 'Linsensuppe');
    expect(detail.ingredients, hasLength(2));
    expect(detail.steps, ['Zwiebeln anbraten', 'Alles kochen']);
    expect(detail.nutrition['kcal'], 320);
    expect(detail.sourceName, 'Oma');
    expect((await repo.getRecipe(2))!.ingredients, isEmpty);
    expect(await repo.getRecipe(999), isNull);

    final surahs = await repo.listSurahs();
    expect(surahs.map((s) => s.number), [1, 2]);
    expect(surahs.last.nameSimple, 'Al-Baqara');
    expect(surahs.last.ayahCount, 286);

    final ayahs = await repo.getAyahs(2);
    expect(ayahs.map((a) => a.ayahNumber), [1, 255]);
    expect(ayahs.last.ayahKey, '2:255');
    expect(ayahs.last.pageNumber, 42);
    expect((await repo.getAyahs(2, limit: 1, offset: 1)).single.ayahNumber, 255);

    final translationDe = await repo.getTranslation('2:255', 'de');
    expect(translationDe, isNotNull);
    expect(translationDe!.text, 'Allah – kein Gott außer Ihm');
    expect(translationDe.actualLang, 'de');
    expect(translationDe.isFallback, isFalse);
    final translationRegional = await repo.getTranslation('2:255', 'de-DE');
    expect(translationRegional!.text, 'Allah – kein Gott außer Ihm',
        reason: 'base language fallback');
    expect(translationRegional.isFallback, isFalse,
        reason: 'a regional variant of the requested language is no fallback');
    final translationFr = await repo.getTranslation('2:255', 'fr');
    expect(translationFr!.text, 'Allah - there is no deity except Him',
        reason: 'English fallback');
    expect(translationFr.actualLang, 'en');
    expect(translationFr.isFallback, isTrue,
        reason: 'the fallback must be labelled honestly, not hidden');
    expect(await repo.getTranslation('1:1', 'de'), isNull);

    final adhkar = await repo.listAdhkar();
    expect(adhkar.single.textAr, 'سبحان الله');
    expect(adhkar.single.categorySlug, 'morning');
    expect(adhkar.single.repeatCount, 33);
    expect(adhkar.single.translations['de'], 'Gepriesen sei Allah');

    final segments = await repo.getAudioSegments('2:255');
    expect(segments.single.reciterId, 'afasy');
    expect(segments.single.fileRelPath, 'audio/002255.mp3');
    expect(segments.single.endMs, 5200);

    final words = await repo.searchKidsWords('en');
    expect(words.map((w) => w.word), ['apple', 'cat']);
    expect(words.first.emojiChar, '🍎');
    final fruit = await repo.searchKidsWords('en', category: 'fruit');
    expect(fruit.single.word, 'apple');
    final german = await repo.searchKidsWords('de');
    expect(german.single.word, 'Apfel');
    expect(german.single.article, 'der');
    expect(await repo.listAlphabet('de'), hasLength(2));
    expect((await repo.listAlphabet('de')).first.exampleWord, 'Apfel');
    expect(await repo.kidsCategories('en'), ['animal', 'fruit']);

    await repo.close();
  });

  test('content databases are opened read-only and never modified by the app', () async {
    await _createContentDatabases(contentDir, factory);
    final before = {
      for (final name in ['recipes.db', 'sacred_islam.db', 'kids_learn.db'])
        name: File(p.join(contentDir, name)).readAsBytesSync(),
    };

    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    await repo.searchRecipes('Linsensuppe');
    await repo.getRecipe(1);
    await repo.listSurahs();
    await repo.searchKidsWords('en');
    await repo.close();

    for (final entry in before.entries) {
      final after = File(p.join(contentDir, entry.key)).readAsBytesSync();
      expect(after, entry.value, reason: '${entry.key} must be untouched (read-only + query_only)');
    }

    // A read-only handle refuses writes.
    final ro = await factory.openDatabase(
      p.join(contentDir, 'recipes.db'),
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    await expectLater(
      ro.insert('recipes', {'id': 99, 'title': 'Hack'}),
      throwsA(anything),
    );
    await ro.close();
  });

  test('tolerates corrupt JSON columns and missing optional DBs', () async {
    await _createContentDatabases(contentDir, factory);
    File(p.join(contentDir, 'kids_learn.db')).deleteSync();
    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    expect(repo.hasRecipes, isTrue);
    expect(repo.hasSacred, isTrue);
    expect(repo.hasKids, isFalse);
    expect(repo.availableDatabases, ['recipes.db', 'sacred_islam.db']);
    final broken = await repo.getRecipe(2);
    expect(broken!.ingredients, isEmpty);
    expect(broken.steps, isEmpty);
    expect(broken.nutrition, isEmpty);
    expect(await repo.searchKidsWords('en'), isEmpty);
    await repo.close();
  });

  test('recipe browsing and search are not capped at 25', () async {
    await _createManyRecipesDb(contentDir, factory);
    final repo = await ContentRepository.open(contentDir: contentDir, factory: factory);
    expect(repo.hasRecipes, isTrue);

    // The whole stock is counted, not one page.
    expect(await repo.countRecipes(''), 60);
    expect(await repo.countRecipes('Recipe'), 60);
    expect(await repo.countRecipes('Zimtstern'), 1);

    // Browsing pages through everything: 50 + 10, ids 1..60, no repeats.
    final page1 = await repo.searchRecipes('');
    expect(page1, hasLength(ContentRepository.recipePageSize));
    final page2 = await repo.searchRecipes('', offset: page1.length);
    expect(page2, hasLength(10));
    final browsedIds = [...page1, ...page2].map((r) => r.id).toList();
    expect(browsedIds.toSet(), hasLength(60));
    expect(browsedIds.reduce((a, b) => a > b ? a : b), 60);

    // A search term matching the whole stock also pages past the old
    // 25-row cap: hits ranked beyond 25 stay reachable.
    final found = <int>{};
    var offset = 0;
    while (true) {
      final page = await repo.searchRecipes('Recipe', offset: offset);
      if (page.isEmpty) break;
      found.addAll(page.map((r) => r.id));
      offset += page.length;
    }
    expect(found, hasLength(60));
    expect(found.contains(58), isTrue);

    // A unique hit far beyond the first 25 rows is found directly.
    final unique = await repo.searchRecipes('Zimtstern');
    expect(unique.single.id, 58);
    expect(unique.single.title, contains('Zimtstern'));

    await repo.close();
  });
}

/// 60 recipes (ids 1..60, every title contains "Recipe", #58 also carries
/// the unique token "Zimtstern"), plus the production-shaped FTS index.
Future<void> _createManyRecipesDb(String dir, DatabaseFactory factory) async {
  Directory(dir).createSync(recursive: true);
  final db = await factory.openDatabase(
    p.join(dir, 'recipes.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await db.execute('''
    CREATE TABLE recipes (
      id INTEGER PRIMARY KEY, title TEXT, summary TEXT, cuisine TEXT, category TEXT,
      prep_minutes INTEGER, cook_minutes INTEGER, servings INTEGER, difficulty TEXT,
      lang_code TEXT, ingredients_json TEXT, steps_json TEXT, nutrition_json TEXT, source_name TEXT
    )
  ''');
  await db.execute('''
    CREATE VIRTUAL TABLE recipes_fts USING fts5(
      title, summary, ingredients, recipe_id UNINDEXED
    )
  ''');
  for (var i = 1; i <= 60; i++) {
    final title = i == 58 ? 'Recipe 58 Zimtstern Deluxe' : 'Recipe $i';
    await db.insert('recipes', {
      'id': i,
      'title': title,
      'summary': 'Summary $i',
      'cuisine': 'test',
      'category': i.isEven ? 'hauptgericht' : 'suppe',
      'prep_minutes': 5,
      'cook_minutes': 15,
      'servings': 2,
      'difficulty': 'easy',
      'lang_code': 'en',
      'ingredients_json': jsonEncode([
        {'name': 'Ingredient $i', 'amount': 1},
      ]),
      'steps_json': jsonEncode(['Cook it']),
    });
    await db.insert('recipes_fts', {
      'title': title,
      'summary': 'Summary $i',
      'ingredients': 'Ingredient $i',
      'recipe_id': i,
    });
  }
  await db.close();
}
