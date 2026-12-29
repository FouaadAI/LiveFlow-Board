/// Central number localization for content displays (Stufe 0, Fix 1).
///
/// Deliberately dependency-free (no `intl`): the app ships 40 languages and
/// only needs digit sets, decimal/thousands separators and a handful of
/// formats. Display localization lives here ONLY — stored data and ISO
/// strings always keep Latin digits (see `PrayerTimes.iso`).
///
/// Digit sets (CLDR): Arabic `ar` uses Arabic-Indic digits U+0660–U+0669,
/// Persian `fa` and Urdu `ur` use Extended Arabic-Indic U+06F0–U+06F9,
/// Bengali `bn` U+09E6–, Tamil `ta` U+0BE6–, Telugu `te` U+0C66–, Thai
/// `th` U+0E50–. Every other shipped language uses Latin digits.
library;

/// Zero code point of the language's digit set, or null for Latin digits.
int? _digitZero(String base) => switch (base) {
      'ar' => 0x0660,
      'fa' || 'ur' => 0x06F0,
      'bn' => 0x09E6,
      'ta' => 0x0BE6,
      'te' => 0x0C66,
      'th' => 0x0E50,
      _ => null,
    };

/// Decimal separator per language base code.
String _decimalSeparator(String base) => switch (base) {
      'ar' || 'fa' || 'ur' => '٫', // U+066B
      'bg' || 'cs' || 'da' || 'de' || 'el' || 'es' || 'fi' || 'fr' || 'hr' ||
      'hu' || 'it' || 'nl' || 'no' || 'pl' || 'pt' || 'ro' || 'sk' || 'sr' ||
      'sv' || 'tr' || 'uk' || 'ru' =>
        ',',
      _ => '.',
    };

/// Thousands (grouping) separator per language base code.
String _groupSeparator(String base) => switch (base) {
      'ar' || 'fa' || 'ur' => '٬', // U+066C
      'de' || 'es' || 'it' || 'nl' || 'pt' || 'ro' || 'tr' || 'el' => '.',
      'fr' => ' ',
      _ => ',',
    };

/// Base language of a (possibly regional) code: `en-GB` -> `en`, `pt_BR` ->
/// `pt`. Normalized to lowercase with `-` separators.
String numberBaseLang(String lang) =>
    lang.trim().toLowerCase().replaceAll('_', '-').split('-').first;

/// Replaces every ASCII digit in [input] with the language's digit set.
/// Non-digit characters (including separators and the clock colon) pass
/// through unchanged — separator choice belongs to the format functions.
String localizedDigits(String input, String lang) {
  final zero = _digitZero(numberBaseLang(lang));
  if (zero == null) return input;
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (rune >= 0x30 && rune <= 0x39) {
      buffer.writeCharCode(zero + (rune - 0x30));
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

String _groupInteger(String digits, String separator) {
  if (digits.length <= 3) return digits;
  final parts = <String>[];
  var end = digits.length;
  while (end > 3) {
    parts.insert(0, digits.substring(end - 3, end));
    end -= 3;
  }
  parts.insert(0, digits.substring(0, end));
  return parts.join(separator);
}

/// Grouped integer with localized separators and digits, e.g.
/// `formatIntForLang(86970, 'ar')` -> `٨٦٬٩٧٠`,
/// `formatIntForLang(86970, 'de')` -> `86.970`.
String formatIntForLang(int value, String lang) {
  final base = numberBaseLang(lang);
  final sign = value < 0 ? '-' : '';
  final grouped = _groupInteger(value.abs().toString(), _groupSeparator(base));
  return localizedDigits('$sign$grouped', lang);
}

/// Amount formatting with the semantics of `recipe_scaling.formatAmount`
/// (no trailing zeros: 250.0 -> "250", 0.5 -> "0.5"), but with the
/// language's decimal separator and digit set.
String formatAmountForLang(num value, String lang) {
  final base = numberBaseLang(lang);
  final d = value.toDouble();
  final String raw;
  if (d == d.roundToDouble() && d.abs() < 1e15) {
    raw = _groupInteger(d.abs().toInt().toString(), _groupSeparator(base));
    final signed = d < 0 ? '-$raw' : raw;
    return localizedDigits(signed, lang);
  }
  var text = d.abs().toStringAsFixed(3);
  while (text.contains('.') && text.endsWith('0')) {
    text = text.substring(0, text.length - 1);
  }
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  final dot = text.indexOf('.');
  final intPart = dot < 0 ? text : text.substring(0, dot);
  final fracPart = dot < 0 ? '' : text.substring(dot + 1);
  final grouped = _groupInteger(intPart, _groupSeparator(base));
  final combined = fracPart.isEmpty
      ? grouped
      : '$grouped${_decimalSeparator(base)}$fracPart';
  return localizedDigits(d < 0 ? '-$combined' : combined, lang);
}

/// Localizes an `HH:MM` clock string's digits (the colon stays a colon,
/// matching Arabic/Persian clock convention).
String formatClockForLang(String hhmm, String lang) =>
    localizedDigits(hhmm, lang);

/// `m:ss` countdown with localized digits, e.g. 75 s in Arabic -> `١:١٥`.
String formatCountdownForLang(int seconds, String lang) {
  final s = seconds < 0 ? 0 : seconds;
  final m = s ~/ 60;
  final r = s % 60;
  return localizedDigits('$m:${r.toString().padLeft(2, '0')}', lang);
}

/// `h:mm:ss` / `mm:ss` timer remainder with localized digits (the
/// TimerStatus rows; hours appear only when the timer runs that long).
String formatTimerForLang(Duration duration, String lang) {
  final totalSeconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  final raw = hours > 0
      ? '${two(hours)}:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
  return localizedDigits(raw, lang);
}

String _two(int v) => v.toString().padLeft(2, '0');

/// Numeric calendar date of [moment] (local time) with localized
/// digits: `dd.mm.yyyy`. The day.month.year order matches the app's
/// existing date displays (briefing editor); only the digits localize,
/// the stored ISO strings never change.
String formatDateForLang(DateTime moment, String lang) {
  final local = moment.toLocal();
  return localizedDigits(
    '${_two(local.day)}.${_two(local.month)}.${local.year}',
    lang,
  );
}

/// Date + time (`dd.mm.yyyy · HH:MM`, localized digits) for an ISO-8601
/// timestamp string as stored in the user DB. An unparseable value is
/// returned unchanged — a legacy row must stay visible, not vanish.
String formatDateTimeForLang(String? iso, String lang) {
  if (iso == null || iso.isEmpty) return iso ?? '';
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  final local = parsed.toLocal();
  return '${formatDateForLang(local, lang)} · '
      '${formatClockForLang('${_two(local.hour)}:${_two(local.minute)}', lang)}';
}
