import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _open(String path, DatabaseFactory factory) {
  Directory(p.dirname(path)).createSync(recursive: true);
  return factory.openDatabase(
    path,
    options: OpenDatabaseOptions(singleInstance: false),
  );
}

const _recipesDdl = '''
  CREATE TABLE recipes (
    id INTEGER PRIMARY KEY, title TEXT, summary TEXT, cuisine TEXT, category TEXT,
    prep_minutes INTEGER, cook_minutes INTEGER, servings INTEGER, difficulty TEXT,
    lang_code TEXT, ingredients_json TEXT, steps_json TEXT, nutrition_json TEXT,
    source_name TEXT
  )
''';

Future<void> _insertRecipe(Database db, int id, String title, String lang) {
  return db.insert('recipes', {
    'id': id,
    'title': title,
    'summary': 'summary $id',
    'lang_code': lang,
    'ingredients_json': jsonEncode([
      {'name': 'Zutat', 'amount': 1},
    ]),
    'steps_json': jsonEncode(['Schritt']),
  });
}

Future<void> _buildBase(String dir, DatabaseFactory factory,
    {bool withFts = true}) async {
  final recipes = await _open(p.join(dir, 'recipes.db'), factory);
  await recipes.execute(_recipesDdl);
  await _insertRecipe(recipes, 1, 'Linsensuppe', 'de');
  await _insertRecipe(recipes, 2, 'Chicken Soup', 'en');
  await _insertRecipe(recipes, 3, 'Mercimek Çorbası', 'tr');
  if (withFts) {
    await recipes.execute('''
      CREATE VIRTUAL TABLE recipes_fts USING fts5(
        recipe_id UNINDEXED, title, summary, ingredients_text, lang_code UNINDEXED
      )
    ''');
    for (final row in [
      [1, 'Linsensuppe', 'summary 1', 'Linsen', 'de'],
      [2, 'Chicken Soup', 'summary 2', 'Chicken', 'en'],
      [3, 'Mercimek Çorbası', 'summary 3', 'Mercimek', 'tr'],
    ]) {
      await recipes.insert('recipes_fts', {
        'recipe_id': row[0],
        'title': row[1],
        'summary': row[2],
        'ingredients_text': row[3],
        'lang_code': row[4],
      });
    }
    await recipes.execute('''
      CREATE TABLE recipe_aliases (
        id INTEGER PRIMARY KEY, recipe_id INTEGER, lang_code TEXT, alias_title TEXT
      )
    ''');
    await recipes.insert('recipe_aliases', {
      'id': 1,
      'recipe_id': 2,
      'lang_code': 'ar',
      'alias_title': 'شوربة الدجاج',
    });
    await recipes.insert('recipe_aliases', {
      'id': 2,
      'recipe_id': 1,
      'lang_code': 'de',
      'alias_title': 'Omas Suppe',
    });
  }
  await recipes.close();

  final sacred = await _open(p.join(dir, 'sacred_islam.db'), factory);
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
      id INTEGER PRIMARY KEY AUTOINCREMENT, ayah_key TEXT NOT NULL,
      lang_code TEXT NOT NULL, translator_name TEXT NOT NULL,
      text_translated TEXT NOT NULL,
      kind TEXT NOT NULL DEFAULT 'translation'
        CHECK(kind IN ('translation','transliteration')),
      UNIQUE(ayah_key, lang_code, translator_name, kind)
    )
  ''');
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255',
    'lang_code': 'de',
    'translator_name': 'Fixture',
    'text_translated': 'Deutscher Text',
    'kind': 'translation',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255',
    'lang_code': 'de',
    'translator_name': 'Fixture',
    'text_translated': 'Transliteration DE',
    'kind': 'transliteration',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255',
    'lang_code': 'en',
    'translator_name': 'Fixture',
    'text_translated': 'English text',
    'kind': 'translation',
  });
  await sacred.insert('quran_translations', {
    'ayah_key': '2:255',
    'lang_code': 'fa',
    'translator_name': 'Fixture',
    'text_translated': 'Base Persian text',
    'kind': 'translation',
  });
  await sacred.execute(
      'CREATE TABLE adhkar_categories (id INTEGER PRIMARY KEY, slug TEXT)');
  await sacred.execute('''
    CREATE TABLE adhkar_items (
      id INTEGER PRIMARY KEY, category_id INTEGER, sort_order INTEGER, text_ar TEXT,
      transliteration TEXT, translations_json TEXT, reference_source TEXT, repeat_count INTEGER
    )
  ''');
  await sacred.insert('adhkar_categories', {'id': 1, 'slug': 'morning'});
  await sacred.insert('adhkar_items', {
    'id': 1,
    'category_id': 1,
    'sort_order': 1,
    'text_ar': 'سبحان الله',
    'transliteration': 'SubhanAllah',
    'translations_json': jsonEncode({'de': null, 'en': null}),
    'reference_source': 'Fixture',
    'repeat_count': 33,
  });
  await sacred.execute('''
    CREATE TABLE quran_audio_segments (
      reciter_id TEXT, ayah_key TEXT, file_rel_path TEXT, start_ms INTEGER, end_ms INTEGER
    )
  ''');
  await sacred.close();

  final kids = await _open(p.join(dir, 'kids_learn.db'), factory);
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
    'word': 'apple',
  });
  await kids.insert('kids_vocabulary', {
    'id': 2, 'concept_key': 'apple', 'category': 'fruit', 'lang_code': 'de',
    'word': 'Apfel',
  });
  await kids.close();
}

Future<void> _buildLangPacks(String dir, DatabaseFactory factory) async {
  final langDir = p.join(dir, 'lang');

  final quranId = await _open(p.join(langDir, 'quran.id.db'), factory);
  await quranId.execute('''
    CREATE TABLE quran_translations (
      id INTEGER PRIMARY KEY AUTOINCREMENT, ayah_key TEXT NOT NULL,
      lang_code TEXT NOT NULL, translator_name TEXT NOT NULL,
      text_translated TEXT NOT NULL,
      kind TEXT NOT NULL DEFAULT 'translation'
        CHECK(kind IN ('translation','transliteration')),
      UNIQUE(ayah_key, lang_code, translator_name, kind)
    )
  ''');
  await quranId.insert('quran_translations', {
    'ayah_key': '2:255',
    'lang_code': 'id',
    'translator_name': 'Kemenag',
    'text_translated': 'Teks Indonesia',
    'kind': 'translation',
  });
  await quranId.close();

  final quranFa = await _open(p.join(langDir, 'quran.fa.db'), factory);
  await quranFa.execute('''
    CREATE TABLE quran_translations (
      id INTEGER PRIMARY KEY AUTOINCREMENT, ayah_key TEXT NOT NULL,
      lang_code TEXT NOT NULL, translator_name TEXT NOT NULL,
      text_translated TEXT NOT NULL,
      kind TEXT NOT NULL DEFAULT 'translation'
        CHECK(kind IN ('translation','transliteration')),
      UNIQUE(ayah_key, lang_code, translator_name, kind)
    )
  ''');
  await quranFa.insert('quran_translations', {
    'ayah_key': '2:255',
    'lang_code': 'fa',
    'translator_name': 'Ansarian',
    'text_translated': 'Pack Persian text',
    'kind': 'translation',
  });
  await quranFa.close();

  final recipesTr = await _open(p.join(langDir, 'recipes.tr.db'), factory);
  await recipesTr.execute(_recipesDdl);
  await _insertRecipe(recipesTr, 101, 'Paket Çorbası', 'tr');
  await recipesTr.execute('''
    CREATE VIRTUAL TABLE recipes_fts USING fts5(
      recipe_id UNINDEXED, title, summary, ingredients_text, lang_code UNINDEXED
    )
  ''');
  await recipesTr.insert('recipes_fts', {
    'recipe_id': 101,
    'title': 'Paket Çorbası',
    'summary': 'summary 101',
    'ingredients_text': 'Mercimek',
    'lang_code': 'tr',
  });
  await recipesTr.close();

  final kidsFa = await _open(p.join(langDir, 'kids.fa.db'), factory);
  await kidsFa.execute('''
    CREATE TABLE kids_vocabulary (
      id INTEGER PRIMARY KEY, concept_key TEXT, category TEXT, lang_code TEXT, word TEXT,
      article TEXT, syllabified TEXT, tts_text TEXT, emoji_char TEXT
    )
  ''');
  await kidsFa.insert('kids_vocabulary', {
    'id': 1, 'concept_key': 'apple', 'category': 'fruit', 'lang_code': 'fa',
    'word': 'سیب',
  });
  await kidsFa.close();

  final adhkarEn = await _open(p.join(langDir, 'adhkar.en.db'), factory);
  await adhkarEn.execute('''
    CREATE TABLE adhkar_translations (
      item_id INTEGER PRIMARY KEY, lang_code TEXT NOT NULL,
      text TEXT, transliteration TEXT
    )
  ''');
  await adhkarEn.execute('''
    CREATE TABLE adhkar_category_titles (
      category_id INTEGER PRIMARY KEY, lang_code TEXT NOT NULL, title TEXT
    )
  ''');
  await adhkarEn.insert('adhkar_translations', {
    'item_id': 1,
    'lang_code': 'en',
    'text': 'Glory be to Allah',
    'transliteration': null,
  });
  await adhkarEn.close();
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late String contentDir;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_langpacks_');
    contentDir = p.join(temp.path, 'databases');
  });

  tearDown(() async {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<ContentRepository> openRepo() async {
    await _buildBase(contentDir, factory);
    await _buildLangPacks(contentDir, factory);
    return ContentRepository.open(contentDir: contentDir, factory: factory);
  }

  test('language-pack databases are discovered and listed', () async {
    final repo = await openRepo();
    expect(repo.installedLangDatabases, {
      'quran.id',
      'quran.fa',
      'recipes.tr',
      'kids.fa',
      'adhkar.en',
    });
    expect(repo.availableDatabases, contains('lang/quran.id.db'));
    await repo.close();
  });

  group('recipe language filter (base stock, Python parity)', () {
    test('empty query is filtered by lang_code', () async {
      final repo = await openRepo();
      final de = await repo.searchRecipes('', langCode: 'de');
      expect(de.map((r) => r.id), [1]);
      expect(await repo.countRecipes('', langCode: 'de'), 1);
      expect(await repo.countRecipes(''), 3);
      await repo.close();
    });

    test('FTS search respects the language filter', () async {
      final repo = await openRepo();
      expect(await repo.searchRecipes('Soup', langCode: 'de'), isEmpty);
      expect(
        (await repo.searchRecipes('Soup')).map((r) => r.id),
        [2],
      );
      expect(await repo.countRecipes('Soup', langCode: 'en'), 1);
      await repo.close();
    });

    test('getRecipe resolves inside the filtered stock only', () async {
      final repo = await openRepo();
      expect(await repo.getRecipe(2, langCode: 'de'), isNull);
      expect((await repo.getRecipe(2, langCode: 'en'))!.summary.id, 2);
      await repo.close();
    });

    test('alias titles find recipes the FTS index does not carry', () async {
      final repo = await openRepo();
      final viaAlias = await repo.searchRecipes('شوربة الدجاج');
      expect(viaAlias.map((r) => r.id), [2]);
      expect(await repo.countRecipes('شوربة الدجاج'), 1);
      // The alias join honours the language filter: recipe 2 is English.
      expect(
          await repo.searchRecipes('شوربة الدجاج', langCode: 'de'), isEmpty);
      await repo.close();
    });

    test('an installed recipes.<lang> pack wins over the base stock',
        () async {
      final repo = await openRepo();
      final tr = await repo.searchRecipes('', langCode: 'tr');
      expect(tr.map((r) => r.id), [101],
          reason: 'the pack holds its own ids; base recipe 3 must not leak');
      expect(await repo.countRecipes('', langCode: 'tr'), 1);
      expect((await repo.getRecipe(101, langCode: 'tr'))!.summary.id, 101);
      expect(await repo.getRecipe(3, langCode: 'tr'), isNull);
      await repo.close();
    });
  });

  group('LIKE fallback path (no FTS table)', () {
    test('language filter applies to LIKE and empty paths too', () async {
      await _buildBase(contentDir, factory, withFts: false);
      final repo =
          await ContentRepository.open(contentDir: contentDir, factory: factory);
      final de = await repo.searchRecipes('Suppe', langCode: 'de');
      expect(de.map((r) => r.id), [1]);
      expect(await repo.searchRecipes('Soup', langCode: 'de'), isEmpty);
      expect(await repo.countRecipes('Suppe', langCode: 'de'), 1);
      expect(
        (await repo.searchRecipes('', langCode: 'en')).map((r) => r.id),
        [2],
      );
      await repo.close();
    });
  });

  group('quran translations: kind filter, pack routing, honest fallback', () {
    test('transliteration rows never win over translations', () async {
      final repo = await openRepo();
      final de = await repo.getTranslation('2:255', 'de');
      expect(de!.text, 'Deutscher Text');
      expect(de.isFallback, isFalse);
      await repo.close();
    });

    test('an installed quran.<lang> pack serves its language', () async {
      final repo = await openRepo();
      final id = await repo.getTranslation('2:255', 'id');
      expect(id!.text, 'Teks Indonesia');
      expect(id.actualLang, 'id');
      expect(id.isFallback, isFalse);
      await repo.close();
    });

    test('the language pack wins over the base database', () async {
      final repo = await openRepo();
      final fa = await repo.getTranslation('2:255', 'fa');
      expect(fa!.text, 'Pack Persian text');
      await repo.close();
    });

    test('english fallback is labelled as a fallback', () async {
      final repo = await openRepo();
      final fr = await repo.getTranslation('2:255', 'fr');
      expect(fr!.text, 'English text');
      expect(fr.actualLang, 'en');
      expect(fr.isFallback, isTrue);
      await repo.close();
    });
  });

  group('kids languages come from the databases, not a hardcoded list', () {
    test('availableKidsLanguages includes pack languages, preferred first',
        () async {
      final repo = await openRepo();
      final langs = await repo.availableKidsLanguages(preferredLang: 'fa');
      expect(langs.first, 'fa');
      expect(langs, containsAll(['en', 'de', 'fa']));
      await repo.close();
    });

    test('kids words route to the installed pack database', () async {
      final repo = await openRepo();
      final fa = await repo.searchKidsWords('fa');
      expect(fa.map((w) => w.word), ['سیب']);
      await repo.close();
    });
  });

  group('adhkar language-pack overlay', () {
    test('listAdhkar overlays pack translations for the language', () async {
      final repo = await openRepo();
      final en = await repo.listAdhkar(langCode: 'en');
      expect(en.single.translations['en'], 'Glory be to Allah');
      final plain = await repo.listAdhkar();
      expect(plain.single.translations['en'], isNull,
          reason: 'without a language request the base JSON stays untouched');
      await repo.close();
    });
  });
}
