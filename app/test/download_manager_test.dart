import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/download/download_manager.dart';
import 'package:path/path.dart' as p;

import 'test_helpers.dart';

Uint8List _payload(int length) =>
    Uint8List.fromList(List<int>.generate(length, (i) => (i * 31 + 7) % 251));

void main() {
  late LocalFileServer server;
  late Directory temp;
  late Uint8List payload;
  late String sha;

  setUp(() async {
    server = LocalFileServer();
    await server.start();
    temp = await makeTempDir('liveflow_dl_');
    payload = _payload(200 * 1024);
    sha = sha256Bytes(payload);
    server.addFile('/payload.bin', payload);
  });

  tearDown(() async {
    await server.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('downloads, verifies SHA-256 and size, then writes destination', () async {
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'nested', 'payload.bin');
    final progress = <DownloadProgress>[];
    final result = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
      onProgress: progress.add,
    );

    expect(result.bytes, payload.length);
    expect(result.sha256, sha);
    expect(result.resumedFrom, 0);
    expect(result.skipped, isFalse);
    expect(File(destination).readAsBytesSync(), payload);
    expect(File('$destination.part').existsSync(), isFalse);
    expect(progress, isNotEmpty);
    expect(progress.last.percent, 100);
    expect(progress.last.fraction, 1.0);
    manager.close();
  });

  test('skips the network when the verified destination already exists', () async {
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    final first = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
    );
    expect(first.skipped, isFalse);
    expect(server.hits['/payload.bin'], 1);

    final second = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
    );
    expect(second.skipped, isTrue);
    expect(second.sha256, sha);
    expect(server.hits['/payload.bin'], 1, reason: 'no second HTTP request');
    manager.close();
  });

  test('resumes a partial .part file with HTTP Range (206)', () async {
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    final part = File('$destination.part');
    part.parent.createSync(recursive: true);
    part.writeAsBytesSync(payload.sublist(0, 50000));

    final result = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
      headers: {'Authorization': 'Bearer test-token'},
    );

    expect(server.rangeHeaders, ['bytes=50000-']);
    expect(server.authorizationHeaders, ['Bearer test-token']);
    expect(result.resumedFrom, 50000);
    expect(result.bytes, payload.length);
    expect(File(destination).readAsBytesSync(), payload);
    manager.close();
  });

  test('restarts from scratch when a server ignores Range and answers 200', () async {
    server.ignoreRangePaths.add('/payload.bin');
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    File('$destination.part')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(payload.sublist(0, 50000));

    final result = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
    );

    expect(server.rangeHeaders.first, 'bytes=50000-');
    expect(result.resumedFrom, 0);
    expect(File(destination).readAsBytesSync(), payload);
    manager.close();
  });

  test('recovers from HTTP 416 by discarding the stale part and retrying', () async {
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    // Complete-length part file without expectedSizeBytes -> server answers 416.
    File('$destination.part')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(payload);

    final result = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
    );

    expect(server.hits['/payload.bin'], 2);
    expect(server.rangeHeaders, ['bytes=${payload.length}-', null]);
    expect(result.resumedFrom, 0);
    expect(File(destination).readAsBytesSync(), payload);
    manager.close();
  });

  test('falls back to the next mirror after a 404', () async {
    server.addFile('/mirror.bin', payload);
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    final result = await manager.download(
      urls: ['${server.baseUrl}/missing.bin', '${server.baseUrl}/mirror.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
    );

    expect(server.hits['/missing.bin'], 1);
    expect(result.url, '${server.baseUrl}/mirror.bin');
    expect(File(destination).readAsBytesSync(), payload);
    manager.close();
  });

  test('fails with ChecksumException when every mirror serves corrupt data', () async {
    server.addFile('/corrupt.bin', _payload(1024));
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');

    await expectLater(
      manager.download(
        urls: ['${server.baseUrl}/payload.bin', '${server.baseUrl}/corrupt.bin'],
        destination: destination,
        expectedSha256: '0' * 64,
      ),
      throwsA(isA<ChecksumException>()),
    );
    expect(File(destination).existsSync(), isFalse);
    expect(File('$destination.part').existsSync(), isFalse);
    expect(server.hits['/payload.bin'], 1);
    expect(server.hits['/corrupt.bin'], 1);
    manager.close();
  });

  test('rejects size mismatches and removes the corrupt part', () async {
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    await expectLater(
      manager.download(
        urls: ['${server.baseUrl}/payload.bin'],
        destination: destination,
        expectedSizeBytes: payload.length + 1,
      ),
      throwsA(isA<DownloadException>().having((e) => e.message, 'message', contains('Size mismatch'))),
    );
    expect(File('$destination.part').existsSync(), isFalse);
    expect(File(destination).existsSync(), isFalse);
    manager.close();
  });

  test('pause keeps the .part file and resume finishes the download', () async {
    server.chunkSize = 8 * 1024;
    server.chunkDelay = const Duration(milliseconds: 15);
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    final control = DownloadControl();
    var paused = false;

    await expectLater(
      manager.download(
        urls: ['${server.baseUrl}/payload.bin'],
        destination: destination,
        expectedSha256: sha,
        expectedSizeBytes: payload.length,
        control: control,
        onProgress: (progress) {
          if (!paused && progress.downloadedBytes > 0) {
            paused = true;
            control.pause();
          }
        },
      ),
      throwsA(isA<DownloadPausedException>()),
    );

    final part = File('$destination.part');
    expect(File(destination).existsSync(), isFalse);
    expect(part.existsSync(), isTrue);
    final partialLength = part.lengthSync();
    expect(partialLength, greaterThan(0));
    expect(partialLength, lessThanOrEqualTo(payload.length));

    control.reset();
    final result = await manager.download(
      urls: ['${server.baseUrl}/payload.bin'],
      destination: destination,
      expectedSha256: sha,
      expectedSizeBytes: payload.length,
      control: control,
    );
    expect(result.bytes, payload.length);
    expect(result.resumedFrom, partialLength);
    expect(File(destination).readAsBytesSync(), payload);
    expect(part.existsSync(), isFalse);
    manager.close();
  });

  test('cancel removes the .part file and destination', () async {
    server.chunkSize = 8 * 1024;
    server.chunkDelay = const Duration(milliseconds: 15);
    final manager = DownloadManager();
    final destination = p.join(temp.path, 'payload.bin');
    final control = DownloadControl();
    var cancelled = false;

    await expectLater(
      manager.download(
        urls: ['${server.baseUrl}/payload.bin'],
        destination: destination,
        expectedSha256: sha,
        expectedSizeBytes: payload.length,
        control: control,
        onProgress: (progress) {
          if (!cancelled && progress.downloadedBytes > 0) {
            cancelled = true;
            control.cancel();
          }
        },
      ),
      throwsA(isA<DownloadCancelledException>()),
    );

    expect(File('$destination.part').existsSync(), isFalse);
    expect(File(destination).existsSync(), isFalse);
    manager.close();
  });

  test('rejects empty URL lists and HTTP errors', () async {
    final manager = DownloadManager();
    await expectLater(
      manager.download(urls: const [], destination: p.join(temp.path, 'x.bin')),
      throwsA(isA<DownloadException>()),
    );
    await expectLater(
      manager.download(
        urls: ['${server.baseUrl}/nope.bin'],
        destination: p.join(temp.path, 'x.bin'),
      ),
      throwsA(isA<DownloadException>().having((e) => e.statusCode, 'statusCode', 404)),
    );
    manager.close();
  });

  test('sha256File hashes large files incrementally', () async {
    final file = File(p.join(temp.path, 'big.bin'))
      ..writeAsBytesSync(List<int>.filled(3 * 1024 * 1024 + 123, 42));
    final digest = await sha256File(file.path);
    expect(digest, hasLength(64));
    expect(digest, sha256Bytes(List<int>.filled(3 * 1024 * 1024 + 123, 42)));
  });
}
