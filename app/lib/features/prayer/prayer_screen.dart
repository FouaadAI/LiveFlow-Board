import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/prayer_service.dart';
import '../common/widgets.dart';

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
  final TextEditingController _adhanController = TextEditingController();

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
    _adhanController.dispose();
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
    if (!mounted) return;
    setState(() {
      _contentSettings = content;
      _settings = settings;
      _latController.text = settings.latitude.toString();
      _lonController.text = settings.longitude.toString();
      _cityController.text = settings.cityName ?? '';
      _adhanController.text = settings.selectedAdhan;
    });
    _recompute();
  }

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
    final adhan = _adhanController.text.trim();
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
      selectedAdhan: adhan.isEmpty ? null : adhan,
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
                      highlighted: next != null &&
                          !next.tomorrow &&
                          next.name == name,
                    ),
                ],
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
                TextField(
                  controller: _adhanController,
                  decoration: InputDecoration(
                    labelText: t('prayer.selected_adhan'),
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
  });

  final String label;
  final String clock;
  final bool highlighted;

  /// Localized alert type for this prayer (adhan prayers only).
  final String? alertLabel;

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
