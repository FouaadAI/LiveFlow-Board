import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/shopping_categories.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase 4: shopping-list supermarket categories — stored on the row,
/// grouped in supermarket walk order, uncategorized last, and never
/// auto-assigned.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_shopcat_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('category round-trips through addTask / updateListItem', () async {
    final id = await db.addTask(
      title: 'Milch',
      listType: 'shopping',
      category: 'dairy',
    );
    var items = await db.listListItems(listType: 'shopping');
    expect(items.single['category'], 'dairy');

    await db.updateListItem(id: id, title: 'Milch', category: 'drinks');
    items = await db.listListItems(listType: 'shopping');
    expect(items.single['category'], 'drinks');

    // No category given at creation stays uncategorized (null).
    await db.addTask(title: 'Brot', listType: 'shopping');
    items = await db.listListItems(listType: 'shopping');
    final bread = items.firstWhere((row) => row['title'] == 'Brot');
    expect(bread['category'], isNull);
  });

  test('grouping: walk order, unknown keys and nulls last, empties out',
      () {
    Map<String, Object?> row(String title, String? category) => {
          'title': title,
          'category': category,
        };
    final groups = groupShoppingItems([
      row('Cola', 'drinks'),
      row('Äpfel', 'produce'),
      row('Milch', 'dairy'),
      row('Seife', null),
      row('Mystery', 'not-a-category'),
      row('Brot', 'bakery'),
    ]);
    expect(groups.map((g) => g.category), [
      'produce',
      'bakery',
      'dairy',
      'drinks',
      null,
    ]);
    expect(groups.last.items.map((i) => i['title']), ['Seife', 'Mystery']);
    expect(groupShoppingItems(const []), isEmpty);
  });
}
