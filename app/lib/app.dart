import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'core/i18n/i18n.dart';
import 'core/services/accessibility.dart';
import 'core/services/app_services.dart';
import 'core/settings/app_settings.dart';
import 'core/theme/app_theme.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/shell/app_shell.dart';

/// Blind-first presentation adjustments (change-set 8), applied on top
/// of the user's font scale and theme while `blindMode` is on: text
/// grows by another 20 % and every standard control gets a larger
/// minimum touch target. These are the app-level, measurable effects of
/// the mode next to the spoken confirmations ([BlindAnnouncer]).
const double blindTextScaleBoost = 1.2;
const double blindMinTarget = 56;

ThemeData _enlargeTargets(ThemeData theme) {
  final buttonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(
      const Size(64, blindMinTarget),
    ),
  );
  return theme.copyWith(
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(blindMinTarget, blindMinTarget),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(style: buttonStyle),
    elevatedButtonTheme: ElevatedButtonThemeData(style: buttonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttonStyle),
    listTileTheme: const ListTileThemeData(minTileHeight: 64),
  );
}

/// The live-caption bar: mirrors the currently spoken (or recited)
/// text at the bottom of the screen while captions are enabled — the
/// Python kiosk shell's permanent caption section, on the app's speech
/// paths. Renders nothing while nothing is sounding.
class CaptionBar extends StatelessWidget {
  const CaptionBar({super.key, required this.captions});

  final CaptionController captions;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: captions,
      builder: (context, _) {
        final text = captions.text;
        if (text == null || text.trim().isEmpty) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        return Semantics(
          container: true,
          liveRegion: true,
          child: Material(
            elevation: 8,
            color: theme.colorScheme.surfaceContainerHigh,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              child: Text(
                text,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.services,
    required this.settings,
    required super.child,
  });

  final AppServices services;

  /// Snapshot of the settings at build time so that every screen depending on
  /// [AppScope] rebuilds when a setting changes (e.g. the reading ruler).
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
        final lightTheme = highContrast
            ? AppTheme.highContrast()
            : settings.lowStimulusMode
                ? AppTheme.lowStimulusLight()
                : AppTheme.light();
        final darkTheme = highContrast
            ? AppTheme.highContrast()
            : settings.lowStimulusMode
                ? AppTheme.lowStimulusDark()
                : AppTheme.dark();
        return AppScope(
          services: services,
          settings: settings,
          child: MaterialApp(
            title: 'LiveFlow',
            debugShowCheckedModeBanner: false,
            theme: settings.blindMode ? _enlargeTargets(lightTheme) : lightTheme,
            darkTheme: settings.blindMode ? _enlargeTargets(darkTheme) : darkTheme,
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
                      textScaler: TextScaler.linear(
                        settings.fontScaleFactor *
                            (settings.blindMode ? blindTextScaleBoost : 1.0),
                      ),
                    ),
                    child: Stack(
                      children: [
                        child ?? const SizedBox.shrink(),
                        if (settings.captionsEnabled)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: CaptionBar(captions: services.captions),
                          ),
                      ],
                    ),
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
