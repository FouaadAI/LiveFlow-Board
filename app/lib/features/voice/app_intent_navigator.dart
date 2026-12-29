/// Production [IntentNavigator] for the voice executor, registered by
/// the home screen while it is alive.
///
/// Module opens reuse the home screen's own `_openModule` route (guest
/// allowlist check + module lifecycle hooks), so a voice-opened module
/// behaves exactly like a tapped tile. The voice sheet is closed first —
/// the executor's spoken confirmation is delivered by the pipeline over
/// the opened module.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/runtime/intent_executor.dart';
import '../../core/services/app_services.dart';
import '../../core/services/health_service.dart';
import '../adhkar/adhkar_screen.dart';
import '../briefing/briefing_screen.dart';
import '../chat/chat_screen.dart';
import '../diary/diary_screen.dart';
import '../emergency/emergency_screen.dart';
import '../finder/finder_screen.dart';
import '../flashcards/flashcards_screen.dart';
import '../health/health_screen.dart';
import '../kids/kids_screen.dart';
import '../mushaf/mushaf_screen.dart';
import '../prayer/prayer_screen.dart';
import '../quick_notes_calc/calculator_screen.dart';
import '../quick_notes_calc/quick_notes_screen.dart';
import '../reader/reader_screen.dart';
import '../recipes/recipes_screen.dart';
import '../scribe/scribe_screen.dart';

class AppIntentNavigator implements IntentNavigator {
  AppIntentNavigator({
    required this.services,
    required this.contextProvider,
    required this.openModuleRoute,
    required this.openTab,
    required this.isVoiceSheetOpen,
  });

  final AppServices services;

  /// The home screen's context while it is mounted, else null.
  final BuildContext? Function() contextProvider;

  /// HomeScreen._openModule: guest check + onModuleChanged + push. Its
  /// future completes when the module is closed again, so module opens
  /// are fired unawaited — the voice confirmation must not wait for the
  /// user to come back from the module.
  final Future<void> Function(String moduleId, WidgetBuilder builder)
      openModuleRoute;

  /// AppShell tab selection (AppServices.onModuleChanged included).
  final void Function(int index) openTab;

  final bool Function() isVoiceSheetOpen;

  static const Map<String, int> _tabModules = {
    'models': 1,
    'updates': 2,
    'storage': 3,
    'settings': 4,
  };

  Future<void> _closeVoiceSheet() async {
    final context = contextProvider();
    if (context == null || !isVoiceSheetOpen()) return;
    Navigator.of(context).pop();
  }

  @override
  Future<void> openModule(String moduleId) async {
    if (moduleId == 'home') {
      await goHome();
      return;
    }
    final tab = _tabModules[moduleId];
    if (tab != null) {
      await _closeVoiceSheet();
      openTab(tab);
      return;
    }
    final builder = _screenBuilder(moduleId);
    if (builder == null) {
      throw StateError('unknown module: $moduleId');
    }
    await _closeVoiceSheet();
    unawaited(openModuleRoute(moduleId, builder));
  }

  WidgetBuilder? _screenBuilder(String moduleId) => switch (moduleId) {
        'mushaf' => (_) => const MushafScreen(),
        'adhkar' => (_) => const AdhkarScreen(),
        'recipes' => (_) => const RecipesScreen(),
        'kids' => (_) => const KidsScreen(),
        'scribe' => (_) => const ScribeScreen(),
        'diary' => (_) => const DiaryScreen(),
        'flashcards' => (_) => const FlashcardsScreen(),
        'health' => (_) => const HealthScreen(),
        'prayer' => (_) => const PrayerScreen(),
        'reader' => (_) => const ReaderScreen(),
        'briefing' => (_) => const BriefingScreen(),
        'emergency' => (_) => const EmergencyScreen(),
        'chat' => (_) => const ChatScreen(),
        'finder' => (_) => const FinderScreen(),
        'quick_notes' => (_) => const QuickNotesScreen(),
        'calculator' => (_) => const CalculatorScreen(),
        _ => null,
      };

  @override
  Future<void> openMushaf({int? surah, int? ayah}) async {
    await _closeVoiceSheet();
    unawaited(openModuleRoute(
      'mushaf',
      (_) => MushafScreen(initialSurah: surah, initialAyah: ayah),
    ));
  }

  @override
  Future<void> openRecipes({String? query}) async {
    await _closeVoiceSheet();
    unawaited(openModuleRoute(
      'recipes',
      (_) => RecipesScreen(initialQuery: query),
    ));
  }

  @override
  Future<void> openKids({String? langCode}) async {
    await _closeVoiceSheet();
    unawaited(openModuleRoute(
      'kids',
      (_) => KidsScreen(initialLang: langCode),
    ));
  }

  @override
  Future<void> openHealthSession(
    RoutineSession session,
    HealthService health,
  ) async {
    await _closeVoiceSheet();
    unawaited(openModuleRoute(
      'health',
      (_) => HealthSessionScreen(health: health, session: session),
    ));
  }

  @override
  Future<bool> goBack() async {
    final context = contextProvider();
    if (context == null) return false;
    final navigator = Navigator.of(context);
    if (isVoiceSheetOpen()) {
      navigator.pop();
      return true;
    }
    if (navigator.canPop()) {
      navigator.pop();
      return true;
    }
    return false;
  }

  @override
  Future<void> goHome() async {
    final context = contextProvider();
    if (context != null) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
    openTab(0);
  }
}
