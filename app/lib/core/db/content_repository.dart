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

/// One value of a recipe filter dimension (cuisine or category) with the
/// number of recipes carrying it in the queried scope.
class RecipeFacet {
  const RecipeFacet({required this.value, required this.count});

  final String value;
  final int count;
}

/// The recipe scope restrictions shared by search/count: the language
/// scope from `_recipeSource` plus the optional cuisine/category filter
/// (change-set 7). Builds the SQL fragments for plain `recipes` queries
/// and for queries where the table is joined as `r`, so every query path
/// applies exactly the same restrictions in the same argument order
/// (language, cuisine, category).
class _RecipeFilter {
  const _RecipeFilter({
    required this.filtered,
    required this.filterLang,
    this.cuisine,
    this.category,
  });

  final bool filtered;
  final String? filterLang;
  final String? cuisine;
  final String? category;

  /// All restriction values in SQL order.
  List<Object?> get args => [
        if (filtered) filterLang,
        if (cuisine != null) cuisine,
        if (category != null) category,
      ];

  /// Only the cuisine/category values (no language) — for queries whose
  /// rows are already language-scoped by construction (alias id lookup).
  List<Object?> get dimensionArgs => [
        if (cuisine != null) cuisine,
        if (category != null) category,
      ];

  List<String> get _plainConditions => [
        if (filtered) 'lang_code = ?',
        if (cuisine != null) 'cuisine = ?',
        if (category != null) 'category = ?',
      ];

  List<String> get _joinedConditions => [
        if (filtered) 'r.lang_code = ?',
        if (cuisine != null) 'r.cuisine = ?',
        if (category != null) 'r.category = ?',
      ];

  /// Full condition list for a bare `WHERE` on `recipes` ('' when empty).
  String get plainWhere => _plainConditions.join(' AND ');

  /// ' AND ...' suffix for plain queries that already carry a condition.
  String get plainAnd =>
      _plainConditions.isEmpty ? '' : ' AND ${_plainConditions.join(' AND ')}';

  /// ' AND ...' suffix for queries where `recipes` is joined as `r`.
  String get joinedAnd =>
      _joinedConditions.isEmpty ? '' : ' AND ${_joinedConditions.join(' AND ')}';

  /// ' AND ...' suffix with only the cuisine/category conditions.
  String get dimensionPlainAnd {
    final conditions = [
      if (cuisine != null) 'cuisine = ?',
      if (category != null) 'category = ?',
    ];
    return conditions.isEmpty ? '' : ' AND ${conditions.join(' AND ')}';
  }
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

/// One row of `adhkar_categories`: the group the Adhkar screen sections
/// its items by. [titles] is the parsed `titles_json` map (the shipped
/// data carries ar/de/en); [titleAr] is the canonical Arabic title
/// column. Older fixtures may lack both — then only [slug] is known.
class AdhkarCategory {
  const AdhkarCategory({
    required this.id,
    required this.slug,
    this.titleAr,
    this.titles = const {},
    this.sortOrder = 0,
  });

  final int id;
  final String slug;
  final String? titleAr;
  final Map<String, String> titles;
  final int sortOrder;

  /// Display title for [langCode]: the titles map in the chain exact
  /// code -> base language, then the canonical Arabic title (Arabic is
  /// the corpus' own source language — the items themselves are Arabic),
  /// then the slug. Deliberately NO English step: a German category
  /// title must not silently appear for e.g. a French user.
  String titleFor(String langCode) {
    for (final candidate in ContentRepository._langChain(langCode)) {
      final title = titles[candidate];
      if (title != null && title.isNotEmpty) return title;
    }
    if (titleAr != null && titleAr!.isNotEmpty) return titleAr!;
    return slug;
  }

  factory AdhkarCategory.fromRow(Map<String, Object?> row) {
    final titles = <String, String>{};
    final raw = row['titles_json'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is String && value.isNotEmpty) {
              titles[key.toString()] = value;
            }
          });
        }
      } catch (_) {}
    }
    return AdhkarCategory(
      id: (row['id'] as num).toInt(),
      slug: (row['slug'] as String?) ?? '',
      titleAr: row['title_ar'] as String?,
      titles: titles,
      sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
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

/// Result of a Quran translation lookup: the text plus the language it is
/// actually in. [isFallback] is true when the text's language differs from
/// the requested one — callers can (and should) label that honestly instead
/// of silently presenting a foreign-language translation (Stufe 0, Fix 3).
class TranslationResult {
  const TranslationResult({
    required this.text,
    required this.actualLang,
    required this.isFallback,
  });

  final String text;
  final String actualLang;
  final bool isFallback;
}

/// Read-only access to the content databases: the three base databases
/// (`recipes.db`, `sacred_islam.db`, `kids_learn.db`) plus any installed
/// language-pack databases under `lang/` (`recipes.ar.db`, `quran.id.db`,
/// ... — one SQLite file per content area and language).
///
/// Missing databases are not an error: the app starts offline without them and
/// the UI offers to install the content pack.
class ContentRepository {
  ContentRepository._(
    this.contentDir,
    this._recipes,
    this._sacred,
    this._kids,
    this._langDbs,
  );

  final String contentDir;
  final Database? _recipes;
  final Database? _sacred;
  final Database? _kids;

  /// Language-pack databases keyed by file stem (`recipes.ar`, `quran.id`).
  final Map<String, Database> _langDbs;

  /// Capability cache for the `quran_translations.kind` column (older
  /// content packs predate it; the probe runs once per database).
  final Map<Database, bool> _kindColumnCache = {};

  static final RegExp _langDbFilePattern =
      RegExp(r'^(recipes|quran|adhkar|kids)\.[a-z0-9-]+\.db$');

  bool get hasRecipes => _recipes != null;
  bool get hasSacred => _sacred != null;
  bool get hasKids => _kids != null;

  /// File stems of the language-pack databases currently open
  /// (`recipes.ar`, `quran.id`, ...).
  Set<String> get installedLangDatabases => _langDbs.keys.toSet();

  List<String> get availableDatabases => [
        if (hasRecipes) 'recipes.db',
        if (hasSacred) 'sacred_islam.db',
        if (hasKids) 'kids_learn.db',
        for (final stem in _langDbs.keys) 'lang/$stem.db',
      ];

  static String _normalizeLang(String lang) =>
      lang.trim().toLowerCase().replaceAll('_', '-');

  /// Lookup chain for a language: exact normalized code, then its base
  /// (`en-gb` -> [`en-gb`, `en`]).
  static List<String> _langChain(String lang) {
    final norm = _normalizeLang(lang);
    final base = norm.split('-').first;
    return [norm, if (base != norm) base];
  }

  /// The language-pack database for ([area], [lang]) — exact code first,
  /// then base language — or null when no such pack is installed.
  Database? _langDbFor(String area, String lang) {
    for (final candidate in _langChain(lang)) {
      final db = _langDbs['$area.$candidate'];
      if (db != null) return db;
    }
    return null;
  }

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

    // Scan for installed language-pack databases. The file name is the
    // truth; a file the installer did not register still opens (the
    // manifest-hash self-healing precedent), a registered pack without a
    // file simply does not appear here.
    final langDbs = <String, Database>{};
    final langDir = Directory(p.join(contentDir, 'lang'));
    if (langDir.existsSync()) {
      final files = langDir
          .listSync()
          .whereType<File>()
          .where((file) => _langDbFilePattern.hasMatch(p.basename(file.path)))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        final name = p.basename(file.path);
        final db = await openReadOnly(p.join('lang', name));
        if (db != null) langDbs[name.substring(0, name.length - 3)] = db;
      }
    }

    return ContentRepository._(
      contentDir,
      await openReadOnly('recipes.db'),
      await openReadOnly('sacred_islam.db'),
      await openReadOnly('kids_learn.db'),
      langDbs,
    );
  }

  Future<void> close() async {
    for (final db in [_recipes, _sacred, _kids, ..._langDbs.values]) {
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

  static const String _recipeColumns =
      'id, title, summary, cuisine, category, prep_minutes, cook_minutes, '
      'servings, difficulty, lang_code';

  /// Resolves which database serves recipes for [langCode] and whether the
  /// base stock must be filtered: an installed `recipes.<lang>` pack holds
  /// exactly one language and wins outright; otherwise the mixed-language
  /// base stock is filtered by the language's base code (Python parity:
  /// `recipes_engine.py` filters `lang_code = ?`).
  ({Database? db, bool filtered, String? filterLang}) _recipeSource(
    String? langCode,
  ) {
    if (langCode == null) {
      return (db: _recipes, filtered: false, filterLang: null);
    }
    final langDb = _langDbFor('recipes', langCode);
    if (langDb != null) {
      return (db: langDb, filtered: false, filterLang: null);
    }
    return (
      db: _recipes,
      filtered: true,
      filterLang: _normalizeLang(langCode).split('-').first,
    );
  }

  /// Recipe ids whose alias titles (`recipe_aliases`) match [query]. The
  /// base pack ships 1,150 aliases (incl. Arabic dialect names) that the
  /// app never consulted; this is the code-only lookup over them. Returns
  /// an empty list on databases without the table.
  Future<List<int>> _aliasRecipeIds(
    Database db,
    String query, {
    required bool filtered,
    String? filterLang,
    String? cuisine,
    String? category,
  }) async {
    try {
      final like = '%$query%';
      // The join variant applies whenever any recipe-side restriction
      // (language scope, cuisine, category) must hold for the alias hit.
      if (filtered || cuisine != null || category != null) {
        final conditions = <String>['a.alias_title LIKE ?'];
        final args = <Object?>[like];
        if (filtered) {
          conditions.add('r.lang_code = ?');
          args.add(filterLang);
        }
        if (cuisine != null) {
          conditions.add('r.cuisine = ?');
          args.add(cuisine);
        }
        if (category != null) {
          conditions.add('r.category = ?');
          args.add(category);
        }
        final rows = await db.rawQuery(
          'SELECT DISTINCT a.recipe_id AS id FROM recipe_aliases a '
          'JOIN recipes r ON r.id = a.recipe_id '
          'WHERE ${conditions.join(' AND ')}',
          args,
        );
        return rows.map((r) => (r['id'] as num).toInt()).toList();
      }
      final rows = await db.rawQuery(
        'SELECT DISTINCT recipe_id AS id FROM recipe_aliases '
        'WHERE alias_title LIKE ?',
        [like],
      );
      return rows.map((r) => (r['id'] as num).toInt()).toList();
    } catch (_) {
      return const [];
    }
  }

  /// One page of recipes matching [query] (empty query = whole stock,
  /// ordered by id). Search runs over the ENTIRE stock (FTS index, with a
  /// LIKE fallback); [limit]/[offset] only window the result for display.
  /// (Until 2026-12-28 this defaulted to `limit = 25` with no paging, so
  /// the list showed "25 recipes" out of ~86,970 and hits ranked below 25
  /// were unreachable.)
  ///
  /// With [langCode], results are restricted to that language: an
  /// installed language pack serves them, otherwise the base stock is
  /// filtered (`lang_code = ?`, Python parity). Alias titles from
  /// `recipe_aliases` are merged into the first page of a search.
  ///
  /// [cuisine]/[category] (change-set 7) restrict to one value of the
  /// respective stock dimension; they combine with the query and the
  /// language scope and apply to every path below (browse, FTS, LIKE
  /// fallback, alias merge) exactly as in [countRecipes].
  Future<List<RecipeSummary>> searchRecipes(
    String query, {
    String? langCode,
    String? cuisine,
    String? category,
    int limit = recipePageSize,
    int offset = 0,
  }) async {
    final source = _recipeSource(langCode);
    final db = source.db;
    if (db == null) return const [];
    final q = query.trim();
    final filter = _RecipeFilter(
      cuisine: cuisine,
      category: category,
      filtered: source.filtered,
      filterLang: source.filterLang,
    );
    if (q.isEmpty) {
      final where = filter.plainWhere;
      final rows = await db.rawQuery(
        'SELECT $_recipeColumns FROM recipes'
        '${where.isEmpty ? '' : ' WHERE $where'} '
        'ORDER BY id LIMIT ? OFFSET ?',
        [...filter.args, limit, offset],
      );
      return rows.map(RecipeSummary.fromRow).toList();
    }
    final terms = _ftsTerms(q);
    List<RecipeSummary> main;
    try {
      final rows = await db.rawQuery(
        'SELECT r.id, r.title, r.summary, r.cuisine, r.category, '
        'r.prep_minutes, r.cook_minutes, r.servings, r.difficulty, '
        'r.lang_code FROM recipes_fts '
        'JOIN recipes r ON r.id = recipes_fts.recipe_id '
        'WHERE recipes_fts MATCH ?${filter.joinedAnd} '
        'ORDER BY rank, r.id LIMIT ? OFFSET ?',
        [terms, ...filter.args, limit, offset],
      );
      main = rows.map(RecipeSummary.fromRow).toList();
    } catch (_) {
      final like = '%$q%';
      final rows = await db.rawQuery(
        'SELECT $_recipeColumns FROM recipes '
        'WHERE (title LIKE ? OR summary LIKE ? OR ingredients_json LIKE ?)'
        '${filter.plainAnd} ORDER BY id LIMIT ? OFFSET ?',
        [like, like, like, ...filter.args, limit, offset],
      );
      main = rows.map(RecipeSummary.fromRow).toList();
    }
    if (offset == 0) {
      final aliasIds = await _aliasRecipeIds(
        db,
        q,
        filtered: source.filtered,
        filterLang: source.filterLang,
        cuisine: cuisine,
        category: category,
      );
      final seen = main.map((r) => r.id).toSet();
      final missing = aliasIds.where((id) => !seen.contains(id)).toList();
      if (missing.isNotEmpty) {
        final placeholders = List.filled(missing.length, '?').join(',');
        final rows = await db.rawQuery(
          'SELECT $_recipeColumns FROM recipes WHERE id IN ($placeholders)'
          '${filter.dimensionPlainAnd} ORDER BY id',
          [...missing, ...filter.dimensionArgs],
        );
        main = [...main, ...rows.map(RecipeSummary.fromRow)];
      }
    }
    return main;
  }

  /// Total number of recipes matching [query] across the whole stock —
  /// the same search space as [searchRecipes] (including alias-only
  /// matches), never capped. [cuisine]/[category] restrict exactly as in
  /// [searchRecipes].
  Future<int> countRecipes(
    String query, {
    String? langCode,
    String? cuisine,
    String? category,
  }) async {
    final source = _recipeSource(langCode);
    final db = source.db;
    if (db == null) return 0;
    final q = query.trim();
    final filter = _RecipeFilter(
      cuisine: cuisine,
      category: category,
      filtered: source.filtered,
      filterLang: source.filterLang,
    );
    if (q.isEmpty) {
      final where = filter.plainWhere;
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM recipes'
        '${where.isEmpty ? '' : ' WHERE $where'}',
        filter.args,
      );
      return (rows.first['c'] as int?) ?? 0;
    }
    final like = '%$q%';
    var mainCount = 0;
    var ftsOk = true;
    try {
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM recipes_fts '
        'JOIN recipes r ON r.id = recipes_fts.recipe_id '
        'WHERE recipes_fts MATCH ?${filter.joinedAnd}',
        [_ftsTerms(q), ...filter.args],
      );
      mainCount = (rows.first['c'] as int?) ?? 0;
    } catch (_) {
      ftsOk = false;
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM recipes '
        'WHERE (title LIKE ? OR summary LIKE ? OR ingredients_json LIKE ?)'
        '${filter.plainAnd}',
        [like, like, like, ...filter.args],
      );
      mainCount = (rows.first['c'] as int?) ?? 0;
    }
    // Alias-only matches: alias hits whose recipe the main search missed.
    var aliasOnly = 0;
    try {
      final notIn = ftsOk
          ? 'r.id NOT IN (SELECT recipe_id FROM recipes_fts '
              'WHERE recipes_fts MATCH ?)'
          : 'r.id NOT IN (SELECT id FROM recipes '
              'WHERE title LIKE ? OR summary LIKE ? OR ingredients_json LIKE ?)';
      final args = <Object?>[
        like,
        if (ftsOk) _ftsTerms(q) else ...[like, like, like],
        ...filter.args,
      ];
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM recipe_aliases a '
        'JOIN recipes r ON r.id = a.recipe_id '
        'WHERE a.alias_title LIKE ? AND $notIn${filter.joinedAnd}',
        args,
      );
      aliasOnly = (rows.first['c'] as int?) ?? 0;
    } catch (_) {
      aliasOnly = 0;
    }
    return mainCount + aliasOnly;
  }

  /// The cuisine values present in the recipe scope for [langCode], each
  /// with its recipe count, most frequent first. Measured on the shipped
  /// stock (2026-12-29): `cuisine` is filled for 100% of the 86,970
  /// recipes with 39 distinct values — a complete filter dimension.
  /// Returns an empty list when the database lacks the column.
  Future<List<RecipeFacet>> listRecipeCuisines({String? langCode}) async {
    final source = _recipeSource(langCode);
    final db = source.db;
    if (db == null) return const [];
    try {
      final rows = source.filtered
          ? await db.rawQuery(
              'SELECT cuisine AS v, COUNT(*) AS c FROM recipes '
              'WHERE lang_code = ? AND cuisine IS NOT NULL '
              "AND TRIM(cuisine) <> '' "
              'GROUP BY cuisine ORDER BY c DESC, v ASC',
              [source.filterLang],
            )
          : await db.rawQuery(
              'SELECT cuisine AS v, COUNT(*) AS c FROM recipes '
              'WHERE cuisine IS NOT NULL '
              "AND TRIM(cuisine) <> '' "
              'GROUP BY cuisine ORDER BY c DESC, v ASC',
            );
      return rows
          .map((r) => RecipeFacet(
                value: (r['v'] as String?) ?? '',
                count: (r['c'] as num?)?.toInt() ?? 0,
              ))
          .where((f) => f.value.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// The category values present in the recipe scope for [langCode] (and
  /// [cuisine], when set), each with its recipe count, most frequent
  /// first. Measured on the shipped stock (2026-12-29): `category` is
  /// filled for only 15,440 of 86,970 recipes (17.8%) with 324 distinct
  /// source-language values (Italian corpus 99.97% filled / 13 values,
  /// Turkish 96.8% / 286 values, English 0.8% / 31 values) — the values
  /// are a source folksonomy and are shown as data, not translated.
  /// Recipes without a category simply never match a category filter.
  /// Returns an empty list when the database lacks the column.
  Future<List<RecipeFacet>> listRecipeCategories({
    String? langCode,
    String? cuisine,
  }) async {
    final source = _recipeSource(langCode);
    final db = source.db;
    if (db == null) return const [];
    try {
      final conditions = <String>[
        'category IS NOT NULL',
        "TRIM(category) <> ''",
      ];
      final args = <Object?>[];
      if (source.filtered) {
        conditions.add('lang_code = ?');
        args.add(source.filterLang);
      }
      if (cuisine != null) {
        conditions.add('cuisine = ?');
        args.add(cuisine);
      }
      final rows = await db.rawQuery(
        'SELECT category AS v, COUNT(*) AS c FROM recipes '
        'WHERE ${conditions.join(' AND ')} '
        'GROUP BY category ORDER BY c DESC, v ASC',
        args,
      );
      return rows
          .map((r) => RecipeFacet(
                value: (r['v'] as String?) ?? '',
                count: (r['c'] as num?)?.toInt() ?? 0,
              ))
          .where((f) => f.value.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<RecipeDetail?> getRecipe(int id, {String? langCode}) async {
    final source = _recipeSource(langCode);
    final db = source.db;
    if (db == null) return null;
    final rows = source.filtered
        ? await db.query(
            'recipes',
            where: 'id = ? AND lang_code = ?',
            whereArgs: [id, source.filterLang],
            limit: 1,
          )
        : await db.query('recipes', where: 'id = ?', whereArgs: [id], limit: 1);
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

  /// Whether [db]'s `quran_translations` table carries the `kind` column.
  /// The shipped base pack has it (and the Python core filters on it);
  /// older packs and test fixtures may not — the probe keeps the lookup
  /// working there instead of failing on a missing column.
  Future<bool> _translationsHaveKind(Database db) async {
    final cached = _kindColumnCache[db];
    if (cached != null) return cached;
    var has = false;
    try {
      final rows = await db.rawQuery('PRAGMA table_info(quran_translations)');
      has = rows.any((row) => row['name'] == 'kind');
    } catch (_) {
      has = false;
    }
    _kindColumnCache[db] = has;
    return has;
  }

  Future<String?> _queryTranslation(
    Database db,
    String ayahKey,
    String lang, {
    String kind = 'translation',
  }) async {
    try {
      final hasKind = await _translationsHaveKind(db);
      // Without the kind column, translation and transliteration rows
      // are indistinguishable — only plain translations may be served
      // there, never a guessed transliteration.
      if (!hasKind && kind != 'translation') return null;
      final rows = hasKind
          ? await db.query(
              'quran_translations',
              columns: ['text_translated'],
              where: 'ayah_key = ? AND lang_code = ? AND kind = ?',
              whereArgs: [ayahKey, lang, kind],
              limit: 1,
            )
          : await db.query(
              'quran_translations',
              columns: ['text_translated'],
              where: 'ayah_key = ? AND lang_code = ?',
              whereArgs: [ayahKey, lang],
              limit: 1,
            );
      if (rows.isEmpty) return null;
      final text = rows.first['text_translated'] as String?;
      return (text != null && text.isNotEmpty) ? text : null;
    } catch (_) {
      return null;
    }
  }

  /// Translation of one ayah for [langCode], or null when no translation
  /// exists at all. Lookup order (design §2.3): the installed
  /// `quran.<lang>` language pack first, then the base database — each in
  /// the chain exact code -> base language -> English. Only rows with
  /// `kind = 'translation'` count (Python parity; transliterations are a
  /// different kind and must never surface as a "translation"). The result
  /// reports the language the text is actually in, so the UI can label a
  /// foreign-language fallback instead of hiding it.
  Future<TranslationResult?> getTranslation(
    String ayahKey,
    String langCode,
  ) async {
    final requestedBase = _normalizeLang(langCode).split('-').first;
    final chain = <String>[
      ..._langChain(langCode),
      if (requestedBase != 'en') 'en',
    ];
    for (final lang in chain) {
      final langDb = _langDbFor('quran', lang);
      if (langDb != null) {
        final text = await _queryTranslation(langDb, ayahKey, lang);
        if (text != null) {
          return TranslationResult(
            text: text,
            actualLang: lang,
            isFallback: lang.split('-').first != requestedBase,
          );
        }
      }
      final db = _sacred;
      if (db != null) {
        final text = await _queryTranslation(db, ayahKey, lang);
        if (text != null) {
          return TranslationResult(
            text: text,
            actualLang: lang,
            isFallback: lang.split('-').first != requestedBase,
          );
        }
      }
    }
    return null;
  }

  /// Transliteration of one ayah for [langCode] (`kind =
  /// 'transliteration'` rows; the shipped data carries en/ru/tr), or
  /// null when none exists. Unlike [getTranslation] the chain is only
  /// exact code -> base language — NO English step: a transliteration
  /// is a language-specific rendering, and the Mushaf only offers its
  /// toggle when data exists for the chosen language
  /// ([hasTransliteration]), so a silent foreign fallback would be a
  /// lie about what the toggle promises.
  Future<TranslationResult?> getTransliteration(
    String ayahKey,
    String langCode,
  ) async {
    final requestedBase = _normalizeLang(langCode).split('-').first;
    for (final lang in _langChain(langCode)) {
      final langDb = _langDbFor('quran', lang);
      if (langDb != null) {
        final text = await _queryTranslation(
          langDb,
          ayahKey,
          lang,
          kind: 'transliteration',
        );
        if (text != null) {
          return TranslationResult(
            text: text,
            actualLang: lang,
            isFallback: lang.split('-').first != requestedBase,
          );
        }
      }
      final db = _sacred;
      if (db != null) {
        final text = await _queryTranslation(
          db,
          ayahKey,
          lang,
          kind: 'transliteration',
        );
        if (text != null) {
          return TranslationResult(
            text: text,
            actualLang: lang,
            isFallback: lang.split('-').first != requestedBase,
          );
        }
      }
    }
    return null;
  }

  /// Whether any transliteration data exists for [langCode] (chain:
  /// exact code -> base language) in an installed `quran.<lang>` pack
  /// or the base database. The Mushaf renders its transliteration
  /// toggle only when this is true — no dead switch for languages
  /// without data.
  Future<bool> hasTransliteration(String langCode) async {
    Future<bool> probe(Database? db, String lang) async {
      if (db == null) return false;
      try {
        if (!await _translationsHaveKind(db)) return false;
        final rows = await db.rawQuery(
          'SELECT 1 AS x FROM quran_translations '
          'WHERE lang_code = ? AND kind = ? LIMIT 1',
          [lang, 'transliteration'],
        );
        return rows.isNotEmpty;
      } catch (_) {
        return false;
      }
    }

    for (final lang in _langChain(langCode)) {
      if (await probe(_langDbFor('quran', lang), lang)) return true;
      if (await probe(_sacred, lang)) return true;
    }
    return false;
  }

  // --- language coverage probes (Phase 1) --------------------------------
  //
  // The language pickers show per-language coverage badges (UI / Quran /
  // Adhkar / Kids / Recipes). These probes are the ONLY source for the
  // Quran/Adhkar/Recipes badges: they report what the device's databases
  // actually contain — never the English-fallback chain of
  // [getTranslation] and never a hardcoded list that could drift from
  // the data.

  /// Languages (normalized codes) that carry at least one real Quran
  /// translation — a `kind = 'translation'` row with non-empty text —
  /// in the base database or in any installed `quran.<lang>` pack.
  /// Transliteration rows never count: they are a different kind.
  Future<Set<String>> quranTranslationLanguages() async {
    final found = <String>{};
    Future<void> collect(Database? db) async {
      if (db == null) return;
      try {
        final hasKind = await _translationsHaveKind(db);
        final rows = await db.rawQuery(
          hasKind
              ? "SELECT DISTINCT lang_code FROM quran_translations "
                  "WHERE kind = 'translation' AND text_translated IS NOT NULL "
                  "AND text_translated != ''"
              : 'SELECT DISTINCT lang_code FROM quran_translations '
                  "WHERE text_translated IS NOT NULL AND text_translated != ''",
        );
        for (final row in rows) {
          final code = row['lang_code'] as String?;
          if (code != null && code.isNotEmpty) {
            found.add(_normalizeLang(code));
          }
        }
      } catch (_) {
        // Table missing in this database: nothing to collect.
      }
    }

    await collect(_sacred);
    for (final entry in _langDbs.entries) {
      if (entry.key.startsWith('quran.')) await collect(entry.value);
    }
    return found;
  }

  /// Languages (normalized codes) that carry at least one real Adhkar
  /// translation: a non-empty value in a base item's `translations_json`
  /// (the shipped base carries only null entries there) or a non-empty
  /// row in an installed `adhkar.<lang>` pack.
  Future<Set<String>> adhkarTranslationLanguages() async {
    final found = <String>{};
    final db = _sacred;
    if (db != null) {
      try {
        final rows = await db.rawQuery(
          'SELECT translations_json FROM adhkar_items',
        );
        for (final row in rows) {
          final raw = row['translations_json'] as String?;
          if (raw == null || raw.isEmpty) continue;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is Map) {
              decoded.forEach((key, value) {
                if (value is String && value.trim().isNotEmpty) {
                  found.add(_normalizeLang(key.toString()));
                }
              });
            }
          } catch (_) {
            // One malformed row must not hide the rest of the stock.
          }
        }
      } catch (_) {
        // Table missing: nothing to collect.
      }
    }
    for (final entry in _langDbs.entries) {
      if (!entry.key.startsWith('adhkar.')) continue;
      try {
        final rows = await entry.value.rawQuery(
          'SELECT DISTINCT lang_code FROM adhkar_translations '
          "WHERE text IS NOT NULL AND text != ''",
        );
        for (final row in rows) {
          final code = row['lang_code'] as String?;
          if (code != null && code.isNotEmpty) {
            found.add(_normalizeLang(code));
          }
        }
      } catch (_) {
        // Pack without the translations table: nothing to collect.
      }
    }
    return found;
  }

  /// Languages (normalized codes) the recipe corpus actually contains:
  /// the base stock's `lang_code` values plus every installed
  /// `recipes.<lang>` pack's rows.
  Future<Set<String>> recipeLanguages() async {
    final found = <String>{};
    Future<void> collect(Database? db) async {
      if (db == null) return;
      try {
        final rows = await db.rawQuery(
          'SELECT DISTINCT lang_code FROM recipes',
        );
        for (final row in rows) {
          final code = row['lang_code'] as String?;
          if (code != null && code.isNotEmpty) {
            found.add(_normalizeLang(code));
          }
        }
      } catch (_) {
        // Table missing in this database: nothing to collect.
      }
    }

    await collect(_recipes);
    for (final entry in _langDbs.entries) {
      if (entry.key.startsWith('recipes.')) await collect(entry.value);
    }
    return found;
  }

  /// The adhkar categories in display order. Column-defensive like the
  /// translation kind probe: the shipped table carries `title_ar` and
  /// `titles_json`, older fixtures only `id`/`slug` — the probe selects
  /// what exists instead of failing on a missing column.
  Future<List<AdhkarCategory>> listAdhkarCategories() async {
    final db = _sacred;
    if (db == null) return const [];
    var columns = 'id, slug';
    try {
      final info = await db.rawQuery('PRAGMA table_info(adhkar_categories)');
      final names = info.map((row) => row['name'] as String?).toSet();
      columns = [
        'id',
        'slug',
        if (names.contains('title_ar')) 'title_ar',
        if (names.contains('titles_json')) 'titles_json',
        if (names.contains('sort_order')) 'sort_order',
      ].join(', ');
    } catch (_) {
      // Probe failed: fall back to the minimal column set.
    }
    try {
      final rows = await db.rawQuery(
        'SELECT $columns FROM adhkar_categories '
        'ORDER BY sort_order ASC, id ASC',
      );
      return rows.map(AdhkarCategory.fromRow).toList();
    } catch (_) {
      try {
        final rows = await db.query('adhkar_categories', orderBy: 'id ASC');
        return rows.map(AdhkarCategory.fromRow).toList();
      } catch (_) {
        return const [];
      }
    }
  }

  /// Adhkar items ordered by category, then by the item's sort order.
  /// [limit] windows the result (null = the whole stock — the Adhkar
  /// screen shows all 267, a display cap would hide content);
  /// [categorySlug] restricts to one category. With [langCode],
  /// translations from an installed `adhkar.<lang>` pack are overlaid
  /// (see below).
  Future<List<AdhkarItem>> listAdhkar({
    int? limit = 50,
    String? langCode,
    String? categorySlug,
  }) async {
    final db = _sacred;
    if (db == null) return const [];
    List<AdhkarItem> items;
    try {
      final sql = StringBuffer(
        'SELECT a.*, c.slug AS category_slug FROM adhkar_items a '
        'LEFT JOIN adhkar_categories c ON c.id = a.category_id ',
      );
      final args = <Object?>[];
      if (categorySlug != null) {
        sql.write('WHERE c.slug = ? ');
        args.add(categorySlug);
      }
      sql.write('ORDER BY a.category_id ASC, a.sort_order ASC');
      if (limit != null) {
        sql.write(' LIMIT ?');
        args.add(limit);
      }
      final rows = await db.rawQuery(sql.toString(), args);
      items = rows.map(AdhkarItem.fromRow).toList();
    } catch (_) {
      final rows = await db.query('adhkar_items', limit: limit);
      items = rows.map(AdhkarItem.fromRow).toList();
    }
    // Overlay translations from an installed `adhkar.<lang>` pack: the
    // base rows ship an empty translations map, the pack fills it per
    // item id (join in the app layer, the base stays read-only).
    if (langCode != null && items.isNotEmpty) {
      final langDb = _langDbFor('adhkar', langCode);
      if (langDb != null) {
        try {
          final rows = await langDb.query('adhkar_translations');
          final byItem = <int, String>{
            for (final row in rows)
              if (row['text'] is String && (row['text'] as String).isNotEmpty)
                (row['item_id'] as num).toInt(): row['text'] as String,
          };
          final lang = _normalizeLang(langCode);
          items = [
            for (final item in items)
              if (byItem.containsKey(item.id))
                AdhkarItem(
                  id: item.id,
                  textAr: item.textAr,
                  transliteration: item.transliteration,
                  translations: {...item.translations, lang: byItem[item.id]},
                  referenceSource: item.referenceSource,
                  repeatCount: item.repeatCount,
                  categorySlug: item.categorySlug,
                  audioRelPath: item.audioRelPath,
                )
              else
                item,
          ];
        } catch (_) {
          // Pack without the translations table: base items stand.
        }
      }
    }
    return items;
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

  /// The kids database serving [langCode]: an installed `kids.<lang>`
  /// pack (complete rows for that language) wins over the base database.
  Database? _kidsDbFor(String langCode) =>
      _langDbFor('kids', langCode) ?? _kids;

  Future<List<KidsWord>> searchKidsWords(
    String langCode, {
    String? category,
    int limit = 40,
  }) async {
    final db = _kidsDbFor(langCode);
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
    final db = _kidsDbFor(langCode);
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
    final db = _kidsDbFor(langCode);
    if (db == null) return const [];
    final rows = await db.rawQuery(
      'SELECT DISTINCT category FROM kids_vocabulary WHERE lang_code = ? ORDER BY category',
      [langCode],
    );
    return rows.map((r) => (r['category'] as String?) ?? '').where((e) => e.isNotEmpty).toList();
  }

  /// All languages the kids vocabulary actually exists in — read from the
  /// databases (`SELECT DISTINCT lang_code` over the base DB and every
  /// installed `kids.<lang>` pack), never a hardcoded candidate list
  /// (Stufe 0, Fix 4: the old 8-language list silently served German to
  /// e.g. Persian users although 60 Persian words were in the DB).
  /// Ordering: [preferredLang]'s chain first, then alphabetical.
  Future<List<String>> availableKidsLanguages({String? preferredLang}) =>
      _availableKidsLanguages('kids_vocabulary', preferredLang);

  /// Same as [availableKidsLanguages], for the alphabet table.
  Future<List<String>> availableKidsAlphabetLanguages({String? preferredLang}) =>
      _availableKidsLanguages('kids_alphabet', preferredLang);

  Future<List<String>> _availableKidsLanguages(
    String table,
    String? preferredLang,
  ) async {
    final found = <String>{};
    Future<void> collect(Database? db) async {
      if (db == null) return;
      try {
        final rows = await db.rawQuery(
          'SELECT DISTINCT lang_code FROM $table',
        );
        for (final row in rows) {
          final code = row['lang_code'] as String?;
          if (code != null && code.isNotEmpty) found.add(code);
        }
      } catch (_) {
        // Table missing in this database: nothing to collect.
      }
    }

    await collect(_kids);
    for (final entry in _langDbs.entries) {
      if (entry.key.startsWith('kids.')) await collect(entry.value);
    }
    final sorted = found.toList()..sort();
    if (preferredLang == null) return sorted;
    final head = _langChain(preferredLang)
        .where(sorted.contains)
        .toList();
    return [...head, for (final code in sorted) if (!head.contains(code)) code];
  }
}
