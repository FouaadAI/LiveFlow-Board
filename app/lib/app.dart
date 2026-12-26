import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'core/i18n/i18n.dart';
import 'core/services/app_services.dart';
import 'core/settings/app_settings.dart';
import 'core/theme/app_theme.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/shell/app_shell.dart';

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.services,
    required this.settings,
    required super.child,
  });

  final AppServices services;

  /// Snapshot of the settings at build time so that every screen depending on
  /// [AppScope] rebuilds when a setting changes (e.g. cloud fallback opt-in).
  final AppSettings settings;

  static AppServices of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope missing above this widget');
    return scope!.services;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      oldWidget.services != services || oldWidget.settings != settings;
}

class LiveFlowApp extends StatefulWidget {
  const LiveFlowApp({super.key, required this.services});

  final AppServices services;

  @override
  State<LiveFlowApp> createState() => _LiveFlowAppState();
}

class _LiveFlowAppState extends State<LiveFlowApp> {
  AppLifecycleListener? _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onPause: _handlePause,
      onHide: _handlePause,
      onDetach: _handleDetach,
      onExitRequested: _handleExitRequested,
    );
  }

  Future<void> _handlePause() {
    return widget.services.lifecycleCoordinator.onPause(activeGoal: 'app');
  }

  Future<void> _handleDetach() {
    return widget.services.lifecycleCoordinator.onShutdown();
  }

  Future<ui.AppExitResponse> _handleExitRequested() async {
    await widget.services.lifecycleCoordinator.onShutdown();
    return ui.AppExitResponse.exit;
  }

  @override
  void dispose() {
    _listener?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    return ListenableBuilder(
      listenable: services.settingsController,
      builder: (context, _) {
        final settings = services.settingsController.value;
        final i18n = services.i18n;
        final highContrast = settings.themeMode == 'high_contrast';
        final themeMode = switch (settings.themeMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          'high_contrast' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return AppScope(
          services: services,
          settings: settings,
          child: MaterialApp(
            title: 'LiveFlow',
            debugShowCheckedModeBanner: false,
            theme: highContrast ? AppTheme.highContrast() : AppTheme.light(),
            darkTheme: highContrast ? AppTheme.highContrast() : AppTheme.dark(),
            themeMode: themeMode,
            builder: (context, child) {
              final media = MediaQuery.of(context);
              return I18nScope(
                i18n: i18n,
                lang: settings.lang,
                child: Directionality(
                  textDirection:
                      i18n.isRtl(settings.lang) ? TextDirection.rtl : TextDirection.ltr,
                  child: MediaQuery(
                    data: media.copyWith(
                      textScaler: TextScaler.linear(settings.fontScaleFactor),
                    ),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              );
            },
            home: settings.onboardingDone ? const AppShell() : const OnboardingScreen(),
          ),
        );
      },
    );
  }
}
