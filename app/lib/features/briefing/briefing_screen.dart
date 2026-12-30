import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/app_services.dart';
import '../../core/services/briefing_composer.dart';
import '../../core/services/prayer_service.dart';
import '../../core/services/senior_mode.dart';
import '../../core/services/weather.dart';
import '../common/widgets.dart';
import 'lists_screen.dart';

class BriefingScreen extends StatefulWidget {
  const BriefingScreen({super.key});

  @override
  State<BriefingScreen> createState() => _BriefingScreenState();
}

/// The result of the event editor: a title, the picked start and the
/// optional reminder offset in minutes (null = no reminder).
class _EventDraft {
  const _EventDraft({
    required this.title,
    required this.startAt,
    required this.reminderMinutes,
  });

  final String title;
  final DateTime startAt;
  final int? reminderMinutes;
}

/// Appointment editor with real date/time pickers and a reminder
/// choice (scheduler change-set). The pickers are the platform ones;
/// the dialog state holds the picked values so saving never falls
/// back to a hidden default time.
class _EventEditorDialog extends StatefulWidget {
  const _EventEditorDialog({required this.initialTitle, this.initialDraft});

  final String initialTitle;

  /// Prefilled values when editing an existing event (null when
  /// creating a new one — then the "+1 hour" default applies).
  final _EventDraft? initialDraft;

  @override
  State<_EventEditorDialog> createState() => _EventEditorDialogState();
}

class _EventEditorDialogState extends State<_EventEditorDialog> {
  late final TextEditingController _titleController;
  late DateTime _date;
  late TimeOfDay _time;
  int? _reminderMinutes;

  /// Reminder choices: value in minutes, 0 = at the event's start.
  static const List<int> _reminderOptions = [0, 15, 60, 1440];

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.initialTitle);
    final start = widget.initialDraft?.startAt ??
        DateTime.now().add(const Duration(hours: 1));
    _date = DateTime(start.year, start.month, start.day);
    _time = TimeOfDay(hour: start.hour, minute: start.minute);
    _reminderMinutes = widget.initialDraft?.reminderMinutes;
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  String _reminderLabel(BuildContext context, int? value) {
    final t = context.tr;
    return switch (value) {
      null => t('briefing.reminder_none'),
      0 => t('briefing.reminder_at_time'),
      15 => t('briefing.reminder_15m'),
      60 => t('briefing.reminder_1h'),
      1440 => t('briefing.reminder_1d'),
      _ => '$value',
    };
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null && mounted) setState(() => _time = picked);
  }

  void _save() {
    final title = _titleController.text.trim();
    if (title.isEmpty) return;
    Navigator.of(context).pop(_EventDraft(
      title: title,
      startAt: DateTime(
        _date.year,
        _date.month,
        _date.day,
        _time.hour,
        _time.minute,
      ),
      reminderMinutes: _reminderMinutes,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    String two(int v) => v.toString().padLeft(2, '0');
    return AlertDialog(
      title: Text(
        t(widget.initialDraft == null
            ? 'briefing.add_event'
            : 'briefing.edit_event'),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _titleController,
              autofocus: widget.initialTitle.isEmpty,
              decoration: InputDecoration(hintText: t('briefing.event_hint')),
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.calendar_month_outlined),
              title: Text(t('common.date')),
              subtitle: Text(
                '${two(_date.day)}.${two(_date.month)}.${_date.year}',
              ),
              onTap: _pickDate,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.schedule_outlined),
              title: Text(t('common.time')),
              subtitle: Text('${two(_time.hour)}:${two(_time.minute)}'),
              onTap: _pickTime,
            ),
            DropdownButtonFormField<int?>(
              initialValue: _reminderMinutes,
              isExpanded: true,
              decoration: InputDecoration(labelText: t('briefing.reminder')),
              items: [
                for (final value in <int?>[null, ..._reminderOptions])
                  DropdownMenuItem(
                    value: value,
                    child: Text(_reminderLabel(context, value)),
                  ),
              ],
              onChanged: (value) => setState(() => _reminderMinutes = value),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('common.cancel')),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(t('common.save')),
        ),
      ],
    );
  }
}

class _BriefingScreenState extends State<BriefingScreen> {
  final TextEditingController _taskController = TextEditingController();
  final TextEditingController _eventController = TextEditingController();
  List<Map<String, Object?>> _events = const [];
  List<Map<String, Object?>> _tasks = const [];
  bool _loading = true;

  // Inputs of the composed briefing (change-set 8), loaded with the
  // rest of the screen's data; the composition itself happens in
  // build (cheap and pure), so the timer lines stay current.
  PrayerTimes? _todayTimes;
  PrayerTimes? _tomorrowTimes;
  List<({String title, DateTime startAt})> _todaysEvents = const [];
  int _openTaskCount = 0;
  List<String> _dueMeds = const [];
  bool _medsConfirmedToday = false;

  // Optional weather widget (Phase 4): requested = the user's switch;
  // the value comes from the cache-first weather service (or stays
  // null -> the composer shows the honest unavailable line).
  bool _weatherRequested = false;
  WeatherNow? _weather;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _taskController.dispose();
    _eventController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final events = await services.db.listUpcomingEvents(limit: 50);
    final tasks = await services.db.listOpenTasks();
    final openTaskCount = await services.db.countOpenTasks();
    final now = DateTime.now();

    // Today's appointments for the composed briefing (the events
    // section below keeps showing the full upcoming list).
    final todaysEvents = <({String title, DateTime startAt})>[];
    for (final event in events) {
      final parsed = DateTime.tryParse((event['start_at'] as String?) ?? '');
      if (parsed == null) continue;
      final local = parsed.toLocal();
      if (local.year == now.year &&
          local.month == now.month &&
          local.day == now.day) {
        todaysEvents.add((
          title: (event['title'] as String?) ?? '',
          startAt: local,
        ));
      }
    }
    todaysEvents.sort((a, b) => a.startAt.compareTo(b.startAt));

    // Prayer times for today/tomorrow; the polar edge (StateError)
    // honestly drops the prayer section instead of inventing times.
    PrayerTimes? todayTimes;
    PrayerTimes? tomorrowTimes;
    EffectivePrayerSettings? effective;
    try {
      effective = await services.resolvePrayerSettings();
      const prayerService = PrayerService();
      final offset = now.timeZoneOffset.inMinutes / 60.0;
      try {
        todayTimes = prayerService.prayerTimes(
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
        tomorrowTimes = prayerService.prayerTimes(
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
    } catch (_) {
      todayTimes = null;
      tomorrowTimes = null;
    }

    // Weather (opt-in only): while the switch is off NO request and
    // no cache read happens — the briefing stays fully offline. While
    // on, the cache-first service resolves fresh-or-cached values for
    // the prayer-location coordinates.
    final weatherRequested = services.settings.weatherEnabled;
    WeatherNow? weather;
    if (weatherRequested && effective != null) {
      weather = await WeatherService(
        port: services.weatherPort,
        readCache: services.db.getUpdateState,
        writeCache: services.db.setUpdateState,
      ).current(
        latitude: effective.latitude,
        longitude: effective.longitude,
      );
    }

    // Medication state from the senior plan (same KV document the
    // health screen and the alert planner read).
    var dueMeds = const <String>[];
    var medsConfirmedToday = false;
    try {
      final senior = SeniorModeService(
        read: services.db.getUpdateState,
        write: services.db.setUpdateState,
      );
      await senior.load();
      final today = SeniorModeService.dayKey(now);
      dueMeds = senior.dueMeds(nowHour: now.hour, today: today);
      medsConfirmedToday = senior.medications.isNotEmpty &&
          dueMeds.isEmpty &&
          senior.medications.any(
            (m) => m.atHour <= now.hour && m.lastConfirmedDay == today,
          );
    } catch (_) {
      dueMeds = const <String>[];
      medsConfirmedToday = false;
    }

    if (!mounted) return;
    setState(() {
      _events = events;
      _tasks = tasks;
      _loading = false;
      _todayTimes = todayTimes;
      _tomorrowTimes = tomorrowTimes;
      _todaysEvents = todaysEvents;
      _openTaskCount = openTaskCount;
      _dueMeds = dueMeds;
      _medsConfirmedToday = medsConfirmedToday;
      _weatherRequested = weatherRequested;
      _weather = weather;
    });
  }

  /// The composed briefing over the loaded inputs + the live timer
  /// state (change-set 8): real data only, no model; weather only as
  /// the opt-in, timestamped widget (Phase 4).
  ComposedBriefing _compose(AppServices services) {
    final lang = services.settings.lang;
    final timers = services.timers;
    return BriefingComposer.compose(
      BriefingInput(
        now: DateTime.now(),
        todayTimes: _todayTimes,
        tomorrowTimes: _tomorrowTimes,
        todaysEvents: _todaysEvents,
        openTaskCount: _openTaskCount,
        dueMeds: _dueMeds,
        medsConfirmedToday: _medsConfirmedToday,
        countdownRemaining:
            timers.countdownActive ? timers.countdownRemaining : null,
        sleepRemaining: timers.sleepActive ? timers.sleepRemaining : null,
        weatherRequested: _weatherRequested,
        weather: _weather,
      ),
      resolve: (key, [args]) => services.i18n.resolve(key, lang, args: args),
      lang: lang,
    );
  }

  /// Edit an existing event in the same editor (final screen audit:
  /// events could be created but never corrected or removed).
  Future<void> _editEvent(Map<String, Object?> event) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final startAt =
        DateTime.tryParse((event['start_at'] as String?) ?? '')?.toLocal();
    if (startAt == null) return;
    final draft = await showDialog<_EventDraft>(
      context: context,
      builder: (_) => _EventEditorDialog(
        initialTitle: (event['title'] as String?) ?? '',
        initialDraft: _EventDraft(
          title: (event['title'] as String?) ?? '',
          startAt: startAt,
          reminderMinutes: (event['reminder_minutes'] as num?)?.toInt(),
        ),
      ),
    );
    if (draft == null || !mounted) return;
    final ok = await services.db.updateCalendarEvent(
      id: (event['id'] as num).toInt(),
      title: draft.title,
      startAt: draft.startAt,
      reminderMinutes: draft.reminderMinutes,
    );
    if (!mounted) return;
    showAppSnack(context, t(ok ? 'briefing.event_saved' : 'briefing.no_events'));
    await services.refreshScheduledAlerts();
    await _load();
  }

  Future<void> _deleteEvent(Map<String, Object?> event) async {
    final services = AppScope.of(context);
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('common.are_you_sure')),
        content: Text(
          t('briefing.event_delete_confirm',
              args: {'name': (event['title'] as String?) ?? ''}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.no_keep')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.yes_delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await services.db.deleteCalendarEvent((event['id'] as num).toInt());
    if (!mounted) return;
    showAppSnack(context, t('briefing.event_deleted'));
    await services.refreshScheduledAlerts();
    await _load();
  }

  Future<void> _openLists() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ListsScreen()),
    );
    if (mounted) await _load();
  }

  Future<void> _speakBriefing() async {
    final services = AppScope.of(context);
    final composed = _compose(services);
    await services.tts.speak(
      composed.spokenText,
      lang: services.settings.lang,
    );
  }

  Future<void> _addTask() async {
    final title = _taskController.text.trim();
    if (title.isEmpty) return;
    final services = AppScope.of(context);
    await services.db.addTask(title: title);
    _taskController.clear();
    await _load();
  }

  /// Opens the event editor (date/time pickers + optional reminder)
  /// instead of the old silent "now + 1 hour" quick-add: an appointment
  /// the user typed deserves the time the user meant.
  Future<void> _addEvent() async {
    final services = AppScope.of(context);
    final draft = await showDialog<_EventDraft>(
      context: context,
      builder: (_) => _EventEditorDialog(
        initialTitle: _eventController.text.trim(),
      ),
    );
    if (draft == null || !mounted) return;
    await services.db.addCalendarEvent(
      title: draft.title,
      startAt: draft.startAt,
      reminderMinutes: draft.reminderMinutes,
    );
    _eventController.clear();
    await services.refreshScheduledAlerts();
    await _load();
  }

  static String _formatEventTime(String? rawUtc) {
    final parsed = rawUtc == null ? null : DateTime.tryParse(rawUtc);
    if (parsed == null) return rawUtc ?? '';
    final local = parsed.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} · '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _toggleTask(int id, bool done) async {
    final services = AppScope.of(context);
    await services.db.setTaskDone(id, done);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);
    final lang = services.settings.lang;

    return Scaffold(
      appBar: AppBar(title: Text(t('briefing.title'))),
      body: ReadingRulerOverlay.fromSettings(
        settings: services.settings,
        active: true,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            SectionCard(
              title: t('briefing.greeting'),
              // The note stays honest with the weather widget on: the
              // weather line is the ONE online part of this screen.
              subtitle: services.settings.weatherEnabled
                  ? t('briefing.weather_note_short')
                  : t('briefing.offline_note'),
              icon: Icons.wb_sunny_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InfoRow(
                    label: t('common.language'),
                    value: services.i18n.languageName(lang),
                  ),
                  InfoRow(
                    label: t('home.offline_badge'),
                    value: t('common.offline_ready'),
                  ),
                ],
              ),
            ),
            // The composed briefing (change-set 8): next prayer,
            // today's appointments, open tasks, due medications and
            // running timers — real local data, read-aloud included.
            // Plus the opt-in weather line (Phase 4) when the user
            // enabled it below.
            SectionCard(
              title: t('briefing.today'),
              icon: Icons.today_outlined,
              child: ListenableBuilder(
                listenable: services.timers,
                builder: (context, _) {
                  final composed = _compose(services);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_loading)
                        const LinearProgressIndicator(minHeight: 2)
                      else
                        for (final line in composed.lines)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              line,
                              style: theme.textTheme.bodyLarge,
                            ),
                          ),
                      const SizedBox(height: 6),
                      FilledButton.icon(
                        onPressed: _loading ? null : _speakBriefing,
                        icon: const Icon(Icons.volume_up_outlined),
                        label: Text(t('briefing.listen')),
                      ),
                    ],
                  );
                },
              ),
            ),
            SectionCard(
              title: t('briefing.weather_title'),
              icon: Icons.cloud_outlined,
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(t('briefing.weather_enable')),
                subtitle: Text(t('briefing.weather_note')),
                value: services.settings.weatherEnabled,
                onChanged: (value) async {
                  await services.settingsController.setWeatherEnabled(value);
                  if (mounted) await _load();
                },
              ),
            ),
            SectionCard(
              title: t('briefing.tasks'),
              icon: Icons.checklist,
              trailing: TextButton.icon(
                onPressed: _openLists,
                icon: const Icon(Icons.list_alt_outlined),
                label: Text(t('briefing.open_lists')),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _taskController,
                          onSubmitted: (_) => _addTask(),
                          decoration: InputDecoration(hintText: t('briefing.task_hint')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: t('briefing.add_task'),
                        onPressed: _addTask,
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_loading)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (_tasks.isEmpty)
                    Text(t('briefing.no_tasks'), style: theme.textTheme.bodyMedium)
                  else
                    for (final task in _tasks)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: (task['is_done'] as num? ?? 0) != 0,
                        title: Text((task['title'] as String?) ?? ''),
                        onChanged: (value) => _toggleTask(
                          (task['id'] as num).toInt(),
                          value ?? false,
                        ),
                      ),
                ],
              ),
            ),
            SectionCard(
              title: t('briefing.events'),
              icon: Icons.event_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _eventController,
                          onSubmitted: (_) => _addEvent(),
                          decoration: InputDecoration(hintText: t('briefing.event_hint')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: t('briefing.add_event'),
                        onPressed: _addEvent,
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_events.isEmpty)
                    Text(t('briefing.no_events'), style: theme.textTheme.bodyMedium)
                  else
                    for (final event in _events)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.event),
                        title: Text((event['title'] as String?) ?? ''),
                        subtitle: Text(
                          _formatEventTime(event['start_at'] as String?),
                        ),
                        trailing: IconButton(
                          tooltip: t('common.delete'),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _deleteEvent(event),
                        ),
                        onTap: () => _editEvent(event),
                      ),
                ],
              ),
            ),
            SectionCard(
              title: t('briefing.prayer'),
              icon: Icons.mosque_outlined,
              child: _loading
                  ? const LinearProgressIndicator(minHeight: 2)
                  : _todayTimes == null
                      ? Text(
                          t('briefing.prayer_unavailable'),
                          style: theme.textTheme.bodyMedium,
                        )
                      : ListenableBuilder(
                          listenable: services.timers,
                          builder: (context, _) {
                            final composed = _compose(services);
                            final times = _todayTimes!;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (composed.nextPrayerName != null)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Text(
                                      '${t('prayer.next')}: '
                                      '${composed.nextPrayerName} · '
                                      '${composed.nextPrayerClock}',
                                      style: theme.textTheme.titleSmall,
                                    ),
                                  ),
                                for (final name in PrayerTimes.order)
                                  InfoRow(
                                    label: t('prayer.$name'),
                                    value: times.clockForLang(name, lang),
                                  ),
                              ],
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
