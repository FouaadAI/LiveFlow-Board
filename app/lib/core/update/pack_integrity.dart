import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../download/pack_manifest.dart';

/// Outcome of verifying one installed pack against the manifest.
enum PackIntegrityStatus {
  /// Every expected file exists with the manifest's size and SHA-256.
  ok,

  /// A file exists but its size or hash differs from the manifest.
  mismatch,

  /// An expected file is not on disk at all.
  missing,

  /// The pack declares no verifiable files (bundled content, audio
  /// packs without member lists) — nothing to check against.
  notVerifiable,
}

class PackIntegrityResult {
  const PackIntegrityResult({
    required this.packId,
    required this.status,
    this.detail = '',
    this.checkedFiles = 0,
  });

  final String packId;
  final PackIntegrityStatus status;

  /// The target path that failed (for mismatch/missing), else empty.
  final String detail;

  /// How many files were hashed before the verdict.
  final int checkedFiles;
}

/// In-app integrity check for installed packs (final screen audit
/// A12): the installer verifies hashes at install time, but until now
/// nothing could detect later corruption or partial deletions. This
/// checker re-hashes every installed file the manifest describes —
/// archive members and direct files — and compares size + SHA-256
/// against the manifest, exactly like the install-time verification.
class PackIntegrityChecker {
  const PackIntegrityChecker({required this.dataRoot});

  final String dataRoot;

  Future<PackIntegrityResult> verify(Pack pack) async {
    final expected = <({String targetPath, int sizeBytes, String sha256})>[
      for (final file in pack.files)
        (
          targetPath: file.targetPath,
          sizeBytes: file.sizeBytes,
          sha256: file.sha256,
        ),
      for (final archive in pack.archives)
        for (final member in archive.members)
          (
            targetPath: member.targetPath,
            sizeBytes: member.sizeBytes,
            sha256: member.sha256,
          ),
    ];
    if (expected.isEmpty) {
      return PackIntegrityResult(
        packId: pack.id,
        status: PackIntegrityStatus.notVerifiable,
      );
    }
    var checked = 0;
    for (final entry in expected) {
      final file = File(p.join(dataRoot, entry.targetPath));
      if (!await file.exists()) {
        return PackIntegrityResult(
          packId: pack.id,
          status: PackIntegrityStatus.missing,
          detail: entry.targetPath,
          checkedFiles: checked,
        );
      }
      if (await file.length() != entry.sizeBytes) {
        return PackIntegrityResult(
          packId: pack.id,
          status: PackIntegrityStatus.mismatch,
          detail: entry.targetPath,
          checkedFiles: checked,
        );
      }
      final digest = await sha256.bind(file.openRead()).first;
      if (digest.toString() != entry.sha256.toLowerCase()) {
        return PackIntegrityResult(
          packId: pack.id,
          status: PackIntegrityStatus.mismatch,
          detail: entry.targetPath,
          checkedFiles: checked,
        );
      }
      checked++;
    }
    return PackIntegrityResult(
      packId: pack.id,
      status: PackIntegrityStatus.ok,
      checkedFiles: checked,
    );
  }

  /// Verifies several packs in order, one result per pack.
  Future<List<PackIntegrityResult>> verifyAll(List<Pack> packs) async {
    final results = <PackIntegrityResult>[];
    for (final pack in packs) {
      results.add(await verify(pack));
    }
    return results;
  }
}
