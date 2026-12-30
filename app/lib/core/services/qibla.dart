/// Qibla compass (Phase 4 supplement): the direction of the Kaaba
/// from the user's position, computed fully offline, with an honest
/// live/static/empty state model.
///
/// * The bearing and distance are a pure Great-Circle calculation
///   (initial bearing + haversine) against the Kaaba coordinates —
///   no network, no library, golden-tested.
/// * The live needle is fed by the platform compass (Android
///   TYPE_ROTATION_VECTOR) behind [CompassPort]; the native side
///   reports the magnetic heading, the true heading (declination from
///   `GeomagneticField` when coordinates were passed in) and the
///   sensor accuracy, so magnetic disturbance is VISIBLE, never
///   smoothed away.
/// * Honesty rules (binding): no sensor or no usable heading → NO
///   faked live needle; the screen falls back to the static bearing
///   for the saved coordinates and says so in text and speech. Only
///   the app-default Berlin preset available (the user never set a
///   place) → an honest empty state, because presenting the preset's
///   Qibla as the user's own would be a lie.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';

/// The Kaaba (Qibla target), degrees.
const double kaabaLatitude = 21.4225;
const double kaabaLongitude = 39.8262;

/// Bearing + distance from a position to the Kaaba.
class QiblaDirection {
  const QiblaDirection({required this.bearingDeg, required this.distanceKm});

  /// Initial Great-Circle bearing, degrees clockwise from true north,
  /// normalized to 0..360.
  final double bearingDeg;

  /// Great-Circle distance in kilometres (Earth radius 6371 km).
  final double distanceKm;
}

/// Pure Great-Circle Qibla calculation (offline, no dependencies).
abstract final class QiblaCalculator {
  static double _rad(double deg) => deg * math.pi / 180.0;

  static QiblaDirection compute(double latitude, double longitude) {
    final lat1 = _rad(latitude);
    final lat2 = _rad(kaabaLatitude);
    final dLon = _rad(kaabaLongitude - longitude);
    final x = math.sin(dLon);
    final y = math.cos(lat1) * math.tan(lat2) - math.sin(lat1) * math.cos(dLon);
    var bearing = math.atan2(x, y) * 180.0 / math.pi;
    bearing = (bearing + 360.0) % 360.0;
    final dLat = lat2 - lat1;
    final a = math.pow(math.sin(dLat / 2), 2) +
        math.cos(lat1) * math.cos(lat2) * math.pow(math.sin(dLon / 2), 2);
    final distanceKm = 2 * 6371.0 * math.asin(math.min(1.0, math.sqrt(a)));
    // Standing at the Kaaba itself the bearing is undefined; the
    // formula degenerates to 0 — the distance (0) is the honest part.
    return QiblaDirection(bearingDeg: bearing, distanceKm: distanceKm);
  }
}

/// Where the coordinates behind a Qibla display came from.
enum QiblaCoordinateSource {
  /// A device location fix (see [LocationFix.age]).
  gps,

  /// Coordinates the user saved in the prayer-time settings.
  saved,

  /// Only the app-default Berlin preset — NOT the user's place.
  preset,
}

/// One device location fix from the platform.
class LocationFix {
  const LocationFix({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.at,
  });

  final double latitude;
  final double longitude;

  /// Horizontal accuracy in metres (null when the platform gave none).
  final double? accuracyMeters;

  /// When the fix was recorded by the platform (may be old — the UI
  /// shows the age instead of pretending the fix is fresh).
  final DateTime at;

  Duration age(DateTime now) => now.difference(at);
}

/// Sensor accuracy as the platform reports it (Android
/// SensorManager SENSOR_STATUS_*), mapped to words the UI can show.
enum CompassAccuracy { unreliable, low, medium, high, unknown }

/// One compass heading event from the platform.
class CompassReading {
  const CompassReading({
    required this.headingDeg,
    required this.trueNorth,
    required this.accuracy,
    required this.at,
  });

  /// Heading in degrees clockwise from north (magnetic north, or true
  /// north when [trueNorth] is set).
  final double headingDeg;

  /// True when [headingDeg] was corrected by the magnetic declination
  /// for the coordinates the listener passed in.
  final bool trueNorth;

  final CompassAccuracy accuracy;

  final DateTime at;

  /// Magnetic disturbance is likely: the platform itself distrusts
  /// the reading (unreliable/low accuracy). The UI shows the
  /// calibration notice in this state.
  bool get disturbed =>
      accuracy == CompassAccuracy.unreliable ||
      accuracy == CompassAccuracy.low;
}

/// Port over the platform location + compass (the native bridge in
/// MainActivity). Every method degrades honestly: absence is reported
/// as data (null / false / an error on the stream), never faked.
abstract class CompassPort {
  /// Whether the device has a rotation-vector compass sensor at all.
  Future<bool> compassAvailable();

  /// Whether the location permission is currently granted.
  Future<bool> hasLocationPermission();

  /// Ask for the location permission; true when granted afterwards.
  Future<bool> requestLocationPermission();

  /// The freshest last-known location fix, or null when no fix exists
  /// (no permission, location off, never located). Never blocks
  /// waiting for a satellite fix — the age travels with the fix.
  Future<LocationFix?> lastKnownFix();

  /// Live heading stream. [latitude]/[longitude] (the coordinates the
  /// Qibla is computed for) let the native side correct the heading
  /// to true north; without them the heading stays magnetic and says
  /// so ([CompassReading.trueNorth] false).
  Stream<CompassReading> headings({double? latitude, double? longitude});
}

/// MethodChannel implementation of [CompassPort] over the existing
/// device channel plus the dedicated compass EventChannel.
class MethodChannelCompassPort implements CompassPort {
  MethodChannelCompassPort({
    MethodChannel? deviceChannel,
    EventChannel? compassChannel,
  })  : _device = deviceChannel ??
            const MethodChannel('com.fouaadai.liveflow/device'),
        _compass = compassChannel ??
            const EventChannel('com.fouaadai.liveflow/compass');

  final MethodChannel _device;
  final EventChannel _compass;

  @override
  Future<bool> compassAvailable() async {
    try {
      return await _device.invokeMethod<bool>('compassAvailable') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> hasLocationPermission() async {
    try {
      return await _device.invokeMethod<bool>('hasLocationPermission') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> requestLocationPermission() async {
    try {
      return await _device.invokeMethod<bool>('requestLocationPermission') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<LocationFix?> lastKnownFix() async {
    final Map<dynamic, dynamic>? raw;
    try {
      raw = await _device.invokeMethod<Map<dynamic, dynamic>>('getLocationFix');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
    if (raw == null) return null;
    final lat = (raw['latitude'] as num?)?.toDouble();
    final lon = (raw['longitude'] as num?)?.toDouble();
    final timeMs = (raw['timeMs'] as num?)?.toInt();
    if (lat == null || lon == null || timeMs == null) return null;
    return LocationFix(
      latitude: lat,
      longitude: lon,
      accuracyMeters: (raw['accuracyMeters'] as num?)?.toDouble(),
      at: DateTime.fromMillisecondsSinceEpoch(timeMs),
    );
  }

  @override
  Stream<CompassReading> headings({double? latitude, double? longitude}) {
    return _compass
        .receiveBroadcastStream(<String, Object?>{
          'latitude': latitude,
          'longitude': longitude,
        })
        .map((event) {
          final map = event as Map<dynamic, dynamic>;
          return CompassReading(
            headingDeg: (map['headingDeg'] as num?)?.toDouble() ?? 0,
            trueNorth: map['trueNorth'] as bool? ?? false,
            accuracy: _accuracyOf(map['accuracy'] as String?),
            at: DateTime.now(),
          );
        });
  }

  static CompassAccuracy _accuracyOf(String? raw) => switch (raw) {
        'unreliable' => CompassAccuracy.unreliable,
        'low' => CompassAccuracy.low,
        'medium' => CompassAccuracy.medium,
        'high' => CompassAccuracy.high,
        _ => CompassAccuracy.unknown,
      };
}
