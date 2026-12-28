import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/scribe_tools.dart';

void main() {
  group('naivePolish (Python live_scribe_board.naive_polish)', () {
    // Expected values verified against the Python reference implementation.
    test('collapses whitespace and trims', () {
      expect(naivePolish('  hallo   welt  '), 'hallo welt');
      expect(naivePolish('a\t b\n\nc'), 'a b c');
    });

    test('removes space before punctuation and adds space after it', () {
      expect(naivePolish('hallo welt ,wie geht es?gut'),
          'hallo welt, wie geht es? gut');
      expect(naivePolish('eins.zwei;drei:vier,fünf'),
          'eins. zwei; drei: vier, fünf');
    });

    test('empty and whitespace-only input polish to empty', () {
      expect(naivePolish(''), '');
      expect(naivePolish('   '), '');
    });

    test('arabic text passes through safely (caseless script)', () {
      expect(naivePolish('مرحبا بالعالم'), 'مرحبا بالعالم');
      // The Arabic question mark ؟ is NOT in Python's [,.!?;:] set, so
      // no space is inserted after it — faithful to the reference.
      expect(naivePolish('كيف حالك؟بخير'), 'كيف حالك؟بخير');
    });

    test('faithful port: lowercase sentence starts stay lowercase, '
        'like the Python reference (its cap condition only matches '
        'already-uppercase characters)', () {
      expect(naivePolish('hello world. this is a test'),
          'hello world. this is a test');
      expect(naivePolish('Hello world. This is'), 'Hello world. This is');
    });
  });

  group('i18nFamilyFold', () {
    test('lowercases and strips latin accents', () {
      expect(i18nFamilyFold('Tablón'), 'tablon');
      expect(i18nFamilyFold('Écrire'), 'ecrire');
      expect(i18nFamilyFold('SCHREIBTAFEL'), 'schreibtafel');
    });

    test('arabic and hebrew letters are unaffected', () {
      expect(i18nFamilyFold('لوحة الكتابة'), 'لوحة الكتابة');
      expect(i18nFamilyFold('לוח כתיבה'), 'לוח כתיבה');
    });
  });

  group('detectWritingTrigger (Python detect_writing_trigger)', () {
    test('german triggers (default group)', () {
      expect(detectWritingTrigger('Ich schreibe jetzt einen Brief'), isTrue);
      expect(detectWritingTrigger('Öffne die Schreibtafel'), isTrue);
      expect(detectWritingTrigger('Kannst du das aufschreiben?'), isTrue);
    });

    test('english and arabic groups are always active', () {
      expect(detectWritingTrigger('I am writing now', lang: 'de'), isTrue);
      expect(detectWritingTrigger('open scribe board', lang: 'fr'), isTrue);
      expect(detectWritingTrigger('افتح لوحة الكتابة', lang: 'en'), isTrue);
    });

    test('language-specific group is added for the requested language', () {
      expect(detectWritingTrigger('Estoy escribiendo una carta', lang: 'es'),
          isTrue);
      expect(detectWritingTrigger('Je veux le tableau', lang: 'fr'), isTrue);
      expect(detectWritingTrigger('Yazı tahtası nerede', lang: 'tr'), isTrue);
      // Spanish trigger must NOT fire for a German-only session when the
      // phrase is not in the de/en/ar groups.
      expect(detectWritingTrigger('La pizarra es blanca', lang: 'de'), isFalse);
    });

    test('accent folding makes triggers match unaccented input', () {
      expect(detectWritingTrigger('Estoy escribiendo', lang: 'es'), isTrue);
      expect(detectWritingTrigger("j'ecris une lettre", lang: 'fr'), isTrue);
    });

    test('non-trigger text returns false', () {
      expect(detectWritingTrigger('Wie wird das Wetter morgen?'), isFalse);
      expect(detectWritingTrigger(''), isFalse);
      expect(detectWritingTrigger('Rezept für Linsensuppe'), isFalse);
    });
  });
}
