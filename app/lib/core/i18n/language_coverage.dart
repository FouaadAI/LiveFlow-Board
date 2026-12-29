import '../db/content_repository.dart';

/// What content actually exists for one language ON THIS DEVICE
/// (Phase 1 coverage badges): the app UI itself, Quran translations,
/// Adhkar translations, kids vocabulary and the recipe corpus.
///
/// Every flag is derived from the same sources the app itself reads —
/// the i18n bundle for [ui], the content databases (base + installed
/// language packs) for the rest, via the coverage probes of
/// [ContentRepository]. Nothing here is a hardcoded promise: a
/// language whose pack is not installed simply shows no badge for
/// that area, and the English-fallback chain of the translation
/// lookup never leaks into these flags.
class LanguageCoverage {
  const LanguageCoverage({
    required this.lang,
    required this.ui,
    required this.quran,
    required this.adhkar,
    required this.kids,
    required this.recipes,
  });

  /// The app language code this coverage describes.
  final String lang;

  /// The app UI is fully translated into this language (i18n bundle).
  final bool ui;

  /// At least one real Quran translation exists for this language
  /// (base database or an installed `quran.<lang>` pack).
  final bool quran;

  /// At least one real Adhkar translation exists for this language
  /// (base items or an installed `adhkar.<lang>` pack).
  final bool adhkar;

  /// Kids vocabulary exists for this language (base database or an
  /// installed `kids.<lang>` pack).
  final bool kids;

  /// The recipe corpus contains recipes in this language (base stock
  /// or an installed `recipes.<lang>` pack).
  final bool recipes;
}

String _normalizeLang(String lang) =>
    lang.trim().toLowerCase().replaceAll('_', '-');

/// Whether [found] (normalized language codes read from the data)
/// covers [lang] under the app's usual resolution: the exact code, its
/// base language (`en-gb` -> `en`), or a regional variant of the same
/// base (`en` is covered by data stored as `en-gb`).
bool _covers(Set<String> found, String lang) {
  final norm = _normalizeLang(lang);
  final base = norm.split('-').first;
  if (found.contains(norm) || found.contains(base)) return true;
  return found.any((code) => code.split('-').first == base);
}

/// Computes the coverage of every app language from the device's real
/// data. [uiLanguages] is the i18n bundle's language list — the UI
/// flag is read from it, not assumed.
Future<Map<String, LanguageCoverage>> computeLanguageCoverage({
  required Iterable<String> languages,
  required Set<String> uiLanguages,
  required ContentRepository content,
}) async {
  final quran = await content.quranTranslationLanguages();
  final adhkar = await content.adhkarTranslationLanguages();
  final recipes = await content.recipeLanguages();
  final kids = (await content.availableKidsLanguages())
      .map(_normalizeLang)
      .toSet();
  return {
    for (final lang in languages)
      lang: LanguageCoverage(
        lang: lang,
        ui: uiLanguages.contains(lang),
        quran: _covers(quran, lang),
        adhkar: _covers(adhkar, lang),
        kids: _covers(kids, lang),
        recipes: _covers(recipes, lang),
      ),
  };
}
