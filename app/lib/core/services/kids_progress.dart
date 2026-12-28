/// Kids practice progress — port of `record_progress` / `get_progress` /
/// `total_stars` from `modules/kids_mode.py` (Python reference, read-only).
///
/// PERSISTENCE: schema v3 added a real `kids_progress` table to the app
/// database (kid_profile_id, activity_type, item_key, stars, attempts,
/// last_practice_at, PK on the first three — see `app_database.dart`), and
/// the v2 -> v3 migration already copied the old `update_state` JSON
/// document (key [kidsProgressKvKey]) into it. This service is therefore
/// table-backed: it takes the raw sqflite [Database], exactly like
/// `DiaryService`. The old JSON/KV machinery (decode/encode/apply helpers
/// and the `KidsProgressKv` abstraction) is gone; [kidsProgressKvKey] is
/// kept only because the v3 migration and its tests still reference the
/// legacy KV key name.
///
/// Semantics mirrored from Python:
///  * activity types are restricted to [kidsActivityTypes];
///  * stars are 0..3; recording keeps the MAXIMUM of old and new stars;
///  * every record increments `attempts` by 1.
///
/// Deviation, noted honestly: the Python INSERT hard-codes `stars=1`
/// (`VALUES(?,?,?,1,1,?)`), so `stars_earned` never actually lands in the
/// DB there. This port follows the documented contract of the function
/// (stars_earned 0..3, MAX wins) instead of replicating that bug.
library;

import 'package:sqflite/sqflite.dart';

/// Key of the legacy JSON progress document in the `update_state` KV
/// store. Retained for the v2 -> v3 migration (which reads this key) and
/// its tests; the service itself no longer reads or writes it.
const String kidsProgressKvKey = 'kids_progress_v1';

/// Python: ACTIVITY_TYPES in kids_mode.py.
const Set<String> kidsActivityTypes = {
  'vocab_picture',
  'vocab_repeat',
  'alphabet_trace',
  'quiz_picture',
  'syllable',
};

/// One progress entry, keyed by (activityType, itemKey) per profile.
class KidsProgressEntry {
  const KidsProgressEntry({
    required this.activityType,
    required this.itemKey,
    required this.stars,
    required this.attempts,
    this.lastPracticeAt,
  });

  factory KidsProgressEntry.fromRow(Map<String, Object?> row) =>
      KidsProgressEntry(
        activityType: (row['activity_type'] as String?) ?? '',
        itemKey: (row['item_key'] as String?) ?? '',
        stars: (row['stars'] as num?)?.toInt() ?? 0,
        attempts: (row['attempts'] as num?)?.toInt() ?? 0,
        lastPracticeAt: row['last_practice_at'] as String?,
      );

  final String activityType;
  final String itemKey;
  final int stars;
  final int attempts;
  final String? lastPracticeAt;
}

/// Result of a record attempt (Python returns `{"ok": ..., ...}` dicts).
class KidsProgressResult {
  const KidsProgressResult({required this.ok, this.stars, this.attempts, this.error});

  final bool ok;
  final int? stars;
  final int? attempts;
  final String? error;
}

/// Table-backed progress service over the `kids_progress` table
/// (Python `KidsMode.record_progress` / `get_progress` / `total_stars`).
class KidsProgressService {
  KidsProgressService(this._db);

  final Database _db;

  static String _utcNowIso() {
    final now = DateTime.now().toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-'
        '${two(now.day)}T${two(now.hour)}:${two(now.minute)}:'
        '${two(now.second)}Z';
  }

  /// Records a practice result. Invalid activity types and star counts
  /// outside 0..3 are rejected with the Python error strings and write
  /// nothing. Otherwise an upsert applies the MAX-stars rule and bumps
  /// `attempts` (first insert: attempts = 1), then the stored row is
  /// read back for the result.
  Future<KidsProgressResult> recordProgress({
    required int kidProfileId,
    required String activityType,
    required String itemKey,
    int starsEarned = 1,
  }) async {
    if (!kidsActivityTypes.contains(activityType)) {
      return const KidsProgressResult(
          ok: false, error: 'invalid_activity_type');
    }
    if (starsEarned < 0 || starsEarned > 3) {
      return const KidsProgressResult(ok: false, error: 'stars_out_of_range');
    }
    await _db.rawInsert(
      'INSERT INTO kids_progress(kid_profile_id, activity_type, item_key, '
      'stars, attempts, last_practice_at) VALUES(?,?,?,?,1,?) '
      'ON CONFLICT(kid_profile_id, activity_type, item_key) DO UPDATE SET '
      'stars=MAX(stars, excluded.stars), attempts=attempts+1, '
      'last_practice_at=excluded.last_practice_at',
      [kidProfileId, activityType, itemKey, starsEarned, _utcNowIso()],
    );
    final rows = await _db.query(
      'kids_progress',
      columns: ['stars', 'attempts'],
      where: 'kid_profile_id = ? AND activity_type = ? AND item_key = ?',
      whereArgs: [kidProfileId, activityType, itemKey],
      limit: 1,
    );
    final row = rows.first;
    return KidsProgressResult(
      ok: true,
      stars: (row['stars'] as num).toInt(),
      attempts: (row['attempts'] as num).toInt(),
    );
  }

  /// All progress rows for a profile, optionally filtered by activity.
  Future<List<KidsProgressEntry>> getProgress(
    int kidProfileId, {
    String? activityType,
  }) async {
    final rows = await _db.query(
      'kids_progress',
      columns: [
        'activity_type',
        'item_key',
        'stars',
        'attempts',
        'last_practice_at',
      ],
      where: activityType == null
          ? 'kid_profile_id = ?'
          : 'kid_profile_id = ? AND activity_type = ?',
      whereArgs: activityType == null
          ? [kidProfileId]
          : [kidProfileId, activityType],
    );
    return [for (final row in rows) KidsProgressEntry.fromRow(row)];
  }

  /// Sum of stars over all of a profile's progress rows (0 when none).
  Future<int> totalStars(int kidProfileId) async {
    final rows = await _db.rawQuery(
      'SELECT COALESCE(SUM(stars), 0) AS total FROM kids_progress '
      'WHERE kid_profile_id = ?',
      [kidProfileId],
    );
    return (rows.first['total'] as num).toInt();
  }
}
