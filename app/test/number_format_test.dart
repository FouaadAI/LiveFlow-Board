import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/i18n/number_format.dart';
import 'package:liveflow/core/services/prayer_service.dart';
import 'package:liveflow/core/services/recipe_scaling.dart';

void main() {
  group('localizedDigits', () {
    test('arabic uses arabic-indic digits', () {
      expect(localizedDigits('1234567890', 'ar'), '١٢٣٤٥٦٧٨٩٠');
    });
    test('persian and urdu use extended arabic-indic digits', () {
      expect(localizedDigits('123', 'fa'), '۱۲۳');
      expect(localizedDigits('123', 'ur'), '۱۲۳');
    });
    test('bengali digits', () {
      expect(localizedDigits('2024', 'bn'), '২০২৪');
    });
    test('regional variants fall back to the base language digits', () {
      expect(localizedDigits('42', 'ar-EG'), '٤٢');
      expect(localizedDigits('42', 'fa-IR'), '۴۲');
    });
    test('latin-digit languages stay untouched', () {
      expect(localizedDigits('42', 'de'), '42');
      expect(localizedDigits('42', 'en'), '42');
      expect(localizedDigits('42', ''), '42');
    });
    test('non-digit characters pass through', () {
      expect(localizedDigits('a1 b2', 'ar'), 'a١ b٢');
    });
  });

  group('formatIntForLang', () {
    test('groups thousands with the language separator', () {
      expect(formatIntForLang(86970, 'en'), '86,970');
      expect(formatIntForLang(86970, 'de'), '86.970');
      expect(formatIntForLang(86970, 'ar'), '٨٦٬٩٧٠');
    });
    test('small numbers are not grouped', () {
      expect(formatIntForLang(42, 'de'), '42');
      expect(formatIntForLang(0, 'ar'), '٠');
    });
    test('negatives keep the minus sign in front', () {
      expect(formatIntForLang(-1234, 'en'), '-1,234');
      expect(formatIntForLang(-1234, 'fa'), '-۱٬۲۳۴');
    });
  });

  group('formatAmountForLang', () {
    test('arabic decimal separator and digits', () {
      expect(formatAmountForLang(2.5, 'ar'), '٢٫٥');
      expect(formatAmountForLang(0.25, 'ar'), '٠٫٢٥');
    });
    test('german comma decimal separator', () {
      expect(formatAmountForLang(2.5, 'de'), '2,5');
      expect(formatAmountForLang(100, 'de'), '100');
    });
    test('whole numbers carry no fraction, like formatAmount', () {
      expect(formatAmountForLang(3, 'en'), '3');
      expect(formatAmountForLang(3.50, 'en'), '3.5');
    });
  });

  group('formatClockForLang / formatCountdownForLang', () {
    test('clock in arabic digits', () {
      expect(formatClockForLang('05:07', 'ar'), '٠٥:٠٧');
      expect(formatClockForLang('13:45', 'en'), '13:45');
    });
    test('countdown keeps the legacy m:ss shape in local digits', () {
      // The legacy formatCountdown does not zero-pad the minutes; the
      // localized variant must keep exactly that shape, only localized.
      expect(formatCountdownForLang(65, 'fa'), '۱:۰۵');
      expect(formatCountdownForLang(600, 'en'), '10:00');
      expect(formatCountdownForLang(0, 'ar'), '٠:٠٠');
    });
  });

  group('wiring in the existing services', () {
    test('formatAmount delegates when a language is given', () {
      expect(formatAmount(2.5, lang: 'ar'), '٢٫٥');
      expect(formatAmount(2.5), '2.5', reason: 'default stays byte-identical');
    });
    test('formatCountdown delegates when a language is given', () {
      expect(formatCountdown(90, lang: 'ur'), '۱:۳۰');
      expect(formatCountdown(90), '1:30');
    });
    test('PrayerTimes.clockForLang renders local digits', () {
      final times = const PrayerService().prayerTimes(
        date: DateTime.utc(2026, 6, 21),
        latitude: 52.52,
        longitude: 13.405,
        tzOffsetHours: 2,
      );
      final latin = times.clock('fajr');
      final arabic = times.clockForLang('fajr', 'ar');
      expect(arabic, localizedDigits(latin, 'ar'));
      expect(arabic, isNot(latin));
      expect(times.clockForLang('fajr', 'en'), latin);
    });
  });
}
