import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liveflow/core/device/device_probe.dart';

Future<Directory> makeTempDir([String prefix = 'liveflow_test_']) =>
    Directory.systemTemp.createTemp(prefix);

DeviceSpecs testDevice({
  double totalRamMb = 8192,
  double availableRamMb = 5000,
  double freeStorageMb = 20000,
  double totalStorageMb = 64000,
  int thermalStatus = 0,
  bool isLowRamDevice = false,
}) {
  return DeviceSpecs(
    totalRamMb: totalRamMb,
    availableRamMb: availableRamMb,
    freeStorageMb: freeStorageMb,
    totalStorageMb: totalStorageMb,
    platform: 'test',
    model: 'Test Phone',
    osVersion: 'test-os',
    thermalStatus: thermalStatus,
    isLowRamDevice: isLowRamDevice,
  );
}

/// In-process HTTP server with Range support, mirror failure simulation and
/// throttled chunks for pause/cancel tests.
class LocalFileServer {
  HttpServer? _server;
  final Map<String, Uint8List> files = {};
  final Map<String, int> hits = {};
  final List<String?> rangeHeaders = [];
  final List<String?> authorizationHeaders = [];
  final Set<String> failPaths = {};
  final Set<String> ignoreRangePaths = {};
  int chunkSize = 64 * 1024;
  Duration chunkDelay = Duration.zero;

  int get port => _server!.port;
  String get baseUrl => 'http://127.0.0.1:$port';

  void addFile(String path, List<int> bytes) {
    files[path] = Uint8List.fromList(bytes);
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    hits[path] = (hits[path] ?? 0) + 1;
    rangeHeaders.add(request.headers.value(HttpHeaders.rangeHeader));
    authorizationHeaders.add(request.headers.value(HttpHeaders.authorizationHeader));
    final response = request.response;
    if (failPaths.contains(path)) {
      response.statusCode = 404;
      response.write('not found');
      await response.close();
      return;
    }
    final data = files[path];
    if (data == null) {
      response.statusCode = 404;
      await response.close();
      return;
    }

    var start = 0;
    var status = HttpStatus.ok;
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null && !ignoreRangePaths.contains(path)) {
      final match = RegExp(r'^bytes=(\d+)-$').firstMatch(rangeHeader.trim());
      if (match == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        await response.close();
        return;
      }
      start = int.parse(match.group(1)!);
      if (start >= data.length) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */${data.length}');
        await response.close();
        return;
      }
      status = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-${data.length - 1}/${data.length}',
      );
    }

    response.statusCode = status;
    response.headers.contentType = ContentType.binary;
    response.contentLength = data.length - start;
    response.headers.set('Accept-Ranges', 'bytes');
    try {
      for (var offset = start; offset < data.length; offset += chunkSize) {
        final end = (offset + chunkSize < data.length) ? offset + chunkSize : data.length;
        response.add(data.sublist(offset, end));
        await response.flush();
        if (chunkDelay > Duration.zero) {
          await Future<void>.delayed(chunkDelay);
        }
      }
      await response.close();
    } catch (_) {
      // Client cancelled mid-stream (pause/cancel tests).
      try {
        await response.close();
      } catch (_) {}
    }
  }
}

class TarEntry {
  const TarEntry(this.name, this.data, {this.typeFlag = 0x30});

  final String name;
  final List<int> data;
  final int typeFlag;
}

/// Minimal POSIX ustar writer used to build deterministic test archives.
Uint8List buildTar(List<TarEntry> entries) {
  final out = BytesBuilder();
  for (final entry in entries) {
    final header = Uint8List(512);
    void put(int offset, int maxLen, String value) {
      final bytes = utf8.encode(value);
      final length = bytes.length > maxLen ? maxLen : bytes.length;
      header.setRange(offset, offset + length, bytes);
    }

    put(0, 100, entry.name);
    put(100, 8, '0000644\u0000');
    put(108, 8, '0000000\u0000');
    put(116, 8, '0000000\u0000');
    put(124, 12, '${entry.data.length.toRadixString(8).padLeft(11, '0')}\u0000');
    put(136, 12, '00000000000\u0000');
    for (var i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = entry.typeFlag;
    put(257, 6, 'ustar\u0000');
    put(263, 2, '00');
    var checksum = 0;
    for (final byte in header) {
      checksum += byte;
    }
    put(148, 7, checksum.toRadixString(8).padLeft(6, '0'));
    header[154] = 0;
    header[155] = 0x20;
    out.add(header);
    out.add(entry.data);
    final remainder = entry.data.length % 512;
    if (remainder != 0) {
      out.add(Uint8List(512 - remainder));
    }
  }
  out.add(Uint8List(1024));
  return out.toBytes();
}

List<Uint8List> splitBytes(List<int> bytes, int parts) {
  final size = (bytes.length / parts).ceil();
  return [
    for (var i = 0; i < parts; i++)
      Uint8List.fromList(
        bytes.sublist(
          i * size,
          ((i + 1) * size > bytes.length) ? bytes.length : (i + 1) * size,
        ),
      ),
  ]..removeWhere((chunk) => chunk.isEmpty);
}

Future<String> readFixture(String relativePath) =>
    File('test/fixtures/$relativePath').readAsString();
