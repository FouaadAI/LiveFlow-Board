import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/i18n/i18n.dart';
import 'package:liveflow/core/services/briefing_composer.dart';
import 'package:liveflow/core/services/weather.dart';

/// Phase 4 weather widget: provider parsing, the cache-first
/// resolution rules (fresh cache wins without a request, stale cache
/// is the offline fallback, no invented values) and the composer
/// lines (value with age / honest unavailable / nothing while off).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OpenMeteoWeatherPort', () {
    test('parses the current-conditions answer', () async {
      final port = OpenMeteoWeatherPort(
        client: MockClient((request) async {
          expect(request.url.host, 'api.open-meteo.com');
          expect(request.url.queryParameters['latitude'], '52.52');
          return http.Response(
            jsonEncode({
              'current': {
                'temperature_2m': 7.4,
                'weather_code': 61,
                'wind_speed_10m': 14.0,
              },
            }),
            200,
          );
        }),
      );
      final now = await port.fetchCurrent(52.5244, 13.4105);
      expect(now, isNotNull);
      expect(now!.temperatureC, 7.4);
      expect(now.weatherCode, 61);
      expect(now.windKmh, 14.0);
    });

    test('failure shapes return null (offline, 500, garbage)', () async {
      final down = OpenMeteoWeatherPort(
        client: MockClient((_) async => http.Response('no', 500)),
      );
      expect(await down.fetchCurrent(52.5, 13.4), isNull);
      final garbage = OpenMeteoWeatherPort(
        client: MockClient((_) async => http.Response('{"x":1}', 200)),
      );
      expect(await garbage.fetchCurrent(52.5, 13.4), isNull);
    });
  });

  group('weatherConditionBucket', () {
    test('maps WMO codes to buckets, unknown stays unknown', () {
      expect(weatherConditionBucket(0), 'clear');
      expect(weatherConditionBucket(2), 'partly_cloudy');
      expect(weatherConditionBucket(3), 'overcast');
      expect(weatherConditionBucket(48), 'fog');
      expect(weatherConditionBucket(55), 'drizzle');
      expect(weatherConditionBucket(82), 'rain');
      expect(weatherConditionBucket(86), 'snow');
      expect(weatherConditionBucket(99), 'thunderstorm');
      expect(weatherConditionBucket(1234), 'unknown');
    });
  });

  group('WeatherService (cache-first)', () {
    final t0 = DateTime.utc(2026, 12, 30, 8);
    WeatherNow value(DateTime at, {double lat = 52.52, double lon = 13.41}) =>
        WeatherNow(
          temperatureC: 5,
          weatherCode: 3,
          windKmh: 10,
          fetchedAt: at,
          latitude: lat,
          longitude: lon,
        );

    Future<({WeatherService service, Map<String, String> kv, List<int> calls})>
        harness({WeatherNow? fetchResult, String? seedCache}) async {
      final kv = <String, String>{
        weatherCacheKey: ?seedCache,
      };
      final calls = <int>[];
      final port = _FakePort(fetchResult, calls);
      final service = WeatherService(
        port: port,
        readCache: (key) async => kv[key],
        writeCache: (key, value) async => kv[key] = value,
      );
      return (service: service, kv: kv, calls: calls);
    }

    test('fresh cache is used without any fetch', () async {
      final h = await harness(
        fetchResult: value(t0),
        seedCache: jsonEncode(
          value(t0.subtract(const Duration(hours: 1))).toJson(),
        ),
      );
      final result = await h.service.current(
        latitude: 52.52,
        longitude: 13.41,
        now: t0,
      );
      expect(result, isNotNull);
      expect(h.calls, isEmpty);
    });

    test('stale cache triggers a fetch and refreshes the cache', () async {
      final h = await harness(
        fetchResult: value(t0),
        seedCache: jsonEncode(
          value(t0.subtract(const Duration(hours: 9))).toJson(),
        ),
      );
      final result = await h.service.current(
        latitude: 52.52,
        longitude: 13.41,
        now: t0,
      );
      expect(result!.fetchedAt, t0);
      expect(h.calls, hasLength(1));
      final cached = WeatherNow.tryParse(h.kv[weatherCacheKey]);
      expect(cached!.fetchedAt, t0);
    });

    test('failed fetch falls back to the stale cache (age travels)', () async {
      final stale = value(t0.subtract(const Duration(hours: 9)));
      final h = await harness(
        fetchResult: null,
        seedCache: jsonEncode(stale.toJson()),
      );
      final result = await h.service.current(
        latitude: 52.52,
        longitude: 13.41,
        now: t0,
      );
      expect(result!.fetchedAt, stale.fetchedAt);
      expect(result.isFresh(t0), isFalse);
    });

    test('no cache + failed fetch = null; foreign-place cache is not '
        'passed off as local weather', () async {
      final h = await harness(fetchResult: null);
      expect(
        await h.service.current(latitude: 52.52, longitude: 13.41, now: t0),
        isNull,
      );
      final foreign = await harness(
        fetchResult: null,
        seedCache: jsonEncode(value(t0, lat: 33.51, lon: 36.29).toJson()),
      );
      expect(
        await foreign.service.current(
          latitude: 52.52,
          longitude: 13.41,
          now: t0,
        ),
        isNull,
      );
    });
  });

  group('BriefingComposer weather lines', () {
    late LiveFlowI18n i18n;

    setUpAll(() async {
      i18n = await LiveFlowI18n.load();
    });

    ComposedBriefing compose({
      required bool requested,
      WeatherNow? weather,
      required DateTime now,
    }) {
      return BriefingComposer.compose(
        BriefingInput(
          now: now,
          weatherRequested: requested,
          weather: weather,
        ),
        resolve: (key, [args]) => i18n.resolve(key, 'en', args: args),
        lang: 'en',
      );
    }

    test('widget off: no weather line at all', () {
      final now = DateTime(2026, 12, 30, 8);
      final result = compose(requested: false, now: now);
      expect(
        result.lines.where((l) => l.startsWith('Weather')),
        isEmpty,
      );
    });

    test('widget on + fresh value: weather line with condition', () {
      final now = DateTime(2026, 12, 30, 8);
      final result = compose(
        requested: true,
        now: now,
        weather: WeatherNow(
          temperatureC: 7.4,
          weatherCode: 61,
          windKmh: 12,
          fetchedAt: now.subtract(const Duration(minutes: 20)),
          latitude: 52.52,
          longitude: 13.41,
        ),
      );
      expect(result.lines, contains('Weather: 7 °C, rain'));
    });

    test('widget on + stale value: the age is part of the line', () {
      final now = DateTime(2026, 12, 30, 8);
      final result = compose(
        requested: true,
        now: now,
        weather: WeatherNow(
          temperatureC: 2,
          weatherCode: 71,
          windKmh: 5,
          fetchedAt: now.subtract(const Duration(hours: 9)),
          latitude: 52.52,
          longitude: 13.41,
        ),
      );
      expect(
        result.lines.singleWhere((l) => l.startsWith('Weather')),
        'Weather: 2 °C, snow (value from 9 h ago)',
      );
    });

    test('widget on + nothing available: honest unavailable line', () {
      final now = DateTime(2026, 12, 30, 8);
      final result = compose(requested: true, now: now);
      expect(
        result.lines,
        contains('Weather currently unavailable (offline and no saved value).'),
      );
    });
  });
}

class _FakePort implements WeatherPort {
  _FakePort(this.result, this.calls);

  final WeatherNow? result;
  final List<int> calls;

  @override
  Future<WeatherNow?> fetchCurrent(double latitude, double longitude) async {
    calls.add(1);
    return result;
  }
}
