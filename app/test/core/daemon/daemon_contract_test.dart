import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';

/// Contract tests against the canonical wire schemas in
/// `desktop_daemon/contracts/` — the SAME files the daemon's pytest
/// suite validates against, read from the repo so the two sides cannot
/// drift apart silently. (flutter test runs with the package root as
/// CWD, hence the ../desktop_daemon path.)
Map<String, dynamic> _loadSchema(String name) {
  final file = File('../desktop_daemon/contracts/$name');
  if (!file.existsSync()) {
    fail('canonical contract schema missing: ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

/// Minimal JSON-Schema subset validator mirroring the daemon-side
/// tests/_schemacheck.py (type, required, properties,
/// additionalProperties, const, enum, minimum/maximum, minLength,
/// pattern, items, uniqueItems, format=date-time shape).
List<String> _validate(Object? instance, Map<String, dynamic> schema,
    [String path = r'$']) {
  final errors = <String>[];
  if (schema.containsKey('const') && instance != schema['const']) {
    errors.add('$path: expected const ${schema['const']}, got $instance');
  }
  final enumValues = schema['enum'];
  if (enumValues is List && !enumValues.contains(instance)) {
    errors.add('$path: $instance not in enum $enumValues');
  }
  final declared = schema['type'];
  if (declared != null) {
    final types = declared is List ? declared : [declared];
    if (!types.any((t) => _typeOk(instance, '$t'))) {
      errors.add('$path: expected type $declared, got ${instance.runtimeType}');
      return errors;
    }
  }
  if (instance is num) {
    final min = schema['minimum'];
    final max = schema['maximum'];
    if (min is num && instance < min) errors.add('$path: $instance < $min');
    if (max is num && instance > max) errors.add('$path: $instance > $max');
  }
  if (instance is String) {
    final minLength = schema['minLength'];
    if (minLength is int && instance.length < minLength) {
      errors.add('$path: shorter than minLength $minLength');
    }
    final pattern = schema['pattern'];
    if (pattern is String && !RegExp(pattern).hasMatch(instance)) {
      errors.add('$path: $instance does not match $pattern');
    }
    if (schema['format'] == 'date-time' &&
        DateTime.tryParse(instance) == null) {
      errors.add('$path: $instance is not a date-time');
    }
  }
  if (instance is List) {
    if (schema['uniqueItems'] == true &&
        instance.map((e) => '$e').toSet().length != instance.length) {
      errors.add('$path: items are not unique');
    }
    final items = schema['items'];
    if (items is Map<String, dynamic>) {
      for (var i = 0; i < instance.length; i++) {
        errors.addAll(_validate(instance[i], items, '$path[$i]'));
      }
    }
  }
  if (instance is Map<String, dynamic>) {
    final required = schema['required'];
    if (required is List) {
      for (final key in required) {
        if (!instance.containsKey(key)) {
          errors.add('$path: missing required property $key');
        }
      }
    }
    final properties = schema['properties'];
    for (final entry in instance.entries) {
      if (properties is Map<String, dynamic> &&
          properties.containsKey(entry.key)) {
        errors.addAll(_validate(
            entry.value, properties[entry.key] as Map<String, dynamic>,
            '$path.${entry.key}'));
      } else if (schema['additionalProperties'] == false) {
        errors.add('$path: additional property ${entry.key} not allowed');
      }
    }
  }
  return errors;
}

bool _typeOk(Object? value, String type) {
  return switch (type) {
    'object' => value is Map<String, dynamic>,
    'array' => value is List,
    'string' => value is String,
    'integer' => value is int,
    'number' => value is num,
    'boolean' => value is bool,
    'null' => value == null,
    _ => true,
  };
}

void main() {
  group('daemon wire contracts (canonical schemas)', () {
    test('envelope schema domain enum equals the Dart domain set', () {
      final schema = _loadSchema('event_envelope.schema.json');
      final enumValues = ((schema['properties'] as Map)['domain']
          as Map)['enum'] as List;
      expect(
        enumValues.cast<String>(),
        unorderedEquals(DaemonDomain.values.map((d) => d.wireName)),
      );
    });

    test('a serialized DaemonEvent validates against the envelope schema',
        () {
      final schema = _loadSchema('event_envelope.schema.json');
      final event = DaemonEvent.now('daemon.started', DaemonDomain.system, {
        'pid': 4321,
        'port': 51234,
      });
      expect(_validate(event.toJson(), schema), isEmpty);
    });

    test('the envelope schema rejects an unknown domain and extra fields',
        () {
      final schema = _loadSchema('event_envelope.schema.json');
      final badDomain = {
        'type': 'camera.detection',
        'domain': 'bogus',
        'ts': '2027-01-01T00:00:00.000Z',
        'payload': <String, dynamic>{},
      };
      expect(_validate(badDomain, schema), isNotEmpty);
      final extra = DaemonEvent.now('daemon.status', DaemonDomain.system)
          .toJson()
        ..['surprise'] = true;
      expect(_validate(extra, schema), isNotEmpty);
    });

    test('health and status sample payloads validate', () {
      final health = {
        'status': 'ok',
        'protocol': 1,
        'version': '0.1.0',
        'uptime_s': 42.5,
        'request_id': 'srv-1',
      };
      expect(
        _validate(health, _loadSchema('health_response.schema.json')),
        isEmpty,
      );
      final status = {
        'status': 'ok',
        'request_id': 'srv-2',
        'daemon': {
          'version': '0.1.0',
          'pid': 4321,
          'started_at': '2027-01-01T00:00:00.000Z',
          'uptime_s': 42.5,
        },
        'degradation_level': 0,
        'domains': ['quran', 'system'],
        'capabilities': {'lanes': <String>[], 'tools': <String>[]},
      };
      expect(
        _validate(status, _loadSchema('status_response.schema.json')),
        isEmpty,
      );
      final error = {
        'error': {'code': 'unauthorized', 'message': 'no token'},
        'request_id': 'srv-3',
      };
      expect(
        _validate(error, _loadSchema('error_response.schema.json')),
        isEmpty,
      );
    });

    test('status schema rejects a degradation level outside 0-3', () {
      final status = {
        'status': 'ok',
        'request_id': 'srv-2',
        'daemon': {
          'version': '0.1.0',
          'pid': 4321,
          'started_at': '2027-01-01T00:00:00.000Z',
          'uptime_s': 1.0,
        },
        'degradation_level': 9,
        'domains': <String>[],
        'capabilities': {'lanes': <String>[], 'tools': <String>[]},
      };
      expect(
        _validate(status, _loadSchema('status_response.schema.json')),
        isNotEmpty,
      );
    });

    test('the planned window_focus registry entry fits the SS7.4 schema',
        () {
      final entry = {
        'name': 'window_focus',
        'version': 1,
        'description': 'Focus an existing window by title',
        'input_schema': {'type': 'object', 'required': ['title']},
        'risk_level': 'side_effect_confirm',
        'dry_run_supported': false,
        'timeout_ms': 2000,
        'allowed_roots': <String>[],
        'network': 'none',
        'implementation': {
          'kind': 'in_process',
          'entry': 'liveflow_daemon.registry.tools.window_focus:focus',
        },
        'audit': true,
      };
      expect(
        _validate(entry, _loadSchema('tool_registry_entry.schema.json')),
        isEmpty,
      );
    });

    test('Phase 3: invoke request, result and confirmation samples fit',
        () {
      final invoke = {
        'params': {'hwnd': 101},
        'dry_run': false,
      };
      expect(
        _validate(invoke, _loadSchema('tool_invoke_request.schema.json')),
        isEmpty,
      );
      // Extra keys in the invoke body are rejected by the contract.
      expect(
        _validate(
          {
            'params': <String, dynamic>{},
            'surprise': true,
          },
          _loadSchema('tool_invoke_request.schema.json'),
        ),
        isNotEmpty,
      );

      final confirmation = {
        'id': 'conf-1',
        'tool': 'window_focus',
        'risk_level': 'side_effect_confirm',
        'params': {'hwnd': 101},
        'created_at': '2027-01-02T10:00:00.000Z',
        'expires_at': '2027-01-02T10:01:00.000Z',
        'status': 'pending',
      };
      expect(
        _validate(confirmation, _loadSchema('confirmation.schema.json')),
        isEmpty,
      );

      final result = {
        'tool': 'window_focus',
        'status': 'confirmation_required',
        'dry_run': false,
        'result': null,
        'error': null,
        'elapsed_ms': 1.5,
        'confirmation': confirmation,
        'request_id': 'srv-1',
      };
      expect(
        _validate(result, _loadSchema('tool_result.schema.json')),
        isEmpty,
      );

      // The Dart model parses the same sample into the same values.
      final parsed = ToolResult.fromJson(result);
      expect(parsed.needsConfirmation, isTrue);
      expect(parsed.confirmation!.tool, 'window_focus');

      final decision = {'decision': 'approve'};
      expect(
        _validate(
            decision, _loadSchema('confirmation_decision.schema.json')),
        isEmpty,
      );
      expect(
        _validate(
          {'decision': 'maybe'},
          _loadSchema('confirmation_decision.schema.json'),
        ),
        isNotEmpty,
      );
    });

    test('Phase 3: tools list and audit samples fit their schemas', () {
      final listing = {
        'status': 'ok',
        'request_id': 'srv-2',
        'tools': [
          {
            'entry': {
              'name': 'calculator',
              'version': 1,
              'description': 'Evaluate an arithmetic expression.',
              'input_schema': {'type': 'object'},
              'risk_level': 'read_only',
              'dry_run_supported': true,
              'timeout_ms': 1000,
              'allowed_roots': <String>[],
              'network': 'none',
              'implementation': {
                'kind': 'in_process',
                'entry': 'liveflow_daemon.registry.tools:_calculator',
              },
              'audit': true,
            },
            'available': true,
            'unavailable_reason': null,
          },
        ],
      };
      expect(
        _validate(listing, _loadSchema('tools_list_response.schema.json')),
        isEmpty,
      );
      final tools = listing['tools'] as List<dynamic>;
      final entry = (tools.single as Map<String, dynamic>)['entry'];
      expect(
        _validate(entry, _loadSchema('tool_registry_entry.schema.json')),
        isEmpty,
      );
      final info = ToolEntryInfo.fromJson(
          tools.single as Map<String, dynamic>);
      expect(info.name, 'calculator');
      expect(info.available, isTrue);

      final audit = {
        'ts': '2027-01-02T10:00:01.000Z',
        'tool': 'window_focus',
        'action': 'confirmation_requested',
        'outcome': 'pending',
        'params_sha256': 'a' * 64,
        'confirmation_id': 'conf-1',
      };
      expect(
        _validate(audit, _loadSchema('audit_entry.schema.json')),
        isEmpty,
      );
    });

    test('Phase 2: camera detection payload fits its schema', () {
      final payload = {
        'track_id': 3,
        'label': 'person',
        'direction': 'center',
        'distance_band': 'mid',
        'distance_m': null,
        'confidence': 0.87,
        'bbox_norm': [0.40, 0.30, 0.60, 0.80],
        'event_kind': 'appeared',
      };
      final schema = _loadSchema('camera_detection.schema.json');
      expect(_validate(payload, schema), isEmpty);
      final bad = Map<String, dynamic>.of(payload)..['direction'] = 'up';
      expect(_validate(bad, schema), isNotEmpty);
    });

    test('Phase 2: screen query request/response samples fit their schemas',
        () {
      final request = {
        'type': 'screen.query',
        'request_id': '11111111-1111-4111-8111-111111111111',
        'mode': 'roi',
        'roi': {'x': 10, 'y': 20, 'width': 300, 'height': 200},
        'question': null,
        'allow_vlm': true,
      };
      expect(
        _validate(request, _loadSchema('screen_query_request.schema.json')),
        isEmpty,
      );
      final response = {
        'request_id': '11111111-1111-4111-8111-111111111111',
        'status': 'ok',
        'source': 'ocr',
        'text': 'Hello',
        'blocks': [
          {
            'text': 'Hello',
            'bbox_norm': [0.0, 0.0, 0.5, 0.2],
            'confidence': 0.9,
          },
        ],
        'description': null,
        'elapsed_ms': 42.5,
        'cache_hit': false,
        'engine': 'rapidocr-onnx',
        'notes': <String>[],
      };
      final responseSchema = _loadSchema('screen_query_response.schema.json');
      expect(_validate(response, responseSchema), isEmpty);
      final bad = Map<String, dynamic>.of(response)..['source'] = 'magic';
      expect(_validate(bad, responseSchema), isNotEmpty);
    });

    test('Phase 2: a status sample WITH lane detail validates', () {
      final status = {
        'status': 'ok',
        'request_id': 'srv-9',
        'daemon': {
          'version': '0.2.0',
          'pid': 4321,
          'started_at': '2027-01-01T00:00:00.000Z',
          'uptime_s': 42.5,
        },
        'degradation_level': 0,
        'domains': ['vision', 'system'],
        'capabilities': {
          'lanes': ['lane_a'],
          'tools': <String>[],
        },
        'lanes': {
          'lane_a': {
            'available': true,
            'state': 'running',
            'camera_on': true,
            'engine': 'openvino',
            'capture_engine': 'opencv',
            'reason': null,
            'fps_cap': 10,
            'frames_captured': 100,
            'frames_dropped': 2,
            'inference_count': 98,
            'events_emitted': 4,
            'active_tracks': 1,
            'metadata_history_enabled': false,
          },
          'lane_b': {
            'available': false,
            'state': 'unavailable',
            'engine': null,
            'reason': 'mss is not installed',
            'vlm': 'disabled',
            'queries': 0,
            'busy_answers': 0,
            'cache_entries': 0,
            'cache_hits': 0,
            'cache_misses': 0,
          },
        },
      };
      expect(
        _validate(status, _loadSchema('status_response.schema.json')),
        isEmpty,
      );
      // The standalone lane schemas describe the same objects.
      final lanes = status['lanes'] as Map<String, dynamic>;
      expect(
        _validate(lanes['lane_a'], _loadSchema('lane_a_state.schema.json')),
        isEmpty,
      );
      expect(
        _validate(lanes['lane_b'], _loadSchema('lane_b_state.schema.json')),
        isEmpty,
      );
    });

    test('Phase 4: a status sample WITH lane_c and resources validates',
        () {
      final laneC = {
        'available': true,
        'state': 'paused',
        'capture_engine': 'mss',
        'ocr_engine': 'rapidocr-onnx',
        'reason': null,
        'scans_completed': 3,
        'quiet_ticks': 5,
        'tiles_scanned': 36,
        'findings_total': 7,
        'index_entries': 11,
        'index_bytes': 2048,
        'last_scan_at': '2027-01-02T10:00:00.000Z',
        'last_frame_hash': '0123456789abcdef',
        'paused_by_guard': true,
      };
      final status = {
        'status': 'ok',
        'request_id': 'srv-10',
        'daemon': {
          'version': '0.4.0',
          'pid': 4321,
          'started_at': '2027-01-02T09:00:00.000Z',
          'uptime_s': 60.0,
        },
        'degradation_level': 1,
        'domains': ['vision', 'system'],
        'capabilities': {
          'lanes': ['lane_a', 'lane_b', 'lane_c'],
          'tools': <String>[],
        },
        'lanes': {
          'lane_a': {
            'available': true,
            'state': 'off',
            'camera_on': false,
            'engine': 'openvino',
            'capture_engine': 'opencv',
            'reason': null,
            'fps_cap': 10,
            'frames_captured': 0,
            'frames_dropped': 0,
            'inference_count': 0,
            'events_emitted': 0,
            'active_tracks': 0,
            'metadata_history_enabled': false,
          },
          'lane_b': {
            'available': true,
            'state': 'ready',
            'engine': 'rapidocr-onnx',
            'reason': null,
            'vlm': 'disabled',
            'queries': 0,
            'busy_answers': 0,
            'cache_entries': 0,
            'cache_hits': 0,
            'cache_misses': 0,
          },
          'lane_c': laneC,
        },
        'resources': {
          'cpu_percent': 42.5,
          'ram_percent': 61.0,
          'gpu_percent': null,
          'level': 1,
          'level_since': '2027-01-02T10:00:00.000Z',
          'sampler': 'psutil',
        },
      };
      expect(
        _validate(status, _loadSchema('status_response.schema.json')),
        isEmpty,
      );
      // The standalone lane C schema describes the same object.
      expect(
        _validate(laneC, _loadSchema('lane_c_state.schema.json')),
        isEmpty,
      );
      // The Dart models parse the same sample into the same values.
      final lanes = DaemonLaneStates.fromJson(
          status['lanes'] as Map<String, dynamic>);
      expect(lanes.laneC!.state, 'paused');
      expect(lanes.laneC!.pausedByGuard, isTrue);
      final resources = ResourceInfo.fromJson(
          status['resources'] as Map<String, dynamic>);
      expect(resources.level, 1);
      expect(resources.gpuPercent, isNull);
    });

    test('Phase 4: screen.scan event payload and scan response fit', () {
      final scan = {
        'scan_id': 7,
        'frame_hash': '0123456789abcdef',
        'tiles_changed': 2,
        'tiles_total': 12,
        'findings': [
          {
            'tile': {'col': 1, 'row': 2},
            'kind': 'error',
            'text_excerpt': 'Fehler beim Speichern',
            'confidence': 0.91,
          },
          {
            'tile': {'col': 0, 'row': 0},
            'kind': 'text',
            'text_excerpt': 'Hallo',
          },
        ],
        'full_text_ref': 7,
      };
      expect(
        _validate(scan, _loadSchema('screen_scan.schema.json')),
        isEmpty,
      );
      final response = {
        'status': 'ok',
        'request_id': 'srv-11',
        'scan': scan,
      };
      expect(
        _validate(response, _loadSchema('screen_scan_response.schema.json')),
        isEmpty,
      );
      // The same object is the payload of the screen.scan event.
      final event = DaemonEvent.fromJson({
        'type': 'screen.scan',
        'domain': 'vision',
        'ts': '2027-01-02T10:00:01.000Z',
        'payload': scan,
      });
      expect(event.isScreenScan, isTrue);
      expect(
        _validate(event.toJson(), _loadSchema('event_envelope.schema.json')),
        isEmpty,
      );
      final parsed = ScreenScan.fromJson(event.payload);
      expect(parsed.scanId, 7);
      expect(parsed.findings.first.kind, 'error');
      // A bad finding kind is rejected by the contract.
      final bad = Map<String, dynamic>.of(scan);
      bad['findings'] = [
        {
          'tile': {'col': 0, 'row': 0},
          'kind': 'magic',
          'text_excerpt': 'x',
        },
      ];
      expect(
        _validate(bad, _loadSchema('screen_scan.schema.json')),
        isNotEmpty,
      );
    });

    test('Phase 4: index search response sample fits its schema', () {
      final response = {
        'status': 'ok',
        'request_id': 'srv-12',
        'query': 'fehler',
        'total': 1,
        'results': [
          {
            'scan_id': 7,
            'ts': '2027-01-02T10:00:00.000Z',
            'tile': {'col': 1, 'row': 2},
            'kind': 'error',
            'text_excerpt': 'Fehler beim Speichern',
          },
        ],
      };
      expect(
        _validate(
            response, _loadSchema('screen_search_response.schema.json')),
        isEmpty,
      );
      final results = (response['results'] as List<dynamic>)
          .map((r) => ScreenSearchResult.fromJson(r as Map<String, dynamic>))
          .toList();
      expect(results.single.kind, 'error');
      expect(results.single.col, 1);
    });
  });
}
