import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

const MethodChannel _aiChannel = MethodChannel('com.fouaadai.liveflow/ai');

Future<void> _createRecipesDb(String path) async {
  final factory = databaseFactoryFfi;
  final db = await factory.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('''
    CREATE TABLE recipes (
      id INTEGER PRIMARY KEY, title TEXT, summary TEXT, cuisine TEXT, category TEXT,
      prep_minutes INTEGER, cook_minutes INTEGER, servings INTEGER, difficulty TEXT,
      lang_code TEXT, ingredients_json TEXT, steps_json TEXT, nutrition_json TEXT, source_name TEXT
    )
  ''');
  await db.insert('recipes', {
    'id': 1,
    'title': 'Gemüsesuppe',
    'summary': 'Mit frischem Gemüse',
    'servings': 4,
    'lang_code': 'de',
    'ingredients_json': jsonEncode([
      {'name': 'Karotte', 'amount': 2},
    ]),
    'steps_json': jsonEncode(['Kochen']),
  });
  await db.close();
}

Map<String, dynamic> _packJson({
  required String id,
  String type = 'pack',
  String channel = 'packs',
  String version = '1.1.0',
  int minFreeStorageMb = 1,
  int? sizeBytes,
  List<Map<String, dynamic>> files = const [],
}) {
  return {
    'id': id,
    'type': type,
    'channel': channel,
    'version': version,
    'title': 'Pack $id',
    'description': 'test',
    'size_bytes': sizeBytes ?? files.fold<int>(0, (sum, f) => sum + (f['size_bytes'] as int)),
    'min_free_storage_mb': minFreeStorageMb,
    'min_free_ram_mb': 0,
    'changelog': 'test',
    'bundled': false,
    'requires': <String>[],
    'archives': <Map<String, dynamic>>[],
    'files': files,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The Flutter test binding replaces the global HttpClient with a fake that
  // answers every request with HTTP 400. These tests talk to a real in-process
  // LocalFileServer, so restore the real HttpClient.
  HttpOverrides.global = null;
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late LocalFileServer server;
  late List<MethodCall> aiCalls;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_services_');
    server = LocalFileServer();
    await server.start();
    aiCalls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, (call) async {
      aiCalls.add(call);
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, null);
    await server.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<AppServices> bootstrap({
    DeviceSpecs? specs,
    http.Client? httpClient,
    FakeTtsBackend? tts,
    FakeSttBackend? stt,
    bool restoreActiveModel = true,
    String? dataRoot,
  }) {
    return AppServices.bootstrap(
      dataRoot: dataRoot ?? p.join(temp.path, 'data'),
      dbFactory: factory,
      deviceProbe: FakeDeviceProbe(specs ?? testDevice()),
      updateService: UpdateService(
        client: httpClient ?? MockClient((request) async => http.Response('{}', 404)),
      ),
      tts: tts ?? FakeTtsBackend(),
      stt: stt ?? FakeSttBackend(),
      restoreActiveModel: restoreActiveModel,
    );
  }

  test('bootstrap loads assets, opens DB and starts fully offline', () async {
    final dataRoot = p.join(temp.path, 'data');
    final services = await bootstrap();
    expect(services.dataRoot, dataRoot);
    expect(services.i18n.languages, hasLength(40));
    // Registry shape is a data contract, not a fixed count: new
    // models must not break bootstrap (Phase 2 decoupling).
    expect(services.registry.all, isNotEmpty);
    expect(
      services.registry.all.map((m) => m.id).toSet(),
      hasLength(services.registry.all.length),
      reason: 'model ids must be unique',
    );
    for (final model in services.registry.all) {
      expect(services.registry.byId(model.id), model);
    }
    expect(services.registry.optional, isNotEmpty);
    expect(services.router.intentCount, 38);
    expect(services.manifest.manifestVersion, services.bundledManifest.manifestVersion);
    expect(services.bundledManifest.packById('pack.core')!.bundled, isTrue);
    expect(services.settings.lang, 'en');
    expect(services.settings.onboardingDone, isFalse);
    expect(File(p.join(dataRoot, 'liveflow.db')).existsSync(), isTrue);
    expect(services.content.hasRecipes, isFalse);
    expect(services.content.hasSacred, isFalse);
    expect(services.content.hasKids, isFalse);
    expect(await services.installedVersions(), isEmpty);
    expect(services.deviceSpecs.totalRamMb, 8192);
    expect(services.authHeaders(), isEmpty);
    expect(services.lifecycle.active, isNull);
    expect(services.sessionId, startsWith('session-'));
    await services.shutdown();
    expect(services.lifecycleCoordinator.isShutDown, isTrue);
  });

  test('checkForUpdates: ETag caching, 304 and remote plan persistence', () async {
    final v2 = await readFixture('manifests/manifest_v2.json');
    final requests = <http.BaseRequest>[];
    var mode = 'fresh';
    final client = MockClient((request) async {
      requests.add(request);
      if (mode == 'fresh') {
        return http.Response(v2, 200, headers: {'etag': 'W/"v2"'});
      }
      if (mode == '304') {
        return http.Response('', 304, headers: {'etag': 'W/"v2"'});
      }
      if (mode == '401') {
        return http.Response('denied', 401);
      }
      throw const SocketException('offline');
    });

    final services = await bootstrap(httpClient: client);
    await services.settingsController.update(
      services.settings.copyWith(
        manifestUrl: 'https://example.test/manifest.json',
        githubToken: 'secret-token',
      ),
    );

    final first = await services.checkForUpdates();
    expect(first.ok, isTrue);
    expect(first.notModified, isFalse);
    expect(first.etag, 'W/"v2"');
    expect(first.plan!.manifestVersion, '2026.12.26.2');
    expect(first.plan!.updates.single.pack.id, 'pack.fixture');
    expect(first.plan!.updates.single.kind, UpdateKind.newPack);
    expect(first.plan!.updates.single.pack.changelog, 'Updated fixture payload.');
    expect(first.plan!.updates.single.pack.sizeBytes, 46);
    expect(requests.single.headers['Authorization'], 'Bearer secret-token');
    expect(requests.single.headers.containsKey('If-None-Match'), isFalse);
    expect(services.settings.lastManifestEtag, 'W/"v2"');
    expect(services.settings.lastUpdateCheck, isNotNull);
    expect(services.manifest.manifestVersion, '2026.12.26.2');
    expect(await services.db.getUpdateState('remote_manifest'), contains('2026.12.26.2'));
    expect(await services.db.getUpdateState('remote_etag'), 'W/"v2"');

    mode = '304';
    final second = await services.checkForUpdates();
    expect(second.ok, isTrue);
    expect(second.notModified, isTrue);
    expect(second.plan, isNull);
    expect(requests.last.headers['If-None-Match'], 'W/"v2"');

    mode = '401';
    final third = await services.checkForUpdates();
    expect(third.ok, isFalse);
    expect(third.error, contains('401'));

    mode = 'offline';
    final fourth = await services.checkForUpdates();
    expect(fourth.ok, isFalse);
    expect(fourth.error, contains('Offline'));
    // Remote manifest remains cached after failed checks.
    expect(services.manifest.manifestVersion, '2026.12.26.2');

    await services.shutdown();

    // Cached remote manifest is restored on next start.
    final again = await bootstrap(httpClient: client);
    expect(again.manifest.manifestVersion, '2026.12.26.2');
    expect(again.settings.lastManifestEtag, 'W/"v2"');
    await again.shutdown();
  });

  test('installPack / deletePack end-to-end with storage accounting', () async {
    final payload = utf8.encode('refresh fixture payload');
    server.addFile('/hello.txt', payload);
    final pack = Pack.fromJson(_packJson(
      id: 'pack.fixture',
      files: [
        {
          'target_path': 'fixtures/hello.txt',
          'urls': ['${server.baseUrl}/hello.txt'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
      ],
    ));

    final services = await bootstrap(specs: testDevice(freeStorageMb: 12345, totalStorageMb: 64000));
    final progress = <String>[];
    final result = await services.installPack(pack, onProgress: (e) => progress.add(e.stage.name));
    expect(result.packId, 'pack.fixture');
    expect(progress, contains('done'));
    expect(File(p.join(services.dataRoot, 'fixtures', 'hello.txt')).readAsBytesSync(), payload);
    expect(await services.installedVersions(), {'pack.fixture': '1.1.0'});
    expect((await services.db.getInstalledPack('pack.fixture'))!['channel'], 'packs');
    expect((await services.db.getInstalledPack('pack.fixture'))!['manifest_json'], contains('pack.fixture'));

    final usage = await services.storageUsage();
    expect(usage.packsMb, closeTo(payload.length / (1024 * 1024), 0.0001));
    expect(usage.databaseMb, greaterThan(0));
    expect(usage.freeMb, 12345);
    expect(usage.totalMb, 64000);
    expect(usage.cacheMb, 0);
    expect(usage.usedMb, greaterThanOrEqualTo(usage.packsMb));

    // Cache directories are counted and can be cleared.
    final staging = Directory(p.join(services.dataRoot, '.staging', 'leftover'))..createSync(recursive: true);
    File(p.join(staging.path, 'tmp.bin')).writeAsBytesSync(List<int>.filled(2048, 1));
    final withCache = await services.storageUsage();
    expect(withCache.cacheMb, greaterThan(0));
    await services.clearCache();
    expect((await services.storageUsage()).cacheMb, 0);
    expect(Directory(p.join(services.dataRoot, '.staging')).existsSync(), isFalse);

    await services.deletePack('pack.fixture');
    expect(await services.installedVersions(), isEmpty);
    expect(File(p.join(services.dataRoot, 'fixtures', 'hello.txt')).existsSync(), isFalse);
    await services.shutdown();
  });

  test('installing and deleting a database pack refreshes read-only content access', () async {
    final stagingDb = p.join(temp.path, 'recipes_src.db');
    await _createRecipesDb(stagingDb);
    final dbBytes = File(stagingDb).readAsBytesSync();
    server.addFile('/recipes.db', dbBytes);
    final pack = Pack.fromJson(_packJson(
      id: 'db.content.test',
      type: 'database',
      channel: 'databases',
      version: '1.0.0',
      files: [
        {
          'target_path': 'databases/recipes.db',
          'urls': ['${server.baseUrl}/recipes.db'],
          'size_bytes': dbBytes.length,
          'sha256': sha256Bytes(dbBytes),
        },
      ],
    ));

    final services = await bootstrap();
    expect(services.content.hasRecipes, isFalse);
    await services.installPack(pack);
    expect(services.content.hasRecipes, isTrue);
    expect((await services.content.searchRecipes('Gemüsesuppe')).single.title, 'Gemüsesuppe');

    await services.deletePack('db.content.test');
    expect(services.content.hasRecipes, isFalse);
    expect(await services.content.searchRecipes(''), isEmpty);
    await services.shutdown();
  });

  test('installPack refuses on low storage and passes auth headers for private repos', () async {
    final payload = utf8.encode('private asset');
    server.addFile('/private.txt', payload);
    final pack = Pack.fromJson(_packJson(
      id: 'pack.private',
      minFreeStorageMb: 5000,
      files: [
        {
          'target_path': 'fixtures/private.txt',
          'urls': ['${server.baseUrl}/private.txt'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
      ],
    ));

    final services = await bootstrap(specs: testDevice(freeStorageMb: 100));
    await services.settingsController.update(
      services.settings.copyWith(githubToken: 'ghp_test'),
    );
    expect(services.authHeaders(), {'Authorization': 'Bearer ghp_test'});
    await expectLater(services.installPack(pack), throwsA(anything));
    expect(server.hits['/private.txt'], isNull);

    // Enough storage: download succeeds and the token header is forwarded.
    await services.deviceProbe.read();
    (services.deviceProbe as FakeDeviceProbe).specs = testDevice(freeStorageMb: 100000);
    await services.installPack(pack);
    expect(server.hits['/private.txt'], 1);
    expect(server.authorizationHeaders.single, 'Bearer ghp_test');
    expect(await services.installedVersions(), contains('pack.private'));
    await services.shutdown();
  });

  test('activateModel validates RAM and file, loads via native bridge, persists and restores', () async {
    final dataRoot = p.join(temp.path, 'data');
    final services = await bootstrap(dataRoot: dataRoot);
    final model = services.registry.byId('qwen3.5-0.8b-q4_k_m')!;
    final modelPath = p.join(dataRoot, 'models', 'llm', model.fileName);

    // Missing model file.
    await expectLater(
      services.activateModel(model),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('not installed'))),
    );

    File(modelPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(1024, 0));

    await services.activateModel(model);
    expect(services.settings.activeModelId, model.id);
    expect(services.arbiter.active?.id, model.id);
    expect(services.voicePipeline.llm, isNotNull);
    expect(aiCalls.map((c) => c.method), contains('loadLlm'));
    final loadCall = aiCalls.firstWhere((c) => c.method == 'loadLlm');
    expect(loadCall.arguments, {'modelPath': modelPath, 'ctx': model.ctxDefault});

    final events = await services.db.listRuntimeEvents();
    expect(events.first['event_type'], 'model.activated');
    expect(events.first['detail'], model.id);

    // Switching to a module that does not need an LLM unloads it.
    await services.onModuleChanged('home');
    expect(services.arbiter.active, isNull);
    expect(aiCalls.map((c) => c.method), contains('unloadLlm'));

    // Shutdown flushes and closes; the next start restores the active model.
    await services.shutdown();
    final restored = await bootstrap(dataRoot: dataRoot);
    expect(restored.settings.activeModelId, model.id);
    expect(restored.arbiter.active?.id, model.id);
    expect(restored.voicePipeline.llm, isNotNull);

    await restored.deactivateModel();
    expect(restored.settings.activeModelId, isNull);
    expect(restored.arbiter.active, isNull);
    expect(restored.voicePipeline.llm, isNull);
    await restored.shutdown();
  });

  test('activateModel blocks models that do not fit the device RAM', () async {
    final dataRoot = p.join(temp.path, 'data');
    final services = await bootstrap(
      dataRoot: dataRoot,
      specs: testDevice(totalRamMb: 2048, availableRamMb: 600),
    );
    final gemma = services.registry.byId('gemma-4-e2b-q4_k_m')!;
    await expectLater(
      services.activateModel(gemma),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('does not fit'))),
    );
    expect(services.settings.activeModelId, isNull);
    expect(aiCalls, isEmpty);
    await services.shutdown();
  });

  test('restore clears the active model when the file vanished', () async {
    final dataRoot = p.join(temp.path, 'data');
    final first = await bootstrap(dataRoot: dataRoot);
    final model = first.registry.byId('qwen3.5-0.8b-q4_k_m')!;
    final modelPath = p.join(dataRoot, 'models', 'llm', model.fileName);
    File(modelPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    await first.activateModel(model);
    await first.shutdown();
    File(modelPath).deleteSync();

    final second = await bootstrap(dataRoot: dataRoot);
    expect(second.settings.activeModelId, isNull);
    expect(second.arbiter.active, isNull);
    await second.shutdown();
  });

  test('restore records a failed restore instead of crashing when native load fails', () async {
    final dataRoot = p.join(temp.path, 'data');
    final first = await bootstrap(dataRoot: dataRoot);
    final model = first.registry.byId('qwen3.5-0.8b-q4_k_m')!;
    final modelPath = p.join(dataRoot, 'models', 'llm', model.fileName);
    File(modelPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    await first.activateModel(model);
    await first.shutdown();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, (call) async {
      throw PlatformException(code: 'NATIVE_UNAVAILABLE', message: 'not bundled');
    });
    final second = await bootstrap(dataRoot: dataRoot);
    expect(second.arbiter.active, isNull);
    expect(second.voicePipeline.llm, isNull);
    final events = await second.db.listRuntimeEvents();
    expect(events.first['event_type'], 'model.restore_failed');
    await second.shutdown();
  });

  test('syncVoiceSettings, refreshDevice, refreshContent and authHeaders', () async {
    final services = await bootstrap(specs: testDevice(availableRamMb: 5000));
    await services.settingsController.setLanguage('ar');
    await services.syncVoiceSettings();
    expect(services.voicePipeline.lang, 'ar');

    expect(services.deviceSpecs.availableRamMb, 5000);
    (services.deviceProbe as FakeDeviceProbe).specs = testDevice(availableRamMb: 2500, totalRamMb: 4096);
    await services.refreshDevice();
    expect(services.deviceSpecs.availableRamMb, 2500);
    expect(services.deviceSpecs.totalRamMb, 4096);

    final before = services.content;
    await services.refreshContent();
    expect(identical(before, services.content), isFalse);
    expect(services.content.hasRecipes, isFalse);

    expect(services.authHeaders(), isEmpty);
    await services.settingsController.update(services.settings.copyWith(githubToken: '  '));
    expect(services.authHeaders(), isEmpty);
    await services.shutdown();
  });

  test('voice pipeline inside services uses the OS backends and router', () async {
    final tts = FakeTtsBackend();
    final stt = FakeSttBackend(nextText: 'Timer 5 Minuten');
    final services = await bootstrap(tts: tts, stt: stt);
    await services.settingsController.setLanguage('de');
    await services.syncVoiceSettings();
    final result = await services.voicePipeline.handleVoice();
    expect(result.intent, 'timer_set');
    expect(result.routerOnly, isTrue);
    expect(tts.spoken, hasLength(1));
    await services.shutdown();
  });

  test('global speech-rate factor reaches the shared TTS backend', () async {
    final tts = FakeTtsBackend();
    final services = await bootstrap(tts: tts);
    // Bootstrap pushes the persisted factor into the one shared backend
    // that every screen speaks through (Kids, Reader, Diary, Senior,
    // Emergency, Mushaf, voice answers).
    expect(tts.rateFactors, [TtsSpeechRate.defaultFactor]);
    expect(services.settings.speechRateFactor, TtsSpeechRate.defaultFactor);

    await services.settingsController.setSpeechRateFactor(0.6);
    await services.syncVoiceSettings();
    expect(tts.rateFactors.last, 0.6);
    await services.shutdown();
  });

  test('stale cached remote manifest is ignored gracefully', () async {
    final dataRoot = p.join(temp.path, 'data');
    final first = await bootstrap(dataRoot: dataRoot);
    await first.db.setUpdateState('remote_manifest', '{not valid json');
    await first.shutdown();
    final second = await bootstrap(dataRoot: dataRoot);
    expect(second.manifest.manifestVersion, second.bundledManifest.manifestVersion);
    await second.shutdown();
  });

  test('DownloadControl cancel during pack install propagates and cleans staging', () async {
    final payload = List<int>.generate(300 * 1024, (i) => (i * 7) % 251);
    server.addFile('/big.bin', payload);
    server.chunkSize = 16 * 1024;
    server.chunkDelay = const Duration(milliseconds: 10);
    final pack = Pack.fromJson(_packJson(
      id: 'pack.big',
      files: [
        {
          'target_path': 'fixtures/big.bin',
          'urls': ['${server.baseUrl}/big.bin'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
      ],
    ));

    final services = await bootstrap();
    final control = DownloadControl();
    var cancelled = false;
    await expectLater(
      services.installPack(
        pack,
        control: control,
        onProgress: (event) {
          if (!cancelled && event.downloadedBytes > 0) {
            cancelled = true;
            control.cancel();
          }
        },
      ),
      throwsA(isA<DownloadCancelledException>()),
    );
    expect(await services.installedVersions(), isEmpty);
    expect(File(p.join(services.dataRoot, 'fixtures', 'big.bin')).existsSync(), isFalse);
    final staging = Directory(p.join(services.dataRoot, '.staging'));
    expect(staging.existsSync() ? staging.listSync() : const [], isEmpty);
    await services.shutdown();
  });

  test('createNativeLlmResource uses the configured bridge types', () {
    final resource = NativeLlmResource(id: 'x', modelPath: '/x.gguf', ctx: 512);
    expect(resource.kind.name, 'llm');
    expect(resource.isLoaded, isFalse);
  });
}
