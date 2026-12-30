import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/app_services.dart';
import '../../core/services/briefing_composer.dart';
import '../../core/services/health_service.dart';
import '../../core/services/prayer_service.dart';
import '../../core/services/senior_mode.dart';
import '../common/widgets.dart';
import '../emergency/emergency_screen.dart';
import '../health/health_screen.dart';
import '../prayer/prayer_screen.dart';
import '../voice/app_intent_navigator.dart';

/// The senior start screen (change-set 8): when the senior mode is on,
/// the app starts here instead of the full module grid — the Python
/// core's reduced senior home (max. a handful of extra-large tiles,
/// CalmTouch-protected confirmation) as the app's start mode.
///
/// The tiles are exactly the senior essentials: the medication card
/// with the REAL confirmation flow (same service, same health-log
/// wiring, same debouncer as the health screen — confirming here is
/// confirming, not a second bookkeeping), emergency, the daily
/// routine (health screen) and the prayer times with the next prayer.
class SeniorHomeScreen extends StatefulWidget {
  const SeniorHomeScreen({super.key, required this.onOpenTab});

  final void Function(int index) onOpenTab;

  @override
  State<SeniorHomeScreen> createState() => _SeniorHomeScreenState();
}

class _SeniorHomeScreenState extends State<SeniorHomeScreen> {
  SeniorModeService? _senior;
  MedDueNow? _due;
  List<SeniorMedication> _meds = const [];
  SeniorMedication? _nextMed;
  bool _tapCooldown = false;
  bool _loading = true;
  String? _nextPrayerName;
  String? _nextPrayerClock;

  AppServices? _navigatorServices;
  AppIntentNavigator? _intentNavigator;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_intentNavigator != null) return;
    final services = AppScope.of(context);
    final navigator = AppIntentNavigator(
      services: services,
      contextProvider: () => mounted ? context : null,
      openModuleRoute: _openModule,
      openTab: (index) => widget.onOpenTab(index),
      // The senior home has no voice sheet of its own.
      isVoiceSheetOpen: () => false,
    );
    _navigatorServices = services;
    _intentNavigator = navigator;
    services.intentNavigator = navigator;
  }

  @override
  void dispose() {
    final services = _navigatorServices;
    if (services != null &&
        identical(services.intentNavigator, _intentNavigator)) {
      services.intentNavigator = null;
    }
    super.dispose();
  }

  static const Map<String, String> _guestAliases = {'prayer': 'prayer_times'};

  Future<void> _openModule(String moduleId, WidgetBuilder builder) async {
    final services = AppScope.of(context);
    final allowed = services.guestSession
        .canAccess(_guestAliases[moduleId] ?? moduleId);
    if (!allowed) {
      showAppSnack(context, context.tr('guest.locked_module'));
      return;
    }
    await services.onModuleChanged(moduleId);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: builder));
    await services.onModuleChanged('home');
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final senior = _senior ??= SeniorModeService(
      read: services.db.getUpdateState,
      write: services.db.setUpdateState,
      healthLog: ({required logType, note}) async {
        // One write path for health_logs (Phase 4): through the
        // service, which validates against the unified type registry
        // ('medication' included as a registered extension type).
        await HealthService(services.db.db).log(
          logType: logType,
          note: note,
        );
      },
    );
    await senior.load();
    final now = DateTime.now();
    final today = SeniorModeService.dayKey(now);
    final meds = senior.medications;
    final due = senior.medDueNow(nowHour: now.hour, today: today);
    SeniorMedication? nextMed;
    if (due == null && meds.isNotEmpty) {
      // Not-yet-confirmed meds, earliest first. A pending med whose
      // hour has passed would be the due med above, so every pending
      // med here lies in the future — the first one is the next
      // medication. No pending med at all means: everything due today
      // is confirmed.
      final pending = [
        for (final med in meds)
          if (med.lastConfirmedDay != today) med,
      ]..sort((a, b) => a.atHour.compareTo(b.atHour));
      if (pending.isNotEmpty && pending.first.atHour > now.hour) {
        nextMed = pending.first;
      }
      // No due med and no future pending med (and the plan is not
      // empty) leaves exactly one state: everything due today is
      // confirmed — the build's fall-through text says so.
    }

    // Next prayer for the prayer tile (same composition as the
    // briefing; only the next-prayer fields are read here).
    String? nextName;
    String? nextClock;
    try {
      final effective = await services.resolvePrayerSettings();
      const service = PrayerService();
      final offset = now.timeZoneOffset.inMinutes / 60.0;
      PrayerTimes? todayTimes;
      PrayerTimes? tomorrowTimes;
      try {
        todayTimes = service.prayerTimes(
          date: now,
          latitude: effective.latitude,
          longitude: effective.longitude,
          method: effective.method,
          asr: effective.asrJuristic,
          tzOffsetHours: offset,
        );
      } on StateError {
        todayTimes = null;
      }
      try {
        tomorrowTimes = service.prayerTimes(
          date: now.add(const Duration(days: 1)),
          latitude: effective.latitude,
          longitude: effective.longitude,
          method: effective.method,
          asr: effective.asrJuristic,
          tzOffsetHours: offset,
        );
      } on StateError {
        tomorrowTimes = null;
      }
      final lang = services.settings.lang;
      final composed = BriefingComposer.compose(
        BriefingInput(
          now: now,
          todayTimes: todayTimes,
          tomorrowTimes: tomorrowTimes,
        ),
        resolve: (key, [args]) =>
            services.i18n.resolve(key, lang, args: args),
        lang: lang,
      );
      nextName = composed.nextPrayerName;
      nextClock = composed.nextPrayerClock;
    } catch (_) {
      // Prayer data is best-effort for this tile; the tile itself
      // (and the prayer screen behind it) stays reachable regardless.
      nextName = null;
      nextClock = null;
    }

    if (!mounted) return;
    setState(() {
      _due = due;
      _meds = meds;
      _nextMed = nextMed;
      _nextPrayerName = nextName;
      _nextPrayerClock = nextClock;
      _loading = false;
    });
  }

  /// The large confirm button runs through the CalmTouchDebouncer,
  /// exactly like the health screen: a tremor double-tap inside the
  /// window only shows the "please wait" hint.
  Future<void> _confirmDue() async {
    final senior = _senior;
    final due = _due;
    if (senior == null || due == null) return;
    final tap = senior.debouncer.tap(due.confirmToken);
    if (!tap.accepted) {
      setState(() => _tapCooldown = true);
      return;
    }
    setState(() => _tapCooldown = false);
    await senior.confirmMed(
      due.name,
      today: SeniorModeService.dayKey(DateTime.now()),
    );
    if (!mounted) return;
    final services = AppScope.of(context);
    final message = context.tr(
      'senior.med_confirmed',
      args: {'name': due.name},
    );
    showAppSnack(context, message);
    await services.announceBlind(message);
    await services.refreshScheduledAlerts();
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);
    final lang = services.settings.lang;
    final guestActive = services.guestSession.isActive;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(
          t('home.greeting'),
          style: theme.textTheme.headlineMedium,
        ),
        const SizedBox(height: 16),
        if (!guestActive)
          SectionCard(
            title: t('senior.medications'),
            icon: Icons.medication_outlined,
            child: _loading
                ? const LinearProgressIndicator(minHeight: 2)
                : _due != null
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${t('senior.med_due')} ${_due!.name}',
                            style: theme.textTheme.titleLarge,
                          ),
                          const SizedBox(height: 14),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(64),
                            ),
                            onPressed: _confirmDue,
                            child: Text(
                              t('senior.med_confirm'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: theme.colorScheme.onPrimary,
                              ),
                            ),
                          ),
                          if (_tapCooldown)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                t('senior.tap_wait'),
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                        ],
                      )
                    : Text(
                        _meds.isEmpty
                            ? t('senior.no_meds')
                            : _nextMed != null
                                ? t('senior.next_medication', args: {
                                    'name': _nextMed!.name,
                                    'time': formatClockForLang(
                                      '${_nextMed!.atHour.toString().padLeft(2, '0')}:00',
                                      lang,
                                    ),
                                  })
                                : t('senior.med_confirmed_today'),
                        style: theme.textTheme.titleMedium,
                      ),
          ),
        _SeniorTile(
          icon: Icons.emergency,
          label: t('emergency.title'),
          onTap: () =>
              _openModule('emergency', (_) => const EmergencyScreen()),
        ),
        if (!guestActive)
          _SeniorTile(
            icon: Icons.directions_run,
            label: t('health.routines'),
            onTap: () => _openModule('health', (_) => const HealthScreen()),
          ),
        _SeniorTile(
          icon: Icons.schedule,
          label: t('prayer.title'),
          subtitle: _nextPrayerName != null && _nextPrayerClock != null
              ? '${t('prayer.next')}: $_nextPrayerName · $_nextPrayerClock'
              : null,
          onTap: () => _openModule('prayer', (_) => const PrayerScreen()),
        ),
      ],
    );
  }
}

/// One extra-large senior tile: a full-width row, at least 104 px
/// high, with a 40 px icon and a large label — built for reduced
/// vision and unsteady hands (with the shell's CalmTouch philosophy,
/// the medication confirm additionally debounces its taps).
class _SeniorTile extends StatelessWidget {
  const _SeniorTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Row(
            children: [
              Icon(icon, color: theme.colorScheme.primary, size: 40),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: theme.textTheme.titleLarge),
                    if (subtitle != null) ...[
                      const SizedBox(height: 4),
                      Text(subtitle!, style: theme.textTheme.bodyLarge),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, size: 32),
            ],
          ),
        ),
      ),
    );
  }
}
