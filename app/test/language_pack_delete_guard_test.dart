import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/download/pack_installer.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

const MethodChannel _aiChannel = MethodChannel('com.fouaadai.liveflow/ai');

Map<String, dynamic> _packJson({
  required String id,
  required List<Map<String, dynamic>> files,
  List<String> requires = const [],
  String? lang,
  String? contentArea,
}) {
  return {
    'id': id,
    'type': 'database',
    'channel': 'databases',
    'version': '1.0.0',
    'title': 'Pack $id',
    'description': 'test',
    'size_bytes': files.fold<int>(0, (s, f) => s + (f['size_bytes'] as int)),
    'min_free_storage_mb': 1,
    'min_free_ram_mb': 0,
    'changelog': 'test',
    'bundled': false,
    'requires': requires,
    'archives': <Map<String, dynamic>>[],
    'files': files,
    'lang': ?lang,
    'content_area': ?contentArea,
  };
}

Map<String, dynamic> _file(LocalFileServer server, String path, List<int> bytes,
    String target) {
  server.addFile(path, bytes);
  return {
    'target_path': target,
    'urls': ['${server.baseUrl}$path'],
    'size_bytes': bytes.length,
    'sha256': sha256Bytes(bytes),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late LocalFileServer server;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_delguard_');
    server = LocalFileServer();
    await server.start();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, (call) async => null);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_aiChannel, null);
    await server.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<AppServices> bootstrap() {
    return AppServices.bootstrap(
      dataRoot: p.join(temp.path, 'data'),
      dbFactory: factory,
      deviceProbe: FakeDeviceProbe(testDevice()),
      updateService: UpdateService(
        client: MockClient((request) async => http.Response('{}', 404)),
      ),
      tts: FakeTtsBackend(),
      stt: FakeSttBackend(),
    );
  }

  test('deletePack refuses while an installed language pack requires the pack',
      () async {
    final baseBytes = utf8.encode('base content db fixture');
    final faBytes = utf8.encode('quran fa fixture');
    final base = Pack.fromJson(_packJson(
      id: 'db.content',
      files: [_file(server, '/base.db', baseBytes, 'databases/recipes.db')],
    ));
    final dependent = Pack.fromJson(_packJson(
      id: 'quran.fa',
      lang: 'fa',
      contentArea: 'quran',
      requires: ['db.content'],
      files: [
        _file(server, '/quran.fa.db', faBytes, 'databases/lang/quran.fa.db')
      ],
    ));

    final services = await bootstrap();
    await services.installPack(base);
    await services.installPack(dependent);
    expect(await services.packsRequiring('db.content'), ['quran.fa']);

    await expectLater(
      services.deletePack('db.content'),
      throwsA(isA<PackInstallException>()),
    );
    // Nothing was touched: both packs and their files survive.
    expect(await services.installedVersions(),
        {'db.content': '1.0.0', 'quran.fa': '1.0.0'});
    expect(
      File(p.join(services.dataRoot, 'databases', 'recipes.db')).existsSync(),
      isTrue,
    );

    // Removing the dependent first unblocks the base pack.
    await services.deletePack('quran.fa');
    expect(await services.packsRequiring('db.content'), isEmpty);
    await services.deletePack('db.content');
    expect(await services.installedVersions(), isEmpty);
    await services.shutdown();
  });

  test('installPacks installs sequentially and collects failures', () async {
    final goodBytes = utf8.encode('good pack');
    final good = Pack.fromJson(_packJson(
      id: 'quran.id',
      lang: 'id',
      contentArea: 'quran',
      files: [
        _file(server, '/quran.id.db', goodBytes, 'databases/lang/quran.id.db')
      ],
    ));
    final broken = Pack.fromJson(_packJson(
      id: 'quran.ur',
      lang: 'ur',
      contentArea: 'quran',
      files: [
        {
          'target_path': 'databases/lang/quran.ur.db',
          'urls': ['${server.baseUrl}/missing.db'],
          'size_bytes': 4,
          'sha256': sha256Bytes(utf8.encode('nope')),
        },
      ],
    ));

    final services = await bootstrap();
    final result = await services.installPacks([good, broken]);
    expect(result.installed, ['quran.id']);
    expect(result.failures.keys, ['quran.ur']);
    expect(result.allOk, isFalse);
    expect(await services.installedVersions(), {'quran.id': '1.0.0'});
    await services.shutdown();
  });
}
