import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class TarExtractedFile {
  const TarExtractedFile({
    required this.archivePath,
    required this.outputPath,
    required this.sizeBytes,
    required this.sha256,
  });

  final String archivePath;
  final String outputPath;
  final int sizeBytes;
  final String sha256;
}

class TarFormatException implements Exception {
  TarFormatException(this.message);

  final String message;

  @override
  String toString() => 'TarFormatException($message)';
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Streaming POSIX/GNU/PAX tar extractor.
///
/// Unlike `archive`'s `TarDecoder`, file content is streamed in 1 MiB chunks
/// directly to disk, so multi-gigabyte model archives never have to fit in
/// memory. Only members listed in [members] are extracted; every other member
/// is skipped. Path traversal (`..`, absolute paths) is rejected.
class TarExtractor {
  static const int _blockSize = 512;
  static const int _chunkSize = 1024 * 1024;

  static Map<String, TarExtractedFile> extractSync({
    required String archivePath,
    required String outputDir,
    Set<String>? members,
    void Function(String archivePath, int bytes)? onProgress,
  }) {
    final archiveFile = File(archivePath);
    if (!archiveFile.existsSync()) {
      throw TarFormatException('Archive not found: $archivePath');
    }
    final outRoot = Directory(outputDir)..createSync(recursive: true);
    final raf = archiveFile.openSync(mode: FileMode.read);
    final extracted = <String, TarExtractedFile>{};
    try {
      final fileLength = raf.lengthSync();
      var position = 0;
      String? pendingLongName;
      String? pendingPaxPath;

      while (position + _blockSize <= fileLength) {
        raf.setPositionSync(position);
        final header = raf.readSync(_blockSize);
        if (header.length < _blockSize) break;
        if (_isZeroBlock(header)) break;

        final rawName = _readString(header, 0, 100);
        final prefix = _readString(header, 345, 155);
        final size = _parseSize(header, 124, 12);
        final typeFlag = header[156];
        final checksumField = _readString(header, 148, 8).trim();
        if (checksumField.isNotEmpty) {
          final expected = int.tryParse(checksumField, radix: 8);
          if (expected != null) {
            final actual = _checksum(header);
            if (actual != expected) {
              throw TarFormatException('Invalid tar header checksum at offset $position');
            }
          }
        }
        position += _blockSize;
        final paddedSize = ((size + _blockSize - 1) ~/ _blockSize) * _blockSize;

        if (typeFlag == 0x4C) {
          // GNU long name ('L'): data is the next member's name.
          pendingLongName = _readDataString(raf, position, size);
          position += paddedSize;
          continue;
        }
        if (typeFlag == 0x78 || typeFlag == 0x67) {
          // PAX extended header ('x' per-file, 'g' global).
          final pax = _readDataString(raf, position, size);
          final path = _parsePaxPath(pax);
          if (path != null) pendingPaxPath = path;
          position += paddedSize;
          continue;
        }
        if (typeFlag == 0x4B) {
          // GNU long link name ('K'): not needed for regular files.
          position += paddedSize;
          continue;
        }

        final rawFullName = pendingPaxPath ?? pendingLongName ?? (prefix.isEmpty ? rawName : '$prefix/$rawName');
        pendingLongName = null;
        pendingPaxPath = null;
        final name = _normalizeMemberName(rawFullName);

        final isRegular = typeFlag == 0x30 || typeFlag == 0x00;
        if (isRegular && name != null && (members == null || members.contains(name))) {
          final target = p.join(outRoot.path, name);
          final targetFile = File(target);
          targetFile.parent.createSync(recursive: true);
          final sink = _DigestSink();
          final digestInput = sha256.startChunkedConversion(sink);
          final out = targetFile.openSync(mode: FileMode.write);
          try {
            var remaining = size;
            var readPosition = position;
            while (remaining > 0) {
              final toRead = remaining < _chunkSize ? remaining : _chunkSize;
              raf.setPositionSync(readPosition);
              final chunk = raf.readSync(toRead);
              if (chunk.isEmpty) {
                throw TarFormatException('Unexpected end of archive while reading $name');
              }
              out.writeFromSync(chunk);
              digestInput.add(chunk);
              readPosition += chunk.length;
              remaining -= chunk.length;
              onProgress?.call(name, size - remaining);
            }
            out.flushSync();
          } finally {
            out.closeSync();
          }
          digestInput.close();
          extracted[name] = TarExtractedFile(
            archivePath: name,
            outputPath: target,
            sizeBytes: size,
            sha256: sink.value.toString(),
          );
        }
        position += paddedSize;
      }
    } finally {
      raf.closeSync();
    }
    return extracted;
  }

  static Future<Map<String, TarExtractedFile>> extract({
    required String archivePath,
    required String outputDir,
    Set<String>? members,
    void Function(String archivePath, int bytes)? onProgress,
  }) async {
    return extractSync(
      archivePath: archivePath,
      outputDir: outputDir,
      members: members,
      onProgress: onProgress,
    );
  }

  /// Normalizes a tar member name and rejects unsafe paths.
  static String? _normalizeMemberName(String raw) {
    var name = raw.replaceAll('\\', '/');
    while (name.startsWith('./')) {
      name = name.substring(2);
    }
    name = name.replaceAll(RegExp(r'/+'), '/');
    if (name.isEmpty || name.startsWith('/') || name.contains(':')) return null;
    final parts = name.split('/');
    if (parts.any((part) => part == '..' || part == '.')) return null;
    return name;
  }

  static bool _isZeroBlock(Uint8List block) {
    for (final byte in block) {
      if (byte != 0) return false;
    }
    return true;
  }

  static String _readString(Uint8List bytes, int offset, int length) {
    final end = offset + length;
    var stop = offset;
    while (stop < end && bytes[stop] != 0) {
      stop++;
    }
    return utf8.decode(bytes.sublist(offset, stop), allowMalformed: true);
  }

  static int _parseSize(Uint8List header, int offset, int length) {
    final first = header[offset];
    if (first & 0x80 != 0) {
      // GNU base-256 encoding (big-endian, positive).
      var value = 0;
      for (var i = 1; i < length; i++) {
        value = (value << 8) | header[offset + i];
      }
      return value;
    }
    final text = _readString(header, offset, length).trim();
    if (text.isEmpty) return 0;
    return int.tryParse(text, radix: 8) ?? 0;
  }

  static int _checksum(Uint8List header) {
    var sum = 0;
    for (var i = 0; i < _blockSize; i++) {
      if (i >= 148 && i < 156) {
        sum += 0x20;
      } else {
        sum += header[i];
      }
    }
    return sum;
  }

  static String _readDataString(RandomAccessFile raf, int position, int size) {
    if (size <= 0) return '';
    raf.setPositionSync(position);
    final data = raf.readSync(size);
    var end = data.length;
    while (end > 0 && data[end - 1] == 0) {
      end--;
    }
    return utf8.decode(data.sublist(0, end), allowMalformed: true);
  }

  static String? _parsePaxPath(String pax) {
    for (final rawLine in pax.split('\n')) {
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      if (line.isEmpty) continue;
      // Canonical PAX records are "<length> <key>=<value>"; also tolerate
      // records written without the length prefix.
      final space = line.indexOf(' ');
      final record = space < 0 ? line : line.substring(space + 1);
      if (record.startsWith('path=')) {
        return record.substring(5);
      }
    }
    return null;
  }
}
