import 'package:flutter_test/flutter_test.dart';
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

  test('fixAngle and fixHour wrap like the Python helpers', () {
    expect(PrayerService.fixAngle(370), 10);
    expect(PrayerService.fixAngle(-10), 350);
    expect(PrayerService.fixHour(25.5), 1.5);
    expect(PrayerService.fixHour(-1), 23);
  });
}
