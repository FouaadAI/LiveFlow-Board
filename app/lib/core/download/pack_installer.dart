import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'download_manager.dart';
import 'pack_manifest.dart';
import 'tar_extractor.dart';

class PackInstallException implements Exception {
  PackInstallException(this.message);

  final String message;

  @override
  String toString() => 'PackInstallException($message)';
}

enum InstallStage {
  checking,
  downloading,
  assembling,
  extracting,
  verifying,
  swapping,
  done,
}

class InstallProgress {
  const InstallProgress({
    required this.stage,
    required this.packId,
    this.archiveId,
    this.partName,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.message,
  });

  final InstallStage stage;
  final String packId;
  final String? archiveId;
  final String? partName;
  final int downloadedBytes;
  final int totalBytes;
  final String? message;

  double get fraction => totalBytes <= 0 ? 0 : (downloadedBytes / totalBytes).clamp(0, 1);
}

class PackInstallResult {
  const PackInstallResult({
    required this.packId,
    required this.version,
    required this.targets,
    required this.totalBytes,
    required this.downloadedBytes,
  });

  final String packId;
  final String version;
  final List<String> targets;
  final int totalBytes;
  final int downloadedBytes;
}

/// Installs a [Pack] transactionally:
/// download -> verify parts -> assemble -> extract to staging -> verify members
/// -> atomic swap with backup -> cleanup. Any failure rolls back to the
/// previous state and removes the staging directory.
class PackInstaller {
  PackInstaller({
    required this.dataRoot,
    DownloadManager? downloadManager,
    Future<double> Function()? freeStorageMb,
    Map<String, String> Function()? headersProvider,
  })  : _downloadManager = downloadManager ?? DownloadManager(),
        _freeStorageMb = freeStorageMb,
        _headersProvider = headersProvider;

  final String dataRoot;
  final DownloadManager _downloadManager;
  final Future<double> Function()? _freeStorageMb;
  final Map<String, String> Function()? _headersProvider;

  String get stagingRoot => p.join(dataRoot, '.staging');
  String get backupRoot => p.join(dataRoot, '.backup');

  Future<PackInstallResult> install(
    Pack pack, {
    DownloadControl? control,
    void Function(InstallProgress progress)? onProgress,
    Set<String> installedPackIds = const {},
  }) async {
    void emit(
      InstallStage stage, {
      String? archiveId,
      String? partName,
      int downloaded = 0,
      String? message,
    }) {
      onProgress?.call(InstallProgress(
        stage: stage,
        packId: pack.id,
        archiveId: archiveId,
        partName: partName,
        downloadedBytes: downloaded,
        totalBytes: pack.sizeBytes,
        message: message,
      ));
    }

    emit(InstallStage.checking);
    for (final required in pack.requires) {
      if (!installedPackIds.contains(required)) {
        throw PackInstallException('Pack ${pack.id} requires $required');
      }
    }
    final freeStorage = _freeStorageMb;
    if (freeStorage != null) {
      final freeMb = await freeStorage();
      if (freeMb < pack.minFreeStorageMb) {
        throw PackInstallException(
          'Not enough free storage: need ${pack.minFreeStorageMb} MB, have ${freeMb.toStringAsFixed(0)} MB',
        );
      }
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final stagingDir = Directory(p.join(stagingRoot, '${pack.id}-$stamp'));
    final backupDir = Directory(p.join(backupRoot, '${pack.id}-$stamp'));
    stagingDir.createSync(recursive: true);

    final stagedTargets = <String, String>{}; // targetPath -> staged file path
    final headers = _headersProvider?.call() ?? const <String, String>{};
    var downloadedBytes = 0;

    try {
      // --- archives ---------------------------------------------------------
      for (final archive in pack.archives) {
        final archiveStaging = p.join(stagingDir.path, 'archive-${archive.id}');
        Directory(archiveStaging).createSync(recursive: true);
        final partPaths = <String>[];

        for (final part in archive.parts) {
          final partPath = p.join(archiveStaging, 'parts', part.name);
          final result = await _downloadManager.download(
            urls: part.urls,
            destination: partPath,
            expectedSha256: part.sha256,
            expectedSizeBytes: part.sizeBytes,
            headers: headers,
            control: control,
            onProgress: (progress) {
              emit(
                InstallStage.downloading,
                archiveId: archive.id,
                partName: part.name,
                downloaded: downloadedBytes + progress.downloadedBytes,
              );
            },
          );
          partPaths.add(partPath);
          downloadedBytes += result.bytes;
          emit(
            InstallStage.downloading,
            archiveId: archive.id,
            partName: part.name,
            downloaded: downloadedBytes,
          );
        }

        // Assemble multi-part archives in manifest order.
        emit(InstallStage.assembling, archiveId: archive.id, downloaded: downloadedBytes);
        final assembledPath = await _assemble(archive, partPaths, archiveStaging);

        // Extract only the declared members into staging.
        emit(InstallStage.extracting, archiveId: archive.id, downloaded: downloadedBytes);
        final extractDir = p.join(archiveStaging, 'extract');
        final memberNames = archive.members.map((m) => m.archivePath).toSet();
        final Map<String, TarExtractedFile> extracted;
        if (archive.format == 'tar') {
          extracted = await TarExtractor.extract(
            archivePath: assembledPath,
            outputDir: extractDir,
            members: memberNames,
          );
        } else if (archive.format == 'tar.gz' || archive.format == 'tgz') {
          // Gzip is peeled off as a streaming transform into a staging tar
          // file (chunked, bounded memory — a ~290 MB language-pack tar is
          // never held in RAM), then the streaming tar extractor takes over.
          final tarPath = await _gunzipToFile(assembledPath, archiveStaging);
          extracted = await TarExtractor.extract(
            archivePath: tarPath,
            outputDir: extractDir,
            members: memberNames,
          );
        } else if (archive.format == 'zip') {
          extracted = _extractZip(assembledPath, extractDir, memberNames);
        } else {
          throw PackInstallException('Unsupported archive format ${archive.format}');
        }

        // Verify every member against size + SHA-256.
        emit(InstallStage.verifying, archiveId: archive.id, downloaded: downloadedBytes);
        for (final member in archive.members) {
          final file = extracted[member.archivePath];
          if (file == null) {
            throw PackInstallException(
              'Archive ${archive.id} is missing member ${member.archivePath}',
            );
          }
          if (file.sizeBytes != member.sizeBytes) {
            throw PackInstallException(
              'Member ${member.archivePath} size mismatch: expected ${member.sizeBytes}, got ${file.sizeBytes}',
            );
          }
          if (file.sha256 != member.sha256) {
            throw PackInstallException(
              'Member ${member.archivePath} SHA-256 mismatch: expected ${member.sha256}, got ${file.sha256}',
            );
          }
          stagedTargets[member.targetPath] = file.outputPath;
        }
      }

      // --- direct files -----------------------------------------------------
      for (final direct in pack.files) {
        final stagedPath = p.join(stagingDir.path, 'files', direct.targetPath);
        final result = await _downloadManager.download(
          urls: direct.urls,
          destination: stagedPath,
          expectedSha256: direct.sha256,
          expectedSizeBytes: direct.sizeBytes,
          headers: headers,
          control: control,
          onProgress: (progress) {
            emit(
              InstallStage.downloading,
              partName: direct.targetPath,
              downloaded: downloadedBytes + progress.downloadedBytes,
            );
          },
        );
        downloadedBytes += result.bytes;
        stagedTargets[direct.targetPath] = stagedPath;
      }

      // --- atomic swap ------------------------------------------------------
      emit(InstallStage.swapping, downloaded: downloadedBytes);
      final swapped = <String>[]; // final paths already replaced
      final backedUp = <String, String>{}; // final path -> backup path
      try {
        for (final entry in stagedTargets.entries) {
          final finalPath = p.join(dataRoot, entry.key);
          final finalFile = File(finalPath);
          final backupPath = p.join(backupDir.path, entry.key);
          if (finalFile.existsSync()) {
            File(backupPath).parent.createSync(recursive: true);
            finalFile.renameSync(backupPath);
            backedUp[finalPath] = backupPath;
          }
          File(finalPath).parent.createSync(recursive: true);
          File(entry.value).renameSync(finalPath);
          swapped.add(finalPath);
        }
      } catch (error) {
        // Roll back: remove new files, restore backups.
        for (final path in swapped) {
          final file = File(path);
          if (file.existsSync()) {
            try {
              file.deleteSync();
            } catch (_) {}
          }
        }
        for (final entry in backedUp.entries) {
          final backup = File(entry.value);
          if (backup.existsSync()) {
            try {
              File(entry.key).parent.createSync(recursive: true);
              backup.renameSync(entry.key);
            } catch (_) {}
          }
        }
        rethrow;
      }

      // Success: drop backups and staging.
      _deleteDirectory(backupDir);
      _deleteDirectory(stagingDir);
      emit(InstallStage.done, downloaded: downloadedBytes);
      return PackInstallResult(
        packId: pack.id,
        version: pack.version,
        targets: stagedTargets.keys.toList()..sort(),
        totalBytes: pack.sizeBytes,
        downloadedBytes: downloadedBytes,
      );
    } catch (error) {
      _deleteDirectory(stagingDir);
      // Pause/cancel are control flow the UI reacts to; everything else
      // (HTTP errors, checksum mismatches, bad archives) is an install failure.
      if (error is PackInstallException ||
          error is DownloadPausedException ||
          error is DownloadCancelledException) {
        rethrow;
      }
      throw PackInstallException('$error');
    }
  }

  Future<String> _assemble(
    PackArchive archive,
    List<String> partPaths,
    String stagingDir,
  ) async {
    if (partPaths.length == 1) return partPaths.first;
    final extension = switch (archive.format) {
      'zip' => 'zip',
      'tar.gz' => 'tar.gz',
      'tgz' => 'tgz',
      _ => 'tar',
    };
    final assembledPath = p.join(stagingDir, '${archive.id}.$extension');
    final out = File(assembledPath).openWrite();
    try {
      for (final partPath in partPaths) {
        await for (final chunk in File(partPath).openRead()) {
          out.add(chunk);
        }
      }
      await out.flush();
    } finally {
      await out.close();
    }
    return assembledPath;
  }

  /// Stream-decompresses a gzip file into a plain tar file next to it.
  /// The transform processes the input in chunks, so memory stays bounded
  /// regardless of archive size; the decompressed tar lives in staging and
  /// is dropped with the staging directory after the swap.
  Future<String> _gunzipToFile(String gzPath, String stagingDir) async {
    final tarPath = p.join(stagingDir, '${p.basename(gzPath)}.tar');
    final out = File(tarPath).openWrite();
    try {
      await for (final chunk in File(gzPath).openRead().transform(gzip.decoder)) {
        out.add(chunk);
      }
      await out.flush();
    } catch (error) {
      throw PackInstallException('Invalid gzip archive $gzPath: $error');
    } finally {
      await out.close();
    }
    return tarPath;
  }

  Map<String, TarExtractedFile> _extractZip(
    String archivePath,
    String outputDir,
    Set<String> members,
  ) {
    final bytes = File(archivePath).readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(bytes);
    final result = <String, TarExtractedFile>{};
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final name = entry.name.replaceAll('\\', '/');
      if (!members.contains(name)) continue;
      final data = entry.readBytes();
      if (data == null) continue;
      final target = p.join(outputDir, name);
      final file = File(target);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(data, flush: true);
      result[name] = TarExtractedFile(
        archivePath: name,
        outputPath: target,
        sizeBytes: data.length,
        sha256: sha256Bytes(data),
      );
    }
    return result;
  }

  /// Deletes the files owned by [pack] (targets from archives and direct
  /// files). Bundled packs and the user database are never touched.
  Future<void> removePackFiles(Pack pack) async {
    if (pack.bundled) return;
    final targets = <String>{
      for (final archive in pack.archives)
        for (final member in archive.members) member.targetPath,
      for (final file in pack.files) file.targetPath,
    };
    for (final target in targets) {
      if (target == 'liveflow.db' || target.endsWith('/liveflow.db')) continue;
      final file = File(p.join(dataRoot, target));
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {}
      }
    }
  }

  void _deleteDirectory(Directory dir) {
    if (dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}
