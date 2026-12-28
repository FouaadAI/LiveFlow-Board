/// Port of the device-independent scaling / cooking-step logic from
/// `modules/recipes_engine.py` (Python reference, read-only).
///
/// Mirrored semantics:
///  * scaling factor must be within [scaleMin]..[scaleMax] (0.5..4.0),
///    anything else (incl. NaN) is an [ArgumentError] — Python raises
///    `ValueError`.
///  * `None` / absent amounts stay `None` / absent; non-numeric amounts are
///    passed through unchanged (Python `try: float(amount)` fallback).
///  * amounts are rounded to 3 decimals, servings to 2 decimals, using
///    Python's round-half-even rule.
library;

import '../i18n/number_format.dart';

/// Python: SCALE_MIN / SCALE_MAX in recipes_engine.py.
const double recipeScaleMin = 0.5;
const double recipeScaleMax = 4.0;

/// Rounds [value] to [decimals] places using round-half-even, matching
/// Python's built-in `round()` for the values the recipe engine produces.
double roundHalfEven(double value, int decimals) {
  if (value.isNaN || value.isInfinite) return value;
  var factor = 1.0;
  for (var i = 0; i < decimals; i++) {
    factor *= 10;
  }
  final scaled = value * factor;
  final floor = scaled.floorToDouble();
  final diff = scaled - floor;
  double rounded;
  if (diff > 0.5) {
    rounded = floor + 1;
  } else if (diff < 0.5) {
    rounded = floor;
  } else {
    // Exact tie: round to even, like Python.
    rounded = floor % 2 == 0 ? floor : floor + 1;
  }
  return rounded / factor;
}

/// Throws [ArgumentError] unless [factor] is a finite number in
/// [recipeScaleMin]..[recipeScaleMax] (Python: `ValueError`).
void validateRecipeScaleFactor(double factor) {
  if (factor.isNaN || factor < recipeScaleMin || factor > recipeScaleMax) {
    throw ArgumentError.value(
      factor,
      'factor',
      'factor must be $recipeScaleMin..$recipeScaleMax',
    );
  }
}

/// Python `RecipesEngine.scale_ingredient`: returns a copy of [ingredient]
/// with `amount` scaled by [factor]. A null/absent amount stays as-is; a
/// non-numeric amount is passed through unchanged.
Map<String, dynamic> scaleIngredient(
  Map<String, dynamic> ingredient,
  double factor,
) {
  validateRecipeScaleFactor(factor);
  final out = Map<String, dynamic>.of(ingredient);
  final amount = out['amount'];
  if (amount != null) {
    final parsed = amount is num
        ? amount.toDouble()
        : double.tryParse(amount.toString());
    if (parsed != null) {
      out['amount'] = roundHalfEven(parsed * factor, 3);
    }
  }
  return out;
}

/// Scales every ingredient in [ingredients]. Entries that are not maps
/// (e.g. plain strings in older content packs) pass through unchanged.
List<dynamic> scaleIngredients(List<dynamic> ingredients, double factor) {
  validateRecipeScaleFactor(factor);
  return [
    for (final ingredient in ingredients)
      if (ingredient is Map)
        scaleIngredient(
          ingredient.map((k, v) => MapEntry(k.toString(), v)),
          factor,
        )
      else
        ingredient,
  ];
}

/// Python `RecipesEngine.scale`: scaled servings —
/// `round(servings * factor, 2) if servings else None`.
double? scaleServings(num? servings, double factor) {
  validateRecipeScaleFactor(factor);
  if (servings == null || servings == 0) return null;
  return roundHalfEven(servings.toDouble() * factor, 2);
}

/// One cooking step, mirroring Python `RecipesEngine.cooking_steps`.
class CookingStep {
  const CookingStep({required this.number, required this.text, this.timerSec});

  /// 1-based step number (`step` field or positional fallback).
  final int number;
  final String text;
  final int? timerSec;
}

/// Python `RecipesEngine.cooking_steps`: only map entries are kept, in
/// order; `timer_sec` is coerced to int or dropped when non-numeric; the
/// step number falls back to the 1-based position.
List<CookingStep> parseCookingSteps(List<dynamic> rawSteps) {
  final steps = <CookingStep>[];
  for (final raw in rawSteps) {
    if (raw is! Map) continue;
    final timerRaw = raw['timer_sec'];
    int? timer;
    if (timerRaw is num) {
      timer = timerRaw.toInt();
    } else if (timerRaw is String) {
      timer = int.tryParse(timerRaw) ?? double.tryParse(timerRaw)?.toInt();
    }
    final stepRaw = raw['step'];
    final number = stepRaw is num
        ? stepRaw.toInt()
        : (int.tryParse('${stepRaw ?? ''}') ?? steps.length + 1);
    steps.add(CookingStep(
      number: number == 0 ? steps.length + 1 : number,
      text: (raw['text'] ?? '').toString(),
      timerSec: timer,
    ));
  }
  return steps;
}

/// Pure countdown logic for a cooking-step timer, extracted so it can be
/// unit-tested without a widget or a real clock. The widget layer drives
/// it with a periodic `Timer` and calls [tick] once per second.
class StepCountdown {
  StepCountdown(int totalSeconds)
      : totalSeconds = totalSeconds < 0 ? 0 : totalSeconds,
        _remainingSeconds = totalSeconds < 0 ? 0 : totalSeconds;

  final int totalSeconds;
  int _remainingSeconds;
  bool _running = false;
  bool _finished = false;

  int get remainingSeconds => _remainingSeconds;
  bool get isRunning => _running;
  bool get isFinished => _finished;
  bool get isPaused => !_running && !_finished && _remainingSeconds > 0;

  void start() {
    if (_finished || _remainingSeconds <= 0) return;
    _running = true;
  }

  void pause() => _running = false;

  void resume() => start();

  void reset() {
    _remainingSeconds = totalSeconds;
    _running = false;
    _finished = false;
  }

  /// Advances the countdown by one second. Returns true exactly on the
  /// tick that reaches zero.
  bool tick() {
    if (!_running || _finished) return false;
    if (_remainingSeconds > 0) _remainingSeconds--;
    if (_remainingSeconds == 0) {
      _running = false;
      _finished = true;
      return true;
    }
    return false;
  }
}

/// Formats a duration in seconds as `m:ss` for the cook-mode timer.
/// With [lang], digits are localized via `number_format.dart` (Stufe 0).
String formatCountdown(int seconds, {String? lang}) {
  if (lang != null) return formatCountdownForLang(seconds, lang);
  final s = seconds < 0 ? 0 : seconds;
  final m = s ~/ 60;
  final r = s % 60;
  return '$m:${r.toString().padLeft(2, '0')}';
}

/// Formats an ingredient amount without trailing zeros (250.0 -> "250",
/// 0.5 -> "0.5"), matching how the Python dict values print for the
/// common cases. With [lang], separators and digits are localized via
/// `number_format.dart` (Stufe 0); string amounts pass through unchanged.
String formatAmount(Object? amount, {String? lang}) {
  if (amount == null) return '';
  if (amount is num) {
    if (lang != null) return formatAmountForLang(amount, lang);
    final d = amount.toDouble();
    if (d == d.roundToDouble() && d.abs() < 1e15) return '${d.toInt()}';
    var text = d.toStringAsFixed(3);
    while (text.contains('.') && text.endsWith('0')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
    return text;
  }
  return amount.toString();
}
