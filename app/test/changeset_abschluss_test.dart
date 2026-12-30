import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/download/pack_manifest.dart';
import 'package:liveflow/core/i18n/number_format.dart';
import 'package:liveflow/core/services/kids_lock.dart';
import 'package:liveflow/core/services/reader_service.dart';
import 'package:liveflow/core/services/senior_mode.dart';
import 'package:liveflow/core/settings/app_settings.dart';
import 'package:liveflow/core/update/pack_integrity.dart';
import 'package:liveflow/features/common/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Abschluss-Set (final screen audit A1–A14): service-level coverage
/// for the fixes — settings clamp/low-stimulus bundle, medication
/// edit/delete, calendar + list CRUD, reader book deletion, the kids
/// lock, the emergency dialer channel, pack integrity and the
/// localized date/timer formats.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  group('A1 settings: ruler position clamp + low-stimulus bundle', () {
    test('clampRulerPosition snaps to the 5-% grid and clamps 0..100', () {
      expect(AppSettings.clampRulerPosition(-5), 0);
      expect(AppSettings.clampRulerPosition(0), 0);
      expect(AppSettings.clampRulerPosition(42), 40);
      expect(AppSettings.clampRulerPosition(43), 45);
      expect(AppSettings.clampRulerPosition(97), 95);
      expect(AppSettings.clampRulerPosition(98), 100);
      expect(AppSettings.clampRulerPosition(140), 100);
    });

    test('low-stimulus bundle: ON sets ruler+dim+slow voice, OFF only lifts the mode', () async {
      final dir = await Directory.systemTemp.createTemp('lf_abschluss_');
      addTearDown(() => dir.delete(recursive: true));
      final db = await AppDatabase.open(
        path: p.join(dir.path, 'liveflow.db'),
        factory: factory,
      );
      addTearDown(db.close);
      final controller = SettingsController(DbSettingsStore(db));
      await controller.load();
      await controller.setSpeechRateFactor(1.2);

      await controller.setLowStimulusMode(true);
      var s = controller.value;
      expect(s.lowStimulusMode, isTrue);
      expect(s.readingRuler, isTrue);
      expect(s.readingRulerDim, isTrue);
      expect(s.speechRateFactor, AppSettings.lowStimulusSpeechRate);

      await controller.setLowStimulusMode(false);
      s = controller.value;
      expect(s.lowStimulusMode, isFalse);
      // The bundled switches stay as the user left them.
      expect(s.readingRuler, isTrue);
      expect(s.readingRulerDim, isTrue);

      // Persisted across a reload.
      final reloaded = SettingsController(DbSettingsStore(db));
      await reloaded.load();
      expect(reloaded.value.readingRulerPosition,
          const AppSettings().readingRulerPosition);
    });
  });

  group('A1 reading ruler overlay rendering', () {
    Widget harness(ReadingRulerOverlay overlay) => MaterialApp(
          home: Scaffold(body: SizedBox(height: 400, child: overlay)),
        );

    testWidgets('disabled renders only the child', (tester) async {
      await tester.pumpWidget(harness(const ReadingRulerOverlay(
        enabled: false,
        child: Text('body'),
      )));
      expect(find.text('body'), findsOneWidget);
      expect(find.byType(DecoratedBox), findsNothing);
    });

    testWidgets('dim layers flank a 44px band centered on the position', (tester) async {
      await tester.pumpWidget(harness(const ReadingRulerOverlay(
        enabled: true,
        positionPercent: 50,
        child: Text('body'),
      )));
      final boxes = tester.widgetList<DecoratedBox>(find.byType(DecoratedBox)).toList();
      // top dim + bottom dim + band
      expect(boxes.length, 3);
      final sizes = boxes.map((b) => tester.getSize(find.byWidget(b))).toList();
      // 400px height, center 200, band 44 -> top dim is 178 high.
      expect(sizes[0].height, 178);
      expect(sizes[1].height, 178);
      expect(sizes[2].height, ReadingRulerOverlay.bandHeight);
      final dimColor =
          (boxes[0].decoration as BoxDecoration).color;
      expect(dimColor, const Color.fromRGBO(0, 0, 0, ReadingRulerOverlay.dimAlpha));
    });

    testWidgets('dim off renders only the band; neutral uses the neutral colour', (tester) async {
      await tester.pumpWidget(harness(const ReadingRulerOverlay(
        enabled: true,
        positionPercent: 50,
        dim: false,
        neutral: true,
        child: Text('body'),
      )));
      final boxes = tester.widgetList<DecoratedBox>(find.byType(DecoratedBox)).toList();
      expect(boxes.length, 1);
      final scheme = Theme.of(tester.element(find.byType(Scaffold))).colorScheme;
      final band = boxes.single.decoration as BoxDecoration;
      expect(band.color, scheme.onSurfaceVariant.withValues(alpha: 0.10));
    });
  });

  group('A5 senior medications: edit + delete', () {
    test('update renames and re-hours, keeping the confirmation day', () async {
      final service = SeniorModeService();
      await service.addMedication('Aspirin', 8);
      await service.confirmMed('Aspirin', today: '2026-12-29');
      final ok = await service.updateMedication('aspirin',
          newName: 'Aspirin 100', newHour: 9);
      expect(ok, isTrue);
      expect(service.medications.single.name, 'Aspirin 100');
      expect(service.medications.single.atHour, 9);
      expect(service.medications.single.lastConfirmedDay, '2026-12-29');
    });

    test('update/remove of unknown meds return false; validation matches add', () async {
      final service = SeniorModeService();
      await service.addMedication('Aspirin', 8);
      expect(
        await service.updateMedication('Nope', newName: 'X', newHour: 1),
        isFalse,
      );
      await expectLater(
        service.updateMedication('Aspirin', newName: ' ', newHour: 1),
        throwsArgumentError,
      );
      await expectLater(
        service.updateMedication('Aspirin', newName: 'X', newHour: 24),
        throwsArgumentError,
      );
      expect(await service.removeMedication('ASPIRIN'), isTrue);
      expect(service.medications, isEmpty);
      expect(await service.removeMedication('Aspirin'), isFalse);
    });
  });

  group('A6 calendar events + lists CRUD', () {
    late AppDatabase db;
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('lf_abschluss_db_');
      db = await AppDatabase.open(
        path: p.join(dir.path, 'liveflow.db'),
        factory: factory,
      );
    });

    tearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });

    test('events can be updated and deleted', () async {
      final id = await db.addCalendarEvent(
        title: 'Dentist',
        startAt: DateTime.utc(2026, 12, 30, 9),
        reminderMinutes: 60,
      );
      final ok = await db.updateCalendarEvent(
        id: id,
        title: 'Dentist (moved)',
        startAt: DateTime.utc(2026, 12, 30, 11),
        reminderMinutes: 15,
      );
      expect(ok, isTrue);
      var events = await db.listUpcomingEvents();
      expect(events.single['title'], 'Dentist (moved)');
      expect(events.single['reminder_minutes'], 15);
      expect(await db.updateCalendarEvent(
        id: 9999,
        title: 'X',
        startAt: DateTime.utc(2026, 12, 30),
      ), isFalse);
      expect(await db.deleteCalendarEvent(id), isTrue);
      events = await db.listUpcomingEvents();
      expect(events, isEmpty);
      expect(await db.deleteCalendarEvent(id), isFalse);
    });

    test('list items keep type + quantity and can be edited/deleted', () async {
      final milk = await db.addTask(
          title: 'Milk', listType: 'shopping', quantity: '1 l');
      await db.addTask(title: 'Call mom', listType: 'todo');
      var items = await db.listListItems();
      expect(items.length, 2);
      final milkRow = items.firstWhere((r) => r['id'] == milk);
      expect(milkRow['list_type'], 'shopping');
      expect(milkRow['quantity'], '1 l');

      final shopping = await db.listListItems(listType: 'shopping');
      expect(shopping.length, 1);

      expect(
        await db.updateListItem(id: milk, title: 'Oat milk', quantity: '2 l'),
        isTrue,
      );
      items = await db.listListItems();
      final updated = items.firstWhere((r) => r['id'] == milk);
      expect(updated['title'], 'Oat milk');
      expect(updated['quantity'], '2 l');

      expect(await db.deleteListItem(milk), isTrue);
      expect((await db.listListItems()).length, 1);
      expect(await db.deleteListItem(milk), isFalse);
    });
  });

  group('A10 reader: deleteBook removes the book and its sentences only', () {
    test('deleteBook cascades sentences, clips stay untouched', () async {
      final dir = await Directory.systemTemp.createTemp('lf_abschluss_rd_');
      addTearDown(() => dir.delete(recursive: true));
      final db = await AppDatabase.open(
        path: p.join(dir.path, 'liveflow.db'),
        factory: factory,
      );
      addTearDown(db.close);
      final reader = ReaderService(db);
      final bookId = await reader.addBook(title: 'Dune', author: 'Herbert');
      await reader.importSentences(bookId, 0, 'One. Two. Three.');
      final clipId = await reader.addClip(
        title: 'Clip',
        fullText: 'Alpha. Beta.',
        sourceLabel: 'test',
      );
      expect((await reader.library()).length, 1);

      expect(await reader.deleteBook(bookId), isTrue);
      expect(await reader.library(), isEmpty);
      final sentences = await db.db.query(
        'book_sentences',
        where: 'book_id = ?',
        whereArgs: [bookId],
      );
      expect(sentences, isEmpty);
      // The standalone clip is independent of the book and survives.
      expect((await reader.listClips()).map((c) => c.id), [clipId]);
      expect(await reader.deleteBook(bookId), isFalse);
      expect(() => reader.deleteBook(0), throwsArgumentError);
    });
  });

  group('A9 kids lock', () {
    KidsLockController makeController(Map<String, String> store) =>
        KidsLockController(
          read: (key) async => store[key],
          write: (key, value) async => store[key] = value,
        );

    test('set/engage/unlock round trip with salted hash (never the PIN)', () async {
      final store = <String, String>{};
      final lock = makeController(store);
      await lock.restore();
      expect(lock.hasPin, isFalse);
      lock.engage();
      expect(lock.locked, isFalse, reason: 'cannot engage without a PIN');

      await lock.setPin('1234');
      expect(lock.hasPin, isTrue);
      expect(store.values.single, isNot(contains('1234')));
      expect(store.values.single, contains(':'));

      lock.engage();
      expect(lock.locked, isTrue);
      expect(lock.tryUnlock('0000'), isFalse);
      expect(lock.locked, isTrue);
      expect(lock.tryUnlock('1234'), isTrue);
      expect(lock.locked, isFalse);
    });

    test('PIN validation and persistence across instances', () async {
      final store = <String, String>{};
      final lock = makeController(store);
      await expectLater(lock.setPin('123'), throwsArgumentError);
      await expectLater(lock.setPin('1234567'), throwsArgumentError);
      await expectLater(lock.setPin('12a4'), throwsArgumentError);
      await lock.setPin('987654');

      final restored = makeController(store);
      await restored.restore();
      expect(restored.hasPin, isTrue);
      restored.engage();
      expect(restored.tryUnlock('987654'), isTrue);

      await restored.clearPin();
      expect(restored.hasPin, isFalse);
      expect(restored.locked, isFalse);
    });

    test('phase 4: PIN management verifies the current PIN first',
        () async {
      final store = <String, String>{};
      final lock = makeController(store);
      await lock.setPin('1234');

      expect(lock.verifyPin('1234'), isTrue);
      expect(lock.verifyPin('0000'), isFalse);

      // Wrong current PIN: nothing changes.
      expect(
        await lock.changePin(currentPin: '0000', newPin: '5555'),
        isFalse,
      );
      expect(lock.verifyPin('1234'), isTrue);
      expect(await lock.removePin('0000'), isFalse);
      expect(lock.hasPin, isTrue);

      // Right current PIN: change works, old PIN dies.
      expect(
        await lock.changePin(currentPin: '1234', newPin: '5555'),
        isTrue,
      );
      expect(lock.verifyPin('1234'), isFalse);
      expect(lock.verifyPin('5555'), isTrue);

      // Removal needs the (new) current PIN too.
      expect(await lock.removePin('5555'), isTrue);
      expect(lock.hasPin, isFalse);
      expect(lock.locked, isFalse);
    });

    test('phase 4: unlock throttles after 5 wrong attempts (30 s, '
        'even the right PIN waits)', () async {
      final store = <String, String>{};
      var now = DateTime(2026, 12, 30, 12);
      final lock = KidsLockController(
        read: (key) async => store[key],
        write: (key, value) async => store[key] = value,
        clock: () => now,
      );
      await lock.setPin('1234');
      lock.engage();
      for (var i = 0; i < 4; i++) {
        expect(lock.tryUnlock('0000'), isFalse);
        expect(lock.isThrottled, isFalse);
      }
      expect(lock.tryUnlock('0000'), isFalse);
      expect(lock.isThrottled, isTrue);
      expect(lock.lockoutRemaining.inSeconds, 30);
      // Even the correct PIN is refused during the lockout.
      expect(lock.tryUnlock('1234'), isFalse);
      expect(lock.locked, isTrue);
      now = now.add(const Duration(seconds: 31));
      expect(lock.isThrottled, isFalse);
      expect(lock.tryUnlock('1234'), isTrue);
      expect(lock.locked, isFalse);
    });
  });

  group('A7 emergency dialer channel', () {
    const channel = MethodChannel('com.fouaadai.liveflow/device');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('dial trims and forwards the number, true on success', () async {
      MethodCall? seen;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        seen = call;
        return true;
      });
      final dialer = MethodChannelPhoneDialer(channel: channel);
      expect(await dialer.dial('  +49 30 123  '), isTrue);
      expect(seen!.method, 'dial');
      expect(seen!.arguments, {'number': '+49 30 123'});
    });

    test('empty number never reaches the channel; platform errors read as false', () async {
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls++;
        throw PlatformException(code: 'DIAL_FAILED');
      });
      final dialer = MethodChannelPhoneDialer(channel: channel);
      expect(await dialer.dial('   '), isFalse);
      expect(calls, 0);
      expect(await dialer.dial('123'), isFalse);
      expect(calls, 1);
    });
  });

  group('A12 pack integrity checker', () {
    Pack packWith(List<DirectFile> files) => Pack(
          id: 'test.pack',
          type: 'data',
          channel: 'packs',
          version: '1',
          title: 'Test pack',
          description: '',
          sizeBytes: 0,
          minFreeStorageMb: 0,
          minFreeRamMb: 0,
          changelog: '',
          bundled: false,
          requires: const [],
          archives: const [],
          files: files,
        );

    test('ok / mismatch / missing / not-verifiable verdicts', () async {
      final dir = await Directory.systemTemp.createTemp('lf_abschluss_pk_');
      addTearDown(() => dir.delete(recursive: true));
      final bytes = utf8.encode('hello integrity');
      final file = File(p.join(dir.path, 'data', 'a.txt'));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      final good = DirectFile(
        targetPath: 'data/a.txt',
        urls: const ['https://example.invalid/a'],
        sizeBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
      final checker = PackIntegrityChecker(dataRoot: dir.path);

      final ok = await checker.verify(packWith([good]));
      expect(ok.status, PackIntegrityStatus.ok);
      expect(ok.checkedFiles, 1);

      await file.writeAsBytes(utf8.encode('tampered content'));
      final bad = await checker.verify(packWith([good]));
      expect(bad.status, PackIntegrityStatus.mismatch);
      expect(bad.detail, 'data/a.txt');

      await file.delete();
      final missing = await checker.verify(packWith([good]));
      expect(missing.status, PackIntegrityStatus.missing);

      final unverifiable = await checker.verify(packWith(const []));
      expect(unverifiable.status, PackIntegrityStatus.notVerifiable);
    });
  });

  group('A14 localized date/timer formats', () {
    test('timer keeps mm:ss / h:mm:ss shape with localized digits', () {
      expect(
        formatTimerForLang(const Duration(minutes: 5, seconds: 3), 'en'),
        '05:03',
      );
      expect(
        formatTimerForLang(
            const Duration(hours: 1, minutes: 2, seconds: 3), 'en'),
        '01:02:03',
      );
      expect(
        formatTimerForLang(const Duration(minutes: 5, seconds: 3), 'ar'),
        '٠٥:٠٣',
      );
    });

    test('dates render dd.mm.yyyy localized; garbage passes through', () {
      final date = DateTime(2026, 12, 29, 14, 5);
      expect(formatDateForLang(date, 'de'), '29.12.2026');
      expect(formatDateForLang(date, 'ar'), '٢٩.١٢.٢٠٢٦');
      expect(
        formatDateTimeForLang('2026-12-29T13:05:00.000Z', 'en'),
        contains('29.12.2026'),
      );
      expect(formatDateTimeForLang('not a date', 'en'), 'not a date');
      expect(formatDateTimeForLang(null, 'en'), '');
    });
  });
}
