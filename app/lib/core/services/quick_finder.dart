import 'package:sqflite/sqflite.dart';

import '../runtime/fast_router.dart' show foldAccents;
import 'diary_service.dart' show DiaryService;

/// One remembered location in the QuickFinder (`finder_items` row).
class FinderEntry {
  const FinderEntry({
    required this.id,
    required this.item,
    required this.place,
    required this.createdAt,
    required this.updatedAt,
    this.langCode = '',
  });

  factory FinderEntry.fromRow(Map<String, Object?> row) => FinderEntry(
        id: (row['id'] as num).toInt(),
        item: (row['item'] as String?) ?? '',
        place: (row['place'] as String?) ?? '',
        createdAt: (row['created_at'] as String?) ?? '',
        updatedAt: (row['updated_at'] as String?) ?? '',
        langCode: (row['lang_code'] as String?) ?? '',
      );

  final int id;
  final String item;
  final String place;
  final String createdAt;
  final String updatedAt;

  /// Language tag of the entry (schema v7): the language its
  /// remember-utterance was spoken/typed in — 'de' | 'en' | 'ar' from
  /// [QuickFinderService.detectUtteranceLang] (a documented heuristic)
  /// or an explicitly passed tag. '' when the entry predates v7 or no
  /// language could be attributed. Display-only: it never filters or
  /// hides entries.
  final String langCode;
}

/// How a [QuickFinderService.where] lookup resolved — the Python
/// module's three-way result (exakt / unscharf / unbekannt).
enum FinderMatchKind { exact, fuzzy, unknown }

/// Result of a where-lookup: [entry] is the best answer (null when
/// [kind] is [FinderMatchKind.unknown]); [matches] carries every fuzzy
/// candidate in rank order (just the exact entry for an exact hit).
class FinderLookup {
  const FinderLookup({
    required this.kind,
    required this.query,
    this.entry,
    this.matches = const [],
  });

  final FinderMatchKind kind;

  /// The item text the user asked for (as parsed from the utterance).
  final String query;
  final FinderEntry? entry;
  final List<FinderEntry> matches;

  bool get found => kind != FinderMatchKind.unknown && entry != null;
}

/// QuickFinder ("Was habe ich verlegt?") — Dart port of the Python
/// module `modules/quick_finder.py` (Phase 8).
///
/// Core contract, as documented in `docs/LIVEFLOW_OS_COMPLETE_OVERVIEW.md`:
/// `remember(item, place)` with upsert, voice/text parsing of remember-
/// and where-utterances with regexes in German, English and Arabic, and
/// a three-way lookup result (exact / fuzzy / unknown). Storage is the
/// module's own table `finder_items` in the user DB (the Python module
/// keeps its own `quickfinder.db`; the app's established pattern puts
/// module runtime tables in the user DB, cf. `quran_bookmarks`).
///
/// The Python sources are not part of this repository, so the regex
/// sets below are a faithful reconstruction of the documented behaviour
/// (trigger words, place prepositions and question forms of the three
/// core languages), not a transcription of the original patterns. The
/// parsing deliberately stays de/en/ar — the module never understood
/// other languages, and the port does not pretend otherwise.
class QuickFinderService {
  QuickFinderService(this._db);

  final Database _db;

  static const int maxItemChars = 200;
  static const int maxPlaceChars = 200;

  static const List<String> _columns = [
    'id',
    'item',
    'place',
    'created_at',
    'updated_at',
    'lang_code',
  ];

  static String _utcNowIso() {
    final now = DateTime.now().toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-'
        '${two(now.day)}T${two(now.hour)}:${two(now.minute)}:'
        '${two(now.second)}Z';
  }

  // ---------------------------------------------------------------------
  // Normalization (lookup keys)
  // ---------------------------------------------------------------------

  /// Leading articles stripped from lookup keys (de/en + the Arabic
  /// definite article as a token prefix). Key-side only: the stored
  /// display text keeps the user's own words.
  static const List<String> _articles = [
    'der', 'die', 'das', 'den', 'dem', 'ein', 'eine', 'einen', 'einem',
    'the', 'a', 'an', 'my', 'mein', 'meine', 'meinen', 'meinem',
  ];

  /// The normalized lookup key for an item name: casefolded,
  /// accent-folded, punctuation-free, with leading articles removed
  /// ("der Reisepass" / "the passport" / "الجواز" all key on the bare
  /// noun). Arabic: the definite article is a prefix of the first
  /// token, so it is stripped there when a real remainder stays.
  static String itemKey(String item) {
    var text = DiaryService.casefold(item).trim();
    text = foldAccents(text);
    // Drop punctuation (keep letters/digits/spaces/underscore).
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      if (RegExp(r'^[\p{L}\p{N}\p{M}_]$', unicode: true).hasMatch(char)) {
        buffer.write(char);
      } else if (char == ' ' || char == '\t') {
        buffer.write(' ');
      }
    }
    var tokens = buffer
        .toString()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList();
    while (tokens.isNotEmpty && _articles.contains(tokens.first)) {
      tokens = tokens.sublist(1);
    }
    if (tokens.isNotEmpty) {
      final first = tokens.first;
      // Arabic definite article: الجواز -> جواز.
      if (first.startsWith('ال') && first.runes.length > 3) {
        tokens[0] = first.substring(2);
      }
    }
    return tokens.join(' ');
  }

  static List<String> _tokens(String key) =>
      key.split(' ').where((token) => token.isNotEmpty).toList();

  /// Edit-distance tolerance for the typo tier, by token length:
  /// short words forgive one slip, longer words two.
  static int _typoThreshold(int length) => length <= 4 ? 1 : 2;

  /// The smallest Damerau–Levenshtein distance (optimal string
  /// alignment: insertion, deletion, substitution and one adjacent
  /// transposition) between any query token and any entry token that
  /// lies within the token's tolerance — or null when no token pair
  /// is close enough. Whole-key comparison is the single-token case.
  static int? _bestTypoDistance(String queryKey, String entryKey) {
    int? best;
    for (final queryToken in _tokens(queryKey)) {
      for (final entryToken in _tokens(entryKey)) {
        if (queryToken == entryToken) continue;
        final threshold = _typoThreshold(
          queryToken.length > entryToken.length
              ? queryToken.length
              : entryToken.length,
        );
        final distance = damerauLevenshtein(queryToken, entryToken);
        if (distance <= threshold && (best == null || distance < best)) {
          best = distance;
        }
      }
    }
    return best;
  }

  /// Damerau–Levenshtein distance (optimal string alignment variant).
  static int damerauLevenshtein(String a, String b) {
    final m = a.length;
    final n = b.length;
    if (m == 0) return n;
    if (n == 0) return m;
    var prevPrev = List<int>.generate(n + 1, (j) => j);
    var prev = List<int>.generate(n + 1, (j) => j);
    for (var i = 1; i <= m; i++) {
      final current = List<int>.filled(n + 1, 0);
      current[0] = i;
      for (var j = 1; j <= n; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        var value = [
          prev[j] + 1, // deletion
          current[j - 1] + 1, // insertion
          prev[j - 1] + cost, // substitution / match
        ].reduce((x, y) => x < y ? x : y);
        if (i > 1 &&
            j > 1 &&
            a[i - 1] == b[j - 2] &&
            a[i - 2] == b[j - 1]) {
          final transposed = prevPrev[j - 2] + 1;
          if (transposed < value) value = transposed;
        }
        current[j] = value;
      }
      prevPrev = prev;
      prev = current;
    }
    return prev[n];
  }

  /// Heuristic language of an utterance in the module's three
  /// languages (Phase 4 language tags): Arabic script → 'ar'; German
  /// markers (umlauts/ß or the module's German trigger words) → 'de';
  /// everything else → 'en'. A HEURISTIC, documented as such — it
  /// tags entries for display, it never routes or filters anything.
  static String detectUtteranceLang(String utterance) {
    final text = utterance.trim();
    if (text.isEmpty) return '';
    for (final rune in text.runes) {
      if ((rune >= 0x0600 && rune <= 0x06FF) ||
          (rune >= 0x0750 && rune <= 0x077F)) {
        return 'ar';
      }
    }
    final lower = text.toLowerCase();
    if (RegExp(r'[äöüß]').hasMatch(lower) ||
        RegExp(
          r'\b(merke|merk|notiere|speichere|wo|liegt|ist|im|auf|der|die|das)\b',
        ).hasMatch(lower)) {
      return 'de';
    }
    return 'en';
  }

  // ---------------------------------------------------------------------
  // CRUD + upsert
  // ---------------------------------------------------------------------

  /// Python `remember(item, place)`: stores where [item] is. Storing
  /// the same item again (same normalized key) updates its place —
  /// one row per item, never a duplicate. [langCode] (Phase 4) tags
  /// the entry with the utterance's language; on an upsert it only
  /// overwrites the stored tag when non-empty, so a language-less
  /// edit never erases a known tag.
  Future<FinderEntry> remember({
    required String item,
    required String place,
    String langCode = '',
  }) async {
    final cleanItem = item.trim();
    final cleanPlace = place.trim();
    if (cleanItem.isEmpty) {
      throw ArgumentError('item must be a non-empty string');
    }
    if (cleanPlace.isEmpty) {
      throw ArgumentError('place must be a non-empty string');
    }
    if (cleanItem.runes.length > maxItemChars) {
      throw ArgumentError('item too long (max $maxItemChars chars)');
    }
    if (cleanPlace.runes.length > maxPlaceChars) {
      throw ArgumentError('place too long (max $maxPlaceChars chars)');
    }
    final key = itemKey(cleanItem);
    if (key.isEmpty) {
      throw ArgumentError('item must contain a searchable word');
    }
    final now = _utcNowIso();
    final existing = await _db.query(
      'finder_items',
      columns: _columns,
      where: 'item_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = (existing.first['id'] as num).toInt();
      await _db.update(
        'finder_items',
        {
          'item': cleanItem,
          'place': cleanPlace,
          'updated_at': now,
          if (langCode.isNotEmpty) 'lang_code': langCode,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return get(id);
    }
    final id = await _db.insert('finder_items', {
      'item': cleanItem,
      'place': cleanPlace,
      'item_key': key,
      'created_at': now,
      'updated_at': now,
      'lang_code': langCode,
    });
    return get(id);
  }

  Future<FinderEntry> get(int id) async {
    final rows = await _db.query(
      'finder_items',
      columns: _columns,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) throw ArgumentError('unknown finder entry id $id');
    return FinderEntry.fromRow(rows.first);
  }

  /// Every remembered location, most recently changed first.
  Future<List<FinderEntry>> listAll() async {
    final rows = await _db.query(
      'finder_items',
      columns: _columns,
      orderBy: 'updated_at DESC, id DESC',
    );
    return [for (final row in rows) FinderEntry.fromRow(row)];
  }

  /// Edits one entry. Renaming the item onto another entry's key keeps
  /// the one-row-per-item invariant: the other row is replaced (the
  /// same upsert semantics as [remember]).
  Future<FinderEntry> updateEntry(
    int id, {
    required String item,
    required String place,
  }) async {
    await get(id); // existence check
    final cleanItem = item.trim();
    final cleanPlace = place.trim();
    if (cleanItem.isEmpty || cleanPlace.isEmpty) {
      throw ArgumentError('item and place must be non-empty');
    }
    final key = itemKey(cleanItem);
    if (key.isEmpty) {
      throw ArgumentError('item must contain a searchable word');
    }
    await _db.transaction((txn) async {
      await txn.delete(
        'finder_items',
        where: 'item_key = ? AND id <> ?',
        whereArgs: [key, id],
      );
      await txn.update(
        'finder_items',
        {
          'item': cleanItem,
          'place': cleanPlace,
          'item_key': key,
          'updated_at': _utcNowIso(),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    });
    return get(id);
  }

  Future<void> deleteEntry(int id) async {
    final deleted = await _db.delete(
      'finder_items',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (deleted == 0) throw ArgumentError('unknown finder entry id $id');
  }

  // ---------------------------------------------------------------------
  // Three-way lookup
  // ---------------------------------------------------------------------

  /// Answers "where is X?" for the item text [query]:
  /// * exact — a stored item with the same normalized key;
  /// * fuzzy — stored items whose key contains the query key (or vice
  ///   versa), that share a word with it, or that are a small typo
  ///   away from it (Damerau–Levenshtein tier, ranked last), best
  ///   first;
  /// * unknown — nothing remembered matches.
  Future<FinderLookup> where(String query) async {
    final clean = query.trim();
    final key = itemKey(clean);
    if (key.isEmpty) {
      return FinderLookup(kind: FinderMatchKind.unknown, query: clean);
    }
    final rows = await _db.query('finder_items', columns: _columns);
    final entries = [for (final row in rows) FinderEntry.fromRow(row)];
    final keys = {for (final entry in entries) entry.id: itemKey(entry.item)};

    for (final entry in entries) {
      if (keys[entry.id] == key) {
        return FinderLookup(
          kind: FinderMatchKind.exact,
          query: clean,
          entry: entry,
          matches: [entry],
        );
      }
    }

    final queryTokens = _tokens(key).toSet();
    final scored = <(FinderEntry, int)>[];
    for (final entry in entries) {
      final entryKey = keys[entry.id]!;
      var score = 0;
      if (entryKey.contains(key) || key.contains(entryKey)) {
        score = 100 + key.length;
      } else {
        final shared = queryTokens.intersection(_tokens(entryKey).toSet());
        if (shared.isNotEmpty) score = shared.length * 10;
      }
      if (score == 0) {
        // Typo tier (Phase 4): a small edit distance to any stored
        // token still counts as fuzzy — ranked BELOW every substring
        // and shared-word hit, so a typo can never outrank a real
        // word match ("Reisepas" finds "Reisepass", but "Pass" still
        // wins by substring).
        final distance = _bestTypoDistance(key, entryKey);
        if (distance != null) score = 5 - distance;
      }
      if (score > 0) scored.add((entry, score));
    }
    if (scored.isEmpty) {
      return FinderLookup(kind: FinderMatchKind.unknown, query: clean);
    }
    scored.sort((a, b) {
      final byScore = b.$2.compareTo(a.$2);
      return byScore != 0
          ? byScore
          : b.$1.updatedAt.compareTo(a.$1.updatedAt);
    });
    final matches = [for (final (entry, _) in scored) entry];
    return FinderLookup(
      kind: FinderMatchKind.fuzzy,
      query: clean,
      entry: matches.first,
      matches: matches,
    );
  }

  // ---------------------------------------------------------------------
  // Utterance parsing (the module's own regex layer, de/en/ar)
  // ---------------------------------------------------------------------

  /// Remember triggers at the start of an utterance.
  static final RegExp _rememberTrigger = RegExp(
    r'^\s*(?:merke(?:\s+dir)?|merk(?:\s+dir)?|notiere?|speichere?|remember|note|تذكّر|تذكر|احفظ|ذكّر|سجّل|سجل)\s*[:,\-]?\s*',
    caseSensitive: false,
  );

  /// Place introducer: an optional position verb ("liegt", "ist", "is",
  /// "يوجد" …) followed by a place preposition of the three languages.
  static final RegExp _placeSplit = RegExp(
    r'^(.*?)\s+(?:(?:liegt|ist|sind|befindet\s+sich|is|are|يوجد|موجود|موجودة)\s+)?'
    r'(?:in\s+the|on\s+the|at\s+the|in|im|auf|an|am|bei|unter|über|hinter|neben|on|at|في|على|داخل|بجانب)\s+(.+)$',
    caseSensitive: false,
  );

  static String _cleanSide(String text) => text
      .trim()
      .replaceAll(RegExp(r'[\s:,\-]+$'), '')
      .replaceAll(RegExp(r'^[؟?!.،,\s]+'), '')
      .trim();

  /// Parses a remember-utterance into (item, place), or null when the
  /// utterance does not carry both sides. Understands the core forms:
  /// "Merke: Reisepass in der blauen Mappe", "Remember: passport in the
  /// blue folder", "تذكر: جواز السفر في الحقيبة الزرقاء", the same
  /// without a trigger word, and the colon form "Reisepass: blaue Mappe".
  static ({String item, String place})? parseRemember(String utterance) {
    var text = utterance.trim();
    if (text.isEmpty) return null;
    text = text.replaceAll(_rememberTrigger, '');
    text = _cleanSide(text.replaceAll(RegExp(r'[؟?!.]+$'), ''));
    if (text.isEmpty) return null;

    final split = _placeSplit.firstMatch(text);
    if (split != null) {
      final item = _cleanSide(split.group(1)!);
      final place = _cleanSide(split.group(2)!);
      if (item.isNotEmpty && place.isNotEmpty) {
        return (item: item, place: place);
      }
      return null;
    }
    // Colon form: "Reisepass: blaue Mappe".
    final colon = text.indexOf(':');
    if (colon > 0) {
      final item = _cleanSide(text.substring(0, colon));
      final place = _cleanSide(text.substring(colon + 1));
      if (item.isNotEmpty && place.isNotEmpty) {
        return (item: item, place: place);
      }
    }
    return null;
  }

  /// Parses a where-utterance into the asked item text, or null when
  /// the utterance is not a where-question in de/en/ar:
  /// "Wo liegt der Reisepass?", "Where is the passport?",
  /// "أين جواز السفر؟".
  static String? parseWhere(String utterance) {
    final text = utterance.trim();
    if (text.isEmpty) return null;
    final patterns = <RegExp>[
      // de: Wo liegt/ist/befindet sich … / Wo habe ich … (the trailing
      // verb of the second form is left in the candidate on purpose —
      // the fuzzy lookup keys on the shared noun).
      RegExp(
        r'^wo\s+(?:liegt|ist|sind|befindet\s+sich|habe\s+ich|haben\s+wir|hast\s+du)?\s*(.+)$',
        caseSensitive: false,
      ),
      // en: Where is/are … / Where did I put/leave …
      RegExp(
        r'^where\s+(?:is|are|did\s+i\s+put|did\s+i\s+leave|can\s+i\s+find)?\s*(.+)$',
        caseSensitive: false,
      ),
      // ar: أين / وين / فين …
      RegExp(r'^(?:أين|وين|فين)\s+(?:يوجد|موجود|موجودة)?\s*(.+)$'),
    ];
    for (final pattern in patterns) {
      final match = pattern.firstMatch(text);
      if (match != null) {
        final candidate =
            _cleanSide(match.group(1)!.replaceAll(RegExp(r'[؟?!.]+$'), ''));
        return candidate.isEmpty ? null : candidate;
      }
    }
    return null;
  }

  /// Remembers from a spoken/typed utterance ([parseRemember] +
  /// [remember]); null when the utterance is not a remember-form.
  /// The entry is tagged with [langCode] when given, else with the
  /// heuristic [detectUtteranceLang] of the utterance.
  Future<FinderEntry?> rememberUtterance(
    String utterance, {
    String? langCode,
  }) async {
    final parsed = parseRemember(utterance);
    if (parsed == null) return null;
    return remember(
      item: parsed.item,
      place: parsed.place,
      langCode: langCode ?? detectUtteranceLang(utterance),
    );
  }

  /// Answers from a spoken/typed utterance ([parseWhere] + [where]);
  /// null when the utterance is not a where-question.
  Future<FinderLookup?> answerUtterance(String utterance) async {
    final item = parseWhere(utterance);
    if (item == null) return null;
    return where(item);
  }
}
