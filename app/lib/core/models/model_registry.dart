import 'dart:convert';

import 'package:flutter/services.dart';

/// One downloadable local LLM from `assets/data/model_registry.json`.
///
/// All sizes are decimal megabytes as published by the model source; the
/// compatibility engine ([ModelCompatibilityEngine]) derives the runtime
/// footprint from these planning values.
class ModelSpec {
  const ModelSpec({
    required this.id,
    required this.name,
    required this.family,
    required this.tier,
    required this.fileSizeMb,
    required this.minFreeRamMb,
    required this.recommendedTotalRamMb,
    required this.ctxDefault,
    required this.ctxOptions,
    required this.quant,
    required this.kvBytesPerToken,
    required this.runtimeOverheadMb,
    required this.osAudioBufferMb,
    required this.downloadUrls,
    required this.sha256,
    required this.fileName,
    required this.license,
    required this.source,
    this.packId,
    this.archiveFormat,
    this.archiveMember,
    this.deviceClass,
  });

  final String id;
  final String name;
  final String family;

  /// Size tier inside the registry (`ultra_light`, `light`, `balanced`,
  /// `large`; optional tiers may add their own label).
  final String tier;

  final double fileSizeMb;
  final int minFreeRamMb;
  final int recommendedTotalRamMb;
  final int ctxDefault;
  final List<int> ctxOptions;
  final String quant;

  /// KV-cache growth per context token, in MB (planning value per model).
  final double kvBytesPerToken;

  final double runtimeOverheadMb;
  final double osAudioBufferMb;
  final List<String> downloadUrls;
  final String sha256;
  final String fileName;
  final String license;
  final String source;

  /// Manifest pack that delivers this model, or null for a direct download.
  final String? packId;
  final String? archiveFormat;
  final String? archiveMember;

  /// Device-class label for optional tiers (e.g. `12 GB RAM class`).
  final String? deviceClass;

  /// True when the GGUF file is fetched directly over HTTP instead of being
  /// delivered inside a manifest pack archive.
  bool get isDirectDownload => packId == null;

  factory ModelSpec.fromJson(Map<String, dynamic> json) {
    return ModelSpec(
      id: json['id'] as String,
      name: json['name'] as String,
      family: json['family'] as String,
      tier: json['tier'] as String,
      fileSizeMb: (json['file_size_mb'] as num).toDouble(),
      minFreeRamMb: (json['min_free_ram_mb'] as num).toInt(),
      recommendedTotalRamMb: (json['recommended_total_ram_mb'] as num).toInt(),
      ctxDefault: (json['ctx_default'] as num).toInt(),
      ctxOptions: [
        for (final value in json['ctx_options'] as List<dynamic>)
          (value as num).toInt(),
      ],
      quant: json['quant'] as String,
      kvBytesPerToken: (json['kv_bytes_per_token'] as num).toDouble(),
      runtimeOverheadMb: (json['runtime_overhead_mb'] as num).toDouble(),
      osAudioBufferMb: (json['os_audio_buffer_mb'] as num).toDouble(),
      downloadUrls: [
        for (final value in json['download_urls'] as List<dynamic>)
          value as String,
      ],
      sha256: json['sha256'] as String,
      fileName: json['file_name'] as String,
      license: json['license'] as String,
      source: json['source'] as String,
      packId: json['pack_id'] as String?,
      archiveFormat: json['archive_format'] as String?,
      archiveMember: json['archive_member'] as String?,
      deviceClass: json['device_class'] as String?,
    );
  }
}

/// The bundled model catalogue.
///
/// [all] is the default line-up shown in the model picker. Larger optional
/// tiers (currently the 8B class) ship in the same data file under
/// `optional_models`: they are fully described and resolvable via [byId],
/// but are not part of the default line-up.
class ModelRegistry {
  const ModelRegistry({
    required this.models,
    this.optionalModels = const [],
  });

  final List<ModelSpec> models;
  final List<ModelSpec> optionalModels;

  /// The default line-up, in registry order (smallest tier first).
  List<ModelSpec> get all => models;

  /// Optional tiers beyond the default line-up (e.g. the 8B class).
  List<ModelSpec> get optional => optionalModels;

  ModelSpec? byId(String? id) {
    if (id == null) return null;
    for (final model in models) {
      if (model.id == id) return model;
    }
    for (final model in optionalModels) {
      if (model.id == id) return model;
    }
    return null;
  }

  factory ModelRegistry.fromJson(Map<String, dynamic> json) {
    List<ModelSpec> parseList(Object? raw) => [
          for (final entry in raw as List<dynamic>? ?? const [])
            ModelSpec.fromJson(entry as Map<String, dynamic>),
        ];
    return ModelRegistry(
      models: parseList(json['models']),
      optionalModels: parseList(json['optional_models']),
    );
  }

  static Future<ModelRegistry> load({AssetBundle? bundle}) async {
    final raw = await (bundle ?? rootBundle)
        .loadString('assets/data/model_registry.json');
    return ModelRegistry.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }
}
