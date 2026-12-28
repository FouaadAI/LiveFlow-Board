import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/emergency_info.dart';
import 'package:liveflow/core/services/panic_stop.dart';

void main() {
  group('guest allowlist (Python travel_emergency.GUEST_MODULES)', () {
    test('guest modules are accessible, personal ones are not', () {
      expect(guestCanAccess('recipes'), isTrue);
      expect(guestCanAccess('Emergency'), isTrue);
      expect(guestCanAccess('diary'), isFalse);
      expect(guestCanAccess('notes'), isFalse);
      expect(guestCanAccess('settings'), isFalse);
    });
  });

  group('lockscreenSummary (Python EmergencyCard._lockscreen_summary)', () {
    test('blood group plus first three allergies', () {
      expect(
        lockscreenSummary(
          bloodGroup: '0+',
          allergies: ['Nüsse', 'Penicillin', 'Staub', 'Laktose'],
        ),
        '0+ | Allergien: Nüsse, Penicillin, Staub',
      );
    });

    test('blood group only / allergies only', () {
      expect(lockscreenSummary(bloodGroup: 'A-'), 'A-');
      expect(lockscreenSummary(allergies: ['Nüsse']), 'Allergien: Nüsse');
    });

    test('empty card falls back', () {
      expect(lockscreenSummary(), 'Keine Angaben');
      expect(lockscreenSummary(bloodGroup: '  ', allergies: const []),
          'Keine Angaben');
      expect(lockscreenSummary(emptyFallback: 'No data'), 'No data');
    });

    test('splitAllergyText parses the free-text card field', () {
      expect(splitAllergyText('Nüsse, Penicillin; Staub\nLaktose'),
          ['Nüsse', 'Penicillin', 'Staub', 'Laktose']);
      expect(splitAllergyText(null), isEmpty);
      expect(splitAllergyText(''), isEmpty);
    });
  });

  group('clampMinPresses (Python clamp_min_presses)', () {
    test('6..10 accepted, everything else throws', () {
      expect(clampMinPresses(6), 6);
      expect(clampMinPresses(8), 8);
      expect(clampMinPresses(10), 10);
      for (final bad in [0, 5, 11, -3]) {
        expect(() => clampMinPresses(bad), throwsArgumentError);
      }
    });
  });

  group('EmergencyPressCounter (Python EmergencyTrigger.press)', () {
    test('triggers exactly at min_presses and clears the sequence', () {
      final counter = EmergencyPressCounter(minPresses: 6);
      for (var i = 0; i < 5; i++) {
        final r = counter.press(i * 0.5);
        expect(r.triggered, isFalse);
        expect(r.count, i + 1);
        expect(r.progress, '${i + 1} / 6');
      }
      final fired = counter.press(2.5);
      expect(fired.triggered, isTrue);
      expect(counter.pressed, 0);
      // Next press starts a fresh sequence.
      expect(counter.press(3.0).count, 1);
    });

    test('interval gap expires the sequence', () {
      final counter = EmergencyPressCounter(minPresses: 6);
      counter.press(0);
      counter.press(0.5);
      final r = counter.press(2.0); // 1.5 s gap > 1.2 s + eps
      expect(r.expired, isTrue);
      expect(r.resetReason, 'interval_gap');
      expect(r.count, 1);
    });

    test('gap exactly at the interval boundary does not expire', () {
      final counter = EmergencyPressCounter(minPresses: 8);
      counter.press(0);
      final r = counter.press(1.2);
      expect(r.expired, isFalse);
      expect(r.count, 2);
    });

    test('effective window follows the Python formula', () {
      // max(window, interval * (min-1) + 0.05): for 8 presses that is
      // max(6.0, 8.45) = 8.45 s, so a full-speed sequence can complete.
      expect(EmergencyPressCounter(minPresses: 8).effectiveWindowSeconds,
          closeTo(8.45, 0.001));
      expect(EmergencyPressCounter(minPresses: 6).effectiveWindowSeconds,
          closeTo(6.05, 0.001));
      // A long gap is reported as interval_gap (Python checks it first).
      final counter = EmergencyPressCounter(minPresses: 10);
      counter.press(0);
      final r = counter.press(11.0);
      expect(r.expired, isTrue);
      expect(r.resetReason, 'interval_gap');
    });

    test('reset drops the counted presses', () {
      final counter = EmergencyPressCounter(minPresses: 6);
      counter.press(0);
      counter.press(0.1);
      expect(counter.reset(), 2);
      expect(counter.pressed, 0);
    });
  });

  group('PanicStop (Python modules/panic_stop.py)', () {
    test('stopAll runs every registered component once', () async {
      final calls = <String>[];
      final panic = PanicStop()
        ..registerTts(() => calls.add('tts'))
        ..registerMediaPlayer(() => calls.add('media'));
      final report = await panic.stopAll();
      expect(calls, containsAll(['tts', 'media']));
      expect(report.stopped, ['media_player', 'tts']);
      expect(report.failed, isEmpty);
    });

    test('second stopAll is idempotent (no further calls)', () async {
      var calls = 0;
      final panic = PanicStop()..registerTts(() => calls++);
      await panic.stopAll();
      final second = await panic.stopAll();
      expect(calls, 1);
      expect(second.isEmpty, isTrue);
    });

    test('re-registering re-arms a component', () async {
      var calls = 0;
      final panic = PanicStop()..registerTts(() => calls++);
      await panic.stopAll();
      panic.registerTts(() => calls++);
      await panic.stopAll();
      expect(calls, 2);
    });

    test('failures are collected, do not abort the sweep, and stay pending',
        () async {
      var goodCalls = 0;
      var badCalls = 0;
      final panic = PanicStop()
        ..register('bad', () {
          badCalls++;
          throw StateError('boom');
        })
        ..registerTts(() => goodCalls++);
      final report = await panic.stopAll();
      expect(report.stopped, ['tts']);
      expect(report.failed, ['bad']);
      expect(report.errors['bad'], contains('boom'));
      // Failed component is retried on the next sweep; the good one is not.
      await panic.stopAll();
      expect(badCalls, 2);
      expect(goodCalls, 1);
    });

    test('resetCycle re-arms everything; clear forgets all', () async {
      var calls = 0;
      final panic = PanicStop()..registerTts(() => calls++);
      await panic.stopAll();
      panic.resetCycle();
      await panic.stopAll();
      expect(calls, 2);
      panic.clear();
      expect(panic.names, isEmpty);
      expect(panic.lastReport, isNull);
    });

    test('empty component name is rejected', () {
      expect(() => PanicStop().register('  ', () {}), throwsArgumentError);
    });
  });
}
