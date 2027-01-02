import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'desktop_theme.dart';

/// The AI speaker's presence in the desktop design ("Aurora orb").
///
/// Design (invented for the desktop app, Fouaad's directive
/// 2027-01-02): instead of a cartoon face, the speaker is a calm
/// aurora orb — a teal→violet gradient sphere with a soft breathing
/// pulse. A face would pretend to be a person; an orb is honest
/// about being a presence, and its motion carries the state:
///
/// - idle: slow, quiet breathing (barely there),
/// - listening: a brighter rim, gentle 2 s pulse,
/// - thinking: a slow rotating sheen,
/// - speaking: a warm 0.8 s ripple, like sound leaving the orb.
///
/// The widget is pure presentation: the state is an input, the
/// animation is local, and reduced-motion users get a static orb
/// (the pulse is decoration, never information).
enum SpeakerState { idle, listening, thinking, speaking }

class SpeakerAvatar extends StatefulWidget {
  const SpeakerAvatar({
    super.key,
    this.state = SpeakerState.idle,
    this.size = 56,
  });

  final SpeakerState state;
  final double size;

  @override
  State<SpeakerAvatar> createState() => _SpeakerAvatarState();
}

class _SpeakerAvatarState extends State<SpeakerAvatar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  Duration get _period {
    switch (widget.state) {
      case SpeakerState.idle:
        return const Duration(milliseconds: 4200);
      case SpeakerState.listening:
        return const Duration(milliseconds: 2000);
      case SpeakerState.thinking:
        return const Duration(milliseconds: 3600);
      case SpeakerState.speaking:
        return const Duration(milliseconds: 800);
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _period)
      ..repeat();
  }

  @override
  void didUpdateWidget(SpeakerAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      _controller.duration = _period;
      if (!_controller.isAnimating) _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    if (reduceMotion && _controller.isAnimating) {
      _controller.stop();
    } else if (!reduceMotion && !_controller.isAnimating) {
      _controller.repeat();
    }
    return Semantics(
      label: 'KI-Sprecher: ${widget.state.name}',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            return CustomPaint(
              painter: _OrbPainter(
                phase: reduceMotion ? 0.35 : _controller.value,
                state: widget.state,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter({required this.phase, required this.state});

  /// 0..1 animation phase.
  final double phase;
  final SpeakerState state;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final baseRadius = size.shortestSide / 2;
    final breath = state == SpeakerState.idle
        ? 0.02 * math.sin(phase * 2 * math.pi)
        : 0.045 * math.sin(phase * 2 * math.pi);
    final radius = baseRadius * 0.78 * (1 + breath);

    // Soft outer glow.
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          AuroraGlass.auroraGradient[1].withValues(alpha: 0.35),
          AuroraGlass.auroraGradient[1].withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCircle(center: center, radius: baseRadius));
    canvas.drawCircle(center, baseRadius, glow);

    // Speaking ripple: one ring travelling outward per period.
    if (state == SpeakerState.speaking) {
      final rippleRadius = radius + (baseRadius - radius) * phase;
      final ripple = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = AuroraGlass.accent.withValues(alpha: 1 - phase);
      canvas.drawCircle(center, rippleRadius, ripple);
    }

    // The orb itself: aurora gradient, sheen rotating while thinking.
    final angle = state == SpeakerState.thinking
        ? phase * 2 * math.pi
        : -math.pi / 4;
    final orbRect = Rect.fromCircle(center: center, radius: radius);
    final orb = Paint()
      ..shader = LinearGradient(
        colors: AuroraGlass.auroraGradient,
        begin: Alignment(
          math.cos(angle) - 0.4,
          math.sin(angle) - 0.4,
        ),
        end: Alignment(
          -math.cos(angle) + 0.4,
          -math.sin(angle) + 0.4,
        ),
      ).createShader(orbRect);
    canvas.drawCircle(center, radius, orb);

    // Listening rim: a brighter ring so the state reads at a glance.
    if (state == SpeakerState.listening) {
      final rim = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = AuroraGlass.accent
            .withValues(alpha: 0.55 + 0.35 * math.sin(phase * 2 * math.pi));
      canvas.drawCircle(center, radius + 2.5, rim);
    }

    // Specular highlight: the orb feels lit, not flat.
    final highlightCenter =
        center + Offset(-radius * 0.34, -radius * 0.38);
    final highlight = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.white.withValues(alpha: 0.5),
          Colors.white.withValues(alpha: 0),
        ],
      ).createShader(
          Rect.fromCircle(center: highlightCenter, radius: radius * 0.5));
    canvas.drawCircle(highlightCenter, radius * 0.5, highlight);
  }

  @override
  bool shouldRepaint(_OrbPainter oldDelegate) =>
      oldDelegate.phase != phase || oldDelegate.state != state;
}
