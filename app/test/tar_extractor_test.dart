import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:liveflow/core/download/tar_extractor.dart';
import 'package:path/path.dart' as p;

import 'test_helpers.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await makeTempDir('liveflow_tar_');
  });

  tearDown(() async {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('extracts only declared members and computes size + SHA-256', () async {
    final hello = utf8.encode('hello liveflow');
    final skip = utf8.encode('do not extract me');
    final archivePath = p.join(temp.path, 'archive.tar');
    File(archivePath).writeAsBytesSync(buildTar([
      TarEntry('models/hello.txt', hello),
      TarEntry('secret/skip.txt', skip),
    ]));

    final outDir = p.join(temp.path, 'out');
    final result = await TarExtractor.extract(
      archivePath: archivePath,
      outputDir: outDir,
      members: {'models/hello.txt'},
    );

    expect(result.keys, ['models/hello.txt']);
    final file = result['models/hello.txt']!;
    expect(file.sizeBytes, hello.length);
    expect(file.sha256, sha256Bytes(hello));
    expect(File(file.outputPath).readAsBytesSync(), hello);
    expect(File(p.join(outDir, 'secret', 'skip.txt')).existsSync(), isFalse);
  });

  test('extracts all regular members when no filter is given', () {
    final a = utf8.encode('alpha');
    final b = utf8.encode('beta');
    final archivePath = p.join(temp.path, 'all.tar');
    File(archivePath).writeAsBytesSync(buildTar([
      TarEntry('a.txt', a),
      TarEntry('./sub/b.txt', b),
    ]));

    final result = TarExtractor.extractSync(
      archivePath: archivePath,
      outputDir: p.join(temp.path, 'out'),
    );
    expect(result.keys.toSet(), {'a.txt', 'sub/b.txt'});
    expect(File(result['sub/b.txt']!.outputPath).readAsBytesSync(), b);
  });

  test('rejects path traversal and absolute paths', () {
    final payload = utf8.encode('evil');
    final archivePath = p.join(temp.path, 'evil.tar');
    File(archivePath).writeAsBytesSync(buildTar([
      TarEntry('../escape.txt', payload),
      TarEntry('/abs/escape.txt', payload),
      TarEntry('safe.txt', payload),
    ]));

    final outDir = p.join(temp.path, 'out');
    final result = TarExtractor.extractSync(archivePath: archivePath, outputDir: outDir);
    expect(result.keys, ['safe.txt']);
    expect(File(p.join(temp.path, 'escape.txt')).existsSync(), isFalse);
    expect(File(p.join(outDir, '..', 'escape.txt')).existsSync(), isFalse);
    expect(File('/abs/escape.txt').existsSync(), isFalse);
  });

  test('supports GNU long names and PAX path headers', () {
    final data = utf8.encode('long name content');
    final longName = 'models/llm/${'very-long-segment-' * 8}model.gguf';
    final paxName = 'models/tts/voice.onnx';
    // Canonical PAX record: "<total length> path=<value>\n" (the length
    // includes the space and its own two digits, valid for short names here).
    final paxBody = 'path=$paxName\n';
    final paxLength = utf8.encode(paxBody).length + 3;
    final paxLine = '$paxLength $paxBody';
    expect(utf8.encode(paxLine).length, paxLength, reason: 'valid PAX length prefix');
    final archivePath = p.join(temp.path, 'long.tar');
    File(archivePath).writeAsBytesSync(buildTar([
      TarEntry('././@LongLink', utf8.encode('$longName\u0000'), typeFlag: 0x4C),
      TarEntry('truncated', data),
      TarEntry('PaxHeaders/voice', utf8.encode(paxLine), typeFlag: 0x78),
      TarEntry('truncated2', data),
    ]));

    final result = TarExtractor.extractSync(
      archivePath: archivePath,
      outputDir: p.join(temp.path, 'out'),
    );
    expect(result.keys.toSet(), {longName, paxName});
    expect(File(result[longName]!.outputPath).readAsBytesSync(), data);
    expect(File(result[paxName]!.outputPath).readAsBytesSync(), data);
  });

  test('reports progress while streaming', () {
    final data = List<int>.generate(3000, (i) => i % 251);
    final archivePath = p.join(temp.path, 'progress.tar');
    File(archivePath).writeAsBytesSync(buildTar([TarEntry('data.bin', data)]));
    final updates = <int>[];
    final result = TarExtractor.extractSync(
      archivePath: archivePath,
      outputDir: p.join(temp.path, 'out'),
      onProgress: (name, bytes) => updates.add(bytes),
    );
    expect(result['data.bin']!.sizeBytes, 3000);
    expect(updates, isNotEmpty);
    expect(updates.last, 3000);
  });

  test('rejects corrupted header checksums and missing archives', () {
    final archivePath = p.join(temp.path, 'bad.tar');
    final bytes = buildTar([TarEntry('a.txt', utf8.encode('abc'))]);
    bytes[0] = bytes[0] ^ 0xFF; // corrupt name -> checksum mismatch
    File(archivePath).writeAsBytesSync(bytes);

    expect(
      () => TarExtractor.extractSync(archivePath: archivePath, outputDir: p.join(temp.path, 'out')),
      throwsA(isA<TarFormatException>()),
    );
    expect(
      () => TarExtractor.extractSync(
        archivePath: p.join(temp.path, 'missing.tar'),
        outputDir: p.join(temp.path, 'out'),
      ),
      throwsA(isA<TarFormatException>()),
    );
  });

  test('rejects truncated file data', () {
    final archivePath = p.join(temp.path, 'truncated.tar');
    final full = buildTar([TarEntry('data.bin', List<int>.filled(4096, 7))]);
    final truncated = Uint8List.sublistView(full, 0, 512 + 1024);
    File(archivePath).writeAsBytesSync(truncated);

    expect(
      () => TarExtractor.extractSync(archivePath: archivePath, outputDir: p.join(temp.path, 'out')),
      throwsA(isA<TarFormatException>()),
    );
  });
}
