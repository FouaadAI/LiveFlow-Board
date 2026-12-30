import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import '../db/app_database.dart';
import 'book_import.dart';

/// E-book + clip reader over the writable user database; a Dart port of the
/// Python reference (`modules/reader.py`) over the `books_library`,
/// `book_sentences` and `reading_clips` tables.
///
/// Lifecycle: addBook (status 'queued') -> importSentences (sentence split
/// with abbreviation protection, continuing sentence_index) -> openBook
/// ('reading', returns the persisted position) -> nextSentence /
/// prevSentence (position persisted on `books_library`) -> closeBook
/// ('finished'; the split sentences stay in `book_sentences` as the
/// persisted cache). Reading clips keep their full text; their sentences
/// are split on the fly and never persisted. Everything is offline.
class ReaderBook {
  const ReaderBook({
    required this.id,
    required this.title,
    required this.author,
    required this.langCode,
    required this.textDir,
    required this.fileFormat,
    required this.filePath,
    required this.status,
    required this.totalChapters,
    required this.totalSentences,
    required this.currentChapter,
    required this.currentSentence,
    required this.lastReadAt,
    required this.addedAt,
  });

  factory ReaderBook.fromRow(Map<String, Object?> row) {
    return ReaderBook(
      id: (row['id'] as num).toInt(),
      title: (row['title'] as String?) ?? '',
      author: row['author'] as String?,
      langCode: row['lang_code'] as String?,
      textDir: row['text_dir'] as String?,
      fileFormat: row['file_format'] as String?,
      filePath: row['file_path'] as String?,
      status: (row['status'] as String?) ?? 'new',
      totalChapters: (row['total_chapters'] as num?)?.toInt() ?? 0,
      totalSentences: (row['total_sentences'] as num?)?.toInt() ?? 0,
      currentChapter: (row['current_chapter'] as num?)?.toInt() ?? 0,
      currentSentence: (row['current_sentence'] as num?)?.toInt() ?? 0,
      lastReadAt: row['last_read_at'] as String?,
      addedAt: (row['added_at'] as String?) ?? '',
    );
  }

  final int id;
  final String title;
  final String? author;
  final String? langCode;
  final String? textDir;
  final String? fileFormat;
  final String? filePath;
  final String status;
  final int totalChapters;
  final int totalSentences;
  final int currentChapter;
  final int currentSentence;
  final String? lastReadAt;
  final String addedAt;
}

class ReaderSentence {
  const ReaderSentence({
    required this.id,
    required this.bookId,
    required this.chapterIndex,
    required this.sentenceIndex,
    required this.text,
  });

  factory ReaderSentence.fromRow(Map<String, Object?> row) {
    return ReaderSentence(
      id: (row['id'] as num).toInt(),
      bookId: (row['book_id'] as num).toInt(),
      chapterIndex: (row['chapter_index'] as num?)?.toInt() ?? 0,
      sentenceIndex: (row['sentence_index'] as num?)?.toInt() ?? 0,
      text: (row['text_content'] as String?) ?? '',
    );
  }

  final int id;
  final int bookId;
  final int chapterIndex;
  final int sentenceIndex;
  final String text;
}

/// The current reading position of a book plus display progress.
class ReaderPosition {
  const ReaderPosition({
    required this.bookId,
    required this.chapter,
    required this.sentence,
    required this.sentenceRow,
    required this.ordinal,
    required this.totalSentences,
  });

  final int bookId;
  final int chapter;
  final int sentence;

  /// The sentence row at the position, or null for an empty book.
  final ReaderSentence? sentenceRow;

  /// 1-based number of the current sentence within the whole book
  /// (0 when the book has no sentences yet).
  final int ordinal;

  final int totalSentences;
}

class ImportResult {
  const ImportResult({
    required this.bookId,
    required this.chapterIndex,
    required this.inserted,
    required this.startIndex,
    required this.totalSentences,
  });

  final int bookId;
  final int chapterIndex;
  final int inserted;
  final int startIndex;
  final int totalSentences;
}

class NavigationResult {
  const NavigationResult({
    required this.bookId,
    required this.atBoundary,
    required this.chapter,
    required this.sentence,
    required this.sentenceId,
    required this.text,
  });

  final int bookId;
  final bool atBoundary;
  final int chapter;
  final int sentence;
  final int? sentenceId;
  final String text;
}

class ReaderClip {
  const ReaderClip({
    required this.id,
    required this.title,
    required this.sourceLabel,
    required this.langCode,
    required this.textDir,
    required this.fullText,
    required this.currentSentence,
    required this.createdAt,
    this.chapterTitle,
  });

  factory ReaderClip.fromRow(Map<String, Object?> row) {
    return ReaderClip(
      id: (row['id'] as num).toInt(),
      title: row['title'] as String?,
      sourceLabel: row['source_label'] as String?,
      langCode: row['lang_code'] as String?,
      textDir: row['text_dir'] as String?,
      fullText: (row['full_text'] as String?) ?? '',
      currentSentence: (row['current_sentence'] as num?)?.toInt() ?? 0,
      createdAt: (row['created_at'] as String?) ?? '',
      chapterTitle: row['chapter_title'] as String?,
    );
  }

  final int id;
  final String? title;
  final String? sourceLabel;
  final String? langCode;
  final String? textDir;
  final String fullText;
  final int currentSentence;
  final String createdAt;

  /// Chapter title this clip was taken from (schema v7), when the
  /// clip came from a book chapter; null for pasted clips.
  final String? chapterTitle;
}

class ClipSentence {
  const ClipSentence({
    required this.clipId,
    required this.title,
    required this.position,
    required this.total,
    required this.text,
  });

  final int clipId;
  final String? title;
  final int position;
  final int total;
  final String text;
}

/// Result of a read-aloud lookup: the exact text the UI layer hands to
/// the TTS backend, plus where it came from.
class ReadAloudResult {
  const ReadAloudResult({
    required this.text,
    this.sentenceId,
    this.bookId,
    this.clipId,
    this.position,
    this.langCode,
  });

  /// The sentence text to speak (Python `spoken_summary` of `read_aloud`).
  final String text;
  final int? sentenceId;
  final int? bookId;
  final int? clipId;

  /// 0-based sentence position inside the clip (clips only).
  final int? position;

  /// Language of the book/clip the sentence belongs to, for TTS.
  final String? langCode;
}

class AdvanceClipResult {
  const AdvanceClipResult({
    required this.clipId,
    required this.atBoundary,
    required this.position,
    required this.total,
    required this.text,
  });

  final int clipId;
  final bool atBoundary;
  final int? position;
  final int? total;
  final String? text;
}

class ReaderService {
  ReaderService(this._db);

  final AppDatabase _db;

  Database get _conn => _db.db;

  static const int defaultSentenceLimit = 1;
  static const int maxSentenceChars = 600;

  /// The formats the reader can actually import. Until change-set 7
  /// this list also promised 'pdf', which no code path could read — an
  /// honesty bug (audit finding ⑧). PDF stays out until the owner
  /// decides on the commercial extractor (`syncfusion_flutter_pdf`);
  /// see `docs/licenses_and_sources.md` and `book_import.dart`.
  static const List<String> bookFormats = ['txt', 'epub', 'md'];

  static String _utcNowIso() => DateTime.now().toUtc().toIso8601String();

  // ---------------------------------------------------------------------
  // Sentence splitting (port of Python `split_sentences`)
  // ---------------------------------------------------------------------

  /// Minimal abbreviation protection for the naive splitter, in the same
  /// order as the Python reference (the order matters: masking is applied
  /// abbreviation by abbreviation and placeholders accumulate).
  static const List<String> abbreviations = [
    'z.b', 'z.t', 'u.a', 'u.s.w', 'd.h', 'vgl', 'nr', 'mr', 'mrs', 'ms', 'dr',
    'st', 'ca', 'etc', 'bzw', 'inkl', 'zzgl', 'abs', 'art', 'ff',
  ];

  static const String _dotPlaceholder = '\u0000DOT\u0000';

  static bool _isAbbrevGuardChar(String ch) {
    final code = ch.codeUnitAt(0);
    // [A-Za-z\u00c0-\u024f] from the Python lookbehind.
    return (code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A) ||
        (code >= 0xC0 && code <= 0x24F);
  }

  static bool _isWhitespace(String ch) =>
      ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\f' || ch == '\v';

  /// Masks decimal points (`3.5`) so they are not treated as sentence ends.
  static String _maskDecimals(String text) {
    final buf = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == '.' &&
          i > 0 &&
          i + 1 < text.length &&
          _isDigit(text[i - 1]) &&
          _isDigit(text[i + 1])) {
        buf.write(_dotPlaceholder);
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  static bool _isDigit(String ch) {
    final code = ch.codeUnitAt(0);
    return code >= 0x30 && code <= 0x39;
  }

  /// Masks one abbreviation (case-insensitive, followed by `.` and then
  /// whitespace or end of text, not preceded by a letter) wherever it
  /// occurs, appending the original matches to [tokens].
  static String _maskAbbreviation(String text, String abbr, List<String> tokens) {
    final lowerText = text.toLowerCase();
    final needle = abbr.toLowerCase();
    final buf = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final idx = lowerText.indexOf(needle, i);
      if (idx < 0) {
        buf.write(text.substring(i));
        break;
      }
      final end = idx + needle.length;
      final precededByLetter = idx > 0 && _isAbbrevGuardChar(text[idx - 1]);
      final hasDot = end < text.length && text[end] == '.';
      final followedOk =
          hasDot && (end + 1 >= text.length || _isWhitespace(text[end + 1]));
      if (!precededByLetter && followedOk) {
        buf.write(text.substring(i, idx));
        tokens.add(text.substring(idx, end + 1));
        buf.write('\u0001${tokens.length - 1}\u0001');
        i = end + 1;
      } else {
        buf.write(text.substring(i, idx + 1));
        i = idx + 1;
      }
    }
    return buf.toString();
  }

  /// Splits [masked] on `[.!?…] + whitespace` where the next character is
  /// not whitespace, `]`, `)`, `"`, `'` or `»` (the Python split regex).
  static List<String> _splitMasked(String masked) {
    const enders = {'.', '!', '?', '…'};
    const blockedNext = {']', ')', '"', "'", '»'};
    final parts = <String>[];
    var start = 0;
    var i = 0;
    while (i < masked.length) {
      if (enders.contains(masked[i])) {
        var j = i + 1;
        while (j < masked.length && _isWhitespace(masked[j])) {
          j++;
        }
        if (j > i + 1 &&
            j < masked.length &&
            !_isWhitespace(masked[j]) &&
            !blockedNext.contains(masked[j])) {
          parts.add(masked.substring(start, i + 1));
          start = j;
          i = j;
          continue;
        }
      }
      i++;
    }
    parts.add(masked.substring(start));
    return parts;
  }

  /// Naive sentence splitter: split on [.!?…] + whitespace, protecting
  /// common abbreviations (z.B., etc., Dr., ...) and decimals. Protected
  /// patterns are masked with placeholders before the split and restored
  /// afterwards - no NLP, deterministic, exactly like the Python reference.
  static List<String> splitSentences(String text) {
    var working = text.trim();
    if (working.isEmpty) return const [];
    working = _maskDecimals(working);
    final tokens = <String>[];
    for (final abbr in abbreviations) {
      working = _maskAbbreviation(working, abbr, tokens);
    }
    final parts = _splitMasked(working);
    final out = <String>[];
    for (final rawPart in parts) {
      var part = rawPart.trim();
      if (part.isEmpty) continue;
      part = part.replaceAll(_dotPlaceholder, '.');
      for (var i = 0; i < tokens.length; i++) {
        part = part.replaceAll('\u0001$i\u0001', tokens[i]);
      }
      // Trim overlong fragments at word boundaries.
      if (part.length > maxSentenceChars) {
        final words = part.split(' ');
        var buf = <String>[];
        for (final w in words) {
          buf.add(w);
          if (buf.join(' ').length >= maxSentenceChars) {
            out.add(buf.join(' '));
            buf = [];
          }
        }
        if (buf.isNotEmpty) out.add(buf.join(' '));
      } else {
        out.add(part);
      }
    }
    return out;
  }

  // ---------------------------------------------------------------------
  // Library
  // ---------------------------------------------------------------------

  Future<List<ReaderBook>> library() async {
    final rows = await _conn.query(
      'books_library',
      columns: [
        'id', 'title', 'author', 'lang_code', 'text_dir', 'file_format',
        'file_path', 'status', 'total_chapters', 'total_sentences',
        'current_chapter', 'current_sentence', 'last_read_at', 'added_at',
      ],
      orderBy: 'added_at DESC',
    );
    return rows.map(ReaderBook.fromRow).toList();
  }

  /// Inserts a `books_library` row with status 'queued' and returns its id.
  Future<int> addBook({
    required String title,
    required String author,
    String langCode = 'en',
    String textDir = 'ltr',
    String fileFormat = 'txt',
    String filePath = 'pasted-text',
  }) async {
    if (title.trim().isEmpty) {
      throw ArgumentError('title must be a non-empty string');
    }
    if (author.trim().isEmpty) {
      throw ArgumentError('author must be a non-empty string');
    }
    if (langCode.trim().isEmpty) {
      throw ArgumentError('lang_code must be a non-empty string');
    }
    if (textDir != 'ltr' && textDir != 'rtl') {
      throw ArgumentError("text_dir must be 'ltr' or 'rtl'");
    }
    final format = fileFormat.trim().toLowerCase();
    if (!bookFormats.contains(format)) {
      throw ArgumentError('file_format must be one of $bookFormats');
    }
    if (filePath.trim().isEmpty) {
      throw ArgumentError('file_path must be a non-empty string');
    }
    return _conn.insert('books_library', {
      'title': title.trim(),
      'author': author.trim(),
      'lang_code': langCode.trim().toLowerCase(),
      'text_dir': textDir,
      'file_format': format,
      'file_path': filePath.trim(),
      'status': 'queued',
      'added_at': _utcNowIso(),
    });
  }

  Future<ReaderBook?> getBook(int bookId) async {
    final rows = await _conn.query(
      'books_library',
      where: 'id = ?',
      whereArgs: [bookId],
      limit: 1,
    );
    return rows.isEmpty ? null : ReaderBook.fromRow(rows.first);
  }

  /// Imports a parsed book file (change-set 7, see [BookImport]): one
  /// `books_library` row plus the sentences of every chapter, in order,
  /// through the same [addBook]/[importSentences] path pasted-text
  /// books take — so position persistence, read-aloud and clips work
  /// unchanged. Chapters whose text yields no sentences are skipped;
  /// a book with no readable chapter at all is rejected BEFORE the row
  /// is created, so a failed import leaves no empty book behind.
  Future<({int bookId, int chapters, int totalSentences})> importBook({
    required String title,
    required String author,
    required String langCode,
    required String textDir,
    required String fileFormat,
    required String filePath,
    required List<ImportedChapter> chapters,
  }) async {
    final readable = [
      for (final chapter in chapters)
        if (splitSentences(chapter.text).isNotEmpty) chapter,
    ];
    if (readable.isEmpty) {
      throw ArgumentError('the file contains no readable sentences');
    }
    final bookId = await addBook(
      title: title,
      author: author,
      langCode: langCode,
      textDir: textDir,
      fileFormat: fileFormat,
      filePath: filePath,
    );
    var total = 0;
    for (var i = 0; i < readable.length; i++) {
      final result = await importSentences(bookId, i, readable[i].text);
      total = result.totalSentences;
      // Phase 4 (schema v7): the chapter title is persisted too —
      // until v7 it was extracted at import and then dropped.
      await _conn.insert(
        'book_chapters',
        {
          'book_id': bookId,
          'chapter_index': i,
          'title': readable[i].title,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    return (bookId: bookId, chapters: readable.length, totalSentences: total);
  }

  /// Chapter titles of a book (schema v7 `book_chapters`), keyed by
  /// chapter index. Books imported before v7 have no rows and return
  /// an empty map — the UI then shows no chapter heading, honestly.
  Future<Map<int, String>> chapterTitles(int bookId) async {
    final rows = await _conn.query(
      'book_chapters',
      columns: ['chapter_index', 'title'],
      where: 'book_id = ?',
      whereArgs: [bookId],
      orderBy: 'chapter_index ASC',
    );
    return {
      for (final row in rows)
        (row['chapter_index'] as num).toInt():
            (row['title'] as String?) ?? '',
    };
  }

  // ---------------------------------------------------------------------
  // Sentences
  // ---------------------------------------------------------------------

  /// Splits [text] into sentences and appends them to chapter
  /// [chapterIndex] with continuing sentence indices.
  Future<ImportResult> importSentences(
    int bookId,
    int chapterIndex,
    String text,
  ) async {
    if (bookId < 1) throw ArgumentError('book_id must be int >= 1');
    if (chapterIndex < 0) {
      throw ArgumentError('chapter_index must be int >= 0');
    }
    final sentences = splitSentences(text);
    if (sentences.isEmpty) {
      throw ArgumentError('text contains no sentences');
    }
    final book = await getBook(bookId);
    if (book == null) throw ArgumentError('unknown book id $bookId');

    final last = await _conn.query(
      'book_sentences',
      columns: ['sentence_index'],
      where: 'book_id = ? AND chapter_index = ?',
      whereArgs: [bookId, chapterIndex],
      orderBy: 'sentence_index DESC',
      limit: 1,
    );
    final start = last.isEmpty
        ? 0
        : ((last.first['sentence_index'] as num?)?.toInt() ?? -1) + 1;

    var insertedTotal = 0;
    await _conn.transaction((txn) async {
      for (var offset = 0; offset < sentences.length; offset++) {
        await txn.insert('book_sentences', {
          'book_id': bookId,
          'chapter_index': chapterIndex,
          'sentence_index': start + offset,
          'text_content': sentences[offset],
        });
      }
      final totals = await txn.rawQuery(
        'SELECT COUNT(DISTINCT chapter_index) AS chapters, COUNT(*) AS total '
        'FROM book_sentences WHERE book_id = ?',
        [bookId],
      );
      insertedTotal = (totals.first['total'] as num).toInt();
      await txn.update(
        'books_library',
        {
          'total_chapters': (totals.first['chapters'] as num).toInt(),
          'total_sentences': insertedTotal,
        },
        where: 'id = ?',
        whereArgs: [bookId],
      );
    });
    return ImportResult(
      bookId: bookId,
      chapterIndex: chapterIndex,
      inserted: sentences.length,
      startIndex: start,
      totalSentences: insertedTotal,
    );
  }

  Future<ReaderSentence?> sentenceAt(int bookId, int chapter, int sentence) async {
    final rows = await _conn.query(
      'book_sentences',
      where: 'book_id = ? AND chapter_index = ? AND sentence_index = ?',
      whereArgs: [bookId, chapter, sentence],
      limit: 1,
    );
    return rows.isEmpty ? null : ReaderSentence.fromRow(rows.first);
  }

  /// The persisted position of a book, with its sentence row and progress.
  Future<ReaderPosition> position(int bookId) async {
    final book = await getBook(bookId);
    if (book == null) throw ArgumentError('unknown book id $bookId');
    final row = await sentenceAt(bookId, book.currentChapter, book.currentSentence);
    var ordinal = 0;
    if (row != null) {
      final count = await _conn.rawQuery(
        'SELECT COUNT(*) AS c FROM book_sentences WHERE book_id = ? AND '
        '(chapter_index < ? OR (chapter_index = ? AND sentence_index <= ?))',
        [bookId, book.currentChapter, book.currentChapter, book.currentSentence],
      );
      ordinal = (count.first['c'] as num).toInt();
    }
    return ReaderPosition(
      bookId: bookId,
      chapter: book.currentChapter,
      sentence: book.currentSentence,
      sentenceRow: row,
      ordinal: ordinal,
      totalSentences: book.totalSentences,
    );
  }

  /// Marks the book 'reading' and returns its (persisted) position. A fresh
  /// book starts at its first stored sentence.
  Future<ReaderPosition> openBook(int bookId) async {
    if (bookId < 1) throw ArgumentError('book_id must be int >= 1');
    final book = await getBook(bookId);
    if (book == null) throw ArgumentError('unknown book id $bookId');
    var chapter = book.currentChapter;
    var sentence = book.currentSentence;
    if (chapter == 0 && sentence == 0) {
      final first = await _conn.query(
        'book_sentences',
        columns: ['chapter_index', 'sentence_index'],
        where: 'book_id = ?',
        whereArgs: [bookId],
        orderBy: 'chapter_index, sentence_index',
        limit: 1,
      );
      if (first.isNotEmpty) {
        chapter = (first.first['chapter_index'] as num?)?.toInt() ?? 0;
        sentence = (first.first['sentence_index'] as num?)?.toInt() ?? 0;
      }
    }
    await _conn.update(
      'books_library',
      {
        'status': 'reading',
        'current_chapter': chapter,
        'current_sentence': sentence,
        'last_read_at': _utcNowIso(),
      },
      where: 'id = ?',
      whereArgs: [bookId],
    );
    return position(bookId);
  }

  Future<({int chapter, int sentence})?> _nextPosition(
    int bookId,
    int chapter,
    int sentence, {
    required bool forward,
  }) async {
    final List<Map<String, Object?>> rows;
    if (forward) {
      rows = await _conn.query(
        'book_sentences',
        columns: ['chapter_index', 'sentence_index'],
        where: 'book_id = ? AND (chapter_index > ? OR '
            '(chapter_index = ? AND sentence_index > ?))',
        whereArgs: [bookId, chapter, chapter, sentence],
        orderBy: 'chapter_index, sentence_index',
        limit: 1,
      );
    } else {
      rows = await _conn.query(
        'book_sentences',
        columns: ['chapter_index', 'sentence_index'],
        where: 'book_id = ? AND (chapter_index < ? OR '
            '(chapter_index = ? AND sentence_index < ?))',
        whereArgs: [bookId, chapter, chapter, sentence],
        orderBy: 'chapter_index DESC, sentence_index DESC',
        limit: 1,
      );
    }
    if (rows.isEmpty) return null;
    return (
      chapter: (rows.first['chapter_index'] as num?)?.toInt() ?? 0,
      sentence: (rows.first['sentence_index'] as num?)?.toInt() ?? 0,
    );
  }

  Future<NavigationResult> _navigate(int bookId, {required bool forward}) async {
    if (bookId < 1) throw ArgumentError('book_id must be int >= 1');
    final book = await getBook(bookId);
    if (book == null) throw ArgumentError('unknown book id $bookId');
    final chapter = book.currentChapter;
    final sentence = book.currentSentence;
    final pos = await _nextPosition(bookId, chapter, sentence, forward: forward);
    if (pos == null) {
      return NavigationResult(
        bookId: bookId,
        atBoundary: true,
        chapter: chapter,
        sentence: sentence,
        sentenceId: null,
        text: '',
      );
    }
    final row = await sentenceAt(bookId, pos.chapter, pos.sentence);
    await _conn.update(
      'books_library',
      {
        'current_chapter': pos.chapter,
        'current_sentence': pos.sentence,
        'last_read_at': _utcNowIso(),
      },
      where: 'id = ?',
      whereArgs: [bookId],
    );
    return NavigationResult(
      bookId: bookId,
      atBoundary: false,
      chapter: pos.chapter,
      sentence: pos.sentence,
      sentenceId: row?.id,
      text: row?.text ?? '',
    );
  }

  // ---------------------------------------------------------------------
  // Read aloud
  // ---------------------------------------------------------------------

  /// Port of Python `read_aloud(sentence_id)`: looks the sentence up by
  /// its row id and returns its text as the text to speak.
  ///
  /// Semantics mapping (Python -> Dart): Python injects a `voice` object
  /// (announces the text) and a `player` object (`play(text)`) into the
  /// service and reports `spoken`/`played` flags. This app injects TTS at
  /// the UI layer instead (`AppScope`'s `TtsBackend`), so the service
  /// only performs the lookup and returns the text in [ReadAloudResult];
  /// the screen stops any current speech and calls `tts.speak(text)`.
  /// Like Python, this performs NO position/state side effects: the
  /// book's persisted reading position is not moved.
  Future<ReadAloudResult> readAloud(int sentenceId) async {
    if (sentenceId < 1) throw ArgumentError('sentence_id must be int >= 1');
    final rows = await _conn.query(
      'book_sentences',
      where: 'id = ?',
      whereArgs: [sentenceId],
      limit: 1,
    );
    if (rows.isEmpty) throw ArgumentError('unknown sentence id $sentenceId');
    final sentence = ReaderSentence.fromRow(rows.first);
    final book = await getBook(sentence.bookId);
    return ReadAloudResult(
      text: sentence.text,
      sentenceId: sentence.id,
      bookId: sentence.bookId,
      langCode: book?.langCode,
    );
  }

  /// Clip analogue of [readAloud]: returns the text of the clip sentence
  /// at [position] (default: the clip's persisted current position).
  /// Like the Python book version it has no side effects — in particular
  /// it does NOT persist a new position; use [jumpToClipSentence] or
  /// [advanceClip]/[retreatClip] to move.
  Future<ReadAloudResult> readAloudClip(int clipId, {int? position}) async {
    if (clipId < 1) throw ArgumentError('clip_id must be int >= 1');
    final clip = await getClip(clipId);
    if (clip == null) throw ArgumentError('unknown clip id $clipId');
    final sentences = splitSentences(clip.fullText);
    final pos = position ?? clip.currentSentence;
    if (pos < 0 || pos >= sentences.length) {
      throw ArgumentError('clip sentence position $pos out of range');
    }
    return ReadAloudResult(
      text: sentences[pos],
      clipId: clip.id,
      position: pos,
      langCode: clip.langCode,
    );
  }

  Future<NavigationResult> nextSentence(int bookId) =>
      _navigate(bookId, forward: true);

  Future<NavigationResult> prevSentence(int bookId) =>
      _navigate(bookId, forward: false);

  /// Status 'finished'. The sentence rows stay as the persisted cache; the
  /// position is kept, so reopening the book resumes where it was closed.
  Future<void> closeBook(int bookId) async {
    if (bookId < 1) throw ArgumentError('book_id must be int >= 1');
    final book = await getBook(bookId);
    if (book == null) throw ArgumentError('unknown book id $bookId');
    await _conn.update(
      'books_library',
      {'status': 'finished', 'last_read_at': _utcNowIso()},
      where: 'id = ?',
      whereArgs: [bookId],
    );
  }

  // ---------------------------------------------------------------------
  // Clips
  // ---------------------------------------------------------------------

  /// Stores a reading clip (full text persisted; the split happens on read)
  /// and returns its id. [chapterTitle] (schema v7) records the book
  /// chapter the clip came from, when it came from one.
  Future<int> addClip({
    required String title,
    required String fullText,
    String langCode = 'en',
    String textDir = 'ltr',
    String? sourceLabel,
    String? chapterTitle,
  }) async {
    if (title.trim().isEmpty) {
      throw ArgumentError('title must be a non-empty string');
    }
    if (langCode.trim().isEmpty) {
      throw ArgumentError('lang_code must be a non-empty string');
    }
    if (textDir != 'ltr' && textDir != 'rtl') {
      throw ArgumentError("text_dir must be 'ltr' or 'rtl'");
    }
    if (fullText.trim().isEmpty) {
      throw ArgumentError('full_text must be a non-empty string');
    }
    return _conn.insert('reading_clips', {
      'title': title.trim(),
      'source_label': sourceLabel,
      'lang_code': langCode.trim().toLowerCase(),
      'text_dir': textDir,
      'full_text': fullText,
      'created_at': _utcNowIso(),
      'chapter_title': chapterTitle,
    });
  }

  /// Creates a clip from one chapter of an imported book: the
  /// chapter's sentences become the clip text and the persisted
  /// chapter title (schema v7) rides along on the clip. Throws
  /// [ArgumentError] for an unknown book/chapter.
  Future<int> addClipFromChapter({
    required int bookId,
    required int chapterIndex,
  }) async {
    final book = await getBook(bookId);
    if (book == null) throw ArgumentError('unknown book id $bookId');
    final rows = await _conn.query(
      'book_sentences',
      columns: ['text_content'],
      where: 'book_id = ? AND chapter_index = ?',
      whereArgs: [bookId, chapterIndex],
      orderBy: 'sentence_index ASC',
    );
    if (rows.isEmpty) {
      throw ArgumentError('book $bookId has no chapter $chapterIndex');
    }
    final titles = await chapterTitles(bookId);
    final chapterTitle = titles[chapterIndex];
    return addClip(
      title: (chapterTitle != null && chapterTitle.isNotEmpty)
          ? chapterTitle
          : book.title,
      fullText: rows.map((row) => (row['text_content'] as String?) ?? '').join(' '),
      langCode: book.langCode ?? 'en',
      textDir: book.textDir ?? 'ltr',
      sourceLabel: book.title,
      chapterTitle: chapterTitle,
    );
  }

  Future<ReaderClip?> getClip(int clipId) async {
    final rows = await _conn.query(
      'reading_clips',
      where: 'id = ?',
      whereArgs: [clipId],
      limit: 1,
    );
    return rows.isEmpty ? null : ReaderClip.fromRow(rows.first);
  }

  Future<List<ReaderClip>> listClips() async {
    final rows = await _conn.query('reading_clips', orderBy: 'created_at DESC');
    return rows.map(ReaderClip.fromRow).toList();
  }

  /// Splits the clip's full text on the fly (never persisted); 0-based
  /// paging with [start] and [limit].
  Future<List<ClipSentence>> clipSentences(
    int clipId, {
    int start = 0,
    int limit = defaultSentenceLimit,
  }) async {
    if (clipId < 1) throw ArgumentError('clip_id must be int >= 1');
    if (start < 0) throw ArgumentError('start must be int >= 0');
    if (limit < 1) throw ArgumentError('limit must be int >= 1');
    final clip = await getClip(clipId);
    if (clip == null) throw ArgumentError('unknown clip id $clipId');
    final sentences = splitSentences(clip.fullText);
    final window = sentences.skip(start).take(limit).toList();
    return [
      for (var i = 0; i < window.length; i++)
        ClipSentence(
          clipId: clip.id,
          title: clip.title,
          position: start + i,
          total: sentences.length,
          text: window[i],
        ),
    ];
  }

  /// Bumps the clip's persisted position by one and returns the sentence
  /// there. Mirrors the Python reference exactly, including its end
  /// behaviour: the position clamps to the last sentence instead of
  /// running past it.
  Future<AdvanceClipResult> advanceClip(int clipId) async {
    final clip = await getClip(clipId);
    if (clip == null) throw ArgumentError('unknown clip id $clipId');
    final sentences = splitSentences(clip.fullText);
    final current = clip.currentSentence;
    if (current >= sentences.length) {
      return AdvanceClipResult(
        clipId: clipId,
        atBoundary: true,
        position: null,
        total: null,
        text: null,
      );
    }
    final pos = current >= 0 ? math.min(current + 1, sentences.length - 1) : 0;
    await _conn.update(
      'reading_clips',
      {'current_sentence': pos},
      where: 'id = ?',
      whereArgs: [clipId],
    );
    return AdvanceClipResult(
      clipId: clipId,
      atBoundary: false,
      position: pos,
      total: sentences.length,
      text: sentences[pos],
    );
  }

  /// Deletes a library book with all its sentences (the
  /// `book_sentences` rows cascade via the foreign key). The reading
  /// position lives on the book row itself, so nothing else dangles.
  /// Returns true when a book was actually deleted.
  Future<bool> deleteBook(int bookId) async {
    if (bookId < 1) throw ArgumentError('book_id must be int >= 1');
    final deleted = await _conn.delete(
      'books_library',
      where: 'id = ?',
      whereArgs: [bookId],
    );
    return deleted > 0;
  }

  /// Deletes the `reading_clips` row for [clipId]. Returns true when a
  /// row was actually deleted (rowcount > 0), false for an unknown id.
  Future<bool> deleteClip(int clipId) async {
    if (clipId < 1) throw ArgumentError('clip_id must be int >= 1');
    final deleted = await _conn.delete(
      'reading_clips',
      where: 'id = ?',
      whereArgs: [clipId],
    );
    return deleted > 0;
  }

  /// Jumps the clip's persisted position to [position] (0-based) and
  /// returns the sentence there. This is the persistence counterpart of
  /// tapping a sentence in the clip's sentence list.
  Future<ClipSentence> jumpToClipSentence(int clipId, int position) async {
    if (clipId < 1) throw ArgumentError('clip_id must be int >= 1');
    final clip = await getClip(clipId);
    if (clip == null) throw ArgumentError('unknown clip id $clipId');
    final sentences = splitSentences(clip.fullText);
    if (position < 0 || position >= sentences.length) {
      throw ArgumentError('clip sentence position $position out of range');
    }
    await _conn.update(
      'reading_clips',
      {'current_sentence': position},
      where: 'id = ?',
      whereArgs: [clipId],
    );
    return ClipSentence(
      clipId: clip.id,
      title: clip.title,
      position: position,
      total: sentences.length,
      text: sentences[position],
    );
  }

  /// Moves the clip's persisted position one sentence back (clamped at
  /// the first sentence, mirroring [advanceClip]'s end clamp) and returns
  /// the sentence there.
  Future<AdvanceClipResult> retreatClip(int clipId) async {
    final clip = await getClip(clipId);
    if (clip == null) throw ArgumentError('unknown clip id $clipId');
    final sentences = splitSentences(clip.fullText);
    if (sentences.isEmpty || clip.currentSentence < 0) {
      return AdvanceClipResult(
        clipId: clipId,
        atBoundary: true,
        position: null,
        total: null,
        text: null,
      );
    }
    final pos = math.max(clip.currentSentence - 1, 0);
    await _conn.update(
      'reading_clips',
      {'current_sentence': pos},
      where: 'id = ?',
      whereArgs: [clipId],
    );
    return AdvanceClipResult(
      clipId: clipId,
      atBoundary: false,
      position: pos,
      total: sentences.length,
      text: sentences[pos],
    );
  }
}
