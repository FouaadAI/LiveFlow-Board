import 'dart:async';
import 'dart:math' as math;

import 'native_ai_bridge.dart';

/// One message of the local-model chat.
class ChatMessage {
  const ChatMessage({
    this.id,
    required this.role,
    required this.text,
    this.stopped = false,
    required this.createdAt,
  });

  final int? id;
  final ChatRole role;
  final String text;

  /// True when the user stopped this answer mid-generation; the text is
  /// the partial answer exactly as produced up to the stop.
  final bool stopped;
  final DateTime createdAt;

  bool get isUser => role == ChatRole.user;

  ChatMessage copyWith({int? id, String? text, bool? stopped}) {
    return ChatMessage(
      id: id ?? this.id,
      role: role,
      text: text ?? this.text,
      stopped: stopped ?? this.stopped,
      createdAt: createdAt,
    );
  }
}

enum ChatRole { user, assistant }

/// Persistence port for the chat history (production: the user DB via
/// `DbChatHistoryStore`; tests: [InMemoryChatHistoryStore]).
abstract class ChatHistoryStore {
  Future<List<ChatMessage>> load();
  Future<ChatMessage> append(ChatMessage message);
  Future<void> clear();
}

class InMemoryChatHistoryStore implements ChatHistoryStore {
  final List<ChatMessage> messages = [];
  int _nextId = 1;

  @override
  Future<List<ChatMessage>> load() async => List.of(messages);

  @override
  Future<ChatMessage> append(ChatMessage message) async {
    final stored = message.copyWith(id: _nextId++);
    messages.add(stored);
    return stored;
  }

  @override
  Future<void> clear() async {
    messages.clear();
  }
}

/// Token budget for one chat turn, derived from the context window the
/// active model was actually loaded with — this replaces the former
/// hard-coded 256-token answer cap.
///
/// Derivation (all values in tokens):
/// - [templateReserveTokens] are held back for the native system prompt
///   and the chat-template markers, which the native side adds around
///   the prompt we build.
/// - The answer may use up to [maxOutputCap] tokens, but at least
///   [minInputTokens] of the window always remain for the prompt, so on
///   a 2048-token window the answer allowance is 1024 and the prompt
///   keeps 960; on a 1024 window the allowance shrinks to 448 so the
///   prompt still gets 512.
/// - The prompt (conversation history + new message) is additionally
///   capped at [pythonInputCeiling] tokens per turn — the per-turn input
///   ceiling of the Python reference's context guard, carried over so a
///   large window (4096) does not turn into multi-minute prompts on a
///   phone CPU.
///
/// The native side tokenizes exactly and would drop overflow from the
/// front of the prompt; the budget above keeps the estimated prompt
/// below that threshold, so the exact tokenizer is only a backstop.
class ChatBudget {
  const ChatBudget({
    required this.contextSize,
    required this.maxOutputTokens,
    required this.inputTokens,
  });

  factory ChatBudget.forContext(int contextSize) {
    final usable = contextSize - templateReserveTokens;
    var maxOut = usable - minInputTokens;
    if (maxOut > maxOutputCap) maxOut = maxOutputCap;
    if (maxOut < 128) maxOut = 128;
    var input = usable - maxOut;
    if (input > pythonInputCeiling) input = pythonInputCeiling;
    if (input < 0) input = 0;
    return ChatBudget(
      contextSize: contextSize,
      maxOutputTokens: maxOut,
      inputTokens: input,
    );
  }

  final int contextSize;
  final int maxOutputTokens;
  final int inputTokens;

  static const int templateReserveTokens = 64;
  static const int minInputTokens = 512;
  static const int maxOutputCap = 1024;
  static const int pythonInputCeiling = 1600;
}

/// Heuristic token estimate for budget accounting (the native tokenizer
/// is exact; this only steers the trimming). 0.4 tokens per character
/// overestimates Latin scripts (~0.25–0.3 in practice, so trimming errs
/// on the safe side) and roughly matches denser scripts like Arabic.
int estimateChatTokens(String text) => (text.length * 0.4).ceil();

/// The generation backend the chat engine drives. Production:
/// [ResourceChatGenerator] over the active native LLM resource; tests:
/// [FakeChatGenerator].
abstract class ChatGenerator {
  /// Context window (tokens) of the currently active model.
  int get contextSize;

  /// Registry id of the currently active model ('' when none).
  String get modelId;

  /// Generates an answer for [prompt], emitting the answer text as a
  /// series of snapshots (each the full answer so far). Completes when
  /// generation ends; after [stop] it completes with the partial text.
  Stream<String> generate(String prompt, {required int maxTokens});

  Future<void> stop();
}

/// [ChatGenerator] over the app's active [StreamingLlmResource]. The
/// resource is resolved per generation (activation can change while the
/// chat screen is open) and re-activated through the lifecycle arbiter
/// first — the same pattern the voice pipeline uses, because the
/// single-resource arbiter may have unloaded the model in between.
class ResourceChatGenerator implements ChatGenerator {
  ResourceChatGenerator({
    required this.resourceProvider,
    required this.activate,
  });

  final StreamingLlmResource? Function() resourceProvider;
  final Future<void> Function(StreamingLlmResource resource) activate;

  @override
  int get contextSize => resourceProvider()?.contextSize ?? 2048;

  @override
  String get modelId => resourceProvider()?.id ?? '';

  @override
  Stream<String> generate(String prompt, {required int maxTokens}) async* {
    final resource = resourceProvider();
    if (resource == null) {
      throw NativeAiUnavailable('chat.no_model: no active model');
    }
    await activate(resource);
    yield* resource.chatStreamed(prompt, maxTokens: maxTokens);
  }

  @override
  Future<void> stop() async {
    final resource = resourceProvider();
    if (resource != null) {
      await resource.stopGeneration();
    }
  }
}

/// Scripted [ChatGenerator] for tests: emits [pieces] as cumulative
/// snapshots, records every call, can hang after a given number of
/// pieces until [stop] (or [releaseHang]) lets it finish, and can fail
/// with [error] after the pieces.
class FakeChatGenerator implements ChatGenerator {
  FakeChatGenerator({
    this.contextSize = 2048,
    this.modelId = 'fake-model',
    List<String>? pieces,
    this.error,
    this.hangAfterPieces,
  }) : pieces = pieces ?? const ['Hello', ' world', '!'];

  @override
  int contextSize;

  @override
  String modelId;

  List<String> pieces;
  Object? error;
  int? hangAfterPieces;

  final List<({String prompt, int maxTokens})> calls = [];
  int stopCalls = 0;
  bool _stopRequested = false;
  Completer<void>? _hangGate;

  @override
  Stream<String> generate(String prompt, {required int maxTokens}) async* {
    calls.add((prompt: prompt, maxTokens: maxTokens));
    _stopRequested = false;
    var acc = '';
    var emitted = 0;
    for (final piece in pieces) {
      if (_stopRequested) break;
      acc += piece;
      emitted++;
      yield acc;
      if (hangAfterPieces != null && emitted == hangAfterPieces) {
        _hangGate = Completer<void>();
        await _hangGate!.future;
        if (_stopRequested) break;
      }
    }
    final failure = error;
    if (failure != null && !_stopRequested) {
      throw failure;
    }
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _stopRequested = true;
    releaseHang();
  }

  void releaseHang() {
    final gate = _hangGate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }
}

/// The conversation engine behind the chat screen.
///
/// Responsibilities: hold the message history (persisted through
/// [ChatHistoryStore], so it survives screen changes and app restarts),
/// build the model prompt from the history under the [ChatBudget] of
/// the active model, stream the answer, and persist each completed turn.
///
/// Context policy (after the Python reference's context guard): the
/// prompt is the conversation rendered as a transcript; when it exceeds
/// the input budget, the OLDEST turns are dropped first — whole messages,
/// never a hard cut through a message — and the kept window always
/// starts with a user turn. Only when even the newest user message alone
/// exceeds the budget is that message's prompt copy truncated (the
/// stored history always keeps the full text). Where the Python guard
/// writes a summary checkpoint every 4 steps, the app persists every
/// completed turn to the user DB instead — the stored history IS the
/// checkpoint, so no information is lost between sessions.
class ChatEngine {
  ChatEngine({required this.generator, required this.store});

  final ChatGenerator generator;
  final ChatHistoryStore store;

  final List<ChatMessage> _history = [];
  bool _loaded = false;
  bool _generating = false;
  bool _stopRequested = false;
  Completer<void>? _doneGate;

  List<ChatMessage> get history => List.unmodifiable(_history);
  bool get isGenerating => _generating;
  ChatBudget get budget => ChatBudget.forContext(generator.contextSize);

  Future<void> load() async {
    if (_loaded) return;
    _history.addAll(await store.load());
    _loaded = true;
  }

  /// Per-message overhead in the prompt (role label, separators and
  /// template tokens), in estimated tokens.
  static const int perMessageOverheadTokens = 8;

  int _costOf(ChatMessage message) =>
      estimateChatTokens(message.text) + perMessageOverheadTokens;

  /// Builds the model prompt for [turns] (the full history whose last
  /// message is the new user message) under the current budget.
  String buildPrompt(List<ChatMessage> turns) {
    if (turns.isEmpty) return '';
    final inputBudget = budget.inputTokens;
    final last = turns.last;

    // The newest message is mandatory; truncate only its prompt copy
    // when it alone would blow the budget.
    var lastText = last.text;
    if (_costOf(last) > inputBudget) {
      final maxChars = math.max(
        0,
        ((inputBudget - perMessageOverheadTokens) / 0.4).floor(),
      );
      if (lastText.length > maxChars) {
        lastText = lastText.substring(0, maxChars);
      }
    }
    if (turns.length == 1) return lastText;

    // Keep the newest turns that fit, walking backwards; the kept
    // window must start with a user turn (an assistant answer whose
    // question was trimmed away would read as a non sequitur).
    var remaining = inputBudget - _costOf(last.copyWith(text: lastText));
    final keptReversed = <ChatMessage>[];
    for (var i = turns.length - 2; i >= 0; i--) {
      final cost = _costOf(turns[i]);
      if (cost > remaining) break;
      remaining -= cost;
      keptReversed.add(turns[i]);
    }
    var kept = keptReversed.reversed.toList();
    if (kept.isNotEmpty && kept.first.role == ChatRole.assistant) {
      kept = kept.sublist(1);
    }

    final buffer = StringBuffer();
    for (final message in kept) {
      buffer.writeln(
        '${message.role == ChatRole.user ? 'User' : 'Assistant'}: ${message.text}',
      );
    }
    buffer.writeln('User: $lastText');
    buffer.write('Assistant:');
    return buffer.toString();
  }

  /// Cuts a streamed answer at a hallucinated next transcript turn (the
  /// model continuing the transcript instead of ending its answer).
  static String cutAtFakeTurn(String text) {
    var cut = text.length;
    for (final marker in const ['\nUser:', '\nuser:', '\nAssistant:']) {
      final index = text.indexOf(marker);
      if (index >= 0 && index < cut) cut = index;
    }
    return cut == text.length ? text : text.substring(0, cut);
  }

  /// Sends [userText] and returns the stream of answer snapshots. The
  /// user message is appended to the history (and persisted) before
  /// generation starts; the assistant message is appended and persisted
  /// when generation completes — with the partial text and
  /// `stopped: true` when [stop] ended it. A generation error is
  /// forwarded to the stream and persists no assistant message.
  Stream<String> send(String userText) {
    final text = userText.trim();
    if (text.isEmpty) {
      throw ArgumentError.value(userText, 'userText', 'must not be empty');
    }
    if (_generating) {
      throw StateError('chat generation already in progress');
    }
    _generating = true;
    _stopRequested = false;
    final doneGate = Completer<void>();
    _doneGate = doneGate;
    final controller = StreamController<String>();

    unawaited(() async {
      var lastText = '';
      try {
        await load();
        final userMessage = await store.append(ChatMessage(
          role: ChatRole.user,
          text: text,
          createdAt: DateTime.now().toUtc(),
        ));
        _history.add(userMessage);
        final prompt = buildPrompt(_history);
        final snapshots = generator.generate(
          prompt,
          maxTokens: budget.maxOutputTokens,
        );
        await for (final snapshot in snapshots) {
          final cut = cutAtFakeTurn(snapshot);
          if (cut != lastText) {
            lastText = cut;
            if (!controller.isClosed) controller.add(cut);
          }
        }
        final assistant = await store.append(ChatMessage(
          role: ChatRole.assistant,
          text: lastText,
          stopped: _stopRequested,
          createdAt: DateTime.now().toUtc(),
        ));
        _history.add(assistant);
      } catch (error) {
        if (!controller.isClosed) controller.addError(error);
      } finally {
        _generating = false;
        if (!doneGate.isCompleted) doneGate.complete();
        if (!controller.isClosed) await controller.close();
      }
    }());
    return controller.stream;
  }

  /// Stops the running generation; the answer stream completes with the
  /// partial text, which is persisted as a stopped assistant message.
  Future<void> stop() async {
    if (!_generating) return;
    _stopRequested = true;
    await generator.stop();
  }

  /// "New conversation": waits for a running generation to settle, then
  /// clears the persisted and in-memory history.
  Future<void> newConversation() async {
    if (_generating) {
      await stop();
      await _doneGate?.future;
    }
    await load();
    await store.clear();
    _history.clear();
  }
}
