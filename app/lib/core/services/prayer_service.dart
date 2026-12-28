import 'dart:math' as math;

/// Prayer-time calculation: an exact Dart port of the Python reference
/// (`modules/sacred_islam.py`, `prayer_times` and its astronomy helpers).
///
/// Solar declination + equation of time (PrayTimes-style formulas), standard
/// angles MWL/ISNA/Egypt/Karachi, Asr shadow factor 1 (Standard) or 2
/// (Hanafi), sunrise/sunset with the 0.833 deg refraction altitude plus a
/// per-site elevation correction, and the PrayTimes AngleBased night-portion
/// fallback for high latitudes where the sun never reaches a twilight angle.
/// Pure astronomy: no database, no network. Accuracy reference: +/-2 min.
class PrayerMethod {
  const PrayerMethod(this.id, this.fajrAngle, this.ishaAngle);

  final String id;
  final double fajrAngle;
  final double ishaAngle;

  static const PrayerMethod mwl = PrayerMethod('MWL', 18.0, 17.0);
  static const PrayerMethod isna = PrayerMethod('ISNA', 15.0, 15.0);
  static const PrayerMethod egypt = PrayerMethod('Egypt', 19.5, 17.5);
  static const PrayerMethod karachi = PrayerMethod('Karachi', 18.0, 18.0);

  static const List<PrayerMethod> all = [mwl, isna, egypt, karachi];

  static PrayerMethod byId(String id) {
    for (final method in all) {
      if (method.id == id) return method;
    }
    throw ArgumentError(
      "unknown method '$id', expected one of ${all.map((m) => m.id).toList()}",
    );
  }
}

/// Asr juristic school: shadow factor 1 (Standard) or 2 (Hanafi).
class AsrJuristic {
  const AsrJuristic(this.id, this.shadowFactor);

  final String id;
  final double shadowFactor;

  static const AsrJuristic standard = AsrJuristic('Standard', 1.0);
  static const AsrJuristic hanafi = AsrJuristic('Hanafi', 2.0);

  static const List<AsrJuristic> all = [standard, hanafi];

  static AsrJuristic byId(String id) {
    for (final asr in all) {
      if (asr.id == id) return asr;
    }
    throw ArgumentError(
      "unknown asr juristic '$id', expected one of ${all.map((a) => a.id).toList()}",
    );
  }
}

/// One day of prayer times in local clock time.
///
/// Times are exposed as minutes since local midnight (already rounded to the
/// nearest minute, exactly like the Python `_hours_to_clock`) and as ISO
/// strings with the numeric UTC offset, e.g. `2026-12-06T05:29:00+01:00`.
class PrayerTimes {
  const PrayerTimes({
    required this.date,
    required this.tzOffsetHours,
    required this.minutesByName,
  });

  /// The calendar date the times belong to (time fields are ignored).
  final DateTime date;

  /// UTC offset of the result clock, in hours (may be fractional).
  final double tzOffsetHours;

  /// Prayer name -> minutes since local midnight, in day order:
  /// fajr, sunrise, dhuhr, asr, maghrib, isha.
  final Map<String, int> minutesByName;

  static const List<String> order = [
    'fajr',
    'sunrise',
    'dhuhr',
    'asr',
    'maghrib',
    'isha',
  ];

  int minutesOf(String name) {
    final value = minutesByName[name];
    if (value == null) throw ArgumentError("unknown prayer '$name'");
    return value;
  }

  int get fajr => minutesOf('fajr');
  int get sunrise => minutesOf('sunrise');
  int get dhuhr => minutesOf('dhuhr');
  int get asr => minutesOf('asr');
  int get maghrib => minutesOf('maghrib');
  int get isha => minutesOf('isha');

  /// `HH:mm` local clock string for one prayer.
  String clock(String name) {
    final minutes = minutesOf(name);
    final h = (minutes ~/ 60).toString().padLeft(2, '0');
    final m = (minutes % 60).toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// ISO string with numeric UTC offset, mirroring the Python return value,
  /// e.g. `2026-06-21T05:29:00+02:00`.
  String iso(String name) {
    final day =
        '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
    return '${day}T${clock(name)}:00${_formatOffset(tzOffsetHours)}';
  }

  Map<String, String> toIsoMap() => {
        for (final name in order) name: iso(name),
      };

  static String _formatOffset(double tz) {
    final sign = tz < 0 ? '-' : '+';
    final absTz = tz.abs();
    final hours = absTz.floor();
    final minutes = ((absTz - hours) * 60).round();
    return '$sign${hours.toString().padLeft(2, '0')}:'
        '${minutes.toString().padLeft(2, '0')}';
  }
}

class PrayerService {
  const PrayerService();

  /// Refraction (34') + solar radius (16') in degrees.
  static const double riseSetAngle = 0.833;

  static double _deg2rad(double deg) => deg * math.pi / 180.0;
  static double _rad2deg(double rad) => rad * 180.0 / math.pi;

  static double fixAngle(double a) => a % 360.0;
  static double fixHour(double h) => h % 24.0;

  /// Julian day at 0h UT for a Gregorian date.
  static double julian(int year, int month, int day) {
    var y = year;
    var m = month;
    if (m <= 2) {
      y -= 1;
      m += 12;
    }
    final a = y ~/ 100;
    final b = 2 - a + a ~/ 4;
    return (365.25 * (y + 4716)).truncateToDouble() +
        (30.6001 * (m + 1)).truncateToDouble() +
        day +
        b -
        1524.5;
  }

  /// Returns (declination_deg, equation_of_time_hours) for a Julian day.
  static ({double declination, double equationOfTime}) sunPosition(double jd) {
    final d = jd - 2451545.0;
    final g = _deg2rad(fixAngle(357.529 + 0.98560028 * d));
    final q = fixAngle(280.459 + 0.98564736 * d);
    final l = _deg2rad(
      fixAngle(q + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g)),
    );
    final e = _deg2rad(23.439 - 0.00000036 * d);
    final decl = _rad2deg(math.asin(math.sin(e) * math.sin(l)));
    final ra =
        _rad2deg(math.atan2(math.cos(e) * math.sin(l), math.cos(l))) / 15.0;
    var eqt = q / 15.0 - fixHour(ra);
    // Re-center eqt into (-12, +12] hours.
    if (eqt <= -12.0) {
      eqt += 24.0;
    } else if (eqt > 12.0) {
      eqt -= 24.0;
    }
    return (declination: decl, equationOfTime: eqt);
  }

  static double _midDay(double jd) => fixHour(12.0 - sunPosition(jd).equationOfTime);

  /// Hours (local-solar scale) when the sun reaches [angleDeg] depression.
  ///
  /// Throws a [StateError] with message `sun_never_reaches_angle` when the
  /// sun never reaches the angle on that day (the Python `ValueError`).
  static double sunAngleTime(
    double jd,
    double angleDeg,
    double estimateH,
    double lat, {
    required bool before,
  }) {
    final decl = sunPosition(jd + estimateH / 24.0).declination;
    final noon = _midDay(jd + estimateH / 24.0);
    final cosH = (-math.sin(_deg2rad(angleDeg)) -
            math.sin(_deg2rad(decl)) * math.sin(_deg2rad(lat))) /
        (math.cos(_deg2rad(decl)) * math.cos(_deg2rad(lat)));
    if (cosH < -1.0 || cosH > 1.0) {
      throw StateError('sun_never_reaches_angle');
    }
    final v = _rad2deg(math.acos(cosH)) / 15.0;
    return before ? noon - v : noon + v;
  }

  static double _asrTime(
    double jd,
    double shadowFactor,
    double estimateH,
    double lat,
  ) {
    final decl = sunPosition(jd + estimateH / 24.0).declination;
    final delta = _deg2rad((lat - decl).abs());
    // Altitude of the sun for Asr: arctan(1 / (factor + tan(|lat - decl|))).
    final angle = -_rad2deg(math.atan(1.0 / (shadowFactor + math.tan(delta))));
    return sunAngleTime(jd, angle, estimateH, lat, before: false);
  }

  /// Rounds an hour value to the nearest minute, like the Python
  /// `_hours_to_clock`, and returns minutes since midnight.
  static int _hoursToMinutes(double t) {
    final fixed = fixHour(t + 0.5 / 60.0);
    var hour = fixed.floor();
    var minute = ((fixed - hour) * 60.0).round();
    if (minute == 60) {
      hour += 1;
      minute = 0;
    }
    return (hour % 24) * 60 + minute;
  }

  /// Astronomical prayer times for one day; exact port of the Python
  /// `prayer_times`.
  ///
  /// [tzOffsetHours] is the UTC offset of the result clock and is required
  /// here so the calculation stays deterministic and offline (the Python
  /// default of the host offset is the caller's job; the UI passes the
  /// device offset). [elevationM] corrects the rise/set angle.
  PrayerTimes prayerTimes({
    required DateTime date,
    required double latitude,
    required double longitude,
    PrayerMethod method = PrayerMethod.mwl,
    AsrJuristic asr = AsrJuristic.standard,
    required double tzOffsetHours,
    double elevationM = 0.0,
  }) {
    if (latitude.isNaN || latitude < -90.0 || latitude > 90.0) {
      throw ArgumentError('latitude must be number in -90..90');
    }
    if (longitude.isNaN || longitude < -180.0 || longitude > 180.0) {
      throw ArgumentError('longitude must be number in -180..180');
    }
    if (tzOffsetHours.isNaN) {
      throw ArgumentError('tz_offset_hours must be number');
    }
    if (elevationM.isNaN || elevationM < 0) {
      throw ArgumentError('elevation_m must be non-negative number');
    }

    final jd = julian(date.year, date.month, date.day) - longitude / (15.0 * 24.0);
    final elevationCorrection =
        elevationM > 0 ? 0.0347 * math.sqrt(elevationM) : 0.0;
    final riseAngle = riseSetAngle + elevationCorrection;

    // Sunrise/sunset first - they anchor the high-latitude fallback.
    final double sunrise;
    final double sunset;
    try {
      sunrise = sunAngleTime(jd, riseAngle, 6.0, latitude, before: true);
      sunset = sunAngleTime(jd, riseAngle, 18.0, latitude, before: false);
    } on StateError catch (exc) {
      throw StateError('prayer times not computable: ${exc.message}');
    }

    double nightDuration() {
      double sunriseNext;
      try {
        sunriseNext =
            sunAngleTime(jd + 1.0, riseAngle, 6.0, latitude, before: true);
      } on StateError {
        sunriseNext = sunrise + 24.0;
      }
      final night = fixHour(sunriseNext - sunset);
      return night > 0 ? night : night + 24.0;
    }

    // Night-portion fallback (PrayTimes AngleBased): the portion of the
    // night is angle/60 of the sunset->sunrise span.
    double nightPortionAngleTime(double angle, {required bool before}) {
      final portionH = nightDuration() * (angle / 60.0);
      if (before) return fixHour(sunrise - portionH);
      return fixHour(sunset + portionH);
    }

    double safeAngleTime(double angle, double est, {required bool before}) {
      try {
        return sunAngleTime(jd, angle, est, latitude, before: before);
      } on StateError {
        return nightPortionAngleTime(angle, before: before);
      }
    }

    final fajr = safeAngleTime(method.fajrAngle, 5.0, before: true);
    final dhuhr = _midDay(jd);
    final asrT = _asrTime(jd, asr.shadowFactor, 13.0, latitude);
    final isha = safeAngleTime(method.ishaAngle, 18.0, before: false);

    // Adjust to the local clock (timezone - longitude correction,
    // PrayTimes rule). Dhuhr carries the Python +1 minute adjustment.
    final adj = tzOffsetHours - longitude / 15.0;
    final values = <String, double>{
      'fajr': fajr,
      'sunrise': sunrise,
      'dhuhr': dhuhr + 1.0 / 60.0,
      'asr': asrT,
      'maghrib': sunset,
      'isha': isha,
    };
    return PrayerTimes(
      date: DateTime(date.year, date.month, date.day),
      tzOffsetHours: tzOffsetHours,
      minutesByName: {
        for (final entry in values.entries)
          entry.key: _hoursToMinutes(entry.value + adj),
      },
    );
  }

  /// Convenience wrapper taking the Python method/Asr names as strings.
  PrayerTimes prayerTimesByName({
    required DateTime date,
    required double latitude,
    required double longitude,
    String method = 'MWL',
    String asr = 'Standard',
    required double tzOffsetHours,
    double elevationM = 0.0,
  }) {
    return prayerTimes(
      date: date,
      latitude: latitude,
      longitude: longitude,
      method: PrayerMethod.byId(method),
      asr: AsrJuristic.byId(asr),
      tzOffsetHours: tzOffsetHours,
      elevationM: elevationM,
    );
  }
}
