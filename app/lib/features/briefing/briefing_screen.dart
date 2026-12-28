import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../common/widgets.dart';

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
  const _EventEditorDialog({required this.initialTitle});

  final String initialTitle;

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
    final start = DateTime.now().add(const Duration(hours: 1));
    _date = DateTime(start.year, start.month, start.day);
    _time = TimeOfDay(hour: start.hour, minute: start.minute);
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
      title: Text(t('briefing.add_event')),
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
    final events = await services.db.listUpcomingEvents();
    final tasks = await services.db.listOpenTasks();
    if (!mounted) return;
    setState(() {
      _events = events;
      _tasks = tasks;
      _loading = false;
    });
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
      body: ReadingRulerOverlay(
        enabled: services.settings.readingRuler,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            SectionCard(
              title: t('briefing.greeting'),
              subtitle: t('briefing.offline_note'),
              icon: Icons.wb_sunny_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InfoRow(label: t('briefing.weather_offline'), value: t('common.offline')),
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
            SectionCard(
              title: t('briefing.tasks'),
              icon: Icons.checklist,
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
                      ),
                ],
              ),
            ),
            SectionCard(
              title: t('briefing.prayer'),
              icon: Icons.mosque_outlined,
              child: Text(
                t('briefing.offline_note'),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
