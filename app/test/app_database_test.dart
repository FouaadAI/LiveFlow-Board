import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/settings/app_settings.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_db_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  test('creates schema v2 with WAL, foreign keys and seeded profile', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    final tables = await db.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
    );
    final names = tables.map((row) => row['name'] as String).toSet();
    expect(
      names,
      containsAll([
        // Python-compatible core tables
        'system_meta', 'user_profile', 'language_packs', 'diary_entries',
        'diary_embeddings', 'calendar_events', 'lists_items', 'flashcard_decks',
        'flashcards', 'books_library', 'book_sentences', 'reading_clips',
        'health_routines', 'health_logs', 'session_checkpoints', 'system_telemetry',
        // App tables (v2)
        'app_settings', 'installed_packs', 'download_tasks', 'scribe_notes',
        'emergency_card', 'update_state', 'runtime_events',
      ]),
    );
    final journal = await db.db.rawQuery('PRAGMA journal_mode');
    expect((journal.first.values.first as String).toLowerCase(), 'wal');
    final fk = await db.db.rawQuery('PRAGMA foreign_keys');
    expect(fk.first.values.first, 1);
    final profile = await db.db.query('user_profile');
    expect(profile, hasLength(1));
    expect(profile.first['primary_lang'], 'en');
    expect(await db.getUpdateState('schema_version'), isNull);
    await db.close();
  });

  test('migrates v1 -> v2 without losing user data', () async {
    final path = p.join(temp.path, 'legacy.db');
    final v1 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onCreate: (db, version) async {
          await AppDatabase.createV1SchemaForTest(db);
          await db.insert('user_profile', {'id': 1, 'display_name': 'Amina', 'primary_lang': 'ar'});
          await db.insert('diary_entries', {
            'content': 'Mein erster Eintrag',
            'created_at': '2026-01-01T00:00:00Z',
          });
        },
      ),
    );
    await v1.close();

    final db = await AppDatabase.open(path: path, factory: factory);
    final tables = await db.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final names = tables.map((row) => row['name'] as String).toSet();
    expect(names, containsAll(['app_settings', 'installed_packs', 'update_state', 'runtime_events']));

    final profile = await db.db.query('user_profile');
    expect(profile.single['display_name'], 'Amina');
    final diary = await db.db.query('diary_entries');
    expect(diary.single['content'], 'Mein erster Eintrag');

    await db.saveSettings({'lang': 'de'});
    expect((await db.loadSettings())['lang'], 'de');
    await db.close();
  });

  test('persists data across a simulated kill/restart (no close before reopen)', () async {
    final path = p.join(temp.path, 'liveflow.db');
    final first = await AppDatabase.open(path: path, factory: factory);
    await first.saveSettings({'lang': 'de', 'theme_mode': 'dark'});
    await first.saveCheckpoint(
      sessionId: 'session-1',
      activeGoal: 'read quran',
      pendingAction: 'open surah 2:255',
      uiStateJson: '{"tab":1}',
    );
    await first.upsertInstalledPack(
      packId: 'pack.fixture',
      version: '1.0.0',
      channel: 'packs',
      sizeBytes: 36,
    );
    await first.addScribeNote(title: 'Notiz', content: 'Inhalt', langCode: 'de');

    // Simulate a process kill: do NOT close `first`; open a fresh connection.
    final second = await AppDatabase.open(path: path, factory: factory);
    final settings = await second.loadSettings();
    expect(settings['lang'], 'de');
    expect(settings['theme_mode'], 'dark');
    final checkpoint = await second.latestCheckpoint();
    expect(checkpoint, isNotNull);
    expect(checkpoint!['session_id'], 'session-1');
    expect(checkpoint['active_goal'], 'read quran');
    expect(checkpoint['pending_action'], 'open surah 2:255');
    expect((await second.getInstalledPack('pack.fixture'))!['version'], '1.0.0');
    expect((await second.listScribeNotes()).single['title'], 'Notiz');

    await second.close();
    await first.close();
  });

  test('close runs a WAL checkpoint and truncates the -wal file', () async {
    final path = p.join(temp.path, 'liveflow.db');
    final db = await AppDatabase.open(path: path, factory: factory);
    await db.saveSettings({'lang': 'fr'});
    await db.recordRuntimeEvent('test.event', 'detail');
    await db.close();

    final wal = File('$path-wal');
    if (wal.existsSync()) {
      expect(wal.lengthSync(), 0);
    }
    final reopened = await AppDatabase.open(path: path, factory: factory);
    expect((await reopened.loadSettings())['lang'], 'fr');
    await reopened.close();
  });

  test('settings controller round-trips through DbSettingsStore', () async {
    final path = p.join(temp.path, 'liveflow.db');
    final db = await AppDatabase.open(path: path, factory: factory);
    final controller = SettingsController(DbSettingsStore(db));
    await controller.load();
    expect(controller.value.lang, 'en');
    expect(controller.value.onboardingDone, isFalse);
    expect(controller.value.fontScaleFactor, 1.0);

    await controller.setLanguage('ar');
    await controller.setTheme('high_contrast');
    await controller.setFontScale('xl');
    await controller.setBlindMode(true);
    await controller.setCaptions(false);
    await controller.setReadingRuler(true);
    await controller.setReadingRulerPosition(65);
    await controller.setReadingRulerDim(false);
    await controller.setActiveModel('gemma-4-e2b-q4_k_m');
    await controller.completeOnboarding();
    await controller.update(controller.value.copyWith(githubToken: 'tok', lastManifestEtag: 'W/"v1"'));

    final reloaded = SettingsController(DbSettingsStore(db));
    await reloaded.load();
    final s = reloaded.value;
    expect(s.lang, 'ar');
    expect(s.themeMode, 'high_contrast');
    expect(s.fontScale, 'xl');
    expect(s.fontScaleFactor, 1.4);
    expect(s.blindMode, isTrue);
    expect(s.captionsEnabled, isFalse);
    expect(s.readingRuler, isTrue);
    expect(s.readingRulerPosition, 65);
    expect(s.readingRulerDim, isFalse);
    expect(s.activeModelId, 'gemma-4-e2b-q4_k_m');
    expect(s.onboardingDone, isTrue);
    // The GitHub token must never be persisted to SQLite; it lives in the
    // platform secure store (AppServices owns the migration).
    expect(s.githubToken, isEmpty);
    expect((await db.loadSettings()).containsKey('github_token'), isFalse);
    expect(s.lastManifestEtag, 'W/"v1"');
    expect(s.quranAudioBaseUrl, isEmpty);

    // copyWith can explicitly clear nullable fields.
    final cleared = s.copyWith(activeModelId: null, lastUpdateCheck: null);
    await reloaded.update(cleared);
    final third = SettingsController(DbSettingsStore(db));
    await third.load();
    expect(third.value.activeModelId, isNull);
    expect(third.value.githubToken, isEmpty);

    await reloaded.reset();
    final afterReset = SettingsController(DbSettingsStore(db));
    await afterReset.load();
    expect(afterReset.value.lang, 'en');
    expect(afterReset.value.onboardingDone, isFalse);
    await db.close();
  });

  test('AppSettings tolerates invalid and missing keys', () {
    final settings = AppSettings.fromMap({
      'lang': 'de',
      'theme_mode': 'neon',
      'font_scale': 'huge',
      'blind_mode': '1',
      'captions_enabled': '0',
    });
    expect(settings.lang, 'de');
    expect(settings.themeMode, 'auto');
    expect(settings.fontScale, 'normal');
    expect(settings.blindMode, isTrue);
    expect(settings.captionsEnabled, isFalse);
    expect(settings.readingRuler, isFalse);
    expect(settings.manifestUrl, contains('FouaadAI/LiveFlow-Board'));
    final defaults = AppSettings.fromMap({});
    expect(defaults.lang, 'en');
    expect(defaults.captionsEnabled, isTrue);
    // Round-trip through toMap/fromMap.
    final restored = AppSettings.fromMap(settings.toMap());
    expect(restored.lang, settings.lang);
    expect(restored.blindMode, settings.blindMode);
    expect(restored.captionsEnabled, settings.captionsEnabled);
  });

  test('packs, download tasks, update state and runtime events persist', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    await db.upsertInstalledPack(
      packId: 'pack.a', version: '1.0.0', channel: 'packs', sizeBytes: 10,
    );
    await db.upsertInstalledPack(
      packId: 'pack.a', version: '1.1.0', channel: 'packs', sizeBytes: 12,
      manifestJson: '{"id":"pack.a"}',
    );
    await db.upsertInstalledPack(
      packId: 'pack.b', version: '2.0.0', channel: 'models', sizeBytes: 20,
    );
    final packs = await db.listInstalledPacks();
    expect(packs.map((r) => r['pack_id']), ['pack.a', 'pack.b']);
    expect(packs.first['version'], '1.1.0');
    expect(packs.first['size_bytes'], 12);
    await db.deleteInstalledPack('pack.a');
    expect(await db.getInstalledPack('pack.a'), isNull);
    expect(await db.listInstalledPacks(), hasLength(1));

    await db.upsertDownloadTask(
      id: 'task-1', packId: 'pack.c', url: 'https://example.test/a', tempPath: '/tmp/a.part',
      downloadedBytes: 50, totalBytes: 100, status: 'paused',
    );
    var tasks = await db.listDownloadTasks();
    expect(tasks.single['status'], 'paused');
    expect(tasks.single['downloaded_bytes'], 50);
    await db.upsertDownloadTask(
      id: 'task-1', packId: 'pack.c', url: 'https://example.test/a', tempPath: '/tmp/a.part',
      downloadedBytes: 100, totalBytes: 100, status: 'done',
    );
    tasks = await db.listDownloadTasks();
    expect(tasks, hasLength(1));
    expect(tasks.single['status'], 'done');
    await db.deleteDownloadTask('task-1');
    expect(await db.listDownloadTasks(), isEmpty);

    await db.setUpdateState('remote_manifest', '{"v":1}');
    await db.setUpdateState('remote_manifest', '{"v":2}');
    expect(await db.getUpdateState('remote_manifest'), '{"v":2}');
    expect(await db.getUpdateState('missing'), isNull);

    await db.recordRuntimeEvent('model.activated', 'gemma');
    await db.recordRuntimeEvent('model.deactivated');
    final events = await db.listRuntimeEvents();
    expect(events, hasLength(2));
    expect(events.first['event_type'], 'model.deactivated');
    await db.close();
  });

  test('scribe notes, emergency card, briefing data and checkpoints work', () async {
    final db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    final noteId = await db.addScribeNote(title: 'Titel', content: 'Text', langCode: 'de');
    expect((await db.listScribeNotes()).single['id'], noteId);
    await db.deleteScribeNote(noteId);
    expect(await db.listScribeNotes(), isEmpty);

    expect(await db.getEmergencyCard(), isNull);
    await db.saveEmergencyCard({
      'blood_group': '0+',
      'allergies': 'Pollen',
      'medications': 'keine',
      'conditions': 'keine',
      'emergency_contact_name': 'Sara',
      'emergency_contact_phone': '112',
      'emergency_goal': 'ruhig bleiben',
    });
    final card = await db.getEmergencyCard();
    expect(card!['blood_group'], '0+');
    expect(card['emergency_contact_name'], 'Sara');
    await db.saveEmergencyCard({...card, 'blood_group': 'A-'});
    expect((await db.getEmergencyCard())!['blood_group'], 'A-');

    final eventId = await db.addCalendarEvent(
      title: 'Arzttermin',
      startAt: DateTime.utc(2026, 12, 27, 9),
      description: 'Kontrolle',
    );
    expect(eventId, greaterThan(0));
    final events = await db.listUpcomingEvents();
    expect(events.single['title'], 'Arzttermin');
    expect(events.single['description'], 'Kontrolle');

    final taskId = await db.addTask(title: 'Milch kaufen', listType: 'shopping');
    var openTasks = await db.listOpenTasks();
    expect(openTasks.single['title'], 'Milch kaufen');
    expect(openTasks.single['list_type'], 'shopping');
    await db.setTaskDone(taskId, true);
    openTasks = await db.listOpenTasks();
    expect(openTasks, isEmpty);
    final allTasks = await db.db.query('lists_items');
    expect(allTasks.single['is_done'], 1);

    await db.saveCheckpoint(sessionId: 's1', activeGoal: 'g1');
    await db.saveCheckpoint(sessionId: 's1', activeGoal: 'g2', pendingAction: 'p2');
    final latest = await db.latestCheckpoint();
    expect(latest!['active_goal'], 'g2');
    expect(latest['pending_action'], 'p2');
    expect(await db.db.query('session_checkpoints'), hasLength(2));

    // Foreign key cascade: diary embeddings are deleted with their entry.
    final entryId = await db.db.insert('diary_entries', {
      'content': 'Eintrag',
      'created_at': '2026-01-01T00:00:00Z',
    });
    await db.db.insert('diary_embeddings', {
      'entry_id': entryId,
      'model_name': 'mini',
      'dim': 3,
      'vector_blob': Uint8List.fromList([1, 2, 3]),
      'norm': 1.0,
    });
    await db.db.delete('diary_entries', where: 'id = ?', whereArgs: [entryId]);
    expect(await db.db.query('diary_embeddings'), isEmpty);
    await db.close();
  });
}
