import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/models/model_registry.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

const MethodChannel _aiChannel = MethodChannel('com.fouaadai.liveflow/ai');

/// Regression tests for the direct model download (Models screen): the
/// registry carries `download_urls` + SHA-256 for every direct-download
/// model, and `AppServices.downloadModel` must fetch the GGUF into
/// `models/llm/` — the exact path the models screen checks for "installed".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The Flutter test binding replaces the global HttpClient with a fake that
  // answers every request with HTTP 400. These tests talk to a real
  // in-process LocalFileServer, so restore the real HttpClient.
  HttpOverrides.global = null;
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;
  late LocalFileServer server;

  final ggufBytes = Uint8List.fromList(
    List<int>.generate(128 * 1024, (i) => (i * 31 + 7) % 251),
  );
  final ggufSha = sha256Bytes(ggufBytes);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_model_dl_');
    server = LocalFileServer();
    await server.start();
    server.addFile('/model.gguf', ggufBytes);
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
      restoreActiveModel: false,
    );
  }

  ModelSpec spec({
    String? sha256,
    String? packId,
    List<String>? urls,
  }) {
    return ModelSpec(
      id: 'test-model',
      name: 'Test Model',
      family: 'Qwen',
      tier: 'ultra_light',
      fileSizeMb: 0.1,
      minFreeRamMb: 100,
      recommendedTotalRamMb: 1024,
      ctxDefault: 2048,
      ctxOptions: const [2048],
      quant: 'Q4_K_M',
      kvBytesPerToken: 0.04,
      runtimeOverheadMb: 10,
      osAudioBufferMb: 10,
      downloadUrls: urls ?? ['${server.baseUrl}/model.gguf'],
      sha256: sha256 ?? ggufSha,
      fileName: 'Test-Model.gguf',
      license: 'Apache-2.0',
      source: 'test/source',
      packId: packId,
    );
  }

  String destination(AppServices services) =>
      p.join(services.dataRoot, 'models', 'llm', 'Test-Model.gguf');

  test('downloadModel writes the verified GGUF to models/llm', () async {
    final services = await bootstrap();
    addTearDown(services.shutdown);
    final result = await services.downloadModel(spec());
    expect(result.skipped, isFalse);
    expect(result.sha256, ggufSha);
    expect(result.bytes, ggufBytes.length);
    final file = File(destination(services));
    expect(file.existsSync(), isTrue);
    expect(file.readAsBytesSync(), ggufBytes);
    // No staging file is left behind.
    expect(File('${destination(services)}.part').existsSync(), isFalse);
  });

  test('downloadModel skips the network when the verified file exists',
      () async {
    final services = await bootstrap();
    addTearDown(services.shutdown);
    await services.downloadModel(spec());
    expect(server.hits['/model.gguf'], 1);
    final again = await services.downloadModel(spec());
    expect(again.skipped, isTrue);
    expect(server.hits['/model.gguf'], 1);
  });

  test('downloadModel rejects a hash mismatch and installs nothing',
      () async {
    final services = await bootstrap();
    addTearDown(services.shutdown);
    await expectLater(
      services.downloadModel(spec(sha256: '0' * 64)),
      throwsA(isA<ChecksumException>()),
    );
    expect(File(destination(services)).existsSync(), isFalse);
    expect(File('${destination(services)}.part').existsSync(), isFalse);
  });

  test('downloadModel refuses pack-delivered models', () async {
    final services = await bootstrap();
    addTearDown(services.shutdown);
    await expectLater(
      services.downloadModel(spec(packId: 'model.some-pack')),
      throwsA(isA<StateError>()),
    );
  });

  test('discardModelDownload removes a paused .part file', () async {
    final services = await bootstrap();
    addTearDown(services.shutdown);
    final part = File('${destination(services)}.part');
    part.parent.createSync(recursive: true);
    part.writeAsBytesSync(ggufBytes.sublist(0, 1024));
    expect(part.existsSync(), isTrue);
    await services.discardModelDownload(spec());
    expect(part.existsSync(), isFalse);
  });
}
