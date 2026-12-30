import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/services/kids_canvas.dart';
import 'package:path/path.dart' as p;

/// KidsCanvasService port tests (Python modules/kids_canvas.py):
/// validation, session lifecycle, undo/clear confirm gate, and the
/// PNG + index.json persistence round-trip in a temp directory.
void main() {
  late Directory temp;
  late Directory canvasDir;
  late KidsCanvasService service;

  const point = KidsPoint(10, 20);
  const points = [KidsPoint(0, 0), KidsPoint(5, 5), KidsPoint(9, 2)];

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('liveflow_kids_canvas_');
    canvasDir = Directory(p.join(temp.path, 'kids_canvas'));
    service = KidsCanvasService(canvasDir);
  });

  tearDown(() async {
    try {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('phase 4 stroke smoothing + width feedback (smoothStroke)', () {
    test('empty and single-point strokes stay stable', () {
      expect(smoothStroke(const []), isEmpty);
      final single = smoothStroke(const [KidsPoint(10, 10)]);
      expect(single, hasLength(1));
      expect(single.single.widthFactor, maxStrokeWidthFactor);
    });

    test('jitter points collapse; endpoints stay exact', () {
      final samples = smoothStroke(const [
        KidsPoint(0, 0),
        KidsPoint(0.5, 0.5),
        KidsPoint(1, 1),
        KidsPoint(50, 0),
        KidsPoint(100, 0),
      ]);
      expect(samples.first.point, const KidsPoint(0, 0));
      expect(samples.last.point, const KidsPoint(100, 0));
      expect(samples.length, lessThan(5));
    });

    test('slow drawing is thick, fast drawing is thin', () {
      final slow = smoothStroke(const [
        KidsPoint(0, 0),
        KidsPoint(3, 0),
        KidsPoint(6, 0),
      ]);
      final fast = smoothStroke(const [
        KidsPoint(0, 0),
        KidsPoint(60, 0),
        KidsPoint(120, 0),
      ]);
      expect(slow[1].widthFactor, greaterThan(fast[1].widthFactor));
      expect(fast[1].widthFactor, closeTo(minStrokeWidthFactor, 1e-9));
      expect(slow[1].widthFactor, lessThanOrEqualTo(maxStrokeWidthFactor));
      expect(slow[1].widthFactor, greaterThan(minStrokeWidthFactor));
    });

    test('interior points are averaged (corner rounding)', () {
      final samples = smoothStroke(const [
        KidsPoint(0, 0),
        KidsPoint(10, 10),
        KidsPoint(20, 0),
      ]);
      // (0*1 + 10*2 + 20) / 4 = 10, (0 + 20 + 0) / 4 = 5.
      expect(samples[1].point, const KidsPoint(10, 5));
    });
  });

  group('validation (Python ValueError -> ArgumentError)', () {
    setUp(() => service.enter());

    test('unknown tool is rejected', () {
      expect(
        () => service.stroke(tool: 'spray', colorName: 'red', points: points),
        throwsArgumentError,
      );
    });

    test('color outside the palette is rejected', () {
      expect(
        () => service.stroke(
            tool: 'felt_pen', colorName: 'turquoise', points: points),
        throwsArgumentError,
      );
      expect(() => service.colorTapped('turquoise'), throwsArgumentError);
    });

    test('eraser skips the palette check', () {
      final n = service.stroke(
          tool: 'eraser', colorName: 'anything', points: points);
      expect(n, 1);
    });

    test('empty points are rejected', () {
      expect(
        () => service.stroke(tool: 'felt_pen', colorName: 'red', points: []),
        throwsArgumentError,
      );
    });

    test('unknown stamp is rejected, known stamps land', () {
      expect(() => service.stamp('rocket', point), throwsArgumentError);
      for (final stamp in kidsCanvasStamps) {
        service.stamp(stamp, point);
      }
      expect(service.strokeCount, kidsCanvasStamps.length);
      expect(service.strokes.first.isStamp, isTrue);
      expect(service.strokes.first.stamp, 'star');
    });

    test('every palette color is accepted for drawing tools', () {
      for (final tool in ['felt_pen', 'crayon', 'neon']) {
        for (final color in kidsCanvasPalette.keys) {
          service.stroke(tool: tool, colorName: color, points: points);
        }
      }
      expect(service.strokeCount, 30);
    });
  });

  group('session state (Python RuntimeError -> StateError)', () {
    test('drawing operations throw when not open', () {
      expect(
        () => service.stroke(tool: 'felt_pen', colorName: 'red', points: points),
        throwsStateError,
      );
      expect(() => service.stamp('star', point), throwsStateError);
      expect(() => service.undo(), throwsStateError);
      expect(() => service.clearAll(confirm: true), throwsStateError);
    });

    test('drawing operations throw while paused; resume alone does not '
        'reopen, enter does', () {
      service.enter();
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      service.pause();
      expect(service.isPaused, isTrue);
      expect(service.isOpen, isFalse);
      expect(
        () => service.stroke(tool: 'felt_pen', colorName: 'red', points: points),
        throwsStateError,
      );
      service.resume();
      expect(service.isPaused, isFalse);
      // Python resume() only clears the paused flag; the canvas stays
      // closed until enter() is called again.
      expect(
        () => service.stroke(tool: 'felt_pen', colorName: 'red', points: points),
        throwsStateError,
      );
      service.enter();
      expect(
        service.stroke(tool: 'felt_pen', colorName: 'blue', points: points),
        1,
      );
    });

    test('enter resets the drawing', () {
      service.enter();
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      service.enter();
      expect(service.strokeCount, 0);
      expect(service.hasUnsavedStrokes, isFalse);
    });
  });

  group('undo / clear', () {
    setUp(() => service.enter());

    test('undo removes the last stroke and reports false when empty', () {
      expect(service.undo(), isFalse);
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      service.stamp('heart', point);
      expect(service.undo(), isTrue);
      expect(service.strokeCount, 1);
      expect(service.strokes.single.tool, 'felt_pen');
      expect(service.undo(), isTrue);
      expect(service.undo(), isFalse);
    });

    test('clearAll without confirm is gated and clears nothing', () {
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      final gated = service.clearAll();
      expect(gated.ok, isFalse);
      expect(gated.reason, 'confirm_required');
      expect(service.strokeCount, 1);
      final cleared = service.clearAll(confirm: true);
      expect(cleared.ok, isTrue);
      expect(cleared.cleared, 1);
      expect(service.strokeCount, 0);
    });
  });

  group('enter/leave auto-close contract', () {
    test('leave without a saver resets and closes (0 residue)', () async {
      service.enter();
      service.stroke(tool: 'crayon', colorName: 'green', points: points);
      final saved = await service.leave();
      expect(saved, isNull); // no saver wired -> nothing persisted
      expect(service.isOpen, isFalse);
      expect(service.strokeCount, 0);
      expect(service.hasUnsavedStrokes, isFalse);
    });

    test('leave with a saver saves, then resets and closes', () async {
      final withSaver = KidsCanvasService(
        canvasDir,
        saver: () async => Uint8List.fromList([1, 2, 3, 4]),
      );
      withSaver.enter();
      withSaver.stroke(tool: 'neon', colorName: 'pink', points: points);
      final saved = await withSaver.leave();
      expect(saved, isNotNull);
      expect(saved!.strokeCount, 1);
      expect(withSaver.isOpen, isFalse);
      expect(withSaver.strokeCount, 0);
      expect(await withSaver.savedDrawingCount(), 1);
    });
  });

  group('persistence (PNG + index.json)', () {
    final pngBytes = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);

    setUp(() => service.enter());

    test('save -> index -> list -> delete round-trip', () async {
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      service.stamp('boat', point);
      final info = await service.saveDrawing(pngBytes);
      expect(info.strokeCount, 2);
      expect(info.fileName, endsWith('.png'));
      expect(info.fileName.length, 20); // 16 hex chars + '.png'
      final file = File(p.join(canvasDir.path, info.fileName));
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), pngBytes);
      expect(service.hasUnsavedStrokes, isFalse);

      final listed = await service.listDrawings();
      expect(listed, hasLength(1));
      expect(listed.single.fileName, info.fileName);
      expect(listed.single.strokeCount, 2);
      expect(await service.savedDrawingCount(), 1);
      expect(await service.lastSavedAt(), info.createdAt);

      expect(await service.deleteDrawing(info.fileName), isTrue);
      expect(await file.exists(), isFalse);
      expect(await service.listDrawings(), isEmpty);
      expect(await service.savedDrawingCount(), 0);
      expect(await service.lastSavedAt(), isNull);
      // Deleting again is a no-op.
      expect(await service.deleteDrawing(info.fileName), isFalse);
    });

    test('duplicate save of the same drawing does not duplicate the file '
        'or the index entry', () async {
      service.stroke(tool: 'felt_pen', colorName: 'blue', points: points);
      final first = await service.saveDrawing(pngBytes);
      final second = await service.saveDrawing(pngBytes);
      expect(second.fileName, first.fileName);
      final pngs = canvasDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.png'))
          .toList();
      expect(pngs, hasLength(1));
      expect(await service.listDrawings(), hasLength(1));
    });

    test('a different drawing saves under a different name', () async {
      service.stroke(tool: 'felt_pen', colorName: 'blue', points: points);
      final first = await service.saveDrawing(pngBytes);
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      final second = await service.saveDrawing(pngBytes);
      expect(second.fileName, isNot(first.fileName));
      expect(await service.savedDrawingCount(), 2);
    });

    test('missing or corrupt index reads as an empty list', () async {
      expect(await service.listDrawings(), isEmpty);
      await canvasDir.create(recursive: true);
      await File(p.join(canvasDir.path, 'index.json'))
          .writeAsString('{{{ not json');
      expect(await service.listDrawings(), isEmpty);
      await File(p.join(canvasDir.path, 'index.json'))
          .writeAsString(jsonEncode({'not': 'a list'}));
      expect(await service.listDrawings(), isEmpty);
      expect(await service.savedDrawingCount(), 0);
    });

    test('hasUnsavedStrokes tracks drawing after a save', () async {
      expect(service.hasUnsavedStrokes, isFalse);
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      expect(service.hasUnsavedStrokes, isTrue);
      await service.saveDrawing(pngBytes);
      expect(service.hasUnsavedStrokes, isFalse);
      service.stroke(tool: 'felt_pen', colorName: 'red', points: points);
      expect(service.hasUnsavedStrokes, isTrue);
    });
  });
}
