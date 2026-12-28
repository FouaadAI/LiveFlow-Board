import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liveflow/app.dart';
import 'package:liveflow/core/device/device_probe.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';
import 'package:liveflow/core/runtime/resource_arbiter.dart';
import 'package:liveflow/core/runtime/voice_pipeline.dart';
import 'package:liveflow/core/services/app_services.dart';
import 'package:liveflow/core/update/update_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_helpers.dart';

/// Scripted streaming LLM for the chat widget tests: emits [pieces] as
/// cumulative snapshots; with [hangAfterFirstPiece] it parks after the
/// first snapshot until [stopGeneration] releases it (the partial answer
/// then completes the stream, like the native stop path).
class FakeStreamingLlm implements StreamingLlmResource {
  FakeStreamingLlm({
    this.pieces = const ['Hello', ' world'],
    this.error,
    this.hangAfterFirstPiece = false,
  });

  List<String> pieces;
  Object? error;
  bool hangAfterFirstPiece;
  int stopCalls = 0;
  Completer<void>? _gate;
  bool _loaded = false;

  @override
  String get id => 'fake-chat-model';

  @override
  ResourceKind get kind => ResourceKind.llm;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async => _loaded = true;

  @override
  Future<void> unload() async => _loaded = false;

  @override
  int get contextSize => 2048;

  @override
  String get modelFamily => 'Fake';

  @override
  Future<String> chat(String prompt) async => pieces.join();

  @override
  Stream<String> chatStreamed(String prompt, {required int maxTokens}) async* {
    var acc = '';
    var emitted = 0;
    for (final piece in pieces) {
      acc += piece;
      emitted++;
      yield acc;
      if (hangAfterFirstPiece && emitted == 1) {
        _gate = Completer<void>();
        await _gate!.future;
        break;
      }
    }
    final failure = error;
    if (failure != null) throw failure;
  }

  @override
  Future<void> stopGeneration() async {
    stopCalls++;
    final gate = _gate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }
}

/// Widget coverage for the chat screen states: no active model (honest
/// state + way to Models), empty history, streaming with stop, and the
/// error path — using the same bootstrap harness as the other widget
/// tests (real FFI database, fake backends).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_chat_widget_');
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {
      // Never mask the real test error with a cleanup failure.
    }
  });

  Future<void> pumpFrames(
    WidgetTester tester, {
    int frames = 8,
    Duration step = const Duration(milliseconds: 120),
  }) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(step);
    }
  }

  Future<void> settleReal(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await pumpFrames(tester, frames: 4);
    }
  }

  Future<AppServices> pumpApp(
    WidgetTester tester, {
    FakeStreamingLlm? llm,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final services = (await tester.runAsync(() => AppServices.bootstrap(
          dataRoot: p.join(temp.path, 'data'),
          dbFactory: factory,
          deviceProbe: FakeDeviceProbe(testDevice()),
          updateService: UpdateService(
            client:
                MockClient((request) async => http.Response('offline', 503)),
          ),
          tts: FakeTtsBackend(),
          stt: FakeSttBackend(),
        )))!;
    await tester.runAsync(() async {
      await services.settingsController
          .update(services.settings.copyWith(onboardingDone: true));
      if (llm != null) services.voicePipeline.llm = llm;
    });
    await tester.pumpWidget(LiveFlowApp(services: services));
    await pumpFrames(tester, frames: 3);
    await settleReal(tester);
    return services;
  }


  /// Cleanup split into separate runAsync calls. A single
  /// runAsync(services.shutdown) deadlocks in the fake-async test zone
  /// once a generation ran: the resource arbiter's future chain was
  /// created from a tap handler (fake zone), and its chained futures
  /// only advance between separate runAsync calls. These steps are the
  /// resource/DB-relevant parts of AppServices.shutdown().
  Future<void> shutdownApp(WidgetTester tester, AppServices services) async {
    await tester.runAsync(() => services.mushafPlayer.stop());
    await tester.runAsync(() => services.lifecycle.unloadAll());
    await tester.runAsync(() => services.db.checkpoint());
    await tester.runAsync(() => services.db.close());
  }

  Future<void> openChat(WidgetTester tester, AppServices services) async {
    String t(String key) => services.i18n.resolve(key, 'en');
    await tester.scrollUntilVisible(
      find.text(t('chat.title')).first,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpFrames(tester);
    await tester.tap(find.text(t('chat.title')).first);
    await pumpFrames(tester);
    await settleReal(tester);
  }

  testWidgets('without an active model the chat says so honestly and '
      'offers the way to Models', (tester) async {
    final services = await pumpApp(tester);
    String t(String key) => services.i18n.resolve(key, 'en');

    await openChat(tester, services);

    expect(find.text(t('chat.no_model')), findsOneWidget);
    expect(find.text(t('chat.open_models')), findsOneWidget);
    // No input bar pretends a chat could work.
    expect(find.byType(TextField), findsNothing);
    expect(find.text(t('chat.empty_hint')), findsNothing);

    await shutdownApp(tester, services);
  });

  testWidgets('with a model: empty hint, send streams the answer into a '
      'bubble and persists the turn', (tester) async {
    final llm = FakeStreamingLlm();
    final services = await pumpApp(tester, llm: llm);
    String t(String key) => services.i18n.resolve(key, 'en');

    await openChat(tester, services);
    expect(find.text(t('chat.empty_hint')), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Hello model');
    await tester.tap(find.text(t('voice.send')));
    await pumpFrames(tester);
    await settleReal(tester);

    expect(find.text('Hello model'), findsOneWidget);
    expect(find.text('Hello world'), findsOneWidget);
    expect(find.text(t('chat.empty_hint')), findsNothing);

    // The turn is persisted in the user DB (survives restarts).
    final rows = await tester.runAsync(() => services.db.listChatMessages());
    expect(rows, hasLength(2));
    expect(rows![0]['role'], 'user');
    expect(rows[1]['role'], 'assistant');
    expect(rows[1]['text'], 'Hello world');

    await shutdownApp(tester, services);
  });

  testWidgets('stop during streaming keeps the partial answer flagged as '
      'stopped', (tester) async {
    final llm = FakeStreamingLlm(
      pieces: const ['Partial', ' rest'],
      hangAfterFirstPiece: true,
    );
    final services = await pumpApp(tester, llm: llm);
    String t(String key) => services.i18n.resolve(key, 'en');

    await openChat(tester, services);
    await tester.enterText(find.byType(TextField), 'Long answer please');
    await tester.tap(find.text(t('voice.send')));
    await pumpFrames(tester);
    await settleReal(tester);

    // The first snapshot is on screen and the stop affordance is up.
    expect(find.text('Partial'), findsOneWidget);
    expect(find.text(t('common.stop')), findsOneWidget);

    await tester.tap(find.text(t('common.stop')));
    await pumpFrames(tester);
    await settleReal(tester);

    expect(llm.stopCalls, greaterThanOrEqualTo(1));
    // The partial answer became a persisted bubble with the stopped flag.
    expect(find.text('Partial'), findsOneWidget);
    expect(find.text(t('chat.stopped')), findsOneWidget);
    final rows = await tester.runAsync(() => services.db.listChatMessages());
    expect(rows, hasLength(2));
    expect(rows![1]['text'], 'Partial');
    expect(rows[1]['stopped'], 1);

    await shutdownApp(tester, services);
  });

  testWidgets('a model error surfaces the honest error message and keeps '
      'only the user message', (tester) async {
    final llm = FakeStreamingLlm(error: StateError('decode failed'));
    final services = await pumpApp(tester, llm: llm);
    String t(String key) => services.i18n.resolve(key, 'en');

    await openChat(tester, services);
    await tester.enterText(find.byType(TextField), 'Will fail');
    await tester.tap(find.text(t('voice.send')));
    await pumpFrames(tester);
    await settleReal(tester);

    expect(find.text(t('chat.error')), findsOneWidget);
    expect(find.text('Will fail'), findsOneWidget);
    final rows = await tester.runAsync(() => services.db.listChatMessages());
    expect(rows, hasLength(1));
    expect(rows!.single['role'], 'user');

    await shutdownApp(tester, services);
  });
}
