import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/db/app_database.dart';
import 'package:liveflow/core/lifecycle/lifecycle_coordinator.dart';
import 'package:liveflow/core/runtime/model_lifecycle_manager.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('ResourceArbiter', () {
    test('activate unloads the previous resource before loading the next', () async {
      final events = <String>[];
      final arbiter = ResourceArbiter(
        onEvent: (event) => events.add('${event.type}:${event.kind.name}:${event.id}'),
      );
      final llm = FakeRuntimeResource(kind: ResourceKind.llm, id: 'llm-1', loadDelay: const Duration(milliseconds: 10));
      final stt = FakeRuntimeResource(kind: ResourceKind.stt, id: 'stt-1', loadDelay: const Duration(milliseconds: 5));

      await arbiter.activate(llm);
      expect(arbiter.active, same(llm));
      expect(arbiter.activeKind, ResourceKind.llm);
      expect(llm.isLoaded, isTrue);

      await arbiter.activate(stt);
      expect(llm.isLoaded, isFalse);
      expect(llm.unloadCount, 1);
      expect(stt.isLoaded, isTrue);
      expect(arbiter.active, same(stt));
      expect(arbiter.events.map((e) => '${e.type}:${e.kind.name}:${e.id}'), [
        'load:llm:llm-1',
        'unload:llm:llm-1',
        'load:stt:stt-1',
      ]);
      expect(events, hasLength(3));
      expect(arbiter.events.every((e) => e.timestamp.isUtc), isTrue);
    });

    test('only one resource is loaded at a time under concurrent requests', () async {
      final arbiter = ResourceArbiter();
      final llm = FakeRuntimeResource(kind: ResourceKind.llm, id: 'llm', loadDelay: const Duration(milliseconds: 20));
      final tts = FakeRuntimeResource(kind: ResourceKind.tts, id: 'tts', loadDelay: const Duration(milliseconds: 20));
      final stt = FakeRuntimeResource(kind: ResourceKind.stt, id: 'stt', loadDelay: const Duration(milliseconds: 20));

      await Future.wait([
        arbiter.activate(llm),
        arbiter.activate(tts),
        arbiter.activate(stt),
      ]);

      expect(arbiter.active, same(stt));
      expect(stt.isLoaded, isTrue);
      expect(llm.isLoaded, isFalse);
      expect(tts.isLoaded, isFalse);
      for (final resource in [llm, tts, stt]) {
        expect(resource.maxConcurrentLoads, 1);
      }
      expect(
        arbiter.events.where((e) => e.type == 'unload').map((e) => e.id).toSet(),
        {'llm', 'tts'},
      );
      var loadedCount = 0;
      for (final event in arbiter.events) {
        if (event.type == 'load') loadedCount++;
        if (event.type == 'unload') loadedCount--;
        expect(loadedCount, inInclusiveRange(0, 1), reason: 'at most one resource active: $event');
      }
      expect(loadedCount, 1);
    });

    test('activating the already active resource is a no-op', () async {
      final arbiter = ResourceArbiter();
      final llm = FakeRuntimeResource(kind: ResourceKind.llm, id: 'llm');
      await arbiter.activate(llm);
      await arbiter.activate(llm);
      expect(llm.loadCount, 1);
      expect(llm.unloadCount, 0);
      expect(arbiter.events, hasLength(1));
    });

    test('release unloads only matching kind; releaseAll unloads everything', () async {
      final arbiter = ResourceArbiter();
      final llm = FakeRuntimeResource(kind: ResourceKind.llm, id: 'llm');
      await arbiter.activate(llm);

      await arbiter.release(ResourceKind.stt);
      expect(llm.isLoaded, isTrue);
      expect(arbiter.hasActive, isTrue);

      await arbiter.release(ResourceKind.llm);
      expect(llm.isLoaded, isFalse);
      expect(arbiter.hasActive, isFalse);

      final tts = FakeRuntimeResource(kind: ResourceKind.tts, id: 'tts');
      await arbiter.activate(tts);
      await arbiter.releaseAll();
      expect(tts.isLoaded, isFalse);
      expect(arbiter.hasActive, isFalse);
      await arbiter.releaseAll(); // idempotent
    });

    test('a failing load leaves no active resource and the mutex keeps working', () async {
      final arbiter = ResourceArbiter();
      final good = FakeRuntimeResource(kind: ResourceKind.tts, id: 'good');
      final bad = FakeRuntimeResource(kind: ResourceKind.llm, id: 'bad', failOnLoad: true);
      await arbiter.activate(good);

      await expectLater(arbiter.activate(bad), throwsA(isA<StateError>()));
      expect(good.isLoaded, isFalse, reason: 'old resource was unloaded first');
      expect(bad.isLoaded, isFalse);
      expect(arbiter.hasActive, isFalse);
      expect(arbiter.events.map((e) => '${e.type}:${e.id}'), ['load:good', 'unload:good']);

      final next = FakeRuntimeResource(kind: ResourceKind.stt, id: 'next');
      await arbiter.activate(next);
      expect(arbiter.active, same(next));
    });

    test('runExclusive serializes actions in order', () async {
      final arbiter = ResourceArbiter();
      final order = <String>[];
      final slow = arbiter.runExclusive(() async {
        order.add('slow-start');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        order.add('slow-end');
        return 1;
      });
      final fast = arbiter.runExclusive(() async {
        order.add('fast');
        return 2;
      });
      expect(await slow, 1);
      expect(await fast, 2);
      expect(order, ['slow-start', 'slow-end', 'fast']);
    });
  });

  group('ModelLifecycleManager', () {
    test('unloads resources the new module does not need', () async {
      final arbiter = ResourceArbiter();
      final lifecycle = ModelLifecycleManager(arbiter);
      final tts = FakeRuntimeResource(kind: ResourceKind.tts, id: 'piper');
      final stt = FakeRuntimeResource(kind: ResourceKind.stt, id: 'whisper');

      await lifecycle.activate(tts);
      await lifecycle.onModuleChanged('mushaf');
      expect(tts.isLoaded, isTrue, reason: 'mushaf needs TTS');
      await lifecycle.onModuleChanged('kids');
      expect(tts.isLoaded, isTrue, reason: 'kids needs TTS');
      await lifecycle.onModuleChanged('scribe');
      expect(tts.isLoaded, isFalse, reason: 'scribe needs STT/LLM, not TTS');
      expect(lifecycle.active, isNull);

      await lifecycle.activate(stt);
      await lifecycle.onModuleChanged('voice');
      expect(stt.isLoaded, isTrue, reason: 'voice needs STT');
      await lifecycle.onModuleChanged('home');
      expect(stt.isLoaded, isFalse);
      expect(lifecycle.activeKind, isNull);
    });

    test('unloads on switch from mushaf (tts/audio) to kids (tts only)', () async {
      final arbiter = ResourceArbiter();
      final lifecycle = ModelLifecycleManager(arbiter);
      final audio = FakeRuntimeResource(kind: ResourceKind.audio, id: 'quran-audio');
      await lifecycle.activate(audio);
      await lifecycle.onModuleChanged('mushaf');
      expect(audio.isLoaded, isTrue);
      await lifecycle.onModuleChanged('kids');
      expect(audio.isLoaded, isFalse);
      await lifecycle.onModuleChanged('unknown-module');
      expect(lifecycle.active, isNull);
    });

    test('default module resource map and unloadAll', () async {
      expect(ModelLifecycleManager.defaultModuleResources['voice'],
          {ResourceKind.stt, ResourceKind.tts, ResourceKind.llm});
      expect(ModelLifecycleManager.defaultModuleResources['home'], isEmpty);
      final arbiter = ResourceArbiter();
      final lifecycle = ModelLifecycleManager(arbiter);
      final llm = FakeRuntimeResource(kind: ResourceKind.llm, id: 'llm');
      await lifecycle.activate(llm);
      await lifecycle.unloadAll();
      expect(llm.isLoaded, isFalse);
      expect(arbiter.hasActive, isFalse);
    });
  });

  group('LifecycleCoordinator', () {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('liveflow_lifecycle_');
    });

    tearDown(() async {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('pause stores a checkpoint; shutdown unloads, flushes and closes the DB', () async {
      final path = p.join(temp.path, 'liveflow.db');
      final db = await AppDatabase.open(path: path, factory: factory);
      final arbiter = ResourceArbiter();
      final lifecycle = ModelLifecycleManager(arbiter);
      final llm = FakeRuntimeResource(kind: ResourceKind.llm, id: 'llm');
      await lifecycle.activate(llm);

      var shutdownCalls = 0;
      final coordinator = LifecycleCoordinator(
        db: db,
        lifecycle: lifecycle,
        sessionId: 'session-test',
        shutdownCallback: () async => shutdownCalls++,
      );

      await coordinator.onPause(
        activeGoal: 'quran',
        pendingAction: 'open 2:255',
        uiStateJson: '{"surah":2}',
      );
      expect(coordinator.checkpointCount, 1);
      final saved = await db.latestCheckpoint();
      expect(saved!['session_id'], 'session-test');
      expect(saved['active_goal'], 'quran');
      expect(saved['pending_action'], 'open 2:255');
      expect(saved['ui_state_json'], '{"surah":2}');
      expect(await coordinator.recover(), isNotNull);

      await coordinator.onResume();
      final events = await db.listRuntimeEvents();
      expect(events.map((e) => e['event_type']), containsAll(['lifecycle.pause', 'lifecycle.resume']));

      await coordinator.onShutdown(activeGoal: 'quran', pendingAction: 'resume later');
      expect(coordinator.isShutDown, isTrue);
      expect(llm.isLoaded, isFalse, reason: 'runtime unloaded on shutdown');
      expect(arbiter.hasActive, isFalse);
      expect(shutdownCalls, 1);
      expect(coordinator.checkpointCount, 2);

      // Idempotent: a second shutdown does nothing.
      await coordinator.onShutdown();
      expect(coordinator.checkpointCount, 2);
      expect(shutdownCalls, 1);

      // Pause/resume after shutdown are ignored.
      await coordinator.onPause(activeGoal: 'ignored');
      expect(coordinator.checkpointCount, 2);

      // The database has been closed and flushed: reopen and verify.
      final wal = File('$path-wal');
      if (wal.existsSync()) expect(wal.lengthSync(), 0);
      final reopened = await AppDatabase.open(path: path, factory: factory);
      final latest = await reopened.latestCheckpoint();
      expect(latest!['pending_action'], 'resume later');
      final shutdownEvent = (await reopened.listRuntimeEvents())
          .firstWhere((e) => e['event_type'] == 'lifecycle.shutdown' && e['detail'] == 'checkpoint=2');
      expect(shutdownEvent, isNotNull);
      await reopened.close();
    });

    test('works without a database and never throws on failures', () async {
      final arbiter = ResourceArbiter();
      final lifecycle = ModelLifecycleManager(arbiter);
      final coordinator = LifecycleCoordinator(db: null, lifecycle: lifecycle, sessionId: 's');
      await coordinator.onPause();
      await coordinator.onResume();
      expect(coordinator.checkpointCount, 1);
      expect(await coordinator.recover(), isNull);
      await coordinator.onShutdown();
      expect(coordinator.isShutDown, isTrue);
    });
  });
}
