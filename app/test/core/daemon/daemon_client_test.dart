import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';

void main() {
  group('HttpDaemonClient', () {
    HttpDaemonClient clientWith(MockClientHandler handler) {
      return HttpDaemonClient(
        baseUri: Uri.parse('http://127.0.0.1:45678'),
        token: 'secret-token',
        httpClient: MockClient(handler),
      );
    }

    test('health parses the daemon response and sends the auth header',
        () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'status': 'ok',
            'protocol': 1,
            'version': '0.1.0',
            'uptime_s': 12.5,
            'request_id': 'srv-1',
          }),
          200,
        );
      });
      final health = await client.health();
      expect(health.protocol, 1);
      expect(health.version, '0.1.0');
      expect(health.uptimeS, 12.5);
      expect(health.requestId, 'srv-1');
      expect(captured.headers['Authorization'], 'Bearer secret-token');
      expect(captured.headers['X-Request-Id'], isNotNull);
      expect(captured.url.path, '/v1/health');
      client.close();
    });

    test('status parses domains, degradation and empty capabilities',
        () async {
      final client = clientWith((request) async {
        return http.Response(
          jsonEncode({
            'status': 'ok',
            'request_id': 'srv-2',
            'daemon': {
              'version': '0.1.0',
              'pid': 1234,
              'started_at': '2027-01-01T00:00:00.000Z',
              'uptime_s': 3.25,
            },
            'degradation_level': 0,
            'domains': ['quran', 'vision', 'system'],
            'capabilities': {'lanes': <String>[], 'tools': <String>[]},
          }),
          200,
        );
      });
      final status = await client.status();
      expect(status.pid, 1234);
      expect(status.degradationLevel, 0);
      expect(status.domains, ['quran', 'vision', 'system']);
      expect(status.lanes, isEmpty);
      expect(status.tools, isEmpty);
      client.close();
    });

    test('a structured 401 maps to an unauthorized DaemonException',
        () async {
      final client = clientWith((request) async {
        return http.Response(
          jsonEncode({
            'error': {
              'code': 'unauthorized',
              'message': 'missing or invalid session token',
            },
            'request_id': 'srv-3',
          }),
          401,
        );
      });
      await expectLater(
        client.health(),
        throwsA(isA<DaemonException>()
            .having((e) => e.code, 'code', 'unauthorized')
            .having((e) => e.statusCode, 'statusCode', 401)
            .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue)),
      );
      client.close();
    });

    test('a non-JSON error body maps to bad_response', () async {
      final client = clientWith((request) async {
        return http.Response('<html>proxy error</html>', 502);
      });
      await expectLater(
        client.health(),
        throwsA(isA<DaemonException>()
            .having((e) => e.code, 'code', 'bad_response')),
      );
      client.close();
    });

    test('a refused connection maps to connection_failed', () async {
      final client = clientWith((request) async {
        throw http.ClientException('Connection refused');
      });
      await expectLater(
        client.health(),
        throwsA(isA<DaemonException>()
            .having((e) => e.code, 'code', 'connection_failed')),
      );
      client.close();
    });

    test('shutdown posts to /v1/shutdown', () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({'status': 'shutting_down', 'request_id': 'srv-4'}),
          200,
        );
      });
      await client.shutdown();
      expect(captured.method, 'POST');
      expect(captured.url.path, '/v1/shutdown');
      client.close();
    });
  });
}
