import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/diary_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

double _cosine(List<double> a, List<double> b) {
  var dot = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
  }
  return dot;
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late DiaryService diary;

  const cookingText =
      'Heute habe ich ein neues Rezept gekocht. Die Zutaten waren Tomaten, '
      'Zwiebeln und Knoblauch. Das Kochen hat Spass gemacht.';
  const doctorText =
      'Ich muss morgen zum Arzt wegen meiner Rueckenschmerzen und '
      'Kopfschmerzen. Ich fuehle mich krank und muede.';

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_diary_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    diary = DiaryService(db.db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // A failed test may leave the database open; never mask the real error.
    }
  });

  group('embedding (Python _embed_local port)', () {
    test('has dim 128 and unit norm', () {
      final vec = DiaryService.embedLocal('Ein Eintrag über das Kochen');
      expect(vec, hasLength(128));
      var sum = 0.0;
      for (final value in vec) {
        sum += value * value;
      }
      expect(math.sqrt(sum), closeTo(1.0, 1e-9));
    });

    test('is deterministic', () {
      final first = DiaryService.embedLocal('Tagebuch Eintrag Nummer eins');
      final second = DiaryService.embedLocal('Tagebuch Eintrag Nummer eins');
      expect(second, equals(first));
    });

    test('similar texts have higher cosine than dissimilar texts', () {
      final base = DiaryService.embedLocal('kochen und rezepte aus der kueche');
      final similar = DiaryService.embedLocal('kochen rezepte kueche essen');
      final dissimilar =
          DiaryService.embedLocal('auto fahren wetter regen strasse');
      expect(_cosine(base, similar), greaterThan(_cosine(base, dissimilar)));
    });

    test('matches the Python reference values for a fixed text', () {
      // Golden values produced by modules/diary.py `_embed_local` for this
      // exact text (first four components, float64).
      final vec = DiaryService.embedLocal(cookingText);
      expect(vec[0], closeTo(-0.003332, 1e-5));
      expect(vec[1], closeTo(0.003332, 1e-5));
      expect(vec[2], closeTo(0.006663, 1e-5));
      expect(vec[3], closeTo(-0.026654, 1e-5));
    });

    test('blob roundtrip is byte-compatible float32 little-endian', () {
      final vec = DiaryService.embedLocal(cookingText);
      final blob = DiaryService.packVector(vec);
      expect(blob, hasLength(128 * 4));
      final restored = DiaryService.unpackVector(blob);
      expect(restored, hasLength(128));
      for (var i = 0; i < vec.length; i++) {
        expect(restored[i], closeTo(vec[i], 1e-6));
      }
    });
  });

  group('auto_tags (Python port)', () {
    test('detects recipe, health and task tags in rule order', () {
      expect(DiaryService.autoTags(cookingText), ['#rezept']);
      expect(
        DiaryService.autoTags(doctorText),
        ['#gesundheit', '#aufgabe'],
      );
      expect(
        DiaryService.autoTags('Ich hatte eine Idee: was wäre wenn wir das '
            'Konzept als Brainstorm testen?'),
        ['#idee'],
      );
    });

    test('falls back to #tagebuch when nothing matches', () {
      expect(
        DiaryService.autoTags(
            'Ein ganz normaler Tag ohne besondere Vorkommnisse heute'),
        ['#tagebuch'],
      );
    });
  });

  group('CRUD', () {
    test('addEntry stores trimmed content, tags and Python timestamp shape',
        () async {
      final result = await diary.addEntry(
        langCode: 'DE',
        textDir: 'ltr',
        content: '  $cookingText  ',
        sourceType: 'keyboard',
        moodScore: 4,
      );
      expect(result.id, greaterThan(0));
      expect(result.tags, ['#rezept']);
      final entry = await diary.get(result.id);
      expect(entry.content, cookingText);
      expect(entry.langCode, 'de');
      expect(entry.tags, ['#rezept']);
      expect(entry.moodScore, 4);
      expect(entry.sourceType, 'keyboard');
      expect(entry.summary, isNull);
      expect(
        entry.createdAt,
        matches(RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')),
      );
    });

    test('addEntry validates its inputs like Python', () async {
      expect(
        () => diary.addEntry(langCode: ' ', textDir: 'ltr', content: 'x'),
        throwsArgumentError,
      );
      expect(
        () => diary.addEntry(langCode: 'en', textDir: 'up', content: 'x'),
        throwsArgumentError,
      );
      expect(
        () => diary.addEntry(langCode: 'en', textDir: 'ltr', content: '  '),
        throwsArgumentError,
      );
      expect(
        () => diary.addEntry(
          langCode: 'en',
          textDir: 'ltr',
          content: 'x',
          moodScore: 6,
        ),
        throwsArgumentError,
      );
      expect(
        () => diary.addEntry(
          langCode: 'en',
          textDir: 'ltr',
          content: 'x',
          sourceType: 'text',
        ),
        throwsArgumentError,
      );
    });

    test('get rejects unknown and invalid ids', () async {
      expect(() => diary.get(0), throwsArgumentError);
      expect(() => diary.get(999), throwsArgumentError);
    });

    test('recent returns newest first and honours the limit', () async {
      await diary.addEntry(langCode: 'en', textDir: 'ltr', content: 'First entry about my day');
      await diary.addEntry(langCode: 'en', textDir: 'ltr', content: 'Second entry about my day');
      await diary.addEntry(langCode: 'en', textDir: 'ltr', content: 'Third entry about my day');
      final all = await diary.recent();
      expect(all.map((e) => e.content), [
        'Third entry about my day',
        'Second entry about my day',
        'First entry about my day',
      ]);
      expect(await diary.recent(2), hasLength(2));
      expect(() => diary.recent(0), throwsArgumentError);
    });

    test('search matches content and tags via LIKE, newest first', () async {
      await diary.addEntry(langCode: 'de', textDir: 'ltr', content: cookingText, sourceType: 'keyboard');
      await diary.addEntry(langCode: 'de', textDir: 'ltr', content: doctorText, sourceType: 'keyboard');
      final byContent = await diary.search('tomaten');
      expect(byContent, hasLength(1));
      expect(byContent.single.content, cookingText);
      final byTag = await diary.search('#gesundheit');
      expect(byTag, hasLength(1));
      expect(byTag.single.content, doctorText);
      expect(await diary.search('gibtsnicht'), isEmpty);
      expect(() => diary.search(' '), throwsArgumentError);
    });

    test('delete removes the entry and rejects a second delete', () async {
      final result = await diary.addEntry(
        langCode: 'en',
        textDir: 'ltr',
        content: 'Short lived entry about nothing in particular',
      );
      expect(await diary.delete(result.id), result.id);
      expect(() => diary.get(result.id), throwsArgumentError);
      expect(() => diary.delete(result.id), throwsArgumentError);
    });
  });

  group('summarize / mirror / findPriorSimilar', () {
    test('splitSentences protects decimal dots', () {
      expect(
        DiaryService.splitSentences(
            'Der Wert ist 3.5 Punkte. Das ist gut! Noch ein Satz hier?'),
        ['Der Wert ist 3.5 Punkte.', 'Das ist gut!', 'Noch ein Satz hier?'],
      );
    });

    test('summarize picks first + longest sentence and persists it', () async {
      final result = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: 'Kurzer erster Satz. Ein deutlich laengerer zweiter Satz '
            'mit vielen Woertern darin steht hier. Kurz.',
      );
      final summary = await diary.summarize(result.id);
      expect(
        summary.summary,
        'Kurzer erster Satz. Ein deutlich laengerer zweiter Satz '
        'mit vielen Woertern darin steht hier.',
      );
      expect(summary.sentenceCount, 2);
      expect((await diary.get(result.id)).summary, summary.summary);
    });

    test('summarize caps the summary at 240 chars', () async {
      final longSentence = 'Wort ' * 80;
      final result = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: '${longSentence.trim()}.',
      );
      final summary = await diary.summarize(result.id);
      expect(summary.summary.runes.length, lessThanOrEqualTo(240));
      expect(summary.summary.endsWith('…'), isTrue);
    });

    test('mirror reports shared tags and words, ordered by id', () async {
      final first = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: 'Kochen macht Freude und das Rezept gelingt immer gut',
      );
      final second = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: 'Kochen am Abend: ein Rezept mit frischen Zutaten probieren',
      );
      final mirror = await diary.mirror(second.id, first.id);
      expect(mirror.older.id, first.id);
      expect(mirror.newer.id, second.id);
      expect(mirror.sharedTags, contains('#rezept'));
      expect(mirror.sharedWords, containsAll(['kochen', 'rezept']));
      expect(
        () => diary.mirror(first.id, first.id),
        throwsArgumentError,
      );
    });

    test('findPriorSimilar ranks the related entry and skips unrelated ones',
        () async {
      final base = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: 'Nochmal kochen: das Rezept mit Tomaten und Zutaten '
            'war wirklich lecker gewesen',
        sourceType: 'keyboard',
      );
      await diary.addEntry(
        langCode: 'en',
        textDir: 'ltr',
        content: 'Quantum physics lecture notes about photon entanglement '
            'experiments',
        sourceType: 'keyboard',
      );
      final similar = await diary.findPriorSimilar(base.id);
      expect(similar, hasLength(1));
      expect(similar.single.sharedTags, contains('#rezept'));
      expect(similar.single.score, greaterThan(3));
      expect(similar.single.sharedWordCount, greaterThan(0));
    });
  });

  group('vectorSearch', () {
    test('ranks the topically related entry before the unrelated one',
        () async {
      final cooking = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      final doctor = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: doctorText,
        sourceType: 'keyboard',
      );
      final hits = await diary.vectorSearch('Rezept kochen Zutaten Tomaten');
      expect(hits, hasLength(2));
      expect(hits.first.id, cooking.id);
      expect(hits.last.id, doctor.id);
      expect(hits.first.similarity, greaterThan(hits.last.similarity));
      expect(hits.first.content, cookingText);
    });

    test('writes the byte-compatible embedding at creation and reuses it',
        () async {
      final entry = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      // Creation-time embedding (defined lifecycle): the row exists
      // before any search runs.
      final rows = await db.db.query('diary_embeddings');
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row['entry_id'], entry.id);
      expect(row['model_name'], 'liveflow-ngram-v1');
      expect(row['dim'], 128);
      final blob = row['vector_blob'] as List<int>;
      expect(blob, hasLength(512));
      expect(row['norm'], closeTo(1.0, 1e-5));
      // A second search reuses the stored vector and stays stable.
      final again = await diary.vectorSearch('kochen');
      expect(again.single.id, entry.id);
      expect(await db.db.query('diary_embeddings'), hasLength(1));
    });

    test('validates query and topN like Python', () async {
      expect(() => diary.vectorSearch(' '), throwsArgumentError);
      expect(() => diary.vectorSearch('x', topN: 0), throwsArgumentError);
      expect(() => diary.vectorSearch('x', topN: 51), throwsArgumentError);
    });

    test('delete cascades to diary_embeddings', () async {
      final entry = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      await diary.vectorSearch('kochen');
      expect(await db.db.query('diary_embeddings'), hasLength(1));
      await diary.delete(entry.id);
      expect(await db.db.query('diary_embeddings'), isEmpty);
      expect(await db.db.query('diary_entries'), isEmpty);
    });
  });

  group('summarizeAll', () {
    test('joins recent entries and is honest when empty', () async {
      expect(await diary.summarizeAll(), 'Noch keine Einträge');
      await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      final text = await diary.summarizeAll();
      expect(text, contains('Heute habe ich ein neues Rezept'));
    });
  });

  group('embedding lifecycle (create / update / fallback)', () {
    test('addEntry writes the embedding row immediately', () async {
      final entry = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      final rows = await db.db.query('diary_embeddings');
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row['entry_id'], entry.id);
      expect(row['model_name'], DiaryService.embeddingModelName);
      expect(row['dim'], DiaryService.embeddingDim);
      final blob = row['vector_blob'] as List<int>;
      expect(blob, hasLength(DiaryService.embeddingDim * 4));
      expect(row['norm'], closeTo(1.0, 1e-6));
      // The stored vector equals the deterministic local embedding.
      final storedVec = DiaryService.unpackVector(
        blob is Uint8List ? blob : Uint8List.fromList(blob),
      );
      final expected = DiaryService.embedLocal(cookingText);
      for (var i = 0; i < expected.length; i++) {
        expect(storedVec[i], closeTo(expected[i], 1e-6));
      }
    });

    test('updateEntry replaces content, tags and the stored vector',
        () async {
      final entry = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      final before = await db.db.query('diary_embeddings');
      final beforeBlob = before.single['vector_blob'] as List<int>;

      final updated = await diary.updateEntry(
        id: entry.id,
        content: doctorText,
      );
      expect(updated.content, doctorText);
      expect(updated.summary, isNull);

      final after = await db.db.query('diary_embeddings');
      expect(after, hasLength(1)); // replaced, not duplicated
      final afterBlob = after.single['vector_blob'] as List<int>;
      expect(afterBlob, isNot(equals(beforeBlob)));
      final storedVec = DiaryService.unpackVector(
        afterBlob is Uint8List ? afterBlob : Uint8List.fromList(afterBlob),
      );
      final expected = DiaryService.embedLocal(doctorText);
      for (var i = 0; i < expected.length; i++) {
        expect(storedVec[i], closeTo(expected[i], 1e-6));
      }
      // Semantic search now matches the new content.
      final hits = await diary.vectorSearch('Arzt krank Schmerzen');
      expect(hits.first.id, entry.id);
    });

    test('updateEntry regenerates the embedding when its row is missing',
        () async {
      final entry = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      // Simulate a lost/legacy state: the entry exists, its vector not.
      await db.db.delete('diary_embeddings');
      expect(await db.db.query('diary_embeddings'), isEmpty);

      await diary.updateEntry(id: entry.id, content: doctorText);

      final rows = await db.db.query('diary_embeddings');
      expect(rows, hasLength(1));
      expect(rows.single['entry_id'], entry.id);
      final blob = rows.single['vector_blob'] as List<int>;
      final storedVec = DiaryService.unpackVector(
        blob is Uint8List ? blob : Uint8List.fromList(blob),
      );
      final expected = DiaryService.embedLocal(doctorText);
      for (var i = 0; i < expected.length; i++) {
        expect(storedVec[i], closeTo(expected[i], 1e-6));
      }
    });

    test('updateEntry validates like addEntry', () async {
      final entry = await diary.addEntry(
        langCode: 'de',
        textDir: 'ltr',
        content: cookingText,
        sourceType: 'keyboard',
      );
      expect(
        () => diary.updateEntry(id: entry.id, content: '   '),
        throwsArgumentError,
      );
      expect(
        () => diary.updateEntry(id: 9999, content: doctorText),
        throwsArgumentError,
      );
    });

    test(
        'fallback: an entry without an embedding row stays findable via '
        'keyword search and is backfilled by vector search', () async {
      // Simulate a legacy/imported entry written without the service
      // (no embedding row exists for it).
      final id = await db.db.insert('diary_entries', {
        'lang_code': 'de',
        'text_dir': 'ltr',
        'content': cookingText,
        'summary': null,
        'mood_score': null,
        'tags_json': '["#kochen"]',
        'source_type': 'import',
        'audio_duration_sec': null,
        'created_at': '2026-01-01T10:00:00Z',
      });
      expect(await db.db.query('diary_embeddings'), isEmpty);

      // Keyword fallback finds it without any embedding.
      final keywordHits = await diary.search('Rezept');
      expect(keywordHits.map((e) => e.id), contains(id));

      // Semantic search backfills the vector lazily and returns it.
      final vectorHits = await diary.vectorSearch('kochen Rezept');
      expect(vectorHits.map((h) => h.id), contains(id));
      final rows = await db.db.query('diary_embeddings');
      expect(rows, hasLength(1));
      expect(rows.single['entry_id'], id);
    });
  });
}
