/// HTTP client for the desktop daemon's loopback API (protocol v1).
///
/// The daemon is an own component (`desktop_daemon/` in the repo); the
/// app talks to it only through this client — it never imports daemon
/// code. Every request carries the per-start session token as a Bearer
/// header (never in the URL, never logged). Errors surface as
/// [DaemonException] with the daemon's structured error code so the UI
/// can be honest about what happened.
///
/// Phase 2 surface: Lane A start/stop, Lane B screen queries, the
/// lane-level PanicStop and the WebSocket event stream (`/v1/events`,
/// envelope events — see daemon_event.dart).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';

import 'package:http/http.dart' as http;

import 'daemon_event.dart';

/// Structured daemon failure: the daemon's own error code when it
/// answered, or a transport-level code (`connection_failed`,
/// `timeout`, `bad_response`) when it did not.
class DaemonException implements Exception {
  const DaemonException(this.code, this.message, {this.statusCode});

  final String code;
  final String message;
  final int? statusCode;

  bool get isUnauthorized => statusCode == 401 && code == 'unauthorized';

  /// The requested lane exists in the protocol but its adapters
  /// (camera/detector/screen/OCR) are not available on this machine.
  bool get isLaneUnavailable => statusCode == 503 && code == 'lane_unavailable';

  @override
  String toString() => 'DaemonException($code, $message, http=$statusCode)';
}

class DaemonHealth {
  const DaemonHealth({
    required this.protocol,
    required this.version,
    required this.uptimeS,
    required this.requestId,
  });

  final int protocol;
  final String version;
  final double uptimeS;
  final String requestId;
}

/// Lane A (camera) state — mirrors contracts/lane_a_state.schema.json.
/// [cameraOn] is the permanent privacy indicator (plan §5.5): it is
/// true exactly while frames are being captured.
class LaneAState {
  const LaneAState({
    required this.available,
    required this.state,
    required this.cameraOn,
    required this.engine,
    required this.captureEngine,
    required this.reason,
    required this.fpsCap,
    required this.framesCaptured,
    required this.framesDropped,
    required this.inferenceCount,
    required this.eventsEmitted,
    required this.activeTracks,
    required this.metadataHistoryEnabled,
  });

  factory LaneAState.fromJson(Map<String, dynamic> json) {
    int ints(String key) => (json[key] as num?)?.toInt() ?? 0;
    String? optString(String key) =>
        json[key] == null ? null : '${json[key]}';
    return LaneAState(
      available: json['available'] as bool? ?? false,
      state: '${json['state'] ?? 'unavailable'}',
      cameraOn: json['camera_on'] as bool? ?? false,
      engine: optString('engine'),
      captureEngine: optString('capture_engine'),
      reason: optString('reason'),
      fpsCap: (json['fps_cap'] as num?)?.toDouble() ?? 0,
      framesCaptured: ints('frames_captured'),
      framesDropped: ints('frames_dropped'),
      inferenceCount: ints('inference_count'),
      eventsEmitted: ints('events_emitted'),
      activeTracks: ints('active_tracks'),
      metadataHistoryEnabled:
          json['metadata_history_enabled'] as bool? ?? false,
    );
  }

  final bool available;

  /// off | running | unavailable | error
  final String state;
  final bool cameraOn;
  final String? engine;
  final String? captureEngine;

  /// Why the lane is unavailable / in error; null when all is well.
  final String? reason;
  final double fpsCap;
  final int framesCaptured;
  final int framesDropped;
  final int inferenceCount;
  final int eventsEmitted;
  final int activeTracks;
  final bool metadataHistoryEnabled;
}

/// Lane B (screen/ROI) state — mirrors contracts/lane_b_state.schema.json.
class LaneBState {
  const LaneBState({
    required this.available,
    required this.state,
    required this.engine,
    required this.reason,
    required this.vlm,
    required this.queries,
    required this.busyAnswers,
    required this.cacheEntries,
    required this.cacheHits,
    required this.cacheMisses,
  });

  factory LaneBState.fromJson(Map<String, dynamic> json) {
    int ints(String key) => (json[key] as num?)?.toInt() ?? 0;
    String? optString(String key) =>
        json[key] == null ? null : '${json[key]}';
    return LaneBState(
      available: json['available'] as bool? ?? false,
      state: '${json['state'] ?? 'unavailable'}',
      engine: optString('engine'),
      reason: optString('reason'),
      vlm: '${json['vlm'] ?? 'disabled'}',
      queries: ints('queries'),
      busyAnswers: ints('busy_answers'),
      cacheEntries: ints('cache_entries'),
      cacheHits: ints('cache_hits'),
      cacheMisses: ints('cache_misses'),
    );
  }

  final bool available;

  /// ready | busy | unavailable
  final String state;
  final String? engine;
  final String? reason;

  /// 'disabled' in Phase 2 (decision D5 — no VLM before the benchmark).
  final String vlm;
  final int queries;
  final int busyAnswers;
  final int cacheEntries;
  final int cacheHits;
  final int cacheMisses;
}

class DaemonLaneStates {
  const DaemonLaneStates({required this.laneA, required this.laneB});

  factory DaemonLaneStates.fromJson(Map<String, dynamic> json) {
    return DaemonLaneStates(
      laneA: LaneAState.fromJson(json['lane_a'] as Map<String, dynamic>),
      laneB: LaneBState.fromJson(json['lane_b'] as Map<String, dynamic>),
    );
  }

  final LaneAState laneA;
  final LaneBState laneB;
}

/// One Lane B request (contracts/screen_query_request.schema.json).
class ScreenQueryRequest {
  const ScreenQueryRequest({
    required this.requestId,
    required this.mode,
    this.roi,
    this.question,
    this.allowVlm = true,
  });

  /// roi | window | fullscreen
  final String mode;
  final String requestId;

  /// Required for mode=roi: {x, y, width, height} in desktop pixels.
  final Map<String, int>? roi;
  final String? question;
  final bool allowVlm;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': 'screen.query',
        'request_id': requestId,
        'mode': mode,
        'roi': roi,
        'question': question,
        'allow_vlm': allowVlm,
      };
}

class ScreenBlock {
  const ScreenBlock({
    required this.text,
    required this.bboxNorm,
    required this.confidence,
  });

  factory ScreenBlock.fromJson(Map<String, dynamic> json) {
    return ScreenBlock(
      text: '${json['text'] ?? ''}',
      bboxNorm: (json['bbox_norm'] as List<dynamic>? ?? const [])
          .map((v) => (v as num).toDouble())
          .toList(),
      confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
    );
  }

  final String text;
  final List<double> bboxNorm;
  final double confidence;
}

/// One Lane B answer (contracts/screen_query_response.schema.json).
/// [source] makes honestly visible which stage answered.
class ScreenQueryResult {
  const ScreenQueryResult({
    required this.requestId,
    required this.status,
    required this.source,
    required this.text,
    required this.blocks,
    required this.description,
    required this.elapsedMs,
    required this.cacheHit,
    required this.engine,
    required this.notes,
  });

  factory ScreenQueryResult.fromJson(Map<String, dynamic> json) {
    return ScreenQueryResult(
      requestId: '${json['request_id'] ?? ''}',
      status: '${json['status'] ?? 'error'}',
      source: '${json['source'] ?? 'none'}',
      text: json['text'] == null ? null : '${json['text']}',
      blocks: (json['blocks'] as List<dynamic>? ?? const [])
          .map((b) => ScreenBlock.fromJson(b as Map<String, dynamic>))
          .toList(),
      description:
          json['description'] == null ? null : '${json['description']}',
      elapsedMs: (json['elapsed_ms'] as num?)?.toDouble() ?? 0,
      cacheHit: json['cache_hit'] as bool? ?? false,
      engine: json['engine'] == null ? null : '${json['engine']}',
      notes: (json['notes'] as List<dynamic>? ?? const [])
          .map((n) => '$n')
          .toList(),
    );
  }

  final String requestId;

  /// ok | busy | timeout | error
  final String status;

  /// cache | ocr | vlm | none
  final String source;
  final String? text;
  final List<ScreenBlock> blocks;
  final String? description;
  final double elapsedMs;
  final bool cacheHit;
  final String? engine;
  final List<String> notes;
}

class DaemonStatusInfo {
  const DaemonStatusInfo({
    required this.version,
    required this.pid,
    required this.startedAt,
    required this.uptimeS,
    required this.degradationLevel,
    required this.domains,
    required this.lanes,
    required this.tools,
    required this.requestId,
    this.laneStates,
  });

  final String version;
  final int pid;
  final String startedAt;
  final double uptimeS;

  /// Resource-guard degradation level 0–3 (plan §6.5).
  final int degradationLevel;
  final List<String> domains;

  /// Honest capability surface: a lane is listed only when its
  /// adapters are actually available on this machine.
  final List<String> lanes;
  final List<String> tools;
  final String requestId;

  /// Per-lane detail (Phase 2); null when a Phase 1 daemon answers.
  final DaemonLaneStates? laneStates;
}

abstract class DaemonClient {
  Uri get baseUri;
  Future<DaemonHealth> health();
  Future<DaemonStatusInfo> status();
  Future<void> shutdown();

  /// Lane A: explicit camera start (the camera is OFF by default, D4).
  /// Throws a [DaemonException] with [DaemonException.isLaneUnavailable]
  /// when no camera/detector is available on this machine.
  Future<LaneAState> startLaneA();

  /// Lane A stop; idempotent on the daemon side.
  Future<LaneAState> stopLaneA();

  /// Lane B: one screen/ROI analysis (OCR-first, hash-cached).
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request);

  /// Lane-level PanicStop: both lanes stop immediately; the daemon
  /// process itself keeps running (the supervisor's full stop is a
  /// separate, stronger step).
  Future<void> panicStopLanes();

  /// The daemon's event stream (envelope events). Connects lazily on
  /// listen; the stream errors if the daemon is unreachable and ends
  /// when the subscription is cancelled or the daemon goes away.
  Stream<DaemonEvent> events();

  void close();
}

class HttpDaemonClient implements DaemonClient {
  HttpDaemonClient({
    required this.baseUri,
    required String token,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 3),
  })  : _token = token,
        _http = httpClient ?? http.Client();

  @override
  final Uri baseUri;
  final String _token;
  final http.Client _http;
  final Duration timeout;
  final Random _random = Random.secure();
  int _requestCounter = 0;

  String _nextRequestId() {
    _requestCounter += 1;
    final randomPart = _random.nextInt(1 << 32).toRadixString(16);
    return 'app-$_requestCounter-$randomPart';
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Duration? timeoutOverride,
    Map<String, dynamic>? jsonBody,
  }) async {
    final uri = baseUri.resolve(path);
    final headers = <String, String>{
      'Authorization': 'Bearer $_token',
      'X-Request-Id': _nextRequestId(),
    };
    String? encodedBody;
    if (jsonBody != null) {
      headers['Content-Type'] = 'application/json';
      encodedBody = jsonEncode(jsonBody);
    }
    final http.Response response;
    try {
      final future = method == 'GET'
          ? _http.get(uri, headers: headers)
          : _http.post(uri, headers: headers, body: encodedBody);
      response = await future.timeout(timeoutOverride ?? timeout);
    } on TimeoutException {
      throw DaemonException(
        'timeout',
        'daemon did not answer within ${timeout.inMilliseconds} ms',
      );
    } catch (error) {
      throw DaemonException('connection_failed', 'daemon unreachable: $error');
    }
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('response is not a JSON object');
      }
      body = decoded;
    } on FormatException {
      throw DaemonException(
        'bad_response',
        'daemon answered HTTP ${response.statusCode} with a non-JSON body',
        statusCode: response.statusCode,
      );
    }
    if (response.statusCode != 200) {
      final error = body['error'];
      if (error is Map<String, dynamic>) {
        throw DaemonException(
          '${error['code'] ?? 'daemon_error'}',
          '${error['message'] ?? 'daemon error'}',
          statusCode: response.statusCode,
        );
      }
      throw DaemonException(
        'daemon_error',
        'daemon answered HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    return body;
  }

  @override
  Future<DaemonHealth> health() async {
    final body = await _request('GET', '/v1/health');
    return DaemonHealth(
      protocol: (body['protocol'] as num).toInt(),
      version: '${body['version']}',
      uptimeS: (body['uptime_s'] as num).toDouble(),
      requestId: '${body['request_id']}',
    );
  }

  @override
  Future<DaemonStatusInfo> status() async {
    final body = await _request('GET', '/v1/status');
    final daemon = body['daemon'] as Map<String, dynamic>;
    final capabilities = body['capabilities'] as Map<String, dynamic>;
    List<String> strings(Object? raw) =>
        (raw as List<dynamic>? ?? const []).map((e) => '$e').toList();
    final lanesRaw = body['lanes'];
    return DaemonStatusInfo(
      version: '${daemon['version']}',
      pid: (daemon['pid'] as num).toInt(),
      startedAt: '${daemon['started_at']}',
      uptimeS: (daemon['uptime_s'] as num).toDouble(),
      degradationLevel: (body['degradation_level'] as num).toInt(),
      domains: strings(body['domains']),
      lanes: strings(capabilities['lanes']),
      tools: strings(capabilities['tools']),
      requestId: '${body['request_id']}',
      laneStates: lanesRaw is Map<String, dynamic> && lanesRaw.isNotEmpty
          ? DaemonLaneStates.fromJson(lanesRaw)
          : null,
    );
  }

  @override
  Future<void> shutdown() async {
    await _request('POST', '/v1/shutdown');
  }

  @override
  Future<LaneAState> startLaneA() async {
    final body = await _request('POST', '/v1/lanes/a/start');
    return LaneAState.fromJson(body['lane_a'] as Map<String, dynamic>);
  }

  @override
  Future<LaneAState> stopLaneA() async {
    final body = await _request('POST', '/v1/lanes/a/stop');
    return LaneAState.fromJson(body['lane_a'] as Map<String, dynamic>);
  }

  @override
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request) async {
    final body = await _request(
      'POST',
      '/v1/screen/query',
      jsonBody: request.toJson(),
      // Lane B may legitimately take seconds (OCR); the daemon itself
      // caps its answer at 30 s.
      timeoutOverride: const Duration(seconds: 35),
    );
    return ScreenQueryResult.fromJson(body);
  }

  @override
  Future<void> panicStopLanes() async {
    await _request('POST', '/v1/panic');
  }

  @override
  Stream<DaemonEvent> events() {
    late StreamController<DaemonEvent> controller;
    io.WebSocket? socket;
    StreamSubscription<dynamic>? subscription;
    controller = StreamController<DaemonEvent>(
      onListen: () async {
        try {
          final wsUri = baseUri.replace(
            scheme: baseUri.scheme == 'https' ? 'wss' : 'ws',
            path: '/v1/events',
          );
          socket = await io.WebSocket.connect(
            wsUri.toString(),
            headers: {'Authorization': 'Bearer $_token'},
          );
        } catch (error) {
          if (!controller.isClosed) {
            controller.addError(
              DaemonException(
                'connection_failed',
                'event stream unreachable: $error',
              ),
            );
            await controller.close();
          }
          return;
        }
        subscription = socket!.listen(
          (dynamic message) {
            if (message is String && !controller.isClosed) {
              try {
                controller.add(DaemonEvent.decode(message));
              } on FormatException {
                // A malformed frame must not kill the stream; the
                // daemon's contract tests pin the wire shape.
              }
            }
          },
          onError: (Object error) {
            if (!controller.isClosed) controller.addError(error);
          },
          onDone: () {
            if (!controller.isClosed) controller.close();
          },
        );
      },
      onCancel: () async {
        await subscription?.cancel();
        await socket?.close();
      },
    );
    return controller.stream;
  }

  @override
  void close() => _http.close();
}
