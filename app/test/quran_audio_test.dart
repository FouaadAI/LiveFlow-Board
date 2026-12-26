import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/audio/audio_playback_backend.dart';
import 'package:liveflow/core/audio/mushaf_audio_controller.dart';
import 'package:liveflow/core/audio/quran_audio_service.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/settings/app_settings.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class FakeAudioBackend implements AudioPlaybackBackend {
  final StreamController<void> _completed = StreamController<void>.broadcast();
  final StreamController<String> _errors = StreamController<String>.broadcast();
  final List<String> played = [];
  int pauseCount = 0;
  int resumeCount = 0;
  int stopCount = 0;
  int seekMs = 0;
  int position = 0;
  int duration = 2000;
  bool unavailable = false;

  @override
  Stream<void> get onCompleted => _completed.stream;

  @override
  Stream<String> get onError => _errors.stream;

  @override
  Future<void> play(String path) async {
    if (unavailable) {
      throw AudioPlaybackUnavailableException('NO_PLATFORM_AUDIO_CHANNEL');
    }
    played.add(path);
  }

  @override
  Future<void> pause() async => pauseCount++;

  @override
  Future<void> resume() async => resumeCount++;

  @override
  Future<void> stop() async => stopCount++;

  @override
  Future<void> seek(int positionMs) async => seekMs = positionMs;

  @override
  Future<int> positionMs() async => position;

  @override
  Future<int> durationMs() async => duration;

  void complete() => _completed.add(null);

  void fail(String message) => _errors.add(message);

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
    'ayah_count': 3,
    'start_page': 1,
  });
  for (var i = 1; i <= 3; i++) {
    await db.insert('quran_ayahs', {
      'id': i,
      'surah_number': 1,
      'ayah_number': i,
      'ayah_key': '1:$i',
      'text_uthmani': 'آية $i',
      'text_simple': 'ayah $i',
      'page_number': 1,
      'juz_number': 1,
    });
    await db.insert('quran_audio_segments', {
      'reciter_id': 'ar.alafasy',
      'ayah_key': '1:$i',
      'file_rel_path': 'quran/audio/ar.alafasy/1/ayat$i.mp3',
      'start_ms': 0,
      'end_ms': 0,
    });
  }
  await db.insert('reciters', {
    'reciter_id': 'ar.alafasy',
    'name_ar': 'مشاري العفاسي',
    'name_en': 'Alafasy',
    'style': 'audio',
    'bitrate_kbps': 64,
    'is_downloaded': 0,
  });
  await db.close();
}

void main() {
  sqfliteFfiInit();
  late Directory temp;
  late ContentRepository content;
  late FakeAudioBackend backend;
  late List<http.BaseRequest> requests;
  late Map<String, List<int>> remoteFiles;
  late AppSettings settings;
  late QuranAudioService audio;
  late MushafAudioController player;

  final bytes1 = utf8.encode('mp3-ayat-1');
  final bytes2 = utf8.encode('mp3-ayat-2-longer');
  final bytes3 = utf8.encode('mp3-ayat-3');

  String rel(int ayah) => 'quran/audio/ar.alafasy/1/ayat$ayah.mp3';

  Future<void> writeManifest({String? overrideShaForAyah1}) async {
    final manifest = {
      'segments': {
        rel(1): {
          'sha256': overrideShaForAyah1 ?? sha256Bytes(bytes1),
          'size_bytes': bytes1.length,
        },
        rel(2): {'sha256': sha256Bytes(bytes2), 'size_bytes': bytes2.length},
        rel(3): {'sha256': sha256Bytes(bytes3), 'size_bytes': bytes3.length},
      },
    };
    final file = File(p.join(temp.path, 'data', 'quran', 'afasy_manifest.json'));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(manifest));
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_audio_');
    final contentDir = p.join(temp.path, 'data', 'databases');
    await _createSacredDb(contentDir);
    content = await ContentRepository.open(
      contentDir: contentDir,
      factory: databaseFactoryFfi,
    );
    backend = FakeAudioBackend();
    requests = [];
    remoteFiles = {
      '/${rel(1)}': bytes1,
      '/${rel(2)}': bytes2,
      '/${rel(3)}': bytes3,
    };
    settings = const AppSettings(
      quranAudioBaseUrl: 'https://mirror.example',
      quranAudioHashManifestUrl: 'https://mirror.example/quran/afasy_manifest.json',
    );
    final client = MockClient((request) async {
      requests.add(request);
      final bytes = remoteFiles[request.url.path];
      if (bytes == null) return http.Response('not found', 404);
      final range = request.headers['Range'] ?? request.headers['range'];
      if (range != null && range.startsWith('bytes=')) {
        final start = int.parse(range.substring('bytes='.length).split('-').first);
        if (start >= bytes.length) return http.Response('', 416);
        final slice = bytes.sublist(start);
        return http.Response.bytes(slice, 206, headers: {
          'content-range': 'bytes $start-${bytes.length - 1}/${bytes.length}',
          'content-length': '${slice.length}',
        });
      }
      return http.Response.bytes(bytes, 200, headers: {
        'content-length': '${bytes.length}',
      });
    });
    audio = QuranAudioService(
      dataRoot: p.join(temp.path, 'data'),
      contentProvider: () => content,
      downloadManager: DownloadManager(client: client),
      settingsProvider: () => settings,
    );
    player = MushafAudioController(
      contentProvider: () => content,
      audioService: audio,
      backend: backend,
      positionPolling: false,
    );
  });

  tearDown(() async {
    player.dispose();
    await content.close();
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test('segments and reciters are read from sacred_islam.db', () async {
    final segments = await content.getAudioSegmentsForSurah(1);
    expect(segments.map((s) => s.ayahKey), ['1:1', '1:2', '1:3']);
    expect(segments.first.fileRelPath, rel(1));
    final reciters = await content.listReciters();
    expect(reciters.single.reciterId, 'ar.alafasy');
    expect(reciters.single.nameEn, 'Alafasy');
    expect((await content.getAyah('1:2'))!.textUthmani, 'آية 2');
  });

  test('missing audio yields a clear status instead of a silent error', () async {
    await writeManifest();
    await player.loadSurah(1);
    expect(player.segments, hasLength(3));
    expect(player.surahStatus!.installed, 0);
    expect(player.surahStatus!.total, 3);
    expect(player.surahStatus!.bytesTotal, bytes1.length + bytes2.length + bytes3.length);
    expect(player.surahStatus!.sourceConfigured, isTrue);
    expect(player.surahStatus!.hashManifestAvailable, isTrue);

    final started = await player.play();
    expect(started, isFalse);
    expect(player.state, MushafAudioState.missing);
    expect(player.statusKey, 'mushaf.audio_missing');
    expect(backend.played, isEmpty);
    expect(requests, isEmpty);
  });

  test('missing mirror configuration is reported explicitly', () async {
    settings = const AppSettings();
    await writeManifest();
    await player.loadSurah(1);
    expect(player.surahStatus!.sourceConfigured, isFalse);
    expect(await player.play(), isFalse);
    expect(player.statusKey, 'mushaf.audio_source_missing');
    expect(await player.downloadCurrentAyah(), isFalse);
    expect(player.statusKey, 'mushaf.audio_source_missing');
    expect(requests, isEmpty);
  });

  test('missing hash manifest refuses the download', () async {
    settings = const AppSettings(quranAudioBaseUrl: 'https://mirror.example');
    await player.loadSurah(1);
    expect(player.surahStatus!.hashManifestAvailable, isFalse);
    expect(await player.downloadCurrentAyah(), isFalse);
    expect(player.statusKey, 'mushaf.audio_hash_missing');
    expect(requests, isEmpty);
    expect(File(audio.localPathFor(player.segments.first)).existsSync(), isFalse);
  });

  test('SHA-256 mismatch rejects the download and leaves no file behind', () async {
    await writeManifest(overrideShaForAyah1: 'a' * 64);
    await player.loadSurah(1);
    final ok = await player.downloadCurrentAyah();
    expect(ok, isFalse);
    expect(player.state, MushafAudioState.error);
    expect(player.statusKey, 'mushaf.audio_hash_mismatch');
    expect(player.statusArgs['file'], rel(1));
    final local = File(audio.localPathFor(player.segments.first));
    expect(local.existsSync(), isFalse);
    expect(File('${local.path}.part').existsSync(), isFalse);
    expect(await player.play(), isFalse);
    expect(backend.played, isEmpty);
  });

  test('successful download verifies hashes and plays the local file', () async {
    await writeManifest();
    await player.loadSurah(1);
    expect(await player.downloadCurrentSurah(), isTrue);
    expect(player.statusKey, 'mushaf.audio_download_done');
    expect(player.surahStatus!.installed, 3);
    expect(player.surahStatus!.bytesInstalled, bytes1.length + bytes2.length + bytes3.length);
    for (final segment in player.segments) {
      expect(File(audio.localPathFor(segment)).existsSync(), isTrue);
    }
    expect(await audio.verifySegment(player.segments.first), isTrue);

    expect(await player.play(), isTrue);
    expect(player.state, MushafAudioState.playing);
    expect(backend.played, [audio.localPathFor(player.segments.first)]);

    // Completion advances to the next ayah and keeps playing.
    backend.complete();
    await pumpEventQueue();
    expect(player.currentAyahKey, '1:2');
    expect(player.state, MushafAudioState.playing);
    expect(backend.played.last, audio.localPathFor(player.segments[1]));

    // Pause / resume / seek.
    await player.pause();
    expect(player.state, MushafAudioState.paused);
    expect(backend.pauseCount, 1);
    await player.resume();
    expect(player.state, MushafAudioState.playing);
    expect(backend.resumeCount, 1);
    await player.seek(500);
    expect(backend.seekMs, 500);
    expect(player.positionMs, 500);

    // Repeat one replays the same ayah on completion.
    player.cycleRepeat();
    expect(player.repeatMode, MushafRepeatMode.one);
    backend.complete();
    await pumpEventQueue();
    expect(player.currentAyahKey, '1:2');
    expect(backend.played.last, audio.localPathFor(player.segments[1]));

    // Repeat all wraps from the last ayah to the first.
    player.cycleRepeat();
    expect(player.repeatMode, MushafRepeatMode.all);
    await player.next();
    expect(player.currentAyahKey, '1:3');
    await player.play();
    backend.complete();
    await pumpEventQueue();
    expect(player.currentAyahKey, '1:1');
    expect(player.state, MushafAudioState.playing);

    // Stop resets playback.
    await player.stop();
    expect(player.state, MushafAudioState.idle);
    expect(player.positionMs, 0);
  });

  test('repeat off stops at the end of the surah', () async {
    await writeManifest();
    await player.loadSurah(1, initialAyah: 3);
    expect(await player.downloadCurrentAyah(), isTrue);
    expect(await player.play(), isTrue);
    backend.complete();
    await pumpEventQueue();
    expect(player.state, MushafAudioState.idle);
    expect(player.currentAyahKey, '1:3');
  });

  test('resumes an interrupted .part download with HTTP Range', () async {
    await writeManifest();
    await player.loadSurah(1);
    final local = audio.localPathFor(player.segments.first);
    final part = File('$local.part');
    part.parent.createSync(recursive: true);
    part.writeAsBytesSync(bytes1.sublist(0, 4));

    expect(await player.downloadCurrentAyah(), isTrue);
    expect(requests, hasLength(1));
    expect(requests.first.headers['Range'] ?? requests.first.headers['range'], 'bytes=4-');
    expect(File(local).readAsBytesSync(), bytes1);
    expect(part.existsSync(), isFalse);
  });

  test('corrupt local file is detected and re-downloaded', () async {
    await writeManifest();
    await player.loadSurah(1);
    final local = File(audio.localPathFor(player.segments.first));
    local.parent.createSync(recursive: true);
    local.writeAsBytesSync(utf8.encode('corrupt'));
    expect(await audio.verifySegment(player.segments.first), isFalse);

    expect(await player.downloadCurrentAyah(), isTrue);
    expect(local.readAsBytesSync(), bytes1);
    expect(requests, hasLength(1));
  });

  test('playback backend unavailable is reported honestly', () async {
    await writeManifest();
    await player.loadSurah(1);
    expect(await player.downloadCurrentAyah(), isTrue);
    backend.unavailable = true;
    expect(await player.play(), isFalse);
    expect(player.state, MushafAudioState.unavailable);
    expect(player.statusKey, 'mushaf.audio_playback_unavailable');
  });

  test('audio pack metadata parses and validates', () {
    final pack = Pack.fromJson({
      'id': 'quran.audio.alafasy',
      'type': 'audio',
      'channel': 'packs',
      'version': '1.0.0',
      'title': 'Quran audio',
      'description': 'test',
      'size_bytes': 0,
      'min_free_storage_mb': 0,
      'min_free_ram_mb': 0,
      'changelog': 'test',
      'bundled': false,
      'requires': ['db.content'],
      'archives': [],
      'files': [],
      'audio': {
        'reciter_id': 'ar.alafasy',
        'segment_count': 6236,
        'path_prefix': 'quran/audio/ar.alafasy/',
        'hash_manifest': 'quran/afasy_manifest.json',
        'url_template': '{base_url}/{file_rel_path}',
        'default_mirrors': [],
        'source_configured': false,
      },
    });
    expect(pack.type, 'audio');
    expect(pack.hasDownloadPayload, isTrue);
    expect(pack.audio!.reciterId, 'ar.alafasy');
    expect(pack.audio!.defaultMirrors, isEmpty);
    expect(pack.audio!.sourceConfigured, isFalse);
    expect(pack.toJson()['audio'], isA<Map<String, dynamic>>());
  });
}
