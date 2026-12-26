import 'package:flutter/services.dart';

/// Storage for the optional GitHub token used for private release downloads.
///
/// The token must never be written to the SQLite settings table. On Android
/// [SecureTokenStore] keeps it in the Android Keystore-protected store
/// (`com.fouaadai.liveflow/secure_storage`); tests inject [MemoryTokenStore].
abstract class TokenStore {
  Future<String> read();
  Future<void> write(String token);
  Future<void> clear();

  /// Whether the backing store is hardware-backed / encrypted.
  bool get isSecure;
}

class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([this._token = '']);

  String _token;

  @override
  bool get isSecure => false;

  @override
  Future<String> read() async => _token;

  @override
  Future<void> write(String token) async {
    _token = token;
  }

  @override
  Future<void> clear() async {
    _token = '';
  }
}

/// Android Keystore backed token store. The Kotlin side encrypts the token
/// with an AES/GCM key generated in the Android Keystore and only persists
/// ciphertext in shared preferences.
class SecureTokenStore implements TokenStore {
  SecureTokenStore({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.fouaadai.liveflow/secure_storage');

  final MethodChannel _channel;
  bool _platformAvailable = false;
  String _memoryFallback = '';

  /// True once the Android Keystore channel answered successfully.
  @override
  bool get isSecure => _platformAvailable;

  @override
  Future<String> read() async {
    try {
      final value = await _channel.invokeMethod<String>('readToken');
      _platformAvailable = true;
      return value ?? _memoryFallback;
    } on MissingPluginException {
      return _memoryFallback;
    } on PlatformException {
      return _memoryFallback;
    }
  }

  @override
  Future<void> write(String token) async {
    _memoryFallback = token;
    try {
      await _channel.invokeMethod<void>('writeToken', {'token': token});
      _platformAvailable = true;
    } on MissingPluginException {
      // Tests / non-Android: keep the value in memory for this session only.
    } on PlatformException {
      // Keystore failure: never fall back to SQLite; keep in memory only.
    }
  }

  @override
  Future<void> clear() async {
    _memoryFallback = '';
    try {
      await _channel.invokeMethod<void>('clearToken');
    } on MissingPluginException {
      // ignore
    } on PlatformException {
      // ignore
    }
  }
}
