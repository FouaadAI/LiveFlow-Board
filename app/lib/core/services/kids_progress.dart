/// Kids practice progress — port of `record_progress` / `get_progress` /
/// `total_stars` from `modules/kids_mode.py` (Python reference, read-only).
///
/// PERSISTENCE DECISION (schema freeze): Python stores progress in a
/// `kids_progress` table inside `kids_learn.db`. In this app that database
/// is a READ-ONLY content pack (`ContentRepository` opens it with
/// `PRAGMA query_only = ON`) and the app schema in `app_database.dart` is
/// frozen — there is no `kids_progress` table to write to. Progress is
/// therefore persisted as ONE JSON document in the existing `update_state`
/// key-value store (key [kidsProgressKvKey]) via
/// `AppDatabase.getUpdateState/setUpdateState`. Open point / schema
/// proposal: add a real `kids_progress` table (kid_profile_id,
/// activity_type, item_key, stars, attempts, last_practice_at, PK on the
/// first three) to the app DB in a future schema version and migrate this
/// JSON document into it.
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

import 'dart:convert';

/// Key of the JSON progress document in the `update_state` KV store.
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

  final String activityType;
  final String itemKey;
  final int stars;
  final int attempts;
  final String? lastPracticeAt;

  Map<String, dynamic> toJson() => {
        'activity_type': activityType,
        'item_key': itemKey,
        'stars': stars,
        'attempts': attempts,
        'last_practice_at': lastPracticeAt,
      };

  factory KidsProgressEntry.fromJson(Map<String, dynamic> json) =>
      KidsProgressEntry(
        activityType: (json['activity_type'] ?? '').toString(),
        itemKey: (json['item_key'] ?? '').toString(),
        stars: (json['stars'] as num?)?.toInt() ?? 0,
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
        lastPracticeAt: json['last_practice_at'] as String?,
      );
}

/// Result of a record attempt (Python returns `{"ok": ..., ...}` dicts).
class KidsProgressResult {
  const KidsProgressResult({required this.ok, this.stars, this.attempts, this.error});

  final bool ok;
  final int? stars;
  final int? attempts;
  final String? error;
}

/// The whole progress document: profileId -> "activity|item" -> entry.
typedef KidsProgressDocument = Map<String, Map<String, KidsProgressEntry>>;

String kidsProgressItemId(String activityType, String itemKey) =>
    '$activityType|$itemKey';

KidsProgressDocument decodeKidsProgress(String? raw) {
  if (raw == null || raw.isEmpty) return {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return {};
    final doc = <String, Map<String, KidsProgressEntry>>{};
    decoded.forEach((profile, entries) {
      if (entries is! Map) return;
      final map = <String, KidsProgressEntry>{};
      entries.forEach((id, entry) {
        if (entry is Map) {
          map[id.toString()] = KidsProgressEntry.fromJson(
            entry.map((k, v) => MapEntry(k.toString(), v)),
          );
        }
      });
      doc[profile.toString()] = map;
    });
    return doc;
  } catch (_) {
    return {};
  }
}

String encodeKidsProgress(KidsProgressDocument doc) => jsonEncode({
      for (final profile in doc.entries)
        profile.key: {
          for (final entry in profile.value.entries)
            entry.key: entry.value.toJson(),
        },
    });

/// Pure record logic (Python `record_progress`): validates activity and
/// star range, then stars = MAX(old, earned), attempts = old + 1.
/// Returns the (possibly unchanged) document plus the result.
(KidsProgressDocument, KidsProgressResult) applyKidsRecord(
  KidsProgressDocument doc, {
  required int kidProfileId,
  required String activityType,
  required String itemKey,
  int starsEarned = 1,
  String? nowIso,
}) {
  if (!kidsActivityTypes.contains(activityType)) {
    return (doc, const KidsProgressResult(ok: false, error: 'invalid_activity_type'));
  }
  if (starsEarned < 0 || starsEarned > 3) {
    return (doc, const KidsProgressResult(ok: false, error: 'stars_out_of_range'));
  }
  final profileKey = '$kidProfileId';
  final profile = Map<String, KidsProgressEntry>.of(doc[profileKey] ?? const {});
  final id = kidsProgressItemId(activityType, itemKey);
  final old = profile[id];
  final entry = KidsProgressEntry(
    activityType: activityType,
    itemKey: itemKey,
    stars: old == null
        ? starsEarned
        : (old.stars > starsEarned ? old.stars : starsEarned),
    attempts: (old?.attempts ?? 0) + 1,
    lastPracticeAt: nowIso ?? DateTime.now().toUtc().toIso8601String(),
  );
  profile[id] = entry;
  final next = Map<String, Map<String, KidsProgressEntry>>.of(doc)
    ..[profileKey] = profile;
  return (
    next,
    KidsProgressResult(ok: true, stars: entry.stars, attempts: entry.attempts),
  );
}

List<KidsProgressEntry> kidsProgressFor(
  KidsProgressDocument doc,
  int kidProfileId, {
  String? activityType,
}) {
  final profile = doc['$kidProfileId'] ?? const {};
  return [
    for (final entry in profile.values)
      if (activityType == null || entry.activityType == activityType) entry,
  ];
}

int kidsTotalStars(KidsProgressDocument doc, int kidProfileId) {
  final profile = doc['$kidProfileId'] ?? const {};
  return profile.values.fold(0, (sum, e) => sum + e.stars);
}

/// Minimal KV surface so the service stays testable without a database.
abstract class KidsProgressKv {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// Progress service bound to a KV backend (the app wires this to
/// `AppDatabase.getUpdateState/setUpdateState`).
class KidsProgressService {
  KidsProgressService(this._kv);

  final KidsProgressKv _kv;

  Future<KidsProgressDocument> load() async =>
      decodeKidsProgress(await _kv.read(kidsProgressKvKey));

  Future<KidsProgressResult> recordProgress({
    required int kidProfileId,
    required String activityType,
    required String itemKey,
    int starsEarned = 1,
  }) async {
    final doc = await load();
    final (next, result) = applyKidsRecord(
      doc,
      kidProfileId: kidProfileId,
      activityType: activityType,
      itemKey: itemKey,
      starsEarned: starsEarned,
    );
    if (result.ok) {
      await _kv.write(kidsProgressKvKey, encodeKidsProgress(next));
    }
    return result;
  }

  Future<List<KidsProgressEntry>> getProgress(
    int kidProfileId, {
    String? activityType,
  }) async =>
      kidsProgressFor(await load(), kidProfileId, activityType: activityType);

  Future<int> totalStars(int kidProfileId) async =>
      kidsTotalStars(await load(), kidProfileId);
}

/// In-memory KV for tests and previews.
class MemoryKidsProgressKv implements KidsProgressKv {
  final Map<String, String> store = {};

  @override
  Future<String?> read(String key) async => store[key];

  @override
  Future<void> write(String key, String value) async => store[key] = value;
}
