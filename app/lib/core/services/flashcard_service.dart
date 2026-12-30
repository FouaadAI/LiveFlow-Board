import 'package:sqflite/sqflite.dart';

/// One flashcard deck (`flashcard_decks` row).
class FlashcardDeck {
  const FlashcardDeck({
    required this.id,
    required this.name,
    this.frontLang,
    this.backLang,
    this.category,
    required this.createdAt,
  });

  final int id;
  final String name;
  final String? frontLang;
  final String? backLang;
  final String? category;
  final String createdAt;

  factory FlashcardDeck.fromMap(Map<String, Object?> map) => FlashcardDeck(
        id: (map['id'] as num).toInt(),
        name: (map['name'] as String?) ?? '',
        frontLang: map['front_lang'] as String?,
        backLang: map['back_lang'] as String?,
        category: map['category'] as String?,
        createdAt: (map['created_at'] as String?) ?? '',
      );
}

/// One flashcard (`flashcards` row) including its SM-2 scheduling state.
class Flashcard {
  const Flashcard({
    required this.id,
    this.deckId,
    required this.front,
    required this.back,
    this.example,
    required this.easeFactor,
    required this.intervalDays,
    required this.repetitions,
    this.nextReviewAt,
    this.kind = 'text',
  });

  final int id;
  final int? deckId;
  final String front;
  final String back;
  final String? example;
  final double easeFactor;
  final int intervalDays;
  final int repetitions;

  /// ISO-8601 UTC timestamp of the next review, or null for a brand-new card
  /// that has never been scheduled (new cards are always due).
  final String? nextReviewAt;

  /// 'text' (default) or 'audio' (Phase 4): an audio card is reviewed
  /// by LISTENING — its front is spoken (in the deck's front language)
  /// instead of shown, and the back is spoken on reveal.
  final String kind;

  bool get isAudio => kind == 'audio';

  factory Flashcard.fromMap(Map<String, Object?> map) => Flashcard(
        id: (map['id'] as num).toInt(),
        deckId: (map['deck_id'] as num?)?.toInt(),
        front: (map['front_text'] as String?) ?? '',
        back: (map['back_text'] as String?) ?? '',
        example: map['example_text'] as String?,
        easeFactor: (map['ease_factor'] as num?)?.toDouble() ??
            FlashcardService.defaultEase,
        intervalDays: (map['interval_days'] as num?)?.toInt() ?? 0,
        repetitions: (map['repetitions'] as num?)?.toInt() ?? 0,
        nextReviewAt: map['next_review_at'] as String?,
        kind: (map['card_kind'] as String?) ?? 'text',
      );
}

/// Result of one pure SM-2 step (see [FlashcardService.sm2Update]).
class Sm2Result {
  const Sm2Result({
    required this.easeFactor,
    required this.intervalDays,
    required this.repetitions,
  });

  final double easeFactor;
  final int intervalDays;
  final int repetitions;
}

/// Outcome of a persisted review: the updated card plus derived facts.
class FlashcardReviewResult {
  const FlashcardReviewResult({
    required this.card,
    required this.passed,
    required this.nextReviewAt,
  });

  final Flashcard card;

  /// True when the quality was >= 3 (the card was recalled).
  final bool passed;

  /// ISO-8601 UTC timestamp at which the card becomes due again.
  final String nextReviewAt;
}

/// A deck together with its total and currently due card counts.
class FlashcardDeckSummary {
  const FlashcardDeckSummary({
    required this.deck,
    required this.totalCards,
    required this.dueCards,
  });

  final FlashcardDeck deck;
  final int totalCards;
  final int dueCards;
}

/// Flashcard decks, cards and SM-2 spaced repetition over the writable
/// user database (`flashcard_decks` + `flashcards`).
///
/// Ported 1:1 from the Python reference (`modules/flashcards.py`):
///
/// SM-2 mapping (quality q = 0..5):
///   q < 3 (fail):         repetitions = 0, interval = 1 day,
///                         ease -= 0.20 (min 1.3)
///   q >= 3 (pass, rep 0): interval = 1 day
///   pass, rep 1:          interval = 6 days
///   pass, rep >= 2:       interval = round(prev_interval * ease)
///   ease update (pass):   EF' = EF + 0.1 - (5-q) * (0.08 + (5-q) * 0.02),
///                         min 1.3, rounded to 4 decimal places
///   next_review_at:       now + interval days, stored as ISO-8601 UTC.
///
/// One deliberate deviation from the Python storage format: timestamps are
/// persisted as ISO-8601 UTC strings (the convention of the rest of this
/// database) instead of Python's local `YYYY-MM-DD HH:MM:SS` strings.
class FlashcardService {
  FlashcardService(this._db);

  final Database _db;

  static const double minEase = 1.3;
  static const double defaultEase = 2.5;
  static const int minQuality = 0;
  static const int maxQuality = 5;
  static const int maxIntervalDays = 365 * 2;
  static const int defaultDueLimit = 200;

  /// Card kinds (schema v7 `flashcards.card_kind`).
  static const String kindText = 'text';
  static const String kindAudio = 'audio';
  static const List<String> cardKinds = [kindText, kindAudio];

  /// KV key (`update_state`) of the daily review goal (a plain integer
  /// as text; 0/absent = no goal). The goal is a module setting, kept
  /// next to the other module KV documents (prayer settings pattern).
  static const String dailyGoalKvKey = 'flashcards.daily_goal';

  /// Local-day key (`YYYY-MM-DD`) for the daily-progress table.
  static String dayKey(DateTime at) {
    final local = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-'
        '${two(local.day)}';
  }

  // --- pure SM-2 step ------------------------------------------------------

  /// Rounds like Python's built-in `round` (round-half-to-even), so ported
  /// values match the reference implementation bit for bit.
  static int _roundHalfEven(double value) {
    final floor = value.floor();
    final diff = value - floor;
    if (diff < 0.5) return floor;
    if (diff > 0.5) return floor + 1;
    // Exactly halfway: pick the even neighbour, as Python does.
    return floor.isEven ? floor : floor + 1;
  }

  static double _round4(double value) => _roundHalfEven(value * 10000) / 10000;

  /// Pure SM-2 step: returns the new (ease, intervalDays, repetitions) for a
  /// card answered with [quality] (0..5). Mirrors `sm2_update` in Python.
  static Sm2Result sm2Update({
    required double easeFactor,
    required int intervalDays,
    required int repetitions,
    required int quality,
  }) {
    if (quality < minQuality || quality > maxQuality) {
      throw ArgumentError.value(
        quality,
        'quality',
        'quality must be $minQuality..$maxQuality',
      );
    }
    var ease = easeFactor;
    if (ease < minEase) ease = minEase;
    if (quality < 3) {
      // Fail: restart the repetition chain, review again tomorrow and drop
      // the ease by 0.20 (never below the 1.3 floor). The general ease
      // formula is NOT applied on the fail path.
      final failedEase = ease - 0.2;
      return Sm2Result(
        easeFactor: _round4(failedEase < minEase ? minEase : failedEase),
        intervalDays: 1,
        repetitions: 0,
      );
    }
    final q = quality;
    ease = ease + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02));
    final roundedEase = _round4(ease);
    ease = roundedEase < minEase ? minEase : roundedEase;
    final reps = repetitions + 1;
    final int interval;
    if (reps == 1) {
      interval = 1;
    } else if (reps == 2) {
      interval = 6;
    } else {
      final base = intervalDays < 1 ? 1 : intervalDays;
      interval = _roundHalfEven(base * ease);
    }
    final clamped = interval < 1
        ? 1
        : (interval > maxIntervalDays ? maxIntervalDays : interval);
    return Sm2Result(
      easeFactor: ease,
      intervalDays: clamped,
      repetitions: reps,
    );
  }

  // --- decks ---------------------------------------------------------------

  /// Creates a deck and returns its id. Language codes are stored trimmed
  /// and lower-cased, exactly like the Python reference.
  Future<int> createDeck({
    required String name,
    String? frontLang,
    String? backLang,
    String? category,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'name must be a non-empty string');
    }
    String? normalizeLang(String? lang, String field) {
      if (lang == null) return null;
      final trimmed = lang.trim();
      if (trimmed.isEmpty) {
        throw ArgumentError.value(
            lang, field, '$field must be a non-empty string');
      }
      return trimmed.toLowerCase();
    }

    return _db.insert('flashcard_decks', {
      'name': trimmedName,
      'front_lang': normalizeLang(frontLang, 'frontLang'),
      'back_lang': normalizeLang(backLang, 'backLang'),
      'category': category,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<List<FlashcardDeck>> listDecks() async {
    final rows = await _db.query('flashcard_decks', orderBy: 'id');
    return rows.map(FlashcardDeck.fromMap).toList();
  }

  /// Deletes a deck; its cards are removed by the ON DELETE CASCADE foreign
  /// key on `flashcards.deck_id`.
  Future<void> deleteDeck(int deckId) async {
    _requireId(deckId, 'deckId');
    await _db.delete('flashcard_decks', where: 'id = ?', whereArgs: [deckId]);
  }

  // --- cards ---------------------------------------------------------------

  /// Adds a card to [deckId] and returns its id. New cards start with the
  /// default ease (2.5), interval 0 and repetitions 0, and are due
  /// immediately (their `next_review_at` is stamped with [now]).
  Future<int> addCard({
    required int deckId,
    required String front,
    required String back,
    String? example,
    String kind = kindText,
    DateTime? now,
  }) async {
    if (!cardKinds.contains(kind)) {
      throw ArgumentError.value(kind, 'kind', 'kind must be text|audio');
    }
    _requireId(deckId, 'deckId');
    final trimmedFront = front.trim();
    if (trimmedFront.isEmpty) {
      throw ArgumentError.value(
          front, 'front', 'front must be a non-empty string');
    }
    final trimmedBack = back.trim();
    if (trimmedBack.isEmpty) {
      throw ArgumentError.value(
          back, 'back', 'back must be a non-empty string');
    }
    final deck = await _db.query(
      'flashcard_decks',
      columns: ['id'],
      where: 'id = ?',
      whereArgs: [deckId],
      limit: 1,
    );
    if (deck.isEmpty) {
      throw ArgumentError.value(deckId, 'deckId', 'unknown deck id $deckId');
    }
    final stamp = (now ?? DateTime.now()).toUtc().toIso8601String();
    return _db.insert('flashcards', {
      'deck_id': deckId,
      'front_text': trimmedFront,
      'back_text': trimmedBack,
      'example_text': example,
      'ease_factor': defaultEase,
      'interval_days': 0,
      'repetitions': 0,
      'next_review_at': stamp,
      'card_kind': kind,
    });
  }

  Future<List<Flashcard>> listCards(int deckId) async {
    _requireId(deckId, 'deckId');
    final rows = await _db.query(
      'flashcards',
      where: 'deck_id = ?',
      whereArgs: [deckId],
      orderBy: 'id',
    );
    return rows.map(Flashcard.fromMap).toList();
  }

  Future<Flashcard?> getCard(int cardId) async {
    _requireId(cardId, 'cardId');
    final rows = await _db.query(
      'flashcards',
      where: 'id = ?',
      whereArgs: [cardId],
      limit: 1,
    );
    return rows.isEmpty ? null : Flashcard.fromMap(rows.first);
  }

  Future<void> deleteCard(int cardId) async {
    _requireId(cardId, 'cardId');
    await _db.delete('flashcards', where: 'id = ?', whereArgs: [cardId]);
  }

  // --- due cards & counts ----------------------------------------------------

  /// Cards whose `next_review_at` is null (never scheduled = new) or not
  /// later than [now], ordered by `next_review_at` (new cards first), then
  /// id — the review order of the Python reference.
  Future<List<Flashcard>> dueCards({
    int? deckId,
    DateTime? now,
    int limit = defaultDueLimit,
  }) async {
    if (deckId != null) _requireId(deckId, 'deckId');
    final cutoff = (now ?? DateTime.now()).toUtc().toIso8601String();
    final where = StringBuffer('(next_review_at IS NULL OR next_review_at <= ?)');
    final args = <Object?>[cutoff];
    if (deckId != null) {
      where.write(' AND deck_id = ?');
      args.add(deckId);
    }
    final rows = await _db.query(
      'flashcards',
      where: where.toString(),
      whereArgs: args,
      orderBy: 'next_review_at ASC, id ASC',
      limit: limit,
    );
    return rows.map(Flashcard.fromMap).toList();
  }

  /// Number of due cards, overall or for one deck.
  Future<int> dueCount({int? deckId, DateTime? now}) async {
    if (deckId != null) _requireId(deckId, 'deckId');
    final cutoff = (now ?? DateTime.now()).toUtc().toIso8601String();
    final where = StringBuffer('(next_review_at IS NULL OR next_review_at <= ?)');
    final args = <Object?>[cutoff];
    if (deckId != null) {
      where.write(' AND deck_id = ?');
      args.add(deckId);
    }
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS c FROM flashcards WHERE $where',
      args,
    );
    return (rows.first['c'] as num).toInt();
  }

  /// Every deck with its total card count and its due card count at [now].
  Future<List<FlashcardDeckSummary>> deckSummaries({DateTime? now}) async {
    final instant = now ?? DateTime.now();
    final decks = await listDecks();
    final summaries = <FlashcardDeckSummary>[];
    for (final deck in decks) {
      final totalRows = await _db.rawQuery(
        'SELECT COUNT(*) AS c FROM flashcards WHERE deck_id = ?',
        [deck.id],
      );
      summaries.add(FlashcardDeckSummary(
        deck: deck,
        totalCards: (totalRows.first['c'] as num).toInt(),
        dueCards: await dueCount(deckId: deck.id, now: instant),
      ));
    }
    return summaries;
  }

  // --- review ----------------------------------------------------------------

  /// Applies one SM-2 answer with [quality] (0..5) to card [cardId] and
  /// persists ease, interval, repetitions and the next review timestamp
  /// (now + interval days, ISO-8601 UTC). Returns the updated scheduling.
  Future<FlashcardReviewResult> reviewCard({
    required int cardId,
    required int quality,
    DateTime? now,
  }) async {
    _requireId(cardId, 'cardId');
    if (quality < minQuality || quality > maxQuality) {
      throw ArgumentError.value(
        quality,
        'quality',
        'quality must be $minQuality..$maxQuality',
      );
    }
    final instant = (now ?? DateTime.now()).toUtc();
    final existing = await getCard(cardId);
    if (existing == null) {
      throw ArgumentError.value(cardId, 'cardId', 'unknown card id $cardId');
    }
    final result = sm2Update(
      easeFactor: existing.easeFactor,
      intervalDays: existing.intervalDays,
      repetitions: existing.repetitions,
      quality: quality,
    );
    final nextReview = instant.add(Duration(days: result.intervalDays));
    final nextReviewIso = nextReview.toIso8601String();
    await _db.update(
      'flashcards',
      {
        'ease_factor': result.easeFactor,
        'interval_days': result.intervalDays,
        'repetitions': result.repetitions,
        'next_review_at': nextReviewIso,
      },
      where: 'id = ?',
      whereArgs: [cardId],
    );
    // Daily-goal progress (Phase 4): every completed review counts
    // once towards the LOCAL day it happened on.
    await _db.rawInsert(
      'INSERT INTO flashcard_daily_progress (day, reviewed) VALUES (?, 1) '
      'ON CONFLICT(day) DO UPDATE SET reviewed = reviewed + 1',
      [dayKey(instant)],
    );
    final updated = await getCard(cardId);
    if (updated == null) {
      throw StateError('card $cardId disappeared during review');
    }
    return FlashcardReviewResult(
      card: updated,
      passed: quality >= 3,
      nextReviewAt: nextReviewIso,
    );
  }

  /// Reviews completed on the local day of [at] (daily-goal progress).
  Future<int> reviewsOn(DateTime at) async {
    final rows = await _db.query(
      'flashcard_daily_progress',
      columns: ['reviewed'],
      where: 'day = ?',
      whereArgs: [dayKey(at)],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['reviewed'] as num?)?.toInt() ?? 0;
  }

  static void _requireId(int id, String field) {
    if (id < 1) {
      throw ArgumentError.value(id, field, '$field must be >= 1');
    }
  }
}
