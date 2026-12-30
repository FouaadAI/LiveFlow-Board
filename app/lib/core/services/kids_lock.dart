import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'guest_session.dart' show GuestKvRead, GuestKvWrite;

/// Parent lock for the kids area (final screen audit A9): until now a
/// child could leave the kids screens with the plain back button —
/// there was no gate at all. The lock follows the guest session's PIN
/// pattern exactly: a salted SHA-256 hash in the `update_state` KV
/// store, never the PIN itself.
///
/// Model: a parent sets a PIN once and engages the lock while handing
/// the device over. While [locked] is true the kids screen intercepts
/// leaving (PopScope); exiting requires the PIN. The lock state is a
/// session flag (in memory), the PIN hash persists.
///
/// PIN management (Phase 4): the PIN has its OWN management here —
/// separate from the guest session's PIN (different KV key, different
/// lifecycle). Changing or removing it requires the CURRENT PIN
/// ([changePin] / [removePin] verify first), and [tryUnlock] is
/// throttled: after [maxFailedAttempts] wrong entries the lock
/// refuses ALL attempts (even the right PIN) for [lockoutDuration] —
/// the dialog shows the remaining time instead of silently failing.
class KidsLockController extends ChangeNotifier {
  KidsLockController({
    required this.read,
    required this.write,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final GuestKvRead read;
  final GuestKvWrite write;
  final DateTime Function() _clock;

  static const String _pinKey = 'kids_lock_pin_v1';

  /// Wrong unlock attempts that trigger the throttle.
  static const int maxFailedAttempts = 5;

  /// How long the throttle refuses unlock attempts.
  static const Duration lockoutDuration = Duration(seconds: 30);

  String? _pinHash;
  bool _locked = false;
  int _failedAttempts = 0;
  DateTime? _lockoutUntil;

  /// Whether a parent PIN exists at all.
  bool get hasPin => _pinHash != null;

  /// Whether the lock is currently engaged.
  bool get locked => _locked;

  /// Loads the persisted PIN hash (call once at startup / screen open).
  Future<void> restore() async {
    final stored = await read(_pinKey);
    _pinHash = (stored == null || stored.isEmpty) ? null : stored;
    notifyListeners();
  }

  /// Sets (or replaces) the parent PIN. 4–6 digits, like the guest PIN.
  Future<void> setPin(String pin) async {
    if (!_validPin(pin)) {
      throw ArgumentError('kids lock PIN must be 4-6 digits');
    }
    final salt = _newSalt();
    _pinHash = '$salt:${_hash(salt, pin)}';
    await write(_pinKey, _pinHash!);
    notifyListeners();
  }

  /// Removes the PIN and disengages the lock (the KV store has no
  /// delete — an empty value means "no PIN", like the guest session).
  Future<void> clearPin() async {
    _pinHash = null;
    _locked = false;
    _failedAttempts = 0;
    _lockoutUntil = null;
    await write(_pinKey, '');
    notifyListeners();
  }

  /// True while the throttle refuses unlock attempts.
  bool get isThrottled {
    final until = _lockoutUntil;
    return until != null && _clock().isBefore(until);
  }

  /// Remaining throttle time (zero when not throttled).
  Duration get lockoutRemaining {
    final until = _lockoutUntil;
    if (until == null) return Duration.zero;
    final remaining = until.difference(_clock());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Checks [pin] against the stored hash without touching the lock
  /// state (the management flows verify before they change anything).
  bool verifyPin(String pin) {
    final stored = _pinHash;
    if (stored == null) return false;
    final parts = stored.split(':');
    if (parts.length != 2) return false;
    return _hash(parts[0], pin) == parts[1];
  }

  /// Changes the PIN after verifying the current one; false (and no
  /// change) when the current PIN is wrong. An invalid NEW PIN throws
  /// like [setPin].
  Future<bool> changePin({
    required String currentPin,
    required String newPin,
  }) async {
    if (!verifyPin(currentPin)) return false;
    await setPin(newPin);
    return true;
  }

  /// Removes the PIN after verifying it; false (and no change) when
  /// the PIN is wrong.
  Future<bool> removePin(String currentPin) async {
    if (!verifyPin(currentPin)) return false;
    await clearPin();
    return true;
  }

  /// Engages the lock (requires a PIN — engaging without one would
  /// lock the parent out too).
  void engage() {
    if (!hasPin || _locked) return;
    _locked = true;
    notifyListeners();
  }

  /// Tries to disengage with [pin]; returns true on success. Wrong
  /// attempts count towards the throttle (see the class doc): while
  /// throttled, even the correct PIN is refused until the lockout
  /// expires.
  bool tryUnlock(String pin) {
    if (!_locked) return true;
    if (_pinHash == null) {
      _locked = false;
      notifyListeners();
      return true;
    }
    if (isThrottled) return false;
    if (!verifyPin(pin)) {
      _failedAttempts += 1;
      if (_failedAttempts >= maxFailedAttempts) {
        _lockoutUntil = _clock().add(lockoutDuration);
        _failedAttempts = 0;
      }
      notifyListeners();
      return false;
    }
    _failedAttempts = 0;
    _lockoutUntil = null;
    _locked = false;
    notifyListeners();
    return true;
  }

  static bool _validPin(String pin) =>
      pin.length >= 4 &&
      pin.length <= 6 &&
      pin.codeUnits.every((unit) => unit >= 0x30 && unit <= 0x39);

  static String _hash(String salt, String pin) =>
      sha256.convert(utf8.encode('$salt$pin')).toString();

  static String _newSalt() {
    final random = Random.secure();
    return base64UrlEncode(
      List<int>.generate(12, (_) => random.nextInt(256)),
    );
  }
}
