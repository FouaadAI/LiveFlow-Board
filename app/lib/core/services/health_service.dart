import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// Health coach service over the `health_routines` + `health_logs` tables.
///
/// Port of the Python reference `modules/health_coach.py` (Phase 3b) plus the
/// device-independent parts of `modules/health_coach_senior_ext.py`
/// (Phase 14, senior 50+ routines):
///   - routines(): parsed title_json/steps_json views of health_routines
///   - startRoutine()/logStepCompletion(): in-memory routine sessions that
///     track per-step completion; each completion is additionally persisted
///     as a health_logs row (log_type 'other', note 'routine_step:...') so
///     the history survives an app restart.
///   - log()/logs(): health_logs insert + filtered reads
///   - pomodoroSchedule(): pure generator (25 min work / 5 min break /
///     15 min long break every 4 cycles)
///   - breathing478(): 4-7-8 step timings from the DB routine, falling back
///     to the classic 4s/7s/8s pattern
///   - weeklySummary(): last-7-day aggregates
///
/// Seed provenance: neither the Python liveflow.db schema nor this app's
/// AppDatabase seeds any rows into health_routines. The only concrete
/// routine definitions in the Python codebase are SENIOR50_ROUTINES in
/// health_coach_senior_ext.py (German step texts) and the '4-7-8-atmung'
/// routine that breathing_478() expects to find in the DB. [ensureSeeded]
/// therefore inserts exactly those definitions (idempotent per slug via
/// INSERT OR IGNORE). English step texts/titles are translations of the
/// German originals added here so every routine is complete in both app
/// languages; the Python-only extra step fields (pose/variant/breath) are
/// preserved verbatim in steps_json.
///
/// NOT ported from the Python senior extension: the generated SVG step
/// visuals / pictograms (ui.svg_visuals is a Python desktop-UI surface with
/// no Flutter equivalent in this app) and the voice announcements. The
/// senior safety note IS ported as a constant (see [seniorSafetyNoteDe] /
/// [seniorSafetyNoteEn]) and shown by the UI for senior routines.
/// senior_mode.py (CalmTouchDebouncer, medication reminders, reduced home
/// tiles) is a shell/home concern, not a health-coach concern, and is not
/// ported here; the health UI uses large touch targets in the session flow
/// instead.
class HealthService {
  HealthService(this._db);

  final Database _db;

  static const List<String> routineCategories = [
    'workout',
    'stretch',
    'breathing',
    'focus',
  ];

  /// The Python core's log types (Python LOG_TYPES) — parity list,
  /// never extended silently.
  static const List<String> logTypes = [
    'weight',
    'workout',
    'water',
    'sleep',
    'heart_rate',
    'mood',
    'supplement',
    'other',
  ];

  /// App-extension log types (Phase 4 unification). The Python core
  /// has no medication-confirmation concept in health_coach.py; the
  /// senior medication flow (senior_mode) confirms intakes, and those
  /// confirmations are health history. Until Phase 4 the screens wrote
  /// them AROUND this service with direct inserts (because 'medication'
  /// was not in [logTypes], `logs(logType: 'medication')` even threw).
  /// Now 'medication' is a registered extension type: every write goes
  /// through [log] and every read accepts it — ONE type registry and
  /// ONE write path for `health_logs`.
  static const List<String> extensionLogTypes = ['medication'];

  /// Every log type [log] accepts and [logs] can filter by: the
  /// Python parity list plus the documented app extensions.
  static const List<String> allLogTypes = [
    ...logTypes,
    ...extensionLogTypes,
  ];

  static const int pomodoroWorkMin = 25;
  static const int pomodoroBreakMin = 5;
  static const int pomodoroLongBreakMin = 15;
  static const int pomodoroLongEvery = 4;

  static const int breathingInhaleSec = 4;
  static const int breathingHoldSec = 7;
  static const int breathingExhaleSec = 8;

  /// Slug of the breathing routine breathing478() reads its timings from.
  static const String breathingRoutineSlug = '4-7-8-atmung';

  /// Senior safety note (Python SENIOR50_SAFETY_NOTE_DE, verbatim) and its
  /// English translation. No medical claims; shown on every senior surface.
  static const String seniorSafetyNoteDe =
      'Schonendes Tempo, eigene Grenzen respektieren — bei Schmerzen oder '
      'Beschwerden abbrechen und ärztlich abklären. Kein Heilversprechen: '
      'Allgemeine Fitness-Führung, keine Therapie.';
  static const String seniorSafetyNoteEn =
      'Gentle pace, respect your own limits — stop if you feel pain or '
      'discomfort and consult a doctor. No promise of healing: general '
      'fitness guidance, not therapy.';

  static bool isSeniorCategory(String? category) =>
      category != null && category.startsWith('senior50_');

  final Map<int, RoutineSession> _sessions = {};

  // ---------------------------------------------------------------------
  // Seed
  // ---------------------------------------------------------------------

  /// Insert the Python-defined routines that no DB seed provides.
  /// Idempotent: INSERT OR IGNORE keyed by the UNIQUE slug.
  Future<void> ensureSeeded() async {
    for (final seed in _seedRoutines) {
      await _db.insert(
        'health_routines',
        {
          'slug': seed.slug,
          'title_json': jsonEncode(seed.titleJson),
          'category': seed.category,
          'duration_sec': seed.durationSec,
          'steps_json': jsonEncode(seed.stepsJson),
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  // ---------------------------------------------------------------------
  // Routines
  // ---------------------------------------------------------------------

  /// Parse steps_json rows into steps using the requested language for the
  /// text field (mirrors Python `_parse_steps`: plain `text` wins, then
  /// the `text_` field for the requested language, then the other language).
  static List<HealthStep> parseSteps(String? stepsJson, {String lang = 'de'}) {
    Object? raw;
    try {
      raw = jsonDecode(stepsJson ?? '[]');
    } on FormatException {
      return const [];
    }
    if (raw is! List) return const [];
    final steps = <HealthStep>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final textPlain = entry['text'];
      final textDe = entry['text_de'];
      final textEn = entry['text_en'];
      final String text;
      if (textPlain is String) {
        text = textPlain;
      } else if (lang == 'de') {
        text = (textDe is String && textDe.isNotEmpty)
            ? textDe
            : (textEn is String ? textEn : (textDe is String ? textDe : ''));
      } else {
        text = (textEn is String && textEn.isNotEmpty)
            ? textEn
            : (textDe is String ? textDe : (textEn is String ? textEn : ''));
      }
      final timerRaw = entry['timer_sec'];
      final timerSec = timerRaw is num ? timerRaw.toInt() : null;
      final stepRaw = entry['step'];
      final stepNum = stepRaw is num ? stepRaw.toInt() : steps.length + 1;
      steps.add(HealthStep(step: stepNum, text: text, timerSec: timerSec));
    }
    return steps;
  }

  static String _titleFromJson(String? titleJson, String slug, String lang) {
    try {
      final decoded = jsonDecode(titleJson ?? '{}');
      if (decoded is Map && decoded.isNotEmpty) {
        final preferred = decoded[lang];
        if (preferred is String && preferred.isNotEmpty) return preferred;
        final de = decoded['de'];
        if (de is String && de.isNotEmpty) return de;
        final en = decoded['en'];
        if (en is String && en.isNotEmpty) return en;
        final first = decoded.values.first;
        if (first is String && first.isNotEmpty) return first;
      }
    } on FormatException {
      // Fall through to the slug, like the Python implementation.
    }
    return slug;
  }

  HealthRoutine _rowToRoutine(Map<String, Object?> row, String lang) {
    final steps = parseSteps(row['steps_json'] as String?, lang: lang);
    return HealthRoutine(
      id: (row['id'] as num).toInt(),
      slug: (row['slug'] as String?) ?? '',
      title: _titleFromJson(
          row['title_json'] as String?, (row['slug'] as String?) ?? '', lang),
      category: row['category'] as String?,
      durationSec: (row['duration_sec'] as num?)?.toInt(),
      steps: steps,
    );
  }

  /// All routines, ordered by id, with steps parsed for [lang].
  Future<List<HealthRoutine>> routines({String lang = 'de'}) async {
    await ensureSeeded();
    final rows = await _db.query(
      'health_routines',
      columns: ['id', 'slug', 'title_json', 'category', 'duration_sec', 'steps_json'],
      orderBy: 'id',
    );
    return rows.map((row) => _rowToRoutine(row, lang)).toList();
  }

  /// Open a session for the routine with [slug] and return it.
  Future<RoutineSession> startRoutine(String slug, {String lang = 'de'}) async {
    final trimmed = slug.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('slug must be a non-empty string');
    }
    await ensureSeeded();
    final rows = await _db.query(
      'health_routines',
      columns: ['id', 'slug', 'title_json', 'category', 'duration_sec', 'steps_json'],
      where: 'slug = ?',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw ArgumentError("unknown routine slug '$trimmed'");
    }
    final routine = _rowToRoutine(rows.first, lang);
    final session = RoutineSession(
      routineId: routine.id,
      slug: routine.slug,
      title: routine.title,
      category: routine.category,
      steps: routine.steps,
      startedAt: utcNowIso(),
    );
    _sessions[routine.id] = session;
    return session;
  }

  /// The active in-memory session for [routineId], if any.
  RoutineSession? sessionFor(int routineId) => _sessions[routineId];

  /// Record one step's completion in the active session AND persist it as a
  /// health_logs row (log_type 'other', routine_id set, note encodes
  /// slug/step/outcome). Returns the updated progress.
  Future<RoutineProgress> logStepCompletion(
    int routineId,
    int stepIdx, {
    bool ok = true,
  }) async {
    if (routineId < 1) throw ArgumentError('routine_id must be >= 1');
    if (stepIdx < 0) throw ArgumentError('step_idx must be >= 0');
    final session = _sessions[routineId];
    if (session == null) {
      throw StateError(
          'no active session for routine $routineId - call startRoutine() first');
    }
    if (stepIdx >= session.steps.length) {
      throw ArgumentError(
          'step_idx must be 0..${session.steps.length - 1}');
    }
    session.completions[stepIdx] = ok;
    await log(
      logType: 'other',
      note: 'routine_step:${session.slug}:$stepIdx:${ok ? 'ok' : 'failed'}',
      routineId: routineId,
    );
    return session.progress();
  }

  // ---------------------------------------------------------------------
  // Logs
  // ---------------------------------------------------------------------

  /// Insert a health_logs row. Returns the new row id.
  Future<int> log({
    required String logType,
    double? numericValue,
    String? unit,
    String? note,
    int? routineId,
    String? loggedAt,
  }) async {
    if (!allLogTypes.contains(logType)) {
      throw ArgumentError('log_type must be one of $allLogTypes');
    }
    if (routineId != null && routineId < 1) {
      throw ArgumentError('routine_id must be >= 1 or null');
    }
    return _db.insert('health_logs', {
      'log_type': logType,
      'numeric_value': numericValue,
      'unit': unit,
      'note': note,
      'routine_id': routineId,
      'logged_at': loggedAt ?? utcNowIso(),
    });
  }

  /// health_logs rows newest-first, optionally filtered by [logType],
  /// covering the last [sinceDays] days.
  Future<List<HealthLogEntry>> logs({
    String? logType,
    int sinceDays = 7,
    DateTime? now,
  }) async {
    if (logType != null && !allLogTypes.contains(logType)) {
      throw ArgumentError('log_type must be one of $allLogTypes or null');
    }
    if (sinceDays < 1) throw ArgumentError('since_days must be >= 1');
    final cutoff = isoUtc((now ?? DateTime.now()).subtract(Duration(days: sinceDays)));
    final rows = await _db.query(
      'health_logs',
      columns: ['id', 'log_type', 'numeric_value', 'unit', 'note', 'routine_id', 'logged_at'],
      where: logType == null ? 'logged_at >= ?' : 'logged_at >= ? AND log_type = ?',
      whereArgs: logType == null ? [cutoff] : [cutoff, logType],
      orderBy: 'logged_at DESC, id DESC',
    );
    return rows
        .map((row) => HealthLogEntry(
              id: (row['id'] as num).toInt(),
              logType: (row['log_type'] as String?) ?? '',
              numericValue: (row['numeric_value'] as num?)?.toDouble(),
              unit: row['unit'] as String?,
              note: row['note'] as String?,
              routineId: (row['routine_id'] as num?)?.toInt(),
              loggedAt: (row['logged_at'] as String?) ?? '',
            ))
        .toList();
  }

  // ---------------------------------------------------------------------
  // Focus / pomodoro (pure generator, Python parity)
  // ---------------------------------------------------------------------

  /// Work/break blocks for [cycles] pomodoro cycles (1..12). After every
  /// 4th cycle a 15-minute long break replaces the normal 5-minute break;
  /// no break follows the final cycle unless it is a long-break cycle.
  static List<PomodoroBlock> pomodoroSchedule(int cycles) {
    if (cycles < 1 || cycles > 12) {
      throw ArgumentError('cycles must be 1..12');
    }
    final blocks = <PomodoroBlock>[];
    var cursor = 0;
    for (var cycle = 1; cycle <= cycles; cycle++) {
      blocks.add(PomodoroBlock(
          phase: 'work', cycle: cycle, startMin: cursor, durationMin: pomodoroWorkMin));
      cursor += pomodoroWorkMin;
      if (cycle % pomodoroLongEvery == 0) {
        blocks.add(PomodoroBlock(
            phase: 'long_break',
            cycle: cycle,
            startMin: cursor,
            durationMin: pomodoroLongBreakMin));
        cursor += pomodoroLongBreakMin;
      } else if (cycle < cycles) {
        blocks.add(PomodoroBlock(
            phase: 'break', cycle: cycle, startMin: cursor, durationMin: pomodoroBreakMin));
        cursor += pomodoroBreakMin;
      }
    }
    return blocks;
  }

  // ---------------------------------------------------------------------
  // Breathing 4-7-8
  // ---------------------------------------------------------------------

  /// 4-7-8 breathing plan: timings come from the seeded DB routine's first
  /// three steps when available, otherwise the classic 4s/7s/8s pattern.
  Future<BreathingPlan> breathing478({int cycles = 4}) async {
    if (cycles < 1 || cycles > 10) {
      throw ArgumentError('cycles must be 1..10');
    }
    var inhale = breathingInhaleSec;
    var hold = breathingHoldSec;
    var exhale = breathingExhaleSec;
    await ensureSeeded();
    final rows = await _db.query(
      'health_routines',
      columns: ['steps_json'],
      where: 'slug = ?',
      whereArgs: [breathingRoutineSlug],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      final steps = parseSteps(rows.first['steps_json'] as String?);
      if (steps.length >= 3) {
        inhale = steps[0].timerSec ?? inhale;
        hold = steps[1].timerSec ?? hold;
        exhale = steps[2].timerSec ?? exhale;
      }
    }
    final sequence = <BreathingStep>[];
    for (var c = 1; c <= cycles; c++) {
      sequence.add(BreathingStep(cycle: c, phase: 'inhale', timerSec: inhale));
      sequence.add(BreathingStep(cycle: c, phase: 'hold', timerSec: hold));
      sequence.add(BreathingStep(cycle: c, phase: 'exhale', timerSec: exhale));
    }
    final total = sequence.fold<int>(0, (sum, s) => sum + s.timerSec);
    return BreathingPlan(
      cycles: cycles,
      inhaleSec: inhale,
      holdSec: hold,
      exhaleSec: exhale,
      sequence: sequence,
      totalSec: total,
    );
  }

  // ---------------------------------------------------------------------
  // Weekly summary (Python weekly_summary parity)
  // ---------------------------------------------------------------------

  /// Last-7-day aggregates: workout count + minutes, water total, and the
  /// weight delta between the first and last weight entry (null when fewer
  /// than two weight entries exist).
  Future<WeeklySummary> weeklySummary({DateTime? now}) async {
    final cutoff = isoUtc((now ?? DateTime.now()).subtract(const Duration(days: 7)));
    final workoutRows = await _db.rawQuery(
      "SELECT COUNT(*) AS c, COALESCE(SUM(numeric_value), 0) AS s "
      "FROM health_logs WHERE log_type = 'workout' AND logged_at >= ?",
      [cutoff],
    );
    final waterRows = await _db.rawQuery(
      "SELECT COALESCE(SUM(numeric_value), 0) AS s "
      "FROM health_logs WHERE log_type = 'water' AND logged_at >= ?",
      [cutoff],
    );
    final weightRows = await _db.query(
      'health_logs',
      columns: ['numeric_value'],
      where: "log_type = 'weight' AND numeric_value IS NOT NULL AND logged_at >= ?",
      whereArgs: [cutoff],
      // id breaks same-second ties deterministically (insertion order).
      orderBy: 'logged_at ASC, id ASC',
    );
    final workouts = (workoutRows.first['c'] as num?)?.toInt() ?? 0;
    final workoutMinutes =
        _round1((workoutRows.first['s'] as num?)?.toDouble() ?? 0);
    final waterTotal = _round1((waterRows.first['s'] as num?)?.toDouble() ?? 0);
    double? weightDelta;
    if (weightRows.length >= 2) {
      final first = (weightRows.first['numeric_value'] as num).toDouble();
      final last = (weightRows.last['numeric_value'] as num).toDouble();
      weightDelta = ((last - first) * 100).round() / 100;
    }
    return WeeklySummary(
      workouts: workouts,
      workoutMinutes: workoutMinutes,
      waterTotal: waterTotal,
      weightEntries: weightRows.length,
      weightDelta: weightDelta,
    );
  }

  static double _round1(double value) => (value * 10).round() / 10;

  // ---------------------------------------------------------------------
  // Time helpers (Python _utcnow_iso format: YYYY-MM-DDTHH:MM:SSZ, UTC)
  // ---------------------------------------------------------------------

  static String isoUtc(DateTime dt) {
    final u = dt.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}'
        'T${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
  }

  static String utcNowIso() => isoUtc(DateTime.now());
}

// ---------------------------------------------------------------------------
// Data classes
// ---------------------------------------------------------------------------

class HealthStep {
  const HealthStep({required this.step, required this.text, this.timerSec});

  final int step;
  final String text;
  final int? timerSec;
}

class HealthRoutine {
  const HealthRoutine({
    required this.id,
    required this.slug,
    required this.title,
    required this.category,
    required this.durationSec,
    required this.steps,
  });

  final int id;
  final String slug;
  final String title;
  final String? category;
  final int? durationSec;
  final List<HealthStep> steps;

  int get stepCount => steps.length;
  bool get isSenior => HealthService.isSeniorCategory(category);
}

class RoutineProgress {
  const RoutineProgress({
    required this.routineId,
    required this.slug,
    required this.totalSteps,
    required this.completed,
    required this.failed,
    required this.pct,
  });

  final int routineId;
  final String slug;
  final int totalSteps;
  final List<int> completed;
  final List<int> failed;
  final double pct;

  bool get isComplete =>
      totalSteps > 0 && completed.length + failed.length >= totalSteps;
}

/// In-memory routine session (Python RoutineSession parity).
class RoutineSession {
  RoutineSession({
    required this.routineId,
    required this.slug,
    required this.title,
    required this.category,
    required this.steps,
    required this.startedAt,
  });

  final int routineId;
  final String slug;
  final String title;
  final String? category;
  final List<HealthStep> steps;
  final String startedAt;

  /// step index -> completed ok (true) / failed or skipped (false)
  final Map<int, bool> completions = {};

  RoutineProgress progress() {
    final done = <int>[];
    final failed = <int>[];
    final keys = completions.keys.toList()..sort();
    for (final i in keys) {
      (completions[i]! ? done : failed).add(i);
    }
    final total = steps.length;
    final pct = total == 0
        ? 0.0
        : ((100.0 * done.length / total) * 10).round() / 10;
    return RoutineProgress(
      routineId: routineId,
      slug: slug,
      totalSteps: total,
      completed: done,
      failed: failed,
      pct: pct,
    );
  }
}

class HealthLogEntry {
  const HealthLogEntry({
    required this.id,
    required this.logType,
    required this.numericValue,
    required this.unit,
    required this.note,
    required this.routineId,
    required this.loggedAt,
  });

  final int id;
  final String logType;
  final double? numericValue;
  final String? unit;
  final String? note;
  final int? routineId;
  final String loggedAt;
}

class PomodoroBlock {
  const PomodoroBlock({
    required this.phase,
    required this.cycle,
    required this.startMin,
    required this.durationMin,
  });

  final String phase; // work | break | long_break
  final int cycle;
  final int startMin;
  final int durationMin;
}

class BreathingStep {
  const BreathingStep(
      {required this.cycle, required this.phase, required this.timerSec});

  final int cycle;
  final String phase; // inhale | hold | exhale
  final int timerSec;
}

class BreathingPlan {
  const BreathingPlan({
    required this.cycles,
    required this.inhaleSec,
    required this.holdSec,
    required this.exhaleSec,
    required this.sequence,
    required this.totalSec,
  });

  final int cycles;
  final int inhaleSec;
  final int holdSec;
  final int exhaleSec;
  final List<BreathingStep> sequence;
  final int totalSec;
}

class WeeklySummary {
  const WeeklySummary({
    required this.workouts,
    required this.workoutMinutes,
    required this.waterTotal,
    required this.weightEntries,
    required this.weightDelta,
  });

  final int workouts;
  final double workoutMinutes;
  final double waterTotal;
  final int weightEntries;
  final double? weightDelta;
}

// ---------------------------------------------------------------------------
// Seed data
//
// Provenance: SENIOR50_ROUTINES in the Python module
// health_coach_senior_ext.py (Phase 14). German step texts are verbatim;
// English texts are translations added for the app's second language. The
// breathing routine is the '4-7-8-atmung' row health_coach.py expects in
// health_routines (its steps carry the 4s/7s/8s timers).
// ---------------------------------------------------------------------------

class _SeedRoutine {
  const _SeedRoutine({
    required this.slug,
    required this.titleJson,
    required this.category,
    required this.durationSec,
    required this.stepsJson,
  });

  final String slug;
  final Map<String, String> titleJson;
  final String category;
  final int durationSec;
  final List<Map<String, Object?>> stepsJson;
}

Map<String, Object?> _step(String de, String en, int timerSec,
        {String? pose, String? variant, String? breath}) =>
    {
      'text_de': de,
      'text_en': en,
      'timer_sec': timerSec,
      'pose': ?pose,
      'variant': ?variant,
      'breath': ?breath,
    };

final List<_SeedRoutine> _seedRoutines = [
  _SeedRoutine(
    slug: 'mobilisation_50',
    titleJson: {'de': 'Sanfte Mobilisation 50+', 'en': 'Gentle Mobilisation 50+'},
    category: 'senior50_mobilisation',
    durationSec: 8 * 60,
    stepsJson: [
      _step('Aufrecht sitzen oder stehen, Schultern heben und langsam senken (eigenes Tempo)',
          'Sit or stand upright, lift your shoulders and lower them slowly (your own pace)',
          60, pose: 'start', variant: 'chair', breath: 'inhale'),
      _step('Kopfdrehen: langsam rechts, Mitte, links - NICHT in Schmerz',
          'Turn your head: slowly right, centre, left - NOT into pain',
          60, pose: 'move', variant: 'chair', breath: 'exhale'),
      _step('Schulterkreisen rückwärts, kleine Kreise',
          'Roll your shoulders backwards in small circles',
          60, pose: 'move', variant: 'chair', breath: 'neutral'),
      _step('Handgelenke und Finger kreisen/öffnen/schließen',
          'Circle your wrists and open/close your fingers',
          45, pose: 'move', variant: 'chair', breath: 'neutral'),
      _step('Pause: aufrecht sitzen, Wasser trinken',
          'Break: sit upright, drink some water',
          45, pose: 'hold', variant: 'chair', breath: 'neutral'),
      _step('Kniescheiben mobilisieren im Sitz, beidseitig',
          'Mobilise your kneecaps while seated, both sides',
          60, pose: 'move', variant: 'chair', breath: 'exhale'),
      _step('Knöchelkreisen im Stand oder Sitz, je Seite',
          'Circle your ankles standing or seated, each side',
          60, pose: 'move', variant: 'stand', breath: 'neutral'),
      _step('Abschluss: tief ein- und langsam ausatmen',
          'Finish: breathe in deeply and out slowly',
          60, pose: 'hold', variant: 'chair', breath: 'exhale'),
    ],
  ),
  _SeedRoutine(
    slug: 'low_impact_strength_50',
    titleJson: {
      'de': 'Gelenkschonende Kräftigung 50+',
      'en': 'Joint-Friendly Strength 50+'
    },
    category: 'senior50_strength',
    durationSec: 10 * 60,
    stepsJson: [
      _step('Vorbereitung: aufgerichtet, Bauch leicht angespannt',
          'Preparation: stand tall, belly gently tensed',
          45, pose: 'start', variant: 'stand', breath: 'inhale'),
      _step('Sit-to-Stand: Stuhl nutzen, langsam 4 Count runter (Stuhlvariante)',
          'Sit-to-stand: use a chair, lower slowly over 4 counts (chair variant)',
          75, pose: 'move', variant: 'chair', breath: 'exhale'),
      _step('Wand-Knee-Beuge: kleine Beuge, Knie in Zehrichtung (soft, max. schmerzfrei)',
          'Wall knee bend: small bend, knees pointing over the toes (soft, pain-free only)',
          75, pose: 'move', variant: 'stand', breath: 'exhale'),
      _step('Pause: stehen, Gewicht auf beide Füße',
          'Break: stand with your weight on both feet',
          45, pose: 'hold', variant: 'stand', breath: 'neutral'),
      _step('Arme heben ohne Gewicht bis Schulterhöhe, langsam ab',
          'Raise your arms without weights to shoulder height, lower slowly',
          75, pose: 'move', variant: 'stand', breath: 'exhale'),
      _step('Wadenheben am Stuhl, beide/je Seite (Stuhl als Schutz)',
          'Calf raises at the chair, both sides / each side (chair as support)',
          75, pose: 'move', variant: 'stand', breath: 'exhale'),
      _step('Pause: Schulterrollen rückwärts',
          'Break: roll your shoulders backwards',
          45, pose: 'hold', variant: 'stand', breath: 'neutral'),
      _step('Beinschwung rückwärts klein, Wand als Stütze',
          'Small leg swings backwards, wall as support',
          75, pose: 'move', variant: 'stand', breath: 'exhale'),
      _step('Abschluss-Dehnung: Oberschenkel leicht, kein Ziehen',
          'Finishing stretch: thighs gently, no pulling',
          60, pose: 'hold', variant: 'stretch', breath: 'exhale'),
    ],
  ),
  _SeedRoutine(
    slug: 'balance_50',
    titleJson: {
      'de': 'Gleichgewicht 50+ (mit Stütze)',
      'en': 'Balance 50+ (with support)'
    },
    category: 'senior50_balance',
    durationSec: 6 * 60,
    stepsJson: [
      _step('Vorbereitung: Stuhl/Türrahmen als Stütze innerhalb Reichweite',
          'Preparation: chair/door frame as support within reach',
          45, pose: 'start', variant: 'stand', breath: 'neutral'),
      _step('Standwaage leicht: ein Fuß leicht anheben, Stütze nutzen',
          'Easy balance: lift one foot slightly, use the support',
          60, pose: 'hold', variant: 'balance', breath: 'exhale'),
      _step('Seite wechseln, weiterhin mit Stütze möglich',
          'Switch sides, support still allowed',
          60, pose: 'hold', variant: 'balance', breath: 'exhale'),
      _step('Fuß-Geschlossen-Stand kurz (Stütze bereit)',
          'Feet-together stance, briefly (support ready)',
          45, pose: 'hold', variant: 'stand', breath: 'neutral'),
      _step('Pause: setzen, bewusst atmen',
          'Break: sit down, breathe consciously',
          45, pose: 'hold', variant: 'chair', breath: 'inhale'),
      _step('Ferse-Zehe-Gang seitlich (Stütze nutzen)',
          'Heel-toe walk sideways (use the support)',
          75, pose: 'move', variant: 'stand', breath: 'neutral'),
      _step('Abschluss: 3 tiefe Atemzüge',
          'Finish: 3 deep breaths',
          45, pose: 'hold', variant: 'chair', breath: 'exhale'),
    ],
  ),
  _SeedRoutine(
    slug: 'stretch_50',
    titleJson: {'de': 'Sanfte Dehnung 50+', 'en': 'Gentle Stretching 50+'},
    category: 'senior50_stretch',
    durationSec: 7 * 60,
    stepsJson: [
      _step('Warm-up: Schulterkreisen + Armkreisen klein',
          'Warm-up: small shoulder and arm circles',
          60, pose: 'start', variant: 'stand', breath: 'neutral'),
      _step('Nacken-Seitdehnung leicht, je Seite (nicht in Schmerz)',
          'Gentle neck side stretch, each side (not into pain)',
          60, pose: 'hold', variant: 'chair', breath: 'exhale'),
      _step('Brustdehnung im Türrahmen, sanft (max. angenehm)',
          'Chest stretch in the door frame, gentle (comfortable only)',
          60, pose: 'hold', variant: 'stand', breath: 'exhale'),
      _step('Pause: Wasser trinken, aufrecht',
          'Break: drink water, stay upright',
          45, pose: 'hold', variant: 'chair', breath: 'neutral'),
      _step('Oberschenkel-Dehnung mit Stuhl-Stütze, beide Seiten',
          'Thigh stretch with chair support, both sides',
          90, pose: 'hold', variant: 'stand', breath: 'exhale'),
      _step('Waden-Dehnung an der Wand, beide Seiten',
          'Calf stretch at the wall, both sides',
          75, pose: 'hold', variant: 'stand', breath: 'exhale'),
      _step('Abschluss: Rücken sanft runden/richten',
          'Finish: round and straighten your back gently',
          60, pose: 'move', variant: 'chair', breath: 'exhale'),
    ],
  ),
  _SeedRoutine(
    slug: HealthService.breathingRoutineSlug,
    titleJson: {'de': '4-7-8 Atmung', 'en': '4-7-8 Breathing'},
    category: 'breathing',
    durationSec: 19,
    stepsJson: [
      _step('Einatmen', 'Breathe in', HealthService.breathingInhaleSec),
      _step('Atem anhalten', 'Hold your breath', HealthService.breathingHoldSec),
      _step('Ausatmen', 'Breathe out', HealthService.breathingExhaleSec),
    ],
  ),
];
