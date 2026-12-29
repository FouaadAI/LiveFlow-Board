import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class DeviceSpecs {
  const DeviceSpecs({
    required this.totalRamMb,
    required this.availableRamMb,
    required this.freeStorageMb,
    required this.totalStorageMb,
    this.batteryPercent = 100,
    this.isCharging = false,
    this.thermalStatus = 0,
    this.isLowRamDevice = false,
    this.platform = 'unknown',
    this.model = 'unknown',
    this.osVersion = 'unknown',
  });

  final double totalRamMb;
  final double availableRamMb;
  final double freeStorageMb;
  final double totalStorageMb;
  final double batteryPercent;
  final bool isCharging;
  final int thermalStatus;
  final bool isLowRamDevice;
  final String platform;
  final String model;
  final String osVersion;

  factory DeviceSpecs.fallback() => const DeviceSpecs(
        totalRamMb: 4096,
        availableRamMb: 1800,
        freeStorageMb: 8192,
        totalStorageMb: 32768,
        platform: 'fallback',
        model: 'unknown',
      );

  factory DeviceSpecs.fromMap(Map<Object?, Object?> map) {
    double mb(Object? bytes) => ((bytes as num?)?.toDouble() ?? 0) / (1024 * 1024);
    return DeviceSpecs(
      totalRamMb: mb(map['totalRamBytes']),
      availableRamMb: mb(map['availableRamBytes']),
      freeStorageMb: mb(map['freeStorageBytes']),
      totalStorageMb: mb(map['totalStorageBytes']),
      batteryPercent: (map['batteryPercent'] as num?)?.toDouble() ?? 100,
      isCharging: map['isCharging'] == true,
      thermalStatus: (map['thermalStatus'] as num?)?.toInt() ?? 0,
      isLowRamDevice: map['isLowRamDevice'] == true,
      platform: (map['platform'] as String?) ?? 'android',
      model: (map['model'] as String?) ?? 'unknown',
      osVersion: (map['osVersion'] as String?) ?? 'unknown',
    );
  }

  DeviceSpecs copyWith({
    double? totalRamMb,
    double? availableRamMb,
    double? freeStorageMb,
    double? totalStorageMb,
    double? batteryPercent,
    bool? isCharging,
    int? thermalStatus,
    bool? isLowRamDevice,
    String? platform,
    String? model,
    String? osVersion,
  }) {
    return DeviceSpecs(
      totalRamMb: totalRamMb ?? this.totalRamMb,
      availableRamMb: availableRamMb ?? this.availableRamMb,
      freeStorageMb: freeStorageMb ?? this.freeStorageMb,
      totalStorageMb: totalStorageMb ?? this.totalStorageMb,
      batteryPercent: batteryPercent ?? this.batteryPercent,
      isCharging: isCharging ?? this.isCharging,
      thermalStatus: thermalStatus ?? this.thermalStatus,
      isLowRamDevice: isLowRamDevice ?? this.isLowRamDevice,
      platform: platform ?? this.platform,
      model: model ?? this.model,
      osVersion: osVersion ?? this.osVersion,
    );
  }

  String get thermalLabel => switch (thermalStatus) {
        0 => 'none',
        1 => 'light',
        2 => 'moderate',
        3 => 'severe',
        4 => 'critical',
        5 => 'emergency',
        6 => 'shutdown',
        _ => 'unknown',
      };
}

abstract class DeviceProbe {
  Future<DeviceSpecs> read();
}

/// Android MethodChannel probe. Falls back to [DeviceSpecs.fallback] on
/// desktop/tests or when the native side is unavailable.
class MethodChannelDeviceProbe implements DeviceProbe {
  MethodChannelDeviceProbe({
    MethodChannel? channel,
    DeviceSpecs? fallback,
  })  : _channel = channel ?? const MethodChannel('com.fouaadai.liveflow/device'),
        _fallback = fallback ?? DeviceSpecs.fallback();

  final MethodChannel _channel;
  final DeviceSpecs _fallback;

  @override
  Future<DeviceSpecs> read() async {
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>('getDeviceSpecs');
      if (result == null) return _fallback;
      final specs = DeviceSpecs.fromMap(result);
      if (specs.totalRamMb <= 0) return _fallback;
      return specs;
    } on MissingPluginException {
      return _fallback;
    } on PlatformException {
      return _fallback;
    } catch (_) {
      return _fallback;
    }
  }
}

class FakeDeviceProbe implements DeviceProbe {
  FakeDeviceProbe(this.specs);

  DeviceSpecs specs;

  @override
  Future<DeviceSpecs> read() async => specs;
}

/// Opens the system dialer with a number prefilled (final screen
/// audit A7). The native side fires an ACTION_DIAL intent — the
/// system dialer shows the number and the USER presses call; the app
/// itself never places a call and holds no CALL_PHONE permission.
abstract class PhoneDialer {
  /// Returns true when a dialer was opened, false when the platform
  /// could not (no telephony app, channel failure) so the caller can
  /// say so honestly instead of pretending a call started.
  Future<bool> dial(String number);
}

class MethodChannelPhoneDialer implements PhoneDialer {
  MethodChannelPhoneDialer({MethodChannel? channel})
      : _channel =
            channel ?? const MethodChannel('com.fouaadai.liveflow/device');

  final MethodChannel _channel;

  @override
  Future<bool> dial(String number) async {
    final trimmed = number.trim();
    if (trimmed.isEmpty) return false;
    try {
      final ok =
          await _channel.invokeMethod<bool>('dial', {'number': trimmed});
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

class FakePhoneDialer implements PhoneDialer {
  FakePhoneDialer({this.result = true});

  bool result;
  final List<String> dialed = [];

  @override
  Future<bool> dial(String number) async {
    dialed.add(number);
    return result;
  }
}
