import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/settings/app_settings.dart';
import 'package:liveflow/core/update/update_engine.dart';

import 'test_helpers.dart';

Map<String, dynamic> _packJson({
  String id = 'pack.demo',
  String type = 'pack',
  String channel = 'packs',
  String version = '1.0.0',
  int sizeBytes = 100,
  int minFreeStorageMb = 10,
  int minFreeRamMb = 0,
  bool bundled = false,
  List<String> requires = const [],
  String changelog = 'notes',
  Map<String, dynamic>? audio,
  List<Map<String, dynamic>> archives = const [],
}) {
  return {
    'id': id,
    'type': type,
    'channel': channel,
    'version': version,
    'title': 'Demo $id',
    'description': 'demo',
    'size_bytes': sizeBytes,
    'min_free_storage_mb': minFreeStorageMb,
    'min_free_ram_mb': minFreeRamMb,
    'changelog': changelog,
    'bundled': bundled,
    'requires': requires,
    'archives': archives,
    'files': <Map<String, dynamic>>[],
    'audio': ?audio,
  };
}

PackManifest _manifest(List<Map<String, dynamic>> packs, {String version = '2026.1.0'}) {
  final map = {
    'schema_version': 1,
    'manifest_version': version,
    'generated_at': '2026-01-01T00:00:00Z',
    'release_tag': 'test',
    'channel_versions': {
      'manifest': '2026.1.0',
      'models': '1.0.0',
      'databases': '1.0.0',
      'packs': '1.0.0',
    },
    'packs': packs,
  };
  // Round-trip through the real parser so generated fixtures are valid.
  final parsed = PackManifest.parse(jsonEncode(map));
  expect(parsed.toJson()['packs'], hasLength(packs.length));
  return parsed;
}

void main() {
  group('AppSettings.quranAudioMirrorConfigured', () {
    test('follows the QuranAudioService parsing rule', () {
      expect(const AppSettings().quranAudioMirrorConfigured, isFalse);
      expect(const AppSettings(quranAudioBaseUrl: '   ').quranAudioMirrorConfigured, isFalse);
      expect(const AppSettings(quranAudioBaseUrl: 'ftp://mirror.test').quranAudioMirrorConfigured, isFalse);
      expect(const AppSettings(quranAudioBaseUrl: 'mirror.test/files').quranAudioMirrorConfigured, isFalse);
      expect(const AppSettings(quranAudioBaseUrl: 'https://mirror.test/files').quranAudioMirrorConfigured, isTrue);
      expect(const AppSettings(quranAudioBaseUrl: 'http://mirror.test').quranAudioMirrorConfigured, isTrue);
      expect(
        const AppSettings(quranAudioBaseUrl: 'junk, https://mirror.test/files').quranAudioMirrorConfigured,
        isTrue,
      );
      expect(
        const AppSettings(quranAudioBaseUrl: 'https://a.test\nhttps://b.test').quranAudioMirrorConfigured,
        isTrue,
      );
    });
  });

  group('compareVersions', () {
    test('compares versions numerically', () {
      expect(compareVersions('1.10.0', '1.9.0'), greaterThan(0));
      expect(compareVersions('1.9.0', '1.10.0'), lessThan(0));
      expect(compareVersions('1.0', '1.0.0'), 0);
      expect(compareVersions('2.0.0', '1.99.99'), greaterThan(0));
      expect(compareVersions('1.0.0', '1.0.1'), lessThan(0));
    });
  });

  group('UpdateEngine.diff', () {
    final engine = UpdateEngine();
    final device = testDevice(freeStorageMb: 20000, availableRamMb: 5000);

    test('classifies new packs, updates and up-to-date entries', () {
      final remote = _manifest([
        _packJson(id: 'pack.new', version: '1.0.0'),
        _packJson(id: 'pack.update', version: '1.1.0'),
        _packJson(id: 'pack.same', version: '2.0.0'),
        _packJson(id: 'pack.bundled', version: '9.9.9', bundled: true),
      ]);
      final plan = engine.diff(
        remote: remote,
        installedVersions: const {'pack.update': '1.0.0', 'pack.same': '2.0.0'},
        device: device,
      );
      final kinds = {for (final item in plan.items) item.pack.id: item.kind};
      expect(kinds['pack.new'], UpdateKind.newPack);
      expect(kinds['pack.update'], UpdateKind.update);
      expect(kinds['pack.same'], UpdateKind.upToDate);
      expect(kinds['pack.bundled'], UpdateKind.upToDate);
      expect(plan.updates.map((i) => i.pack.id), ['pack.new', 'pack.update']);
      expect(plan.totalDownloadBytes, 200);
      expect(plan.totalStorageNeededMb, 20);
      expect(plan.upToDate, isFalse);
      for (final item in plan.items.where((i) => i.hasUpdate)) {
        expect(item.canInstall, isTrue);
        expect(item.blockedReason, isNull);
      }
    });

    test('counts updates per channel (manifest, models, databases, packs)', () {
      final remote = _manifest([
        _packJson(id: 'manifest.app', type: 'schema', channel: 'manifest', version: '2.0.0'),
        _packJson(id: 'model.gemma', type: 'model', channel: 'models', version: '2.0.0'),
        _packJson(id: 'db.core', type: 'database', channel: 'databases', version: '2.0.0'),
        _packJson(id: 'pack.voice', type: 'voice', channel: 'packs', version: '2.0.0'),
        _packJson(id: 'pack.old', type: 'pack', channel: 'packs', version: '2.0.0'),
      ]);
      final plan = engine.diff(
        remote: remote,
        installedVersions: const {'pack.old': '2.0.0'},
        device: device,
      );
      expect(plan.channelVersions.keys.toSet(), packChannels);
      expect(plan.updateCountByChannel, {
        'manifest': 1,
        'models': 1,
        'databases': 1,
        'packs': 1,
      });
      expect(plan.updatesForChannel('models').single.pack.id, 'model.gemma');
      expect(plan.updates, hasLength(4));
    });

    test('reports up to date when everything is installed', () {
      final remote = _manifest([_packJson(id: 'pack.same', version: '2.0.0')]);
      final plan = engine.diff(
        remote: remote,
        installedVersions: const {'pack.same': '2.0.0'},
        device: device,
      );
      expect(plan.upToDate, isTrue);
      expect(plan.updates, isEmpty);
      expect(plan.totalDownloadBytes, 0);
    });

    test('blocks updates on RAM, storage and missing requirements', () {
      final remote = _manifest([
        _packJson(id: 'pack.storage', minFreeStorageMb: 5000),
        _packJson(id: 'pack.ram', minFreeRamMb: 6000),
        _packJson(id: 'pack.needs', requires: ['pack.base']),
      ]);

      final lowStorage = engine.diff(
        remote: remote,
        installedVersions: const {'pack.base': '1.0.0'},
        device: testDevice(freeStorageMb: 10, availableRamMb: 5000),
      );
      final storageItem = lowStorage.items.firstWhere((i) => i.pack.id == 'pack.storage');
      expect(storageItem.storageOk, isFalse);
      expect(storageItem.blockedReason, 'storage');
      expect(storageItem.canInstall, isFalse);

      final lowRam = engine.diff(
        remote: remote,
        installedVersions: const {'pack.base': '1.0.0'},
        device: testDevice(freeStorageMb: 20000, availableRamMb: 100),
      );
      final ramItem = lowRam.items.firstWhere((i) => i.pack.id == 'pack.ram');
      expect(ramItem.ramOk, isFalse);
      expect(ramItem.blockedReason, 'ram');

      final missingRequirement = engine.diff(
        remote: remote,
        installedVersions: const {},
        device: device,
      );
      final needsItem = missingRequirement.items.firstWhere((i) => i.pack.id == 'pack.needs');
      expect(needsItem.requiresSatisfied, isFalse);
      expect(needsItem.missingRequirements, ['pack.base']);
      expect(needsItem.blockedReason, 'requires');

      final satisfied = engine.diff(
        remote: remote,
        installedVersions: const {'pack.base': '1.0.0'},
        device: device,
      );
      expect(satisfied.items.firstWhere((i) => i.pack.id == 'pack.needs').canInstall, isTrue);
    });

    test('blocks lazy audio packs when no Quran audio mirror is configured', () {
      final remote = _manifest([
        _packJson(
          id: 'quran.audio.alafasy',
          type: 'audio',
          audio: const {'reciter_id': 'ar.alafasy', 'segment_count': 6236},
        ),
        _packJson(
          id: 'quran.audio.alafasy.archive',
          type: 'audio',
          archives: [
            {
              'id': 'quran-audio-alafasy-001',
              'format': 'tar',
              'parts': [
                {
                  'name': 'afasy-audio-001.tar',
                  'urls': ['https://example.test/afasy-audio-001.tar'],
                  'size_bytes': 100,
                  'sha256': 'a' * 64,
                },
              ],
              'members': [
                {
                  'archive_path': 'quran/audio/ar.alafasy/1/ayat1.mp3',
                  'target_path': 'quran/audio/ar.alafasy/1/ayat1.mp3',
                  'size_bytes': 100,
                  'sha256': 'b' * 64,
                },
              ],
            },
          ],
        ),
      ]);

      final noMirror = engine.diff(
        remote: remote,
        installedVersions: const {},
        device: device,
        quranAudioMirrorConfigured: false,
      );
      final lazy = noMirror.items.firstWhere((i) => i.pack.id == 'quran.audio.alafasy');
      expect(lazy.mirrorOk, isFalse);
      expect(lazy.canInstall, isFalse);
      expect(lazy.blockedReason, 'mirror');
      // The archive pack installs via the PackInstaller: unaffected.
      final archive = noMirror.items.firstWhere((i) => i.pack.id == 'quran.audio.alafasy.archive');
      expect(archive.mirrorOk, isTrue);
      expect(archive.canInstall, isTrue);
      expect(archive.blockedReason, isNull);

      final withMirror = engine.diff(
        remote: remote,
        installedVersions: const {},
        device: device,
        quranAudioMirrorConfigured: true,
      );
      final lazyOk = withMirror.items.firstWhere((i) => i.pack.id == 'quran.audio.alafasy');
      expect(lazyOk.mirrorOk, isTrue);
      expect(lazyOk.canInstall, isTrue);
      expect(lazyOk.blockedReason, isNull);

      // Default keeps the previous behaviour (no mirror gating).
      final byDefault = engine.diff(remote: remote, installedVersions: const {}, device: device);
      expect(byDefault.items.firstWhere((i) => i.pack.id == 'quran.audio.alafasy').canInstall, isTrue);
    });

    test('works against the checked-in fixture manifests', () async {
      final v1 = PackManifest.parse(await readFixture('manifests/manifest_v1.json'));
      final v2 = PackManifest.parse(await readFixture('manifests/manifest_v2.json'));
      final fresh = engine.diff(remote: v1, installedVersions: const {}, device: device);
      expect(fresh.updates.single.pack.version, '1.0.0');
      expect(fresh.updates.single.kind, UpdateKind.newPack);

      final updated = engine.diff(
        remote: v2,
        installedVersions: const {'pack.fixture': '1.0.0'},
        device: device,
      );
      final item = updated.updates.single;
      expect(item.kind, UpdateKind.update);
      expect(item.currentVersion, '1.0.0');
      expect(item.pack.version, '1.1.0');
      expect(item.pack.changelog, 'Updated fixture payload.');
      expect(updated.manifestVersion, '2026.12.26.2');
      expect(updated.channelVersions['packs'], '1.1.0');
    });
  });

  group('UpdateService (HTTP/ETag)', () {
    test('fetches a manifest, forwards headers and returns the ETag', () async {
      final body = await readFixture('manifests/manifest_v2.json');
      http.BaseRequest? seen;
      final service = UpdateService(client: MockClient((request) async {
        seen = request;
        return http.Response(body, 200, headers: {'etag': 'W/"v2"'});
      }));

      final result = await service.fetchManifest(
        url: 'https://example.test/manifest.json',
        headers: {'Authorization': 'Bearer abc'},
      );
      expect(result.notModified, isFalse);
      expect(result.manifest!.manifestVersion, '2026.12.26.2');
      expect(result.etag, 'W/"v2"');
      expect(result.rawBody, body);
      expect(seen!.headers['Authorization'], 'Bearer abc');
      expect(seen!.headers['Accept'], 'application/json');
      expect(seen!.headers.containsKey('If-None-Match'), isFalse);
      service.close();
    });

    test('sends If-None-Match and treats 304 as not modified', () async {
      http.BaseRequest? seen;
      final service = UpdateService(client: MockClient((request) async {
        seen = request;
        return http.Response('', 304, headers: {'etag': 'W/"v2"'});
      }));
      final result = await service.fetchManifest(
        url: 'https://example.test/manifest.json',
        etag: 'W/"v2"',
      );
      expect(result.notModified, isTrue);
      expect(result.manifest, isNull);
      expect(result.etag, 'W/"v2"');
      expect(seen!.headers['If-None-Match'], 'W/"v2"');
      service.close();
    });

    test('surfaces HTTP status codes (401/404) and invalid payloads', () async {
      for (final status in [401, 404, 500]) {
        final service = UpdateService(
          client: MockClient((request) async => http.Response('denied', status)),
        );
        await expectLater(
          service.fetchManifest(url: 'https://example.test/manifest.json'),
          throwsA(isA<UpdateException>().having((e) => e.statusCode, 'statusCode', status)),
        );
        service.close();
      }

      final invalid = UpdateService(
        client: MockClient((request) async => http.Response('not json', 200)),
      );
      await expectLater(
        invalid.fetchManifest(url: 'https://example.test/manifest.json'),
        throwsA(isA<PackManifestException>()),
      );
      invalid.close();
    });

    test('surfaces offline/network errors and invalid URLs as UpdateException', () async {
      final offline = UpdateService(
        client: MockClient((request) async => throw const SocketException('offline')),
      );
      await expectLater(
        offline.fetchManifest(url: 'https://example.test/manifest.json'),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('Offline'))),
      );
      offline.close();

      final service = UpdateService(client: MockClient((request) async => http.Response('{}', 200)));
      await expectLater(
        service.fetchManifest(url: 'not a url'),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('Invalid manifest URL'))),
      );
      service.close();
    });
  });
}
