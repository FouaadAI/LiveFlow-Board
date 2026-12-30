import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/adhan_catalog.dart';
import '../../core/services/app_services.dart';
import '../../core/services/city_directory.dart';
import '../../core/services/prayer_service.dart';
import '../common/widgets.dart';
import 'qibla_screen.dart';

/// Prayer times for today, calculated fully offline by [PrayerService].
///
/// Location (latitude/longitude), calculation method, the Asr juristic
/// factor, per-prayer alert types and the selected adhan are resolved by
/// [EffectivePrayerSettings.resolve]: user settings persisted in the
/// `update_state` KV store under `prayer.settings` win over the content
/// DB's `prayer_settings` row, which wins over the app defaults - an
/// honest preset: Berlin, Muslim World League, Standard Asr - labelled as
/// such in the UI.
class PrayerScreen extends StatefulWidget {
  const PrayerScreen({super.key});

  @override
  State<PrayerScreen> createState() => _PrayerScreenState();
}

class _PrayerScreenState extends State<PrayerScreen> {
  static const String _settingsKey = 'prayer.settings';

  /// Alert types offered in the settings sheet. A configured value outside
  /// this list (e.g. from the content DB) is added dynamically so it is
  /// never silently dropped.
  static const List<String> _alertOptions = ['adhan', 'beep', 'silent'];

  final PrayerService _service = const PrayerService();
  final TextEditingController _latController = TextEditingController();
  final TextEditingController _lonController = TextEditingController();
  final TextEditingController _cityController = TextEditingController();

  /// Offline city directory (bundled GeoNames excerpt) + its picker
  /// state. Null directory = the asset failed to load; the picker then
  /// stays hidden and the raw coordinate fields remain the way in —
  /// the search is a convenience, never the only path.
  final TextEditingController _citySearchController = TextEditingController();
  CityDirectory? _cityDirectory;
  List<CityEntry> _cityResults = const [];

  /// Scheduler state as last read from `AppServices.scheduler`: which
  /// prayer alerts are really planned (keys `prayer.<name>.<day>`), how
  /// many, and the honest capability flags behind them.
  Set<String> _scheduledPrayerKeys = const {};
  int _prayerAlertCount = 0;
  bool _schedulerReady = false;
  bool _notificationsGranted = false;
  bool _exactAllowed = false;

  /// Effective settings, resolved with precedence
  /// user JSON > content-DB `prayer_settings` > app defaults
  /// (see [EffectivePrayerSettings.resolve]).
  EffectivePrayerSettings _settings = EffectivePrayerSettings.defaults;
  PrayerSettingsSnapshot? _contentSettings;
  PrayerTimes? _times;
  PrayerTimes? _tomorrowTimes;
  List<AdhanEntry> _schedule = const [];
  String? _error;
  bool _loading = true;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    // Keep the "next prayer" countdown fresh while the screen is open.
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _latController.dispose();
    _lonController.dispose();
    _cityController.dispose();
    _citySearchController.dispose();
    super.dispose();
  }

  double get _tzOffsetHours =>
      DateTime.now().timeZoneOffset.inMinutes / 60.0;

  Future<void> _load() async {
    final services = AppScope.of(context);
    PrayerSettingsSnapshot? content;
    try {
      content = await services.content.getPrayerSettings();
    } catch (_) {
      content = null;
    }
    UserPrayerSettings? user;
    try {
      final raw = await services.db.getUpdateState(_settingsKey);
      user = UserPrayerSettings.tryParse(raw);
    } catch (_) {
      user = null;
    }
    final settings = EffectivePrayerSettings.resolve(
      content: content,
      user: user,
    );
    try {
      _cityDirectory = await CityDirectory.load();
    } catch (_) {
      _cityDirectory = null;
    }
    if (!mounted) return;
    setState(() {
      _contentSettings = content;
      _settings = settings;
      _latController.text = settings.latitude.toString();
      _lonController.text = settings.longitude.toString();
      _cityController.text = settings.cityName ?? '';
    });
    _recompute();
    // Opening the screen heals the alert plan (rolling two-day window)
    // and refreshes the displayed scheduler state.
    await services.refreshScheduledAlerts();
    if (!mounted) return;
    _refreshAlertStatus(services);
  }

  /// Reads the scheduler's recorded state into the display fields.
  void _refreshAlertStatus(AppServices services) {
    final scheduler = services.scheduler;
    final planned = scheduler.pendingOfKind('prayer');
    setState(() {
      _schedulerReady = scheduler.isInitialized;
      _notificationsGranted = scheduler.notificationsGranted;
      _exactAllowed = scheduler.exactAllowed;
      _prayerAlertCount = planned.length;
      _scheduledPrayerKeys = {for (final alert in planned) alert.key};
    });
  }

  String get _todayKey {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-${two(now.day)}';
  }

  bool _isScheduledToday(String prayer) =>
      _scheduledPrayerKeys.contains('prayer.$prayer.$_todayKey');

  void _recompute() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    try {
      final times = _service.prayerTimes(
        date: today,
        latitude: _settings.latitude,
        longitude: _settings.longitude,
        method: _settings.method,
        asr: _settings.asr,
        tzOffsetHours: _tzOffsetHours,
      );
      final tomorrow = _service.prayerTimes(
        date: today.add(const Duration(days: 1)),
        latitude: _settings.latitude,
        longitude: _settings.longitude,
        method: _settings.method,
        asr: _settings.asr,
        tzOffsetHours: _tzOffsetHours,
      );
      final schedule = _service.adhanSchedule(
        date: today,
        settings: _settings,
        tzOffsetHours: _tzOffsetHours,
      );
      if (!mounted) return;
      setState(() {
        _times = times;
        _tomorrowTimes = tomorrow;
        _schedule = schedule;
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _times = null;
        _tomorrowTimes = null;
        _schedule = const [];
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _onCityQueryChanged(String query) {
    final directory = _cityDirectory;
    setState(() {
      _cityResults = directory == null ? const [] : directory.search(query);
    });
  }

  /// Fill the coordinate + city fields from a directory hit. Nothing
  /// is saved yet — the normal settings save persists it, exactly
  /// like a hand-typed coordinate.
  void _pickCity(CityEntry entry) {
    setState(() {
      _latController.text = entry.latitude.toString();
      _lonController.text = entry.longitude.toString();
      _cityController.text = entry.name;
      _citySearchController.clear();
      _cityResults = const [];
    });
  }

  Future<void> _saveSettings() async {
    final t = context.tr;
    final lat = double.tryParse(_latController.text.trim().replaceAll(',', '.'));
    final lon = double.tryParse(_lonController.text.trim().replaceAll(',', '.'));
    if (lat == null ||
        lon == null ||
        lat < -90 ||
        lat > 90 ||
        lon < -180 ||
        lon > 180) {
      showAppSnack(context, t('prayer.invalid_input'));
      return;
    }
    final city = _cityController.text.trim();
    // Persist every edited field as a user override; resolution keeps it
    // above the content-DB defaults on the next load.
    final user = UserPrayerSettings(
      latitude: lat,
      longitude: lon,
      cityName: city.isEmpty ? null : city,
      method: _settings.method.id,
      asrJuristic: _settings.asrJuristic.id,
      fajrAlert: _settings.fajrAlert,
      dhuhrAlert: _settings.dhuhrAlert,
      asrAlert: _settings.asrAlert,
      maghribAlert: _settings.maghribAlert,
      ishaAlert: _settings.ishaAlert,
      selectedAdhan: _settings.selectedAdhan,
    );
    final services = AppScope.of(context);
    await services.db.setUpdateState(
      _settingsKey,
      jsonEncode(user.toJson()),
    );
    if (!mounted) return;
    setState(() {
      _settings = EffectivePrayerSettings.resolve(
        content: _contentSettings,
        user: user,
      );
    });
    _recompute();
    // The settings are the alert plan's input: re-derive immediately so
    // what the screen shows as scheduled is what the OS will deliver.
    await services.refreshScheduledAlerts();
    if (!mounted) return;
    _refreshAlertStatus(services);
    showAppSnack(context, t('prayer.saved'));
  }

  String? _alertTypeFor(String name) {
    for (final entry in _schedule) {
      if (entry.name == name) return entry.alertType;
    }
    return _settings.alertFor(name);
  }

  String _alertLabel(String alertType) {
    final t = context.tr;
    return switch (alertType) {
      'adhan' => t('prayer.alert_adhan'),
      'beep' => t('prayer.alert_beep'),
      'silent' => t('prayer.alert_silent'),
      _ => alertType,
    };
  }

  /// The honest scheduler state: what is really planned on this
  /// device, and — when a capability is missing — why alerts may not
  /// arrive (or not exactly), with the button that fixes it. Nothing
  /// here claims an alert the OS has not accepted.
  Widget _alertStatusBody(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final services = AppScope.of(context);
    final hintStyle = theme.textTheme.bodyMedium;
    if (!_schedulerReady) {
      return Text(t('prayer.alerts_unavailable'), style: hintStyle);
    }
    if (!_notificationsGranted) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t('prayer.alerts_notifications_off'), style: hintStyle),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              await services.scheduler.requestNotifications();
              if (!mounted) return;
              _refreshAlertStatus(services);
            },
            icon: const Icon(Icons.notifications_outlined),
            label: Text(t('prayer.allow_notifications')),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t('prayer.alerts_scheduled', args: {'count': '$_prayerAlertCount'}),
          style: hintStyle,
        ),
        if (!_exactAllowed) ...[
          const SizedBox(height: 8),
          Text(
            t('prayer.alerts_exact_off'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              await services.scheduler.requestExactAlarms();
              if (!mounted) return;
              _refreshAlertStatus(services);
            },
            icon: const Icon(Icons.alarm_on_outlined),
            label: Text(t('prayer.allow_exact')),
          ),
        ],
      ],
    );
  }

  void _setAlert(String prayer, String value) {
    setState(() {
      _settings = switch (prayer) {
        'fajr' => _settings.copyWith(fajrAlert: value),
        'dhuhr' => _settings.copyWith(dhuhrAlert: value),
        'asr' => _settings.copyWith(asrAlert: value),
        'maghrib' => _settings.copyWith(maghribAlert: value),
        'isha' => _settings.copyWith(ishaAlert: value),
        _ => _settings,
      };
    });
  }

  /// The next prayer from now: (name, minutes until, isTomorrow).
  ({String name, Duration until, bool tomorrow})? _nextPrayer() {
    final times = _times;
    if (times == null) return null;
    final now = DateTime.now();
    final nowMinutes = now.hour * 60 + now.minute;
    final nowWithSeconds = Duration(
      hours: now.hour,
      minutes: now.minute,
      seconds: now.second,
    );
    for (final name in PrayerTimes.order) {
      final minutes = times.minutesOf(name);
      if (minutes > nowMinutes ||
          (minutes == nowMinutes && now.second == 0)) {
        return (
          name: name,
          until: Duration(minutes: minutes) - nowWithSeconds,
          tomorrow: false,
        );
      }
    }
    final tomorrowTimes = _tomorrowTimes;
    if (tomorrowTimes == null) return null;
    final fajr = tomorrowTimes.fajr;
    return (
      name: 'fajr',
      until: const Duration(days: 1) + Duration(minutes: fajr) - nowWithSeconds,
      tomorrow: true,
    );
  }

  static String _formatDuration(Duration d) {
    final totalMinutes = d.inMinutes;
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (hours > 0) return '${hours}h ${minutes}m';
    return '${minutes}m';
  }

  String _prayerLabel(String name) => context.tr('prayer.$name');

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final next = _nextPrayer();

    return Scaffold(
      appBar: AppBar(title: Text(t('prayer.title'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            SectionCard(
              title: t('prayer.error_title'),
              icon: Icons.error_outline,
              child: Text(_error!),
            )
          else if (_times != null) ...[
            if (next != null)
              SectionCard(
                title: t('prayer.next'),
                icon: Icons.notifications_active_outlined,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      next.tomorrow
                          ? '${_prayerLabel(next.name)} · ${t('prayer.tomorrow')}'
                          : _prayerLabel(next.name),
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      t('prayer.countdown', args: {
                        'duration': _formatDuration(next.until),
                      }),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            SectionCard(
              title: t('prayer.today'),
              icon: Icons.schedule_outlined,
              child: Column(
                children: [
                  for (final name in PrayerTimes.order)
                    _PrayerRow(
                      label: _prayerLabel(name),
                      clock: _times!.clockForLang(name, context.lang),
                      alertLabel: _alertTypeFor(name) == null
                          ? null
                          : _alertLabel(_alertTypeFor(name)!),
                      scheduled: _isScheduledToday(name),
                      highlighted: next != null &&
                          !next.tomorrow &&
                          next.name == name,
                    ),
                ],
              ),
            ),
            SectionCard(
              title: t('prayer.alerts_status'),
              icon: Icons.alarm_outlined,
              child: _alertStatusBody(context),
            ),
            SectionCard(
              title: t('prayer.qibla_title'),
              icon: Icons.explore_outlined,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                  ),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const QiblaScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.explore_outlined),
                  label: Text(t('prayer.qibla_open')),
                ),
              ),
            ),
          ],
          SectionCard(
            title: t('prayer.settings'),
            icon: Icons.settings_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('prayer.default_note'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                if (_cityDirectory != null) ...[
                  TextField(
                    controller: _citySearchController,
                    decoration: InputDecoration(
                      labelText: t('prayer.city_search'),
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: _onCityQueryChanged,
                  ),
                  if (_cityResults.isNotEmpty)
                    Card(
                      margin: const EdgeInsets.only(top: 4),
                      child: Column(
                        children: [
                          for (final entry in _cityResults)
                            ListTile(
                              dense: true,
                              title: Text(entry.label),
                              subtitle: Text(
                                '${entry.latitude}, ${entry.longitude} · '
                                '${formatIntForLang(entry.population, context.lang)}',
                              ),
                              onTap: () => _pickCity(entry),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    t('prayer.city_search_note'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _latController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(labelText: t('prayer.latitude')),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _lonController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(labelText: t('prayer.longitude')),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _cityController,
                  decoration: InputDecoration(labelText: t('prayer.city_name')),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<PrayerMethod>(
                  initialValue: _settings.method,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: t('prayer.method')),
                  items: [
                    for (final method in PrayerMethod.all)
                      DropdownMenuItem(
                        value: method,
                        child: Text(t('prayer.method_${method.id.toLowerCase()}')),
                      ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _settings = _settings.copyWith(method: value);
                    });
                  },
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<AsrJuristic>(
                  initialValue: _settings.asr,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: t('prayer.asr_factor')),
                  items: [
                    DropdownMenuItem(
                      value: AsrJuristic.standard,
                      child: Text(t('prayer.asr_standard')),
                    ),
                    DropdownMenuItem(
                      value: AsrJuristic.hanafi,
                      child: Text(t('prayer.asr_hanafi')),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _settings = _settings.copyWith(asrJuristic: value);
                    });
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  t('prayer.alerts'),
                  style: theme.textTheme.titleSmall,
                ),
                for (final name in const [
                  'fajr',
                  'dhuhr',
                  'asr',
                  'maghrib',
                  'isha',
                ]) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: _settings.alertFor(name),
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: _prayerLabel(name),
                    ),
                    items: [
                      for (final option in {
                        ..._alertOptions,
                        _settings.alertFor(name)!,
                      })
                        DropdownMenuItem(
                          value: option,
                          child: Text(_alertLabel(option)),
                        ),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      _setAlert(name, value);
                    },
                  ),
                ],
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _settings.selectedAdhan,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: t('prayer.selected_adhan'),
                  ),
                  items: [
                    for (final option in AdhanCatalog.options(
                      currentId: _settings.selectedAdhan,
                    ))
                      DropdownMenuItem(
                        value: option.id,
                        child: Text(
                          AdhanCatalog.labelKeyFor(option.id) != null
                              ? t(AdhanCatalog.labelKeyFor(option.id)!)
                              : option.id,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _settings = _settings.copyWith(selectedAdhan: value);
                    });
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  t('prayer.adhan_tone_note'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _saveSettings,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(t('prayer.save')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PrayerRow extends StatelessWidget {
  const _PrayerRow({
    required this.label,
    required this.clock,
    required this.highlighted,
    this.alertLabel,
    this.scheduled = false,
  });

  final String label;
  final String clock;
  final bool highlighted;

  /// Localized alert type for this prayer (adhan prayers only).
  final String? alertLabel;

  /// Whether an alert for this prayer is really planned for today
  /// (recorded by the scheduler), shown as a small bell.
  final bool scheduled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = highlighted
        ? theme.textTheme.titleMedium?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w700,
          )
        : theme.textTheme.bodyLarge;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      decoration: highlighted
          ? BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            )
          : null,
      child: Row(
        children: [
          if (highlighted) ...[
            Icon(Icons.notifications_active,
                size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
          ],
          Expanded(child: Text(label, style: style)),
          if (scheduled) ...[
            Icon(
              Icons.alarm_on,
              size: 15,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
          ],
          if (alertLabel != null) ...[
            Text(
              alertLabel!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
          ],
          Text(clock, style: style),
        ],
      ),
    );
  }
}
