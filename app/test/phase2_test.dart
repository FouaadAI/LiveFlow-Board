import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/audio/audio_segment_cache.dart';
import 'package:liveflow/core/audio/quran_audio_service.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/download/pack_installer.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/settings/app_settings.dart';
import 'package:liveflow/core/update/pack_integrity.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Phase 2 coverage: the Mushaf audio LRU cache (eviction order,
/// pack-owned protection, per-reciter accounting), the generic
/// reciter pack model (descriptor/archive resolution, per-reciter
/// hash manifests), and storage-discipline regressions
/// (integrity checker, deletePack requires-refusal, storage
/// accounting without double counting).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The download-flow tests run against a real loopback server.
  HttpOverrides.global = null;

  group('AudioSegmentCache', () {
    late Directory temp;
    late DateTime now;
    Set<String> owned = {};
    late AudioSegmentCache cache;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('liveflow_p2_cache_');
      now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      owned = {};
      cache = AudioSegmentCache(
        dataRoot: temp.path,
        packOwnedPaths: () async => owned,
        clock: () => now,
      );
    });

    tearDown(() async {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    File segment(String reciter, String name, int bytes) {
      final file = File(p.join(temp.path, 'quran', 'audio', reciter, name));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(Uint8List(bytes));
      return file;
    }

    String rel(File file) =>
        p.relative(file.path, from: temp.path).replaceAll('\\', '/');

    test('usage counts only non-pack-owned mp3 segments', () async {
      final a = segment('ar.alafasy', '001001.mp3', 100);
      segment('ar.alafasy', '001002.mp3', 200);
      segment('en.walk', '001001.mp3', 50);
      // Non-audio files in the tree never count.
      File(p.join(temp.path, 'quran', 'audio', 'notes.txt'))
          .writeAsStringSync('x');
      owned = {rel(a)};

      final usage = await cache.usage();
      expect(usage.fileCount, 2);
      expect(usage.totalBytes, 250);
      final perReciter = await cache.usage(reciterId: 'en.walk');
      expect(perReciter.fileCount, 1);
      expect(perReciter.totalBytes, 50);
    });

    test('enforceLimit evicts least recently used first, spares pack files',
        () async {
      final old = segment('ar.alafasy', '001001.mp3', 100);
      final mid = segment('ar.alafasy', '001002.mp3', 100);
      final fresh = segment('ar.alafasy', '001003.mp3', 100);
      final packFile = segment('ar.alafasy', '002001.mp3', 100);
      owned = {rel(packFile)};

      await cache.recordAccess(rel(old));
      now = now.add(const Duration(minutes: 1));
      await cache.recordAccess(rel(mid));
      now = now.add(const Duration(minutes: 1));
      await cache.recordAccess(rel(fresh));

      // 300 cache bytes, limit 150 -> the two oldest go, fresh stays.
      final eviction = await cache.enforceLimit(150);
      expect(eviction.evictedRelPaths, [rel(old), rel(mid)]);
      expect(eviction.freedBytes, 200);
      expect(old.existsSync(), isFalse);
      expect(mid.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue);
      // The pack-owned file is not cache and survives untouched.
      expect(packFile.existsSync(), isTrue);
      expect((await cache.usage()).totalBytes, 100);
    });

    test('recordAccess makes a segment the most recently used', () async {
      final a = segment('ar.alafasy', '001001.mp3', 100);
      final b = segment('ar.alafasy', '001002.mp3', 100);
      await cache.recordAccess(rel(a));
      now = now.add(const Duration(minutes: 1));
      await cache.recordAccess(rel(b));
      now = now.add(const Duration(minutes: 1));
      // Playing a again must protect it: b is now the LRU entry.
      await cache.recordAccess(rel(a));
      final eviction = await cache.enforceLimit(150);
      expect(eviction.evictedRelPaths, [rel(b)]);
      expect(a.existsSync(), isTrue);
    });

    test('limit 0 means no limit and evicts nothing', () async {
      segment('ar.alafasy', '001001.mp3', 100);
      segment('ar.alafasy', '001002.mp3', 100);
      final eviction = await cache.enforceLimit(0);
      expect(eviction.evictedRelPaths, isEmpty);
      expect((await cache.usage()).fileCount, 2);
    });

    test('files without index entries fall back to modification time',
        () async {
      final older = segment('ar.alafasy', '001001.mp3', 100)
        ..setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(1000));
      final newer = segment('ar.alafasy', '001002.mp3', 100)
        ..setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(2000));
      final eviction = await cache.enforceLimit(150);
      expect(eviction.evictedRelPaths, [rel(older)]);
      expect(newer.existsSync(), isTrue);
    });
  });

  group('generic reciter pack model', () {
    Map<String, dynamic> audioPackJson({
      required String id,
      required String reciterId,
      bool archive = false,
    }) {
      return {
        'id': id,
        'type': 'audio',
        'channel': 'packs',
        'version': '1.0.0',
        'title': id,
        'description': 'test',
        'size_bytes': 3,
        'min_free_storage_mb': 1,
        'min_free_ram_mb': 0,
        'changelog': 'test',
        'bundled': false,
        'requires': <String>[],
        'files': <Map<String, dynamic>>[],
        if (!archive)
          'audio': {
            'reciter_id': reciterId,
            'segment_count': 3,
            'path_prefix': 'quran/audio/$reciterId/',
            'url_template': '{base_url}/{file_rel_path}',
            'hash_manifest': 'quran/${reciterId.replaceAll('.', '_')}_manifest.json',
            'default_mirrors': <String>[],
            'source_configured': false,
          },
        'archives': archive
            ? [
                {
                  'id': '$id-001',
                  'format': 'tar',
                  'parts': [
                    {
                      'name': '$id.tar',
                      'urls': ['https://example.invalid/$id.tar'],
                      'size_bytes': 3,
                      'sha256': 'b' * 64,
                    },
                  ],
                  'members': [
                    {
                      'archive_path': 'quran/audio/$reciterId/001/001001.mp3',
                      'target_path': 'quran/audio/$reciterId/001/001001.mp3',
                      'size_bytes': 3,
                      'sha256': 'c' * 64,
                    },
                  ],
                },
              ]
            : <Map<String, dynamic>>[],
      };
    }

    test('descriptor and archive packs resolve per reciter', () {
      final manifest = PackManifest.fromJson({
        'schema_version': 1,
        'manifest_version': 'test',
        'generated_at': '2026-12-29T00:00:00Z',
        'channel_versions': {
          'manifest': 'test',
          'models': 'test',
          'databases': 'test',
          'packs': 'test',
        },
        'packs': [
          audioPackJson(id: 'quran.audio.alafasy', reciterId: 'ar.alafasy'),
          audioPackJson(
            id: 'quran.audio.alafasy.archive',
            reciterId: 'ar.alafasy',
            archive: true,
          ),
          audioPackJson(id: 'quran.audio.walk', reciterId: 'en.walk'),
          audioPackJson(
            id: 'quran.audio.walk.archive',
            reciterId: 'en.walk',
            archive: true,
          ),
        ],
      });

      expect(manifest.audioDescriptorPacks.map((e) => e.id),
          ['quran.audio.alafasy', 'quran.audio.walk']);
      expect(manifest.audioArchivePacks.map((e) => e.id),
          ['quran.audio.alafasy.archive', 'quran.audio.walk.archive']);
      expect(
        manifest.audioDescriptorPackForReciter('en.walk')!.id,
        'quran.audio.walk',
      );
      expect(
        manifest.audioArchivePackForReciter('en.walk')!.id,
        'quran.audio.walk.archive',
      );
      expect(manifest.audioDescriptorPackForReciter('fr.none'), isNull);
      expect(manifest.audioArchivePackForReciter('fr.none'), isNull);

      final descriptor = manifest.packById('quran.audio.walk')!;
      expect(descriptor.isAudioDescriptorPack, isTrue);
      expect(descriptor.isAudioArchivePack, isFalse);
      expect(descriptor.audioReciterSlug, 'walk');
      expect(descriptor.audioReciterId, 'en.walk');
      final archive = manifest.packById('quran.audio.walk.archive')!;
      expect(archive.isAudioArchivePack, isTrue);
      expect(archive.audioReciterSlug, 'walk');
      // The archive's reciter comes from its member target paths.
      expect(archive.audioReciterId, 'en.walk');
    });

    test('the bundled manifest keeps exactly the Alafasy pair', () {
      final raw = jsonDecode(
        File('assets/data/liveflow_manifest.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final manifest = PackManifest.fromJson(raw);
      expect(manifest.audioDescriptorPacks.map((e) => e.id),
          ['quran.audio.alafasy']);
      expect(manifest.audioArchivePacks.map((e) => e.id),
          ['quran.audio.alafasy.archive']);
      expect(
        manifest.audioDescriptorPackForReciter('ar.alafasy')!.audio!.hashManifest,
        'quran/afasy_manifest.json',
      );
      expect(
        manifest.audioArchivePackForReciter('ar.alafasy')!.audioReciterId,
        'ar.alafasy',
      );
    });

    test('hash manifest paths: declared wins, legacy default, derived others',
        () {
      expect(
        QuranAudioService.hashManifestRelPathFor('ar.alafasy'),
        'quran/afasy_manifest.json',
      );
      expect(
        QuranAudioService.hashManifestRelPathFor('en.walk'),
        'quran/en_walk_manifest.json',
      );
      final spec = AudioPackSpec.fromJson(const {
        'reciter_id': 'en.walk',
        'hash_manifest': 'quran/custom_walk.json',
      });
      expect(
        QuranAudioService.hashManifestRelPathFor('en.walk', spec: spec),
        'quran/custom_walk.json',
      );
    });
  });

  group('QuranAudioService per-reciter manifests + cache flow', () {
    late Directory temp;
    late String dataRoot;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('liveflow_p2_audio_');
      dataRoot = p.join(temp.path, 'data');
      Directory(p.join(dataRoot, 'quran')).createSync(recursive: true);
    });

    tearDown(() async {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    QuranAudioService service({
      required AppSettings settings,
      AudioSegmentCache? cache,
      http.Client? client,
    }) {
      return QuranAudioService(
        dataRoot: dataRoot,
        contentProvider: () =>
            throw StateError('content DB not used by these tests'),
        downloadManager: DownloadManager(
          client: client ??
              MockClient((request) async => http.Response('nf', 404)),
        ),
        settingsProvider: () => settings,
        cache: cache,
      );
    }

    void writeManifest(String relPath, Map<String, List<int>> files) {
      final segments = <String, dynamic>{};
      files.forEach((rel, bytes) {
        segments[rel] = {
          'sha256': sha256.convert(bytes).toString(),
          'size_bytes': bytes.length,
        };
      });
      final file = File(p.joinAll([dataRoot, ...relPath.split('/')]));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode({'segments': segments}));
    }

    test('a second reciter loads its own manifest, invisible to the default',
        () async {
      final svc = service(
        settings: const AppSettings(
          quranAudioHashManifestUrl: 'https://mirror.example/afasy.json',
        ),
      );
      // No manifest on disk for en.walk, and the settings URL is the
      // DEFAULT reciter's: nothing is fetched for another reciter.
      expect(await svc.ensureHashManifest(reciterId: 'en.walk'), isFalse);
      // Once the reciter's own manifest exists on disk, it loads —
      // under its own derived path, keyed separately.
      final bytes = Uint8List.fromList(List.filled(64, 7));
      writeManifest('quran/en_walk_manifest.json', {
        'quran/audio/en.walk/001/001001.mp3': bytes,
      });
      final walk =
          await svc.loadHashManifest(reciterId: 'en.walk', reload: true);
      expect(walk.keys, ['quran/audio/en.walk/001/001001.mp3']);
      // The default reciter has no manifest on disk here: its view
      // stays empty instead of leaking the other reciter's entries.
      expect(await svc.loadHashManifest(), isEmpty);
    });

    test('mirror downloads feed the LRU cache and the limit evicts', () async {
      // Four 400 KB segments, cache limit 1 MiB (AppSettings carries
      // the raw value here; the UI only offers the documented steps).
      final server = LocalFileServer();
      await server.start();
      addTearDown(server.close);
      final segments = <AudioSegment>[];
      final manifestFiles = <String, List<int>>{};
      for (var i = 1; i <= 4; i++) {
        final bytes = Uint8List.fromList(List.filled(400 * 1024, i));
        final rel = 'quran/audio/ar.alafasy/001/00100$i.mp3';
        server.addFile('/$rel', bytes);
        manifestFiles[rel] = bytes;
        segments.add(AudioSegment(
          reciterId: 'ar.alafasy',
          ayahKey: '1:$i',
          fileRelPath: rel,
          startMs: 0,
          endMs: 1000,
        ));
      }
      writeManifest('quran/afasy_manifest.json', manifestFiles);
      final cache = AudioSegmentCache(
        dataRoot: dataRoot,
        packOwnedPaths: () async => {},
      );
      final svc = QuranAudioService(
        dataRoot: dataRoot,
        contentProvider: () =>
            throw StateError('content DB not used by these tests'),
        downloadManager: DownloadManager(),
        settingsProvider: () => AppSettings(
          quranAudioBaseUrl: server.baseUrl,
          audioCacheLimitMb: 1,
        ),
        cache: cache,
      );
      final result = await svc.downloadSegments(segments);
      expect(result.downloadedCount, 4);
      // 4 x 400 KB = 1.56 MiB > 1 MiB limit: the cache shrank back to
      // at most the limit, keeping the most recent segments.
      final usage = await cache.usage();
      expect(usage.totalBytes, lessThanOrEqualTo(1024 * 1024));
      expect(usage.fileCount, 2);
    });
  });

  group('storage discipline regressions', () {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    late Directory temp;
    late LocalFileServer server;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('liveflow_p2_store_');
      server = LocalFileServer();
      await server.start();
    });

    tearDown(() async {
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

    test('integrity checker still separates ok / mismatch / missing', () async {
      final dir = Directory(p.join(temp.path, 'integrity'))..createSync();
      final bytes = utf8.encode('phase2 integrity fixture');
      final file = File(p.join(dir.path, 'data', 'a.txt'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      Pack packWith(List<DirectFile> files) => Pack(
            id: 'fixture.integrity',
            type: 'data',
            channel: 'data',
            version: '1.0.0',
            title: 'fixture',
            description: '',
            sizeBytes: bytes.length,
            minFreeStorageMb: 0,
            minFreeRamMb: 0,
            changelog: '',
            bundled: false,
            requires: const [],
            archives: const [],
            files: files,
          );
      final good = DirectFile(
        targetPath: 'data/a.txt',
        urls: const ['https://example.invalid/a'],
        sizeBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
      final checker = PackIntegrityChecker(dataRoot: dir.path);
      expect((await checker.verify(packWith([good]))).status,
          PackIntegrityStatus.ok);
      await file.writeAsBytes(utf8.encode('tampered'));
      final bad = await checker.verify(packWith([good]));
      expect(bad.status, PackIntegrityStatus.mismatch);
      expect(bad.detail, 'data/a.txt');
      await file.delete();
      expect((await checker.verify(packWith([good]))).status,
          PackIntegrityStatus.missing);
    });

    test('deletePack still refuses while a dependent pack is installed',
        () async {
      Map<String, dynamic> packJson({
        required String id,
        required List<Map<String, dynamic>> files,
        List<String> requires = const [],
      }) =>
          {
            'id': id,
            'type': 'database',
            'channel': 'databases',
            'version': '1.0.0',
            'title': 'Pack $id',
            'description': 'test',
            'size_bytes':
                files.fold<int>(0, (s, f) => s + (f['size_bytes'] as int)),
            'min_free_storage_mb': 1,
            'min_free_ram_mb': 0,
            'changelog': 'test',
            'bundled': false,
            'requires': requires,
            'archives': <Map<String, dynamic>>[],
            'files': files,
          };
      Map<String, dynamic> file(String path, List<int> bytes, String target) {
        server.addFile(path, bytes);
        return {
          'target_path': target,
          'urls': ['${server.baseUrl}$path'],
          'size_bytes': bytes.length,
          'sha256': sha256Bytes(bytes),
        };
      }

      final base = Pack.fromJson(packJson(
        id: 'p2.base',
        files: [file('/p2base.db', utf8.encode('base'), 'databases/p2.db')],
      ));
      final dependent = Pack.fromJson(packJson(
        id: 'p2.dependent',
        requires: ['p2.base'],
        files: [file('/p2dep.db', utf8.encode('dep'), 'databases/p2dep.db')],
      ));
      final services = await bootstrap();
      await services.installPack(base);
      await services.installPack(dependent);
      expect(await services.packsRequiring('p2.base'), ['p2.dependent']);
      await expectLater(
        services.deletePack('p2.base'),
        throwsA(isA<PackInstallException>()),
      );
      expect(await services.installedVersions(),
          {'p2.base': '1.0.0', 'p2.dependent': '1.0.0'});
      await services.deletePack('p2.dependent');
      await services.deletePack('p2.base');
      expect(await services.installedVersions(), isEmpty);
      await services.shutdown();
    });

    test('archive pack files are pack property, mirror files are cache',
        () async {
      final services = await bootstrap();
      // Install the bundled Alafasy archive descriptor as an installed
      // pack row (metadata only; the member file below stands in for
      // the archive payload on disk).
      final archivePack =
          services.bundledManifest.packById('quran.audio.alafasy.archive')!;
      await services.db.upsertInstalledPack(
        packId: archivePack.id,
        version: archivePack.version,
        channel: archivePack.channel,
        sizeBytes: archivePack.sizeBytes,
        manifestJson: jsonEncode(archivePack.toJson()),
      );
      final memberRel =
          archivePack.archives.first.members.first.targetPath;
      final memberFile =
          File(p.joinAll([services.dataRoot, ...memberRel.split('/')]));
      memberFile.parent.createSync(recursive: true);
      memberFile.writeAsBytesSync(Uint8List(2048));
      // A mirror-downloaded segment next to it: same reciter tree,
      // but no pack member covers it.
      final mirrorFile = File(p.join(
        services.dataRoot,
        'quran',
        'audio',
        'ar.alafasy',
        '999',
        '999999.mp3',
      ));
      mirrorFile.parent.createSync(recursive: true);
      mirrorFile.writeAsBytesSync(Uint8List(1024));

      final owned = await services.packOwnedAudioPaths();
      expect(owned, contains(memberRel));
      expect(
        owned,
        isNot(contains('quran/audio/ar.alafasy/999/999999.mp3')),
      );
      final cacheUsage = await services.audioCache.usage();
      expect(cacheUsage.fileCount, 1);
      expect(cacheUsage.totalBytes, 1024);

      final usage = await services.storageUsage();
      expect(usage.audioCacheMb, closeTo(1024 / (1024 * 1024), 0.0001));
      // The archive member counts as pack storage, the mirror segment
      // only as cache — no double counting in the used total.
      expect(usage.packsMb, greaterThanOrEqualTo(2048 / (1024 * 1024)));
      expect(
        usage.usedMb,
        closeTo(
          usage.packsMb + usage.databaseMb + usage.cacheMb + usage.audioCacheMb,
          0.0000001,
        ),
      );
      await services.shutdown();
    });
  });
}
