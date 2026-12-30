/// Senior mode — port of `modules/senior_mode.py` (Python reference,
/// read-only): CalmTouch tremor/double-tap debounce, a reduced home tile
/// list, and the medication confirm flow ("Einnahme bestätigen") plus the
/// drink reminder.
///
/// DEVIATION from Python, deliberate and documented (app completion): the
/// Python class is purely in-memory. Here the medication plan and each
/// med's `lastConfirmedDay` persist as ONE JSON document in the
/// `update_state` KV store under [SeniorModeService.kvKey], via injected
/// read/write functions (the same wiring pattern the screens use for
/// `AppDatabase.getUpdateState` / `setUpdateState`). Every successful
/// confirmation additionally fires the injected health-log callback so the
/// confirmation lands in the health history: the screens wire it to
/// `HealthService.log` with log_type 'medication' and note = med name.
/// ('medication' is not part of the Python LOG_TYPES parity list; since
/// Phase 4 it is a registered app-extension type in
/// `HealthService.extensionLogTypes`, so confirmations go through the
/// same validated write path as every other health entry.)
library;

import 'dart:convert';

/// KV read function (AppDatabase.getUpdateState shape).
typedef SeniorKvRead = Future<String?> Function(String key);

/// KV write function (AppDatabase.setUpdateState shape).
typedef SeniorKvWrite = Future<void> Function(String key, String value);

/// Health-log sink for medication confirmations.
typedef SeniorHealthLog = Future<void> Function({
  required String logType,
  String? note,
});

// ---------------------------------------------------------------------------
// CalmTouchDebouncer (Python CalmTouchDebouncer)
// ---------------------------------------------------------------------------

/// Outcome of one debounced tap.
class CalmTouchResult {
  const CalmTouchResult({
    required this.accepted,
    required this.target,
    this.cooldownMs = 0,
  });

  /// True for the FIRST tap on a target; repeats inside the window are
  /// rejected.
  final bool accepted;
  final String target;

  /// Remaining cooldown in milliseconds when [accepted] is false.
  final int cooldownMs;
}

/// Touch debounce against tremor: rapid re-taps on the same target within
/// [windowMs] collapse into ONE activation (Python DEFAULT_DEBOUNCE_S =
/// 1.2 s, kept per-target). The clock is injectable (monotonic
/// milliseconds) for tests; the default is a shared monotonic [Stopwatch].
class CalmTouchDebouncer {
  CalmTouchDebouncer({this.windowMs = defaultWindowMs, int Function()? clockMs})
      : _clockMs = clockMs ?? _monotonicMs;

  static const int defaultWindowMs = 1200;

  static final Stopwatch _stopwatch = Stopwatch()..start();
  static int _monotonicMs() => _stopwatch.elapsedMilliseconds;

  final int windowMs;
  final int Function() _clockMs;
  final Map<String, int> _last = {};

  CalmTouchResult tap(String target) {
    final key = target;
    final now = _clockMs();
    final last = _last[key];
    if (last != null && now - last < windowMs) {
      return CalmTouchResult(
        accepted: false,
        target: key,
        cooldownMs: windowMs - (now - last),
      );
    }
    _last[key] = now;
    return CalmTouchResult(accepted: true, target: key);
  }

  /// Forget the last tap for [target] (or for all targets when null).
  void reset([String? target]) {
    if (target == null) {
      _last.clear();
    } else {
      _last.remove(target);
    }
  }
}

// ---------------------------------------------------------------------------
// Data classes
// ---------------------------------------------------------------------------

/// One medication in the plan (Python med dict: name / at_hour /
/// last_confirmed_day).
class SeniorMedication {
  const SeniorMedication({
    required this.name,
    required this.atHour,
    this.lastConfirmedDay,
  });

  factory SeniorMedication.fromJson(Map<String, dynamic> json) =>
      SeniorMedication(
        name: (json['name'] as String?) ?? '',
        atHour: (json['at_hour'] as num?)?.toInt() ?? 0,
        lastConfirmedDay: json['last_confirmed_day'] as String?,
      );

  final String name;

  /// Hour of day 0..23 at/after which the med becomes due.
  final int atHour;

  /// Day key (see [SeniorModeService.dayKey]) of the last confirmation,
  /// or null when never confirmed.
  final String? lastConfirmedDay;

  SeniorMedication copyWith({
    String? name,
    int? atHour,
    String? lastConfirmedDay,
  }) =>
      SeniorMedication(
        name: name ?? this.name,
        atHour: atHour ?? this.atHour,
        lastConfirmedDay: lastConfirmedDay ?? this.lastConfirmedDay,
      );

  Map<String, Object?> toJson() => {
        'name': name,
        'at_hour': atHour,
        'last_confirmed_day': lastConfirmedDay,
      };
}

/// A med that is due right now and waits for its real confirmation
/// (Python `med_due_now` entry).
class MedDueNow {
  const MedDueNow({required this.name, required this.confirmToken});

  final String name;

  /// Python confirm token: 'med:' + name.
  final String confirmToken;

  /// Spoken announcement (Python `spoken`): the med name + ' time. ' + the
  /// localised `senior.med_confirm` phrase, supplied by the caller so this
  /// service stays i18n-free.
  String spokenText(String medConfirmPhrase) => '$name time. $medConfirmPhrase';
}

/// One tile of the reduced senior home (Python home_tiles entry).
class SeniorHomeTile {
  const SeniorHomeTile({
    required this.tile,
    required this.index,
    required this.fontScale,
  });

  final String tile;
  final int index;

  /// Always 'xl' (Python font_scale).
  final String fontScale;
}

/// Drink reminder outcome (Python drink_check result).
class DrinkCheckResult {
  const DrinkCheckResult({required this.reminder, this.nextInMin, this.spoken});

  final bool reminder;

  /// Minutes until the next reminder when [reminder] is false.
  final int? nextInMin;

  /// Python's hard-coded German spoken line, set when [reminder] is true.
  final String? spoken;
}

// ---------------------------------------------------------------------------
// SeniorModeService (Python SeniorMode)
// ---------------------------------------------------------------------------

class SeniorModeService {
  SeniorModeService({
    SeniorKvRead? read,
    SeniorKvWrite? write,
    SeniorHealthLog? healthLog,
    CalmTouchDebouncer? debouncer,
    List<String>? tiles,
  })  : _read = read,
        _write = write,
        _healthLog = healthLog,
        debouncer = debouncer ?? CalmTouchDebouncer(),
        _tiles = (tiles ?? defaultTiles).take(maxTiles).toList();

  /// update_state key of the persisted medication plan document.
  static const String kvKey = 'senior.meds_v1';

  /// Python drink interval: a reminder fires at >= 120 minutes.
  static const int drinkIntervalMin = 120;

  /// Python MAX_TILES for the reduced home.
  static const int maxTiles = 6;

  /// Python default reduced-home tiles.
  static const List<String> defaultTiles = [
    'mushaf',
    'recipes',
    'reader',
    'briefing',
    'photos_family',
    'call_help',
  ];

  final SeniorKvRead? _read;
  final SeniorKvWrite? _write;
  final SeniorHealthLog? _healthLog;

  /// Tremor protection for the confirm button (Python `debounce`).
  final CalmTouchDebouncer debouncer;

  final List<String> _tiles;
  final List<SeniorMedication> _meds = [];
  bool _loaded = false;

  /// Local calendar day key 'YYYY-MM-DD' used for confirmations.
  static String dayKey(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year.toString().padLeft(4, '0')}-${two(dt.month)}-${two(dt.day)}';
  }

  /// The current medication plan (unmodifiable view).
  List<SeniorMedication> get medications => List.unmodifiable(_meds);

  /// Reduced home: at most [maxTiles] extra-large tiles (Python
  /// home_tiles).
  List<SeniorHomeTile> homeTiles() => [
        for (var i = 0; i < _tiles.length; i++)
          SeniorHomeTile(tile: _tiles[i], index: i, fontScale: 'xl'),
      ];

  /// Debounced touch (Python `touch`).
  CalmTouchResult touch(String target) => debouncer.tap(target);

  // ---------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------

  /// Load the persisted plan from the KV store (no-op without KV wiring).
  Future<void> load() async {
    _meds.clear();
    final read = _read;
    if (read != null) {
      final raw = await read(kvKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map && decoded['meds'] is List) {
            for (final entry in decoded['meds'] as List) {
              if (entry is Map) {
                _meds.add(SeniorMedication.fromJson(
                    entry.cast<String, dynamic>()));
              }
            }
          }
        } on FormatException {
          // A corrupt document must not break the senior screen; the plan
          // simply starts empty and is rewritten on the next change.
          _meds.clear();
        }
      }
    }
    _loaded = true;
  }

  Future<void> _ensureLoaded() async {
    if (!_loaded) await load();
  }

  Future<void> _persist() async {
    final write = _write;
    if (write == null) return;
    await write(
      kvKey,
      jsonEncode({'meds': [for (final med in _meds) med.toJson()]}),
    );
  }

  // ---------------------------------------------------------------------
  // Medication plan + confirm flow
  // ---------------------------------------------------------------------

  /// Add a medication (Python add_medication validation: trimmed name
  /// non-empty and <= 60 chars, hour 0..23; [ArgumentError] otherwise).
  Future<SeniorMedication> addMedication(String name, int atHour) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 60) {
      throw ArgumentError('med name required (max 60)');
    }
    if (atHour < 0 || atHour > 23) {
      throw ArgumentError('at_hour must be int 0..23');
    }
    await _ensureLoaded();
    final med = SeniorMedication(name: trimmed, atHour: atHour);
    _meds.add(med);
    await _persist();
    return med;
  }

  /// Replaces the med named [currentName] (case-insensitive match, like
  /// the confirm flow) with a new name/hour — the plan-edit path the
  /// health screen was missing (a mistyped medication used to be
  /// unfixable without a full reset). Same validation as
  /// [addMedication]; the confirmation state survives a rename.
  /// Returns false for an unknown med.
  Future<bool> updateMedication(
    String currentName, {
    required String newName,
    required int newHour,
  }) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed.length > 60) {
      throw ArgumentError('med name required (max 60)');
    }
    if (newHour < 0 || newHour > 23) {
      throw ArgumentError('at_hour must be int 0..23');
    }
    await _ensureLoaded();
    final needle = currentName.trim().toLowerCase();
    for (var i = 0; i < _meds.length; i++) {
      if (_meds[i].name.toLowerCase() == needle) {
        _meds[i] = _meds[i].copyWith(name: trimmed, atHour: newHour);
        await _persist();
        return true;
      }
    }
    return false;
  }

  /// Removes the med named [name] (case-insensitive) from the plan.
  /// Returns false for an unknown med.
  Future<bool> removeMedication(String name) async {
    await _ensureLoaded();
    final needle = name.trim().toLowerCase();
    final before = _meds.length;
    _meds.removeWhere((med) => med.name.toLowerCase() == needle);
    if (_meds.length == before) return false;
    await _persist();
    return true;
  }

  /// Names of meds due at [nowHour] on [today]: scheduled at/before the
  /// hour and not yet confirmed today.
  List<String> dueMeds({required int nowHour, required String today}) => [
        for (final med in _meds)
          if (med.atHour <= nowHour && med.lastConfirmedDay != today)
            med.name,
      ];

  /// The first due med as a pending-confirm entry, or null (Python
  /// med_due_now). Pure: the caller presents it and speaks
  /// [MedDueNow.spokenText].
  MedDueNow? medDueNow({required int nowHour, required String today}) {
    for (final med in _meds) {
      if (med.atHour <= nowHour && med.lastConfirmedDay != today) {
        return MedDueNow(name: med.name, confirmToken: 'med:${med.name}');
      }
    }
    return null;
  }

  /// REAL confirmation ("Einnahme bestätigen"): marks [today] as the
  /// med's confirmed day (name match is case-insensitive, Python
  /// confirm_med), persists the plan and writes the health-log row via
  /// the injected callback. Returns false for an unknown med.
  Future<bool> confirmMed(String name, {required String today}) async {
    final needle = name.trim().toLowerCase();
    await _ensureLoaded();
    for (var i = 0; i < _meds.length; i++) {
      if (_meds[i].name.toLowerCase() == needle) {
        _meds[i] = _meds[i].copyWith(lastConfirmedDay: today);
        await _persist();
        final log = _healthLog;
        if (log != null) {
          await log(logType: 'medication', note: _meds[i].name);
        }
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------
  // Drink reminder
  // ---------------------------------------------------------------------

  /// Python drink_check: a reminder at >= [drinkIntervalMin] minutes
  /// since the last drink; a null/0 input counts as a full interval
  /// (Python `minutes_since_last or interval`), i.e. reminder due.
  DrinkCheckResult drinkCheck(int? minutesSinceLast) {
    final mins = (minutesSinceLast == null || minutesSinceLast == 0)
        ? drinkIntervalMin
        : minutesSinceLast;
    if (mins >= drinkIntervalMin) {
      return const DrinkCheckResult(
        reminder: true,
        spoken: 'Zeit zu trinken. Ein Glas Wasser.',
      );
    }
    return DrinkCheckResult(
      reminder: false,
      nextInMin: drinkIntervalMin - mins,
    );
  }

  /// Minutes between [now] and the most recent drink time, or null when
  /// there is none. The health screen feeds this from the 'water'
  /// health_logs entries (log_type 'water' already exists in
  /// HealthService.logTypes / the Python LOG_TYPES).
  static int? minutesSinceLastDrink(Iterable<DateTime> drinkTimes, DateTime now) {
    DateTime? latest;
    for (final time in drinkTimes) {
      if (latest == null || time.isAfter(latest)) latest = time;
    }
    if (latest == null) return null;
    final diff = now.difference(latest).inMinutes;
    return diff < 0 ? 0 : diff;
  }
}
