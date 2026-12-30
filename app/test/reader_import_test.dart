import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/book_import.dart';
import 'package:liveflow/core/services/reader_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Change-set 7: `ReaderService.importBook` — imported files become
/// normal library books (chapters, sentence split, persisted position),
/// and the format list no longer promises PDF.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late ReaderService reader;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_reader_import_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    reader = ReaderService(db);
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('importBook stores chapters and sentences; position persists', () async {
    final result = await reader.importBook(
      title: 'Zwei Kapitel',
      author: 'Ada Autorin',
      langCode: 'de',
      textDir: 'ltr',
      fileFormat: 'epub',
      filePath: 'zwei.epub',
      chapters: const [
        ImportedChapter(
          title: 'Eins',
          text: 'Erster Satz. Zweiter Satz.',
        ),
        ImportedChapter(
          title: 'Zwei',
          text: 'Dritter Satz. Vierter Satz. Fünfter Satz.',
        ),
      ],
    );
    expect(result.chapters, 2);
    expect(result.totalSentences, 5);

    final book = await reader.getBook(result.bookId);
    expect(book, isNotNull);
    expect(book!.fileFormat, 'epub');
    expect(book.filePath, 'zwei.epub');
    expect(book.totalChapters, 2);
    expect(book.totalSentences, 5);

    // Reading starts at the first sentence of chapter 1 ...
    var position = await reader.openBook(result.bookId);
    expect(position.chapter, 0);
    expect(position.sentenceRow!.text, 'Erster Satz.');
    expect(position.ordinal, 1);

    // ... navigation crosses the chapter boundary ...
    await reader.nextSentence(result.bookId);
    final crossed = await reader.nextSentence(result.bookId);
    expect(crossed.chapter, 1);
    expect(crossed.text, 'Dritter Satz.');

    // ... and the position survives close/reopen (persisted on the row).
    await reader.closeBook(result.bookId);
    position = await reader.openBook(result.bookId);
    expect(position.chapter, 1);
    expect(position.ordinal, 3);
    expect(position.sentenceRow!.text, 'Dritter Satz.');
  });

  test('importBook skips sentence-less chapters and rejects empty books',
      () async {
    final result = await reader.importBook(
      title: 'Mit Leerem',
      author: 'A',
      langCode: 'en',
      textDir: 'ltr',
      fileFormat: 'txt',
      filePath: 'x.txt',
      chapters: const [
        ImportedChapter(title: 'Leer', text: '   '),
        ImportedChapter(title: 'Text', text: 'Only sentence.'),
      ],
    );
    expect(result.chapters, 1);
    expect(result.totalSentences, 1);

    await expectLater(
      reader.importBook(
        title: 'Ganz Leer',
        author: 'A',
        langCode: 'en',
        textDir: 'ltr',
        fileFormat: 'txt',
        filePath: 'y.txt',
        chapters: const [ImportedChapter(title: 'Leer', text: ' ')],
      ),
      throwsArgumentError,
    );
    // The rejected import created no book row.
    final library = await reader.library();
    expect(library.map((b) => b.title), ['Mit Leerem']);
  });

  test('phase 4: chapter titles persist at import and ride on clips',
      () async {
    final result = await reader.importBook(
      title: 'Zwei Kapitel',
      author: 'Ada Autorin',
      langCode: 'de',
      textDir: 'ltr',
      fileFormat: 'epub',
      filePath: 'zwei.epub',
      chapters: const [
        ImportedChapter(title: 'Anfang', text: 'Erster Satz. Zweiter Satz.'),
        ImportedChapter(title: '', text: 'Dritter Satz.'),
      ],
    );
    expect(await reader.chapterTitles(result.bookId), {0: 'Anfang', 1: ''});

    final clipId = await reader.addClipFromChapter(
      bookId: result.bookId,
      chapterIndex: 0,
    );
    final clip = await reader.getClip(clipId);
    expect(clip!.chapterTitle, 'Anfang');
    expect(clip.title, 'Anfang');
    expect(clip.fullText, contains('Erster Satz.'));

    // A pasted clip keeps chapterTitle null.
    final pastedId = await reader.addClip(title: 'Notiz', fullText: 'Text.');
    expect((await reader.getClip(pastedId))!.chapterTitle, isNull);

    await expectLater(
      reader.addClipFromChapter(bookId: result.bookId, chapterIndex: 9),
      throwsArgumentError,
    );
    await expectLater(
      reader.addClipFromChapter(bookId: 999, chapterIndex: 0),
      throwsArgumentError,
    );
  });

  test('bookFormats is honest: txt/epub/md, no pdf promise', () async {
    expect(ReaderService.bookFormats, ['txt', 'epub', 'md']);
    await expectLater(
      reader.addBook(title: 'T', author: 'A', fileFormat: 'pdf'),
      throwsArgumentError,
    );
  });
}
