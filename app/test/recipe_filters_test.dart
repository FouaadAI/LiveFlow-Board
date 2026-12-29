import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Change-set 7: cuisine/category filters over the recipe stock.
///
/// Fixture stock (8 recipes, 3 languages) shaped like the shipped DB:
/// `cuisine` always filled, `category` a source-language folksonomy
/// that is NULL for some rows (id 8) — mirroring the measured stock
/// (cuisine 100% / 39 values; category 17.8% / 324 values).
Future<void> _createFixture(String dir, DatabaseFactory factory) async {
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
  await db.execute('''
    CREATE TABLE recipe_aliases (
      recipe_id INTEGER, alias_title TEXT, lang_code TEXT
    )
  ''');
  final rows = <Map<String, Object?>>[
    {'id': 1, 'title': 'Tomato Soup', 'cuisine': 'international', 'category': 'soup', 'lang_code': 'en'},
    {'id': 2, 'title': 'Pasta Alfredo', 'cuisine': 'italian', 'category': 'main', 'lang_code': 'en'},
    {'id': 3, 'title': 'Pizza Margherita', 'cuisine': 'italian', 'category': 'main', 'lang_code': 'en'},
    {'id': 4, 'title': 'Tiramisu', 'cuisine': 'italian', 'category': 'dessert', 'lang_code': 'en'},
    {'id': 5, 'title': 'Köfte', 'cuisine': 'turkish', 'category': 'Et Yemekleri', 'lang_code': 'tr'},
    {'id': 6, 'title': 'Mercimek Çorbası', 'cuisine': 'turkish', 'category': 'Çorba Tarifleri', 'lang_code': 'tr'},
    {'id': 7, 'title': 'Primi Speciale', 'cuisine': 'italian', 'category': 'Primi piatti', 'lang_code': 'it'},
    {'id': 8, 'title': 'Risotto', 'cuisine': 'italian', 'category': null, 'lang_code': 'it'},
  ];
  for (final row in rows) {
    await db.insert('recipes', {
      ...row,
      'summary': 'Summary ${row['id']}',
      'servings': 2,
      'ingredients_json': jsonEncode([
        {'name': 'Ingredient ${row['id']}', 'amount': 1},
      ]),
      'steps_json': jsonEncode(['Cook it']),
    });
    await db.insert('recipes_fts', {
      'title': row['title'],
      'summary': 'Summary ${row['id']}',
      'ingredients': 'Ingredient ${row['id']}',
      'recipe_id': row['id'],
    });
  }
  await db.insert('recipe_aliases', {
    'recipe_id': 2,
    'alias_title': 'Nudeln Alfredo',
    'lang_code': 'de',
  });
  await db.close();
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late ContentRepository repo;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_recipe_filters_');
    await _createFixture(temp.path, factory);
    repo = await ContentRepository.open(contentDir: temp.path, factory: factory);
  });

  tearDown(() async {
    await repo.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('facets', () {
    test('cuisines carry counts, most frequent first', () async {
      final facets = await repo.listRecipeCuisines();
      expect(
        facets.map((f) => (f.value, f.count)).toList(),
        [('italian', 5), ('turkish', 2), ('international', 1)],
      );
    });

    test('cuisines respect the language scope', () async {
      final facets = await repo.listRecipeCuisines(langCode: 'it');
      expect(facets.map((f) => (f.value, f.count)).toList(), [('italian', 2)]);
    });

    test('categories exclude NULL rows and respect scopes', () async {
      final all = await repo.listRecipeCategories();
      expect(all.first.value, 'main');
      expect(all.first.count, 2);
      expect(
        all.map((f) => f.value).toSet(),
        {'main', 'soup', 'dessert', 'Et Yemekleri', 'Çorba Tarifleri', 'Primi piatti'},
      );

      final italian = await repo.listRecipeCategories(cuisine: 'italian');
      expect(
        italian.map((f) => (f.value, f.count)).toList(),
        [('main', 2), ('Primi piatti', 1), ('dessert', 1)],
      );

      final turkish = await repo.listRecipeCategories(langCode: 'tr');
      expect(
        turkish.map((f) => f.value).toSet(),
        {'Et Yemekleri', 'Çorba Tarifleri'},
      );
    });
  });

  group('filtered search and count', () {
    test('cuisine filter alone (browsing) with paging', () async {
      expect(await repo.countRecipes('', cuisine: 'italian'), 5);
      final page1 = await repo.searchRecipes('', cuisine: 'italian', limit: 2);
      expect(page1.map((r) => r.id), [2, 3]);
      final page2 =
          await repo.searchRecipes('', cuisine: 'italian', limit: 2, offset: 2);
      expect(page2.map((r) => r.id), [4, 7]);
      final page3 =
          await repo.searchRecipes('', cuisine: 'italian', limit: 2, offset: 4);
      expect(page3.map((r) => r.id), [8]);
    });

    test('category filter alone; NULL-category recipes never match', () async {
      expect(await repo.countRecipes('', category: 'main'), 2);
      final mains = await repo.searchRecipes('', category: 'main');
      expect(mains.map((r) => r.id), [2, 3]);
      final italianCategories =
          await repo.searchRecipes('', cuisine: 'italian', category: 'Primi piatti');
      expect(italianCategories.map((r) => r.id), [7]);
    });

    test('query + cuisine combined over the FTS path', () async {
      final hit = await repo.searchRecipes('Pizza', cuisine: 'italian');
      expect(hit.map((r) => r.id), [3]);
      expect(await repo.searchRecipes('Pizza', cuisine: 'turkish'), isEmpty);
      expect(await repo.countRecipes('Pizza', cuisine: 'turkish'), 0);
      expect(await repo.searchRecipes('Pizza', category: 'dessert'), isEmpty);
      expect(await repo.countRecipes('Pizza', category: 'main'), 1);
    });

    test('query + language + cuisine + category combined', () async {
      final it = await repo.searchRecipes(
        '',
        langCode: 'it',
        cuisine: 'italian',
        category: 'Primi piatti',
      );
      expect(it.map((r) => r.id), [7]);
      expect(
        await repo.countRecipes('', langCode: 'it', category: 'main'),
        0,
        reason: 'the Italian corpus has no "main" category rows',
      );
      final tr = await repo.searchRecipes('Çorbası', langCode: 'tr');
      expect(tr.map((r) => r.id), [6]);
    });

    test('alias hits respect the cuisine filter', () async {
      // "Nudeln Alfredo" exists ONLY as an alias of recipe 2 (italian).
      final unfiltered = await repo.searchRecipes('Nudeln');
      expect(unfiltered.map((r) => r.id), [2]);
      expect(await repo.countRecipes('Nudeln'), 1);

      final italian = await repo.searchRecipes('Nudeln', cuisine: 'italian');
      expect(italian.map((r) => r.id), [2]);

      expect(await repo.searchRecipes('Nudeln', cuisine: 'turkish'), isEmpty);
      expect(await repo.countRecipes('Nudeln', cuisine: 'turkish'), 0);
      expect(await repo.countRecipes('Nudeln', category: 'dessert'), 0);
    });
  });
}
