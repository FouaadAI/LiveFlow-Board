import 'dart:convert';
import 'dart:io';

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
  return {'id': id, 'format': format, 'parts': parts, 'members': members};
}

Map<String, dynamic> _packJson({
  required List<Map<String, dynamic>> archives,
}) {
  final size = archives.fold<int>(
    0,
    (sum, archive) => sum +
        (archive['parts'] as List<Map<String, dynamic>>)
            .fold<int>(0, (s, part) => s + (part['size_bytes'] as int)),
  );
  return {
    'id': 'quran.id',
    'type': 'database',
    'channel': 'databases',
    'version': '1.0.0',
    'title': 'Quran Indonesian',
    'description': 'Stufe-0 language pack fixture',
    'size_bytes': size,
    'min_free_storage_mb': 2,
    'min_free_ram_mb': 0,
    'changelog': 'test',
    'bundled': false,
    'requires': ['db.content'],
    'archives': archives,
    'files': <Map<String, dynamic>>[],
    'lang': 'id',
    'content_area': 'quran',
  };
}

void main() {
  late LocalFileServer server;
  late Directory temp;
  late String dataRoot;

  setUp(() async {
    server = LocalFileServer();
    await server.start();
    temp = await makeTempDir('liveflow_targz_');
    dataRoot = p.join(temp.path, 'data');
    Directory(dataRoot).createSync(recursive: true);
  });

  tearDown(() async {
    await server.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  PackInstaller installer() => PackInstaller(
        dataRoot: dataRoot,
        downloadManager: DownloadManager(),
        freeStorageMb: () async => 5000,
      );

  test('installs a tar.gz language pack (streaming gunzip path)', () async {
    final dbBytes = List<int>.generate(12000, (i) => (i * 7) % 251);
    final tar = buildTar([TarEntry('quran.id.db', dbBytes)]);
    final gz = gzip.encode(tar);
    expect(gz.length, lessThan(tar.length),
        reason: 'the fixture must actually exercise compression');
    server.addFile('/quran.id.tar.gz', gz);

    final pack = Pack.fromJson(_packJson(archives: [
      _archiveJson(
        id: 'archive.quran.id',
        format: 'tar.gz',
        parts: [
          {
            'name': 'quran.id.tar.gz',
            'urls': ['${server.baseUrl}/quran.id.tar.gz'],
            'size_bytes': gz.length,
            'sha256': sha256Bytes(gz),
          },
        ],
        members: [
          {
            'archive_path': 'quran.id.db',
            'target_path': 'databases/lang/quran.id.db',
            'size_bytes': dbBytes.length,
            'sha256': sha256Bytes(dbBytes),
          },
        ],
      ),
    ]));
    expect(pack.isLanguagePack, isTrue);

    final result =
        await installer().install(pack, installedPackIds: {'db.content'});
    expect(result.packId, 'quran.id');
    expect(result.targets, ['databases/lang/quran.id.db']);
    expect(
      File(p.join(dataRoot, 'databases', 'lang', 'quran.id.db'))
          .readAsBytesSync(),
      dbBytes,
    );
  });

  test('the .tgz alias uses the same gunzip path', () async {
    final payload = utf8.encode('tgz payload');
    final gz = gzip.encode(buildTar([TarEntry('a.txt', payload)]));
    server.addFile('/a.tgz', gz);
    final pack = Pack.fromJson(_packJson(archives: [
      _archiveJson(
        id: 'archive.tgz',
        format: 'tgz',
        parts: [
          {
            'name': 'a.tgz',
            'urls': ['${server.baseUrl}/a.tgz'],
            'size_bytes': gz.length,
            'sha256': sha256Bytes(gz),
          },
        ],
        members: [
          {
            'archive_path': 'a.txt',
            'target_path': 'databases/lang/a.txt',
            'size_bytes': payload.length,
            'sha256': sha256Bytes(payload),
          },
        ],
      ),
    ]));
    await installer().install(pack, installedPackIds: {'db.content'});
    expect(
      File(p.join(dataRoot, 'databases', 'lang', 'a.txt')).readAsBytesSync(),
      payload,
    );
  });

  test('a corrupt member inside a tar.gz aborts the install honestly',
      () async {
    final payload = utf8.encode('real bytes');
    final gz = gzip.encode(buildTar([TarEntry('quran.id.db', payload)]));
    server.addFile('/bad.tar.gz', gz);
    final pack = Pack.fromJson(_packJson(archives: [
      _archiveJson(
        id: 'archive.bad',
        format: 'tar.gz',
        parts: [
          {
            'name': 'bad.tar.gz',
            'urls': ['${server.baseUrl}/bad.tar.gz'],
            'size_bytes': gz.length,
            'sha256': sha256Bytes(gz),
          },
        ],
        members: [
          {
            'archive_path': 'quran.id.db',
            'target_path': 'databases/lang/quran.id.db',
            'size_bytes': payload.length,
            'sha256': sha256Bytes(utf8.encode('different bytes')),
          },
        ],
      ),
    ]));
    await expectLater(
      installer().install(pack, installedPackIds: {'db.content'}),
      throwsA(isA<PackInstallException>()),
    );
    expect(
      File(p.join(dataRoot, 'databases', 'lang', 'quran.id.db')).existsSync(),
      isFalse,
      reason: 'a failed install must not swap partial content in',
    );
  });
}
