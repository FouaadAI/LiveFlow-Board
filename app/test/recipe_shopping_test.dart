import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/recipe_scaling.dart';
import 'package:liveflow/core/services/recipe_shopping.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Change-set 7: recipe → shopping list transfer. The target is the
/// app's one shopping list (`lists_items`, `list_type = 'shopping'` —
/// the same model the voice `lists_add` intent writes).
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_shopping_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<Map<String, Map<String, Object?>>> openShoppingByTitle() async {
    final rows = await db.listOpenShoppingItems();
    return {for (final row in rows) (row['title'] as String): row};
  }

  test('transfers scaled ingredients; duplicates in one recipe merge', () async {
    // The detail sheet hands over scaleIngredients() output — here a
    // 2x scaling of a 250 g flour base, like the servings stepper does.
    final scaled = scaleIngredients([
      {'name': 'Flour', 'amount': 250, 'unit': 'g'},
      {'name': 'Flour', 'amount': 125, 'unit': 'g'},
      {'name': 'Eggs', 'amount': 3, 'unit': ''},
      {'name': 'Salt', 'amount': null, 'unit': 'pinch'},
      {'name': 'Salt'},
      'Fresh basil',
      {'optional': true},
      {'name': 'Milk', 'amount': 0.5, 'unit': 'l'},
    ], 2.0);

    final result = await addRecipeIngredientsToShoppingList(
      db,
      scaled,
      langCode: 'de',
    );
    expect(result.added, 5);
    expect(result.merged, 2);
    expect(result.skipped, 1);
    expect(result.total, 7);

    final byTitle = await openShoppingByTitle();
    expect(byTitle.keys.toSet(), {'Flour', 'Eggs', 'Salt', 'Fresh basil', 'Milk'});
    // 250*2 + 125*2 = 750, summed into ONE row (never overwritten).
    expect(byTitle['Flour']!['quantity'], '750 g');
    expect(byTitle['Eggs']!['quantity'], '6');
    expect(byTitle['Salt']!['quantity'], isNull);
    expect(byTitle['Milk']!['quantity'], '1 l');
    for (final row in byTitle.values) {
      expect(row['list_type'], 'shopping');
      expect(row['is_done'], 0);
      expect(row['lang_code'], 'de');
    }
  });

  test('merges into existing open items; unit mismatch and done items do not merge',
      () async {
    await db.addTask(title: 'Sugar', listType: 'shopping', quantity: '200 g');
    await db.addTask(title: 'Flour', listType: 'shopping', quantity: '1 kg');
    final butterId =
        await db.addTask(title: 'Butter', listType: 'shopping', quantity: '100 g');
    await db.setTaskDone(butterId, true);

    final result = await addRecipeIngredientsToShoppingList(
      db,
      [
        {'name': 'sugar', 'amount': 100, 'unit': 'g'},
        {'name': 'Flour', 'amount': 500, 'unit': 'g'},
        {'name': 'Butter', 'amount': 50, 'unit': 'g'},
      ],
      langCode: 'en',
    );
    // Sugar merged (case-insensitive title, same unit); Flour in grams
    // does NOT merge into the kilogram row (no silent unit conversion);
    // Butter is done, so it is not a merge target and gets a fresh row.
    expect(result.merged, 1);
    expect(result.added, 2);
    expect(result.skipped, 0);

    final rows = await db.listOpenShoppingItems();
    final sugars = rows.where((r) => (r['title'] as String).toLowerCase() == 'sugar');
    expect(sugars.single['quantity'], '300 g');
    final flours = rows.where((r) => r['title'] == 'Flour').toList();
    expect(flours.map((r) => r['quantity']), containsAll(['1 kg', '500 g']));
    expect(flours, hasLength(2));
    final butters = rows.where((r) => r['title'] == 'Butter');
    expect(butters.single['quantity'], '50 g');
  });

  test('string amounts and messy pack shapes stay lossless', () async {
    final result = await addRecipeIngredientsToShoppingList(
      db,
      [
        {'name': 'Rice', 'amount': '2', 'unit': 'cups'},
        {'item': 'Olive oil', 'amount': 1, 'unit': 'tbsp'},
        {'name': '  ', 'amount': 1, 'unit': 'x'},
      ],
      langCode: 'en',
    );
    expect(result.added, 3);
    final byTitle = await openShoppingByTitle();
    expect(byTitle['Rice']!['quantity'], '2 cups');
    expect(byTitle['Olive oil']!['quantity'], '1 tbsp');
    // A nameless map falls back to its display line, like the detail
    // sheet does — the position is not silently dropped.
    expect(byTitle['1 x'], isNotNull);
  });
}
