import 'dart:async';

enum ResourceKind { llm, stt, tts, audio }

abstract class RuntimeResource {
  ResourceKind get kind;
  String get id;
  bool get isLoaded;
  Future<void> load();
  Future<void> unload();
}

class ArbiterEvent {
  const ArbiterEvent({
    required this.type,
    required this.kind,
    required this.id,
    required this.timestamp,
  });

  final String type; // load | unload | rejected
  final ResourceKind kind;
  final String id;
  final DateTime timestamp;

  @override
  String toString() => 'ArbiterEvent($type, ${kind.name}, $id)';
}

/// Serializes all runtime resource transitions and guarantees that at most
/// one heavy resource (LLM, STT, TTS, audio) is loaded at a time.
///
/// `activate()` unloads the currently active resource before loading the new
/// one. All operations run through a future chain (mutex), so parallel load
/// requests cannot race.
class ResourceArbiter {
  ResourceArbiter({this.onEvent});

  final void Function(ArbiterEvent event)? onEvent;
  final List<ArbiterEvent> events = [];

  RuntimeResource? _active;
  Future<void> _tail = Future<void>.value();

  RuntimeResource? get active => _active;
  ResourceKind? get activeKind => _active?.kind;
  bool get hasActive => _active != null;

  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        final result = await action();
        completer.complete(result);
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  void _emit(String type, RuntimeResource resource) {
    final event = ArbiterEvent(
      type: type,
      kind: resource.kind,
      id: resource.id,
      timestamp: DateTime.now().toUtc(),
    );
    events.add(event);
    onEvent?.call(event);
  }

  /// Loads [resource], unloading the previously active resource first.
  Future<void> activate(RuntimeResource resource) {
    return _serialize(() async {
      final current = _active;
      if (current != null && identical(current, resource) && resource.isLoaded) {
        return;
      }
      if (current != null) {
        await current.unload();
        _active = null;
        _emit('unload', current);
      }
      await resource.load();
      _active = resource;
      _emit('load', resource);
    });
  }

  /// Unloads the active resource if it has the given [kind].
  Future<void> release(ResourceKind kind) {
    return _serialize(() async {
      final current = _active;
      if (current != null && current.kind == kind) {
        await current.unload();
        _active = null;
        _emit('unload', current);
      }
    });
  }

  /// Unloads whatever is active.
  Future<void> releaseAll() {
    return _serialize(() async {
      final current = _active;
      if (current != null) {
        await current.unload();
        _active = null;
        _emit('unload', current);
      }
    });
  }

  /// Runs an arbitrary action inside the arbiter mutex.
  Future<T> runExclusive<T>(Future<T> Function() action) => _serialize(action);
}

/// Deterministic in-memory resource for tests and for OS fallbacks.
class FakeRuntimeResource implements RuntimeResource {
  FakeRuntimeResource({
    required this.kind,
    required this.id,
    this.loadDelay = Duration.zero,
    this.unloadDelay = Duration.zero,
    this.failOnLoad = false,
  });

  @override
  final ResourceKind kind;

  @override
  final String id;

  final Duration loadDelay;
  final Duration unloadDelay;
  final bool failOnLoad;

  bool _loaded = false;
  int loadCount = 0;
  int unloadCount = 0;
  int concurrentLoads = 0;
  int maxConcurrentLoads = 0;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    loadCount++;
    concurrentLoads++;
    if (concurrentLoads > maxConcurrentLoads) maxConcurrentLoads = concurrentLoads;
    try {
      if (loadDelay > Duration.zero) await Future<void>.delayed(loadDelay);
      if (failOnLoad) throw StateError('load failed for $id');
      _loaded = true;
    } finally {
      concurrentLoads--;
    }
  }

  @override
  Future<void> unload() async {
    unloadCount++;
    if (unloadDelay > Duration.zero) await Future<void>.delayed(unloadDelay);
    _loaded = false;
  }
}
