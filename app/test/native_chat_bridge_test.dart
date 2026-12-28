import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/runtime/native_ai_bridge.dart';

/// Bridge coverage for the streaming chat chain: the generation
/// parameters reach the native side (this is where the former 256-token
/// default lived), the event channel payloads parse into the sealed
/// event types, and the resource accumulates sanitized snapshots.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('com.fouaadai.liveflow/ai');
  const eventChannelName = 'com.fouaadai.liveflow/ai_chat_events';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  MockStreamHandlerEventSink? eventSink;

  setUp(() {
    calls = [];
    eventSink = null;
    messenger.setMockMethodCallHandler(methodChannel, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockStreamHandler(
      const EventChannel(eventChannelName),
      MockStreamHandler.inline(
        onListen: (args, events) => eventSink = events,
        onCancel: (args) => eventSink = null,
      ),
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(methodChannel, null);
    messenger.setMockStreamHandler(const EventChannel(eventChannelName), null);
  });

  NativeAiBridge bridge() => NativeAiBridge(
        channel: methodChannel,
        chatEventChannel: const EventChannel(eventChannelName),
      );

  test('chat passes maxTokens and temperature through when given', () async {
    await bridge().chat('prompt', maxTokens: 1024, temperature: 0.5);
    final call = calls.single;
    expect(call.method, 'chat');
    expect(call.arguments, {
      'prompt': 'prompt',
      'maxTokens': 1024,
      'temperature': 0.5,
    });
  });

  test('chat omits the optional parameters when not given', () async {
    await bridge().chat('prompt');
    expect(calls.single.arguments, {'prompt': 'prompt'});
  });

  test('startChatStream and stopChatStream hit the native handlers',
      () async {
    await bridge().startChatStream('p', maxTokens: 448);
    await bridge().stopChatStream();
    expect(calls[0].method, 'chatStreamStart');
    expect(calls[0].arguments, {
      'prompt': 'p',
      'maxTokens': 448,
      'temperature': 0.3,
    });
    expect(calls[1].method, 'chatStop');
  });

  test('chatEvents parses token, done and error payloads', () async {
    final eventsFuture = bridge().chatEvents.take(3).toList();
    // Let the stream subscription reach the mock handler.
    await pumpEventQueue();
    eventSink!.success({'type': 'token', 'text': 'Hel'});
    eventSink!.success({'type': 'token', 'text': 'lo'});
    eventSink!.success({'type': 'done', 'text': 'Hello', 'stopped': true});
    final events = await eventsFuture;
    expect(events[0], isA<NativeChatToken>());
    expect((events[0] as NativeChatToken).text, 'Hel');
    expect(events[1], isA<NativeChatToken>());
    final done = events[2] as NativeChatDone;
    expect(done.text, 'Hello');
    expect(done.stopped, isTrue);
  });

  test('chatEvents parses an error payload', () async {
    final eventsFuture = bridge().chatEvents.take(1).toList();
    await pumpEventQueue();
    eventSink!.success({
      'type': 'error',
      'code': 'LLM_FAILED',
      'message': 'decode failed',
    });
    final events = await eventsFuture;
    final error = events.single as NativeChatError;
    expect(error.code, 'LLM_FAILED');
    expect(error.message, 'decode failed');
  });

  test('NativeLlmResource.chatStreamed accumulates sanitized snapshots and '
      'the done text is authoritative', () async {
    final resource = NativeLlmResource(
      id: 'fake',
      modelPath: '/tmp/fake.gguf',
      ctx: 2048,
      bridge: bridge(),
    );
    final snapshotsFuture = resource
        .chatStreamed('question', maxTokens: 1024)
        .toList();
    await pumpEventQueue();
    expect(calls.single.method, 'chatStreamStart');
    expect((calls.single.arguments as Map)['maxTokens'], 1024);
    eventSink!.success({'type': 'token', 'text': 'Hel'});
    eventSink!.success({'type': 'token', 'text': 'lo'});
    eventSink!.success({'type': 'done', 'text': 'Hello!', 'stopped': false});
    final snapshots = await snapshotsFuture;
    expect(snapshots, ['Hel', 'Hello', 'Hello!']);
    expect(resource.contextSize, 2048);
  });

  test('cancelling the streamed subscription stops the native generation',
      () async {
    final resource = NativeLlmResource(
      id: 'fake',
      modelPath: '/tmp/fake.gguf',
      ctx: 2048,
      bridge: bridge(),
    );
    final subscription =
        resource.chatStreamed('q', maxTokens: 10).listen((_) {});
    await pumpEventQueue();
    await subscription.cancel();
    await pumpEventQueue();
    expect(
      calls.map((call) => call.method),
      containsAllInOrder(['chatStreamStart', 'chatStop']),
    );
  });
}
