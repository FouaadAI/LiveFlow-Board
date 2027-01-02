import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';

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

  group('Phase 2 lanes', () {
    HttpDaemonClient clientWith(MockClientHandler handler) {
      return HttpDaemonClient(
        baseUri: Uri.parse('http://127.0.0.1:45678'),
        token: 'token-abc',
        httpClient: MockClient(handler),
      );
    }

    Map<String, dynamic> laneAJson({required bool on}) => {
          'available': true,
          'state': on ? 'running' : 'off',
          'camera_on': on,
          'engine': 'openvino',
          'capture_engine': 'opencv',
          'reason': null,
          'fps_cap': 10,
          'frames_captured': 120,
          'frames_dropped': 3,
          'inference_count': 118,
          'events_emitted': 5,
          'active_tracks': 1,
          'metadata_history_enabled': false,
        };

    test('status parses the Phase 2 lane detail block', () async {
      final client = clientWith((request) async {
        return http.Response(
          jsonEncode({
            'status': 'ok',
            'request_id': 'srv-5',
            'daemon': {
              'version': '0.2.0',
              'pid': 4321,
              'started_at': '2027-01-01T00:00:00.000Z',
              'uptime_s': 9.0,
            },
            'degradation_level': 0,
            'domains': ['vision', 'system'],
            'capabilities': {
              'lanes': ['lane_a', 'lane_b'],
              'tools': <String>[],
            },
            'lanes': {
              'lane_a': laneAJson(on: true),
              'lane_b': {
                'available': true,
                'state': 'ready',
                'engine': 'rapidocr-onnx',
                'reason': null,
                'vlm': 'disabled',
                'queries': 2,
                'busy_answers': 0,
                'cache_entries': 4,
                'cache_hits': 1,
                'cache_misses': 1,
              },
            },
          }),
          200,
        );
      });
      final status = await client.status();
      expect(status.lanes, ['lane_a', 'lane_b']);
      final lanes = status.laneStates;
      expect(lanes, isNotNull);
      expect(lanes!.laneA.cameraOn, isTrue);
      expect(lanes.laneA.framesDropped, 3);
      expect(lanes.laneB.engine, 'rapidocr-onnx');
      expect(lanes.laneB.vlm, 'disabled');
      client.close();
    });

    test('startLaneA posts and parses the lane state', () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'status': 'ok',
            'request_id': 'srv-6',
            'lane_a': laneAJson(on: true),
          }),
          200,
        );
      });
      final state = await client.startLaneA();
      expect(captured.method, 'POST');
      expect(captured.url.path, '/v1/lanes/a/start');
      expect(state.cameraOn, isTrue);
      expect(state.state, 'running');
      client.close();
    });

    test('a 503 lane_unavailable maps to a typed DaemonException', () async {
      final client = clientWith((request) async {
        return http.Response(
          jsonEncode({
            'error': {
              'code': 'lane_unavailable',
              'message': 'no YOLO model configured',
            },
            'request_id': 'srv-7',
          }),
          503,
        );
      });
      await expectLater(
        client.startLaneA(),
        throwsA(isA<DaemonException>()
            .having((e) => e.isLaneUnavailable, 'isLaneUnavailable', isTrue)
            .having((e) => e.message, 'message', contains('YOLO'))),
      );
      client.close();
    });

    test('screenQuery sends the contract body and parses the answer',
        () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'request_id': 'req-9',
            'status': 'ok',
            'source': 'cache',
            'text': 'Hallo Welt',
            'blocks': [
              {
                'text': 'Hallo Welt',
                'bbox_norm': [0.1, 0.1, 0.5, 0.2],
                'confidence': 0.98,
              },
            ],
            'description': null,
            'elapsed_ms': 12.5,
            'cache_hit': true,
            'engine': 'rapidocr-onnx',
            'notes': <String>[],
          }),
          200,
        );
      });
      final result = await client.screenQuery(
        const ScreenQueryRequest(
          requestId: 'req-9',
          mode: 'roi',
          roi: {'x': 0, 'y': 0, 'width': 200, 'height': 100},
        ),
      );
      expect(captured.url.path, '/v1/screen/query');
      final sent = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(sent['type'], 'screen.query');
      expect(sent['mode'], 'roi');
      expect(sent['roi'], {'x': 0, 'y': 0, 'width': 200, 'height': 100});
      expect(sent['allow_vlm'], isTrue);
      expect(result.source, 'cache');
      expect(result.cacheHit, isTrue);
      expect(result.blocks.single.text, 'Hallo Welt');
      expect(result.blocks.single.confidence, 0.98);
      client.close();
    });

    test('listTools parses entries with availability', () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'status': 'ok',
            'request_id': 'srv-t1',
            'tools': [
              {
                'entry': {
                  'name': 'window_focus',
                  'version': 1,
                  'description': 'Bring a window to the foreground.',
                  'input_schema': {
                    'type': 'object',
                    'properties': {
                      'hwnd': {'type': 'integer'},
                    },
                  },
                  'risk_level': 'side_effect_confirm',
                  'dry_run_supported': false,
                  'timeout_ms': 2000,
                  'allowed_roots': <String>[],
                  'network': 'none',
                  'implementation': {
                    'kind': 'in_process',
                    'entry': 'liveflow_daemon.registry.tools:_window_focus',
                  },
                  'audit': true,
                },
                'available': true,
                'unavailable_reason': null,
              },
              {
                'entry': {
                  'name': 'shell_exec',
                  'version': 1,
                  'description': 'BLOCKED.',
                  'input_schema': {'type': 'object'},
                  'risk_level': 'blocked',
                  'dry_run_supported': false,
                  'timeout_ms': 1000,
                  'allowed_roots': <String>[],
                  'network': 'none',
                  'implementation': {'kind': 'in_process', 'entry': 'b:s'},
                  'audit': true,
                },
                'available': true,
                'unavailable_reason': null,
              },
            ],
          }),
          200,
        );
      });
      final tools = await client.listTools();
      expect(captured.url.path, '/v1/tools');
      expect(tools, hasLength(2));
      expect(tools.first.name, 'window_focus');
      expect(tools.first.needsConfirmation, isTrue);
      expect(tools.first.timeoutMs, 2000);
      expect(tools.last.isBlocked, isTrue);
      client.close();
    });

    test('invokeTool returns confirmation_required without a result',
        () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'tool': 'window_focus',
            'status': 'confirmation_required',
            'dry_run': false,
            'result': null,
            'error': null,
            'elapsed_ms': 1.5,
            'confirmation': {
              'id': 'conf-1',
              'tool': 'window_focus',
              'risk_level': 'side_effect_confirm',
              'params': {'hwnd': 101},
              'created_at': '2027-01-02T10:00:00.000Z',
              'expires_at': '2027-01-02T10:01:00.000Z',
              'status': 'pending',
            },
            'request_id': 'srv-t2',
          }),
          200,
        );
      });
      final result = await client.invokeTool('window_focus', {'hwnd': 101});
      expect(captured.url.path, '/v1/tools/window_focus/invoke');
      final sent = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(sent['params'], {'hwnd': 101});
      expect(sent['dry_run'], isFalse);
      expect(result.needsConfirmation, isTrue);
      expect(result.isOk, isFalse);
      expect(result.confirmation!.id, 'conf-1');
      expect(
        result.confirmation!.remainingAt(
          DateTime.parse('2027-01-02T10:00:30.000Z'),
        ),
        const Duration(seconds: 30),
      );
      client.close();
    });

    test('decideConfirmation posts the decision and parses the result',
        () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'tool': 'window_focus',
            'status': 'ok',
            'dry_run': false,
            'result': {'focused': true, 'hwnd': 101},
            'error': null,
            'elapsed_ms': 3.0,
            'confirmation': {
              'id': 'conf-1',
              'tool': 'window_focus',
              'risk_level': 'side_effect_confirm',
              'params': {'hwnd': 101},
              'created_at': '2027-01-02T10:00:00.000Z',
              'expires_at': '2027-01-02T10:01:00.000Z',
              'status': 'executed',
            },
            'request_id': 'srv-t3',
          }),
          200,
        );
      });
      final result =
          await client.decideConfirmation('conf-1', approve: true);
      expect(captured.url.path, '/v1/confirmations/conf-1');
      final sent = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(sent, {'decision': 'approve'});
      expect(result.isOk, isTrue);
      expect((result.result as Map<String, dynamic>)['focused'], isTrue);
      expect(result.confirmation!.status, 'executed');
      client.close();
    });

    test('a 410 decision maps to isConfirmationExpired', () async {
      final client = clientWith((request) async {
        return http.Response(
          jsonEncode({
            'tool': 'window_focus',
            'status': 'error',
            'dry_run': false,
            'result': null,
            'error': {
              'code': 'confirmation_expired',
              'message': 'the 60-second window has expired',
            },
            'elapsed_ms': 0.5,
            'confirmation': null,
            'request_id': 'srv-t4',
          }),
          410,
        );
      });
      await expectLater(
        client.decideConfirmation('conf-1', approve: true),
        throwsA(isA<DaemonException>()
            .having((e) => e.isConfirmationExpired, 'expired', isTrue)),
      );
      client.close();
    });

    test('panicStopLanes posts to /v1/panic', () async {
      late http.Request captured;
      final client = clientWith((request) async {
        captured = request;
        return http.Response(
          jsonEncode({'status': 'ok', 'request_id': 'srv-8', 'lanes': {}}),
          200,
        );
      });
      await client.panicStopLanes();
      expect(captured.method, 'POST');
      expect(captured.url.path, '/v1/panic');
      client.close();
    });

    test('events() decodes envelope events from a real WebSocket server',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final upgrade = server.first.then((request) async {
        expect(request.headers.value('authorization'), 'Bearer token-abc');
        final socket = await WebSocketTransformer.upgrade(request);
        socket.add(jsonEncode({
          'type': 'camera.detection',
          'domain': 'vision',
          'ts': '2027-01-01T00:00:00.000Z',
          'payload': {'track_id': 1, 'label': 'person'},
        }));
        await socket.close();
      });
      final client = HttpDaemonClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        token: 'token-abc',
      );
      final event = await client.events().first;
      expect(event.type, 'camera.detection');
      expect(event.domain, DaemonDomain.vision);
      expect(event.payload['label'], 'person');
      await upgrade;
      client.close();
      await server.close(force: true);
    });
  });
}
