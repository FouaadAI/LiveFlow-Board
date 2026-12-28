import 'resource_arbiter.dart';

/// Maps app modules to the runtime resources they need. When the user switches
/// modules, resources that the target module does not need are unloaded.
class ModelLifecycleManager {
  ModelLifecycleManager(this.arbiter, {Map<String, Set<ResourceKind>>? moduleResources})
      : moduleResources = moduleResources ?? defaultModuleResources;

  final ResourceArbiter arbiter;
  final Map<String, Set<ResourceKind>> moduleResources;

  static const Map<String, Set<ResourceKind>> defaultModuleResources = {
    'home': {},
    'briefing': {},
    'recipes': {},
    'mushaf': {ResourceKind.tts, ResourceKind.audio},
    'kids': {ResourceKind.tts},
    'scribe': {ResourceKind.stt, ResourceKind.llm},
    'voice': {ResourceKind.stt, ResourceKind.tts, ResourceKind.llm},
    'chat': {ResourceKind.llm},
    'emergency': {ResourceKind.tts},
    'models': {},
    'updates': {},
    'storage': {},
    'settings': {},
  };

  ResourceKind? get activeKind => arbiter.activeKind;
  RuntimeResource? get active => arbiter.active;

  Future<void> activate(RuntimeResource resource) => arbiter.activate(resource);

  /// Called when the visible module changes. Unloads the active resource if
  /// the new module does not need it.
  Future<void> onModuleChanged(String moduleId) async {
    final required = moduleResources[moduleId] ?? const <ResourceKind>{};
    final current = arbiter.active;
    if (current != null && !required.contains(current.kind)) {
      await arbiter.release(current.kind);
    }
  }

  Future<void> unloadAll() => arbiter.releaseAll();
}
