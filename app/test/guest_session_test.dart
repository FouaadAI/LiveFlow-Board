import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/guest_session.dart';

/// In-memory KV store with the AppDatabase.get/setUpdateState shape.
class _MemoryKv {
  final Map<String, String> store = {};

  Future<String?> read(String key) async => store[key];

  Future<void> write(String key, String value) async {
    store[key] = value;
  }
}

GuestSessionController _controller(_MemoryKv kv) =>
    GuestSessionController(read: kv.read, write: kv.write);

void main() {
  group('GuestSessionController PIN handling', () {
    test('setExitPin rejects bad formats', () async {
      final controller = _controller(_MemoryKv());
      for (final bad in ['', '123', '1234567', '12a4', ' 1234', '1234 ']) {
        await expectLater(
          controller.setExitPin(bad),
          throwsArgumentError,
          reason: 'PIN "$bad" must be rejected',
        );
      }
      expect(await controller.hasExitPin(), isFalse);
    });

    test('setExitPin accepts 4-6 digits and stores a salted hash', () async {
      final kv = _MemoryKv();
      final controller = _controller(kv);
      await controller.setExitPin('1234');
      expect(await controller.hasExitPin(), isTrue);
      final stored = kv.store[GuestSessionController.exitPinKey]!;
      // '<salt>:<sha256hex>' — never the raw PIN itself.
      expect(stored, matches(RegExp(r'^[0-9a-f]{16}:[0-9a-f]{64}$')));
      expect(stored, isNot('1234'));

      await controller.setExitPin('123456');
      expect(await controller.hasExitPin(), isTrue);
    });
  });

  group('GuestSessionController enter / exit', () {
    test('enter without an exit PIN throws StateError', () async {
      final controller = _controller(_MemoryKv());
      await expectLater(controller.enter(), throwsStateError);
      expect(controller.isActive, isFalse);
    });

    test('happy path: enter persists, exit with the right PIN releases', () async {
      final kv = _MemoryKv();
      final controller = _controller(kv);
      await controller.setExitPin('4711');
      await controller.enter();
      expect(controller.isActive, isTrue);
      expect(kv.store[GuestSessionController.activeKey], '1');

      expect(await controller.exit('4711'), isTrue);
      expect(controller.isActive, isFalse);
      expect(kv.store[GuestSessionController.activeKey], '0');
    });

    test('wrong PIN exit returns false and stays active', () async {
      final kv = _MemoryKv();
      final controller = _controller(kv);
      await controller.setExitPin('4711');
      await controller.enter();

      expect(await controller.exit('0000'), isFalse);
      expect(controller.isActive, isTrue);
      expect(kv.store[GuestSessionController.activeKey], '1');
      // A wrong-length PIN also fails cleanly.
      expect(await controller.exit('471'), isFalse);
      expect(controller.isActive, isTrue);
    });

    test('restart simulation: a new controller restores the active lock', () async {
      final kv = _MemoryKv();
      final first = _controller(kv);
      await first.setExitPin('4711');
      await first.enter();

      final second = _controller(kv);
      expect(second.isActive, isFalse);
      await second.restore();
      expect(second.isActive, isTrue);
      // The restored controller can still exit with the PIN.
      expect(await second.exit('4711'), isTrue);

      final third = _controller(kv);
      await third.restore();
      expect(third.isActive, isFalse);
    });

    test('exit without any stored PIN returns false', () async {
      final controller = _controller(_MemoryKv());
      expect(await controller.exit('1234'), isFalse);
    });
  });

  group('GuestSessionController canAccess matrix', () {
    test('everything is accessible while inactive', () async {
      final controller = _controller(_MemoryKv());
      for (final module in ['mushaf', 'diary', 'settings', 'kids', 'health']) {
        expect(controller.canAccess(module), isTrue, reason: module);
      }
    });

    test('while active only the guest allowlist passes', () async {
      final kv = _MemoryKv();
      final controller = _controller(kv);
      await controller.setExitPin('4711');
      await controller.enter();

      for (final module in [
        'mushaf',
        'recipes',
        'reader',
        'prayer_times',
        'calculator',
        'emergency',
        'Emergency', // case-insensitive, Python parity
      ]) {
        expect(controller.canAccess(module), isTrue, reason: module);
      }
      for (final module in [
        'diary',
        'notes',
        'settings',
        'kids',
        'health',
        'scribe',
        'models',
        'storage',
        'updates',
        // Change-set 9: 'travel' left the allowlist — the app has no
        // travel module (audit finding ⑮); the guest converter lives
        // in 'calculator'.
        'travel',
        // Personal modules of change-set 9 stay guest-locked too.
        'finder',
        'quick_notes',
      ]) {
        expect(controller.canAccess(module), isFalse, reason: module);
      }
    });
  });
}
