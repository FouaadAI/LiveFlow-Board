import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/health_service.dart';
import '../common/widgets.dart';

/// Default unit per check-in log type (Python log types). Water is tracked
/// in litres, matching the Python weekly summary ("Liter Wasser").
const Map<String, String> _logTypeUnits = {
  'weight': 'kg',
  'workout': 'min',
  'water': 'L',
  'sleep': 'h',
  'heart_rate': 'bpm',
  'mood': '',
  'supplement': '',
  'other': '',
};

class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key});

  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends State<HealthScreen> {
  final TextEditingController _valueController = TextEditingController();
  final TextEditingController _noteController = TextEditingController();
  late HealthService _health;
  List<HealthRoutine> _routines = const [];
  List<HealthLogEntry> _history = const [];
  WeeklySummary? _summary;
  String _checkInType = 'water';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _valueController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    _health = HealthService(services.db.db);
    final lang = services.settings.lang;
    final routines = await _health.routines(lang: lang);
    final history = await _health.logs(sinceDays: 7);
    final summary = await _health.weeklySummary();
    if (!mounted) return;
    setState(() {
      _routines = routines;
      _history = history;
      _summary = summary;
      _loading = false;
    });
  }

  Future<void> _saveCheckIn() async {
    final t = context.tr;
    final raw = _valueController.text.trim().replaceAll(',', '.');
    final value = raw.isEmpty ? null : double.tryParse(raw);
    if (raw.isNotEmpty && value == null) {
      showAppSnack(context, t('health.invalid_value'));
      return;
    }
    await _health.log(
      logType: _checkInType,
      numericValue: value,
      unit: _logTypeUnits[_checkInType],
      note: _noteController.text.trim().isEmpty
          ? null
          : _noteController.text.trim(),
    );
    _valueController.clear();
    _noteController.clear();
    if (!mounted) return;
    showAppSnack(context, t('health.checkin_saved'));
    await _load();
  }

  Future<void> _startRoutine(HealthRoutine routine) async {
    final services = AppScope.of(context);
    final session =
        await _health.startRoutine(routine.slug, lang: services.settings.lang);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HealthSessionScreen(health: _health, session: session),
      ),
    );
    if (mounted) await _load();
  }

  String _logValueLabel(BuildContext context, HealthLogEntry entry) {
    final buffer = StringBuffer(context.tr('health.log_type.${entry.logType}'));
    if (entry.numericValue != null) {
      final v = entry.numericValue!;
      buffer.write(': ${v == v.roundToDouble() ? v.toInt() : v}');
      if (entry.unit != null && entry.unit!.isNotEmpty) {
        buffer.write(' ${entry.unit}');
      }
    }
    if (entry.note != null && entry.note!.isNotEmpty) {
      buffer.write(' — ${entry.note}');
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final t = context.tr;
    final theme = Theme.of(context);
    final summary = _summary;

    return Scaffold(
      appBar: AppBar(title: Text(t('health.title'))),
      body: ReadingRulerOverlay(
        enabled: services.settings.readingRuler,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  SectionCard(
                    title: t('health.routines'),
                    icon: Icons.fitness_center_outlined,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_routines.isEmpty)
                          Text(t('health.no_routines'),
                              style: theme.textTheme.bodyMedium)
                        else
                          for (final routine in _routines)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(routine.isSenior
                                  ? Icons.accessibility_new_outlined
                                  : Icons.self_improvement_outlined),
                              title: Text(routine.title),
                              subtitle: Text(
                                '${routine.stepCount} ${t('health.steps')}'
                                '${routine.durationSec != null ? ' · ${(routine.durationSec! / 60).ceil()} ${t('health.minutes')}' : ''}',
                              ),
                              trailing: FilledButton(
                                onPressed: () => _startRoutine(routine),
                                child: Text(t('health.start')),
                              ),
                            ),
                      ],
                    ),
                  ),
                  SectionCard(
                    title: t('health.checkin'),
                    icon: Icons.check_circle_outline,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final type in HealthService.logTypes)
                              ChoiceChip(
                                label: Text(t('health.log_type.$type')),
                                selected: _checkInType == type,
                                onSelected: (_) =>
                                    setState(() => _checkInType = type),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _valueController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                decoration: InputDecoration(
                                  hintText: t('health.value_hint'),
                                  suffixText: _logTypeUnits[_checkInType],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _noteController,
                                decoration: InputDecoration(
                                    hintText: t('health.note_hint')),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _saveCheckIn,
                          child: Text(t('health.save_checkin')),
                        ),
                      ],
                    ),
                  ),
                  if (summary != null)
                    SectionCard(
                      title: t('health.weekly_summary'),
                      icon: Icons.insights_outlined,
                      child: Column(
                        children: [
                          InfoRow(
                            label: t('health.workouts'),
                            value:
                                '${summary.workouts} · ${summary.workoutMinutes} ${t('health.minutes')}',
                          ),
                          InfoRow(
                            label: t('health.water_total'),
                            value: '${summary.waterTotal} L',
                          ),
                          InfoRow(
                            label: t('health.weight_entries'),
                            value: '${summary.weightEntries}',
                          ),
                          if (summary.weightDelta != null)
                            InfoRow(
                              label: t('health.weight_delta'),
                              value:
                                  '${summary.weightDelta! > 0 ? '+' : ''}${summary.weightDelta} kg',
                            ),
                        ],
                      ),
                    ),
                  SectionCard(
                    title: t('health.history_7_days'),
                    icon: Icons.history,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_history.isEmpty)
                          Text(t('health.no_history'),
                              style: theme.textTheme.bodyMedium)
                        else
                          for (final entry in _history)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.fiber_manual_record,
                                  size: 12),
                              title: Text(_logValueLabel(context, entry)),
                              subtitle: Text(entry.loggedAt),
                            ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Step-by-step routine session with large, senior-friendly touch targets
/// and text. The global font scale (settings.fontScaleFactor) is applied by
/// the app theme and is deliberately not doubled here.
class HealthSessionScreen extends StatefulWidget {
  const HealthSessionScreen(
      {super.key, required this.health, required this.session});

  final HealthService health;
  final RoutineSession session;

  @override
  State<HealthSessionScreen> createState() => _HealthSessionScreenState();
}

class _HealthSessionScreenState extends State<HealthSessionScreen> {
  int _current = 0;
  bool _busy = false;

  bool get _finished => _current >= widget.session.steps.length;

  Future<void> _completeStep(bool ok) async {
    if (_busy || _finished) return;
    setState(() => _busy = true);
    await widget.health
        .logStepCompletion(widget.session.routineId, _current, ok: ok);
    if (!mounted) return;
    setState(() {
      _current++;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    final session = widget.session;
    final progress = session.progress();
    final isSenior = HealthService.isSeniorCategory(session.category);
    final lang = AppScope.of(context).settings.lang;

    return Scaffold(
      appBar: AppBar(title: Text(session.title)),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LinearProgressIndicator(
              value: session.steps.isEmpty
                  ? 0
                  : progress.pct / 100,
              minHeight: 10,
            ),
            const SizedBox(height: 8),
            Text(
              _finished
                  ? t('health.session_done')
                  : '${t('health.step')} ${_current + 1} / ${session.steps.length}',
              style: theme.textTheme.titleMedium,
            ),
            if (isSenior) ...[
              const SizedBox(height: 12),
              SectionCard(
                icon: Icons.info_outline,
                child: Text(
                  lang == 'de'
                      ? HealthService.seniorSafetyNoteDe
                      : HealthService.seniorSafetyNoteEn,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Expanded(
              child: _finished
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.celebration_outlined,
                              size: 64, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text(
                            '${progress.completed.length}/${progress.totalSteps} '
                            '${t('health.steps')} · ${progress.pct}%',
                            style: theme.textTheme.headlineSmall,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    )
                  : Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            session.steps[_current].text,
                            style: theme.textTheme.headlineSmall,
                            textAlign: TextAlign.center,
                          ),
                          if (session.steps[_current].timerSec != null) ...[
                            const SizedBox(height: 12),
                            StatusPill(
                              label:
                                  '${session.steps[_current].timerSec} ${t('health.seconds')}',
                              color: theme.colorScheme.primary,
                              icon: Icons.timer_outlined,
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
            if (!_finished) ...[
              SizedBox(
                height: 72,
                child: FilledButton(
                  onPressed: _busy ? null : () => _completeStep(true),
                  child: Text(
                    t('health.step_done'),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 64,
                child: OutlinedButton(
                  onPressed: _busy ? null : () => _completeStep(false),
                  child: Text(
                    t('health.step_skip'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ),
            ] else
              SizedBox(
                height: 72,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(
                    t('health.back'),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
