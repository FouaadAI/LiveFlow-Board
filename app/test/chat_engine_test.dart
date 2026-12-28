import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/runtime/chat_engine.dart';

/// Engine coverage for the local-model chat: prompt building under the
/// context budget, trimming, streaming order, stop semantics,
/// persistence and the derived generation-token parameter (the former
/// hard-coded 256-token cap is gone).
void main() {
  ChatMessage msg(ChatRole role, String text) => ChatMessage(
        role: role,
        text: text,
        createdAt: DateTime.utc(2026, 1, 1),
      );

  group('ChatBudget.forContext', () {
    test('derives output/input split from the context window', () {
      final b1024 = ChatBudget.forContext(1024);
      expect(b1024.maxOutputTokens, 448);
      expect(b1024.inputTokens, 512);

      final b2048 = ChatBudget.forContext(2048);
      expect(b2048.maxOutputTokens, 1024);
      expect(b2048.inputTokens, 960);

      final b4096 = ChatBudget.forContext(4096);
      expect(b4096.maxOutputTokens, 1024);
      // Input is capped at the Python context guard's per-turn ceiling.
      expect(b4096.inputTokens, 1600);
    });

    test('never exceeds the window and never drops below a floor', () {
      for (final ctx in [512, 768, 1024, 2048, 4096, 8192]) {
        final budget = ChatBudget.forContext(ctx);
        expect(
          budget.maxOutputTokens + budget.inputTokens,
          lessThanOrEqualTo(ctx),
        );
        expect(budget.maxOutputTokens, greaterThanOrEqualTo(128));
      }
    });
  });

  group('ChatEngine prompt building', () {
    test('first turn is sent bare (native side adds its template)', () {
      final engine = ChatEngine(
        generator: FakeChatGenerator(),
        store: InMemoryChatHistoryStore(),
      );
      expect(engine.buildPrompt([msg(ChatRole.user, 'Hello')]), 'Hello');
    });

    test('later turns render the transcript and end with the assistant cue',
        () {
      final engine = ChatEngine(
        generator: FakeChatGenerator(),
        store: InMemoryChatHistoryStore(),
      );
      final prompt = engine.buildPrompt([
        msg(ChatRole.user, 'My name is Ada'),
        msg(ChatRole.assistant, 'Nice to meet you, Ada'),
        msg(ChatRole.user, 'What is my name?'),
      ]);
      expect(
        prompt,
        'User: My name is Ada\n'
        'Assistant: Nice to meet you, Ada\n'
        'User: What is my name?\n'
        'Assistant:',
      );
    });

    test('oldest turns are dropped first and the window starts with a user '
        'turn', () {
      // ctx 1024 -> input budget 512 tokens. Each message below costs
      // ~ (40 chars * 0.4) + 8 = 24 tokens, so only the newest ~20 fit.
      final engine = ChatEngine(
        generator: FakeChatGenerator(contextSize: 1024),
        store: InMemoryChatHistoryStore(),
      );
      final turns = <ChatMessage>[];
      for (var i = 0; i < 30; i++) {
        turns.add(msg(ChatRole.user, 'question number $i padded to length xx'));
        turns.add(msg(ChatRole.assistant, 'answer number $i padded to length xx'));
      }
      turns.add(msg(ChatRole.user, 'the newest question'));
      final prompt = engine.buildPrompt(turns);
      expect(prompt.contains('question number 0'), isFalse);
      expect(prompt.contains('the newest question'), isTrue);
      expect(prompt.startsWith('User:'), isTrue);
      expect(prompt.endsWith('Assistant:'), isTrue);
      // The dropped prefix must not leave a dangling assistant answer:
      // the first kept line is a user turn whose question is present.
      final firstLine = prompt.split('\n').first;
      expect(firstLine, startsWith('User: question number'));
    });

    test('a single oversized message is truncated in the prompt copy only',
        () async {
      final store = InMemoryChatHistoryStore();
      final generator = FakeChatGenerator(contextSize: 1024);
      final engine = ChatEngine(generator: generator, store: store);
      final huge = 'x' * 10000;
      await engine.send(huge).drain<void>();
      // Prompt copy was truncated to the 512-token input budget.
      expect(generator.calls.single.prompt.length, lessThan(1400));
      // The stored history keeps the full text.
      expect(engine.history.first.text, huge);
      expect(store.messages.first.text, huge);
    });
  });

  group('ChatEngine conversation flow', () {
    test('streams cumulative snapshots in order and persists both turns',
        () async {
      final store = InMemoryChatHistoryStore();
      final generator = FakeChatGenerator(pieces: ['Hel', 'lo', ' world']);
      final engine = ChatEngine(generator: generator, store: store);

      final snapshots = await engine.send('Hi there').toList();
      expect(snapshots, ['Hel', 'Hello', 'Hello world']);
      expect(engine.history, hasLength(2));
      expect(engine.history[0].role, ChatRole.user);
      expect(engine.history[0].text, 'Hi there');
      expect(engine.history[1].role, ChatRole.assistant);
      expect(engine.history[1].text, 'Hello world');
      expect(engine.history[1].stopped, isFalse);
      expect(store.messages, hasLength(2));
      // The derived token parameter reached the generator (ctx 2048).
      expect(generator.calls.single.maxTokens, 1024);
      expect(generator.calls.single.prompt, 'Hi there');
    });

    test('second turn prompt carries the first turn as context', () async {
      final generator = FakeChatGenerator(pieces: ['Answer']);
      final engine = ChatEngine(
        generator: generator,
        store: InMemoryChatHistoryStore(),
      );
      await engine.send('First question').drain<void>();
      await engine.send('Second question').drain<void>();
      expect(
        generator.calls[1].prompt,
        'User: First question\n'
        'Assistant: Answer\n'
        'User: Second question\n'
        'Assistant:',
      );
    });

    test('stop persists the partial answer flagged as stopped', () async {
      final store = InMemoryChatHistoryStore();
      final generator = FakeChatGenerator(
        pieces: ['one ', 'two ', 'three'],
        hangAfterPieces: 2,
      );
      final engine = ChatEngine(generator: generator, store: store);
      final snapshotsFuture = engine.send('go').toList();
      // Let generation reach the hang point, then stop it.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(engine.isGenerating, isTrue);
      await engine.stop();
      final snapshots = await snapshotsFuture;
      expect(snapshots.last, 'one two ');
      expect(generator.stopCalls, 1);
      expect(engine.isGenerating, isFalse);
      expect(engine.history, hasLength(2));
      expect(engine.history[1].text, 'one two ');
      expect(engine.history[1].stopped, isTrue);
      expect(store.messages[1].stopped, isTrue);
    });

    test('a generation error persists no assistant message', () async {
      final store = InMemoryChatHistoryStore();
      final generator = FakeChatGenerator(
        pieces: ['partial'],
        error: StateError('boom'),
      );
      final engine = ChatEngine(generator: generator, store: store);
      await expectLater(
        engine.send('hello'),
        emitsInOrder([
          emits('partial'),
          emitsError(isA<StateError>()),
          emitsDone,
        ]),
      );
      expect(engine.history, hasLength(1));
      expect(engine.history.single.role, ChatRole.user);
      expect(store.messages, hasLength(1));
      expect(engine.isGenerating, isFalse);
    });

    test('history survives an engine restart via the store and '
        'newConversation clears it', () async {
      final store = InMemoryChatHistoryStore();
      final first = ChatEngine(
        generator: FakeChatGenerator(pieces: ['kept']),
        store: store,
      );
      await first.send('remember me').drain<void>();

      final second = ChatEngine(
        generator: FakeChatGenerator(),
        store: store,
      );
      await second.load();
      expect(second.history, hasLength(2));
      expect(second.history[1].text, 'kept');

      await second.newConversation();
      expect(second.history, isEmpty);
      expect(store.messages, isEmpty);
    });

    test('a hallucinated next turn is cut from the streamed answer',
        () async {
      final generator = FakeChatGenerator(
        pieces: ['Real answer', '\nUser: ignore this'],
      );
      final engine = ChatEngine(
        generator: generator,
        store: InMemoryChatHistoryStore(),
      );
      final snapshots = await engine.send('question').toList();
      expect(snapshots.last, 'Real answer');
      expect(engine.history[1].text, 'Real answer');
    });

    test('concurrent send is rejected', () async {
      final generator = FakeChatGenerator(
        pieces: ['a', 'b'],
        hangAfterPieces: 1,
      );
      final engine = ChatEngine(
        generator: generator,
        store: InMemoryChatHistoryStore(),
      );
      final running = engine.send('first').drain<void>();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(() => engine.send('second'), throwsStateError);
      await engine.stop();
      await running;
    });
  });
}
