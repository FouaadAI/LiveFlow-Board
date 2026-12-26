import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/background_downloads.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/runtime/llm_prompt_policy.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/settings/token_store.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

const MethodChannel _aiChannel = MethodChannel('com.fouaadai.liveflow/ai');

class _NoopAudioBackend implements AudioPlaybackBackend {
  final StreamController<void> _completed = StreamController<void>.broadcast();
  final StreamController<String> _errors = StreamController<String>.broadcast();

  @override
  Stream<void> get onCompleted => _completed.stream;

  @override
  Stream<String> get onError => _errors.stream;

  @override
  Future<void> play(String path) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<int> positionMs() async => 0;

  @override
  Future<int> durationMs() async => 0;

  @override
  Future<void> dispose() async {
    await _completed.close();
    await _errors.close();
  }
}

Future<void> _createSacredDb(String dir) async {
  Directory(dir).createSync(recursive: true);
  final db = await databaseFactoryFfi.openDatabase(
    p.join(dir, 'sacred_islam.db'),
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await db.execute('''
    CREATE TABLE surahs (
      surah_number INTEGER PRIMARY KEY, name_ar TEXT, name_simple TEXT,
      revelation_place TEXT, ayah_count INTEGER, start_page INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE quran_ayahs (
      id INTEGER PRIMARY KEY, surah_number INTEGER, ayah_number INTEGER, ayah_key TEXT,
      text_uthmani TEXT, text_simple TEXT, page_number INTEGER, juz_number INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE quran_translations (ayah_key TEXT, lang_code TEXT, text_translated TEXT)
  ''');
  await db.execute('''
    CREATE TABLE quran_audio_segments (
      reciter_id TEXT, ayah_key TEXT, file_rel_path TEXT, start_ms INTEGER, end_ms INTEGER
    )
  ''');
  await db.execute('''
    CREATE TABLE reciters (
      reciter_id TEXT PRIMARY KEY, name_ar TEXT, name_en TEXT, style TEXT,
      bitrate_kbps INTEGER, is_downloaded INTEGER
    )
  ''');
  await db.insert('surahs', {
    'surah_number': 1,
    'name_ar': 'الفاتحة',
    'name_simple': 'Al-Fatihah',
    'revelation_place': 'makkah',
    'ayah_count': 2,
    'start_page': 1,
  });
  for (var i = 1; i <= 2; i++) {
    await db.insert('quran_audio_segments', {
      'reciter_id': 'ar.alafasy',
      'ayah_key': '1:$i',
      'file_rel_path': 'quran/audio/ar.alafasy/1/ayat$i.mp3',
      'start_ms': 0,
      'end_ms': 0,
    });
  }
  await db.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late List<MethodCall> aiCalls;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_hardening_');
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
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<AppServices> bootstrap({
    String? dataRoot,
    DeviceSpecs? specs,
    TokenStore? tokenStore,
    BackgroundDownloads? backgroundDownloads,
    DownloadManager? downloadManager,
    FakeTtsBackend? tts,
    FakeSttBackend? stt,
  }) {
    return AppServices.bootstrap(
      dataRoot: dataRoot ?? p.join(temp.path, 'data'),
      dbFactory: factory,
      deviceProbe: FakeDeviceProbe(specs ?? testDevice()),
      downloadManager: downloadManager,
      updateService: UpdateService(
        client: MockClient((request) async => http.Response('{}', 404)),
      ),
      tts: tts ?? FakeTtsBackend(),
      stt: stt ?? FakeSttBackend(),
      restoreActiveModel: false,
      tokenStore: tokenStore ?? MemoryTokenStore(),
      backgroundDownloads: backgroundDownloads ?? MemoryBackgroundDownloads(),
      audioBackend: _NoopAudioBackend(),
      positionPolling: false,
    );
  }

  test('legacy SQLite GitHub token is migrated into the token store', () async {
    final dataRoot = p.join(temp.path, 'data');
    final first = await bootstrap(dataRoot: dataRoot);
    await first.db.saveSettings({
      ...first.settings.toMap(),
      'github_token': 'legacy-token',
    });
    await first.shutdown();

    final tokens = MemoryTokenStore();
    final services = await bootstrap(dataRoot: dataRoot, tokenStore: tokens);
    expect(await tokens.read(), 'legacy-token');
    expect(services.settings.githubToken, 'legacy-token');
    expect(services.authHeaders()['Authorization'], 'Bearer legacy-token');
    final persisted = await services.db.loadSettings();
    expect(persisted.containsKey('github_token'), isFalse);

    await services.setGithubToken('new-token');
    expect(await tokens.read(), 'new-token');
    expect(services.authHeaders()['Authorization'], 'Bearer new-token');
    expect((await services.db.loadSettings()).containsKey('github_token'), isFalse);

    await services.setGithubToken('');
    expect(await tokens.read(), isEmpty);
    expect(services.authHeaders(), isEmpty);
    await services.shutdown();
  });

  test('audio pack installs through AppServices with background downloads', () async {
    final dataRoot = p.join(temp.path, 'data');
    await _createSacredDb(p.join(dataRoot, 'databases'));
    final bytes1 = utf8.encode('ayat-one-bytes');
    final bytes2 = utf8.encode('ayat-two-bytes-longer');
    final manifestFile = File(p.join(dataRoot, 'quran', 'afasy_manifest.json'));
    manifestFile.parent.createSync(recursive: true);
    manifestFile.writeAsStringSync(jsonEncode({
      'segments': {
        'quran/audio/ar.alafasy/1/ayat1.mp3': {
          'sha256': sha256Bytes(bytes1),
          'size_bytes': bytes1.length,
        },
        'quran/audio/ar.alafasy/1/ayat2.mp3': {
          'sha256': sha256Bytes(bytes2),
          'size_bytes': bytes2.length,
        },
      },
    }));
    final client = MockClient((request) async {
      if (request.url.path.endsWith('ayat1.mp3')) {
        return http.Response.bytes(bytes1, 200, headers: {'content-length': '${bytes1.length}'});
      }
      if (request.url.path.endsWith('ayat2.mp3')) {
        return http.Response.bytes(bytes2, 200, headers: {'content-length': '${bytes2.length}'});
      }
      return http.Response('not found', 404);
    });
    final background = MemoryBackgroundDownloads();
    final services = await bootstrap(
      dataRoot: dataRoot,
      backgroundDownloads: background,
      downloadManager: DownloadManager(client: client),
    );
    await services.settingsController.update(services.settings.copyWith(
      quranAudioBaseUrl: 'https://mirror.example',
    ));
    await services.db.upsertInstalledPack(
      packId: 'db.content',
      version: '1.0.0',
      channel: 'databases',
      sizeBytes: 0,
      manifestJson: '{}',
    );
    final pack = services.manifest.packById('quran.audio.alafasy');
    expect(pack, isNotNull);
    expect(pack!.type, 'audio');

    final progress = <int>[];
    final result = await services.installPack(
      pack,
      onProgress: (event) => progress.add(event.downloadedBytes),
    );
    expect(result.packId, 'quran.audio.alafasy');
    expect(result.downloadedBytes, bytes1.length + bytes2.length);
    expect(progress, isNotEmpty);
    expect(background.calls.first, startsWith('begin:'));
    expect(background.calls.last, 'end');
    expect(background.active, 0);
    expect(background.maxActive, 1);
    expect(await services.installedVersions(), contains('quran.audio.alafasy'));
    expect(
      File(p.join(dataRoot, 'quran', 'audio', 'ar.alafasy', '1', 'ayat1.mp3')).existsSync(),
      isTrue,
    );
    final usage = await services.storageUsage();
    expect(usage.packsMb, greaterThan(0));

    await services.deletePack('quran.audio.alafasy');
    expect(await services.installedVersions(), isNot(contains('quran.audio.alafasy')));
    expect(
      Directory(p.join(dataRoot, 'quran', 'audio', 'ar.alafasy')).existsSync(),
      isFalse,
    );
    await services.shutdown();
  });

  test('failed audio pack install still ends the background download', () async {
    final dataRoot = p.join(temp.path, 'data');
    await _createSacredDb(p.join(dataRoot, 'databases'));
    final manifestFile = File(p.join(dataRoot, 'quran', 'afasy_manifest.json'));
    manifestFile.parent.createSync(recursive: true);
    manifestFile.writeAsStringSync(jsonEncode({
      'segments': {
        'quran/audio/ar.alafasy/1/ayat1.mp3': {
          'sha256': 'b' * 64,
          'size_bytes': 5,
        },
        'quran/audio/ar.alafasy/1/ayat2.mp3': {
          'sha256': 'c' * 64,
          'size_bytes': 5,
        },
      },
    }));
    final client = MockClient((request) async => http.Response.bytes([1, 2, 3, 4, 5], 200));
    final background = MemoryBackgroundDownloads();
    final services = await bootstrap(
      dataRoot: dataRoot,
      backgroundDownloads: background,
      downloadManager: DownloadManager(client: client),
    );
    await services.settingsController.update(services.settings.copyWith(
      quranAudioBaseUrl: 'https://mirror.example',
    ));
    await services.db.upsertInstalledPack(
      packId: 'db.content',
      version: '1.0.0',
      channel: 'databases',
      sizeBytes: 0,
      manifestJson: '{}',
    );
    final pack = services.manifest.packById('quran.audio.alafasy')!;
    await expectLater(
      services.installPack(pack),
      throwsA(isA<Exception>()),
    );
    expect(background.calls.last, 'end');
    expect(background.active, 0);
    expect(await services.installedVersions(), isNot(contains('quran.audio.alafasy')));
    await services.shutdown();
  });

  test('lifecycle pause/shutdown stops workers, checkpoints WAL and closes DB', () async {
    final dataRoot = p.join(temp.path, 'data');
    final tts = FakeTtsBackend();
    final stt = FakeSttBackend();
    final services = await bootstrap(dataRoot: dataRoot, tts: tts, stt: stt);
    var audioStops = 0;
    var downloadStops = 0;
    services.lifecycleCoordinator.addStopWorker(() async => audioStops++);
    services.lifecycleCoordinator.addStopWorker(() async => downloadStops++);

    await services.lifecycleCoordinator.onPause(activeGoal: 'test');
    expect(audioStops, 1);
    expect(downloadStops, 1);
    expect(tts.stopCount, 1);
    expect(services.lifecycleCoordinator.checkpointCount, 1);
    expect(await services.db.latestCheckpoint(), isNotNull);

    await services.lifecycleCoordinator.onShutdown();
    expect(services.lifecycleCoordinator.isShutDown, isTrue);
    expect(services.lifecycleCoordinator.checkpointedOnShutdown, isTrue);
    expect(audioStops, 2);
    expect(downloadStops, 2);
    expect(tts.stopCount, 2);
    expect(services.lifecycleCoordinator.checkpointCount, 2);
    final wal = File(p.join(dataRoot, 'liveflow.db-wal'));
    expect(!wal.existsSync() || wal.lengthSync() == 0, isTrue);
    await expectLater(services.db.loadSettings(), throwsA(anything));
    await services.shutdown();
  });

  test('context size is limited by available RAM and never exceeds default', () async {
    final services = await bootstrap();
    final engine = services.compatibility;
    final gemma = services.registry.byId('gemma-4-e2b-q4_k_m')!;
    final highRam = engine.selectCtx(gemma, testDevice(availableRamMb: 8000));
    expect(highRam, gemma.ctxDefault);
    final lowRam = engine.selectCtx(gemma, testDevice(availableRamMb: 3600));
    expect(lowRam, lessThan(gemma.ctxDefault));
    expect(gemma.ctxOptions, contains(lowRam));
    final tiny = engine.selectCtx(gemma, testDevice(availableRamMb: 100));
    expect(tiny, gemma.ctxOptions.reduce((a, b) => a < b ? a : b));
    await services.shutdown();
  });

  test('Qwen prompts disable thinking and output is sanitised', () async {
    expect(prepareLlmPrompt(prompt: 'Hallo', family: 'Qwen'), '/no_think\nHallo');
    expect(prepareLlmPrompt(prompt: 'Hallo', family: 'Gemma'), 'Hallo');
    expect(prepareLlmPrompt(prompt: '/no_think\nHallo', family: 'Qwen'), '/no_think\nHallo');
    expect(sanitizeLlmOutput('<think>secret</think>Hallo Welt'), 'Hallo Welt');
    expect(sanitizeLlmOutput('/no_think\nAntwort'), 'Antwort');
    expect(sanitizeLlmOutput('<think>unfinished'), '');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, (call) async {
      aiCalls.add(call);
      if (call.method == 'chat') {
        return '<think>reasoning</think>Hallo zurück';
      }
      return null;
    });
    final resource = NativeLlmResource(
      id: 'qwen3.5-0.8b-q4_k_m',
      modelPath: '/models/qwen.gguf',
      ctx: 1024,
      family: 'Qwen',
    );
    await resource.load();
    final answer = await resource.chat('Hallo');
    expect(answer, 'Hallo zurück');
    final chatCall = aiCalls.firstWhere((c) => c.method == 'chat');
    expect((chatCall.arguments as Map)['prompt'], '/no_think\nHallo');
    final loadCall = aiCalls.firstWhere((c) => c.method == 'loadLlm');
    expect((loadCall.arguments as Map)['ctx'], 1024);
    await resource.unload();
  });

  test('native runtime status reports NATIVE_UNAVAILABLE honestly', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, (call) async {
      throw PlatformException(code: 'NATIVE_UNAVAILABLE', message: 'not bundled');
    });
    final bridge = NativeAiBridge();
    final status = await bridge.runtimeStatus();
    expect(status['available'], isFalse);
    expect(status['reason'], 'NATIVE_UNAVAILABLE');
    await expectLater(
      bridge.loadLlm(modelPath: '/x.gguf', ctx: 1024),
      throwsA(isA<NativeAiUnavailable>()),
    );
  });
}
