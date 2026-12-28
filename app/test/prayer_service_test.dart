import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/content_repository.dart';
import 'package:liveflow/core/services/prayer_service.dart';

/// Golden tests for the Dart port of the Python prayer-time calculation.
///
/// Every expected value below was generated on 2026-12-28 with python3 from
/// the UNMODIFIED Python reference implementation
/// (`modules/sacred_islam.py`, `compute_prayer_times`) - not hand-computed:
///
///   Berlin MWL Standard, 2026-06-21, 52.52/13.405, tz +2, elev 0
///     -> fajr 02:35, sunrise 04:44, dhuhr 13:10, asr 17:34,
///        maghrib 21:34, isha 23:36
///   Berlin MWL Standard (winter), 2026-01-15, 52.52/13.405, tz +1
///     -> fajr 06:07, sunrise 08:10, dhuhr 12:17, asr 14:03,
///        maghrib 16:23, isha 18:19
///   Karachi Hanafi, 2026-03-20, 24.86/67.0011, tz +5
///     -> fajr 05:21, sunrise 06:37, dhuhr 12:41, asr 17:02,
///        maghrib 18:44, isha 20:00
///   High latitude 65N, MWL Standard, 2026-06-21, 65.0/25.47, tz +2
///     (the sun never reaches the 18 deg Fajr depression that day, so the
///     Python AngleBased night-portion fallback produces fajr/isha)
///     -> fajr 00:44, sunrise 01:19, dhuhr 12:21, asr 17:16,
///        maghrib 23:22, isha 23:55
///   Egypt Standard (Cairo), 2026-09-23, 30.0444/31.2357, tz +2
///     -> fajr 04:17, sunrise 05:44, dhuhr 11:49, asr 15:15,
///        maghrib 17:51, isha 19:09
///   ISNA Hanafi (New York), 2026-04-10, 40.7128/-74.006, tz -4
///     -> fajr 05:07, sunrise 06:25, dhuhr 12:59, asr 17:36,
///        maghrib 19:31, isha 20:50
///   Berlin MWL Standard with elevation 500 m, 2026-06-21, tz +2
///     -> fajr 02:32, sunrise 04:37, dhuhr 13:10, asr 17:34,
///        maghrib 21:41, isha 23:39
///
/// The Dart results must match the Python golden values to +/-1 minute
/// (the Python reference itself documents +/-2 min accuracy).
void main() {
  const service = PrayerService();

  int minutes(String hhmm) {
    final parts = hhmm.split(':');
    return int.parse(parts[0]) * 60 + int.parse(parts[1]);
  }

  void expectTimes(
    PrayerTimes actual,
    Map<String, String> expected, {
    String label = '',
  }) {
    for (final name in PrayerTimes.order) {
      final expectedMinutes = minutes(expected[name]!);
      final diff = (actual.minutesOf(name) - expectedMinutes).abs();
      expect(
        diff,
        lessThanOrEqualTo(1),
        reason: '$label $name: Dart ${actual.clock(name)} vs '
            'Python ${expected[name]}',
      );
      // The ISO string must carry the same clock time and a numeric offset.
      expect(actual.iso(name), contains('T${expected[name]}:'));
    }
  }

  test('Berlin MWL Standard, summer (golden from Python)', () {
    final times = service.prayerTimes(
      date: DateTime(2026, 6, 21),
      latitude: 52.52,
      longitude: 13.405,
      method: PrayerMethod.mwl,
      asr: AsrJuristic.standard,
      tzOffsetHours: 2.0,
    );
    expectTimes(times, const {
      'fajr': '02:35',
      'sunrise': '04:44',
      'dhuhr': '13:10',
      'asr': '17:34',
      'maghrib': '21:34',
      'isha': '23:36',
    }, label: 'Berlin summer');
    expect(times.iso('fajr'), '2026-06-21T02:35:00+02:00');
  });

  test('Berlin MWL Standard, winter (golden from Python)', () {
    final times = service.prayerTimes(
      date: DateTime(2026, 1, 15),
      latitude: 52.52,
      longitude: 13.405,
      tzOffsetHours: 1.0,
    );
    expectTimes(times, const {
      'fajr': '06:07',
      'sunrise': '08:10',
      'dhuhr': '12:17',
      'asr': '14:03',
      'maghrib': '16:23',
      'isha': '18:19',
    }, label: 'Berlin winter');
    expect(times.iso('isha'), '2026-01-15T18:19:00+01:00');
  });

  test('Karachi Hanafi (golden from Python)', () {
    final times = service.prayerTimesByName(
      date: DateTime(2026, 3, 20),
      latitude: 24.86,
      longitude: 67.0011,
      method: 'Karachi',
      asr: 'Hanafi',
      tzOffsetHours: 5.0,
    );
    expectTimes(times, const {
      'fajr': '05:21',
      'sunrise': '06:37',
      'dhuhr': '12:41',
      'asr': '17:02',
      'maghrib': '18:44',
      'isha': '20:00',
    }, label: 'Karachi Hanafi');
  });

  test('high latitude 65N in June uses the night-portion fallback '
      '(golden from Python)', () {
    final times = service.prayerTimes(
      date: DateTime(2026, 6, 21),
      latitude: 65.0,
      longitude: 25.47,
      tzOffsetHours: 2.0,
    );
    expectTimes(times, const {
      'fajr': '00:44',
      'sunrise': '01:19',
      'dhuhr': '12:21',
      'asr': '17:16',
      'maghrib': '23:22',
      'isha': '23:55',
    }, label: 'High latitude');
  });

  test('Egypt Standard, Cairo (golden from Python)', () {
    final times = service.prayerTimes(
      date: DateTime(2026, 9, 23),
      latitude: 30.0444,
      longitude: 31.2357,
      method: PrayerMethod.egypt,
      tzOffsetHours: 2.0,
    );
    expectTimes(times, const {
      'fajr': '04:17',
      'sunrise': '05:44',
      'dhuhr': '11:49',
      'asr': '15:15',
      'maghrib': '17:51',
      'isha': '19:09',
    }, label: 'Egypt Cairo');
  });

  test('ISNA Hanafi, New York, negative tz offset (golden from Python)', () {
    final times = service.prayerTimes(
      date: DateTime(2026, 4, 10),
      latitude: 40.7128,
      longitude: -74.0060,
      method: PrayerMethod.isna,
      asr: AsrJuristic.hanafi,
      tzOffsetHours: -4.0,
    );
    expectTimes(times, const {
      'fajr': '05:07',
      'sunrise': '06:25',
      'dhuhr': '12:59',
      'asr': '17:36',
      'maghrib': '19:31',
      'isha': '20:50',
    }, label: 'ISNA NYC');
    expect(times.iso('fajr'), endsWith('-04:00'));
  });

  test('elevation correction shifts sunrise/sunset (golden from Python)', () {
    final times = service.prayerTimes(
      date: DateTime(2026, 6, 21),
      latitude: 52.52,
      longitude: 13.405,
      tzOffsetHours: 2.0,
      elevationM: 500.0,
    );
    expectTimes(times, const {
      'fajr': '02:32',
      'sunrise': '04:37',
      'dhuhr': '13:10',
      'asr': '17:34',
      'maghrib': '21:41',
      'isha': '23:39',
    }, label: 'Berlin elevation');
  });

  test('Hanafi Asr is later than Standard Asr on the same day', () {
    final date = DateTime(2026, 3, 20);
    final standard = service.prayerTimes(
      date: date,
      latitude: 52.52,
      longitude: 13.405,
      tzOffsetHours: 1.0,
    );
    final hanafi = service.prayerTimes(
      date: date,
      latitude: 52.52,
      longitude: 13.405,
      asr: AsrJuristic.hanafi,
      tzOffsetHours: 1.0,
    );
    expect(hanafi.asr, greaterThan(standard.asr));
    expect(hanafi.fajr, standard.fajr);
  });

  test('validation mirrors the Python errors', () {
    expect(
      () => service.prayerTimes(
        date: DateTime(2026, 6, 21),
        latitude: 91,
        longitude: 0,
        tzOffsetHours: 0,
      ),
      throwsArgumentError,
    );
    expect(
      () => service.prayerTimes(
        date: DateTime(2026, 6, 21),
        latitude: 0,
        longitude: -181,
        tzOffsetHours: 0,
      ),
      throwsArgumentError,
    );
    expect(
      () => service.prayerTimes(
        date: DateTime(2026, 6, 21),
        latitude: 0,
        longitude: 0,
        tzOffsetHours: 0,
        elevationM: -1,
      ),
      throwsArgumentError,
    );
    expect(() => PrayerMethod.byId('Diyanet'), throwsArgumentError);
    expect(() => AsrJuristic.byId('Shafii'), throwsArgumentError);
  });

  test('polar day: sunrise never happens, error instead of a crash loop', () {
    // 89N in June: the sun never sets/rises through the 0.833 deg angle in
    // the Python formula either - it raises "prayer times not computable".
    expect(
      () => service.prayerTimes(
        date: DateTime(2026, 6, 21),
        latitude: 89.0,
        longitude: 0,
        tzOffsetHours: 0,
      ),
      throwsStateError,
    );
  });

  group('EffectivePrayerSettings.resolve (user > content > defaults)', () {
    const content = PrayerSettingsSnapshot(
      latitude: 30.0444,
      longitude: 31.2357,
      cityName: 'Cairo',
      method: 'Egypt',
      asrJuristic: 'Hanafi',
      fajrAlert: 'silent',
      dhuhrAlert: 'beep',
      asrAlert: 'silent',
      maghribAlert: 'beep',
      ishaAlert: 'silent',
      selectedAdhan: 'adhan_madinah',
    );

    test('defaults only', () {
      final effective = EffectivePrayerSettings.resolve();
      expect(effective.latitude, 52.52);
      expect(effective.longitude, 13.405);
      expect(effective.cityName, 'Berlin');
      expect(effective.method, PrayerMethod.mwl);
      expect(effective.asrJuristic, AsrJuristic.standard);
      expect(effective.fajrAlert, 'adhan');
      expect(effective.dhuhrAlert, 'adhan');
      expect(effective.asrAlert, 'adhan');
      expect(effective.maghribAlert, 'adhan');
      expect(effective.ishaAlert, 'adhan');
      expect(effective.selectedAdhan, 'adhan_makkah');
    });

    test('content only: coords/method/asr/alerts come from the content DB', () {
      final effective = EffectivePrayerSettings.resolve(content: content);
      expect(effective.latitude, 30.0444);
      expect(effective.longitude, 31.2357);
      expect(effective.cityName, 'Cairo');
      expect(effective.method, PrayerMethod.egypt);
      expect(effective.asrJuristic, AsrJuristic.hanafi);
      expect(effective.fajrAlert, 'silent');
      expect(effective.dhuhrAlert, 'beep');
      expect(effective.asrAlert, 'silent');
      expect(effective.maghribAlert, 'beep');
      expect(effective.ishaAlert, 'silent');
      expect(effective.selectedAdhan, 'adhan_madinah');
    });

    test('content with null coords keeps the default coords only', () {
      const sparse = PrayerSettingsSnapshot(
        method: 'ISNA',
        asrJuristic: 'Standard',
        fajrAlert: 'adhan',
        dhuhrAlert: 'adhan',
        asrAlert: 'adhan',
        maghribAlert: 'adhan',
        ishaAlert: 'adhan',
        selectedAdhan: 'adhan_makkah',
      );
      final effective = EffectivePrayerSettings.resolve(content: sparse);
      expect(effective.latitude, 52.52);
      expect(effective.longitude, 13.405);
      expect(effective.cityName, 'Berlin');
      expect(effective.method, PrayerMethod.isna);
    });

    test('user only', () {
      const user = UserPrayerSettings(
        latitude: 40.7128,
        longitude: -74.006,
        cityName: 'New York',
        method: 'ISNA',
        asrJuristic: 'Hanafi',
        fajrAlert: 'beep',
        selectedAdhan: 'adhan_custom',
      );
      final effective = EffectivePrayerSettings.resolve(user: user);
      expect(effective.latitude, 40.7128);
      expect(effective.longitude, -74.006);
      expect(effective.cityName, 'New York');
      expect(effective.method, PrayerMethod.isna);
      expect(effective.asrJuristic, AsrJuristic.hanafi);
      expect(effective.fajrAlert, 'beep');
      expect(effective.dhuhrAlert, 'adhan', reason: 'unset user field -> default');
      expect(effective.selectedAdhan, 'adhan_custom');
    });

    test('user + content: user wins shared fields, content fills the rest', () {
      const user = UserPrayerSettings(
        latitude: 41.0,
        method: 'Karachi',
        fajrAlert: 'adhan',
      );
      final effective = EffectivePrayerSettings.resolve(
        content: content,
        user: user,
      );
      expect(effective.latitude, 41.0, reason: 'user wins');
      expect(effective.method, PrayerMethod.karachi, reason: 'user wins');
      expect(effective.fajrAlert, 'adhan', reason: 'user wins over content silent');
      expect(effective.longitude, 31.2357, reason: 'content fills');
      expect(effective.cityName, 'Cairo', reason: 'content fills');
      expect(effective.asrJuristic, AsrJuristic.hanafi, reason: 'content fills');
      expect(effective.dhuhrAlert, 'beep', reason: 'content fills alert the user did not set');
      expect(effective.ishaAlert, 'silent', reason: 'content fills');
      expect(effective.selectedAdhan, 'adhan_madinah', reason: 'content fills');
    });

    test('old-format user JSON (no alert keys) parses and resolves', () {
      final user = UserPrayerSettings.tryParse(
        '{"latitude": 35.0, "longitude": 33.5, "method": "ISNA", "asr": "Hanafi"}',
      );
      expect(user, isNotNull);
      expect(user!.latitude, 35.0);
      expect(user.method, 'ISNA');
      expect(user.asrJuristic, 'Hanafi');
      expect(user.fajrAlert, isNull);
      expect(user.selectedAdhan, isNull);
      expect(user.cityName, isNull);
      final effective = EffectivePrayerSettings.resolve(user: user);
      expect(effective.method, PrayerMethod.isna);
      expect(effective.fajrAlert, 'adhan');
      expect(effective.selectedAdhan, 'adhan_makkah');
    });

    test('new user JSON round-trips alert types, selected adhan and city', () {
      const user = UserPrayerSettings(
        latitude: 52.52,
        longitude: 13.405,
        cityName: 'Berlin',
        method: 'MWL',
        asrJuristic: 'Standard',
        fajrAlert: 'silent',
        dhuhrAlert: 'adhan',
        asrAlert: 'beep',
        maghribAlert: 'adhan',
        ishaAlert: 'silent',
        selectedAdhan: 'adhan_madinah',
      );
      final parsed = UserPrayerSettings.tryParse(jsonEncode(user.toJson()));
      expect(parsed, isNotNull);
      expect(parsed!.cityName, 'Berlin');
      expect(parsed.fajrAlert, 'silent');
      expect(parsed.asrAlert, 'beep');
      expect(parsed.ishaAlert, 'silent');
      expect(parsed.selectedAdhan, 'adhan_madinah');
      // Partial settings stay partial in JSON.
      const partial = UserPrayerSettings(latitude: 1.0);
      expect(partial.toJson(), {'latitude': 1.0});
    });

    test('invalid user JSON and unknown method ids are ignored', () {
      expect(UserPrayerSettings.tryParse('not json'), isNull);
      expect(UserPrayerSettings.tryParse(''), isNull);
      expect(UserPrayerSettings.tryParse(null), isNull);
      final effective = EffectivePrayerSettings.resolve(
        user: const UserPrayerSettings(method: 'Diyanet', asrJuristic: 'X'),
      );
      expect(effective.method, PrayerMethod.mwl);
      expect(effective.asrJuristic, AsrJuristic.standard);
    });
  });

  group('adhanSchedule', () {
    test('alert types propagate per prayer and times match prayerTimes', () {
      const settings = EffectivePrayerSettings(
        latitude: 52.52,
        longitude: 13.405,
        cityName: 'Berlin',
        method: PrayerMethod.mwl,
        asrJuristic: AsrJuristic.standard,
        fajrAlert: 'silent',
        dhuhrAlert: 'adhan',
        asrAlert: 'beep',
        maghribAlert: 'adhan',
        ishaAlert: 'silent',
        selectedAdhan: 'adhan_makkah',
      );
      final date = DateTime(2026, 6, 21);
      final schedule = service.adhanSchedule(
        date: date,
        settings: settings,
        tzOffsetHours: 2.0,
      );
      expect(
        schedule.map((e) => e.name),
        ['fajr', 'dhuhr', 'asr', 'maghrib', 'isha'],
        reason: 'Python adhan_schedule excludes sunrise',
      );
      expect(
        schedule.map((e) => e.alertType),
        ['silent', 'adhan', 'beep', 'adhan', 'silent'],
      );
      final times = service.prayerTimes(
        date: date,
        latitude: 52.52,
        longitude: 13.405,
        tzOffsetHours: 2.0,
      );
      for (final entry in schedule) {
        expect(entry.timeIso, times.iso(entry.name));
      }
      expect(schedule.first.timeIso, '2026-06-21T02:35:00+02:00');
    });
  });

  test('fixAngle and fixHour wrap like the Python helpers', () {
    expect(PrayerService.fixAngle(370), 10);
    expect(PrayerService.fixAngle(-10), 350);
    expect(PrayerService.fixHour(25.5), 1.5);
    expect(PrayerService.fixHour(-1), 23);
  });
}
