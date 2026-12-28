import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/i18n/i18n.dart';

/// Parity gate for the 40-language table: every key must carry a non-empty
/// entry for every shipped language (no silent English fallback), and every
/// translation must preserve the English placeholder set exactly.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LiveFlowI18n i18n;

  setUpAll(() async {
    i18n = await LiveFlowI18n.load();
  });

  test('ships 40 languages', () {
    expect(i18n.languages.length, 40);
  });

  test('every key has a non-empty entry for every language', () {
    final missing = <String>[];
    i18n.translations.forEach((key, row) {
      for (final lang in i18n.languages) {
        final value = row[lang];
        if (value == null || value.isEmpty) missing.add('$key [$lang]');
      }
    });
    expect(missing, isEmpty, reason: 'Missing translations: $missing');
  });

  test('placeholders match the English source for every language', () {
    final pattern = RegExp(r'\{[a-zA-Z0-9_]+\}');
    List<String> placeholdersOf(String text) =>
        pattern.allMatches(text).map((m) => m.group(0)!).toList()..sort();
    final mismatches = <String>[];
    i18n.translations.forEach((key, row) {
      final reference = placeholdersOf(row['en'] ?? '');
      for (final lang in i18n.languages) {
        final value = row[lang];
        if (value == null) continue; // covered by the parity test above
        if (placeholdersOf(value).join() != reference.join()) {
          mismatches.add('$key [$lang]');
        }
      }
    });
    expect(mismatches, isEmpty,
        reason: 'Placeholder mismatches: $mismatches');
  });

  test('RTL languages are exactly ar, he, fa, ur', () {
    for (final lang in ['ar', 'he', 'fa', 'ur']) {
      expect(i18n.isRtl(lang), isTrue, reason: '$lang must be RTL');
    }
    for (final lang in ['de', 'en', 'en-GB', 'tr', 'zh', 'ja']) {
      expect(i18n.isRtl(lang), isFalse, reason: '$lang must be LTR');
    }
  });

  test('resolution never falls back for shipped languages', () {
    // For a sample of keys, resolving in any shipped language must not
    // return the raw key (which is what a missing row would produce).
    final sampleKeys = i18n.translations.keys.take(50).toList();
    for (final lang in i18n.languages) {
      for (final key in sampleKeys) {
        expect(i18n.resolve(key, lang), isNot(key),
            reason: '$key unresolved in $lang');
      }
    }
  });
}
