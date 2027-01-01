import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_event.dart';

void main() {
  group('DaemonEvent envelope', () {
    test('round-trips through JSON with the domain tag', () {
      final event = DaemonEvent(
        type: 'camera.detection',
        domain: DaemonDomain.vision,
        ts: DateTime.utc(2027, 1, 1, 12, 0, 0),
        payload: const {'track_id': 7, 'direction': 'left'},
      );
      final json = event.toJson();
      expect(json.keys, unorderedEquals(['type', 'domain', 'ts', 'payload']));
      expect(json['domain'], 'vision');
      final decoded = DaemonEvent.decode(event.encode());
      expect(decoded.type, 'camera.detection');
      expect(decoded.domain, DaemonDomain.vision);
      expect(decoded.payload['track_id'], 7);
      expect(decoded.ts, DateTime.utc(2027, 1, 1, 12, 0, 0));
    });

    test('every domain has a unique wire name matching the contract set', () {
      final wireNames = DaemonDomain.values.map((d) => d.wireName).toList();
      expect(wireNames.toSet(), hasLength(wireNames.length));
      expect(
        wireNames,
        unorderedEquals([
          'quran',
          'health',
          'kids',
          'notes',
          'calendar',
          'live_show',
          'vision',
          'tools',
          'system',
        ]),
      );
      for (final domain in DaemonDomain.values) {
        expect(DaemonDomain.fromWire(domain.wireName), domain);
      }
      expect(DaemonDomain.fromWire('bogus'), isNull);
    });

    test('live_show uses the snake_case wire name', () {
      expect(DaemonDomain.liveShow.wireName, 'live_show');
    });

    test('rejects a non-dotted or uppercase type', () {
      expect(
        () => DaemonEvent(
          type: 'nodots',
          domain: DaemonDomain.system,
          ts: DateTime.now(),
        ),
        throwsArgumentError,
      );
      expect(
        () => DaemonEvent.fromJson({
          'type': 'Daemon.Status',
          'domain': 'system',
          'ts': '2027-01-01T00:00:00.000Z',
          'payload': <String, dynamic>{},
        }),
        throwsFormatException,
      );
    });

    test('rejects unknown domains and extra top-level fields', () {
      expect(
        () => DaemonEvent.fromJson({
          'type': 'daemon.status',
          'domain': 'outer_space',
          'ts': '2027-01-01T00:00:00.000Z',
          'payload': <String, dynamic>{},
        }),
        throwsFormatException,
      );
      expect(
        () => DaemonEvent.fromJson({
          'type': 'daemon.status',
          'domain': 'system',
          'ts': '2027-01-01T00:00:00.000Z',
          'payload': <String, dynamic>{},
          'surprise': true,
        }),
        throwsFormatException,
      );
    });
  });
}
