import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/i18n/i18n.dart';

void main() {
  late LiveFlowI18n i18n;

  setUpAll(() {
    final raw = jsonDecode(File('assets/data/i18n.json').readAsStringSync());
    i18n = LiveFlowI18n.fromJson(raw as Map<String, dynamic>);
  });

  test('ships 40 languages with native names', () {
    expect(i18n.languages.length, 40);
    expect(i18n.languages, containsAll(['de', 'en', 'ar', 'fr', 'es', 'tr', 'ur', 'zh']));
    for (final lang in i18n.languages) {
      expect(i18n.languageName(lang), isNotEmpty, reason: '$lang has no native name');
    }
    expect(i18n.keyCount, greaterThanOrEqualTo(580));
  });

  test('RTL languages are detected including region variants', () {
    expect(i18n.rtlLanguages, {'ar', 'he', 'fa', 'ur'});
    for (final lang in ['ar', 'he', 'fa', 'ur']) {
      expect(i18n.isRtl(lang), isTrue, reason: lang);
    }
    expect(i18n.isRtl('ar-SA'), isTrue);
    expect(i18n.isRtl('de'), isFalse);
    expect(i18n.isRtl('en-US'), isFalse);
  });

  test('fallback chain is exact -> family -> English', () {
    expect(i18n.fallbackChain('de'), ['de', 'en']);
    expect(i18n.fallbackChain('bg'), ['bg', 'ru', 'en']);
    expect(i18n.fallbackChain('pt'), ['pt', 'es', 'en']);
    expect(i18n.fallbackChain(''), ['en']);
    expect(i18n.fallbackChain('en-GB'), contains('en'));
  });

  test('resolve returns exact translation, family fallback and English fallback', () {
    expect(i18n.resolve('home.greeting', 'de'), 'Guten Tag');
    expect(i18n.resolve('home.greeting', 'en'), 'Good day');
    // French has only core keys; an untranslated key falls back to English.
    expect(i18n.resolve('common.version', 'fr'), i18n.resolve('common.version', 'en'));
    // Unknown language falls back to English.
    expect(i18n.resolve('common.ok', 'xx'), i18n.resolve('common.ok', 'en'));
    // Missing key resolves to the key itself.
    expect(i18n.resolve('does.not.exist', 'de'), 'does.not.exist');
  });

  test('resolve interpolates named arguments', () {
    expect(
      i18n.resolve('home.ram_free', 'en', args: {'free': '1234', 'total': '8192'}),
      '1234 MB free of 8192 MB',
    );
    expect(
      i18n.resolve('onboarding.step', 'de', args: {'current': '2', 'total': '4'}),
      'Schritt 2 von 4',
    );
  });

  test('every key has an English source text', () {
    for (final entry in i18n.translations.entries) {
      expect(entry.value['en'], isNotNull, reason: entry.key);
      expect(entry.value['en'], isNotEmpty, reason: entry.key);
    }
  });
}
