import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/health_service.dart';
import '../../core/services/senior_mode.dart';
import '../../core/services/step_session.dart';
import '../common/widgets.dart';
import '../voice/voice_sheet.dart';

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
  final TextEditingController _medNameController = TextEditingController();
  late HealthService _health;
  SeniorModeService? _senior;
  List<HealthRoutine> _routines = const [];
  List<HealthLogEntry> _history = const [];
  WeeklySummary? _summary;
  String _checkInType = 'water';
  bool _loading = true;

  // Senior mode (senior_mode.dart): medication plan + due confirm + drink.
  List<SeniorMedication> _meds = const [];
  MedDueNow? _due;
  DrinkCheckResult? _drink;
  int _medHour = 8;
  bool _tapCooldown = false;
  String? _announcedDueToken;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _valueController.dispose();
    _noteController.dispose();
    _medNameController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    _health = HealthService(services.db.db);
    final lang = services.settings.lang;
    final routines = await _health.routines(lang: lang);
    final history = await _health.logs(sinceDays: 7);
    final summary = await _health.weeklySummary();

    // Senior mode service: KV-persisted med plan via update_state; every
    // confirmation also lands in health_logs as log_type 'medication'
    // (direct insert — 'medication' is not in HealthService.logTypes,
    // which mirrors the Python LOG_TYPES, and health_logs has no CHECK
    // constraint on log_type).
    final senior = _senior ??= SeniorModeService(
      read: services.db.getUpdateState,
      write: services.db.setUpdateState,
      healthLog: ({required logType, note}) async {
        await services.db.db.insert('health_logs', {
          'log_type': logType,
          'note': note,
          'logged_at': HealthService.utcNowIso(),
        });
      },
    );
    await senior.load();
    final now = DateTime.now();
    final today = SeniorModeService.dayKey(now);
    final due = senior.medDueNow(nowHour: now.hour, today: today);
    final drink = senior.drinkCheck(
      SeniorModeService.minutesSinceLastDrink(
        [
          for (final entry in history)
            if (entry.logType == 'water') DateTime.tryParse(entry.loggedAt),
        ].whereType<DateTime>(),
        now,
      ),
    );
    if (!mounted) return;
    setState(() {
      _routines = routines;
      _history = history;
      _summary = summary;
      _meds = senior.medications;
      _due = due;
      _drink = drink;
      _loading = false;
    });
    // Announce a newly due med once (Python med_due_now announces via
    // voice): '<name> time. ' + the localised senior.med_confirm phrase.
    if (due != null && _announcedDueToken != due.confirmToken) {
      _announcedDueToken = due.confirmToken;
      try {
        await services.tts.speak(
          due.spokenText(context.tr('senior.med_confirm')),
          lang: lang,
        );
      } catch (_) {
        // TTS is best-effort; the due card stays visible regardless.
      }
    }
  }

  Future<void> _addMedication() async {
    final senior = _senior;
    if (senior == null) return;
    try {
      await senior.addMedication(_medNameController.text, _medHour);
    } on ArgumentError {
      if (mounted) showAppSnack(context, context.tr('senior.med_invalid'));
      return;
    }
    _medNameController.clear();
    if (!mounted) return;
    showAppSnack(context, context.tr('senior.med_added'));
    // The new medication belongs to the reminder plan immediately,
    // not only after the next app start.
    await AppScope.of(context).refreshScheduledAlerts();
    await _load();
  }

  /// The large confirm button is routed through the CalmTouchDebouncer:
  /// a second tap inside the 1.2 s window (tremor / double-tap) is
  /// ignored and only shows the subtle "please wait" hint.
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
    // A confirmed medication must not remind again today: the replan
    // drops today's alert for it.
    await AppScope.of(context).refreshScheduledAlerts();
    if (mounted) await _load();
  }

  /// Edit dialog for an existing medication (name + hour, prefilled).
  /// Until now a mistyped medication could not be corrected at all —
  /// only a backup-replace or a full reset removed it (final screen
  /// audit). Saving replans the reminder alerts immediately.
  Future<void> _editMedication(SeniorMedication med) async {
    final senior = _senior;
    if (senior == null) return;
    final t = context.tr;
    final result = await showDialog<({String name, int hour})>(
      context: context,
      builder: (_) => _MedEditDialog(name: med.name, hour: med.atHour),
    );
    if (result == null || !mounted) return;
    try {
      await senior.updateMedication(
        med.name,
        newName: result.name,
        newHour: result.hour,
      );
    } on ArgumentError {
      if (mounted) showAppSnack(context, t('senior.med_invalid'));
      return;
    }
    if (!mounted) return;
    showAppSnack(context, t('senior.med_updated'));
    await AppScope.of(context).refreshScheduledAlerts();
    await _load();
  }

  Future<void> _deleteMedication(SeniorMedication med) async {
    final senior = _senior;
    if (senior == null) return;
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('common.are_you_sure')),
        content: Text(t('senior.med_delete_confirm', args: {'name': med.name})),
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
    await senior.removeMedication(med.name);
    if (!mounted) return;
    showAppSnack(context, t('senior.med_deleted'));
    await AppScope.of(context).refreshScheduledAlerts();
    await _load();
  }

  Future<void> _logDrink() async {
    await _health.log(logType: 'water');
    if (mounted) await _load();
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
      // No reading ruler here (final screen audit): health is a
      // logging/confirm surface, not a reading screen.
      body: _loading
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
                    title: t('senior.title'),
                    icon: Icons.elderly_outlined,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          t('senior.medications'),
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 8),
                        if (_meds.isEmpty)
                          Text(t('senior.no_meds'),
                              style: theme.textTheme.bodyMedium)
                        else
                          for (final med in _meds)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.medication_outlined),
                              title: Text(
                                med.name,
                                style: theme.textTheme.titleMedium,
                              ),
                              subtitle: Text(
                                '${med.atHour.toString().padLeft(2, '0')}:00',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (med.lastConfirmedDay ==
                                      SeniorModeService.dayKey(DateTime.now()))
                                    StatusPill(
                                      label: t('senior.med_confirmed_today'),
                                      color: Colors.green,
                                      icon: Icons.check_circle,
                                    ),
                                  IconButton(
                                    tooltip: t('common.edit'),
                                    icon: const Icon(Icons.edit_outlined),
                                    onPressed: () => _editMedication(med),
                                  ),
                                  IconButton(
                                    tooltip: t('common.delete'),
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () => _deleteMedication(med),
                                  ),
                                ],
                              ),
                            ),
                        if (_due != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  '${t('senior.med_due')} ${_due!.name}',
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                    color: theme.colorScheme.onPrimaryContainer,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                SizedBox(
                                  height: 72,
                                  child: FilledButton(
                                    onPressed: _confirmDue,
                                    child: Text(
                                      t('senior.med_confirm'),
                                      style: theme.textTheme.titleLarge,
                                    ),
                                  ),
                                ),
                                if (_tapCooldown) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    t('senior.tap_wait'),
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color:
                                          theme.colorScheme.onPrimaryContainer,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _medNameController,
                                decoration: InputDecoration(
                                  hintText: t('senior.med_name_hint'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2,
                              child: DropdownButtonFormField<int>(
                                initialValue: _medHour,
                                decoration: InputDecoration(
                                  labelText: t('senior.med_hour'),
                                ),
                                items: [
                                  for (var hour = 0; hour < 24; hour++)
                                    DropdownMenuItem(
                                      value: hour,
                                      child: Text(
                                          '${hour.toString().padLeft(2, '0')}:00'),
                                    ),
                                ],
                                onChanged: (value) {
                                  if (value != null) {
                                    setState(() => _medHour = value);
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        FilledButton.tonal(
                          onPressed: _addMedication,
                          child: Text(t('senior.add_medication')),
                        ),
                        const Divider(height: 28),
                        Text(
                          t('senior.drink_title'),
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 8),
                        if (_drink != null)
                          Text(
                            _drink!.reminder
                                ? t('senior.drink_reminder')
                                : t('senior.drink_next', args: {
                                    'min': '${_drink!.nextInMin ?? 0}',
                                  }),
                            style: theme.textTheme.bodyLarge,
                          ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 64,
                          child: OutlinedButton.icon(
                            onPressed: _logDrink,
                            icon: const Icon(Icons.local_drink_outlined),
                            label: Text(
                              t('senior.drink_done'),
                              style: theme.textTheme.titleMedium,
                            ),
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
                              subtitle: Text(
                                formatDateTimeForLang(
                                  entry.loggedAt,
                                  services.settings.lang,
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                ],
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

  StepSessionControls? _stepControls;
  StepSessionHandle? _stepHandle;

  bool get _finished => _current >= widget.session.steps.length;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stepHandle != null) return;
    // Voice step control: "next step" completes the current step exactly
    // like the on-screen button. There is deliberately no previous and
    // no pause: a completed step is already logged (progress cannot be
    // un-written) and a routine has no timer to pause — the executor
    // reports those two honestly as unsupported for this session.
    final handle = StepSessionHandle(kind: 'health', onNext: _voiceNextStep);
    _stepHandle = handle;
    _stepControls = AppScope.of(context).stepSessions..register(handle);
  }

  @override
  void dispose() {
    final handle = _stepHandle;
    if (handle != null) _stepControls?.unregister(handle);
    super.dispose();
  }

  Future<StepPosition?> _voiceNextStep() async {
    final total = widget.session.steps.length;
    if (_finished) {
      return StepPosition(current: total, total: total, finished: true);
    }
    await _completeStep(true);
    return StepPosition(
      current: _finished ? total : _current + 1,
      total: total,
      finished: _finished,
    );
  }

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
      appBar: AppBar(
        title: Text(session.title),
        actions: [
          IconButton(
            icon: const Icon(Icons.mic),
            tooltip: t('voice.title'),
            onPressed: () => runVoiceInput(context),
          ),
        ],
      ),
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

/// Medication edit dialog (name + hour, prefilled). Stateful so the
/// text controller lives and dies with the dialog route itself.
class _MedEditDialog extends StatefulWidget {
  const _MedEditDialog({required this.name, required this.hour});

  final String name;
  final int hour;

  @override
  State<_MedEditDialog> createState() => _MedEditDialogState();
}

class _MedEditDialogState extends State<_MedEditDialog> {
  late final TextEditingController _nameController;
  late int _hour;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.name);
    _hour = widget.hour;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    return AlertDialog(
      title: Text(t('common.edit')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            decoration: InputDecoration(
              labelText: t('senior.med_name_hint'),
            ),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(
            initialValue: _hour,
            decoration: InputDecoration(labelText: t('senior.med_hour')),
            items: [
              for (var h = 0; h < 24; h++)
                DropdownMenuItem(
                  value: h,
                  child: Text('${h.toString().padLeft(2, '0')}:00'),
                ),
            ],
            onChanged: (value) {
              if (value != null) _hour = value;
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('common.cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context)
              .pop((name: _nameController.text, hour: _hour)),
          child: Text(t('common.save')),
        ),
      ],
    );
  }
}
