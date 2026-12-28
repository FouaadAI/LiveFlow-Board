import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class RecipeSummary {
  const RecipeSummary({
    required this.id,
    required this.title,
    this.summary,
    this.cuisine,
    this.category,
    this.prepMinutes,
    this.cookMinutes,
    this.servings,
    this.difficulty,
    this.langCode,
  });

  final int id;
  final String title;
  final String? summary;
  final String? cuisine;
  final String? category;
  final int? prepMinutes;
  final int? cookMinutes;
  final int? servings;
  final String? difficulty;
  final String? langCode;

  factory RecipeSummary.fromRow(Map<String, Object?> row) => RecipeSummary(
        id: (row['id'] as num).toInt(),
        title: (row['title'] as String?) ?? '',
        summary: row['summary'] as String?,
        cuisine: row['cuisine'] as String?,
        category: row['category'] as String?,
        prepMinutes: (row['prep_minutes'] as num?)?.toInt(),
        cookMinutes: (row['cook_minutes'] as num?)?.toInt(),
        servings: (row['servings'] as num?)?.toInt(),
        difficulty: row['difficulty'] as String?,
        langCode: row['lang_code'] as String?,
      );
}

class RecipeDetail {
  const RecipeDetail({
    required this.summary,
    required this.ingredients,
    required this.steps,
    this.nutrition = const {},
    this.sourceName,
  });

  final RecipeSummary summary;
  final List<dynamic> ingredients;
  final List<dynamic> steps;
  final Map<String, dynamic> nutrition;
  final String? sourceName;
}

class Surah {
  const Surah({
    required this.number,
    required this.nameAr,
    required this.nameSimple,
    this.revelationPlace,
    this.ayahCount = 0,
    this.startPage,
  });

  final int number;
  final String nameAr;
  final String nameSimple;
  final String? revelationPlace;
  final int ayahCount;
  final int? startPage;

  factory Surah.fromRow(Map<String, Object?> row) => Surah(
        number: (row['surah_number'] as num).toInt(),
        nameAr: (row['name_ar'] as String?) ?? '',
        nameSimple: (row['name_simple'] as String?) ?? '',
        revelationPlace: row['revelation_place'] as String?,
        ayahCount: (row['ayah_count'] as num?)?.toInt() ?? 0,
        startPage: (row['start_page'] as num?)?.toInt(),
      );
}

class Ayah {
  const Ayah({
    required this.id,
    required this.surahNumber,
    required this.ayahNumber,
    required this.ayahKey,
    required this.textUthmani,
    required this.textSimple,
    this.pageNumber,
    this.juzNumber,
  });

  final int id;
  final int surahNumber;
  final int ayahNumber;
  final String ayahKey;
  final String textUthmani;
  final String textSimple;
  final int? pageNumber;
  final int? juzNumber;

  factory Ayah.fromRow(Map<String, Object?> row) => Ayah(
        id: (row['id'] as num).toInt(),
        surahNumber: (row['surah_number'] as num).toInt(),
        ayahNumber: (row['ayah_number'] as num).toInt(),
        ayahKey: (row['ayah_key'] as String?) ?? '',
        textUthmani: (row['text_uthmani'] as String?) ?? '',
        textSimple: (row['text_simple'] as String?) ?? '',
        pageNumber: (row['page_number'] as num?)?.toInt(),
        juzNumber: (row['juz_number'] as num?)?.toInt(),
      );
}

class AdhkarItem {
  const AdhkarItem({
    required this.id,
    required this.textAr,
    this.transliteration,
    this.translations = const {},
    this.referenceSource,
    this.repeatCount = 1,
    this.categorySlug,
    this.audioRelPath,
  });

  final int id;
  final String textAr;
  final String? transliteration;
  final Map<String, dynamic> translations;
  final String? referenceSource;
  final int repeatCount;
  final String? categorySlug;

  /// Relative audio path or URL stored in `adhkar_items.audio_rel_path`.
  final String? audioRelPath;

  factory AdhkarItem.fromRow(Map<String, Object?> row) {
    Map<String, dynamic> parsed = {};
    final raw = row['translations_json'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) parsed = decoded;
      } catch (_) {}
    }
    return AdhkarItem(
      id: (row['id'] as num).toInt(),
      textAr: (row['text_ar'] as String?) ?? '',
      transliteration: row['transliteration'] as String?,
      translations: parsed,
      referenceSource: row['reference_source'] as String?,
      repeatCount: (row['repeat_count'] as num?)?.toInt() ?? 1,
      categorySlug: row['category_slug'] as String?,
      audioRelPath: row['audio_rel_path'] as String?,
    );
  }
}

class Reciter {
  const Reciter({
    required this.reciterId,
    required this.nameEn,
    required this.nameAr,
    this.style,
    this.bitrateKbps,
    this.isDownloaded = false,
  });

  final String reciterId;
  final String nameEn;
  final String nameAr;
  final String? style;
  final int? bitrateKbps;
  final bool isDownloaded;

  factory Reciter.fromRow(Map<String, Object?> row) => Reciter(
        reciterId: (row['reciter_id'] as String?) ?? '',
        nameEn: (row['name_en'] as String?) ?? '',
        nameAr: (row['name_ar'] as String?) ?? '',
        style: row['style'] as String?,
        bitrateKbps: (row['bitrate_kbps'] as num?)?.toInt(),
        isDownloaded: ((row['is_downloaded'] as num?)?.toInt() ?? 0) != 0,
      );
}

class AudioSegment {
  const AudioSegment({
    required this.reciterId,
    required this.ayahKey,
    required this.fileRelPath,
    required this.startMs,
    required this.endMs,
  });

  final String reciterId;
  final String ayahKey;
  final String fileRelPath;
  final int startMs;
  final int endMs;

  factory AudioSegment.fromRow(Map<String, Object?> row) => AudioSegment(
        reciterId: (row['reciter_id'] as String?) ?? '',
        ayahKey: (row['ayah_key'] as String?) ?? '',
        fileRelPath: (row['file_rel_path'] as String?) ?? '',
        startMs: (row['start_ms'] as num?)?.toInt() ?? 0,
        endMs: (row['end_ms'] as num?)?.toInt() ?? 0,
      );
}

/// Snapshot of the single-row `prayer_settings` table (row `id = 1`) in
/// `sacred_islam.db`, mirroring the Python `prayer_settings` columns.
///
/// Only [latitude], [longitude] and [cityName] are nullable, matching the
/// table DDL; the remaining columns are `NOT NULL` with defaults.
class PrayerSettingsSnapshot {
  const PrayerSettingsSnapshot({
    this.latitude,
    this.longitude,
    this.cityName,
    required this.method,
    required this.asrJuristic,
    required this.fajrAlert,
    required this.dhuhrAlert,
    required this.asrAlert,
    required this.maghribAlert,
    required this.ishaAlert,
    required this.selectedAdhan,
  });

  final double? latitude;
  final double? longitude;
  final String? cityName;
  final String method;
  final String asrJuristic;
  final String fajrAlert;
  final String dhuhrAlert;
  final String asrAlert;
  final String maghribAlert;
  final String ishaAlert;
  final String selectedAdhan;

  factory PrayerSettingsSnapshot.fromRow(Map<String, Object?> row) =>
      PrayerSettingsSnapshot(
        latitude: (row['latitude'] as num?)?.toDouble(),
        longitude: (row['longitude'] as num?)?.toDouble(),
        cityName: row['city_name'] as String?,
        method: (row['method'] as String?) ?? 'MWL',
        asrJuristic: (row['asr_juristic'] as String?) ?? 'Standard',
        fajrAlert: (row['fajr_alert'] as String?) ?? 'adhan',
        dhuhrAlert: (row['dhuhr_alert'] as String?) ?? 'adhan',
        asrAlert: (row['asr_alert'] as String?) ?? 'adhan',
        maghribAlert: (row['maghrib_alert'] as String?) ?? 'adhan',
        ishaAlert: (row['isha_alert'] as String?) ?? 'adhan',
        selectedAdhan: (row['selected_adhan'] as String?) ?? 'adhan_makkah',
      );
}

class KidsWord {
  const KidsWord({
    required this.id,
    required this.conceptKey,
    required this.category,
    required this.langCode,
    required this.word,
    this.article,
    this.syllabified,
    this.ttsText,
    this.emojiChar,
  });

  final int id;
  final String conceptKey;
  final String category;
  final String langCode;
  final String word;
  final String? article;
  final String? syllabified;
  final String? ttsText;
  final String? emojiChar;

  factory KidsWord.fromRow(Map<String, Object?> row) => KidsWord(
        id: (row['id'] as num).toInt(),
        conceptKey: (row['concept_key'] as String?) ?? '',
        category: (row['category'] as String?) ?? '',
        langCode: (row['lang_code'] as String?) ?? '',
        word: (row['word'] as String?) ?? '',
        article: row['article'] as String?,
        syllabified: row['syllabified'] as String?,
        ttsText: row['tts_text'] as String?,
        emojiChar: row['emoji_char'] as String?,
      );
}

class AlphabetLetter {
  const AlphabetLetter({
    required this.id,
    required this.letter,
    required this.letterOrder,
    this.exampleWord,
    this.soundValue,
  });

  final int id;
  final String letter;
  final int letterOrder;
  final String? exampleWord;
  final String? soundValue;

  factory AlphabetLetter.fromRow(Map<String, Object?> row) => AlphabetLetter(
        id: (row['id'] as num).toInt(),
        letter: (row['letter'] as String?) ?? '',
        letterOrder: (row['letter_order'] as num?)?.toInt() ?? 0,
        exampleWord: row['example_word'] as String?,
        soundValue: row['sound_value'] as String?,
      );
}

/// Read-only access to the three content databases.
///
/// Missing databases are not an error: the app starts offline without them and
/// the UI offers to install the content pack.
class ContentRepository {
  ContentRepository._(this.contentDir, this._recipes, this._sacred, this._kids);

  final String contentDir;
  final Database? _recipes;
  final Database? _sacred;
  final Database? _kids;

  bool get hasRecipes => _recipes != null;
  bool get hasSacred => _sacred != null;
  bool get hasKids => _kids != null;

  List<String> get availableDatabases => [
        if (hasRecipes) 'recipes.db',
        if (hasSacred) 'sacred_islam.db',
        if (hasKids) 'kids_learn.db',
      ];

  static Future<ContentRepository> open({
    required String contentDir,
    DatabaseFactory? factory,
  }) async {
    final f = factory ?? databaseFactory;
    Future<Database?> openReadOnly(String name) async {
      final path = p.join(contentDir, name);
      if (!File(path).existsSync()) return null;
      try {
        final db = await f.openDatabase(
          path,
          options: OpenDatabaseOptions(
            readOnly: true,
            singleInstance: false,
            onConfigure: (db) async {
              try {
                await db.execute('PRAGMA query_only = ON');
              } catch (_) {}
            },
          ),
        );
        return db;
      } catch (_) {
        return null;
      }
    }

    return ContentRepository._(
      contentDir,
      await openReadOnly('recipes.db'),
      await openReadOnly('sacred_islam.db'),
      await openReadOnly('kids_learn.db'),
    );
  }

  Future<void> close() async {
    for (final db in [_recipes, _sacred, _kids]) {
      try {
        await db?.close();
      } catch (_) {
        // Already closed.
      }
    }
  }

  // --- recipes -------------------------------------------------------------

  /// Page size for recipe browsing/search. This is a paging window for
  /// lazy loading only — NOT a cap: [countRecipes] reports the full number
  /// of matches and callers page through all of them via `offset`.
  static const int recipePageSize = 50;

  static String _ftsTerms(String q) => q
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .map((t) => '"${t.replaceAll('"', '""')}"')
      .join(' AND ');

  /// One page of recipes matching [query] (empty query = whole stock,
  /// ordered by id). Search runs over the ENTIRE stock (FTS index, with a
  /// LIKE fallback); [limit]/[offset] only window the result for display.
  /// (Until 2026-12-28 this defaulted to `limit = 25` with no paging, so
  /// the list showed "25 recipes" out of ~86,970 and hits ranked below 25
  /// were unreachable.)
  Future<List<RecipeSummary>> searchRecipes(
    String query, {
    int limit = recipePageSize,
    int offset = 0,
  }) async {
    final db = _recipes;
    if (db == null) return const [];
    final q = query.trim();
    if (q.isEmpty) {
      final rows = await db.rawQuery(
        'SELECT id, title, summary, cuisine, category, prep_minutes, cook_minutes, '
        'servings, difficulty, lang_code FROM recipes ORDER BY id LIMIT ? OFFSET ?',
        [limit, offset],
      );
      return rows.map(RecipeSummary.fromRow).toList();
    }
    final terms = _ftsTerms(q);
    try {
      final rows = await db.rawQuery(
        'SELECT r.id, r.title, r.summary, r.cuisine, r.category, r.prep_minutes, '
        'r.cook_minutes, r.servings, r.difficulty, r.lang_code '
        'FROM recipes_fts JOIN recipes r ON r.id = recipes_fts.recipe_id '
        'WHERE recipes_fts MATCH ? ORDER BY rank, r.id LIMIT ? OFFSET ?',
        [terms, limit, offset],
      );
      return rows.map(RecipeSummary.fromRow).toList();
    } catch (_) {
      final like = '%$q%';
      final rows = await db.rawQuery(
        'SELECT id, title, summary, cuisine, category, prep_minutes, cook_minutes, '
        'servings, difficulty, lang_code FROM recipes '
        'WHERE title LIKE ? OR summary LIKE ? OR ingredients_json LIKE ? '
        'ORDER BY id LIMIT ? OFFSET ?',
        [like, like, like, limit, offset],
      );
      return rows.map(RecipeSummary.fromRow).toList();
    }
  }

  /// Total number of recipes matching [query] across the whole stock —
  /// the same search space as [searchRecipes], never capped.
  Future<int> countRecipes(String query) async {
    final db = _recipes;
    if (db == null) return 0;
    final q = query.trim();
    if (q.isEmpty) {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM recipes');
      return (rows.first['c'] as int?) ?? 0;
    }
    try {
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM recipes_fts '
        'JOIN recipes r ON r.id = recipes_fts.recipe_id '
        'WHERE recipes_fts MATCH ?',
        [_ftsTerms(q)],
      );
      return (rows.first['c'] as int?) ?? 0;
    } catch (_) {
      final like = '%$q%';
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM recipes '
        'WHERE title LIKE ? OR summary LIKE ? OR ingredients_json LIKE ?',
        [like, like, like],
      );
      return (rows.first['c'] as int?) ?? 0;
    }
  }

  Future<RecipeDetail?> getRecipe(int id) async {
    final db = _recipes;
    if (db == null) return null;
    final rows = await db.query('recipes', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    final row = rows.first;
    List<dynamic> parseList(Object? raw) {
      if (raw is! String || raw.isEmpty) return const [];
      try {
        final decoded = jsonDecode(raw);
        return decoded is List ? decoded : const [];
      } catch (_) {
        return const [];
      }
    }

    Map<String, dynamic> parseMap(Object? raw) {
      if (raw is! String || raw.isEmpty) return const {};
      try {
        final decoded = jsonDecode(raw);
        return decoded is Map<String, dynamic> ? decoded : const {};
      } catch (_) {
        return const {};
      }
    }

    return RecipeDetail(
      summary: RecipeSummary.fromRow(row),
      ingredients: parseList(row['ingredients_json']),
      steps: parseList(row['steps_json']),
      nutrition: parseMap(row['nutrition_json']),
      sourceName: row['source_name'] as String?,
    );
  }

  // --- sacred / mushaf -----------------------------------------------------
  Future<List<Surah>> listSurahs() async {
    final db = _sacred;
    if (db == null) return const [];
    final rows = await db.query('surahs', orderBy: 'surah_number ASC');
    return rows.map(Surah.fromRow).toList();
  }

  Future<List<Ayah>> getAyahs(int surahNumber, {int limit = 20, int offset = 0}) async {
    final db = _sacred;
    if (db == null) return const [];
    final rows = await db.query(
      'quran_ayahs',
      where: 'surah_number = ?',
      whereArgs: [surahNumber],
      orderBy: 'ayah_number ASC',
      limit: limit,
      offset: offset,
    );
    return rows.map(Ayah.fromRow).toList();
  }

  /// Returns a single ayah by its `surah:ayah` key, or `null` when absent.
  Future<Ayah?> getAyah(String ayahKey) async {
    final db = _sacred;
    if (db == null) return null;
    try {
      final rows = await db.query(
        'quran_ayahs',
        where: 'ayah_key = ?',
        whereArgs: [ayahKey],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return Ayah.fromRow(rows.first);
    } catch (_) {
      return null;
    }
  }

  Future<String?> getTranslation(String ayahKey, String langCode) async {
    final db = _sacred;
    if (db == null) return null;
    for (final lang in [langCode, langCode.split('-').first, 'en']) {
      final rows = await db.query(
        'quran_translations',
        columns: ['text_translated'],
        where: 'ayah_key = ? AND lang_code = ?',
        whereArgs: [ayahKey, lang],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        final text = rows.first['text_translated'] as String?;
        if (text != null && text.isNotEmpty) return text;
      }
    }
    return null;
  }

  Future<List<AdhkarItem>> listAdhkar({int limit = 50}) async {
    final db = _sacred;
    if (db == null) return const [];
    try {
      final rows = await db.rawQuery(
        'SELECT a.*, c.slug AS category_slug FROM adhkar_items a '
        'LEFT JOIN adhkar_categories c ON c.id = a.category_id '
        'ORDER BY a.sort_order ASC LIMIT ?',
        [limit],
      );
      return rows.map(AdhkarItem.fromRow).toList();
    } catch (_) {
      final rows = await db.query('adhkar_items', limit: limit);
      return rows.map(AdhkarItem.fromRow).toList();
    }
  }

  Future<List<AudioSegment>> getAudioSegments(String ayahKey, {String? reciterId}) async {
    final db = _sacred;
    if (db == null) return const [];
    final rows = await db.query(
      'quran_audio_segments',
      where: reciterId == null ? 'ayah_key = ?' : 'ayah_key = ? AND reciter_id = ?',
      whereArgs: reciterId == null ? [ayahKey] : [ayahKey, reciterId],
      orderBy: 'reciter_id ASC',
    );
    return rows.map(AudioSegment.fromRow).toList();
  }

  /// Returns all audio segments of [surahNumber] for [reciterId], ordered by
  /// ayah number (not lexicographically, so 2:2 comes before 2:10).
  Future<List<AudioSegment>> getAudioSegmentsForSurah(
    int surahNumber, {
    String reciterId = 'ar.alafasy',
  }) async {
    final db = _sacred;
    if (db == null) return const [];
    final rows = await db.rawQuery(
      'SELECT reciter_id, ayah_key, file_rel_path, start_ms, end_ms '
      'FROM quran_audio_segments '
      'WHERE reciter_id = ? AND ayah_key LIKE ? '
      'ORDER BY CAST(substr(ayah_key, instr(ayah_key, \':\') + 1) AS INTEGER) ASC',
      [reciterId, '$surahNumber:%'],
    );
    return rows.map(AudioSegment.fromRow).toList();
  }

  /// Returns every audio segment of [reciterId] ordered by surah and ayah.
  Future<List<AudioSegment>> getAllAudioSegments({
    String reciterId = 'ar.alafasy',
  }) async {
    final db = _sacred;
    if (db == null) return const [];
    final rows = await db.rawQuery(
      'SELECT reciter_id, ayah_key, file_rel_path, start_ms, end_ms '
      'FROM quran_audio_segments WHERE reciter_id = ? '
      'ORDER BY CAST(substr(ayah_key, 1, instr(ayah_key, \':\') - 1) AS INTEGER) ASC, '
      'CAST(substr(ayah_key, instr(ayah_key, \':\') + 1) AS INTEGER) ASC',
      [reciterId],
    );
    return rows.map(AudioSegment.fromRow).toList();
  }

  /// Lists reciters from the `reciters` table. Returns an empty list on older
  /// content databases that do not ship the table.
  Future<List<Reciter>> listReciters() async {
    final db = _sacred;
    if (db == null) return const [];
    try {
      final rows = await db.query('reciters', orderBy: 'reciter_id ASC');
      return rows.map(Reciter.fromRow).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Reads the `prayer_settings` row (`id = 1`) from the sacred content DB.
  ///
  /// Returns `null` - never throws - when the sacred DB is not open, the
  /// table is missing (older content packs), or no settings row exists.
  Future<PrayerSettingsSnapshot?> getPrayerSettings() async {
    final db = _sacred;
    if (db == null) return null;
    try {
      final rows = await db.query(
        'prayer_settings',
        where: 'id = ?',
        whereArgs: [1],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return PrayerSettingsSnapshot.fromRow(rows.first);
    } catch (_) {
      return null;
    }
  }

  // --- kids ----------------------------------------------------------------
  Future<List<KidsWord>> searchKidsWords(
    String langCode, {
    String? category,
    int limit = 40,
  }) async {
    final db = _kids;
    if (db == null) return const [];
    final where = StringBuffer('lang_code = ?');
    final args = <Object?>[langCode];
    if (category != null && category.isNotEmpty) {
      where.write(' AND category = ?');
      args.add(category);
    }
    final rows = await db.query(
      'kids_vocabulary',
      where: where.toString(),
      whereArgs: args,
      orderBy: 'id ASC',
      limit: limit,
    );
    return rows.map(KidsWord.fromRow).toList();
  }

  Future<List<AlphabetLetter>> listAlphabet(String langCode) async {
    final db = _kids;
    if (db == null) return const [];
    final rows = await db.query(
      'kids_alphabet',
      where: 'lang_code = ?',
      whereArgs: [langCode],
      orderBy: 'letter_order ASC',
    );
    return rows.map(AlphabetLetter.fromRow).toList();
  }

  Future<List<String>> kidsCategories(String langCode) async {
    final db = _kids;
    if (db == null) return const [];
    final rows = await db.rawQuery(
      'SELECT DISTINCT category FROM kids_vocabulary WHERE lang_code = ? ORDER BY category',
      [langCode],
    );
    return rows.map((r) => (r['category'] as String?) ?? '').where((e) => e.isNotEmpty).toList();
  }
}
