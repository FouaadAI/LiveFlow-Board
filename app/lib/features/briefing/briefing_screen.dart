import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../common/widgets.dart';

class BriefingScreen extends StatefulWidget {
  const BriefingScreen({super.key});

  @override
  State<BriefingScreen> createState() => _BriefingScreenState();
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

  Future<void> _addEvent() async {
    final title = _eventController.text.trim();
    if (title.isEmpty) return;
    final services = AppScope.of(context);
    await services.db.addCalendarEvent(
      title: title,
      startAt: DateTime.now().add(const Duration(hours: 1)),
    );
    _eventController.clear();
    await _load();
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
                        subtitle: Text((event['start_at'] as String?) ?? ''),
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
