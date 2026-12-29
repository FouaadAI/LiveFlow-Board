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
class KidsLockController extends ChangeNotifier {
  KidsLockController({required this.read, required this.write});

  final GuestKvRead read;
  final GuestKvWrite write;

  static const String _pinKey = 'kids_lock_pin_v1';

  String? _pinHash;
  bool _locked = false;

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
    await write(_pinKey, '');
    notifyListeners();
  }

  /// Engages the lock (requires a PIN — engaging without one would
  /// lock the parent out too).
  void engage() {
    if (!hasPin || _locked) return;
    _locked = true;
    notifyListeners();
  }

  /// Tries to disengage with [pin]; returns true on success.
  bool tryUnlock(String pin) {
    if (!_locked) return true;
    if (_pinHash == null) {
      _locked = false;
      notifyListeners();
      return true;
    }
    final parts = _pinHash!.split(':');
    if (parts.length != 2) return false;
    if (_hash(parts[0], pin) != parts[1]) return false;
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
