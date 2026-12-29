import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Current size of the mirror-downloaded audio segment cache.
class AudioCacheUsage {
  const AudioCacheUsage({required this.fileCount, required this.totalBytes});

  final int fileCount;
  final int totalBytes;

  static const empty = AudioCacheUsage(fileCount: 0, totalBytes: 0);
}

/// What one [AudioSegmentCache.enforceLimit] run removed.
class AudioCacheEviction {
  const AudioCacheEviction({
    required this.evictedRelPaths,
    required this.freedBytes,
  });

  final List<String> evictedRelPaths;
  final int freedBytes;

  static const none = AudioCacheEviction(evictedRelPaths: [], freedBytes: 0);
}

/// LRU cache over Quran audio segments that were downloaded file by
/// file from a mirror (the lazy path of [QuranAudioService]).
///
/// Downloaded segments are a cache, not an installation: they can
/// always be fetched again from the mirror, verified against the hash
/// manifest. Without a bound, a configured mirror could silently fill
/// the device with a complete recitation (~826 MiB for Alafasy). This
/// cache tracks last-access times in a small JSON index next to the
/// audio tree and evicts the least recently used segments once the
/// configured limit is exceeded.
///
/// Files owned by an installed archive pack are NEVER cache: the
/// pack installer placed them (with per-member hash verification) and
/// the pack manager owns their lifecycle. Ownership is injected as
/// [packOwnedPaths] — the set of manifest target paths of all
/// installed packs — so the rule stays generic for future reciters:
/// any segment file an installed pack's member list covers is exempt.
///
/// The index is a hint, not a second source of truth: sizes and
/// existence always come from the disk, entries for vanished files are
/// pruned on every write, and a corrupt index degrades to file
/// modification times instead of breaking playback or downloads.
class AudioSegmentCache {
  AudioSegmentCache({
    required this.dataRoot,
    required this.packOwnedPaths,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final String dataRoot;

  /// Manifest target paths (relative to [dataRoot], `/`-separated) of
  /// every installed pack — archive members and direct files.
  final Future<Set<String>> Function() packOwnedPaths;

  final DateTime Function() _clock;

  /// Index file (relative to [dataRoot]) mapping segment rel paths to
  /// their last-access time in epoch milliseconds.
  static const String indexRelPath = 'quran/audio_cache_index.json';

  /// Root of the per-reciter audio trees (relative to [dataRoot]).
  static const String audioRootRelPath = 'quran/audio';

  File get _indexFile =>
      File(p.joinAll([dataRoot, ...indexRelPath.split('/')]));

  Directory get _audioRoot =>
      Directory(p.joinAll([dataRoot, ...audioRootRelPath.split('/')]));

  String _normalize(String relPath) => relPath.replaceAll('\\', '/');

  Future<Map<String, int>> _loadIndex() async {
    try {
      final file = _indexFile;
      if (!file.existsSync()) return {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return {};
      final result = <String, int>{};
      decoded.forEach((key, value) {
        if (key is String && value is num) {
          result[_normalize(key)] = value.toInt();
        }
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveIndex(Map<String, int> index) async {
    try {
      final file = _indexFile;
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(index), flush: true);
      await temp.rename(file.path);
    } catch (_) {
      // The index is bookkeeping only; losing it costs LRU precision,
      // never data. Disk state stays authoritative.
    }
  }

  /// Records [relPath] as used just now (after a download completed or
  /// a segment started playing). Missing files are ignored.
  Future<void> recordAccess(String relPath) async {
    final normalized = _normalize(relPath);
    final file = File(p.join(dataRoot, normalized));
    if (!file.existsSync()) return;
    final index = await _loadIndex();
    index[normalized] = _clock().millisecondsSinceEpoch;
    await _saveIndex(index);
  }

  /// All segment files that belong to the cache: `.mp3` files under
  /// `quran/audio/` whose manifest target path is not owned by an
  /// installed pack. With [reciterId], only that reciter's tree.
  Future<List<File>> _cacheFiles({String? reciterId}) async {
    final root = reciterId == null
        ? _audioRoot
        : Directory(p.join(_audioRoot.path, reciterId));
    if (!root.existsSync()) return const [];
    final owned = await packOwnedPaths();
    final result = <File>[];
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      if (!entity.path.toLowerCase().endsWith('.mp3')) continue;
      final rel = _normalize(p.relative(entity.path, from: dataRoot));
      if (owned.contains(rel)) continue;
      result.add(entity);
    }
    return result;
  }

  /// Total size and count of the cache files currently on disk,
  /// optionally scoped to one reciter's tree.
  Future<AudioCacheUsage> usage({String? reciterId}) async {
    final files = await _cacheFiles(reciterId: reciterId);
    var total = 0;
    for (final file in files) {
      try {
        total += file.lengthSync();
      } catch (_) {}
    }
    return AudioCacheUsage(fileCount: files.length, totalBytes: total);
  }

  /// Evicts least-recently-used segments until the cache is at or
  /// below [limitBytes]. A limit of 0 (or less) means "no limit" and
  /// evicts nothing. Files without an index entry fall back to their
  /// modification time, so segments downloaded before the cache
  /// existed still order sanely. Pack-owned files are never touched.
  Future<AudioCacheEviction> enforceLimit(int limitBytes) async {
    if (limitBytes <= 0) return AudioCacheEviction.none;
    final files = await _cacheFiles();
    if (files.isEmpty) return AudioCacheEviction.none;
    final index = await _loadIndex();
    final entries = <({File file, String rel, int size, int lastAccess})>[];
    var total = 0;
    for (final file in files) {
      final rel = _normalize(p.relative(file.path, from: dataRoot));
      int size;
      int mtime;
      try {
        size = file.lengthSync();
        mtime = file.lastModifiedSync().millisecondsSinceEpoch;
      } catch (_) {
        continue;
      }
      total += size;
      entries.add((
        file: file,
        rel: rel,
        size: size,
        lastAccess: index[rel] ?? mtime,
      ));
    }
    if (total <= limitBytes) {
      // Still prune index entries for files that no longer exist.
      final alive = entries.map((e) => e.rel).toSet();
      final pruned = <String, int>{
        for (final e in index.entries)
          if (alive.contains(e.key)) e.key: e.value,
      };
      if (pruned.length != index.length) await _saveIndex(pruned);
      return AudioCacheEviction.none;
    }
    entries.sort((a, b) => a.lastAccess.compareTo(b.lastAccess));
    final evicted = <String>[];
    var freed = 0;
    final remaining = <String>{};
    for (final entry in entries) {
      if (total <= limitBytes) {
        remaining.add(entry.rel);
        continue;
      }
      try {
        entry.file.deleteSync();
        evicted.add(entry.rel);
        freed += entry.size;
        total -= entry.size;
      } catch (_) {
        remaining.add(entry.rel);
      }
    }
    final nextIndex = <String, int>{
      for (final e in index.entries)
        if (remaining.contains(e.key)) e.key: e.value,
    };
    await _saveIndex(nextIndex);
    return AudioCacheEviction(evictedRelPaths: evicted, freedBytes: freed);
  }
}
