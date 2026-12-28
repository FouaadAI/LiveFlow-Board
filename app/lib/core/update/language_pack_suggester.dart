import '../download/pack_manifest.dart';
import '../i18n/i18n.dart';

/// Why a language pack is suggested. The UI maps each reason to a label
/// (`packs.reason.<name>`), so a suggestion is never an unexplained
/// pre-ticked download.
enum SuggestionReason {
  chosenLanguage('chosen_language'),
  systemLanguage('system_language'),
  referenceEn('reference_en'),
  sacredAr('sacred_ar');

  const SuggestionReason(this.key);

  /// Suffix of the i18n label key `packs.reason.<key>`.
  final String key;
}

class LangSuggestion {
  const LangSuggestion({required this.pack, required this.reason});

  final Pack pack;
  final SuggestionReason reason;
}

class LangSuggestionInput {
  const LangSuggestionInput({
    required this.appLang,
    required this.systemLang,
    required this.installedPackIds,
    required this.availablePacks,
    required this.freeStorageMb,
  });

  /// The app's UI language (`settings.lang`), e.g. `ar` or `en-GB`.
  final String appLang;

  /// The device system language as captured at onboarding/start, or null
  /// when it could not be determined.
  final String? systemLang;

  final Set<String> installedPackIds;

  /// All packs of the active manifest (the suggester filters to language
  /// packs itself).
  final List<Pack> availablePacks;

  final double freeStorageMb;
}

class BulkAssessment {
  const BulkAssessment({
    required this.totalBytes,
    required this.warn,
    required this.exceedsAbsolute,
    required this.exceedsFreeFraction,
  });

  final int totalBytes;
  final bool warn;
  final bool exceedsAbsolute;
  final bool exceedsFreeFraction;
}

/// Deterministic suggestion rule for language packs (Fouaad's programme,
/// design §3): per content area, the user's language first, then at most
/// two explained companions — never a silent "download everything".
class LanguagePackSuggester {
  const LanguagePackSuggester();

  /// Hard cap of suggested languages per content area (primary + 2).
  static const int maxPerArea = 3;

  /// "All 40 languages" bulk warning thresholds (design §3.3): warn when
  /// the selection totals more than 1 GiB or more than 25 % of the free
  /// storage, whichever bites first.
  static const int bulkWarnBytes = 1024 * 1024 * 1024;
  static const double bulkWarnFreeFraction = 0.25;

  /// Areas whose original texts are Arabic; only these get the `ar`
  /// companion suggestion.
  static const Set<String> sacredAreas = {'quran', 'adhkar'};

  /// Suggestions grouped by content area. Installed packs are excluded
  /// (they are shown as installed elsewhere, not suggested again).
  Map<String, List<LangSuggestion>> suggest(LangSuggestionInput input) {
    final byArea = <String, List<Pack>>{};
    for (final pack in input.availablePacks) {
      if (!pack.isLanguagePack) continue;
      byArea.putIfAbsent(pack.contentArea!, () => []).add(pack);
    }
    return {
      for (final entry in byArea.entries)
        entry.key: _suggestForArea(entry.key, entry.value, input),
    };
  }

  List<LangSuggestion> _suggestForArea(
    String area,
    List<Pack> packs,
    LangSuggestionInput input,
  ) {
    final byLang = {for (final pack in packs) pack.lang!: pack};
    final result = <LangSuggestion>[];
    final usedLangs = <String>{};

    void offer(String? lang, SuggestionReason reason) {
      if (lang == null || result.length >= maxPerArea) return;
      final pack = _packForLang(byLang, lang);
      if (pack == null) return;
      if (input.installedPackIds.contains(pack.id)) return;
      if (!usedLangs.add(pack.lang!)) return;
      result.add(LangSuggestion(pack: pack, reason: reason));
    }

    // 1) Primary: the app language (exact variant wins over its base).
    final primary = _packForLang(byLang, input.appLang);
    if (primary != null && !input.installedPackIds.contains(primary.id)) {
      usedLangs.add(primary.lang!);
      result.add(LangSuggestion(
        pack: primary,
        reason: SuggestionReason.chosenLanguage,
      ));
    }
    final primaryLang = primary?.lang;
    final primaryBase = primaryLang == null ? null : _base(primaryLang);

    // 2) Companion A: system language.
    offer(input.systemLang, SuggestionReason.systemLanguage);
    final systemBase =
        input.systemLang == null ? null : _base(input.systemLang!);

    // 3) Companion B: English as the reference language — only when
    // neither the chosen nor the system language already is English
    // (base comparison: an en-GB user needs no en reference pack).
    if (primaryBase != 'en' && systemBase != 'en') {
      offer('en', SuggestionReason.referenceEn);
    }

    // 4) Companion C: Arabic for the sacred areas only.
    if (sacredAreas.contains(area) && primaryBase != 'ar') {
      offer('ar', SuggestionReason.sacredAr);
    }

    return result;
  }

  /// Resolves a requested language to a pack of one area: exact normalized
  /// code first (`en-gb`), then its base (`en`).
  Pack? _packForLang(Map<String, Pack> byLang, String lang) {
    final norm = LiveFlowI18n.normalize(lang);
    return byLang[norm] ?? byLang[_base(norm)];
  }

  String _base(String lang) => LiveFlowI18n.normalize(lang).split('-').first;

  /// Warning assessment for an expert bulk selection ("all languages" of
  /// an area, or any large hand-picked set).
  BulkAssessment assessBulk(List<Pack> packs, {required double freeStorageMb}) {
    final totalBytes = packs.fold<int>(0, (sum, p) => sum + p.sizeBytes);
    final freeBytes = freeStorageMb * 1024 * 1024;
    final exceedsAbsolute = totalBytes > bulkWarnBytes;
    final exceedsFreeFraction =
        freeBytes > 0 && totalBytes > freeBytes * bulkWarnFreeFraction;
    return BulkAssessment(
      totalBytes: totalBytes,
      warn: exceedsAbsolute || exceedsFreeFraction,
      exceedsAbsolute: exceedsAbsolute,
      exceedsFreeFraction: exceedsFreeFraction,
    );
  }
}
