/// Optional weather for the morning briefing (Phase 4).
///
/// The widget is OFF by default (`AppSettings.weatherEnabled`): while
/// off, no request is made at all. While on, the briefing asks
/// [WeatherPort] for the CURRENT conditions at the prayer-location
/// coordinates and caches the answer in the `update_state` KV store
/// under [weatherCacheKey], timestamped. Display rule (honesty): the
/// briefing shows the value WITH its age; a fetch failure falls back
/// to the cache (age shown) or to an explicit "unavailable" line —
/// never to an invented or silently stale value.
///
/// Provider: Open-Meteo (https://open-meteo.com), a keyless weather
/// API whose terms allow free use with attribution; the request
/// carries only the two coordinates (rounded to 2 decimals), no
/// account, no identifier. This is one of the internet uses Fouaad's
/// Phase-4 work order explicitly allows (optional, switchable-off
/// weather with an offline fallback); it is NOT a cloud-LLM/AI API.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

/// KV key of the weather cache document.
const String weatherCacheKey = 'weather.cache';

/// A cached/fetched value counts as fresh for this long; older values
/// are still shown (with their age) when a refresh fails.
const Duration weatherFreshFor = Duration(hours: 3);

/// Current conditions at a place, with the moment they were fetched.
class WeatherNow {
  const WeatherNow({
    required this.temperatureC,
    required this.weatherCode,
    required this.windKmh,
    required this.fetchedAt,
    required this.latitude,
    required this.longitude,
  });

  final double temperatureC;

  /// WMO weather code (Open-Meteo `weather_code`).
  final int weatherCode;
  final double windKmh;
  final DateTime fetchedAt;
  final double latitude;
  final double longitude;

  Duration age(DateTime now) => now.difference(fetchedAt);

  bool isFresh(DateTime now) => age(now) <= weatherFreshFor;

  /// Same place, roughly: coordinates within ~5 km count as the same
  /// location for cache purposes (the prayer place rarely moves).
  bool matchesPlace(double lat, double lon) =>
      (latitude - lat).abs() <= 0.05 && (longitude - lon).abs() <= 0.05;

  Map<String, Object?> toJson() => {
        'temperatureC': temperatureC,
        'weatherCode': weatherCode,
        'windKmh': windKmh,
        'fetchedAt': fetchedAt.toUtc().toIso8601String(),
        'latitude': latitude,
        'longitude': longitude,
      };

  static WeatherNow? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final temp = decoded['temperatureC'];
      final code = decoded['weatherCode'];
      final wind = decoded['windKmh'];
      final at = decoded['fetchedAt'];
      final lat = decoded['latitude'];
      final lon = decoded['longitude'];
      if (temp is! num || code is! num || wind is! num) return null;
      if (at is! String || lat is! num || lon is! num) return null;
      final parsed = DateTime.tryParse(at);
      if (parsed == null) return null;
      return WeatherNow(
        temperatureC: temp.toDouble(),
        weatherCode: code.toInt(),
        windKmh: wind.toDouble(),
        fetchedAt: parsed,
        latitude: lat.toDouble(),
        longitude: lon.toDouble(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// The i18n key suffix for a WMO weather code's condition bucket
/// (`briefing.weather_<bucket>`). Unknown codes fall into 'unknown',
/// whose text says the condition is not described — never a guess.
String weatherConditionBucket(int weatherCode) => switch (weatherCode) {
      0 => 'clear',
      1 || 2 => 'partly_cloudy',
      3 => 'overcast',
      45 || 48 => 'fog',
      51 || 53 || 55 || 56 || 57 => 'drizzle',
      61 || 63 || 65 || 66 || 67 || 80 || 81 || 82 => 'rain',
      71 || 73 || 75 || 77 || 85 || 86 => 'snow',
      95 || 96 || 99 => 'thunderstorm',
      _ => 'unknown',
    };

/// Port for the current-conditions fetch (fakeable in tests).
abstract class WeatherPort {
  /// Current conditions at ([latitude], [longitude]), or null when
  /// the fetch failed (offline, provider error, malformed answer).
  Future<WeatherNow?> fetchCurrent(double latitude, double longitude);
}

/// Open-Meteo implementation (keyless GET, coordinates only).
class OpenMeteoWeatherPort implements WeatherPort {
  OpenMeteoWeatherPort({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  @override
  Future<WeatherNow?> fetchCurrent(double latitude, double longitude) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': latitude.toStringAsFixed(2),
      'longitude': longitude.toStringAsFixed(2),
      'current': 'temperature_2m,weather_code,wind_speed_10m',
      'forecast_days': '1',
    });
    try {
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final current = decoded['current'];
      if (current is! Map<String, dynamic>) return null;
      final temp = current['temperature_2m'];
      final code = current['weather_code'];
      final wind = current['wind_speed_10m'];
      if (temp is! num || code is! num || wind is! num) return null;
      return WeatherNow(
        temperatureC: temp.toDouble(),
        weatherCode: code.toInt(),
        windKmh: wind.toDouble(),
        fetchedAt: DateTime.now(),
        latitude: latitude,
        longitude: longitude,
      );
    } catch (_) {
      // Offline / timeout / malformed: the caller falls back to the
      // cache or the honest unavailable line.
      return null;
    }
  }
}

/// Cache-first weather resolution for the briefing: a FRESH cache
/// entry for the same place is used without any request; otherwise a
/// fetch is attempted and cached; a failed fetch falls back to the
/// (stale) cache entry; no cache at all yields null (the briefing
/// then shows the unavailable line — but only when the widget is on).
class WeatherService {
  WeatherService({
    required this.port,
    required this.readCache,
    required this.writeCache,
  });

  final WeatherPort port;

  /// KV read (AppDatabase.getUpdateState shape).
  final Future<String?> Function(String key) readCache;

  /// KV write (AppDatabase.setUpdateState shape).
  final Future<void> Function(String key, String value) writeCache;

  Future<WeatherNow?> current({
    required double latitude,
    required double longitude,
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    WeatherNow? cached;
    try {
      cached = WeatherNow.tryParse(await readCache(weatherCacheKey));
    } catch (_) {
      cached = null;
    }
    if (cached != null &&
        cached.matchesPlace(latitude, longitude) &&
        cached.isFresh(at)) {
      return cached;
    }
    final fetched = await port.fetchCurrent(latitude, longitude);
    if (fetched != null) {
      try {
        await writeCache(weatherCacheKey, jsonEncode(fetched.toJson()));
      } catch (_) {
        // A failed cache write must not lose the fetched value.
      }
      return fetched;
    }
    return cached != null && cached.matchesPlace(latitude, longitude)
        ? cached
        : null;
  }
}
