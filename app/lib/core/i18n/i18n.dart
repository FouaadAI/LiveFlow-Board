import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 40-language localization layer mirroring the Python `modules/i18n.py`
/// contract: exact -> language family -> English -> key itself.
class LiveFlowI18n {
  LiveFlowI18n({
    required this.languages,
    required this.rtlLanguages,
    required this.family,
    required this.translations,
  });

  final List<String> languages;
  final Set<String> rtlLanguages;
  final Map<String, List<String>> family;
  final Map<String, Map<String, String>> translations;

  static const Map<String, String> nativeNames = {
    'ar': 'العربية',
    'bg': 'Български',
    'bn': 'বাংলা',
    'cs': 'Čeština',
    'da': 'Dansk',
    'de': 'Deutsch',
    'el': 'Ελληνικά',
    'en': 'English',
    'en-GB': 'English (UK)',
    'es': 'Español',
    'fa': 'فارسی',
    'fi': 'Suomi',
    'fr': 'Français',
    'he': 'עברית',
    'hi': 'हिन्दी',
    'hr': 'Hrvatski',
    'hu': 'Magyar',
    'id': 'Bahasa Indonesia',
    'it': 'Italiano',
    'ja': '日本語',
    'ko': '한국어',
    'ms': 'Bahasa Melayu',
    'nl': 'Nederlands',
    'no': 'Norsk',
    'pl': 'Polski',
    'pt': 'Português',
    'ro': 'Română',
    'ru': 'Русский',
    'sk': 'Slovenčina',
    'sr': 'Српски',
    'sv': 'Svenska',
    'sw': 'Kiswahili',
    'ta': 'தமிழ்',
    'te': 'తెలుగు',
    'th': 'ไทย',
    'tr': 'Türkçe',
    'uk': 'Українська',
    'ur': 'اردو',
    'vi': 'Tiếng Việt',
    'zh': '中文',
  };

  static Future<LiveFlowI18n> load({AssetBundle? bundle}) async {
    final raw = await (bundle ?? rootBundle).loadString('assets/data/i18n.json');
    return LiveFlowI18n.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  factory LiveFlowI18n.fromJson(Map<String, dynamic> json) {
    final translations = <String, Map<String, String>>{};
    final rawTranslations = json['translations'] as Map<String, dynamic>? ?? {};
    rawTranslations.forEach((key, value) {
      final row = <String, String>{};
      (value as Map<String, dynamic>).forEach((lang, text) {
        if (text is String && text.isNotEmpty) row[lang] = text;
      });
      translations[key] = row;
    });
    final rawFamily = json['family'] as Map<String, dynamic>? ?? {};
    final family = <String, List<String>>{};
    rawFamily.forEach((key, value) {
      family[key] = (value as List<dynamic>).map((e) => e.toString()).toList();
    });
    return LiveFlowI18n(
      languages: (json['languages'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      rtlLanguages: (json['rtl'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toSet(),
      family: family,
      translations: translations,
    );
  }

  static String normalize(String lang) =>
      (lang).trim().toLowerCase().replaceAll('_', '-');

  bool isRtl(String lang) {
    final base = normalize(lang).split('-').first;
    return rtlLanguages.contains(base) || rtlLanguages.contains(normalize(lang));
  }

  List<String> fallbackChain(String lang) {
    final norm = normalize(lang.isEmpty ? 'en' : lang);
    final chain = <String>[norm];
    for (final candidate in family[norm] ?? const <String>[]) {
      if (!chain.contains(candidate)) chain.add(candidate);
    }
    if (!chain.contains('en')) chain.add('en');
    return chain;
  }

  String resolve(String key, String lang, {Map<String, String>? args}) {
    final row = translations[key];
    if (row == null) return key;
    String? value;
    for (final candidate in fallbackChain(lang)) {
      final found = row[candidate];
      if (found != null && found.isNotEmpty) {
        value = found;
        break;
      }
    }
    value ??= row['en'];
    if (value == null || value.isEmpty) return key;
    if (args != null) {
      args.forEach((name, replacement) {
        value = value!.replaceAll('{$name}', replacement);
      });
    }
    return value!;
  }

  String languageName(String code) => nativeNames[code] ?? code;

  int get keyCount => translations.length;
}

class I18nScope extends InheritedWidget {
  const I18nScope({
    super.key,
    required this.i18n,
    required this.lang,
    required super.child,
  });

  final LiveFlowI18n i18n;
  final String lang;

  static I18nScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<I18nScope>();
    assert(scope != null, 'I18nScope missing above this widget');
    return scope!;
  }

  static I18nScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<I18nScope>();

  @override
  bool updateShouldNotify(I18nScope oldWidget) =>
      oldWidget.lang != lang || oldWidget.i18n != i18n;
}

extension I18nContextX on BuildContext {
  I18nScope get i18nScope => I18nScope.of(this);

  LiveFlowI18n get i18n => i18nScope.i18n;

  String get lang => i18nScope.lang;

  bool get isRtl => i18n.isRtl(lang);

  String tr(String key, {Map<String, String>? args}) =>
      i18n.resolve(key, lang, args: args);
}
