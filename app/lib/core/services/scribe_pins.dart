/// Impulse-pin persistence for the scribe board (`scribe_pins` table,
/// schema v3), ported from the Python reference
/// `modules/live_scribe_board.py` (`pin_text`, `pin_aya`, `pins`,
/// `unpin`, `daily_impulse`, `export_to_diary`).
///
/// App extension over Python: pins carry a persisted `sort_order`
/// (Python orders by `id` only) so the board supports manual
/// reordering via [reorder]; [pins] therefore orders by
/// `sort_order ASC, id DESC`.
///
/// Phase-4 alignment contract with the Python board (which returns
/// `ORDER BY id DESC`, newest first): as long as the user never
/// reorders, the visible order is EXACTLY Python's — every insert
/// takes `sort_order = MIN(sort_order) - 1`, so a new pin always
/// sorts before all existing ones (newest first), tie-broken by
/// `id DESC`. A manual [reorder] renumbers the given pins 0..n-1;
/// pins created afterwards still land on top (Python-consistent)
/// without disturbing the manual order of the rest.
///
/// Python quirks kept visible:
/// - `pin_aya` in Python STORES `source` as `"<surah>:<ayah>\naya"`
///   (a literal newline + "aya" suffix in the INSERT) while RETURNING
///   the clean `"<surah>:<ayah>"`. This port stores the clean value.
/// - The board-default design in Python is the session's current
///   design, which starts as `editorial_clean` (`self._design`);
///   `quran_calligraphy` is only the default for kind `aya`.
library;

import 'package:sqflite/sqflite.dart';

import 'diary_service.dart';

/// Python `RENDER_MODES`.
const List<String> scribeRenderModes = ['handwriting', 'computer_design'];

/// Python `DESIGN_PRESETS`.
const List<String> scribeDesignPresets = [
  'editorial_clean',
  'quran_calligraphy',
  'focus_minimal',
  'warm_daily',
  'calm_night',
  'poster_quote',
];

/// Python `PIN_MAX`: upper clamp for [ScribePinsService.pins].
const int scribePinMax = 12;

/// Python pin content cap (`len(content) > 4000` raises).
const int scribePinContentMax = 4000;

/// Python board-default design (`self._design` initial value).
const String scribeBoardDefaultDesign = 'editorial_clean';

/// Default design for aya pins (Python `pin_text`/`pin_aya`).
const String scribeAyaDesign = 'quran_calligraphy';

/// Default render mode (Python `MODE_HANDWRITING`).
const String scribeDefaultMode = 'handwriting';

/// RTL base languages (Python `i18n` rtl list: ar, he, fa, ur).
const Set<String> _rtlBaseLangs = {'ar', 'he', 'fa', 'ur'};

/// Text direction for a language tag (Python `_dir_of` / `_is_rtl`).
String scribeTextDirOf(String lang) {
  final base = lang.trim().toLowerCase().split('-').first.split('_').first;
  return _rtlBaseLangs.contains(base) ? 'rtl' : 'ltr';
}

/// One row of `scribe_pins`.
class ScribePin {
  const ScribePin({
    required this.id,
    required this.content,
    required this.subContent,
    required this.textDir,
    required this.subTextDir,
    required this.kind,
    required this.mode,
    required this.design,
    required this.source,
    required this.displayDim,
    required this.createdAt,
    required this.sortOrder,
  });

  factory ScribePin.fromRow(Map<String, Object?> row) => ScribePin(
        id: (row['id'] as num).toInt(),
        content: (row['content'] as String?) ?? '',
        subContent: row['sub_content'] as String?,
        textDir: (row['text_dir'] as String?) ?? 'ltr',
        subTextDir: row['sub_text_dir'] as String?,
        kind: (row['kind'] as String?) ?? 'text',
        mode: (row['mode'] as String?) ?? scribeDefaultMode,
        design: (row['design'] as String?) ?? scribeAyaDesign,
        source: (row['source'] as String?) ?? '',
        displayDim: ((row['display_dim'] as num?)?.toInt() ?? 0) != 0,
        createdAt: (row['created_at'] as String?) ?? '',
        sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
      );

  final int id;
  final String content;
  final String? subContent;
  final String textDir;
  final String? subTextDir;
  final String kind;
  final String mode;
  final String design;
  final String source;
  final bool displayDim;
  final String createdAt;
  final int sortOrder;

  ScribePin copyWith({bool? displayDim}) => ScribePin(
        id: id,
        content: content,
        subContent: subContent,
        textDir: textDir,
        subTextDir: subTextDir,
        kind: kind,
        mode: mode,
        design: design,
        source: source,
        displayDim: displayDim ?? this.displayDim,
        createdAt: createdAt,
        sortOrder: sortOrder,
      );
}

/// Injected aya lookup for [ScribePinsService.pinAya] and
/// [ScribePinsService.dailyImpulse]: returns the aya text plus an
/// optional translation for (`surah`, `ayah`, `translationLang`), or
/// `null` when the sacred content is unavailable / the aya is missing
/// (Python: `self.sacred is None` / lookup failure).
typedef AyaLookup = Future<({String text, String? translation})?> Function(
  int surah,
  int ayah,
  String translationLang,
);

/// Result of [ScribePinsService.pinAya] (Python returns a dict with
/// `ok`/`reason` instead of raising when sacred content is missing).
class PinAyaResult {
  const PinAyaResult({required this.ok, this.reason, this.pin});

  final bool ok;

  /// `'sacred_missing'` when the lookup returned nothing.
  final String? reason;
  final ScribePin? pin;
}

/// Result of [ScribePinsService.dailyImpulse]: the created pin plus
/// which path produced it (`usedAya` true = aya rotation, false =
/// advice/tasks fallback).
class DailyImpulseResult {
  const DailyImpulseResult({
    required this.pin,
    required this.usedAya,
    required this.text,
  });

  final ScribePin pin;
  final bool usedAya;
  final String text;
}

/// Result of [exportBoardTextToDiary] (Python `export_to_diary` dict).
class ScribeExportResult {
  const ScribeExportResult({required this.ok, this.reason, this.entryId});

  final bool ok;

  /// `'empty_board'` when the board text was blank.
  final String? reason;
  final int? entryId;
}

/// CRUD + daily-impulse logic over the `scribe_pins` table.
class ScribePinsService {
  ScribePinsService(this._db);

  final Database _db;

  static const List<String> _columns = [
    'id',
    'content',
    'sub_content',
    'text_dir',
    'sub_text_dir',
    'kind',
    'mode',
    'design',
    'source',
    'display_dim',
    'created_at',
    'sort_order',
  ];

  static const Set<String> _kinds = {'text', 'quote', 'advice', 'aya'};

  /// Daily aya rotation pool (Python `daily_impulse`: Al-Ikhlas 112:1-3).
  static const List<(int, int)> impulseAyaPool = [(112, 1), (112, 2), (112, 3)];

  static String _utcNowIso() {
    final now = DateTime.now().toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-'
        '${two(now.day)}T${two(now.hour)}:${two(now.minute)}:'
        '${two(now.second)}Z';
  }

  /// The `sort_order` for a newly inserted pin: one below the
  /// current minimum (0 on an empty board), so the newest pin always
  /// heads the board — the alignment contract in the library doc.
  Future<int> _nextSortOrder() async {
    final rows = await _db.rawQuery(
      'SELECT MIN(sort_order) AS m FROM scribe_pins',
    );
    final min = (rows.first['m'] as num?)?.toInt();
    return min == null ? 0 : min - 1;
  }

  Future<ScribePin> _getById(int id) async {
    final rows = await _db.query(
      'scribe_pins',
      columns: _columns,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return ScribePin.fromRow(rows.first);
  }

  /// Pin written text / advice / quote as a calm impulse card
  /// (Python `pin_text`).
  ///
  /// Validation mirrors Python: trimmed content must be non-empty and
  /// at most [scribePinContentMax] chars; kind/mode/design must be in
  /// the Python constant sets — violations throw [ArgumentError]
  /// (Python `ValueError`).
  Future<ScribePin> pinText({
    required String content,
    String kind = 'text',
    String? mode,
    String? design,
    bool displayDim = false,
    String lang = 'en',
    String source = 'board',
  }) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty || trimmed.runes.length > scribePinContentMax) {
      throw ArgumentError(
          'pin content must be a non-empty string (max $scribePinContentMax)');
    }
    final kindN = kind.trim().toLowerCase();
    if (!_kinds.contains(kindN)) {
      throw ArgumentError('kind must be text|quote|advice|aya');
    }
    final modeN = mode ?? scribeDefaultMode;
    if (!scribeRenderModes.contains(modeN)) {
      throw ArgumentError('mode must be handwriting|computer_design');
    }
    final designN = design ??
        (kindN == 'aya' ? scribeAyaDesign : scribeBoardDefaultDesign);
    if (!scribeDesignPresets.contains(designN)) {
      throw ArgumentError('design must be one of $scribeDesignPresets');
    }
    final id = await _db.insert('scribe_pins', {
      'content': trimmed,
      'sub_content': null,
      'text_dir': scribeTextDirOf(lang),
      'sub_text_dir': null,
      'kind': kindN,
      'mode': modeN,
      'design': designN,
      'source': source,
      'display_dim': displayDim ? 1 : 0,
      'created_at': _utcNowIso(),
      'sort_order': await _nextSortOrder(),
    });
    return _getById(id);
  }

  /// Pin ONE Quran aya as a bilingual impulse card (Python `pin_aya`):
  /// uthmani RTL text + optional translation with its own direction.
  ///
  /// When [lookup] returns null the result is
  /// `ok=false, reason='sacred_missing'` and nothing is inserted
  /// (Python returns the same dict instead of raising).
  Future<PinAyaResult> pinAya({
    required int surah,
    required int ayah,
    required AyaLookup lookup,
    String translationLang = 'de',
    bool withTranslation = true,
    String mode = scribeDefaultMode,
    String design = scribeAyaDesign,
    bool displayDim = false,
  }) async {
    if (!scribeRenderModes.contains(mode)) {
      throw ArgumentError('mode must be handwriting|computer_design');
    }
    if (!scribeDesignPresets.contains(design)) {
      throw ArgumentError('design must be one of $scribeDesignPresets');
    }
    final found = await lookup(surah, ayah, translationLang);
    if (found == null || found.text.trim().isEmpty) {
      return const PinAyaResult(ok: false, reason: 'sacred_missing');
    }
    final sub = withTranslation ? found.translation : null;
    final id = await _db.insert('scribe_pins', {
      'content': found.text,
      'sub_content': sub,
      'text_dir': 'rtl',
      'sub_text_dir': sub == null ? null : scribeTextDirOf(translationLang),
      'kind': 'aya',
      'mode': mode,
      'design': design,
      // Python stores "<surah>:<ayah>\naya" (INSERT quirk) but returns
      // the clean "<surah>:<ayah>"; the clean value is stored here.
      'source': '$surah:$ayah',
      'display_dim': displayDim ? 1 : 0,
      'created_at': _utcNowIso(),
      'sort_order': await _nextSortOrder(),
    });
    return PinAyaResult(ok: true, pin: await _getById(id));
  }

  /// The pinned impulse cards (Python `pins`): [limit] clamped to
  /// 1..[scribePinMax], ordered by `sort_order ASC, id DESC`.
  Future<List<ScribePin>> pins({int limit = scribePinMax}) async {
    final clamped = limit < 1 ? 1 : (limit > scribePinMax ? scribePinMax : limit);
    final rows = await _db.query(
      'scribe_pins',
      columns: _columns,
      orderBy: 'sort_order ASC, id DESC',
      limit: clamped,
    );
    return [for (final row in rows) ScribePin.fromRow(row)];
  }

  /// Remove one pin (Python `unpin`); true when a row was deleted.
  Future<bool> unpin(int id) async {
    final deleted = await _db.delete(
      'scribe_pins',
      where: 'id = ?',
      whereArgs: [id],
    );
    return deleted > 0;
  }

  /// Persist a manual order: `sort_order` = index in [orderedIds],
  /// written in one transaction.
  Future<void> reorder(List<int> orderedIds) async {
    await _db.transaction((txn) async {
      for (var i = 0; i < orderedIds.length; i++) {
        await txn.update(
          'scribe_pins',
          {'sort_order': i},
          where: 'id = ?',
          whereArgs: [orderedIds[i]],
        );
      }
    });
  }

  /// Toggle the calm standbild dim flag of one pin; true on update.
  Future<bool> updateDisplayDim(int id, bool dim) async {
    final updated = await _db.update(
      'scribe_pins',
      {'display_dim': dim ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
    return updated > 0;
  }

  /// A gentle day-start impulse pinned as a calm card (Python
  /// `daily_impulse`): with kind `'aya'` and a working [ayaLookup],
  /// the text is the aya of the day from the Al-Ikhlas pool
  /// (112:1-3, rotated by [dayOfYear] % 3); otherwise the localized
  /// [impulseDefaultText] plus up to three open task titles joined
  /// with `' | '`. The pin is always created with `displayDim: true`.
  Future<DailyImpulseResult> dailyImpulse({
    required String lang,
    String kind = 'advice',
    required String impulseDefaultText,
    required List<String> openTaskTitles,
    AyaLookup? ayaLookup,
    int? dayOfYear,
  }) async {
    String? ayaText;
    if (kind == 'aya' && ayaLookup != null) {
      final now = DateTime.now();
      final doy = dayOfYear ??
          now.difference(DateTime(now.year, 1, 1)).inDays + 1;
      final (surah, ayah) = impulseAyaPool[doy % impulseAyaPool.length];
      try {
        final found = await ayaLookup(surah, ayah, lang);
        if (found != null && found.text.trim().isNotEmpty) {
          ayaText = found.text;
        }
      } catch (_) {
        ayaText = null; // Python swallows lookup errors -> advice path.
      }
    }
    if (ayaText != null) {
      final pin = await pinText(
        content: ayaText,
        kind: 'aya',
        mode: scribeDefaultMode,
        design: scribeAyaDesign,
        displayDim: true,
        lang: lang,
      );
      return DailyImpulseResult(pin: pin, usedAya: true, text: ayaText);
    }
    final tasks = openTaskTitles.take(3).toList();
    final text =
        impulseDefaultText + (tasks.isEmpty ? '' : ' ${tasks.join(' | ')}');
    final pin = await pinText(
      content: text,
      kind: 'advice',
      displayDim: true,
      lang: lang,
    );
    return DailyImpulseResult(pin: pin, usedAya: false, text: text);
  }
}

/// Send the current board text to the diary (Python `export_to_diary`).
///
/// Blank text returns `ok=false, reason='empty_board'` without touching
/// the diary; otherwise the text (truncated to 4000 chars, Python
/// `text[:4000]`) is stored via [DiaryService.addEntry] with
/// `sourceType: 'keyboard'`, which also creates the entry's embedding.
Future<ScribeExportResult> exportBoardTextToDiary({
  required DiaryService diary,
  required String text,
  required String lang,
  required String textDir,
}) async {
  if (text.trim().isEmpty) {
    return const ScribeExportResult(ok: false, reason: 'empty_board');
  }
  final truncated = text.runes.length > scribePinContentMax
      ? String.fromCharCodes(text.runes.take(scribePinContentMax))
      : text;
  final result = await diary.addEntry(
    langCode: lang,
    textDir: textDir,
    content: truncated,
    sourceType: 'keyboard',
  );
  return ScribeExportResult(ok: true, entryId: result.id);
}
