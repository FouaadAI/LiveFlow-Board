import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../db/app_database.dart';

/// One dictation quick note (`quick_notes` row).
class QuickNote {
  const QuickNote({
    required this.id,
    required this.text,
    required this.langCode,
    required this.readCount,
    required this.createdAt,
    required this.updatedAt,
  });

  factory QuickNote.fromRow(Map<String, Object?> row) => QuickNote(
        id: (row['id'] as num).toInt(),
        text: (row['text'] as String?) ?? '',
        langCode: (row['lang_code'] as String?) ?? 'en',
        readCount: (row['read_count'] as num?)?.toInt() ?? 0,
        createdAt: (row['created_at'] as String?) ?? '',
        updatedAt: (row['updated_at'] as String?) ?? '',
      );

  final int id;
  final String text;
  final String langCode;

  /// The core's read-aloud counter (Vorlese-Zähler): how often this
  /// note was read aloud through the notes screen.
  final int readCount;
  final String createdAt;
  final String updatedAt;
}

/// Currency factors for the offline calculator: units per 1 EUR
/// (EUR pivot), for the core's ten currencies.
///
/// The factors are USER data (Python: "manuelle Währungsfaktoren"):
/// the user can edit and save them by hand, and [seed] carries
/// plausible starting values so the converter works before the first
/// edit. Phase 4 adds ONE optional, explicitly user-triggered refresh:
/// on tap, the app fetches the ECB's DAILY REFERENCE rates (keyless,
/// EUR-based — the same pivot) and stores them as user data stamped
/// with their date and source ([source] = 'ecb'). Nothing is fetched
/// automatically, and neither the seed nor a refresh is ever presented
/// as live trading rates: the UI labels the source and the date, and
/// "reference rates, not live rates" is the standing wording.
/// The Python module's own default table is not part of this
/// repository, so the seed values are the port's documented stand-ins,
/// not a transcription.
class CurrencyRates {
  const CurrencyRates({required this.perEur, this.updatedAt, this.source = 'seed'});

  /// Where the current factors came from: 'seed' (built-in defaults),
  /// 'manual' (typed in by the user) or 'ecb' (ECB daily reference
  /// rates, fetched on the user's explicit tap).
  final String source;

  /// The ten currencies of the core module, EUR first (the pivot).
  static const List<String> currencies = [
    'EUR',
    'USD',
    'GBP',
    'CHF',
    'TRY',
    'AED',
    'SAR',
    'EGP',
    'JPY',
    'CNY',
  ];

  /// Seed factors (units per 1 EUR). Editable user data, NOT live
  /// rates — see the class doc.
  static const Map<String, double> seedPerEur = {
    'EUR': 1.0,
    'USD': 1.04,
    'GBP': 0.83,
    'CHF': 0.93,
    'TRY': 43.5,
    'AED': 3.82,
    'SAR': 3.90,
    'EGP': 52.5,
    'JPY': 162.0,
    'CNY': 7.55,
  };

  static const CurrencyRates seed = CurrencyRates(perEur: seedPerEur);

  /// Units per 1 EUR, keyed by ISO code; always complete for
  /// [currencies] (missing entries fall back to the seed on load).
  final Map<String, double> perEur;

  /// When the user last saved these factors; null for the seed.
  final DateTime? updatedAt;

  bool get isSeed => updatedAt == null;

  double rateFor(String code) =>
      perEur[code.toUpperCase()] ?? seedPerEur[code.toUpperCase()] ?? 1.0;

  /// EUR-pivot conversion: amount -> EUR -> target.
  double convert(double amount, String from, String to) {
    final fromRate = rateFor(from);
    final toRate = rateFor(to);
    if (fromRate <= 0 || toRate <= 0) return double.nan;
    return amount / fromRate * toRate;
  }

  CurrencyRates withRates(
    Map<String, double> rates, {
    DateTime? at,
    String source = 'manual',
  }) {
    return CurrencyRates(
      perEur: {
        for (final code in currencies)
          code: rates[code] ?? seedPerEur[code]!,
      },
      updatedAt: at ?? DateTime.now().toUtc(),
      source: source,
    );
  }

  String toJson() => jsonEncode({
        'rates': {for (final code in currencies) code: rateFor(code)},
        'updated_at': updatedAt?.toUtc().toIso8601String(),
        'source': source,
      });

  /// Parses a stored document; any corruption or missing currency
  /// degrades to the seed for that currency, never to a crash.
  static CurrencyRates fromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return seed;
      final rawRates = decoded['rates'];
      if (rawRates is! Map) return seed;
      final rates = <String, double>{};
      for (final code in currencies) {
        final value = rawRates[code];
        rates[code] = value is num && value > 0
            ? value.toDouble()
            : seedPerEur[code]!;
      }
      final rawAt = decoded['updated_at'];
      final updatedAt = rawAt is String ? DateTime.tryParse(rawAt) : null;
      final rawSource = decoded['source'];
      return CurrencyRates(
        perEur: rates,
        updatedAt: updatedAt,
        // Documents written before the source field existed: dated
        // rates were the user's own manual saves.
        source: rawSource == 'ecb' || rawSource == 'manual'
            ? rawSource as String
            : (updatedAt == null ? 'seed' : 'manual'),
      );
    } catch (_) {
      return seed;
    }
  }
}

/// What the calculator understood an input to be.
enum CalcKind { arithmetic, percent, unitConversion, currencyConversion }

/// One evaluated calculator input.
class CalcResult {
  const CalcResult({
    required this.kind,
    required this.value,
    this.inputAmount,
    this.fromUnit,
    this.toUnit,
    this.percent,
  });

  final CalcKind kind;

  /// The numeric answer: the expression value, the percentage amount,
  /// or the converted amount.
  final double value;

  /// The parsed input amount (conversions and percent only).
  final double? inputAmount;

  /// Canonical unit/currency code of the input and the result
  /// (conversions only): `g`, `ml`, `cup`, `tbsp`, `tsp`, `kg`, `l`,
  /// or an ISO currency code.
  final String? fromUnit;
  final String? toUnit;

  /// The percentage for [CalcKind.percent].
  final double? percent;
}

/// The offline calculator of `quick_notes_calc`: cooking-unit
/// conversions, percentage-of, manual-factor currency conversion
/// (EUR pivot) and plain arithmetic — all from one parsed text input,
/// exactly the core's `/api/calc` shape ("200 g in Tassen").
///
/// Unit model (the standard kitchen measures): cup = 240 ml,
/// tablespoon (EL) = 15 ml, teaspoon (TL) = 5 ml; mass in grams,
/// volume in millilitres. Mass<->volume crosses at a density of
/// 1 g/ml (water) — the documented bridge of this port; the Python
/// module's internal table is not part of this repository.
abstract final class CalcEngine {
  /// Canonical unit -> (dimension, factor to the dimension's base).
  /// Bases: mass = gram, volume = millilitre.
  static const Map<String, (String, double)> _units = {
    'g': ('mass', 1),
    'kg': ('mass', 1000),
    'mg': ('mass', 0.001),
    'ml': ('volume', 1),
    'l': ('volume', 1000),
    'cup': ('volume', 240),
    'tbsp': ('volume', 15),
    'tsp': ('volume', 5),
  };

  /// Unit words the parser accepts (de/en, the core's calc languages)
  /// -> canonical unit.
  static const Map<String, String> _unitAliases = {
    'g': 'g', 'gramm': 'g', 'gram': 'g', 'grams': 'g', 'gramme': 'g',
    'kg': 'kg', 'kilo': 'kg', 'kilogramm': 'kg', 'kilogram': 'kg',
    'kilograms': 'kg',
    'mg': 'mg', 'milligramm': 'mg', 'milligram': 'mg',
    'ml': 'ml', 'milliliter': 'ml', 'millilitre': 'ml', 'milliliters': 'ml',
    'l': 'l', 'liter': 'l', 'litre': 'l', 'liters': 'l', 'litres': 'l',
    'tasse': 'cup', 'tassen': 'cup', 'cup': 'cup', 'cups': 'cup',
    'el': 'tbsp', 'esslöffel': 'tbsp', 'essloeffel': 'tbsp',
    'tbsp': 'tbsp', 'tablespoon': 'tbsp', 'tablespoons': 'tbsp',
    'tl': 'tsp', 'teelöffel': 'tsp', 'teeloeffel': 'tsp',
    'tsp': 'tsp', 'teaspoon': 'tsp', 'teaspoons': 'tsp',
  };

  /// Currency words/symbols -> ISO code.
  static const Map<String, String> _currencyAliases = {
    'eur': 'EUR', 'euro': 'EUR', 'euros': 'EUR', '€': 'EUR',
    'usd': 'USD', 'dollar': 'USD', 'dollars': 'USD', '\$': 'USD',
    'gbp': 'GBP', 'pound': 'GBP', 'pounds': 'GBP', 'pfund': 'GBP', '£': 'GBP',
    'chf': 'CHF', 'franken': 'CHF', 'franc': 'CHF', 'francs': 'CHF',
    'try': 'TRY', 'lira': 'TRY', 'lire': 'TRY', '₺': 'TRY',
    'aed': 'AED', 'dirham': 'AED', 'dirhams': 'AED',
    'sar': 'SAR', 'riyal': 'SAR', 'riyals': 'SAR',
    'egp': 'EGP',
    'jpy': 'JPY', 'yen': 'JPY', '¥': 'JPY',
    'cny': 'CNY', 'yuan': 'CNY',
  };

  static final RegExp _numberPattern = RegExp(r'\d+(?:[.,]\d+)?');

  /// Decimal commas between digits become dots ("2,5" -> "2.5"); the
  /// rest of the input is matched case-insensitively.
  static String _normalize(String input) {
    var text = input.trim().toLowerCase();
    text = text.replaceAllMapped(
      RegExp(r'(\d),(\d)'),
      (match) => '${match.group(1)}.${match.group(2)}',
    );
    return text
        .replaceAll('×', '*')
        .replaceAll('÷', '/')
        .replaceAll('−', '-')
        .replaceAll(RegExp(r'[?؟]\s*$'), '')
        .trim();
  }

  /// Evaluates [input]; null when the input matches none of the four
  /// forms (the UI says so honestly instead of guessing).
  static CalcResult? evaluate(String input, {required CurrencyRates rates}) {
    final text = _normalize(input);
    if (text.isEmpty) return null;
    return _currencyConversion(text, rates) ??
        _unitConversion(text) ??
        _percentOf(text) ??
        _arithmetic(text);
  }

  static CalcResult? _conversionMatch(
    String text,
    Map<String, String> aliases,
    Set<String> canonical,
  ) {
    // "<amount> <from> in/to <to>" — the separator words of the core
    // forms (de "in", en "in"/"to", ar "إلى").
    final match = RegExp(
      r'^(\d+(?:\.\d+)?)\s*([^\s\d]+)\s+(?:in|to|إلى)\s+([^\s\d]+)$',
    ).firstMatch(text);
    if (match == null) return null;
    final from = aliases[match.group(2)!] ??
        (canonical.contains(match.group(2)!.toUpperCase())
            ? match.group(2)!.toUpperCase()
            : null);
    final to = aliases[match.group(3)!] ??
        (canonical.contains(match.group(3)!.toUpperCase())
            ? match.group(3)!.toUpperCase()
            : null);
    if (from == null || to == null) return null;
    final amount = double.parse(match.group(1)!);
    return CalcResult(
      kind: CalcKind.unitConversion,
      value: amount,
      inputAmount: amount,
      fromUnit: from,
      toUnit: to,
    );
  }

  static CalcResult? _currencyConversion(String text, CurrencyRates rates) {
    final probe = _conversionMatch(
      text,
      _currencyAliases,
      CurrencyRates.currencies.toSet(),
    );
    if (probe == null) return null;
    final value = rates.convert(probe.inputAmount!, probe.fromUnit!, probe.toUnit!);
    if (value.isNaN || value.isInfinite) return null;
    return CalcResult(
      kind: CalcKind.currencyConversion,
      value: value,
      inputAmount: probe.inputAmount,
      fromUnit: probe.fromUnit,
      toUnit: probe.toUnit,
    );
  }

  static CalcResult? _unitConversion(String text) {
    final match = RegExp(
      r'^(\d+(?:\.\d+)?)\s*([a-zäöüß]+)\s+(?:in|to|إلى)\s+([a-zäöüß]+)$',
    ).firstMatch(text);
    if (match == null) return null;
    final from = _unitAliases[match.group(2)!];
    final to = _unitAliases[match.group(3)!];
    if (from == null || to == null) return null;
    final amount = double.parse(match.group(1)!);
    // `base` is the amount in grams (mass) or millilitres (volume).
    // A cross-dimension conversion goes over the documented density
    // bridge (1 g == 1 ml, water), under which the base number is
    // already the value in the other dimension's base unit — so the
    // same formula serves both cases, and only the factors apply.
    final base = amount * _units[from]!.$2;
    final value = base / _units[to]!.$2;
    return CalcResult(
      kind: CalcKind.unitConversion,
      value: value,
      inputAmount: amount,
      fromUnit: from,
      toUnit: to,
    );
  }

  static CalcResult? _percentOf(String text) {
    final match = RegExp(
      r'^(\d+(?:\.\d+)?)\s*(?:%|prozent|percent|بالمئة|في المئة)\s+(?:von|of|من)\s+(\d+(?:\.\d+)?)$',
    ).firstMatch(text);
    if (match == null) return null;
    final percent = double.parse(match.group(1)!);
    final base = double.parse(match.group(2)!);
    return CalcResult(
      kind: CalcKind.percent,
      value: percent / 100 * base,
      inputAmount: base,
      percent: percent,
    );
  }

  /// Plain arithmetic: numbers, `+ - * /`, parentheses, unary minus.
  /// A tiny recursive-descent parser — anything unparsable (letters,
  /// stray operators, division by zero) yields null, never a guess.
  static CalcResult? _arithmetic(String text) {
    if (!RegExp(r'^[\d\s.+\-*/()]+$').hasMatch(text)) return null;
    if (!_numberPattern.hasMatch(text)) return null;
    final parser = _ExpressionParser(text);
    final value = parser.parse();
    if (value == null || value.isNaN || value.isInfinite) return null;
    return CalcResult(kind: CalcKind.arithmetic, value: value);
  }
}

class _ExpressionParser {
  _ExpressionParser(this._text);

  final String _text;
  int _pos = 0;

  double? parse() {
    final value = _expression();
    if (value == null) return null;
    _skipSpaces();
    return _pos == _text.length ? value : null;
  }

  void _skipSpaces() {
    while (_pos < _text.length && _text[_pos] == ' ') {
      _pos++;
    }
  }

  String? get _peek {
    _skipSpaces();
    return _pos < _text.length ? _text[_pos] : null;
  }

  double? _expression() {
    var value = _term();
    if (value == null) return null;
    while (true) {
      final op = _peek;
      if (op != '+' && op != '-') return value;
      _pos++;
      final rhs = _term();
      if (rhs == null) return null;
      value = op == '+' ? value! + rhs : value! - rhs;
    }
  }

  double? _term() {
    var value = _factor();
    if (value == null) return null;
    while (true) {
      final op = _peek;
      if (op != '*' && op != '/') return value;
      _pos++;
      final rhs = _factor();
      if (rhs == null) return null;
      if (op == '/') {
        if (rhs == 0) return null;
        value = value! / rhs;
      } else {
        value = value! * rhs;
      }
    }
  }

  double? _factor() {
    final char = _peek;
    if (char == null) return null;
    if (char == '-') {
      _pos++;
      final inner = _factor();
      return inner == null ? null : -inner;
    }
    if (char == '(') {
      _pos++;
      final inner = _expression();
      if (inner == null || _peek != ')') return null;
      _pos++;
      return inner;
    }
    final match = RegExp(r'\d+(?:\.\d+)?').matchAsPrefix(_text, _pos);
    if (match == null) return null;
    _pos = match.end;
    return double.parse(match.group(0)!);
  }
}

/// Quick notes + calculator storage — Dart port of the Python module
/// `modules/quick_notes_calc.py` (Phase 8).
///
/// The notes are dictation quick notes STRICTLY separate from the
/// diary (the core keeps its own `quick_notes.db`; the app stores them
/// in the `quick_notes` table of the user DB — never in
/// `diary_entries`, and not in the Scribe board's `scribe_notes`
/// either). The currency factors are module data too: one JSON
/// document in the user DB's KV store (`update_state`), so they ride
/// along in the user-data backup like the notes themselves.
class QuickNotesCalcService {
  QuickNotesCalcService(this._db);

  final AppDatabase _db;

  Database get _raw => _db.db;

  static const String ratesKvKey = 'quick_calc.currency_rates_v1';
  static const int maxNoteChars = 20000;

  static const List<String> _columns = [
    'id',
    'text',
    'lang_code',
    'read_count',
    'created_at',
    'updated_at',
  ];

  static String _utcNowIso() {
    final now = DateTime.now().toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-'
        '${two(now.day)}T${two(now.hour)}:${two(now.minute)}:'
        '${two(now.second)}Z';
  }

  // ---------------------------------------------------------------------
  // Notes
  // ---------------------------------------------------------------------

  Future<QuickNote> addNote({
    required String text,
    required String langCode,
  }) async {
    final clean = text.trim();
    if (clean.isEmpty) {
      throw ArgumentError('note text must be a non-empty string');
    }
    if (clean.runes.length > maxNoteChars) {
      throw ArgumentError('note text too long (max $maxNoteChars chars)');
    }
    final now = _utcNowIso();
    final id = await _raw.insert('quick_notes', {
      'text': clean,
      'lang_code': langCode.trim().isEmpty ? 'en' : langCode.trim(),
      'read_count': 0,
      'created_at': now,
      'updated_at': now,
    });
    return getNote(id);
  }

  Future<QuickNote> getNote(int id) async {
    final rows = await _raw.query(
      'quick_notes',
      columns: _columns,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) throw ArgumentError('unknown quick note id $id');
    return QuickNote.fromRow(rows.first);
  }

  /// All quick notes, newest first.
  Future<List<QuickNote>> listNotes() async {
    final rows = await _raw.query(
      'quick_notes',
      columns: _columns,
      orderBy: 'id DESC',
    );
    return [for (final row in rows) QuickNote.fromRow(row)];
  }

  Future<void> deleteNote(int id) async {
    final deleted = await _raw.delete(
      'quick_notes',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (deleted == 0) throw ArgumentError('unknown quick note id $id');
  }

  /// Registers one read-aloud of the note (the core's Vorlese-Zähler)
  /// and returns the note with its new counter.
  Future<QuickNote> markRead(int id) async {
    final note = await getNote(id);
    await _raw.update(
      'quick_notes',
      {
        'read_count': note.readCount + 1,
        'updated_at': _utcNowIso(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    return getNote(id);
  }

  // ---------------------------------------------------------------------
  // Currency rates
  // ---------------------------------------------------------------------

  /// The stored manual factors, or the seed when none were saved.
  Future<CurrencyRates> loadRates() async {
    final raw = await _db.getUpdateState(ratesKvKey);
    if (raw == null || raw.isEmpty) return CurrencyRates.seed;
    return CurrencyRates.fromJson(raw);
  }

  /// Saves factors (stamped with the save time and their [source],
  /// which the UI shows next to the rates — dated data with a named
  /// origin, never dressed up as live rates).
  Future<CurrencyRates> saveRates(
    Map<String, double> perEur, {
    String source = 'manual',
  }) async {
    for (final code in CurrencyRates.currencies) {
      final value = perEur[code];
      if (value != null && (value <= 0 || value.isNaN || value.isInfinite)) {
        throw ArgumentError('rate for $code must be a positive number');
      }
    }
    final rates = CurrencyRates.seed.withRates(perEur, source: source);
    await _db.setUpdateState(ratesKvKey, rates.toJson());
    return rates;
  }
}
