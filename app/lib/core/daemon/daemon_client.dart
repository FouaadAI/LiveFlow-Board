/// HTTP client for the desktop daemon's loopback API (protocol v1).
///
/// The daemon is an own component (`desktop_daemon/` in the repo); the
/// app talks to it only through this client — it never imports daemon
/// code. Every request carries the per-start session token as a Bearer
/// header (never in the URL, never logged). Errors surface as
/// [DaemonException] with the daemon's structured error code so the UI
/// can be honest about what happened.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

/// Structured daemon failure: the daemon's own error code when it
/// answered, or a transport-level code (`connection_failed`,
/// `timeout`, `bad_response`) when it did not.
class DaemonException implements Exception {
  const DaemonException(this.code, this.message, {this.statusCode});

  final String code;
  final String message;
  final int? statusCode;

  bool get isUnauthorized => statusCode == 401 && code == 'unauthorized';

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
  });

  final String version;
  final int pid;
  final String startedAt;
  final double uptimeS;

  /// Resource-guard degradation level 0–3 (plan §6.5).
  final int degradationLevel;
  final List<String> domains;

  /// Honest capability surface: empty until the lanes (Phase 2/4) and
  /// the tool registry (Phase 3) actually exist.
  final List<String> lanes;
  final List<String> tools;
  final String requestId;
}

abstract class DaemonClient {
  Uri get baseUri;
  Future<DaemonHealth> health();
  Future<DaemonStatusInfo> status();
  Future<void> shutdown();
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
  }) async {
    final uri = baseUri.resolve(path);
    final headers = <String, String>{
      'Authorization': 'Bearer $_token',
      'X-Request-Id': _nextRequestId(),
    };
    final http.Response response;
    try {
      final future = method == 'GET'
          ? _http.get(uri, headers: headers)
          : _http.post(uri, headers: headers);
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
    );
  }

  @override
  Future<void> shutdown() async {
    await _request('POST', '/v1/shutdown');
  }

  @override
  void close() => _http.close();
}
