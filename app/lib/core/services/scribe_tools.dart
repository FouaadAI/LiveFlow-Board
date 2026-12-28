/// Device-independent, schema-free text helpers ported from
/// `modules/live_scribe_board.py` (Python reference, read-only):
/// `naive_polish`, `detect_writing_trigger` and `i18n_family_fold`.
///
/// NOT ported (needs its own tables / other packages — see report):
/// scribe_drafts/scribe_pins persistence, impulse pins, `export_to_diary`.
/// Draft persistence in this app is already covered by the existing
/// `scribe_notes` table in the app database.
library;

/// Per-language writing triggers (Python: WRITE_TRIGGERS).
const Map<String, List<String>> scribeWriteTriggers = {
  'de': [
    'ich schreibe', 'schreib auf', 'tafel', 'schreibtafel', 'schrifttafel',
    'impulstafel', 'schreib mal', 'aufschreiben',
  ],
  'en': ['i am writing', 'write on', 'scribe board', 'writing board', 'open board'],
  'ar': ['أكتب', 'اكتب', 'لوحة الكتابة', 'كتابة'],
  'fr': ["j'écris", 'écrire sur', "tableau d'écriture", 'tableau'],
  'es': ['estoy escribiendo', 'escribir en', 'pizarra', 'tablón'],
  'tr': ['yazıyorum', 'yaz', 'yazı tahtası', 'tahta'],
  'he': ['אני כותב', 'כתוב על', 'לוח כתיבה'],
  'fa': ['می‌نویسم', 'بنویس', 'تابلو نوشتن'],
  'ur': ['میں لکھ رہا', 'لکھو', 'لکھائی بورڈ'],
};

/// Latin precomposed letters -> base letters, so the fold approximates
/// Python's NFD decomposition + combining-mark strip without a unicode
/// normalization package. Combining marks (U+0300–U+036F) and Arabic
/// harakat (U+064B–U+065F, U+0670) are dropped directly, as
/// `unicodedata.combining()` classifies them as combining too.
const Map<String, String> _foldMap = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a',
  'ă': 'a', 'ą': 'a', 'æ': 'ae',
  'ç': 'c', 'ć': 'c', 'č': 'c',
  'ď': 'd', 'đ': 'd', 'ð': 'd',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ĕ': 'e', 'ė': 'e',
  'ę': 'e', 'ě': 'e',
  'ĝ': 'g', 'ğ': 'g', 'ġ': 'g', 'ģ': 'g',
  'ĥ': 'h', 'ħ': 'h',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ĩ': 'i', 'ī': 'i', 'ĭ': 'i',
  'į': 'i', 'ı': 'i',
  'ĵ': 'j', 'ķ': 'k', 'ĺ': 'l', 'ļ': 'l', 'ľ': 'l', 'ŀ': 'l', 'ł': 'l',
  'ñ': 'n', 'ń': 'n', 'ņ': 'n', 'ň': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o',
  'ŏ': 'o', 'ő': 'o', 'œ': 'oe',
  'ŕ': 'r', 'ŗ': 'r', 'ř': 'r',
  'ś': 's', 'ŝ': 's', 'ş': 's', 'š': 's', 'ș': 's', 'ß': 'ss',
  'ţ': 't', 'ť': 't', 'ŧ': 't', 'ț': 't',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ũ': 'u', 'ū': 'u', 'ŭ': 'u',
  'ů': 'u', 'ű': 'u', 'ų': 'u',
  'ý': 'y', 'ÿ': 'y', 'ź': 'z', 'ż': 'z', 'ž': 'z', 'þ': 'th',
};

/// Python `i18n_family_fold`: casefold + accent-fold for trigger matching
/// (Arabic/Hebrew letters themselves are unaffected).
String i18nFamilyFold(String text) {
  final lower = text.toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    if ((rune >= 0x0300 && rune <= 0x036F) ||
        (rune >= 0x064B && rune <= 0x065F) ||
        rune == 0x0670) {
      continue; // combining mark: stripped, like Python.
    }
    final ch = String.fromCharCode(rune);
    out.write(_foldMap[ch] ?? ch);
  }
  return out.toString();
}

/// Python `detect_writing_trigger`: true when the (folded) utterance
/// contains any trigger of the de/en/ar groups plus the group of the
/// requested language.
bool detectWritingTrigger(String text, {String lang = 'de'}) {
  final low = i18nFamilyFold(text);
  final base = lang.trim().toLowerCase().split('-').first;
  final groups = <List<String>>[
    scribeWriteTriggers['de']!,
    scribeWriteTriggers['en']!,
    scribeWriteTriggers['ar']!,
  ];
  final extra = scribeWriteTriggers[base];
  if (extra != null) groups.add(extra);
  for (final group in groups) {
    for (final trigger in group) {
      if (low.contains(i18nFamilyFold(trigger))) return true;
    }
  }
  return false;
}

/// Python `naive_polish`: deterministic offline polish — collapse
/// whitespace, fix spacing around punctuation, and the sentence-start
/// capitalization pass.
///
/// Faithful-port note: the Python capitalization condition is
/// `ch.lower() != ch`, which is only true for characters that are ALREADY
/// uppercase, so lowercase sentence starts are in practice never raised
/// (verified against the Python reference). This port reproduces the
/// Python behaviour exactly; fixing the condition is listed as an open
/// point in the package report rather than silently diverging.
String naivePolish(String text) {
  var t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  t = t.replaceAllMapped(
    RegExp(r'\s+([,.!?;:])'),
    (m) => m.group(1)!,
  );
  t = t.replaceAllMapped(
    RegExp(r'([,.!?;:])(?=[^\s])'),
    (m) => '${m.group(1)} ',
  );
  final out = StringBuffer();
  var capNext = true;
  final letterPattern = RegExp(r'\p{L}', unicode: true);
  for (final rune in t.runes) {
    final ch = String.fromCharCode(rune);
    final isAlpha = letterPattern.hasMatch(ch);
    if (capNext && isAlpha && ch.toLowerCase() != ch) {
      out.write(ch.toUpperCase());
      capNext = false;
    } else {
      out.write(ch);
    }
    if (ch == '.' || ch == '!' || ch == '?') capNext = true;
  }
  return out.toString();
}
