import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/senior_mode.dart';

/// In-memory KV store with the AppDatabase.get/setUpdateState shape.
class _MemoryKv {
  final Map<String, String> store = {};

  Future<String?> read(String key) async => store[key];

  Future<void> write(String key, String value) async {
    store[key] = value;
  }
}

void main() {
  group('CalmTouchDebouncer', () {
    test('first tap accepted, repeat inside window rejected with cooldown', () {
      var nowMs = 10000;
      final debouncer = CalmTouchDebouncer(clockMs: () => nowMs);

      final first = debouncer.tap('med:aspirin');
      expect(first.accepted, isTrue);

      nowMs += 500;
      final second = debouncer.tap('med:aspirin');
      expect(second.accepted, isFalse);
      expect(second.cooldownMs, 700);
    });

    test('tap accepted again after the window', () {
      var nowMs = 0;
      final debouncer = CalmTouchDebouncer(clockMs: () => nowMs);

      expect(debouncer.tap('a').accepted, isTrue);
      nowMs += CalmTouchDebouncer.defaultWindowMs;
      expect(debouncer.tap('a').accepted, isTrue);
    });

    test('targets are independent', () {
      var nowMs = 0;
      final debouncer = CalmTouchDebouncer(clockMs: () => nowMs);

      expect(debouncer.tap('a').accepted, isTrue);
      expect(debouncer.tap('b').accepted, isTrue);
      expect(debouncer.tap('a').accepted, isFalse);
      expect(debouncer.tap('b').accepted, isFalse);
    });

    test('custom window is honoured', () {
      var nowMs = 0;
      final debouncer = CalmTouchDebouncer(windowMs: 300, clockMs: () => nowMs);
      expect(debouncer.tap('a').accepted, isTrue);
      nowMs += 299;
      expect(debouncer.tap('a').accepted, isFalse);
      nowMs += 1;
      expect(debouncer.tap('a').accepted, isTrue);
    });
  });

  group('SeniorModeService medication validation', () {
    test('rejects empty, blank and overlong names', () async {
      final service = SeniorModeService();
      await expectLater(service.addMedication('', 8), throwsArgumentError);
      await expectLater(service.addMedication('   ', 8), throwsArgumentError);
      await expectLater(
        service.addMedication('x' * 61, 8),
        throwsArgumentError,
      );
      final ok = await service.addMedication('x' * 60, 8);
      expect(ok.name.length, 60);
    });

    test('rejects hours outside 0..23', () async {
      final service = SeniorModeService();
      await expectLater(service.addMedication('A', -1), throwsArgumentError);
      await expectLater(service.addMedication('A', 24), throwsArgumentError);
      await service.addMedication('A', 0);
      await service.addMedication('B', 23);
      expect(service.medications.length, 2);
    });

    test('trims the name', () async {
      final service = SeniorModeService();
      final med = await service.addMedication('  Aspirin  ', 8);
      expect(med.name, 'Aspirin');
    });
  });

  group('SeniorModeService due / confirm flow', () {
    Future<SeniorModeService> seeded() async {
      final service = SeniorModeService();
      await service.addMedication('Aspirin', 8);
      await service.addMedication('Vitamin D', 20);
      return service;
    }

    test('dueMeds respects hour and confirmation state', () async {
      final service = await seeded();
      expect(service.dueMeds(nowHour: 7, today: '2026-12-28'), isEmpty);
      expect(service.dueMeds(nowHour: 8, today: '2026-12-28'), ['Aspirin']);
      expect(
        service.dueMeds(nowHour: 21, today: '2026-12-28'),
        ['Aspirin', 'Vitamin D'],
      );
    });

    test('medDueNow returns the first due med with its confirm token', () async {
      final service = await seeded();
      final due = service.medDueNow(nowHour: 21, today: '2026-12-28');
      expect(due, isNotNull);
      expect(due!.name, 'Aspirin');
      expect(due.confirmToken, 'med:Aspirin');
      expect(due.spokenText('Confirm medication taken'),
          'Aspirin time. Confirm medication taken');
      expect(service.medDueNow(nowHour: 7, today: '2026-12-28'), isNull);
    });

    test('confirmMed is case-insensitive and removes the med from due', () async {
      final service = await seeded();
      expect(await service.confirmMed('aspirin', today: '2026-12-28'), isTrue);
      expect(service.dueMeds(nowHour: 21, today: '2026-12-28'), ['Vitamin D']);
      expect(service.medDueNow(nowHour: 9, today: '2026-12-28'), isNull);
    });

    test('confirmMed returns false for an unknown med', () async {
      final service = await seeded();
      expect(await service.confirmMed('Nope', today: '2026-12-28'), isFalse);
    });

    test('day rollover: confirmed yesterday is due again today', () async {
      final service = await seeded();
      await service.confirmMed('Aspirin', today: '2026-12-27');
      expect(service.dueMeds(nowHour: 8, today: '2026-12-27'), isEmpty);
      expect(service.dueMeds(nowHour: 8, today: '2026-12-28'), ['Aspirin']);
    });

    test('confirm fires the health-log callback with log_type medication', () async {
      final logged = <Map<String, String?>>[];
      final service = SeniorModeService(
        healthLog: ({required logType, note}) async {
          logged.add({'logType': logType, 'note': note});
        },
      );
      await service.addMedication('Aspirin', 8);
      await service.confirmMed('Aspirin', today: '2026-12-28');
      expect(logged, [
        {'logType': 'medication', 'note': 'Aspirin'},
      ]);
    });
  });

  group('SeniorModeService persistence', () {
    test('plan and confirmations survive a new service instance', () async {
      final kv = _MemoryKv();
      final first = SeniorModeService(read: kv.read, write: kv.write);
      await first.addMedication('Aspirin', 8);
      await first.addMedication('Vitamin D', 20);
      await first.confirmMed('Aspirin', today: '2026-12-28');
      expect(kv.store.containsKey(SeniorModeService.kvKey), isTrue);

      final second = SeniorModeService(read: kv.read, write: kv.write);
      await second.load();
      expect(second.medications.length, 2);
      expect(second.medications.first.lastConfirmedDay, '2026-12-28');
      expect(second.dueMeds(nowHour: 21, today: '2026-12-28'), ['Vitamin D']);
      expect(second.dueMeds(nowHour: 21, today: '2026-12-29'),
          ['Aspirin', 'Vitamin D']);
    });

    test('corrupt persisted document loads as an empty plan', () async {
      final kv = _MemoryKv();
      kv.store[SeniorModeService.kvKey] = 'not json {';
      final service = SeniorModeService(read: kv.read, write: kv.write);
      await service.load();
      expect(service.medications, isEmpty);
    });
  });

  group('SeniorModeService drinkCheck', () {
    final service = SeniorModeService();

    test('reminder at exactly 120 minutes, not at 119', () {
      final at119 = service.drinkCheck(119);
      expect(at119.reminder, isFalse);
      expect(at119.nextInMin, 1);

      final at120 = service.drinkCheck(120);
      expect(at120.reminder, isTrue);
      expect(at120.spoken, 'Zeit zu trinken. Ein Glas Wasser.');
    });

    test('null counts as a full interval (Python parity)', () {
      expect(service.drinkCheck(null).reminder, isTrue);
      expect(service.drinkCheck(0).reminder, isTrue);
    });

    test('minutesSinceLastDrink picks the latest drink time', () {
      final now = DateTime(2026, 12, 28, 12, 0);
      expect(SeniorModeService.minutesSinceLastDrink(const [], now), isNull);
      expect(
        SeniorModeService.minutesSinceLastDrink(
          [DateTime(2026, 12, 28, 9, 0), DateTime(2026, 12, 28, 11, 30)],
          now,
        ),
        30,
      );
    });
  });

  group('SeniorModeService homeTiles', () {
    test('default tiles are capped at 6 with fontScale xl', () {
      final tiles = SeniorModeService().homeTiles();
      expect(tiles.length, SeniorModeService.maxTiles);
      expect(tiles.first.tile, 'mushaf');
      expect(tiles.every((t) => t.fontScale == 'xl'), isTrue);
      expect([for (final t in tiles) t.index], [0, 1, 2, 3, 4, 5]);
    });

    test('custom tile lists are capped at 6 too', () {
      final service = SeniorModeService(
        tiles: ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'],
      );
      expect(service.homeTiles().length, 6);
    });
  });
}
