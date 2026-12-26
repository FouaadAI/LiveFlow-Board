import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/content_repository.dart';
import '../download/download_manager.dart';
import '../download/pack_manifest.dart';
import '../settings/app_settings.dart';

class QuranAudioException implements Exception {
  QuranAudioException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'QuranAudioException($code: $message)';
}

/// No mirror base URL is configured (assets-v1 ships no Quran audio source).
class QuranAudioSourceMissingException extends QuranAudioException {
  QuranAudioSourceMissingException()
      : super(
          'AUDIO_SOURCE_NOT_CONFIGURED',
          'No Quran audio mirror configured. Set a base URL in Settings > Quran audio.',
        );
}

/// The SHA-256 hash manifest or an entry for a segment is missing.
class QuranAudioHashMissingException extends QuranAudioException {
  QuranAudioHashMissingException(String detail)
      : super(
          'AUDIO_HASH_MISSING',
          'No SHA-256 hash manifest entry ($detail); download refused for safety.',
        );
}

/// A downloaded audio file did not match its expected SHA-256.
class QuranAudioHashMismatchException extends QuranAudioException {
  QuranAudioHashMismatchException({
    required this.file,
    required this.expected,
    required this.actual,
  }) : super(
          'AUDIO_HASH_MISMATCH',
          'SHA-256 mismatch for audio file $file',
        );

  final String file;
  final String expected;
  final String actual;
}

class AudioHashEntry {
  const AudioHashEntry({required this.sha256, required this.sizeBytes});

  final String sha256;
  final int sizeBytes;
}

class AudioSegmentStatus {
  const AudioSegmentStatus({
    required this.segment,
    required this.localPath,
    required this.installed,
    this.hashKnown = false,
  });

  final AudioSegment segment;
  final String localPath;
  final bool installed;
  final bool hashKnown;
}

class QuranAudioSurahStatus {
  const QuranAudioSurahStatus({
    required this.surahNumber,
    required this.reciterId,
    required this.total,
    required this.installed,
    required this.bytesInstalled,
    required this.bytesTotal,
    required this.sourceConfigured,
    required this.hashManifestAvailable,
  });

  final int surahNumber;
  final String reciterId;
  final int total;
  final int installed;
  final int bytesInstalled;
  final int bytesTotal;
  final bool sourceConfigured;
  final bool hashManifestAvailable;

  bool get allInstalled => total > 0 && installed == total;
  bool get anyInstalled => installed > 0;
}

class QuranAudioOverview {
  const QuranAudioOverview({
    required this.reciterId,
    required this.segmentCount,
    required this.installedCount,
    required this.bytesInstalled,
    required this.bytesTotal,
    required this.hashManifestAvailable,
    required this.hashManifestEntries,
    required this.sourceConfigured,
  });

  final String reciterId;
  final int segmentCount;
  final int installedCount;
  final int bytesInstalled;
  final int bytesTotal;
  final bool hashManifestAvailable;
  final int hashManifestEntries;
  final bool sourceConfigured;

  bool get allInstalled => segmentCount > 0 && installedCount == segmentCount;
}

class QuranAudioProgress {
  const QuranAudioProgress({
    required this.fileIndex,
    required this.fileCount,
    required this.fileRelPath,
    required this.downloadedBytes,
    required this.totalBytes,
  });

  final int fileIndex;
  final int fileCount;
  final String fileRelPath;
  final int downloadedBytes;
  final int totalBytes;

  double get fraction => totalBytes <= 0 ? 0 : (downloadedBytes / totalBytes).clamp(0, 1);
  int get percent => (fraction * 100).floor();
}

class QuranAudioDownloadResult {
  const QuranAudioDownloadResult({
    required this.segmentCount,
    required this.downloadedCount,
    required this.skippedCount,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.targets,
  });

  final int segmentCount;
  final int downloadedCount;
  final int skippedCount;
  final int downloadedBytes;
  final int totalBytes;
  final List<String> targets;
}

/// Offline-first Quran audio store backed by `quran_audio_segments`.
///
/// Local files live under `<dataRoot>/<file_rel_path>` (for example
/// `quran/audio/ar.alafasy/2/ayat255.mp3`). Every download goes through
/// [DownloadManager] (HTTP Range resume, mirror fallback, pause/cancel) and is
/// rejected unless the SHA-256 hash manifest contains an entry for the file.
/// No audio files or mirrors are bundled in assets-v1.
class QuranAudioService {
  QuranAudioService({
    required this.dataRoot,
    required this.contentProvider,
    required this.downloadManager,
    required this.settingsProvider,
    Map<String, String> Function()? headersProvider,
  }) : _headersProvider = headersProvider;

  final String dataRoot;
  final ContentRepository Function() contentProvider;
  final DownloadManager downloadManager;
  final AppSettings Function() settingsProvider;
  final Map<String, String> Function()? _headersProvider;

  static const String defaultReciterId = 'ar.alafasy';
  static const String hashManifestRelPath = 'quran/afasy_manifest.json';

  String get hashManifestPath => p.joinAll([dataRoot, ...hashManifestRelPath.split('/')]);

  Map<String, AudioHashEntry>? _hashEntries;

  String localPathFor(AudioSegment segment) =>
      p.joinAll([dataRoot, ...segment.fileRelPath.replaceAll('\\', '/').split('/')]);

  List<String> configuredBaseUrls() {
    final raw = settingsProvider().quranAudioBaseUrl;
    final seen = <String>{};
    final result = <String>[];
    for (final part in raw.split(RegExp(r'[\s,]+'))) {
      final trimmed = part.trim().replaceAll(RegExp(r'/+$'), '');
      if (trimmed.isEmpty) continue;
      if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) continue;
      if (seen.add(trimmed)) result.add(trimmed);
    }
    return result;
  }

  bool get sourceConfigured => configuredBaseUrls().isNotEmpty;

  List<String> buildUrls(AudioSegment segment, {Pack? pack}) {
    final bases = configuredBaseUrls();
    final template = pack?.audio?.urlTemplate ?? '{base_url}/{file_rel_path}';
    final surah = segment.ayahKey.split(':').first;
    final ayah = segment.ayahKey.contains(':')
        ? segment.ayahKey.substring(segment.ayahKey.indexOf(':') + 1)
        : '';
    final urls = <String>[];
    for (final base in bases) {
      final url = template
          .replaceAll('{base_url}', base)
          .replaceAll('{file_rel_path}', segment.fileRelPath)
          .replaceAll('{reciter_id}', segment.reciterId)
          .replaceAll('{surah}', surah)
          .replaceAll('{ayah}', ayah)
          .replaceAll(RegExp(r'(?<!:)//+'), '/');
      if (!urls.contains(url)) urls.add(url);
    }
    return urls;
  }

  /// Loads and parses `<dataRoot>/quran/afasy_manifest.json`.
  ///
  /// Supported shapes:
  ///   * `{"segments": {"quran/audio/...": {"sha256": "...", "size_bytes": 123}}}`
  ///     (same contract as `setup/preinstalled_afasy.py`)
  ///   * a flat map `{"quran/audio/...": {"sha256": "...", "size_bytes": 123}}`
  Future<Map<String, AudioHashEntry>> loadHashManifest({bool reload = false}) async {
    if (!reload && _hashEntries != null) return _hashEntries!;
    final file = File(hashManifestPath);
    if (!file.existsSync()) {
      _hashEntries = const {};
      return _hashEntries!;
    }
    try {
      final raw = jsonDecode(file.readAsStringSync());
      final entries = <String, AudioHashEntry>{};
      Map<String, dynamic>? source;
      if (raw is Map<String, dynamic>) {
        if (raw['segments'] is Map<String, dynamic>) {
          source = raw['segments'] as Map<String, dynamic>;
        } else if (raw['files'] is Map<String, dynamic>) {
          source = raw['files'] as Map<String, dynamic>;
        } else {
          source = raw;
        }
      }
      source?.forEach((key, value) {
        if (value is! Map) return;
        final sha = (value['sha256'] as String? ?? '').toLowerCase();
        final size = (value['size_bytes'] as num?)?.toInt() ?? 0;
        if (RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) {
          entries[key.replaceAll('\\', '/')] =
              AudioHashEntry(sha256: sha, sizeBytes: size);
        }
      });
      _hashEntries = entries;
      return entries;
    } catch (_) {
      _hashEntries = const {};
      return _hashEntries!;
    }
  }

  /// Downloads the hash manifest from the configured URL when it is missing.
  /// Returns true when a valid manifest is available afterwards.
  Future<bool> ensureHashManifest() async {
    final existing = await loadHashManifest();
    if (existing.isNotEmpty) return true;
    final url = settingsProvider().quranAudioHashManifestUrl.trim();
    if (url.isEmpty) return false;
    try {
      await downloadManager.download(
        urls: [url],
        destination: hashManifestPath,
        headers: _headersProvider?.call() ?? const {},
      );
      final loaded = await loadHashManifest(reload: true);
      return loaded.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isInstalled(AudioSegment segment) async {
    final file = File(localPathFor(segment));
    return file.existsSync() && file.lengthSync() > 0;
  }

  /// Verifies a downloaded segment against the hash manifest (when present).
  Future<bool> verifySegment(AudioSegment segment) async {
    final file = File(localPathFor(segment));
    if (!file.existsSync()) return false;
    final entry = (await loadHashManifest())[segment.fileRelPath];
    if (entry == null) return false;
    return await sha256File(file.path) == entry.sha256;
  }

  Future<QuranAudioSurahStatus> surahStatus(
    int surahNumber, {
    String reciterId = defaultReciterId,
  }) async {
    final segments = await contentProvider().getAudioSegmentsForSurah(
      surahNumber,
      reciterId: reciterId,
    );
    final hashes = await loadHashManifest();
    var installed = 0;
    var bytesInstalled = 0;
    var bytesTotal = 0;
    for (final segment in segments) {
      final entry = hashes[segment.fileRelPath];
      final size = entry?.sizeBytes ?? 0;
      bytesTotal += size;
      final file = File(localPathFor(segment));
      if (file.existsSync() && file.lengthSync() > 0) {
        installed++;
        bytesInstalled += file.lengthSync();
      }
    }
    return QuranAudioSurahStatus(
      surahNumber: surahNumber,
      reciterId: reciterId,
      total: segments.length,
      installed: installed,
      bytesInstalled: bytesInstalled,
      bytesTotal: bytesTotal,
      sourceConfigured: sourceConfigured,
      hashManifestAvailable: hashes.isNotEmpty,
    );
  }

  Future<QuranAudioOverview> overview({
    String reciterId = defaultReciterId,
    Pack? pack,
  }) async {
    final segments = await contentProvider().getAllAudioSegments(reciterId: reciterId);
    final hashes = await loadHashManifest();
    var installed = 0;
    var bytesInstalled = 0;
    var bytesTotal = 0;
    for (final segment in segments) {
      final entry = hashes[segment.fileRelPath];
      bytesTotal += entry?.sizeBytes ?? 0;
      final file = File(localPathFor(segment));
      if (file.existsSync() && file.lengthSync() > 0) {
        installed++;
        bytesInstalled += file.lengthSync();
      }
    }
    return QuranAudioOverview(
      reciterId: reciterId,
      segmentCount: segments.length,
      installedCount: installed,
      bytesInstalled: bytesInstalled,
      bytesTotal: bytesTotal,
      hashManifestAvailable: hashes.isNotEmpty,
      hashManifestEntries: hashes.length,
      sourceConfigured: sourceConfigured,
    );
  }

  /// Downloads the given [segments] transactionally per file.
  ///
  /// Resumable `.part` files, mirror fallback and pause/cancel come from
  /// [DownloadManager]. Without a configured mirror a
  /// [QuranAudioSourceMissingException] is thrown; without a hash entry a
  /// [QuranAudioHashMissingException]; a hash mismatch surfaces as
  /// [QuranAudioHashMismatchException] and never leaves a file behind.
  Future<QuranAudioDownloadResult> downloadSegments(
    List<AudioSegment> segments, {
    Pack? pack,
    DownloadControl? control,
    void Function(QuranAudioProgress progress)? onProgress,
  }) async {
    if (segments.isEmpty) {
      return const QuranAudioDownloadResult(
        segmentCount: 0,
        downloadedCount: 0,
        skippedCount: 0,
        downloadedBytes: 0,
        totalBytes: 0,
        targets: [],
      );
    }
    if (!sourceConfigured) {
      throw QuranAudioSourceMissingException();
    }
    final hashes = await loadHashManifest();
    if (hashes.isEmpty && !await ensureHashManifest()) {
      throw QuranAudioHashMissingException('hash manifest ${settingsProvider().quranAudioHashManifestUrl.isEmpty ? 'URL not configured' : 'unavailable'}');
    }
    final entries = await loadHashManifest();
    final totalBytes = segments.fold<int>(
      0,
      (sum, segment) => sum + (entries[segment.fileRelPath]?.sizeBytes ?? 0),
    );
    var completedFileBytes = 0;
    var downloaded = 0;
    var skipped = 0;
    var downloadedBytes = 0;
    final targets = <String>[];
    final headers = _headersProvider?.call() ?? const {};

    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final destination = localPathFor(segment);
      final target = File(destination);
      targets.add(destination);
      final entry = entries[segment.fileRelPath];
      if (entry == null || entry.sizeBytes < 0) {
        throw QuranAudioHashMissingException(segment.fileRelPath);
      }
      if (target.existsSync() && target.lengthSync() > 0) {
        final actual = await sha256File(destination);
        if (actual == entry.sha256 &&
            (entry.sizeBytes == 0 || target.lengthSync() == entry.sizeBytes)) {
          skipped++;
          completedFileBytes += target.lengthSync();
          onProgress?.call(QuranAudioProgress(
            fileIndex: i,
            fileCount: segments.length,
            fileRelPath: segment.fileRelPath,
            downloadedBytes: completedFileBytes,
            totalBytes: totalBytes,
          ));
          continue;
        }
        // Corrupt local file: remove and re-download.
        try {
          target.deleteSync();
        } catch (_) {}
      }
      final urls = buildUrls(segment, pack: pack);
      if (urls.isEmpty) {
        throw QuranAudioSourceMissingException();
      }
      try {
        final result = await downloadManager.download(
          urls: urls,
          destination: destination,
          expectedSha256: entry.sha256,
          expectedSizeBytes: entry.sizeBytes > 0 ? entry.sizeBytes : null,
          headers: headers,
          control: control,
          onProgress: (progress) {
            onProgress?.call(QuranAudioProgress(
              fileIndex: i,
              fileCount: segments.length,
              fileRelPath: segment.fileRelPath,
              downloadedBytes: completedFileBytes + progress.downloadedBytes,
              totalBytes: totalBytes > 0
                  ? totalBytes
                  : completedFileBytes + progress.totalBytes,
            ));
          },
        );
        downloaded++;
        downloadedBytes += result.bytes;
        completedFileBytes += result.bytes;
        onProgress?.call(QuranAudioProgress(
          fileIndex: i,
          fileCount: segments.length,
          fileRelPath: segment.fileRelPath,
          downloadedBytes: completedFileBytes,
          totalBytes: totalBytes > 0 ? totalBytes : completedFileBytes,
        ));
      } on ChecksumException catch (error) {
        throw QuranAudioHashMismatchException(
          file: segment.fileRelPath,
          expected: error.expected,
          actual: error.actual,
        );
      } on DownloadPausedException {
        rethrow;
      } on DownloadCancelledException {
        rethrow;
      } on QuranAudioException {
        rethrow;
      } catch (error) {
        throw QuranAudioException('AUDIO_DOWNLOAD_FAILED', '${segment.fileRelPath}: $error');
      }
    }
    return QuranAudioDownloadResult(
      segmentCount: segments.length,
      downloadedCount: downloaded,
      skippedCount: skipped,
      downloadedBytes: downloadedBytes,
      totalBytes: totalBytes,
      targets: targets,
    );
  }

  Future<QuranAudioDownloadResult> downloadSurah(
    int surahNumber, {
    String reciterId = defaultReciterId,
    Pack? pack,
    DownloadControl? control,
    void Function(QuranAudioProgress progress)? onProgress,
  }) async {
    final segments = await contentProvider().getAudioSegmentsForSurah(
      surahNumber,
      reciterId: reciterId,
    );
    if (segments.isEmpty) {
      throw QuranAudioException(
        'AUDIO_NO_SEGMENTS',
        'No audio segments for surah $surahNumber / $reciterId',
      );
    }
    return downloadSegments(
      segments,
      pack: pack,
      control: control,
      onProgress: onProgress,
    );
  }

  /// Installs an audio pack (for example `quran.audio.alafasy`) via the same
  /// resumable, hash-verified download path as regular packs.
  Future<QuranAudioDownloadResult> installPack(
    Pack pack, {
    DownloadControl? control,
    void Function(QuranAudioProgress progress)? onProgress,
  }) async {
    final audio = pack.audio;
    if (audio == null) {
      throw QuranAudioException('AUDIO_PACK_INVALID', 'Pack ${pack.id} has no audio metadata');
    }
    final segments = await contentProvider().getAllAudioSegments(
      reciterId: audio.reciterId,
    );
    if (segments.isEmpty) {
      throw QuranAudioException(
        'AUDIO_NO_SEGMENTS',
        'No audio segments for reciter ${audio.reciterId}; install db.content first',
      );
    }
    return downloadSegments(
      segments,
      pack: pack,
      control: control,
      onProgress: onProgress,
    );
  }

  /// Deletes locally downloaded audio files owned by an audio pack.
  Future<void> removePackFiles(Pack pack) async {
    final reciterId = pack.audio?.reciterId ?? defaultReciterId;
    final prefix = p.join(dataRoot, 'quran', 'audio', reciterId);
    final dir = Directory(prefix);
    if (dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
    final manifest = File(hashManifestPath);
    if (manifest.existsSync()) {
      try {
        manifest.deleteSync();
      } catch (_) {}
    }
    _hashEntries = null;
  }
}
