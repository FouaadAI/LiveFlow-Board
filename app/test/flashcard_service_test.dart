import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/services/flashcard_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory temp;
  late AppDatabase db;
  late FlashcardService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_flashcards_');
    db = await AppDatabase.open(
      path: p.join(temp.path, 'liveflow.db'),
      factory: factory,
    );
    service = FlashcardService(db.db);
  });

  tearDown(() async {
    await db.close();
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // Never mask the real test error with a cleanup failure.
    }
  });

  group('SM-2 pure step (table-driven, Python reference semantics)', () {
    // (ease, interval, repetitions, quality) -> (ease, interval, repetitions)
    // Expected values were produced by the Python reference implementation
    // (modules/flashcards.py, FlashcardsService.sm2_update).
    final cases = <List<num>>[
      // First pass: rep 0 -> 1 day; ease formula per quality.
      [2.5, 0, 0, 5, 2.6, 1, 1],
      [2.5, 0, 0, 4, 2.5, 1, 1],
      [2.5, 0, 0, 3, 2.36, 1, 1],
      // Second pass: rep 1 -> 6 days.
      [2.5, 1, 1, 4, 2.5, 6, 2],
      [2.6, 1, 1, 5, 2.7, 6, 2],
      // Later passes: interval = round(prev_interval * ease).
      [2.6, 6, 2, 5, 2.7, 16, 3],
      [2.6, 6, 2, 3, 2.46, 15, 3],
      [1.7, 6, 2, 4, 1.7, 10, 3],
      [2.36, 13, 4, 3, 2.22, 29, 5],
      [2.5, 100, 9, 5, 2.6, 260, 10],
      // Python round() is round-half-to-even: 12.5 -> 12, 17.5 -> 18.
      [2.5, 5, 2, 4, 2.5, 12, 3],
      [2.5, 7, 2, 4, 2.5, 18, 3],
      // Interval is capped at 730 days (2 years).
      [2.5, 400, 9, 5, 2.6, 730, 10],
      // An ease below the floor is lifted to 1.3 before the step.
      [1.0, 3, 3, 4, 1.3, 4, 4],
    ];
    for (final c in cases) {
      test(
          'ease=${c[0]} interval=${c[1]} reps=${c[2]} q=${c[3]} -> '
          'ease=${c[4]} interval=${c[5]} reps=${c[6]}', () {
        final result = FlashcardService.sm2Update(
          easeFactor: c[0].toDouble(),
          intervalDays: c[1].toInt(),
          repetitions: c[2].toInt(),
          quality: c[3].toInt(),
        );
        expect(result.easeFactor, closeTo(c[4].toDouble(), 1e-9));
        expect(result.intervalDays, c[5].toInt());
        expect(result.repetitions, c[6].toInt());
      });
    }

    test('fail path (q < 3): repetitions reset, interval 1, ease -0.20', () {
      for (final q in [0, 1, 2]) {
        final result = FlashcardService.sm2Update(
          easeFactor: 2.5,
          intervalDays: 42,
          repetitions: 7,
          quality: q,
        );
        expect(result.easeFactor, closeTo(2.3, 1e-9), reason: 'q=$q');
        expect(result.intervalDays, 1, reason: 'q=$q');
        expect(result.repetitions, 0, reason: 'q=$q');
      }
    });

    test('ease never drops below the 1.3 floor, on fail or pass', () {
      final failed = FlashcardService.sm2Update(
        easeFactor: 1.3,
        intervalDays: 10,
        repetitions: 5,
        quality: 2,
      );
      expect(failed.easeFactor, closeTo(1.3, 1e-9));
      // q=3 applies the formula (-0.14) but the floor still holds.
      final passedLow = FlashcardService.sm2Update(
        easeFactor: 1.3,
        intervalDays: 10,
        repetitions: 5,
        quality: 3,
      );
      expect(passedLow.easeFactor, closeTo(1.3, 1e-9));
      final passed = FlashcardService.sm2Update(
        easeFactor: 1.3,
        intervalDays: 10,
        repetitions: 5,
        quality: 5,
      );
      expect(passed.easeFactor, closeTo(1.4, 1e-9));
      expect(passed.intervalDays, 14);
      expect(passed.repetitions, 6);
    });

    test('ease formula: q=5 adds +0.10, q=4 keeps ease, q=3 subtracts 0.14',
        () {
      double easeFor(int q) => FlashcardService.sm2Update(
            easeFactor: 2.5,
            intervalDays: 6,
            repetitions: 2,
            quality: q,
          ).easeFactor;
      expect(easeFor(5), closeTo(2.6, 1e-9));
      expect(easeFor(4), closeTo(2.5, 1e-9));
      expect(easeFor(3), closeTo(2.36, 1e-9));
    });

    test('quality outside 0..5 throws', () {
      for (final q in [-1, 6]) {
        expect(
          () => FlashcardService.sm2Update(
            easeFactor: 2.5,
            intervalDays: 0,
            repetitions: 0,
            quality: q,
          ),
          throwsArgumentError,
        );
      }
    });
  });

  group('decks and cards', () {
    test('create, list and validate decks and cards', () async {
      final deckId = await service.createDeck(
        name: '  Arabic basics ',
        frontLang: 'AR',
        backLang: 'de',
        category: 'language',
      );
      expect(deckId, greaterThan(0));
      final decks = await service.listDecks();
      expect(decks, hasLength(1));
      expect(decks.single.name, 'Arabic basics');
      expect(decks.single.frontLang, 'ar');
      expect(decks.single.backLang, 'de');
      expect(decks.single.category, 'language');

      await expectLater(
        service.createDeck(name: '   '),
        throwsArgumentError,
      );
      await expectLater(
        service.addCard(deckId: 9999, front: 'a', back: 'b'),
        throwsArgumentError,
      );
      await expectLater(
        service.addCard(deckId: deckId, front: ' ', back: 'b'),
        throwsArgumentError,
      );
      await expectLater(
        service.addCard(deckId: deckId, front: 'a', back: ''),
        throwsArgumentError,
      );

      final cardId = await service.addCard(
        deckId: deckId,
        front: '  مرحبا ',
        back: 'Hallo',
        example: 'مرحبا بك',
      );
      final cards = await service.listCards(deckId);
      expect(cards, hasLength(1));
      expect(cards.single.id, cardId);
      expect(cards.single.front, 'مرحبا');
      expect(cards.single.back, 'Hallo');
      expect(cards.single.example, 'مرحبا بك');
      // New cards start from the SM-2 defaults.
      expect(cards.single.easeFactor, closeTo(2.5, 1e-9));
      expect(cards.single.intervalDays, 0);
      expect(cards.single.repetitions, 0);

      await service.deleteCard(cardId);
      expect(await service.listCards(deckId), isEmpty);
    });

    test('deleting a deck cascades to its cards', () async {
      final deckId = await service.createDeck(name: 'Temp');
      await service.addCard(deckId: deckId, front: 'one', back: 'eins');
      await service.addCard(deckId: deckId, front: 'two', back: 'zwei');
      final otherId = await service.createDeck(name: 'Keep');
      await service.addCard(deckId: otherId, front: 'three', back: 'drei');

      await service.deleteDeck(deckId);

      expect(await service.listDecks(), hasLength(1));
      expect(await service.listCards(deckId), isEmpty);
      final raw = await db.db.query('flashcards');
      expect(raw, hasLength(1));
      expect(raw.single['deck_id'], otherId);
    });
  });

  group('due cards and review persistence', () {
    test('a new card is due immediately; a reviewed card is not', () async {
      final now = DateTime.utc(2026, 12, 28, 10);
      final deckId = await service.createDeck(name: 'Due');
      final cardId = await service.addCard(
        deckId: deckId,
        front: 'q',
        back: 'a',
        now: now,
      );
      var due = await service.dueCards(deckId: deckId, now: now);
      expect(due.map((c) => c.id), [cardId]);
      expect(await service.dueCount(deckId: deckId, now: now), 1);

      final result = await service.reviewCard(
        cardId: cardId,
        quality: 5,
        now: now,
      );
      expect(result.passed, isTrue);
      expect(result.nextReviewAt, '2026-12-29T10:00:00.000Z');

      due = await service.dueCards(deckId: deckId, now: now);
      expect(due, isEmpty);
      expect(await service.dueCount(deckId: deckId, now: now), 0);
      // ... but it becomes due again once its review time is reached.
      due = await service.dueCards(
        deckId: deckId,
        now: now.add(const Duration(days: 1)),
      );
      expect(due.map((c) => c.id), [cardId]);
    });

    test('a card with NULL next_review_at counts as new and due', () async {
      final deckId = await service.createDeck(name: 'Legacy');
      await db.db.insert('flashcards', {
        'deck_id': deckId,
        'front_text': 'old',
        'back_text': 'alt',
        'ease_factor': 2.5,
        'interval_days': 0,
        'repetitions': 0,
        'next_review_at': null,
      });
      final due = await service.dueCards(
        deckId: deckId,
        now: DateTime.utc(2026, 12, 28),
      );
      expect(due, hasLength(1));
      expect(due.single.front, 'old');
      expect(await service.dueCount(now: DateTime.utc(2026, 12, 28)), 1);
    });

    test('review persists ease, interval, repetitions and next_review_at',
        () async {
      final now = DateTime.utc(2026, 12, 28, 10);
      final deckId = await service.createDeck(name: 'SM2');
      final cardId = await service.addCard(
        deckId: deckId,
        front: 'q',
        back: 'a',
        now: now,
      );

      // 1st pass (q=4): ease unchanged, interval 1, reps 1.
      var result = await service.reviewCard(
        cardId: cardId,
        quality: 4,
        now: now,
      );
      expect(result.card.easeFactor, closeTo(2.5, 1e-9));
      expect(result.card.intervalDays, 1);
      expect(result.card.repetitions, 1);
      expect(result.card.nextReviewAt, '2026-12-29T10:00:00.000Z');

      // 2nd pass (q=5): ease 2.6, interval 6, reps 2.
      result = await service.reviewCard(
        cardId: cardId,
        quality: 5,
        now: now.add(const Duration(days: 1)),
      );
      expect(result.card.easeFactor, closeTo(2.6, 1e-9));
      expect(result.card.intervalDays, 6);
      expect(result.card.repetitions, 2);
      expect(result.card.nextReviewAt, '2027-01-04T10:00:00.000Z');

      // 3rd pass (q=5): ease 2.7, interval round(6 * 2.7) = 16, reps 3.
      result = await service.reviewCard(
        cardId: cardId,
        quality: 5,
        now: now.add(const Duration(days: 7)),
      );
      expect(result.card.easeFactor, closeTo(2.7, 1e-9));
      expect(result.card.intervalDays, 16);
      expect(result.card.repetitions, 3);

      // The persisted row matches the returned scheduling exactly.
      final stored = await service.getCard(cardId);
      expect(stored, isNotNull);
      expect(stored!.easeFactor, closeTo(2.7, 1e-9));
      expect(stored.intervalDays, 16);
      expect(stored.repetitions, 3);
      expect(stored.nextReviewAt, result.nextReviewAt);

      // A fail resets the chain: reps 0, interval 1, ease 2.7 - 0.20 = 2.5.
      result = await service.reviewCard(
        cardId: cardId,
        quality: 1,
        now: now.add(const Duration(days: 23)),
      );
      expect(result.passed, isFalse);
      expect(result.card.easeFactor, closeTo(2.5, 1e-9));
      expect(result.card.intervalDays, 1);
      expect(result.card.repetitions, 0);
    });

    test('review rejects unknown cards and invalid quality', () async {
      final deckId = await service.createDeck(name: 'Errors');
      final cardId =
          await service.addCard(deckId: deckId, front: 'q', back: 'a');
      await expectLater(
        service.reviewCard(cardId: 9999, quality: 3),
        throwsArgumentError,
      );
      await expectLater(
        service.reviewCard(cardId: cardId, quality: 6),
        throwsArgumentError,
      );
      await expectLater(
        service.reviewCard(cardId: cardId, quality: -1),
        throwsArgumentError,
      );
    });

    test('due counts are reported per deck in the summaries', () async {
      final now = DateTime.utc(2026, 12, 28, 10);
      final a = await service.createDeck(name: 'A');
      final b = await service.createDeck(name: 'B');
      final aCard = await service.addCard(
        deckId: a,
        front: 'a1',
        back: 'a1',
        now: now,
      );
      await service.addCard(deckId: a, front: 'a2', back: 'a2', now: now);
      await service.addCard(deckId: b, front: 'b1', back: 'b1', now: now);
      await service.reviewCard(cardId: aCard, quality: 5, now: now);

      final summaries = await service.deckSummaries(now: now);
      expect(summaries, hasLength(2));
      final byName = {for (final s in summaries) s.deck.name: s};
      expect(byName['A']!.totalCards, 2);
      expect(byName['A']!.dueCards, 1);
      expect(byName['B']!.totalCards, 1);
      expect(byName['B']!.dueCards, 1);
      expect(await service.dueCount(now: now), 2);
    });
  });

  group('Phase 4: audio cards + daily goal progress', () {
    test('card kind persists; invalid kinds are rejected; text stays '
        'the default', () async {
      final deck = await service.createDeck(name: 'Audio');
      final audioId = await service.addCard(
        deckId: deck,
        front: 'der Hund',
        back: 'the dog',
        kind: FlashcardService.kindAudio,
      );
      final textId = await service.addCard(
        deckId: deck,
        front: 'die Katze',
        back: 'the cat',
      );
      expect((await service.getCard(audioId))!.isAudio, isTrue);
      expect((await service.getCard(audioId))!.kind, 'audio');
      expect((await service.getCard(textId))!.isAudio, isFalse);
      expect(
        () => service.addCard(
          deckId: deck,
          front: 'x',
          back: 'y',
          kind: 'video',
        ),
        throwsArgumentError,
      );
    });

    test('every review counts once towards its local day', () async {
      final deck = await service.createDeck(name: 'Goal');
      final a = await service.addCard(deckId: deck, front: 'a', back: 'a');
      final b = await service.addCard(deckId: deck, front: 'b', back: 'b');
      final today = DateTime(2026, 12, 30, 10, 30);
      final tomorrow = DateTime(2026, 12, 31, 9, 0);
      expect(await service.reviewsOn(today), 0);
      await service.reviewCard(cardId: a, quality: 4, now: today);
      await service.reviewCard(cardId: b, quality: 2, now: today);
      expect(await service.reviewsOn(today), 2);
      expect(await service.reviewsOn(tomorrow), 0);
      await service.reviewCard(cardId: a, quality: 5, now: tomorrow);
      expect(await service.reviewsOn(tomorrow), 1);
      expect(await service.reviewsOn(today), 2);
    });
  });
}
