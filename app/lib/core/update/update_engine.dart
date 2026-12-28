import 'dart:async';

import 'package:http/http.dart' as http;

import '../device/device_probe.dart';
import '../download/pack_manifest.dart';

class UpdateException implements Exception {
  UpdateException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'UpdateException($message${statusCode != null ? ', HTTP $statusCode' : ''})';
}

class ManifestFetchResult {
  const ManifestFetchResult({
    required this.notModified,
    this.manifest,
    this.etag,
    this.rawBody,
  });

  final bool notModified;
  final PackManifest? manifest;
  final String? etag;
  final String? rawBody;
}

/// Fetches remote manifests with ETag / If-None-Match support (RFC 9110).
class UpdateService {
  UpdateService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  void close() => _client.close();

  Future<ManifestFetchResult> fetchManifest({
    required String url,
    String? etag,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw UpdateException('Invalid manifest URL: $url');
    }
    final request = http.Request('GET', uri);
    request.headers.addAll(headers);
    request.headers['Accept'] = 'application/json';
    if (etag != null && etag.isNotEmpty) {
      request.headers['If-None-Match'] = etag;
    }

    final http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(timeout);
    } on TimeoutException {
      throw UpdateException('Manifest request timed out');
    } catch (error) {
      throw UpdateException('Offline or network error: $error');
    }

    if (response.statusCode == 304) {
      await response.stream.drain<void>();
      return ManifestFetchResult(notModified: true, etag: etag);
    }
    final body = await response.stream.bytesToString();
    if (response.statusCode != 200) {
      throw UpdateException(
        'Manifest request failed with HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    final manifest = PackManifest.parse(body);
    return ManifestFetchResult(
      notModified: false,
      manifest: manifest,
      etag: response.headers['etag'],
      rawBody: body,
    );
  }
}

enum UpdateKind { newPack, update, upToDate }

class UpdateItem {
  const UpdateItem({
    required this.pack,
    required this.currentVersion,
    required this.kind,
    required this.storageOk,
    required this.ramOk,
    required this.requiresSatisfied,
    required this.missingRequirements,
    this.mirrorOk = true,
  });

  final Pack pack;
  final String? currentVersion;
  final UpdateKind kind;
  final bool storageOk;
  final bool ramOk;
  final bool requiresSatisfied;
  final List<String> missingRequirements;

  /// False only for lazy audio packs (per-file downloads) when no Quran
  /// audio mirror is configured: installing would fail immediately with
  /// AUDIO_SOURCE_NOT_CONFIGURED, so the pack is blocked up front instead.
  final bool mirrorOk;

  bool get hasUpdate => kind != UpdateKind.upToDate;
  bool get canInstall => hasUpdate && storageOk && ramOk && requiresSatisfied && mirrorOk;

  String? get blockedReason {
    if (!hasUpdate) return null;
    if (!requiresSatisfied) return 'requires';
    if (!mirrorOk) return 'mirror';
    if (!storageOk) return 'storage';
    if (!ramOk) return 'ram';
    return null;
  }
}

class UpdatePlan {
  const UpdatePlan({
    required this.manifestVersion,
    required this.items,
    required this.channelVersions,
  });

  final String manifestVersion;
  final List<UpdateItem> items;
  final Map<String, String> channelVersions;

  List<UpdateItem> get updates => items.where((i) => i.hasUpdate).toList();

  bool get upToDate => updates.isEmpty;

  int get totalDownloadBytes =>
      updates.fold(0, (sum, item) => sum + item.pack.sizeBytes);

  int get totalStorageNeededMb =>
      updates.fold(0, (sum, item) => sum + item.pack.minFreeStorageMb);

  List<UpdateItem> updatesForChannel(String channel) =>
      updates.where((item) => item.pack.channel == channel).toList();

  Map<String, int> get updateCountByChannel => {
        for (final channel in packChannels)
          channel: updatesForChannel(channel).length,
      };
}

/// Compares dotted versions numerically ("1.10.0" > "1.9.0"). Falls back to
/// lexicographic comparison when a segment is not numeric.
int compareVersions(String a, String b) {
  final left = a.split('.');
  final right = b.split('.');
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : '0';
    final r = i < right.length ? right[i] : '0';
    final ln = int.tryParse(l);
    final rn = int.tryParse(r);
    if (ln != null && rn != null) {
      final cmp = ln.compareTo(rn);
      if (cmp != 0) return cmp;
    } else {
      final cmp = l.compareTo(r);
      if (cmp != 0) return cmp;
    }
  }
  return 0;
}

/// Computes the update plan between a remote manifest and the installed packs.
class UpdateEngine {
  UpdatePlan diff({
    required PackManifest remote,
    required Map<String, String> installedVersions,
    required DeviceSpecs device,
    bool quranAudioMirrorConfigured = true,
  }) {
    final effectiveInstalled = <String, String>{
      ...installedVersions,
      for (final pack in remote.packs.where((p) => p.bundled))
        pack.id: pack.version,
    };

    final items = <UpdateItem>[];
    for (final pack in remote.packs) {
      final current = effectiveInstalled[pack.id];
      final UpdateKind kind;
      if (pack.bundled) {
        kind = UpdateKind.upToDate;
      } else if (current == null) {
        kind = UpdateKind.newPack;
      } else if (compareVersions(pack.version, current) > 0) {
        kind = UpdateKind.update;
      } else {
        kind = UpdateKind.upToDate;
      }

      final missing = pack.requires
          .where((req) => !effectiveInstalled.containsKey(req))
          .toList();
      final storageOk = device.freeStorageMb >= pack.minFreeStorageMb;
      final ramOk = pack.minFreeRamMb <= 0 || device.availableRamMb >= pack.minFreeRamMb;
      // Lazy audio packs download per file from a Quran audio mirror; with
      // no mirror configured they can only fail, so block them up front.
      // Archive packs (audio == null) install via the PackInstaller and are
      // unaffected.
      final mirrorOk = pack.audio == null || quranAudioMirrorConfigured;

      items.add(UpdateItem(
        pack: pack,
        currentVersion: current,
        kind: kind,
        storageOk: storageOk,
        ramOk: ramOk,
        requiresSatisfied: missing.isEmpty,
        missingRequirements: missing,
        mirrorOk: mirrorOk,
      ));
    }

    return UpdatePlan(
      manifestVersion: remote.manifestVersion,
      items: items,
      channelVersions: remote.channelVersions,
    );
  }
}
