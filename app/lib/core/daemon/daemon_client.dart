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
///
/// Phase 3 surface: the tool registry (`/v1/tools`), invocations
/// through the daemon's policy gate (`/v1/tools/{name}/invoke`) and
/// the 60-second confirmation flow (`/v1/confirmations/{id}`). A
/// `side_effect_confirm` invocation returns a [ToolResult] with
/// status `confirmation_required` and runs NOTHING until the app
/// sends the user's decision via [DaemonClient.decideConfirmation].
///
/// Phase 4 surface: Lane C (background screen scanner) start/stop,
/// manual scans (`/v1/screen/scan`), the scan index search
/// (`/v1/screen/index/search`) and the resource-guard snapshot in
/// the status response. Both `lanes.lane_c` and `resources` are
/// optional on the wire so a pre-Phase-4 daemon still parses.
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

  /// The confirmation was decided after its 60-second window; the
  /// daemon executed nothing (expiry is a denial, decision D3).
  bool get isConfirmationExpired =>
      statusCode == 410 && code == 'confirmation_expired';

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

/// Lane C (background screen scanner) state — mirrors
/// contracts/lane_c_state.schema.json (Phase 4).
class LaneCState {
  const LaneCState({
    required this.available,
    required this.state,
    required this.captureEngine,
    required this.ocrEngine,
    required this.reason,
    required this.scansCompleted,
    required this.quietTicks,
    required this.tilesScanned,
    required this.findingsTotal,
    required this.indexEntries,
    required this.indexBytes,
    required this.lastScanAt,
    required this.lastFrameHash,
    required this.pausedByGuard,
  });

  factory LaneCState.fromJson(Map<String, dynamic> json) {
    int ints(String key) => (json[key] as num?)?.toInt() ?? 0;
    String? optString(String key) =>
        json[key] == null ? null : '${json[key]}';
    return LaneCState(
      available: json['available'] as bool? ?? false,
      state: '${json['state'] ?? 'unavailable'}',
      captureEngine: optString('capture_engine'),
      ocrEngine: optString('ocr_engine'),
      reason: optString('reason'),
      scansCompleted: ints('scans_completed'),
      quietTicks: ints('quiet_ticks'),
      tilesScanned: ints('tiles_scanned'),
      findingsTotal: ints('findings_total'),
      indexEntries: ints('index_entries'),
      indexBytes: ints('index_bytes'),
      lastScanAt: optString('last_scan_at'),
      lastFrameHash: optString('last_frame_hash'),
      pausedByGuard: json['paused_by_guard'] as bool? ?? false,
    );
  }

  final bool available;

  /// off | scanning | paused | unavailable | error
  final String state;
  final String? captureEngine;
  final String? ocrEngine;

  /// Why the lane is unavailable / in error; null when all is well.
  final String? reason;
  final int scansCompleted;
  final int quietTicks;
  final int tilesScanned;
  final int findingsTotal;
  final int indexEntries;
  final int indexBytes;

  /// ISO timestamp of the last completed scan; null before the first.
  final String? lastScanAt;
  final String? lastFrameHash;

  /// True while the resource guard (level >= 1) holds the loop.
  final bool pausedByGuard;
}

/// Resource-guard snapshot from the status response (Phase 4) —
/// mirrors the `resources` object in
/// contracts/status_response.schema.json. A percent is null when
/// the sampler cannot measure it on this platform; unknown is
/// reported, never estimated.
class ResourceInfo {
  const ResourceInfo({
    required this.cpuPercent,
    required this.ramPercent,
    required this.gpuPercent,
    required this.level,
    required this.levelSince,
    required this.sampler,
  });

  factory ResourceInfo.fromJson(Map<String, dynamic> json) {
    double? optDouble(String key) => (json[key] as num?)?.toDouble();
    return ResourceInfo(
      cpuPercent: optDouble('cpu_percent'),
      ramPercent: optDouble('ram_percent'),
      gpuPercent: optDouble('gpu_percent'),
      level: (json['level'] as num?)?.toInt() ?? 0,
      levelSince:
          json['level_since'] == null ? null : '${json['level_since']}',
      sampler: '${json['sampler'] ?? ''}',
    );
  }

  final double? cpuPercent;
  final double? ramPercent;
  final double? gpuPercent;

  /// Degradation level 0–3; mirrors DaemonStatusInfo.degradationLevel.
  final int level;

  /// ISO timestamp since which [level] has been in effect.
  final String? levelSince;
  final String sampler;
}

class DaemonLaneStates {
  const DaemonLaneStates({required this.laneA, required this.laneB, this.laneC});

  factory DaemonLaneStates.fromJson(Map<String, dynamic> json) {
    final laneC = json['lane_c'];
    return DaemonLaneStates(
      laneA: LaneAState.fromJson(json['lane_a'] as Map<String, dynamic>),
      laneB: LaneBState.fromJson(json['lane_b'] as Map<String, dynamic>),
      // lane_c is absent when a pre-Phase-4 daemon answers.
      laneC: laneC is Map<String, dynamic> ? LaneCState.fromJson(laneC) : null,
    );
  }

  final LaneAState laneA;
  final LaneBState laneB;

  /// Lane C detail (Phase 4); null when an older daemon answers.
  final LaneCState? laneC;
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

/// One classified tile finding of a Lane C scan. [kind] comes from
/// keyword heuristics over the OCR text — a heuristic label, not
/// UI understanding (the contract says so, and the panel repeats it).
class ScreenFinding {
  const ScreenFinding({
    required this.col,
    required this.row,
    required this.kind,
    required this.textExcerpt,
    required this.confidence,
  });

  factory ScreenFinding.fromJson(Map<String, dynamic> json) {
    final tile = json['tile'] as Map<String, dynamic>? ?? const {};
    return ScreenFinding(
      col: (tile['col'] as num?)?.toInt() ?? 0,
      row: (tile['row'] as num?)?.toInt() ?? 0,
      kind: '${json['kind'] ?? 'unknown'}',
      textExcerpt: '${json['text_excerpt'] ?? ''}',
      confidence: (json['confidence'] as num?)?.toDouble(),
    );
  }

  final int col;
  final int row;

  /// text | dialog | error | input | unknown
  final String kind;
  final String textExcerpt;

  /// OCR confidence when the engine reported one; null otherwise.
  final double? confidence;
}

/// One completed Lane C full-screen scan — mirrors
/// contracts/screen_scan.schema.json. This is the payload of the
/// `screen.scan` event (domain vision) and the `scan` member of
/// the POST /v1/screen/scan response.
class ScreenScan {
  const ScreenScan({
    required this.scanId,
    required this.frameHash,
    required this.tilesChanged,
    required this.tilesTotal,
    required this.findings,
    required this.fullTextRef,
  });

  factory ScreenScan.fromJson(Map<String, dynamic> json) {
    return ScreenScan(
      scanId: (json['scan_id'] as num?)?.toInt() ?? 0,
      frameHash: '${json['frame_hash'] ?? ''}',
      tilesChanged: (json['tiles_changed'] as num?)?.toInt() ?? 0,
      tilesTotal: (json['tiles_total'] as num?)?.toInt() ?? 0,
      findings: (json['findings'] as List<dynamic>? ?? const [])
          .map((f) => ScreenFinding.fromJson(f as Map<String, dynamic>))
          .toList(),
      fullTextRef: (json['full_text_ref'] as num?)?.toInt(),
    );
  }

  final int scanId;
  final String frameHash;
  final int tilesChanged;
  final int tilesTotal;
  final List<ScreenFinding> findings;

  /// The scan_id under which the full per-tile text lives in the
  /// daemon index; null when nothing was indexed.
  final int? fullTextRef;
}

/// One hit of the Lane C index search — mirrors one `results`
/// entry in contracts/screen_search_response.schema.json.
class ScreenSearchResult {
  const ScreenSearchResult({
    required this.scanId,
    required this.ts,
    required this.col,
    required this.row,
    required this.kind,
    required this.textExcerpt,
  });

  factory ScreenSearchResult.fromJson(Map<String, dynamic> json) {
    final tile = json['tile'] as Map<String, dynamic>? ?? const {};
    return ScreenSearchResult(
      scanId: (json['scan_id'] as num?)?.toInt() ?? 0,
      ts: '${json['ts'] ?? ''}',
      col: (tile['col'] as num?)?.toInt() ?? 0,
      row: (tile['row'] as num?)?.toInt() ?? 0,
      kind: '${json['kind'] ?? 'unknown'}',
      textExcerpt: '${json['text_excerpt'] ?? ''}',
    );
  }

  final int scanId;

  /// ISO timestamp of the scan this hit belongs to.
  final String ts;
  final int col;
  final int row;

  /// text | dialog | error | input | unknown
  final String kind;
  final String textExcerpt;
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
    this.resources,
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

  /// Resource-guard snapshot (Phase 4); null when a pre-Phase-4
  /// daemon answers (the schema keeps it optional for that reason).
  final ResourceInfo? resources;
}

/// One registry entry as the daemon reports it (GET /v1/tools):
/// the canonical entry (contracts/tool_registry_entry.schema.json)
/// plus the daemon's live availability view for it.
class ToolEntryInfo {
  const ToolEntryInfo({
    required this.name,
    required this.version,
    required this.description,
    required this.riskLevel,
    required this.dryRunSupported,
    required this.timeoutMs,
    required this.allowedRoots,
    required this.inputSchema,
    required this.available,
    required this.unavailableReason,
  });

  factory ToolEntryInfo.fromJson(Map<String, dynamic> json) {
    final entry = json['entry'] as Map<String, dynamic>;
    return ToolEntryInfo(
      name: '${entry['name']}',
      version: (entry['version'] as num).toInt(),
      description: '${entry['description']}',
      riskLevel: '${entry['risk_level']}',
      dryRunSupported: entry['dry_run_supported'] as bool? ?? false,
      timeoutMs: (entry['timeout_ms'] as num).toInt(),
      allowedRoots: (entry['allowed_roots'] as List<dynamic>? ?? const [])
          .map((e) => '$e')
          .toList(),
      inputSchema:
          (entry['input_schema'] as Map<String, dynamic>?) ?? const {},
      available: json['available'] as bool? ?? false,
      unavailableReason: json['unavailable_reason'] == null
          ? null
          : '${json['unavailable_reason']}',
    );
  }

  final String name;
  final int version;
  final String description;

  /// read_only | side_effect_confirm | blocked
  final String riskLevel;
  final bool dryRunSupported;
  final int timeoutMs;
  final List<String> allowedRoots;
  final Map<String, dynamic> inputSchema;
  final bool available;
  final String? unavailableReason;

  bool get isBlocked => riskLevel == 'blocked';
  bool get needsConfirmation => riskLevel == 'side_effect_confirm';
}

/// A pending (or decided) tool confirmation — mirrors
/// contracts/confirmation.schema.json. The card the user decides on
/// shows [tool] and [params]; [expiresAt] drives the 60-second
/// countdown (expiry = denial).
class ToolConfirmation {
  const ToolConfirmation({
    required this.id,
    required this.tool,
    required this.riskLevel,
    required this.params,
    required this.createdAt,
    required this.expiresAt,
    required this.status,
  });

  factory ToolConfirmation.fromJson(Map<String, dynamic> json) {
    return ToolConfirmation(
      id: '${json['id']}',
      tool: '${json['tool']}',
      riskLevel: '${json['risk_level']}',
      params: (json['params'] as Map<String, dynamic>?) ?? const {},
      createdAt: DateTime.parse('${json['created_at']}'),
      expiresAt: DateTime.parse('${json['expires_at']}'),
      status: '${json['status']}',
    );
  }

  final String id;
  final String tool;
  final String riskLevel;
  final Map<String, dynamic> params;
  final DateTime createdAt;
  final DateTime expiresAt;

  /// pending | approved | denied | expired | cancelled | executed
  final String status;

  /// Time left to decide; zero (or negative) means the window has
  /// closed and the daemon will refuse execution.
  Duration remainingAt(DateTime now) => expiresAt.difference(now);
}

/// The result of one tool invocation or confirmation decision —
/// mirrors contracts/tool_result.schema.json.
class ToolResult {
  const ToolResult({
    required this.tool,
    required this.status,
    required this.dryRun,
    required this.result,
    required this.errorCode,
    required this.errorMessage,
    required this.elapsedMs,
    required this.confirmation,
  });

  factory ToolResult.fromJson(Map<String, dynamic> json) {
    final error = json['error'];
    final confirmation = json['confirmation'];
    return ToolResult(
      tool: '${json['tool']}',
      status: '${json['status']}',
      dryRun: json['dry_run'] as bool? ?? false,
      result: json['result'],
      errorCode: error is Map<String, dynamic> ? '${error['code']}' : null,
      errorMessage:
          error is Map<String, dynamic> ? '${error['message']}' : null,
      elapsedMs: (json['elapsed_ms'] as num?)?.toDouble() ?? 0,
      confirmation: confirmation is Map<String, dynamic>
          ? ToolConfirmation.fromJson(confirmation)
          : null,
    );
  }

  final String tool;

  /// ok | error | confirmation_required | denied
  final String status;
  final bool dryRun;

  /// The tool's JSON result on status `ok`; null otherwise.
  final Object? result;
  final String? errorCode;
  final String? errorMessage;
  final double elapsedMs;

  /// The confirmation this call created or decided, when any.
  final ToolConfirmation? confirmation;

  bool get isOk => status == 'ok';
  bool get needsConfirmation => status == 'confirmation_required';
}

abstract class DaemonClient {
  Uri get baseUri;
  Future<DaemonHealth> health();
  Future<DaemonStatusInfo> status();
  Future<void> shutdown();

  /// The daemon's tool registry with live availability (Phase 3).
  Future<List<ToolEntryInfo>> listTools();

  /// Invoke a tool through the daemon's policy gate. A
  /// `side_effect_confirm` tool returns a [ToolResult] with
  /// [ToolResult.needsConfirmation] set and runs nothing yet.
  Future<ToolResult> invokeTool(
    String name,
    Map<String, dynamic> params, {
    bool dryRun = false,
  });

  /// Send the user's decision for a pending confirmation. Approving
  /// runs the tool once and returns its [ToolResult]; denying (and
  /// expiry, which the daemon reports as a [DaemonException] with
  /// [DaemonException.isConfirmationExpired]) runs nothing.
  Future<ToolResult> decideConfirmation(String confirmationId,
      {required bool approve});

  /// Lane A: explicit camera start (the camera is OFF by default, D4).
  /// Throws a [DaemonException] with [DaemonException.isLaneUnavailable]
  /// when no camera/detector is available on this machine.
  Future<LaneAState> startLaneA();

  /// Lane A stop; idempotent on the daemon side.
  Future<LaneAState> stopLaneA();

  /// Lane B: one screen/ROI analysis (OCR-first, hash-cached).
  Future<ScreenQueryResult> screenQuery(ScreenQueryRequest request);

  /// Lane C: start the background scan loop (frame-diff gate +
  /// OCR on changed tiles). Throws a [DaemonException] with
  /// [DaemonException.isLaneUnavailable] when no capture/OCR
  /// adapter is available on this machine.
  Future<LaneCState> startLaneC();

  /// Lane C stop; idempotent on the daemon side.
  Future<LaneCState> stopLaneC();

  /// Lane C: one manual full-screen scan right now (works while
  /// the background loop is off, too).
  Future<ScreenScan> triggerScreenScan();

  /// Search the Lane C scan index (newest first).
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
      {int limit = 20});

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
    Map<String, String>? queryParameters,
  }) async {
    var uri = baseUri.resolve(path);
    if (queryParameters != null && queryParameters.isNotEmpty) {
      uri = uri.replace(queryParameters: queryParameters);
    }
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
    final resourcesRaw = body['resources'];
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
      resources: resourcesRaw is Map<String, dynamic>
          ? ResourceInfo.fromJson(resourcesRaw)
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
  Future<LaneCState> startLaneC() async {
    final body = await _request('POST', '/v1/lanes/c/start');
    return LaneCState.fromJson(body['lane_c'] as Map<String, dynamic>);
  }

  @override
  Future<LaneCState> stopLaneC() async {
    final body = await _request('POST', '/v1/lanes/c/stop');
    return LaneCState.fromJson(body['lane_c'] as Map<String, dynamic>);
  }

  @override
  Future<ScreenScan> triggerScreenScan() async {
    final body = await _request(
      'POST',
      '/v1/screen/scan',
      // A full-screen OCR scan may legitimately take seconds; the
      // daemon itself caps its answer at 30 s (same bound as Lane B).
      timeoutOverride: const Duration(seconds: 35),
    );
    return ScreenScan.fromJson(body['scan'] as Map<String, dynamic>);
  }

  @override
  Future<List<ScreenSearchResult>> searchScreenIndex(String query,
      {int limit = 20}) async {
    final body = await _request(
      'GET',
      '/v1/screen/index/search',
      queryParameters: {'q': query, 'limit': '$limit'},
    );
    return (body['results'] as List<dynamic>? ?? const [])
        .map((r) => ScreenSearchResult.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<void> panicStopLanes() async {
    await _request('POST', '/v1/panic');
  }

  @override
  Future<List<ToolEntryInfo>> listTools() async {
    final body = await _request('GET', '/v1/tools');
    return (body['tools'] as List<dynamic>? ?? const [])
        .map((t) => ToolEntryInfo.fromJson(t as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<ToolResult> invokeTool(
    String name,
    Map<String, dynamic> params, {
    bool dryRun = false,
  }) async {
    final body = await _request(
      'POST',
      '/v1/tools/$name/invoke',
      jsonBody: <String, dynamic>{'params': params, 'dry_run': dryRun},
      // The daemon answers within the tool's own timeout (max
      // 120 s per the entry schema); window_focus answers at once
      // with confirmation_required, so this only bounds the wait.
      timeoutOverride: const Duration(seconds: 130),
    );
    return ToolResult.fromJson(body);
  }

  @override
  Future<ToolResult> decideConfirmation(String confirmationId,
      {required bool approve}) async {
    final body = await _request(
      'POST',
      '/v1/confirmations/$confirmationId',
      jsonBody: <String, dynamic>{
        'decision': approve ? 'approve' : 'deny',
      },
      timeoutOverride: const Duration(seconds: 130),
    );
    return ToolResult.fromJson(body);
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
