/// Guest session controller — the app-shell session lock behind the
/// guest mode of `modules/travel_emergency.py` (Python reference,
/// read-only; `GuestSession` + `GUEST_MODULES`).
///
/// LOCK FORM (exact): an **app-shell session lock** — a persisted,
/// PIN-gated guest session inside the app. While active, navigation in
/// the app shell is restricted to the guest allowlist ([guestModules] /
/// [guestCanAccess] in emergency_info.dart); personal modules (diary,
/// notes, settings, ...) cannot be opened from the UI. It is NOT an
/// Android system/device lock and does not interact with the OS lock
/// screen. The active flag persists in the `update_state` KV store, so a
/// restart during guest mode comes back locked ([restore] is called from
/// `AppServices.bootstrap`).
///
/// Exit PIN: salted SHA-256 mirroring the Python kids-PIN scheme
/// (kids_mode.py: `secrets.token_hex(8)` salt, `sha256(salt + pin)`),
/// stored in KV as 'salt:sha256hex(salt+pin)' under
/// [GuestSessionController.exitPinKey]. Verification compares the full
/// digest with constant work. The guest exit is deliberately independent
/// of PanicStop: leaving guest mode works regardless of panic state.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'emergency_info.dart';

/// KV read function (AppDatabase.getUpdateState shape).
typedef GuestKvRead = Future<String?> Function(String key);

/// KV write function (AppDatabase.setUpdateState shape).
typedef GuestKvWrite = Future<void> Function(String key, String value);

class GuestSessionController extends ChangeNotifier {
  GuestSessionController({
    required GuestKvRead read,
    required GuestKvWrite write,
    Random? random,
  })  : _read = read,
        _write = write,
        _random = random ?? Random.secure();

  /// update_state key of the persisted active flag ('1' / '0').
  static const String activeKey = 'guest.active';

  /// update_state key of the salted exit-PIN record.
  static const String exitPinKey = 'guest.exit_pin';

  static final RegExp _pinPattern = RegExp(r'^\d{4,6}$');

  final GuestKvRead _read;
  final GuestKvWrite _write;
  final Random _random;

  bool _active = false;

  /// True while the guest session lock is engaged.
  bool get isActive => _active;

  /// Re-read the persisted active flag (bootstrap / restart recovery:
  /// a restart during guest mode stays locked).
  Future<void> restore() async {
    final was = _active;
    _active = (await _read(activeKey)) == '1';
    if (_active != was) notifyListeners();
  }

  /// True when an exit PIN has been set.
  Future<bool> hasExitPin() async {
    final stored = await _read(exitPinKey);
    return stored != null && stored.contains(':');
  }

  /// Set (or replace) the exit PIN. [pin] must be 4–6 digits
  /// ([ArgumentError] otherwise). Stored salted:
  /// 'salt:sha256hex(salt+pin)' with a 16-hex-char random salt
  /// (Python kids-PIN scheme: token_hex(8) + sha256(salt+pin)).
  Future<void> setExitPin(String pin) async {
    if (!_pinPattern.hasMatch(pin)) {
      throw ArgumentError('exit PIN must be 4-6 digits');
    }
    final salt = _randomHex(16);
    final digest = sha256.convert(utf8.encode('$salt$pin')).toString();
    await _write(exitPinKey, '$salt:$digest');
  }

  /// Engage the guest session lock. Requires an exit PIN to exist —
  /// throws [StateError] when none is set (the UI must set one first),
  /// so a guest can never be locked in without a way out.
  Future<void> enter() async {
    if (!await hasExitPin()) {
      throw StateError('guest mode requires an exit PIN - set one first');
    }
    _active = true;
    await _write(activeKey, '1');
    notifyListeners();
  }

  /// Try to leave guest mode with [pin]. On success the lock is released
  /// and persisted; on a wrong PIN the session stays active and false is
  /// returned. Digest comparison runs with constant work.
  Future<bool> exit(String pin) async {
    final stored = await _read(exitPinKey);
    if (stored == null) return false;
    final sep = stored.indexOf(':');
    if (sep < 0) return false;
    final salt = stored.substring(0, sep);
    final expected = stored.substring(sep + 1);
    final candidate = sha256.convert(utf8.encode('$salt$pin')).toString();
    if (!_constantTimeEquals(candidate, expected)) return false;
    _active = false;
    await _write(activeKey, '0');
    notifyListeners();
    return true;
  }

  /// Navigation gate for the app shell: everything is accessible while
  /// no guest session is active; while active, only the guest allowlist
  /// ([guestCanAccess]) passes.
  bool canAccess(String moduleId) => !_active || guestCanAccess(moduleId);

  /// Constant-work string equality (no early exit on the first mismatch;
  /// length difference is folded into the accumulator).
  static bool _constantTimeEquals(String a, String b) {
    var diff = a.length ^ b.length;
    final n = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      final ca = i < a.length ? a.codeUnitAt(i) : 0;
      final cb = i < b.length ? b.codeUnitAt(i) : 0;
      diff |= ca ^ cb;
    }
    return diff == 0;
  }

  String _randomHex(int length) {
    const chars = '0123456789abcdef';
    return List.generate(
      length,
      (_) => chars[_random.nextInt(chars.length)],
    ).join();
  }
}
