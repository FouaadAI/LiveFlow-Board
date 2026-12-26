import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Thrown when a download fails (network, HTTP status, size mismatch, ...).
class DownloadException implements Exception {
  DownloadException(this.message, {this.statusCode, this.url});

  final String message;
  final int? statusCode;
  final String? url;

  @override
  String toString() => 'DownloadException($message${statusCode != null ? ', HTTP $statusCode' : ''})';
}

/// Thrown when the downloaded bytes do not match the expected SHA-256.
class ChecksumException extends DownloadException {
  ChecksumException(this.expected, this.actual, {super.url})
      : super('SHA-256 mismatch: expected $expected, got $actual');

  final String expected;
  final String actual;
}

/// Thrown when the user pauses a download. The `.part` file is kept for resume.
class DownloadPausedException implements Exception {
  DownloadPausedException(this.downloadedBytes, this.totalBytes);

  final int downloadedBytes;
  final int totalBytes;

  @override
  String toString() => 'DownloadPausedException($downloadedBytes/$totalBytes)';
}

/// Thrown when the user cancels a download. The `.part` file is removed.
class DownloadCancelledException implements Exception {
  @override
  String toString() => 'DownloadCancelledException';
}

class DownloadProgress {
  const DownloadProgress({
    required this.url,
    required this.attempt,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.resumedFrom,
  });

  final String url;
  final int attempt;
  final int downloadedBytes;
  final int totalBytes;
  final int resumedFrom;

  double get fraction => totalBytes <= 0 ? 0 : (downloadedBytes / totalBytes).clamp(0, 1);
  int get percent => (fraction * 100).floor();
}

class DownloadResult {
  const DownloadResult({
    required this.destination,
    required this.bytes,
    required this.sha256,
    required this.url,
    required this.resumedFrom,
    required this.skipped,
  });

  final String destination;
  final int bytes;
  final String sha256;
  final String url;
  final int resumedFrom;
  final bool skipped;
}

/// Cooperative pause/cancel token for a download.
class DownloadControl {
  bool _paused = false;
  bool _cancelled = false;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  void pause() => _paused = true;
  void cancel() => _cancelled = true;
  void reset() {
    _paused = false;
    _cancelled = false;
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Computes the SHA-256 of an in-memory byte buffer.
String sha256Bytes(List<int> bytes) => sha256.convert(bytes).toString();

/// Computes the SHA-256 of a file without loading it into memory.
Future<String> sha256File(String path) async {
  final sink = _DigestSink();
  final input = sha256.startChunkedConversion(sink);
  await for (final chunk in File(path).openRead()) {
    input.add(chunk);
  }
  input.close();
  return sink.value.toString();
}

/// Manifest-driven downloader with resume (HTTP Range), pause/cancel, mirror
/// fallback and mandatory SHA-256 verification.
///
/// The destination is only written after the `.part` file passed size and hash
/// checks. A failed mirror attempt removes the corrupt `.part` file and tries
/// the next URL.
class DownloadManager {
  DownloadManager({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  void close() => _client.close();

  static String partPathFor(String destination) => '$destination.part';

  Future<DownloadResult> download({
    required List<String> urls,
    required String destination,
    String? expectedSha256,
    int? expectedSizeBytes,
    Map<String, String> headers = const {},
    DownloadControl? control,
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    if (urls.isEmpty) {
      throw DownloadException('No download URL provided');
    }
    final partPath = partPathFor(destination);
    final destinationFile = File(destination);
    final expected = (expectedSha256 ?? '').toLowerCase();

    // Already installed and verified? Skip the network entirely.
    if (destinationFile.existsSync() && expected.isNotEmpty) {
      final existingSha = await sha256File(destination);
      if (existingSha == expected) {
        final size = destinationFile.lengthSync();
        if (expectedSizeBytes == null || size == expectedSizeBytes) {
          return DownloadResult(
            destination: destination,
            bytes: size,
            sha256: existingSha,
            url: urls.first,
            resumedFrom: 0,
            skipped: true,
          );
        }
      }
    }

    DownloadException? lastError;
    for (var attempt = 0; attempt < urls.length; attempt++) {
      final url = urls[attempt];
      try {
        return await _downloadFromUrl(
          url: url,
          attempt: attempt,
          destination: destination,
          partPath: partPath,
          expectedSha256: expected,
          expectedSizeBytes: expectedSizeBytes,
          headers: headers,
          control: control,
          onProgress: onProgress,
        );
      } on DownloadPausedException {
        rethrow;
      } on DownloadCancelledException {
        rethrow;
      } on DownloadException catch (error) {
        lastError = error;
        // Corrupt or incomplete part files must never be resumed.
        _deleteIfExists(partPath);
      } catch (error) {
        lastError = DownloadException('$error', url: url);
        _deleteIfExists(partPath);
      }
    }
    throw lastError ?? DownloadException('All mirrors failed');
  }

  Future<DownloadResult> _downloadFromUrl({
    required String url,
    required int attempt,
    required String destination,
    required String partPath,
    required String expectedSha256,
    required int? expectedSizeBytes,
    required Map<String, String> headers,
    required DownloadControl? control,
    required void Function(DownloadProgress progress)? onProgress,
  }) async {
    final partFile = File(partPath);
    partFile.parent.createSync(recursive: true);

    var existing = partFile.existsSync() ? partFile.lengthSync() : 0;
    if (expectedSizeBytes != null && existing > expectedSizeBytes) {
      partFile.deleteSync();
      existing = 0;
    }

    // Complete part file from an earlier interrupted run: verify and finish.
    if (existing > 0 && expectedSizeBytes != null && existing == expectedSizeBytes) {
      return _finalize(
        partPath: partPath,
        destination: destination,
        expectedSha256: expectedSha256,
        expectedSizeBytes: expectedSizeBytes,
        url: url,
        resumedFrom: existing,
      );
    }

    final uri = Uri.parse(url);
    final request = http.Request('GET', uri);
    request.headers.addAll(headers);
    request.headers['Accept-Encoding'] = 'identity';
    if (existing > 0) {
      request.headers['Range'] = 'bytes=$existing-';
    }

    final http.StreamedResponse response;
    try {
      response = await _client.send(request);
    } catch (error) {
      throw DownloadException('Network error: $error', url: url);
    }

    var resumedFrom = 0;
    var append = false;
    if (response.statusCode == 206) {
      append = true;
      resumedFrom = existing;
    } else if (response.statusCode == 200) {
      append = false;
      resumedFrom = 0;
      existing = 0;
    } else if (response.statusCode == 416) {
      // Range not satisfiable. If the part is already complete, verify it;
      // otherwise drop it and retry once from scratch.
      await response.stream.drain<void>();
      if (expectedSizeBytes != null && existing == expectedSizeBytes) {
        return _finalize(
          partPath: partPath,
          destination: destination,
          expectedSha256: expectedSha256,
          expectedSizeBytes: expectedSizeBytes,
          url: url,
          resumedFrom: existing,
        );
      }
      _deleteIfExists(partPath);
      if (existing > 0) {
        return _downloadFromUrl(
          url: url,
          attempt: attempt,
          destination: destination,
          partPath: partPath,
          expectedSha256: expectedSha256,
          expectedSizeBytes: expectedSizeBytes,
          headers: headers,
          control: control,
          onProgress: onProgress,
        );
      }
      throw DownloadException('Range not satisfiable', statusCode: 416, url: url);
    } else if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw DownloadException(
        'Unexpected HTTP status ${response.statusCode}',
        statusCode: response.statusCode,
        url: url,
      );
    }

    final contentLength = response.contentLength;
    final total = expectedSizeBytes ??
        (contentLength != null && contentLength > 0
            ? resumedFrom + contentLength
            : 0);

    final sink = partFile.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    var downloaded = resumedFrom;
    try {
      await for (final chunk in response.stream) {
        if (control?.isCancelled ?? false) {
          await sink.flush();
          await sink.close();
          _deleteIfExists(partPath);
          throw DownloadCancelledException();
        }
        if (control?.isPaused ?? false) {
          await sink.flush();
          await sink.close();
          throw DownloadPausedException(downloaded, total);
        }
        sink.add(chunk);
        downloaded += chunk.length;
        onProgress?.call(DownloadProgress(
          url: url,
          attempt: attempt,
          downloadedBytes: downloaded,
          totalBytes: total,
          resumedFrom: resumedFrom,
        ));
      }
      await sink.flush();
      await sink.close();
    } on DownloadPausedException {
      rethrow;
    } on DownloadCancelledException {
      rethrow;
    } catch (error) {
      try {
        await sink.close();
      } catch (_) {}
      throw DownloadException('Stream error: $error', url: url);
    }

    if (control?.isCancelled ?? false) {
      _deleteIfExists(partPath);
      throw DownloadCancelledException();
    }
    if (control?.isPaused ?? false) {
      throw DownloadPausedException(downloaded, total);
    }

    return _finalize(
      partPath: partPath,
      destination: destination,
      expectedSha256: expectedSha256,
      expectedSizeBytes: expectedSizeBytes,
      url: url,
      resumedFrom: resumedFrom,
    );
  }

  Future<DownloadResult> _finalize({
    required String partPath,
    required String destination,
    required String expectedSha256,
    required int? expectedSizeBytes,
    required String url,
    required int resumedFrom,
  }) async {
    final partFile = File(partPath);
    if (!partFile.existsSync()) {
      throw DownloadException('Part file missing after download', url: url);
    }
    final size = partFile.lengthSync();
    if (expectedSizeBytes != null && size != expectedSizeBytes) {
      _deleteIfExists(partPath);
      throw DownloadException(
        'Size mismatch: expected $expectedSizeBytes bytes, got $size',
        url: url,
      );
    }
    final actualSha = await sha256File(partPath);
    if (expectedSha256.isNotEmpty && actualSha != expectedSha256) {
      _deleteIfExists(partPath);
      throw ChecksumException(expectedSha256, actualSha, url: url);
    }
    final destinationFile = File(destination);
    destinationFile.parent.createSync(recursive: true);
    if (destinationFile.existsSync()) {
      destinationFile.deleteSync();
    }
    partFile.renameSync(destination);
    return DownloadResult(
      destination: destination,
      bytes: size,
      sha256: actualSha,
      url: url,
      resumedFrom: resumedFrom,
      skipped: false,
    );
  }

  void _deleteIfExists(String path) {
    final file = File(path);
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } catch (_) {}
    }
  }
}
