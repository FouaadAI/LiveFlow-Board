/// Kids drawing studio — port of `modules/kids_canvas.py` (Python
/// reference, read-only).
///
/// Rules carried over from Python:
///  * Tools: felt pen / crayon / neon marker / eraser / magic stamps / undo.
///  * Confirm required before clear-all (`clearAll(confirm: true)`).
///  * Auto-close: [leave] saves the drawing and frees the buffers
///    (0 residue — the in-memory stroke list is dropped).
///  * LLM priority: [pause]/[resume] hooks for the resource arbiter;
///    while paused (or not open) drawing operations throw [StateError].
///  * Blind-first: color names are spoken in the UI language — the UI
///    speaks `canvas.color.<name>` (see [colorI18nKey]) on every tap.
///  * Saves PNGs locally in the kids canvas directory (files only, no
///    DB blobs), indexed by `index.json` in the same directory.
///
/// Deviations from Python, documented:
///  * POINT MODEL: Python's `Drawing` stores only the point COUNT per
///    stroke because rasterization there is device-side and the strokes
///    themselves never leave the device process. The Flutter UI renders
///    the drawing itself, so [KidsStroke] keeps the REAL point list.
///  * PNG BYTES: Python writes a tiny solid placeholder PNG; here the UI
///    rasterizes the real canvas (RepaintBoundary) and hands the bytes
///    to [saveDrawing]. The file naming is Python's: sha256 of the
///    stroke JSON, first 16 hex chars (Python additionally mixes in the
///    thread id; the hash here is purely stroke-derived so re-saving the
///    same drawing dedupes to the same file).
///  * DELETE: Python gates `delete_drawing` behind the parent PIN by
///    deactivating kids mode. This app has no kids-mode PIN service
///    wired to the canvas, so [deleteDrawing] is a plain file+index
///    removal; PIN gating belongs to the future kids-mode exit flow,
///    not to this service.
///  * PROGRESS: Python's canvas reports its save result as its
///    "progress" surface. The `kids_progress` activity types are a
///    CLOSED set (`kidsActivityTypes`) with no canvas type, so canvas
///    saves deliberately do NOT write `kids_progress` rows; the canvas
///    progress surface is [savedDrawingCount] / [lastSavedAt] from the
///    index instead.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' show sqrt;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:crypto/crypto.dart';

/// Python: CANVAS_SIZE (width, height) of the logical drawing surface.
const double kidsCanvasWidth = 800;
const double kidsCanvasHeight = 1280;

/// Python: TOOLS.
const List<String> kidsCanvasTools = ['felt_pen', 'crayon', 'neon', 'eraser'];

/// Python: STAMPS.
const List<String> kidsCanvasStamps = [
  'star',
  'heart',
  'cat',
  'dog',
  'flower',
  'circle',
  'square',
  'boat',
];

/// Python: PALETTE (color names) mapped to faithful ARGB colors.
const Map<String, Color> kidsCanvasPalette = {
  'red': Color(0xFFE53935),
  'blue': Color(0xFF1E88E5),
  'green': Color(0xFF43A047),
  'yellow': Color(0xFFFDD835),
  'orange': Color(0xFFFB8C00),
  'purple': Color(0xFF8E24AA),
  'pink': Color(0xFFEC407A),
  'brown': Color(0xFF6D4C41),
  'black': Color(0xFF212121),
  'white': Color(0xFFFFFFFF),
};

/// i18n key of a palette color's spoken name (Python
/// `i18n.spoken_color_name` reads `canvas.color.<name>`).
String kidsCanvasColorI18nKey(String colorName) => 'canvas.color.$colorName';

/// One canvas point in logical canvas coordinates. A plain record-like
/// class (not `dart:ui` Offset) so the service stays widget-free and
/// trivially serializable/testable.
class KidsPoint {
  const KidsPoint(this.x, this.y);

  final double x;
  final double y;

  List<double> toJson() => [x, y];

  @override
  bool operator ==(Object other) =>
      other is KidsPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => 'KidsPoint($x, $y)';
}

/// One stroke: a freehand stroke (tool + color + real points) or a stamp
/// placement (tool == 'stamp', [stamp] set, single point).
class KidsStroke {
  const KidsStroke({
    required this.tool,
    required this.colorName,
    required this.points,
    this.stamp,
  });

  final String tool;
  final String colorName;
  final List<KidsPoint> points;
  final String? stamp;

  bool get isStamp => tool == 'stamp';

  Map<String, dynamic> toJson() => {
        'tool': tool,
        'color': colorName,
        'points': [for (final point in points) point.toJson()],
        if (stamp != null) 'stamp': stamp,
      };
}

/// One sample of a smoothed stroke: a point plus the stroke-width
/// FACTOR that applies at that point (Phase 4 stroke feedback).
class StrokeSample {
  const StrokeSample(this.point, this.widthFactor);

  final KidsPoint point;

  /// Multiplier on the tool's base width: slow drawing is thick
  /// (up to [maxStrokeWidthFactor]), fast drawing thin (down to
  /// [minStrokeWidthFactor]) — like a real felt pen.
  final double widthFactor;
}

/// Width factor bounds for [smoothStroke].
const double minStrokeWidthFactor = 0.45;
const double maxStrokeWidthFactor = 1.6;

/// Smooths a raw pan-point list and computes per-point width factors
/// (Phase 4 visual stroke/swing feedback). Pure and deterministic —
/// the canvas painter renders committed and in-progress strokes
/// through exactly this, so the saved PNG matches what the child saw.
///
/// * Consecutive points closer than 1.5 logical px collapse (pan
///   jitter never reaches the picture).
/// * Interior points are replaced by the midpoint average of their
///   neighbours (a light moving-average pass that rounds corners
///   without shrinking the stroke's extent); the endpoints stay exact.
/// * The width factor derives from the distance to the previous kept
///   point — pan updates arrive at roughly regular intervals, so
///   distance is the speed proxy: 0 px → [maxStrokeWidthFactor],
///   ≥ 46 px → [minStrokeWidthFactor], linear between.
List<StrokeSample> smoothStroke(List<KidsPoint> raw) {
  if (raw.isEmpty) return const [];
  final kept = <KidsPoint>[raw.first];
  for (final point in raw.skip(1)) {
    final last = kept.last;
    final dx = point.x - last.x;
    final dy = point.y - last.y;
    if (dx * dx + dy * dy >= 2.25) kept.add(point);
  }
  if (kept.length == 1) {
    return [StrokeSample(kept.single, maxStrokeWidthFactor)];
  }
  final samples = <StrokeSample>[];
  for (var i = 0; i < kept.length; i++) {
    final point = kept[i];
    final KidsPoint smoothed;
    if (i == 0 || i == kept.length - 1) {
      smoothed = point;
    } else {
      final prev = kept[i - 1];
      final next = kept[i + 1];
      smoothed = KidsPoint(
        (prev.x + point.x * 2 + next.x) / 4,
        (prev.y + point.y * 2 + next.y) / 4,
      );
    }
    final double factor;
    if (i == 0) {
      factor = maxStrokeWidthFactor;
    } else {
      final prev = kept[i - 1];
      final dx = point.x - prev.x;
      final dy = point.y - prev.y;
      final distance = sqrt(dx * dx + dy * dy);
      final t = (distance / 46).clamp(0.0, 1.0);
      factor =
          maxStrokeWidthFactor - t * (maxStrokeWidthFactor - minStrokeWidthFactor);
    }
    samples.add(StrokeSample(smoothed, factor));
  }
  return samples;
}

/// Result of `clearAll` (Python returns `{"ok": ..., ...}` dicts).
class KidsCanvasClearResult {
  const KidsCanvasClearResult({required this.ok, this.cleared = 0, this.reason});

  final bool ok;
  final int cleared;
  final String? reason;
}

/// Info about one saved drawing PNG (also the `index.json` entry shape).
class KidsSavedDrawing {
  const KidsSavedDrawing({
    required this.fileName,
    required this.strokeCount,
    required this.createdAt,
  });

  factory KidsSavedDrawing.fromJson(Map<String, dynamic> json) =>
      KidsSavedDrawing(
        fileName: (json['fileName'] ?? '').toString(),
        strokeCount: (json['strokeCount'] as num?)?.toInt() ?? 0,
        createdAt: (json['createdAt'] ?? '').toString(),
      );

  final String fileName;
  final int strokeCount;

  /// ISO-8601 creation timestamp.
  final String createdAt;

  Map<String, dynamic> toJson() => {
        'fileName': fileName,
        'strokeCount': strokeCount,
        'createdAt': createdAt,
      };
}

/// Supplies the rasterized PNG bytes for [KidsCanvasService.leave]'s
/// auto-save (the UI captures its RepaintBoundary). Returning null (or
/// no saver wired) makes leave() skip the save, like a Python save of
/// an untouched canvas producing no user-visible artifact here.
typedef KidsCanvasSaver = Future<Uint8List?> Function();

/// Kids drawing studio service (session lifecycle + PNG persistence).
class KidsCanvasService {
  KidsCanvasService(this.dir, {this.saver});

  /// Directory holding the saved PNGs and `index.json`.
  final Directory dir;

  /// Optional rasterizer used by [leave] for the auto-close save.
  final KidsCanvasSaver? saver;

  final List<KidsStroke> _strokes = [];
  bool _open = false;
  bool _paused = false;
  bool _dirty = false;

  bool get isOpen => _open;
  bool get isPaused => _paused;

  /// Current strokes (unmodifiable view) for rendering.
  List<KidsStroke> get strokes => List.unmodifiable(_strokes);

  int get strokeCount => _strokes.length;

  /// True when the current drawing has strokes that were not saved yet.
  bool get hasUnsavedStrokes => _dirty && _strokes.isNotEmpty;

  File get _indexFile => File('${dir.path}/index.json');

  // ---------------------------------------------------------------------
  // Session lifecycle (Python enter/leave/pause/resume)
  // ---------------------------------------------------------------------

  /// Opens a fresh session: resets the drawing, marks the canvas open.
  void enter() {
    _strokes.clear();
    _dirty = false;
    _open = true;
  }

  /// Auto-close contract: saves (when a [saver] is wired and there are
  /// unsaved strokes), then resets the drawing and closes the session
  /// (0 residue). Returns the save info, or null when nothing was saved.
  Future<KidsSavedDrawing?> leave() async {
    KidsSavedDrawing? saved;
    if (hasUnsavedStrokes && saver != null) {
      final bytes = await saver!();
      if (bytes != null) saved = await saveDrawing(bytes);
    }
    _strokes.clear();
    _dirty = false;
    _open = false;
    return saved;
  }

  /// LLM arbiter hook: paused + closed (Python `pause`).
  void pause() {
    _paused = true;
    _open = false;
  }

  /// LLM arbiter hook: clears the paused flag (Python `resume`; the
  /// canvas must be re-entered before drawing again).
  void resume() {
    _paused = false;
  }

  void _assertRunnable() {
    if (_paused) throw StateError('kids_canvas paused (llm active)');
    if (!_open) throw StateError('kids_canvas not open');
  }

  // ---------------------------------------------------------------------
  // Drawing operations
  // ---------------------------------------------------------------------

  /// Adds a freehand stroke. Mirrors Python validation: unknown tool,
  /// color outside the palette (skipped for the eraser) and an empty
  /// point list are [ArgumentError]s. Returns the new stroke count.
  int stroke({
    required String tool,
    required String colorName,
    required List<KidsPoint> points,
  }) {
    _assertRunnable();
    if (!kidsCanvasTools.contains(tool)) {
      throw ArgumentError('tool must be one of $kidsCanvasTools');
    }
    if (tool != 'eraser' && !kidsCanvasPalette.containsKey(colorName)) {
      throw ArgumentError('color must be one of ${kidsCanvasPalette.keys}');
    }
    if (points.isEmpty) {
      throw ArgumentError('points must be a non-empty list');
    }
    _strokes.add(KidsStroke(
      tool: tool,
      colorName: colorName,
      points: List.of(points),
    ));
    _dirty = true;
    return _strokes.length;
  }

  /// Places a stamp at [position]. Unknown stamps are [ArgumentError]s.
  /// Returns the new stroke count.
  int stamp(String stampName, KidsPoint position) {
    _assertRunnable();
    if (!kidsCanvasStamps.contains(stampName)) {
      throw ArgumentError('stamp must be one of $kidsCanvasStamps');
    }
    _strokes.add(KidsStroke(
      tool: 'stamp',
      colorName: 'black',
      points: [position],
      stamp: stampName,
    ));
    _dirty = true;
    return _strokes.length;
  }

  /// Validates a palette tap (blind-first: the UI speaks the returned
  /// color's i18n key). Throws [ArgumentError] for unknown colors.
  String colorTapped(String colorName) {
    if (!kidsCanvasPalette.containsKey(colorName)) {
      throw ArgumentError('color must be one of ${kidsCanvasPalette.keys}');
    }
    return colorName;
  }

  /// Removes the last stroke; false when there is nothing to undo.
  bool undo() {
    _assertRunnable();
    if (_strokes.isEmpty) return false;
    _strokes.removeLast();
    _dirty = true;
    return true;
  }

  /// Clear-all with the kid-safety confirm gate (Python `clear_all`):
  /// without `confirm: true` nothing is cleared and the result carries
  /// reason 'confirm_required'.
  KidsCanvasClearResult clearAll({bool confirm = false}) {
    if (!confirm) {
      return const KidsCanvasClearResult(
          ok: false, reason: 'confirm_required');
    }
    _assertRunnable();
    final cleared = _strokes.length;
    _strokes.clear();
    _dirty = true;
    return KidsCanvasClearResult(ok: true, cleared: cleared);
  }

  // ---------------------------------------------------------------------
  // Persistence (PNG files + index.json in [dir])
  // ---------------------------------------------------------------------

  String _drawingHash() {
    final strokesJson = jsonEncode([for (final s in _strokes) s.toJson()]);
    return sha256.convert(utf8.encode(strokesJson)).toString().substring(0, 16);
  }

  /// Writes [pngBytes] as the PNG for the current drawing (skips the
  /// write when the file already exists) and records/refreshes its
  /// metadata in `index.json`. Returns the save info.
  Future<KidsSavedDrawing> saveDrawing(Uint8List pngBytes) async {
    await dir.create(recursive: true);
    final fileName = '${_drawingHash()}.png';
    final file = File('${dir.path}/$fileName');
    if (!await file.exists()) {
      await file.writeAsBytes(pngBytes, flush: true);
    }
    final info = KidsSavedDrawing(
      fileName: fileName,
      strokeCount: _strokes.length,
      createdAt: DateTime.now().toUtc().toIso8601String(),
    );
    final drawings = await listDrawings();
    final existing =
        drawings.indexWhere((d) => d.fileName == fileName);
    if (existing >= 0) {
      drawings[existing] = info;
    } else {
      drawings.add(info);
    }
    await _writeIndex(drawings);
    _dirty = false;
    return info;
  }

  /// All saved drawings from `index.json`. A missing or corrupt index
  /// reads as an empty list (never throws).
  Future<List<KidsSavedDrawing>> listDrawings() async {
    try {
      if (!await _indexFile.exists()) return [];
      final decoded = jsonDecode(await _indexFile.readAsString());
      if (decoded is! List) return [];
      return [
        for (final entry in decoded)
          if (entry is Map)
            KidsSavedDrawing.fromJson(
              entry.map((k, v) => MapEntry(k.toString(), v)),
            ),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _writeIndex(List<KidsSavedDrawing> drawings) async {
    await dir.create(recursive: true);
    await _indexFile.writeAsString(
      jsonEncode([for (final d in drawings) d.toJson()]),
      flush: true,
    );
  }

  /// Removes a saved drawing's file and its index entry. Returns true
  /// when an index entry was removed. (No PIN gate — see the deviation
  /// note at the top of this file.)
  Future<bool> deleteDrawing(String fileName) async {
    final drawings = await listDrawings();
    final before = drawings.length;
    drawings.removeWhere((d) => d.fileName == fileName);
    if (drawings.length == before) return false;
    final file = File('${dir.path}/$fileName');
    if (await file.exists()) await file.delete();
    await _writeIndex(drawings);
    return true;
  }

  // ---------------------------------------------------------------------
  // Progress surface (from the index; NOT kids_progress rows — see the
  // deviation note at the top of this file)
  // ---------------------------------------------------------------------

  /// Number of saved drawings.
  Future<int> savedDrawingCount() async => (await listDrawings()).length;

  /// ISO timestamp of the most recently saved drawing, or null.
  Future<String?> lastSavedAt() async {
    final drawings = await listDrawings();
    if (drawings.isEmpty) return null;
    var latest = drawings.first.createdAt;
    for (final drawing in drawings) {
      if (drawing.createdAt.compareTo(latest) > 0) latest = drawing.createdAt;
    }
    return latest;
  }
}
