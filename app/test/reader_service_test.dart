import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/reader_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Tests for the Dart port of the Python reader (`modules/reader.py`).
///
/// The `splitSentences` expectations were generated on 2026-12-28 with
/// python3 from the UNMODIFIED Python reference `split_sentences`, e.g.:
///
///   'Dr. Smith went to Washington. He saw Mr. Jones there. '
///   'It was 3.5 miles away.'
///     -> ['Dr. Smith went to Washington.', 'He saw Mr. Jones there.',
///         'It was 3.5 miles away.']
///   'Das ist z.B. ein Test. Vgl. Nr. 5 und ca. 3.5 Meter! Alles klar?'
///     -> ['Das ist z.B. ein Test.', 'Vgl. Nr. 5 und ca. 3.5 Meter!',
///         'Alles klar?']
///   'Price is 12.99 dollars. That is cheap etc. Really it is. '
///   'Next sentence here.'
///     -> ['Price is 12.99 dollars.', 'That is cheap etc. Really it is.',
///         'Next sentence here.']
///   200 x 'word' + '. Short.' -> chunk lengths [604, 395, 6]
///     (overlong fragments are cut at word boundaries once the joined
///     buffer reaches 600 chars)
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late ReaderService reader;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_reader_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    reader = ReaderService(db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // Never mask the real test error with a cleanup failure.
    }
  });

  group('splitSentences (Python golden cases)', () {
    test('protects English abbreviations and decimals', () {
      expect(
        ReaderService.splitSentences(
          'Dr. Smith went to Washington. He saw Mr. Jones there. '
          'It was 3.5 miles away.',
        ),
        [
          'Dr. Smith went to Washington.',
          'He saw Mr. Jones there.',
          'It was 3.5 miles away.',
        ],
      );
    });

    test('protects German abbreviations and decimals', () {
      expect(
        ReaderService.splitSentences(
          'Das ist z.B. ein Test. Vgl. Nr. 5 und ca. 3.5 Meter! Alles klar?',
        ),
        [
          'Das ist z.B. ein Test.',
          'Vgl. Nr. 5 und ca. 3.5 Meter!',
          'Alles klar?',
        ],
      );
    });

    test('etc. mid-text does not end the sentence', () {
      expect(
        ReaderService.splitSentences(
          'Price is 12.99 dollars. That is cheap etc. Really it is. '
          'Next sentence here.',
        ),
        [
          'Price is 12.99 dollars.',
          'That is cheap etc. Really it is.',
          'Next sentence here.',
        ],
      );
    });

    test('splits on ! ? and ellipsis, and on repeated whitespace', () {
      expect(
        ReaderService.splitSentences(
          'First! Second? Third... Fourth: no split here. Fifth one.',
        ),
        ['First!', 'Second?', 'Third...', 'Fourth: no split here.', 'Fifth one.'],
      );
      expect(
        ReaderService.splitSentences('Hello world.  Double space split. Another one!'),
        ['Hello world.', 'Double space split.', 'Another one!'],
      );
      expect(
        ReaderService.splitSentences('Wait... what happened? She paused. Then left.'),
        ['Wait...', 'what happened?', 'She paused.', 'Then left.'],
      );
    });

    test('empty and punctuation-less input', () {
      expect(ReaderService.splitSentences(''), isEmpty);
      expect(ReaderService.splitSentences('   '), isEmpty);
      expect(ReaderService.splitSentences('One sentence only'), ['One sentence only']);
      expect(ReaderService.splitSentences('No punctuation at end'),
          ['No punctuation at end']);
    });

    test('unknown abbreviations are NOT protected (Python behaviour)', () {
      // 'e.g.' and 'i.e.' are not in the Python abbreviation list, so the
      // naive splitter breaks after them - the port keeps that behaviour.
      expect(
        ReaderService.splitSentences('Use e.g. something. And i.e. that.'),
        ['Use e.g.', 'something.', 'And i.e.', 'that.'],
      );
    });

    test('overlong fragments are cut at word boundaries (Python golden)', () {
      final text = '${List.filled(200, 'word').join(' ')}. Short.';
      final parts = ReaderService.splitSentences(text);
      expect(parts.map((part) => part.length).toList(), [604, 395, 6]);
      expect(parts.last, 'Short.');
    });
  });

  group('library and import', () {
    test('addBook validates and starts queued; library lists the book', () async {
      final id = await reader.addBook(title: '  Dune ', author: 'Frank Herbert');
      final books = await reader.library();
      expect(books, hasLength(1));
      expect(books.single.id, id);
      expect(books.single.title, 'Dune');
      expect(books.single.status, 'queued');
      expect(books.single.totalSentences, 0);

      expect(() => reader.addBook(title: '', author: 'X'), throwsArgumentError);
      expect(() => reader.addBook(title: 'X', author: ' '), throwsArgumentError);
      expect(
        () => reader.addBook(title: 'X', author: 'Y', textDir: 'up'),
        throwsArgumentError,
      );
      expect(
        () => reader.addBook(title: 'X', author: 'Y', fileFormat: 'docx'),
        throwsArgumentError,
      );
    });

    test('importSentences counts sentences and continues indices', () async {
      final id = await reader.addBook(title: 'T', author: 'A');
      final first = await reader.importSentences(
        id,
        0,
        'One. Two! Three? Four.',
      );
      expect(first.inserted, 4);
      expect(first.startIndex, 0);
      expect(first.totalSentences, 4);

      // A second import into the same chapter continues at index 4.
      final second = await reader.importSentences(id, 0, 'Five. Six.');
      expect(second.inserted, 2);
      expect(second.startIndex, 4);
      expect(second.totalSentences, 6);

      // A new chapter restarts its own indices and bumps total_chapters.
      final other = await reader.importSentences(id, 1, 'Chapter two starts.');
      expect(other.startIndex, 0);
      final book = await reader.getBook(id);
      expect(book!.totalSentences, 7);
      expect(book.totalChapters, 2);

      expect(await reader.sentenceAt(id, 0, 5), isNotNull);
      expect((await reader.sentenceAt(id, 0, 5))!.text, 'Six.');
      expect((await reader.sentenceAt(id, 1, 0))!.text, 'Chapter two starts.');

      expect(() => reader.importSentences(id, 0, '   '), throwsArgumentError);
      expect(() => reader.importSentences(9999, 0, 'Text.'), throwsArgumentError);
      expect(() => reader.importSentences(id, -1, 'Text.'), throwsArgumentError);
    });
  });

  group('navigation and persistence', () {
    Future<int> bookWithSentences() async {
      final id = await reader.addBook(title: 'T', author: 'A');
      await reader.importSentences(id, 0, 'Alpha. Beta. Gamma.');
      await reader.importSentences(id, 1, 'Delta. Epsilon.');
      return id;
    }

    test('openBook marks reading and starts at the first sentence', () async {
      final id = await bookWithSentences();
      final position = await reader.openBook(id);
      expect(position.chapter, 0);
      expect(position.sentence, 0);
      expect(position.sentenceRow!.text, 'Alpha.');
      expect(position.ordinal, 1);
      expect(position.totalSentences, 5);
      expect((await reader.getBook(id))!.status, 'reading');
      expect((await reader.getBook(id))!.lastReadAt, isNotNull);
    });

    test('next/prev walk across chapters, persist, and stop at boundaries',
        () async {
      final id = await bookWithSentences();
      await reader.openBook(id);

      var nav = await reader.nextSentence(id);
      expect(nav.atBoundary, isFalse);
      expect(nav.text, 'Beta.');
      nav = await reader.nextSentence(id);
      expect(nav.text, 'Gamma.');
      // Chapter boundary: (0,2) -> (1,0).
      nav = await reader.nextSentence(id);
      expect(nav.chapter, 1);
      expect(nav.sentence, 0);
      expect(nav.text, 'Delta.');

      // The position is persisted on the book row.
      final book = await reader.getBook(id);
      expect(book!.currentChapter, 1);
      expect(book.currentSentence, 0);

      nav = await reader.prevSentence(id);
      expect(nav.text, 'Gamma.');
      nav = await reader.nextSentence(id);
      nav = await reader.nextSentence(id);
      expect(nav.text, 'Epsilon.');
      nav = await reader.nextSentence(id);
      expect(nav.atBoundary, isTrue);
      // A boundary hit does not move the persisted position.
      final after = await reader.position(id);
      expect(after.sentenceRow!.text, 'Epsilon.');
      expect(after.ordinal, 5);
    });

    test('position survives closeBook and reopening', () async {
      final id = await bookWithSentences();
      await reader.openBook(id);
      await reader.nextSentence(id);
      await reader.nextSentence(id);
      await reader.closeBook(id);
      expect((await reader.getBook(id))!.status, 'finished');

      final reopened = await reader.openBook(id);
      expect(reopened.chapter, 0);
      expect(reopened.sentence, 2);
      expect(reopened.sentenceRow!.text, 'Gamma.');
      expect((await reader.getBook(id))!.status, 'reading');
    });

    test('unknown books raise ArgumentError', () async {
      expect(() => reader.openBook(4242), throwsArgumentError);
      expect(() => reader.nextSentence(4242), throwsArgumentError);
      expect(() => reader.prevSentence(4242), throwsArgumentError);
      expect(() => reader.closeBook(4242), throwsArgumentError);
    });
  });

  group('clips', () {
    test('addClip, clipSentences paging and advanceClip flow', () async {
      final clipId = await reader.addClip(
        title: 'Snippet',
        fullText: 'First clip sentence. Second one! Third one?',
        sourceLabel: 'paste',
      );
      final clip = await reader.getClip(clipId);
      expect(clip!.title, 'Snippet');
      expect(clip.currentSentence, 0);

      // On-the-fly split with paging; nothing is persisted as sentences.
      final page1 = await reader.clipSentences(clipId, start: 0, limit: 2);
      expect(page1.map((s) => s.text), ['First clip sentence.', 'Second one!']);
      expect(page1.first.total, 3);
      expect(page1.last.position, 1);
      final page2 = await reader.clipSentences(clipId, start: 2, limit: 2);
      expect(page2.map((s) => s.text), ['Third one?']);
      final defaultPage = await reader.clipSentences(clipId);
      expect(defaultPage, hasLength(1));
      expect(defaultPage.single.text, 'First clip sentence.');
      expect(await db.db.query('book_sentences'), isEmpty);

      // advanceClip mirrors the Python flow: 0 -> 1 -> 2 -> clamps at 2.
      var advance = await reader.advanceClip(clipId);
      expect(advance.atBoundary, isFalse);
      expect(advance.position, 1);
      expect(advance.text, 'Second one!');
      advance = await reader.advanceClip(clipId);
      expect(advance.position, 2);
      expect(advance.text, 'Third one?');
      advance = await reader.advanceClip(clipId);
      expect(advance.atBoundary, isFalse);
      expect(advance.position, 2);
      expect((await reader.getClip(clipId))!.currentSentence, 2);

      expect(() => reader.clipSentences(9999), throwsArgumentError);
      expect(() => reader.advanceClip(9999), throwsArgumentError);
      expect(
        () => reader.addClip(title: 'X', fullText: '  '),
        throwsArgumentError,
      );
    });
  });
}
