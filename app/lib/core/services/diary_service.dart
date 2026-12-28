import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

/// One row of `diary_entries` (Python `DiaryService._entry_dict` shape).
class DiaryEntry {
  const DiaryEntry({
    required this.id,
    required this.langCode,
    required this.textDir,
    required this.content,
    required this.summary,
    required this.moodScore,
    required this.tags,
    required this.sourceType,
    required this.audioDurationSec,
    required this.createdAt,
  });

  factory DiaryEntry.fromRow(Map<String, Object?> row) => DiaryEntry(
        id: (row['id'] as num).toInt(),
        langCode: (row['lang_code'] as String?) ?? 'en',
        textDir: (row['text_dir'] as String?) ?? 'ltr',
        content: (row['content'] as String?) ?? '',
        summary: row['summary'] as String?,
        moodScore: (row['mood_score'] as num?)?.toInt(),
        tags: _parseTags(row['tags_json']),
        sourceType: (row['source_type'] as String?) ?? 'text',
        audioDurationSec: (row['audio_duration_sec'] as num?)?.toDouble(),
        createdAt: (row['created_at'] as String?) ?? '',
      );

  static List<String> _parseTags(Object? raw) {
    if (raw is! String || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [for (final tag in decoded) '$tag'];
      }
    } catch (_) {
      // A corrupt tags_json must not break reading the entry itself.
    }
    return const [];
  }

  final int id;
  final String langCode;
  final String textDir;
  final String content;
  final String? summary;
  final int? moodScore;
  final List<String> tags;
  final String sourceType;
  final double? audioDurationSec;
  final String createdAt;

  DiaryEntry copyWith({String? summary}) => DiaryEntry(
        id: id,
        langCode: langCode,
        textDir: textDir,
        content: content,
        summary: summary ?? this.summary,
        moodScore: moodScore,
        tags: tags,
        sourceType: sourceType,
        audioDurationSec: audioDurationSec,
        createdAt: createdAt,
      );
}

/// Result of `DiaryService.addEntry` (Python returns id + tags + summary).
class DiaryAddResult {
  const DiaryAddResult({
    required this.id,
    required this.tags,
    required this.spokenSummary,
  });

  final int id;
  final List<String> tags;
  final String spokenSummary;
}

/// Result of `DiaryService.summarize`.
class DiarySummaryResult {
  const DiarySummaryResult({
    required this.entryId,
    required this.summary,
    required this.sentenceCount,
    required this.spokenSummary,
  });

  final int entryId;
  final String summary;
  final int sentenceCount;
  final String spokenSummary;
}

/// Result of `DiaryService.mirror` (Gedankenspiegel of two entries).
class DiaryMirror {
  const DiaryMirror({
    required this.older,
    required this.newer,
    required this.sharedTags,
    required this.sharedWords,
    required this.spokenSummary,
  });

  final DiaryEntry older;
  final DiaryEntry newer;
  final List<String> sharedTags;
  final List<String> sharedWords;
  final String spokenSummary;
}

/// One scored neighbour from `DiaryService.findPriorSimilar`.
class DiarySimilar {
  const DiarySimilar({
    required this.entry,
    required this.score,
    required this.sharedTags,
    required this.sharedWordCount,
  });

  final DiaryEntry entry;
  final int score;
  final List<String> sharedTags;
  final int sharedWordCount;
}

/// One hit from `DiaryService.vectorSearch`.
class DiaryVectorHit {
  const DiaryVectorHit({
    required this.id,
    required this.content,
    required this.textDir,
    required this.createdAt,
    required this.similarity,
  });

  final int id;
  final String content;
  final String textDir;
  final String createdAt;
  final double similarity;
}

/// Diary CRUD + naive semantic helpers over `diary_entries` /
/// `diary_embeddings`.
///
/// Dart port of the Python `DiaryService` (modules/diary.py): rule-based
/// auto-tagging, LIKE search, first+longest-sentence summaries, the
/// word-overlap Gedankenspiegel and the deterministic hashed char n-gram
/// embedding used for cosine vector search. The embedding and its
/// `vector_blob` serialization are byte-compatible with the Python
/// implementation (little-endian float32, model `liveflow-ngram-v1`).
///
/// Embedding lifecycle (defined behaviour, no external model involved):
/// - Creation: [addEntry] computes the embedding immediately and stores
///   it in `diary_embeddings` in the same flow, so every new entry is
///   semantically searchable right away.
/// - Update: [updateEntry] recomputes auto-tags and replaces the stored
///   vector whenever the content changes.
/// - Backfill: rows that predate embeddings (imports, legacy data) get
///   their vector lazily inside [vectorSearch], exactly like Python.
/// - Fallback: the embedder is a deterministic local procedure (hashed
///   char n-grams) — it is the built-in fallback for the Python
///   `embed_fn` injection point, so semantic search never depends on a
///   loaded/downloaded model. Independently of embeddings, every entry
///   is always stored in `diary_entries` and always findable via the
///   keyword search ([search], LIKE over content + tags): a missing or
///   stale vector can never make an entry unfindable.
class DiaryService {
  DiaryService(this._db);

  final Database _db;

  static const int summaryCharCap = 240;
  static const int maxContentChars = 20000;
  static const int embeddingDim = 128;
  static const String embeddingModelName = 'liveflow-ngram-v1';
  static const String fallbackTag = '#tagebuch';

  static const List<String> _columns = [
    'id',
    'lang_code',
    'text_dir',
    'content',
    'summary',
    'mood_score',
    'tags_json',
    'source_type',
    'audio_duration_sec',
    'created_at',
  ];

  // tag, keywords (casefolded substrings) - order matters, as in Python.
  static const List<(String, List<String>)> _tagRules = [
    (
      '#idee',
      [
        'idee', 'idea', 'i had an idea', 'eine idee', 'was wäre wenn',
        'what if', 'konzept', 'brainstorm',
      ],
    ),
    (
      '#gesundheit',
      [
        'gesundheit', 'health', 'sport', 'kopfweh', 'kopfschmerzen',
        'headache', 'müde', 'tired', 'krank', 'sick', 'vitamin',
        'arzt', 'doctor', 'rücken', 'gelenk',
      ],
    ),
    (
      '#aufgabe',
      [
        'todo', 'to-do', 'aufgabe', 'task', 'muss', 'must',
        'erledigen', 'remember to', "don't forget", 'nicht vergessen',
        'deadline', 'erinnere',
      ],
    ),
    (
      '#rezept',
      [
        'rezept', 'rezepte', 'recipe', 'cook', 'kochen', 'kochrezept',
        'zubereiten', 'zutaten', 'ingredients',
      ],
    ),
  ];

  /// Python `str.casefold()` approximation: Unicode lowercase plus the two
  /// casefold mappings that matter for the supported languages (ß -> ss,
  /// final sigma -> sigma).
  static String casefold(String text) => text
      .toLowerCase()
      .replaceAll('ß', 'ss')
      .replaceAll('ς', 'σ');

  static String _utcNowIso() {
    final now = DateTime.now().toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-'
        '${two(now.day)}T${two(now.hour)}:${two(now.minute)}:'
        '${two(now.second)}Z';
  }

  /// Rule-based tag detection; order-stable, deduped (Python `auto_tags`).
  static List<String> autoTags(String content) {
    final low = casefold(content);
    final tags = <String>[];
    for (final (tag, keywords) in _tagRules) {
      for (final keyword in keywords) {
        if (low.contains(keyword)) {
          if (!tags.contains(tag)) tags.add(tag);
          break;
        }
      }
    }
    if (tags.isEmpty) tags.add(fallbackTag);
    return tags;
  }

  static final RegExp _wordChar =
      RegExp(r'^[\p{L}\p{N}\p{M}_]$', unicode: true);

  /// Python `_split_words`: split the casefolded text on everything that is
  /// not a word character (letters/digits/underscore, incl. Arabic and
  /// Cyrillic ranges, which `\p{L}`/`\p{N}` already cover).
  static List<String> splitWords(String text) {
    final words = <String>[];
    final buffer = StringBuffer();
    for (final rune in casefold(text).runes) {
      final char = String.fromCharCode(rune);
      if (_wordChar.hasMatch(char)) {
        buffer.write(char);
      } else if (buffer.isNotEmpty) {
        words.add(buffer.toString());
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) words.add(buffer.toString());
    return words;
  }

  static Set<String> _wordSet(String content) => {
        for (final word in splitWords(content))
          if (word.runes.length > 3) word,
      };

  /// Tiny sentence helper for summarize (Python `split_sentences`).
  ///
  /// Decimal dots inside numbers are protected first, then the text is cut
  /// after sentence punctuation followed by whitespace. Dart's RegExp has
  /// no lookbehind, so both steps are done with an explicit scan that is
  /// equivalent to the Python regexes.
  static List<String> splitSentences(String text) {
    if (text.isEmpty) return const [];
    const placeholder = '\u0000DOT\u0000';
    final chars = text.runes.toList();
    final protectedBuffer = StringBuffer();
    for (var i = 0; i < chars.length; i++) {
      final char = String.fromCharCode(chars[i]);
      final prevIsDigit =
          i > 0 && chars[i - 1] >= 0x30 && chars[i - 1] <= 0x39;
      final nextIsDigit =
          i + 1 < chars.length && chars[i + 1] >= 0x30 && chars[i + 1] <= 0x39;
      if (char == '.' && prevIsDigit && nextIsDigit) {
        protectedBuffer.write(placeholder);
      } else {
        protectedBuffer.write(char);
      }
    }
    final protectedText = protectedBuffer.toString();

    const terminators = {'.', '!', '?', '…'};
    final parts = <String>[];
    var start = 0;
    var i = 0;
    final runes = protectedText.runes.toList();
    while (i < runes.length) {
      final char = String.fromCharCode(runes[i]);
      if (char == ' ' || char == '\t' || char == '\n' || char == '\r') {
        // A whitespace run is a split point when the last non-whitespace
        // character before it is sentence punctuation.
        var j = i - 1;
        while (j >= start && (runes[j] == 0x20 || runes[j] == 0x09)) {
          j--;
        }
        if (j >= start && terminators.contains(String.fromCharCode(runes[j]))) {
          final part =
              String.fromCharCodes(runes.sublist(start, i)).trim();
          if (part.isNotEmpty) parts.add(part);
          while (i < runes.length &&
              (runes[i] == 0x20 ||
                  runes[i] == 0x09 ||
                  runes[i] == 0x0A ||
                  runes[i] == 0x0D)) {
            i++;
          }
          start = i;
          continue;
        }
      }
      i++;
    }
    final tail = String.fromCharCodes(runes.sublist(start)).trim();
    if (tail.isNotEmpty) parts.add(tail);
    return [
      for (final part in parts) part.replaceAll(placeholder, '.'),
    ];
  }

  // ---------------------------------------------------------------------
  // Embedding (exact port of Python `_embed_local` + struct serialization)
  // ---------------------------------------------------------------------

  /// Deterministic local embedding: hashed char n-grams (n = 1..3) of the
  /// casefolded text into a normalized [dim]-vector.
  ///
  /// For each gram, Python hashes the UTF-8 bytes with SHA-256 and reads
  /// the digest as one big integer `h`: `idx = h % dim` and the sign is
  /// bit 8 of `h`. Both are computed here directly from the digest bytes
  /// (big-endian), which is arithmetically identical without a BigInt.
  static List<double> embedLocal(String text, {int dim = embeddingDim}) {
    final runes = casefold(text).runes.toList();
    final vec = List<double>.filled(dim, 0.0);
    for (final n in [1, 2, 3]) {
      for (var i = 0; i + n <= runes.length; i++) {
        final gram = String.fromCharCodes(runes.sublist(i, i + n));
        final digest = sha256.convert(utf8.encode(gram)).bytes;
        var idx = 0;
        for (final byte in digest) {
          idx = (idx * 256 + byte) % dim;
        }
        final sign = (digest[30] & 1) == 1 ? 1.0 : -1.0;
        vec[idx] += sign / (n * n);
      }
    }
    var norm = 0.0;
    for (final value in vec) {
      norm += value * value;
    }
    norm = math.sqrt(norm);
    if (norm == 0) norm = 1.0;
    return [for (final value in vec) value / norm];
  }

  /// Python `struct.pack(f"{len}f", *vec)`: little-endian float32.
  static Uint8List packVector(List<double> vec) {
    final data = ByteData(vec.length * 4);
    for (var i = 0; i < vec.length; i++) {
      data.setFloat32(i * 4, vec[i], Endian.little);
    }
    return data.buffer.asUint8List();
  }

  /// Inverse of [packVector] (Python `struct.unpack`).
  static List<double> unpackVector(Uint8List blob) {
    final data = ByteData.sublistView(blob);
    return List<double>.generate(
      blob.length ~/ 4,
      (i) => data.getFloat32(i * 4, Endian.little),
    );
  }

  static double _norm(List<double> vec) {
    var sum = 0.0;
    for (final value in vec) {
      sum += value * value;
    }
    return math.sqrt(sum);
  }

  // ---------------------------------------------------------------------
  // CRUD
  // ---------------------------------------------------------------------

  /// Insert a diary entry with auto-tags; validates all inputs.
  Future<DiaryAddResult> addEntry({
    required String langCode,
    required String textDir,
    required String content,
    int? moodScore,
    String sourceType = 'voice',
    double? audioDurationSec,
  }) async {
    if (langCode.trim().isEmpty) {
      throw ArgumentError('lang_code must be a non-empty string');
    }
    if (textDir != 'ltr' && textDir != 'rtl') {
      throw ArgumentError("text_dir must be 'ltr' or 'rtl'");
    }
    if (content.trim().isEmpty) {
      throw ArgumentError('content must be a non-empty string');
    }
    if (content.runes.length > maxContentChars) {
      throw ArgumentError(
          'content too long (max $maxContentChars chars)');
    }
    const sourceTypes = {'voice', 'keyboard', 'import', 'demo'};
    if (!sourceTypes.contains(sourceType)) {
      throw ArgumentError(
          'source_type must be one of voice/keyboard/import/demo');
    }
    if (moodScore != null && (moodScore < 1 || moodScore > 5)) {
      throw ArgumentError('mood_score must be int 1..5 or None');
    }
    if (audioDurationSec != null && audioDurationSec < 0) {
      throw ArgumentError(
          'audio_duration_sec must be non-negative number or None');
    }
    final tags = autoTags(content);
    final id = await _db.insert('diary_entries', {
      'lang_code': langCode.trim().toLowerCase(),
      'text_dir': textDir,
      'content': content.trim(),
      'summary': null,
      'mood_score': moodScore,
      'tags_json': jsonEncode(tags),
      'source_type': sourceType,
      'audio_duration_sec': audioDurationSec,
      'created_at': _utcNowIso(),
    });
    await _storeEmbedding(id, content.trim());
    return DiaryAddResult(
      id: id,
      tags: tags,
      spokenSummary: 'Eintrag gespeichert mit Tags ${tags.join(', ')}',
    );
  }

  /// Computes the local embedding for [content] and stores it as the
  /// entry's row in `diary_embeddings` (replacing any previous vector).
  Future<void> _storeEmbedding(int entryId, String content) async {
    final vec = embedLocal(content);
    await _db.insert(
      'diary_embeddings',
      {
        'entry_id': entryId,
        'model_name': embeddingModelName,
        'dim': vec.length,
        'vector_blob': packVector(vec),
        'norm': _norm(vec),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Updates an entry's content (and optionally its mood score),
  /// recomputes the auto-tags, clears the now-stale summary and
  /// regenerates the embedding, so semantic search always reflects the
  /// current text. `created_at`, language and source stay untouched.
  Future<DiaryEntry> updateEntry({
    required int id,
    required String content,
    int? moodScore,
  }) async {
    if (id < 1) {
      throw ArgumentError('entry_id must be int >= 1');
    }
    if (content.trim().isEmpty) {
      throw ArgumentError('content must be a non-empty string');
    }
    if (content.runes.length > maxContentChars) {
      throw ArgumentError('content too long (max $maxContentChars chars)');
    }
    if (moodScore != null && (moodScore < 1 || moodScore > 5)) {
      throw ArgumentError('mood_score must be int 1..5 or None');
    }
    await get(id); // existence check (throws ArgumentError like Python)
    final trimmed = content.trim();
    final updated = await _db.update(
      'diary_entries',
      {
        'content': trimmed,
        'summary': null,
        'tags_json': jsonEncode(autoTags(trimmed)),
        'mood_score': ?moodScore,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    if (updated == 0) {
      throw ArgumentError('unknown entry id $id');
    }
    await _storeEmbedding(id, trimmed);
    return get(id);
  }

  Future<DiaryEntry> get(int entryId) async {
    if (entryId < 1) {
      throw ArgumentError('entry_id must be int >= 1');
    }
    final rows = await _db.query(
      'diary_entries',
      columns: _columns,
      where: 'id = ?',
      whereArgs: [entryId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw ArgumentError('unknown entry id $entryId');
    }
    return DiaryEntry.fromRow(rows.first);
  }

  Future<List<DiaryEntry>> recent([int n = 10]) async {
    if (n < 1) {
      throw ArgumentError('n must be int >= 1');
    }
    final rows = await _db.query(
      'diary_entries',
      columns: _columns,
      orderBy: 'id DESC',
      limit: n,
    );
    return [for (final row in rows) DiaryEntry.fromRow(row)];
  }

  /// LIKE scan over content (and tags_json) - same SQL as Python.
  Future<List<DiaryEntry>> search(String query) async {
    if (query.trim().isEmpty) {
      throw ArgumentError('query must be a non-empty string');
    }
    if (query.runes.length > 200) {
      throw ArgumentError('query too long (max 200 chars)');
    }
    final like = '%${casefold(query.trim())}%';
    final rows = await _db.rawQuery(
      'SELECT ${_columns.join(', ')} FROM diary_entries '
      'WHERE lower(content) LIKE ? OR lower(tags_json) LIKE ? '
      'ORDER BY id DESC LIMIT 100',
      [like, like],
    );
    return [for (final row in rows) DiaryEntry.fromRow(row)];
  }

  /// Naive summary: first sentence + longest sentence, <= 2 sentences,
  /// capped at 240 chars. Persisted on the entry (summary column).
  Future<DiarySummaryResult> summarize(int entryId) async {
    final entry = await get(entryId);
    final sentences = splitSentences(entry.content);
    if (sentences.isEmpty) {
      throw ArgumentError('entry has no sentences to summarize');
    }
    var longestIndex = 0;
    for (var i = 1; i < sentences.length; i++) {
      if (sentences[i].length > sentences[longestIndex].length) {
        longestIndex = i;
      }
    }
    final picked = [sentences[0]];
    if (longestIndex != 0) picked.add(sentences[longestIndex]);
    var joined = picked.join(' ');
    if (joined.runes.length > summaryCharCap) {
      joined =
          '${String.fromCharCodes(joined.runes.take(summaryCharCap - 1)).trimRight()}…';
    }
    await _db.update(
      'diary_entries',
      {'summary': joined},
      where: 'id = ?',
      whereArgs: [entryId],
    );
    return DiarySummaryResult(
      entryId: entryId,
      summary: joined,
      sentenceCount: picked.length,
      spokenSummary: 'Zusammenfassung: $joined',
    );
  }

  /// Spoken summary of the last [n] entries (Python `summarize_all`).
  Future<String> summarizeAll([int n = 20]) async {
    final recents = await recent(n);
    final lines = [
      for (final entry in recents)
        '${entry.createdAt.length >= 10 ? entry.createdAt.substring(0, 10) : entry.createdAt}: '
            '${entry.summary ?? _truncateRunes(entry.content, 60)}',
    ];
    return lines.isEmpty ? 'Noch keine Einträge' : lines.join(' | ');
  }

  // ---------------------------------------------------------------------
  // Gedankenspiegel
  // ---------------------------------------------------------------------

  /// Gedanken-Spiegel for two given entries: content, tags, overlap.
  Future<DiaryMirror> mirror(int oldEntryId, int newEntryId) async {
    var older = await get(oldEntryId);
    var newer = await get(newEntryId);
    final sharedTags =
        older.tags.toSet().intersection(newer.tags.toSet()).toList()
          ..sort();
    final sharedWords = _wordSet(older.content)
        .intersection(_wordSet(newer.content))
        .toList()
      ..sort();
    if (older.id == newer.id) {
      throw ArgumentError('mirror needs two distinct entries');
    }
    if (older.id > newer.id) {
      final swap = older;
      older = newer;
      newer = swap;
    }
    final summary = 'Spiegel: ${sharedTags.length} gemeinsame Tags, '
        '${sharedWords.length} gemeinsame Wörter';
    return DiaryMirror(
      older: older,
      newer: newer,
      sharedTags: sharedTags,
      sharedWords: sharedWords.take(20).toList(),
      spokenSummary: summary,
    );
  }

  /// Naive similarity ranking: shared tags (weight 3) + shared content
  /// words (weight 1) against all other entries.
  Future<List<DiarySimilar>> findPriorSimilar(
    int entryId, {
    int limit = 5,
  }) async {
    final entry = await get(entryId);
    final entryWords = _wordSet(entry.content);
    final entryTags = entry.tags.toSet();
    final rows = await _db.query(
      'diary_entries',
      columns: _columns,
      where: 'id <> ?',
      whereArgs: [entryId],
      orderBy: 'id DESC',
    );
    final scored = <DiarySimilar>[];
    for (final row in rows) {
      final other = DiaryEntry.fromRow(row);
      final sharedTags = entryTags.intersection(other.tags.toSet()).toList()
        ..sort();
      final sharedWords =
          entryWords.intersection(_wordSet(other.content));
      final score = 3 * sharedTags.length + sharedWords.length;
      if (score > 0) {
        scored.add(DiarySimilar(
          entry: other,
          score: score,
          sharedTags: sharedTags,
          sharedWordCount: sharedWords.length,
        ));
      }
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : b.entry.id.compareTo(a.entry.id);
    });
    final cap = limit < 0 ? 0 : (limit > 20 ? 20 : limit);
    return scored.take(cap).toList();
  }

  // ---------------------------------------------------------------------
  // Vector search
  // ---------------------------------------------------------------------

  /// Semantic search over diary entries via cosine similarity on
  /// `diary_embeddings` (rows written on the fly for entries lacking
  /// vectors), exactly as in Python `vector_search`.
  Future<List<DiaryVectorHit>> vectorSearch(
    String query, {
    int topN = 5,
    List<double> Function(String text)? embedFn,
    int dim = embeddingDim,
    String modelName = embeddingModelName,
  }) async {
    if (query.trim().isEmpty) {
      throw ArgumentError('query must be a non-empty string');
    }
    if (topN < 1 || topN > 50) {
      throw ArgumentError('top_n must be 1..50');
    }
    final embed = embedFn ?? (String text) => embedLocal(text, dim: dim);
    final qvec = embed(query);
    final qnormRaw = _norm(qvec);
    final qnorm = qnormRaw == 0 ? 1.0 : qnormRaw;

    final entries = await _db.query(
      'diary_entries',
      columns: ['id', 'content', 'created_at', 'text_dir'],
      orderBy: 'id DESC',
      limit: 500,
    );
    final scored = <DiaryVectorHit>[];
    for (final row in entries) {
      final entryId = (row['id'] as num).toInt();
      final content = (row['content'] as String?) ?? '';
      final stored = await _db.query(
        'diary_embeddings',
        columns: ['vector_blob'],
        where: 'entry_id = ?',
        whereArgs: [entryId],
        limit: 1,
      );
      final List<double> evecUsed;
      if (stored.isEmpty) {
        final evec = embed(content);
        await _db.insert(
          'diary_embeddings',
          {
            'entry_id': entryId,
            'model_name': modelName,
            'dim': evec.length,
            'vector_blob': packVector(evec),
            'norm': _norm(evec),
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        evecUsed = evec;
      } else {
        final blob = stored.first['vector_blob'] as Uint8List;
        final unpacked = unpackVector(blob);
        // Dimension mismatch with the requested embedder -> recompute
        // (an injected ONNX model may have a different dim).
        evecUsed = unpacked.length != qvec.length ? embed(content) : unpacked;
      }
      var dot = 0.0;
      for (var i = 0; i < qvec.length; i++) {
        dot += qvec[i] * evecUsed[i];
      }
      final similarity = dot / qnorm;
      scored.add(DiaryVectorHit(
        id: entryId,
        content: _truncateRunes(content, 200),
        textDir: (row['text_dir'] as String?) ?? 'ltr',
        createdAt: (row['created_at'] as String?) ?? '',
        similarity: (similarity * 10000).roundToDouble() / 10000,
      ));
    }
    scored.sort((a, b) => b.similarity.compareTo(a.similarity));
    return scored.take(topN).toList();
  }

  // ---------------------------------------------------------------------

  /// Delete one entry (diary_embeddings cascades via FK).
  Future<int> delete(int entryId) async {
    if (entryId < 1) {
      throw ArgumentError('entry_id must be int >= 1');
    }
    final deleted = await _db.delete(
      'diary_entries',
      where: 'id = ?',
      whereArgs: [entryId],
    );
    if (deleted == 0) {
      throw ArgumentError('unknown entry id $entryId');
    }
    return entryId;
  }

  static String _truncateRunes(String text, int maxRunes) {
    if (text.runes.length <= maxRunes) return text;
    return String.fromCharCodes(text.runes.take(maxRunes));
  }
}
