import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/db/content_repository.dart';
import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/app_services.dart';
import '../../core/services/prayer_service.dart';
import '../../core/services/qibla.dart';
import '../common/widgets.dart';

/// Qibla compass (Phase 4 supplement) — a sub-screen of the prayer
/// area. The bearing is computed offline (Great-Circle) from the best
/// coordinates the app honestly has:
///
/// 1. a device location fix (permission granted) → live needle when a
///    compass sensor exists, with the fix's age shown;
/// 2. otherwise the coordinates saved in the prayer-time settings →
///    live needle when a sensor exists, static guide value when not —
///    labelled as saved-coordinate based either way;
/// 3. only the app-default Berlin preset → an honest empty state with
///    CTAs (allow location / open the prayer settings). The preset's
///    direction is NEVER presented as the user's own.
///
/// Magnetic disturbance (sensor accuracy low/unreliable) shows the
/// calibration notice; a magnetic (not true-north) heading is labelled
/// as such. The state sentence is announced through the shared
/// BlindAnnouncer and can be re-read aloud with the speaker button —
/// always in the current app language.
class QiblaScreen extends StatefulWidget {
  const QiblaScreen({super.key});

  @override
  State<QiblaScreen> createState() => _QiblaScreenState();
}

enum _QiblaPhase { loading, empty, staticGuide, live }

class _QiblaScreenState extends State<QiblaScreen> {
  static const String _settingsKey = 'prayer.settings';

  _QiblaPhase _phase = _QiblaPhase.loading;
  QiblaDirection? _qibla;
  QiblaCoordinateSource _source = QiblaCoordinateSource.preset;
  LocationFix? _fix;
  CompassReading? _reading;
  StreamSubscription<CompassReading>? _subscription;
  bool _announced = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final services = AppScope.of(context);
    final port = services.compass;

    // Resolve the saved coordinates exactly like the prayer screen:
    // user JSON > content DB > Berlin preset.
    PrayerSettingsSnapshot? content;
    try {
      content = await services.content.getPrayerSettings();
    } catch (_) {
      content = null;
    }
    UserPrayerSettings? user;
    try {
      user = UserPrayerSettings.tryParse(
        await services.db.getUpdateState(_settingsKey),
      );
    } catch (_) {
      user = null;
    }
    final effective = EffectivePrayerSettings.resolve(content: content, user: user);
    final hasSaved = (user?.latitude != null && user?.longitude != null) ||
        (content?.latitude != null && content?.longitude != null);

    double? lat;
    double? lon;
    var source = QiblaCoordinateSource.preset;
    LocationFix? fix;
    if (await port.hasLocationPermission()) {
      fix = await port.lastKnownFix();
      if (fix != null) {
        lat = fix.latitude;
        lon = fix.longitude;
        source = QiblaCoordinateSource.gps;
      }
    }
    if (lat == null && hasSaved) {
      lat = effective.latitude;
      lon = effective.longitude;
      source = QiblaCoordinateSource.saved;
    }
    if (!mounted) return;
    if (lat == null || lon == null) {
      setState(() => _phase = _QiblaPhase.empty);
      _announce(services);
      return;
    }
    final qibla = QiblaCalculator.compute(lat, lon);
    var live = false;
    if (await port.compassAvailable()) {
      try {
        _subscription = port
            .headings(latitude: lat, longitude: lon)
            .listen(
              (reading) {
                if (!mounted) return;
                setState(() => _reading = reading);
              },
              onError: (_) {
                if (!mounted) return;
                _subscription?.cancel();
                _subscription = null;
                setState(() => _phase = _QiblaPhase.staticGuide);
              },
            );
        live = true;
      } catch (_) {
        live = false;
      }
    }
    if (!mounted) return;
    setState(() {
      _qibla = qibla;
      _source = source;
      _fix = fix;
      _phase = live ? _QiblaPhase.live : _QiblaPhase.staticGuide;
    });
    _announce(services);
  }

  /// The honest state sentence, in the current app language. Used for
  /// the visible notice, the blind announcement and the speaker
  /// button — one wording, three channels.
  String _stateSentence(AppServices services) {
    final lang = services.settings.lang;
    String t(String key, [Map<String, String>? args]) =>
        services.i18n.resolve(key, lang, args: args);
    final qibla = _qibla;
    switch (_phase) {
      case _QiblaPhase.empty:
        return t('prayer.qibla_empty_body');
      case _QiblaPhase.loading:
        return '';
      case _QiblaPhase.staticGuide:
      case _QiblaPhase.live:
        if (qibla == null) return '';
        final base = t('prayer.qibla_speak_text', {
          'bearing': formatIntForLang(qibla.bearingDeg.round(), lang),
          'distance': formatIntForLang(qibla.distanceKm.round(), lang),
        });
        if (_phase == _QiblaPhase.live) return base;
        final notice = _source == QiblaCoordinateSource.gps
            ? t('prayer.qibla_static_nosensor')
            : t('prayer.qibla_notice_static');
        return '$base $notice';
    }
  }

  void _announce(AppServices services) {
    if (_announced) return;
    _announced = true;
    final sentence = _stateSentence(services);
    if (sentence.isNotEmpty) {
      services.announceBlind(sentence);
    }
  }

  Future<void> _speakState() async {
    final services = AppScope.of(context);
    final sentence = _stateSentence(services);
    if (sentence.isEmpty) return;
    await services.tts.speak(sentence, lang: services.settings.lang);
  }

  Future<void> _allowLocation() async {
    final services = AppScope.of(context);
    final granted = await services.compass.requestLocationPermission();
    if (!mounted) return;
    if (granted) {
      _announced = false;
      setState(() => _phase = _QiblaPhase.loading);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final services = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t('prayer.qibla_title'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          switch (_phase) {
            _QiblaPhase.loading => const Padding(
                padding: EdgeInsets.only(top: 64),
                child: Center(child: CircularProgressIndicator()),
              ),
            _QiblaPhase.empty => _emptyState(context, services),
            _QiblaPhase.staticGuide || _QiblaPhase.live =>
              _compassState(context, services),
          },
        ],
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppServices services) {
    final t = context.tr;
    return SectionCard(
      title: t('prayer.qibla_empty_title'),
      icon: Icons.explore_off_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t('prayer.qibla_empty_body')),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
            ),
            onPressed: _allowLocation,
            icon: const Icon(Icons.my_location_outlined),
            label: Text(t('prayer.qibla_allow_location')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
            ),
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.settings_outlined),
            label: Text(t('prayer.qibla_open_settings')),
          ),
          const SizedBox(height: 8),
          _speakButton(context),
        ],
      ),
    );
  }

  Widget _speakButton(BuildContext context) {
    final t = context.tr;
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(56),
      ),
      onPressed: _speakState,
      icon: const Icon(Icons.volume_up_outlined),
      label: Text(t('prayer.qibla_speak')),
    );
  }

  Widget _compassState(BuildContext context, AppServices services) {
    final t = context.tr;
    final theme = Theme.of(context);
    final lang = services.settings.lang;
    final qibla = _qibla!;
    final live = _phase == _QiblaPhase.live;
    final reading = _reading;
    final heading = live ? reading?.headingDeg : null;
    final difference = heading == null
        ? null
        : _angularDifference(qibla.bearingDeg, heading);
    final aligned = difference != null && difference.abs() <= 3;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: t('prayer.qibla_title'),
          icon: Icons.explore_outlined,
          child: Column(
            children: [
              SizedBox(
                width: 260,
                height: 260,
                child: CustomPaint(
                  painter: _QiblaDialPainter(
                    bearingDeg: qibla.bearingDeg,
                    headingDeg: heading,
                    aligned: aligned,
                    ringColor: theme.colorScheme.outline,
                    markerColor: theme.colorScheme.primary,
                    needleColor: theme.colorScheme.onSurface,
                    textColor: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '${t('prayer.qibla_bearing')}: '
                '${formatIntForLang(qibla.bearingDeg.round(), lang)}°',
                style: theme.textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              Text(
                '${t('prayer.qibla_distance')}: '
                '${formatIntForLang(qibla.distanceKm.round(), lang)} km',
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              if (heading != null) ...[
                const SizedBox(height: 4),
                Text(
                  '${t('prayer.qibla_heading')}: '
                  '${formatIntForLang(heading.round(), lang)}°',
                  style: theme.textTheme.bodyLarge,
                  textAlign: TextAlign.center,
                ),
              ],
              if (aligned) ...[
                const SizedBox(height: 8),
                Chip(
                  avatar: const Icon(Icons.check_circle_outline),
                  label: Text(t('prayer.qibla_aligned')),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: t('prayer.qibla_status'),
          icon: Icons.info_outline,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_statusLine(services)),
              if (_fix != null) ...[
                const SizedBox(height: 4),
                Text(t('prayer.qibla_fix_age', args: {
                  'minutes': formatIntForLang(
                    _fix!.age(DateTime.now()).inMinutes,
                    lang,
                  ),
                })),
              ],
              if (live && reading != null && !reading.trueNorth) ...[
                const SizedBox(height: 4),
                Text(t('prayer.qibla_magnetic_note')),
              ],
              if (live && (reading?.disturbed ?? false)) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(Icons.warning_amber_outlined),
                    const SizedBox(width: 8),
                    Expanded(child: Text(t('prayer.qibla_calibrate'))),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              _speakButton(context),
            ],
          ),
        ),
      ],
    );
  }

  String _statusLine(AppServices services) {
    final lang = services.settings.lang;
    String t(String key) => services.i18n.resolve(key, lang);
    final live = _phase == _QiblaPhase.live;
    return switch (_source) {
      QiblaCoordinateSource.gps =>
        live ? t('prayer.qibla_live_gps') : t('prayer.qibla_static_nosensor'),
      QiblaCoordinateSource.saved => live
          ? t('prayer.qibla_live_saved')
          : t('prayer.qibla_static_saved'),
      QiblaCoordinateSource.preset => t('prayer.qibla_empty_body'),
    };
  }

  /// Signed smallest difference from [heading] to [bearing]
  /// (-180..180).
  static double _angularDifference(double bearing, double heading) {
    var diff = (bearing - heading) % 360;
    if (diff > 180) diff -= 360;
    return diff;
  }
}

/// The compass dial: the ring + cardinal labels rotate by the current
/// heading (live) so the top of the dial is where the user faces; the
/// Qibla marker sits at the bearing. In static mode the heading is 0
/// (north up) and the marker is a plain guide arrow — nothing moves,
/// nothing pretends to.
class _QiblaDialPainter extends CustomPainter {
  _QiblaDialPainter({
    required this.bearingDeg,
    required this.headingDeg,
    required this.aligned,
    required this.ringColor,
    required this.markerColor,
    required this.needleColor,
    required this.textColor,
  });

  final double bearingDeg;
  final double? headingDeg;
  final bool aligned;
  final Color ringColor;
  final Color markerColor;
  final Color needleColor;
  final Color textColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;
    final rotation = -(headingDeg ?? 0) * math.pi / 180.0;

    final ring = Paint()
      ..color = ringColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(center, radius, ring);

    // Tick marks every 30 degrees (rotating frame).
    final tick = Paint()
      ..color = ringColor
      ..strokeWidth = 2;
    for (var deg = 0; deg < 360; deg += 30) {
      final angle = (deg * math.pi / 180.0) + rotation - math.pi / 2;
      final outer = Offset(
        center.dx + radius * math.cos(angle),
        center.dy + radius * math.sin(angle),
      );
      final inner = Offset(
        center.dx + (radius - 10) * math.cos(angle),
        center.dy + (radius - 10) * math.sin(angle),
      );
      canvas.drawLine(inner, outer, tick);
    }

    // Cardinal labels in the rotating frame.
    const labels = {0: 'N', 90: 'E', 180: 'S', 270: 'W'};
    labels.forEach((deg, label) {
      final angle = (deg * math.pi / 180.0) + rotation - math.pi / 2;
      final pos = Offset(
        center.dx + (radius - 26) * math.cos(angle),
        center.dy + (radius - 26) * math.sin(angle),
      );
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(color: textColor, fontSize: 15),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        pos - Offset(painter.width / 2, painter.height / 2),
      );
    });

    // Qibla marker at the bearing (rotating frame): a filled marker
    // on the ring plus a line towards the centre.
    final qAngle = (bearingDeg * math.pi / 180.0) + rotation - math.pi / 2;
    final qOuter = Offset(
      center.dx + radius * math.cos(qAngle),
      center.dy + radius * math.sin(qAngle),
    );
    final qInner = Offset(
      center.dx + (radius * 0.45) * math.cos(qAngle),
      center.dy + (radius * 0.45) * math.sin(qAngle),
    );
    final markerPaint = Paint()
      ..color = markerColor
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(qInner, qOuter, markerPaint);
    canvas.drawCircle(qOuter, 9, Paint()..color = markerColor);
    canvas.drawCircle(qOuter, 4, Paint()..color = textColor);

    // Fixed facing needle (the device's facing direction is always
    // "up" in this view).
    final needle = Paint()
      ..color = aligned ? markerColor : needleColor
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      center,
      Offset(center.dx, center.dy - radius * 0.35),
      needle,
    );
    canvas.drawCircle(center, 4, Paint()..color = needleColor);
  }

  @override
  bool shouldRepaint(_QiblaDialPainter oldDelegate) =>
      oldDelegate.bearingDeg != bearingDeg ||
      oldDelegate.headingDeg != headingDeg ||
      oldDelegate.aligned != aligned;
}
