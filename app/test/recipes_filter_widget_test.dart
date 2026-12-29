import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:liveflow/features/recipes/recipes_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Change-set 7 widget test: the recipes screen's cuisine filter really
/// filters (chips → picker sheet → filtered list + count), and the
/// detail sheet's shopping-list button really writes the recipe's
/// ingredients into `lists_items`.
Future<void> _createFixture(Directory dataRoot) async {
  final dbDir = Directory(p.join(dataRoot.path, 'databases'))
    ..createSync(recursive: true);
  final db = await databaseFactoryFfi.openDatabase(
    p.join(dbDir.path, 'recipes.db'),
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
  final rows = <Map<String, Object?>>[
    {
      'id': 1, 'title': 'Pasta Alfredo', 'cuisine': 'italian',
      'category': 'main', 'lang_code': 'en',
      'ingredients': [
        {'name': 'Flour', 'amount': 500, 'unit': 'g'},
        {'name': 'Eggs', 'amount': 3, 'unit': ''},
      ],
    },
    {
      'id': 2, 'title': 'Tomato Soup', 'cuisine': 'international',
      'category': 'soup', 'lang_code': 'en',
      'ingredients': [
        {'name': 'Tomatoes', 'amount': 4, 'unit': ''},
      ],
    },
  ];
  for (final row in rows) {
    await db.insert('recipes', {
      'id': row['id'],
      'title': row['title'],
      'summary': 'Tasty',
      'cuisine': row['cuisine'],
      'category': row['category'],
      'servings': 2,
      'lang_code': row['lang_code'],
      'ingredients_json': jsonEncode(row['ingredients']),
      'steps_json': jsonEncode(['Cook it']),
    });
    await db.insert('recipes_fts', {
      'title': row['title'],
      'summary': 'Tasty',
      'ingredients': 'ingredients',
      'recipe_id': row['id'],
    });
  }
  await db.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;
  late AppServices services;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_recipes_widget_');
  });

  tearDown(() async {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<void> settleUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 100,
  }) async {
    for (var i = 0; i < maxRounds; i++) {
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> bootstrapAndPump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dataRoot = Directory(p.join(temp.path, 'data'));
    await tester.runAsync(() => _createFixture(dataRoot));
    services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: dataRoot.path,
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client: MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
        )))!;
    await tester.runAsync(() => services.settingsController.setLanguage('en'));
    addTearDown(() async {
      await tester.runAsync(() => services.shutdown());
    });

    // Mirror the production tree (app.dart): AppScope above MaterialApp,
    // I18nScope via the builder — modal sheets then see both scopes.
    await tester.pumpWidget(
      AppScope(
        services: services,
        settings: services.settings,
        child: MaterialApp(
          builder: (context, child) => I18nScope(
            i18n: services.i18n,
            lang: services.settings.lang,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const RecipesScreen(),
        ),
      ),
    );
    await settleUntil(
      tester,
      () => find.text('Pasta Alfredo').evaluate().isNotEmpty &&
          find.text('Tomato Soup').evaluate().isNotEmpty,
    );
  }

  testWidgets('cuisine chip filters the list; detail adds ingredients to the shopping list',
      (tester) async {
    await bootstrapAndPump(tester);
    expect(find.text('2 recipes'), findsOneWidget);

    // Open the cuisine picker and choose "Italian".
    await tester.tap(find.text('Cuisine: All'));
    await tester.pumpAndSettle();
    expect(find.text('International'), findsWidgets);
    await tester.tap(find.text('Italian'));
    await settleUntil(
      tester,
      () => find.text('Tomato Soup').evaluate().isEmpty,
    );
    expect(find.text('Pasta Alfredo'), findsOneWidget);
    expect(find.text('1 recipes'), findsOneWidget);

    // Open the recipe and put its ingredients on the shopping list.
    await tester.tap(find.text('Pasta Alfredo'));
    await settleUntil(
      tester,
      () => find.text('Add to shopping list').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Add to shopping list'));
    for (var i = 0; i < 100; i++) {
      final items =
          await tester.runAsync(() => services.db.listOpenShoppingItems());
      if ((items?.length ?? 0) == 2) break;
      await tester.pump(const Duration(milliseconds: 120));
    }

    final items = await tester.runAsync(() => services.db.listOpenShoppingItems());
    final byTitle = {for (final row in items!) (row['title'] as String): row};
    expect(byTitle['Flour']!['quantity'], '500 g');
    expect(byTitle['Eggs']!['quantity'], '3');
    await settleUntil(
      tester,
      () => find
          .textContaining('2 ingredients put on the shopping list')
          .evaluate()
          .isNotEmpty,
    );
    expect(find.textContaining('2 ingredients put on the shopping list'),
        findsOneWidget);
  });
}
