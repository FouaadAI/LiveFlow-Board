/// Domain-tagged event envelope shared between the app and the desktop
/// daemon (contracts/event_envelope.schema.json in `desktop_daemon/` is
/// the canonical wire contract; this model must stay in lock-step with
/// it — the contract tests read the same schema file).
///
/// Every domain of the app carries its own boundaries/queues and tags
/// its events with its domain (GO 2027-01-01), so a crash or a flood in
/// one domain can be isolated and audited without touching the others.
library;

import 'dart:convert';

/// The LiveFlow domains that can own daemon-facing events.
enum DaemonDomain {
  quran('quran'),
  health('health'),
  kids('kids'),
  notes('notes'),
  calendar('calendar'),
  liveShow('live_show'),
  vision('vision'),
  tools('tools'),

  /// Daemon/supervisor lifecycle events themselves.
  system('system');

  const DaemonDomain(this.wireName);

  final String wireName;

  static DaemonDomain? fromWire(String value) {
    for (final domain in DaemonDomain.values) {
      if (domain.wireName == value) return domain;
    }
    return null;
  }
}

final RegExp _typePattern = RegExp(r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$');

/// One event in the shared envelope shape:
/// `{type, domain, ts, payload}` — no other top-level keys exist.
class DaemonEvent {
  DaemonEvent({
    required this.type,
    required this.domain,
    required this.ts,
    Map<String, dynamic>? payload,
  }) : payload = payload ?? const <String, dynamic>{} {
    if (!_typePattern.hasMatch(type)) {
      throw ArgumentError.value(
        type,
        'type',
        'event type must be a dotted lowercase identifier',
      );
    }
  }

  factory DaemonEvent.now(
    String type,
    DaemonDomain domain, [
    Map<String, dynamic>? payload,
  ]) {
    return DaemonEvent(
      type: type,
      domain: domain,
      ts: DateTime.now().toUtc(),
      payload: payload,
    );
  }

  factory DaemonEvent.fromJson(Map<String, dynamic> json) {
    final type = json['type'];
    final domainWire = json['domain'];
    final tsRaw = json['ts'];
    final payloadRaw = json['payload'];
    if (type is! String || !_typePattern.hasMatch(type)) {
      throw FormatException('invalid event type: $type');
    }
    final domain = domainWire is String ? DaemonDomain.fromWire(domainWire) : null;
    if (domain == null) {
      throw FormatException('invalid event domain: $domainWire');
    }
    final ts = tsRaw is String ? DateTime.tryParse(tsRaw) : null;
    if (ts == null) {
      throw FormatException('invalid event ts: $tsRaw');
    }
    if (payloadRaw is! Map) {
      throw FormatException('invalid event payload: $payloadRaw');
    }
    final extra = json.keys.toSet()..removeAll({'type', 'domain', 'ts', 'payload'});
    if (extra.isNotEmpty) {
      throw FormatException('unexpected event fields: $extra');
    }
    return DaemonEvent(
      type: type,
      domain: domain,
      ts: ts,
      payload: payloadRaw.cast<String, dynamic>(),
    );
  }

  final String type;
  final DaemonDomain domain;
  final DateTime ts;
  final Map<String, dynamic> payload;

  /// A completed Lane C scan (Phase 4): [payload] is the scan
  /// object of contracts/screen_scan.schema.json — parse it with
  /// `ScreenScan.fromJson(event.payload)` (daemon_client.dart).
  bool get isScreenScan => type == 'screen.scan' && domain == DaemonDomain.vision;

  /// A daemon lifecycle/status announcement on the system domain.
  bool get isDaemonStatus =>
      type == 'daemon.status' && domain == DaemonDomain.system;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': type,
        'domain': domain.wireName,
        'ts': ts.toUtc().toIso8601String(),
        'payload': payload,
      };

  String encode() => jsonEncode(toJson());

  static DaemonEvent decode(String raw) =>
      DaemonEvent.fromJson(jsonDecode(raw) as Map<String, dynamic>);

  @override
  String toString() => 'DaemonEvent($type, ${domain.wireName}, $payload)';
}
