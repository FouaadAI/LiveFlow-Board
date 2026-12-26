import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/download/pack_installer.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:path/path.dart' as p;

import 'test_helpers.dart';

Map<String, dynamic> _archiveJson({
  required String id,
  required String format,
  required List<Map<String, dynamic>> parts,
  required List<Map<String, dynamic>> members,
}) {
  return {
    'id': id,
    'format': format,
    'parts': parts,
    'members': members,
  };
}

Map<String, dynamic> _packJson({
  String id = 'pack.test',
  String type = 'pack',
  String channel = 'packs',
  String version = '1.0.0',
  int minFreeStorageMb = 2,
  int minFreeRamMb = 0,
  List<String> requires = const [],
  List<Map<String, dynamic>> archives = const [],
  List<Map<String, dynamic>> files = const [],
  int? sizeBytes,
}) {
  final computedSize = sizeBytes ??
      archives.fold<int>(
        0,
        (sum, archive) =>
            sum +
            (archive['parts'] as List<Map<String, dynamic>>)
                .fold<int>(0, (s, part) => s + (part['size_bytes'] as int)),
      ) +
      files.fold<int>(0, (sum, file) => sum + (file['size_bytes'] as int));
  return {
    'id': id,
    'type': type,
    'channel': channel,
    'version': version,
    'title': 'Test pack',
    'description': 'Installer test pack',
    'size_bytes': computedSize,
    'min_free_storage_mb': minFreeStorageMb,
    'min_free_ram_mb': minFreeRamMb,
    'changelog': 'test',
    'bundled': false,
    'requires': requires,
    'archives': archives,
    'files': files,
  };
}

void main() {
  late LocalFileServer server;
  late Directory temp;
  late String dataRoot;

  setUp(() async {
    server = LocalFileServer();
    await server.start();
    temp = await makeTempDir('liveflow_install_');
    dataRoot = p.join(temp.path, 'data');
    Directory(dataRoot).createSync(recursive: true);
  });

  tearDown(() async {
    await server.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('installs a multi-part tar pack transactionally', () async {
    final voice = List<int>.generate(9000, (i) => (i * 13) % 256);
    final readme = utf8.encode('LiveFlow voice pack');
    final tar = buildTar([
      TarEntry('models/voice.onnx', voice),
      TarEntry('docs/readme.txt', readme),
      TarEntry('unlisted/ignored.bin', List<int>.filled(64, 1)),
    ]);
    final chunks = splitBytes(tar, 3);
    final parts = <Map<String, dynamic>>[];
    for (var i = 0; i < chunks.length; i++) {
      server.addFile('/part$i', chunks[i]);
      parts.add({
        'name': 'archive.part-${String.fromCharCode(0x61 + i)}',
        'urls': ['${server.baseUrl}/part$i'],
        'size_bytes': chunks[i].length,
        'sha256': sha256Bytes(chunks[i]),
      });
    }
    final pack = Pack.fromJson(_packJson(
      archives: [
        _archiveJson(
          id: 'archive.voice',
          format: 'tar',
          parts: parts,
          members: [
            {
              'archive_path': 'models/voice.onnx',
              'target_path': 'models/tts/voice.onnx',
              'size_bytes': voice.length,
              'sha256': sha256Bytes(voice),
            },
            {
              'archive_path': 'docs/readme.txt',
              'target_path': 'docs/readme.txt',
              'size_bytes': readme.length,
              'sha256': sha256Bytes(readme),
            },
          ],
        ),
      ],
    ));

    final stages = <InstallStage>[];
    var maxFraction = 0.0;
    final installer = PackInstaller(
      dataRoot: dataRoot,
      downloadManager: DownloadManager(),
      freeStorageMb: () async => 5000,
    );
    final result = await installer.install(
      pack,
      onProgress: (progress) {
        stages.add(progress.stage);
        if (progress.fraction > maxFraction) maxFraction = progress.fraction;
      },
    );

    expect(result.packId, 'pack.test');
    expect(result.version, '1.0.0');
    expect(result.targets, ['docs/readme.txt', 'models/tts/voice.onnx']);
    expect(result.downloadedBytes, tar.length);
    expect(File(p.join(dataRoot, 'models', 'tts', 'voice.onnx')).readAsBytesSync(), voice);
    expect(File(p.join(dataRoot, 'docs', 'readme.txt')).readAsBytesSync(), readme);
    expect(File(p.join(dataRoot, 'unlisted', 'ignored.bin')).existsSync(), isFalse,
        reason: 'members not declared in the manifest are never extracted');
    expect(File(p.join(dataRoot, 'models', 'voice.onnx')).existsSync(), isFalse);
    expect(pack.sizeBytes, tar.length);
    expect(maxFraction, lessThanOrEqualTo(1.0));
    expect(
      stages.toSet(),
      containsAll([
        InstallStage.checking,
        InstallStage.downloading,
        InstallStage.assembling,
        InstallStage.extracting,
        InstallStage.verifying,
        InstallStage.swapping,
        InstallStage.done,
      ]),
    );
    for (final i in [0, 1, 2]) {
      expect(server.hits['/part$i'], 1);
    }
    expect(Directory(installer.stagingRoot).existsSync() ? Directory(installer.stagingRoot).listSync() : const [], isEmpty);
    expect(Directory(installer.backupRoot).existsSync() ? Directory(installer.backupRoot).listSync() : const [], isEmpty);
  });

  test('installs zip archives and direct files', () async {
    final zipPayload = utf8.encode('zip hello');
    final archive = Archive()
      ..addFile(ArchiveFile('data/hello.txt', zipPayload.length, zipPayload));
    final zipBytes = ZipEncoder().encode(archive);
    server.addFile('/pack.zip', zipBytes);

    final direct = utf8.encode('direct payload');
    server.addFile('/direct.bin', direct);

    final pack = Pack.fromJson(_packJson(
      archives: [
        _archiveJson(
          id: 'archive.zip',
          format: 'zip',
          parts: [
            {
              'name': 'pack.zip',
              'urls': ['${server.baseUrl}/pack.zip'],
              'size_bytes': zipBytes.length,
              'sha256': sha256Bytes(zipBytes),
            },
          ],
          members: [
            {
              'archive_path': 'data/hello.txt',
              'target_path': 'content/hello.txt',
              'size_bytes': zipPayload.length,
              'sha256': sha256Bytes(zipPayload),
            },
          ],
        ),
      ],
      files: [
        {
          'target_path': 'models/file.bin',
          'urls': ['${server.baseUrl}/direct.bin'],
          'size_bytes': direct.length,
          'sha256': sha256Bytes(direct),
        },
      ],
    ));

    final installer = PackInstaller(dataRoot: dataRoot, freeStorageMb: () async => 100);
    final result = await installer.install(pack);
    expect(result.targets, ['content/hello.txt', 'models/file.bin']);
    expect(File(p.join(dataRoot, 'content', 'hello.txt')).readAsBytesSync(), zipPayload);
    expect(File(p.join(dataRoot, 'models', 'file.bin')).readAsBytesSync(), direct);
  });

  test('enforces pack requirements and free storage', () async {
    final payload = utf8.encode('abc');
    server.addFile('/abc.bin', payload);
    final pack = Pack.fromJson(_packJson(
      requires: ['base.pack'],
      minFreeStorageMb: 10,
      files: [
        {
          'target_path': 'files/abc.bin',
          'urls': ['${server.baseUrl}/abc.bin'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
      ],
    ));

    final installer = PackInstaller(
      dataRoot: dataRoot,
      freeStorageMb: () async => 100,
    );
    await expectLater(
      installer.install(pack),
      throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('requires base.pack'))),
    );
    expect(server.hits['/abc.bin'], isNull);

    final lowStorage = PackInstaller(
      dataRoot: dataRoot,
      freeStorageMb: () async => 1,
    );
    await expectLater(
      lowStorage.install(pack, installedPackIds: {'base.pack'}),
      throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('Not enough free storage'))),
    );
    expect(server.hits['/abc.bin'], isNull);

    final ok = await installer.install(pack, installedPackIds: {'base.pack'});
    expect(ok.targets, ['files/abc.bin']);
  });

  test('fails when a declared archive member is missing', () async {
    final tar = buildTar([TarEntry('present.txt', utf8.encode('present'))]);
    server.addFile('/missing-member.tar', tar);
    final pack = Pack.fromJson(_packJson(
      archives: [
        _archiveJson(
          id: 'archive.tar',
          format: 'tar',
          parts: [
            {
              'name': 'archive.tar',
              'urls': ['${server.baseUrl}/missing-member.tar'],
              'size_bytes': tar.length,
              'sha256': sha256Bytes(tar),
            },
          ],
          members: [
            {
              'archive_path': 'missing.txt',
              'target_path': 'models/missing.txt',
              'size_bytes': 1,
              'sha256': sha256Bytes([1]),
            },
          ],
        ),
      ],
    ));

    final installer = PackInstaller(dataRoot: dataRoot, freeStorageMb: () async => 100);
    await expectLater(
      installer.install(pack),
      throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('missing member missing.txt'))),
    );
    expect(File(p.join(dataRoot, 'models', 'missing.txt')).existsSync(), isFalse);
    expect(Directory(installer.stagingRoot).listSync(), isEmpty);
  });

  test('rejects member size and hash mismatches', () async {
    final data = utf8.encode('real content');
    final tar = buildTar([TarEntry('member.bin', data)]);
    server.addFile('/member.tar', tar);

    Pack buildPack({required int size, required String sha}) => Pack.fromJson(_packJson(
          archives: [
            _archiveJson(
              id: 'archive.tar',
              format: 'tar',
              parts: [
                {
                  'name': 'archive.tar',
                  'urls': ['${server.baseUrl}/member.tar'],
                  'size_bytes': tar.length,
                  'sha256': sha256Bytes(tar),
                },
              ],
              members: [
                {
                  'archive_path': 'member.bin',
                  'target_path': 'models/member.bin',
                  'size_bytes': size,
                  'sha256': sha,
                },
              ],
            ),
          ],
        ));

    final installer = PackInstaller(dataRoot: dataRoot, freeStorageMb: () async => 100);
    await expectLater(
      installer.install(buildPack(size: data.length + 5, sha: sha256Bytes(data))),
      throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('size mismatch'))),
    );
    await expectLater(
      installer.install(buildPack(size: data.length, sha: 'f' * 64)),
      throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('SHA-256 mismatch'))),
    );
    expect(File(p.join(dataRoot, 'models', 'member.bin')).existsSync(), isFalse);
  });

  test('rolls back to the previous files when the atomic swap fails', () async {
    final oldBytes = utf8.encode('OLD VERSION');
    final newBytes = utf8.encode('NEW VERSION');
    File(p.join(dataRoot, 'models', 'a.bin'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(oldBytes);
    // A regular file where the second target expects a directory forces the
    // swap to fail after the first target has already been replaced.
    File(p.join(dataRoot, 'blocker')).writeAsStringSync('i am a file');

    final tar = buildTar([
      TarEntry('a.bin', newBytes),
      TarEntry('b.bin', utf8.encode('B')),
    ]);
    server.addFile('/rollback.tar', tar);
    final pack = Pack.fromJson(_packJson(
      archives: [
        _archiveJson(
          id: 'archive.tar',
          format: 'tar',
          parts: [
            {
              'name': 'archive.tar',
              'urls': ['${server.baseUrl}/rollback.tar'],
              'size_bytes': tar.length,
              'sha256': sha256Bytes(tar),
            },
          ],
          members: [
            {
              'archive_path': 'a.bin',
              'target_path': 'models/a.bin',
              'size_bytes': newBytes.length,
              'sha256': sha256Bytes(newBytes),
            },
            {
              'archive_path': 'b.bin',
              'target_path': 'blocker/b.bin',
              'size_bytes': 1,
              'sha256': sha256Bytes(utf8.encode('B')),
            },
          ],
        ),
      ],
    ));

    final installer = PackInstaller(dataRoot: dataRoot, freeStorageMb: () async => 100);
    await expectLater(installer.install(pack), throwsA(isA<PackInstallException>()));

    expect(File(p.join(dataRoot, 'models', 'a.bin')).readAsBytesSync(), oldBytes,
        reason: 'previous file must be restored after rollback');
    expect(File(p.join(dataRoot, 'blocker')).readAsStringSync(), 'i am a file');
    expect(File(p.join(dataRoot, 'blocker', 'b.bin')).existsSync(), isFalse);
    expect(Directory(installer.stagingRoot).listSync(), isEmpty);
  });

  test('removePackFiles deletes owned files but protects the user database', () async {
    final payload = utf8.encode('user db placeholder');
    server.addFile('/liveflow.db', payload);
    final pack = Pack.fromJson(_packJson(
      files: [
        {
          'target_path': 'databases/recipes.db',
          'urls': ['${server.baseUrl}/liveflow.db'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
        {
          'target_path': 'liveflow.db',
          'urls': ['${server.baseUrl}/liveflow.db'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
      ],
    ));
    final installer = PackInstaller(dataRoot: dataRoot, freeStorageMb: () async => 100);
    await installer.install(pack);
    expect(File(p.join(dataRoot, 'databases', 'recipes.db')).existsSync(), isTrue);
    expect(File(p.join(dataRoot, 'liveflow.db')).existsSync(), isTrue);

    await installer.removePackFiles(pack);
    expect(File(p.join(dataRoot, 'databases', 'recipes.db')).existsSync(), isFalse);
    expect(File(p.join(dataRoot, 'liveflow.db')).existsSync(), isTrue,
        reason: 'the writable user DB is never removed by pack cleanup');

    final bundled = Pack.fromJson({..._packJson(files: const []), 'bundled': true});
    await installer.removePackFiles(bundled);
  });

  test('classifies download failures as PackInstallException and cleans staging', () async {
    final payload = utf8.encode('x');
    final pack = Pack.fromJson(_packJson(
      files: [
        {
          'target_path': 'files/x.bin',
          'urls': ['${server.baseUrl}/does-not-exist.bin'],
          'size_bytes': payload.length,
          'sha256': sha256Bytes(payload),
        },
      ],
    ));
    final installer = PackInstaller(dataRoot: dataRoot, freeStorageMb: () async => 100);
    await expectLater(installer.install(pack), throwsA(isA<PackInstallException>()));
    expect(Directory(installer.stagingRoot).listSync(), isEmpty);
  });
}
