/// Device-independent emergency helpers ported from
/// `modules/travel_emergency.py` and `core/emergency_trigger.py`
/// (Python references, read-only).
///
/// The app already has the emergency card itself (app DB table
/// `emergency_card`, see EmergencyScreen) and a single-tap trigger.
/// What this file adds from the Python side:
///  * the guest-mode module allowlist (`GUEST_MODULES`),
///  * the lockscreen summary line (`EmergencyCard._lockscreen_summary`),
///  * the multi-press threshold validation (`clamp_min_presses`) and the
///    pure press-sequence counter (`EmergencyPressCounter`) behind
///    `EmergencyTrigger.press` — without hardware/network hooks.
library;

/// Python: GUEST_MODULES in travel_emergency.py — modules a guest session
/// may access; everything personal stays hidden. 'adhkar' is an app-side
/// addition of the same read-only class as 'mushaf' (supplications from
/// the same content pack, no user data); the Python constant predates
/// the Adhkar screen.
///
/// Change-set 9 cleanup (audit finding ⑮): every entry must resolve to
/// a module the app actually has — a test enforces this. 'calculator'
/// now resolves to the real calculator module (`quick_notes_calc`).
/// 'travel' is REMOVED: the Python travel module (IANA zone switching +
/// travel context) has no app counterpart, so the entry was a dead
/// promise; the offline currency converter that guests used under it
/// lives in 'calculator'.
const Set<String> guestModules = {
  'mushaf',
  'adhkar',
  'recipes',
  'reader',
  'prayer_times',
  'calculator',
  'emergency',
};

/// Python: `GuestSession.can_access` (case-insensitive allowlist check).
bool guestCanAccess(String module) => guestModules.contains(module.toLowerCase());

/// Python: `EmergencyCard._lockscreen_summary` — "blood | Allergien: a, b"
/// built from at most the first three allergies; a fixed fallback line
/// when nothing is set. [emptyFallback] lets the UI pass its localized
/// "no data" string; Python hard-codes the German fallback.
String lockscreenSummary({
  String? bloodGroup,
  List<String> allergies = const [],
  String allergyLabel = 'Allergien',
  String emptyFallback = 'Keine Angaben',
}) {
  final parts = <String>[];
  final blood = bloodGroup?.trim() ?? '';
  if (blood.isNotEmpty) parts.add(blood);
  if (allergies.isNotEmpty) {
    parts.add('$allergyLabel: ${allergies.take(3).join(', ')}');
  }
  return parts.isEmpty ? emptyFallback : parts.join(' | ');
}

/// Splits a free-text allergy field (as stored on the app emergency card)
/// into individual entries for [lockscreenSummary].
List<String> splitAllergyText(String? text) {
  if (text == null) return const [];
  return text
      .split(RegExp(r'[,;\n]'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
}

// --- multi-press trigger (core/emergency_trigger.py) ----------------------

/// Python: MIN_PRESSES_MIN / MIN_PRESSES_MAX — the configurable focus
/// range for the multi-press emergency trigger.
const int emergencyMinPressesMin = 6;
const int emergencyMinPressesMax = 10;
const int emergencyMinPressesDefault = 8;

/// Python: EMERGENCY_WINDOW_S / INTERVAL_MAX_S / INTERVAL_EPS_S.
const double emergencyWindowSeconds = 6.0;
const double emergencyIntervalMaxSeconds = 1.2;
const double emergencyIntervalEpsSeconds = 0.01;

/// Python `clamp_min_presses`: validates 6..10, throws [ArgumentError]
/// (Python: ValueError) outside the band.
int clampMinPresses(int value) {
  if (value < emergencyMinPressesMin || value > emergencyMinPressesMax) {
    throw ArgumentError.value(
      value,
      'min_presses',
      'min_presses must be within $emergencyMinPressesMin..$emergencyMinPressesMax',
    );
  }
  return value;
}

/// Result of feeding one press into [EmergencyPressCounter].
class EmergencyPressResult {
  const EmergencyPressResult({
    required this.count,
    required this.minPresses,
    required this.triggered,
    this.expired = false,
    this.resetReason,
  });

  final int count;
  final int minPresses;
  final bool triggered;

  /// True when this press started a NEW sequence because the previous
  /// one had expired (Python press result: `expired`).
  final bool expired;
  final String? resetReason;

  String get progress => '$count / $minPresses';
}

/// Pure multi-press sequence counter behind Python `EmergencyTrigger`:
/// a press sequence expires when the gap since the last press exceeds
/// [intervalMaxSeconds] (+ epsilon) or the total window since the first
/// press exceeds the effective window
/// `max(window, interval * (minPresses - 1) + 0.05)`. Reaching
/// [minPresses] triggers exactly once and clears the sequence.
class EmergencyPressCounter {
  EmergencyPressCounter({
    int minPresses = emergencyMinPressesDefault,
    this.windowSeconds = emergencyWindowSeconds,
    this.intervalMaxSeconds = emergencyIntervalMaxSeconds,
  }) : minPresses = clampMinPresses(minPresses);

  final int minPresses;
  final double windowSeconds;
  final double intervalMaxSeconds;
  final List<double> _pressTimes = [];

  double get effectiveWindowSeconds {
    final byInterval = intervalMaxSeconds * (minPresses - 1) + 0.05;
    return windowSeconds > byInterval ? windowSeconds : byInterval;
  }

  int get pressed => _pressTimes.length;

  String? _expiryReason(double now) {
    if (_pressTimes.isEmpty) return null;
    if (now - _pressTimes.last >
        intervalMaxSeconds + emergencyIntervalEpsSeconds) {
      return 'interval_gap';
    }
    if (now - _pressTimes.first > effectiveWindowSeconds) {
      return 'window_expired';
    }
    return null;
  }

  /// Feeds one press at monotonic time [nowSeconds] (Python: `press`).
  EmergencyPressResult press(double nowSeconds) {
    final reason = _expiryReason(nowSeconds);
    var expired = false;
    if (reason != null) {
      _pressTimes.clear();
      expired = true;
    }
    _pressTimes.add(nowSeconds);
    final count = _pressTimes.length;
    if (count >= minPresses) {
      _pressTimes.clear();
      return EmergencyPressResult(
        count: count,
        minPresses: minPresses,
        triggered: true,
        expired: expired,
        resetReason: reason,
      );
    }
    return EmergencyPressResult(
      count: count,
      minPresses: minPresses,
      triggered: false,
      expired: expired,
      resetReason: reason,
    );
  }

  /// Python `reset`: clears the counter, returns the dropped press count.
  int reset() {
    final count = _pressTimes.length;
    _pressTimes.clear();
    return count;
  }
}
