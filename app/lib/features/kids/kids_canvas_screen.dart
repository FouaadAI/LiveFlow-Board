import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/services/kids_canvas.dart';
import '../common/widgets.dart';

/// Stamp glyphs (unicode, rendered via TextPainter by the canvas painter).
const Map<String, String> _stampGlyphs = {
  'star': '★',
  'heart': '♥',
  'cat': '🐱',
  'dog': '🐶',
  'flower': '✿',
  'circle': '●',
  'square': '■',
  'boat': '⛵',
};

/// Kids drawing studio screen (port of `modules/kids_canvas.py`).
///
/// The canvas is a CustomPainter surface over a white background in the
/// Python logical size 800x1280. Leaving via back auto-saves the drawing
/// when there are unsaved strokes (Python `leave()` auto-close contract),
/// rasterizing the RepaintBoundary to PNG for `KidsCanvasService`.
class KidsCanvasScreen extends StatefulWidget {
  const KidsCanvasScreen({super.key, required this.canvasDir});

  /// Directory for saved PNGs + index.json (`<dataRoot>/kids_canvas`).
  final Directory canvasDir;

  @override
  State<KidsCanvasScreen> createState() => _KidsCanvasScreenState();
}

class _KidsCanvasScreenState extends State<KidsCanvasScreen> {
  late final KidsCanvasService _service;
  final GlobalKey _boundaryKey = GlobalKey();

  String _tool = 'felt_pen';
  bool _stampMode = false;
  String _colorName = 'red';
  String _stamp = 'star';
  List<KidsPoint> _currentPoints = const [];
  int _savedCount = 0;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _service = KidsCanvasService(widget.canvasDir, saver: _capturePng);
    _service.enter();
    _refreshSavedCount();
  }

  Future<void> _refreshSavedCount() async {
    final count = await _service.savedDrawingCount();
    if (mounted) setState(() => _savedCount = count);
  }

  /// Rasterizes the canvas boundary to PNG bytes (device-side
  /// rasterization; the service only persists the bytes).
  Future<Uint8List?> _capturePng() async {
    try {
      final boundary = _boundaryKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  Future<void> _save() async {
    if (_service.strokeCount == 0) return;
    final bytes = await _capturePng();
    if (bytes == null) return;
    await _service.saveDrawing(bytes);
    await _refreshSavedCount();
    if (mounted) showAppSnack(context, context.tr('kids.canvas_saved'));
  }

  /// Back handler: auto-save via the service's leave() contract, then pop.
  Future<void> _leaveAndPop() async {
    if (_leaving) return;
    _leaving = true;
    KidsSavedDrawing? saved;
    try {
      saved = await _service.leave();
    } catch (_) {
      saved = null;
    }
    if (!mounted) return;
    if (saved != null) {
      showAppSnack(context, context.tr('kids.canvas_saved'));
    }
    Navigator.of(context).pop();
  }

  KidsPoint _toLogical(Offset local, Size size) => KidsPoint(
        local.dx / size.width * kidsCanvasWidth,
        local.dy / size.height * kidsCanvasHeight,
      );

  void _onPanStart(DragStartDetails details, Size size) {
    if (_stampMode) return;
    setState(() => _currentPoints = [_toLogical(details.localPosition, size)]);
  }

  void _onPanUpdate(DragUpdateDetails details, Size size) {
    if (_stampMode || _currentPoints.isEmpty) return;
    setState(() {
      _currentPoints = [
        ..._currentPoints,
        _toLogical(details.localPosition, size),
      ];
    });
  }

  void _onPanEnd() {
    if (_stampMode || _currentPoints.isEmpty) return;
    final points = _currentPoints;
    setState(() => _currentPoints = const []);
    try {
      _service.stroke(tool: _tool, colorName: _colorName, points: points);
    } on StateError {
      // Session paused/closed by the arbiter: drop the stroke quietly.
    }
    setState(() {});
  }

  void _onTapDown(TapDownDetails details, Size size) {
    if (!_stampMode) return;
    try {
      _service.stamp(_stamp, _toLogical(details.localPosition, size));
    } on StateError {
      return;
    }
    setState(() {});
  }

  /// Blind-first (Python `color_tapped`): selecting a color speaks its
  /// localized name.
  Future<void> _selectColor(String colorName) async {
    final services = AppScope.of(context);
    setState(() {
      _colorName = colorName;
      _stampMode = false;
      if (_tool == 'eraser') _tool = 'felt_pen';
    });
    try {
      _service.colorTapped(colorName);
      await services.tts.speak(
        context.tr(kidsCanvasColorI18nKey(colorName)),
        lang: services.settings.lang,
      );
    } catch (_) {}
  }

  void _undo() {
    try {
      _service.undo();
    } on StateError {
      return;
    }
    setState(() {});
  }

  Future<void> _clear() async {
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(t('kids.clear_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.clear')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      _service.clearAll(confirm: true);
    } on StateError {
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leaveAndPop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(t('kids.canvas')),
          actions: [
            if (_savedCount > 0)
              Center(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: StatusPill(
                    label: '🖼 $_savedCount',
                    color: theme.colorScheme.primary,
                    icon: Icons.image_outlined,
                  ),
                ),
              ),
            IconButton(
              tooltip: t('kids.canvas_undo'),
              icon: const Icon(Icons.undo),
              onPressed: _service.strokeCount == 0 ? null : _undo,
            ),
            IconButton(
              tooltip: t('common.clear'),
              icon: const Icon(Icons.delete_outline),
              onPressed: _service.strokeCount == 0 ? null : _clear,
            ),
            IconButton(
              tooltip: t('common.save'),
              icon: const Icon(Icons.save_outlined),
              onPressed: _service.hasUnsavedStrokes ? _save : null,
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: kidsCanvasWidth / kidsCanvasHeight,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      return RepaintBoundary(
                        key: _boundaryKey,
                        child: GestureDetector(
                          onPanStart: (d) => _onPanStart(d, size),
                          onPanUpdate: (d) => _onPanUpdate(d, size),
                          onPanEnd: (_) => _onPanEnd(),
                          onTapDown: (d) => _onTapDown(d, size),
                          child: CustomPaint(
                            painter: _KidsCanvasPainter(
                              strokes: _service.strokes,
                              currentPoints: _currentPoints,
                              currentTool: _tool,
                              currentColorName: _colorName,
                            ),
                            size: size,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            _toolbar(context),
          ],
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    const toolIcons = {
      'felt_pen': Icons.brush,
      'crayon': Icons.create,
      'neon': Icons.highlight,
      'eraser': Icons.auto_fix_normal,
    };
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tool in kidsCanvasTools)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        avatar: Icon(toolIcons[tool], size: 18),
                        label: Text(t('kids.canvas_tool_$tool')),
                        selected: !_stampMode && _tool == tool,
                        onSelected: (_) => setState(() {
                          _tool = tool;
                          _stampMode = false;
                        }),
                      ),
                    ),
                  ChoiceChip(
                    avatar: const Icon(Icons.star, size: 18),
                    label: Text(t('kids.canvas_tool_stamp')),
                    selected: _stampMode,
                    onSelected: (_) => setState(() => _stampMode = true),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (_stampMode)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final stamp in kidsCanvasStamps)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: ChoiceChip(
                          avatar: Text(_stampGlyphs[stamp] ?? '★'),
                          label: Text(t('kids.canvas_stamp_$stamp')),
                          selected: _stamp == stamp,
                          onSelected: (_) => setState(() => _stamp = stamp),
                        ),
                      ),
                  ],
                ),
              )
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final entry in kidsCanvasPalette.entries)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: () => _selectColor(entry.key),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: entry.value,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _colorName == entry.key &&
                                        _tool != 'eraser'
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.outline,
                                width: _colorName == entry.key &&
                                        _tool != 'eraser'
                                    ? 3
                                    : 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Renders the strokes in logical 800x1280 coordinates (scaled to the
/// paint size). Tool styles mirror the task spec: felt_pen width 6 full
/// opacity; crayon width 11 at ~50% opacity; neon width 5 over a blurred
/// width-10 glow pass; eraser white width 20; stamps as ~48px glyphs.
class _KidsCanvasPainter extends CustomPainter {
  _KidsCanvasPainter({
    required this.strokes,
    required this.currentPoints,
    required this.currentTool,
    required this.currentColorName,
  });

  final List<KidsStroke> strokes;
  final List<KidsPoint> currentPoints;
  final String currentTool;
  final String currentColorName;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    canvas.save();
    canvas.scale(size.width / kidsCanvasWidth, size.height / kidsCanvasHeight);
    for (final stroke in strokes) {
      _paintStroke(canvas, stroke);
    }
    if (currentPoints.isNotEmpty) {
      _paintStroke(
        canvas,
        KidsStroke(
          tool: currentTool,
          colorName: currentColorName,
          points: currentPoints,
        ),
      );
    }
    canvas.restore();
  }

  void _paintStroke(Canvas canvas, KidsStroke stroke) {
    if (stroke.isStamp) {
      final glyph = _stampGlyphs[stroke.stamp] ?? '★';
      final textPainter = TextPainter(
        text: TextSpan(
          text: glyph,
          style: const TextStyle(fontSize: 48),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final pos = stroke.points.first;
      textPainter.paint(
        canvas,
        Offset(pos.x - textPainter.width / 2, pos.y - textPainter.height / 2),
      );
      return;
    }
    final color = stroke.tool == 'eraser'
        ? const Color(0xFFFFFFFF)
        : (kidsCanvasPalette[stroke.colorName] ?? const Color(0xFF212121));
    final points = stroke.points;
    if (points.isEmpty) return;

    void drawPath(Paint paint) {
      if (points.length == 1) {
        canvas.drawCircle(
          Offset(points.first.x, points.first.y),
          paint.strokeWidth / 2,
          Paint()..color = paint.color,
        );
        return;
      }
      final path = Path()
        ..moveTo(points.first.x, points.first.y);
      for (final point in points.skip(1)) {
        path.lineTo(point.x, point.y);
      }
      canvas.drawPath(path, paint);
    }

    Paint strokePaint(double width, double alpha) => Paint()
      ..color = color.withValues(alpha: alpha)
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    // Phase 4 stroke feedback: drawing tools render through
    // smoothStroke — smoothed points with a speed-based width per
    // segment (slow = thick, fast = thin), drawn segment by segment
    // with round caps so the joins stay round. The eraser keeps its
    // fixed width (a tapering eraser would leave streaks).
    void drawSmoothed(double baseWidth, double alpha, {double blur = 0}) {
      final samples = smoothStroke(points);
      if (samples.length == 1) {
        final sample = samples.single;
        canvas.drawCircle(
          Offset(sample.point.x, sample.point.y),
          baseWidth * sample.widthFactor / 2,
          Paint()..color = color.withValues(alpha: alpha),
        );
        return;
      }
      for (var i = 1; i < samples.length; i++) {
        final paint = strokePaint(baseWidth * samples[i].widthFactor, alpha);
        if (blur > 0) {
          paint.maskFilter = MaskFilter.blur(BlurStyle.normal, blur);
        }
        canvas.drawLine(
          Offset(samples[i - 1].point.x, samples[i - 1].point.y),
          Offset(samples[i].point.x, samples[i].point.y),
          paint,
        );
      }
    }

    switch (stroke.tool) {
      case 'crayon':
        drawSmoothed(11, 0.5);
      case 'neon':
        drawSmoothed(10, 0.3, blur: 6);
        drawSmoothed(5, 1.0);
      case 'eraser':
        drawPath(strokePaint(20, 1.0));
      default: // felt_pen
        drawSmoothed(6, 1.0);
    }
  }

  @override
  bool shouldRepaint(_KidsCanvasPainter oldDelegate) => true;
}
