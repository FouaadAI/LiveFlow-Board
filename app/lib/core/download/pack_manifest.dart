import 'dart:convert';

class PackManifestException implements Exception {
  PackManifestException(this.message);

  final String message;

  @override
  String toString() => 'PackManifestException($message)';
}

final RegExp _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');
final RegExp _packIdPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{2,63}$');

const Set<String> packChannels = {'manifest', 'models', 'databases', 'packs'};
const Set<String> packTypes = {'database', 'model', 'voice', 'pack', 'schema', 'runtime', 'audio'};
const Set<String> archiveFormats = {'tar', 'tar.gz', 'tgz', 'zip'};

/// Content areas that ship as per-language packs (Fouaad's language-pack
/// programme, 2026-12-28). A pack carrying a `content_area` is a language
/// pack: its id must be `<content_area>.<lang>` and its database lands in
/// `databases/lang/` (see docs/language_content_progress.md).
const Set<String> contentAreas = {'recipes', 'quran', 'adhkar', 'kids'};

/// The 40 shipped app languages in normalized pack form (lowercase, `-`
/// separator) — mirrors `assets/data/i18n.json` (`en-GB` becomes `en-gb`).
const Set<String> packLanguages = {
  'ar', 'bg', 'bn', 'cs', 'da', 'de', 'el', 'en', 'en-gb', 'es', 'fa', 'fi',
  'fr', 'he', 'hi', 'hr', 'hu', 'id', 'it', 'ja', 'ko', 'ms', 'nl', 'no',
  'pl', 'pt', 'ro', 'ru', 'sk', 'sr', 'sv', 'sw', 'ta', 'te', 'th', 'tr',
  'uk', 'ur', 'vi', 'zh',
};

class ArchivePart {
  const ArchivePart({
    required this.name,
    required this.urls,
    required this.sizeBytes,
    required this.sha256,
  });

  final String name;
  final List<String> urls;
  final int sizeBytes;
  final String sha256;

  factory ArchivePart.fromJson(Map<String, dynamic> json) {
    final urls = (json['urls'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    if (urls.isEmpty) {
      throw PackManifestException('Archive part "${json['name']}" has no URLs');
    }
    return ArchivePart(
      name: _requireString(json, 'name'),
      urls: urls,
      sizeBytes: _requireInt(json, 'size_bytes'),
      sha256: _requireSha(json, 'sha256'),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'urls': urls,
        'size_bytes': sizeBytes,
        'sha256': sha256,
      };
}

class ArchiveMember {
  const ArchiveMember({
    required this.archivePath,
    required this.targetPath,
    required this.sizeBytes,
    required this.sha256,
  });

  final String archivePath;
  final String targetPath;
  final int sizeBytes;
  final String sha256;

  factory ArchiveMember.fromJson(Map<String, dynamic> json) {
    final archivePath = _requireString(json, 'archive_path');
    final targetPath = _requireString(json, 'target_path');
    _assertSafeRelativePath(archivePath, 'archive_path');
    _assertSafeRelativePath(targetPath, 'target_path');
    return ArchiveMember(
      archivePath: archivePath,
      targetPath: targetPath,
      sizeBytes: _requireInt(json, 'size_bytes'),
      sha256: _requireSha(json, 'sha256'),
    );
  }

  Map<String, dynamic> toJson() => {
        'archive_path': archivePath,
        'target_path': targetPath,
        'size_bytes': sizeBytes,
        'sha256': sha256,
      };
}

class PackArchive {
  const PackArchive({
    required this.id,
    required this.format,
    required this.parts,
    required this.members,
  });

  final String id;
  final String format;
  final List<ArchivePart> parts;
  final List<ArchiveMember> members;

  factory PackArchive.fromJson(Map<String, dynamic> json) {
    final format = _requireString(json, 'format');
    if (!archiveFormats.contains(format)) {
      throw PackManifestException('Unsupported archive format "$format"');
    }
    final parts = (json['parts'] as List<dynamic>? ?? const [])
        .map((e) => ArchivePart.fromJson(e as Map<String, dynamic>))
        .toList();
    if (parts.isEmpty) {
      throw PackManifestException('Archive "${json['id']}" has no parts');
    }
    final members = (json['members'] as List<dynamic>? ?? const [])
        .map((e) => ArchiveMember.fromJson(e as Map<String, dynamic>))
        .toList();
    if (members.isEmpty) {
      throw PackManifestException('Archive "${json['id']}" has no members');
    }
    return PackArchive(
      id: _requireString(json, 'id'),
      format: format,
      parts: parts,
      members: members,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'format': format,
        'parts': parts.map((e) => e.toJson()).toList(),
        'members': members.map((e) => e.toJson()).toList(),
      };
}

class DirectFile {
  const DirectFile({
    required this.targetPath,
    required this.urls,
    required this.sizeBytes,
    required this.sha256,
  });

  final String targetPath;
  final List<String> urls;
  final int sizeBytes;
  final String sha256;

  factory DirectFile.fromJson(Map<String, dynamic> json) {
    final targetPath = _requireString(json, 'target_path');
    _assertSafeRelativePath(targetPath, 'target_path');
    final urls = (json['urls'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    if (urls.isEmpty) {
      throw PackManifestException('Direct file "$targetPath" has no URLs');
    }
    return DirectFile(
      targetPath: targetPath,
      urls: urls,
      sizeBytes: _requireInt(json, 'size_bytes'),
      sha256: _requireSha(json, 'sha256'),
    );
  }

  Map<String, dynamic> toJson() => {
        'target_path': targetPath,
        'urls': urls,
        'size_bytes': sizeBytes,
        'sha256': sha256,
      };
}

/// Optional metadata for `type: audio` packs (for example Quran recitation).
///
/// The static manifest only carries the descriptor; individual audio files are
/// resolved from `sacred_islam.db` segments and verified against a separate
/// SHA-256 hash manifest (`reciter_id -> {rel_path: {sha256, size_bytes}}`).
class AudioPackSpec {
  const AudioPackSpec({
    required this.reciterId,
    this.segmentCount = 0,
    this.pathPrefix = '',
    this.hashManifest = '',
    this.urlTemplate = '{base_url}/{file_rel_path}',
    this.defaultMirrors = const [],
    this.sourceConfigured = false,
  });

  final String reciterId;
  final int segmentCount;
  final String pathPrefix;
  final String hashManifest;
  final String urlTemplate;
  final List<String> defaultMirrors;
  final bool sourceConfigured;

  factory AudioPackSpec.fromJson(Map<String, dynamic> json) => AudioPackSpec(
        reciterId: (json['reciter_id'] as String?) ?? 'ar.alafasy',
        segmentCount: (json['segment_count'] as num?)?.toInt() ?? 0,
        pathPrefix: (json['path_prefix'] as String?) ?? '',
        hashManifest: (json['hash_manifest'] as String?) ?? '',
        urlTemplate: (json['url_template'] as String?) ?? '{base_url}/{file_rel_path}',
        defaultMirrors: (json['default_mirrors'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList(),
        sourceConfigured: json['source_configured'] == true,
      );

  Map<String, dynamic> toJson() => {
        'reciter_id': reciterId,
        'segment_count': segmentCount,
        'path_prefix': pathPrefix,
        'hash_manifest': hashManifest,
        'url_template': urlTemplate,
        'default_mirrors': defaultMirrors,
        'source_configured': sourceConfigured,
      };
}

class Pack {
  const Pack({
    required this.id,
    required this.type,
    required this.channel,
    required this.version,
    required this.title,
    required this.description,
    required this.sizeBytes,
    required this.minFreeStorageMb,
    required this.minFreeRamMb,
    required this.changelog,
    required this.bundled,
    required this.requires,
    required this.archives,
    required this.files,
    this.audio,
    this.lang,
    this.contentArea,
    this.titles = const {},
  });

  final String id;
  final String type;
  final String channel;
  final String version;
  final String title;
  final String description;
  final int sizeBytes;
  final int minFreeStorageMb;
  final int minFreeRamMb;
  final String changelog;
  final bool bundled;
  final List<String> requires;
  final List<PackArchive> archives;
  final List<DirectFile> files;
  final AudioPackSpec? audio;

  /// Normalized language code of a language pack (`recipes.ar` -> `ar`),
  /// null for ordinary packs. Only valid together with [contentArea].
  final String? lang;

  /// Content area of a language pack (one of [contentAreas]), null for
  /// ordinary packs.
  final String? contentArea;

  /// Localized pack titles by app language code (additive, manifest
  /// schema 1 — same pattern as `lang`/`content_area`/`audio`).
  /// [title] stays the canonical English title; this map only carries
  /// display localizations. Keys are app language codes as in
  /// `assets/data/i18n.json` (`en-GB` style); values are non-empty.
  /// An empty map means "no localizations shipped" — [titleFor] then
  /// always returns the canonical [title].
  final Map<String, String> titles;

  /// Display title for the app language [lang]. Resolution order
  /// (documented in docs/pack_manifest_schema.json): exact language
  /// code (case/`_` normalized) -> base language (`de-DE` -> `de`) ->
  /// the `en` entry of [titles] -> the canonical English [title].
  /// The fallback only fires when a localization is genuinely
  /// missing; the shipped manifest carries all 40 languages per pack
  /// (proven by test), so in practice step 1 always hits.
  String titleFor(String lang) {
    if (titles.isEmpty) return title;
    final norm = lang.trim().toLowerCase().replaceAll('_', '-');
    if (norm.isNotEmpty) {
      for (final entry in titles.entries) {
        if (entry.key.toLowerCase().replaceAll('_', '-') == norm) {
          return entry.value;
        }
      }
      final base = norm.split('-').first;
      if (base != norm) {
        for (final entry in titles.entries) {
          if (entry.key.toLowerCase().replaceAll('_', '-') == base) {
            return entry.value;
          }
        }
      }
    }
    return titles['en'] ?? title;
  }

  bool get isLanguagePack => contentArea != null;

  bool get hasDownloadPayload =>
      archives.isNotEmpty || files.isNotEmpty || (audio != null && audio!.reciterId.isNotEmpty);

  /// True for a Quran-audio descriptor pack: `type: audio` WITH an
  /// [audio] block. The descriptor carries the reciter metadata and
  /// drives the lazy per-file mirror download (no archive payload).
  bool get isAudioDescriptorPack => type == 'audio' && audio != null;

  /// True for a Quran-audio archive pack: `type: audio` WITHOUT an
  /// [audio] block but with archives — the complete recitation as one
  /// hash-verified archive, installed by the pack installer. Keeping
  /// the two shapes apart is what lets the archive exist next to the
  /// descriptor (see docs/quran_audio_pack.md).
  bool get isAudioArchivePack =>
      type == 'audio' && audio == null && archives.isNotEmpty;

  /// The reciter slug of a Quran-audio pack id: `quran.audio.<slug>`
  /// for a descriptor pack, `quran.audio.<slug>.archive` for its
  /// archive pack; null for any other pack. The slug is the pack-id
  /// segment, NOT the reciter id (`ar.alafasy` -> slug `alafasy`).
  String? get audioReciterSlug {
    if (type != 'audio') return null;
    const prefix = 'quran.audio.';
    if (!id.startsWith(prefix)) return null;
    var rest = id.substring(prefix.length);
    if (rest.endsWith('.archive')) {
      rest = rest.substring(0, rest.length - '.archive'.length);
    }
    if (rest.isEmpty || rest.contains('.')) return null;
    return rest;
  }

  /// The reciter this audio pack serves (`ar.alafasy`, …), or null for
  /// non-audio packs. Descriptor packs declare it in their [audio]
  /// block; archive packs carry it in their members' target paths
  /// (`quran/audio/<reciter_id>/…`), which is where the installer
  /// actually places the files — so the archive's reciter is read from
  /// its own payload description, not from a naming convention.
  String? get audioReciterId {
    if (isAudioDescriptorPack) return audio!.reciterId;
    if (isAudioArchivePack) {
      for (final archive in archives) {
        for (final member in archive.members) {
          final parts = member.targetPath.replaceAll('\\', '/').split('/');
          if (parts.length >= 3 && parts[0] == 'quran' && parts[1] == 'audio') {
            return parts[2];
          }
        }
      }
    }
    return null;
  }

  factory Pack.fromJson(Map<String, dynamic> json) {
    final id = _requireString(json, 'id');
    if (!_packIdPattern.hasMatch(id)) {
      throw PackManifestException('Invalid pack id "$id"');
    }
    final type = _requireString(json, 'type');
    if (!packTypes.contains(type)) {
      throw PackManifestException('Invalid pack type "$type" for $id');
    }
    final channel = _requireString(json, 'channel');
    if (!packChannels.contains(channel)) {
      throw PackManifestException('Invalid channel "$channel" for $id');
    }
    final lang = (json['lang'] as String?)?.trim().toLowerCase();
    final contentArea = (json['content_area'] as String?)?.trim().toLowerCase();
    if (contentArea != null) {
      if (!contentAreas.contains(contentArea)) {
        throw PackManifestException('Invalid content_area "$contentArea" for $id');
      }
      if (lang == null || !packLanguages.contains(lang)) {
        throw PackManifestException(
          'Language pack $id needs a valid "lang" (one of the 40 app languages)',
        );
      }
      if (id != '$contentArea.$lang') {
        throw PackManifestException(
          'Language pack id "$id" must be "$contentArea.$lang"',
        );
      }
    } else if (lang != null) {
      throw PackManifestException(
        'Pack $id carries "lang" without "content_area"',
      );
    }
    final titles = <String, String>{};
    final rawTitles = json['titles'];
    if (rawTitles != null) {
      if (rawTitles is! Map<String, dynamic>) {
        throw PackManifestException('Pack $id: "titles" must be an object');
      }
      for (final entry in rawTitles.entries) {
        final code =
            entry.key.trim().toLowerCase().replaceAll('_', '-');
        if (!packLanguages.contains(code)) {
          throw PackManifestException(
            'Pack $id: "titles" key "${entry.key}" is not one of the '
            '40 app languages',
          );
        }
        final value = entry.value;
        if (value is! String || value.trim().isEmpty) {
          throw PackManifestException(
            'Pack $id: "titles.${entry.key}" must be a non-empty string',
          );
        }
        titles[entry.key] = value;
      }
    }
    return Pack(
      id: id,
      type: type,
      channel: channel,
      version: _requireString(json, 'version'),
      title: _requireString(json, 'title'),
      description: (json['description'] as String?) ?? '',
      sizeBytes: _requireInt(json, 'size_bytes'),
      minFreeStorageMb: _requireInt(json, 'min_free_storage_mb'),
      minFreeRamMb: _requireInt(json, 'min_free_ram_mb'),
      changelog: (json['changelog'] as String?) ?? '',
      bundled: json['bundled'] == true,
      requires: (json['requires'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      archives: (json['archives'] as List<dynamic>? ?? const [])
          .map((e) => PackArchive.fromJson(e as Map<String, dynamic>))
          .toList(),
      files: (json['files'] as List<dynamic>? ?? const [])
          .map((e) => DirectFile.fromJson(e as Map<String, dynamic>))
          .toList(),
      audio: json['audio'] is Map<String, dynamic>
          ? AudioPackSpec.fromJson(json['audio'] as Map<String, dynamic>)
          : null,
      lang: lang,
      contentArea: contentArea,
      titles: titles,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'channel': channel,
        'version': version,
        'title': title,
        'description': description,
        'size_bytes': sizeBytes,
        'min_free_storage_mb': minFreeStorageMb,
        'min_free_ram_mb': minFreeRamMb,
        'changelog': changelog,
        'bundled': bundled,
        'requires': requires,
        'archives': archives.map((e) => e.toJson()).toList(),
        'files': files.map((e) => e.toJson()).toList(),
        if (audio != null) 'audio': audio!.toJson(),
        if (lang != null) 'lang': lang,
        if (contentArea != null) 'content_area': contentArea,
        if (titles.isNotEmpty) 'titles': titles,
      };
}

class PackManifest {
  const PackManifest({
    required this.schemaVersion,
    required this.manifestVersion,
    required this.generatedAt,
    required this.releaseTag,
    required this.channelVersions,
    required this.packs,
  });

  final int schemaVersion;
  final String manifestVersion;
  final String generatedAt;
  final String releaseTag;
  final Map<String, String> channelVersions;
  final List<Pack> packs;

  Pack? packById(String id) {
    for (final pack in packs) {
      if (pack.id == id) return pack;
    }
    return null;
  }

  /// All Quran-audio descriptor packs (lazy mirror download), in
  /// manifest order — one per reciter the manifest offers.
  List<Pack> get audioDescriptorPacks =>
      [for (final pack in packs) if (pack.isAudioDescriptorPack) pack];

  /// All Quran-audio archive packs (complete offline archive), in
  /// manifest order.
  List<Pack> get audioArchivePacks =>
      [for (final pack in packs) if (pack.isAudioArchivePack) pack];

  /// The descriptor pack serving [reciterId], or null when the
  /// manifest offers no lazy download for that reciter.
  Pack? audioDescriptorPackForReciter(String reciterId) {
    for (final pack in audioDescriptorPacks) {
      if (pack.audioReciterId == reciterId) return pack;
    }
    return null;
  }

  /// The archive pack serving [reciterId], or null when the manifest
  /// offers no complete archive for that reciter.
  Pack? audioArchivePackForReciter(String reciterId) {
    for (final pack in audioArchivePacks) {
      if (pack.audioReciterId == reciterId) return pack;
    }
    return null;
  }

  static PackManifest parse(String raw) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (error) {
      throw PackManifestException('Manifest is not valid JSON: $error');
    }
    if (decoded is! Map<String, dynamic>) {
      throw PackManifestException('Manifest root must be a JSON object');
    }
    return PackManifest.fromJson(decoded);
  }

  factory PackManifest.fromJson(Map<String, dynamic> json) {
    final schemaVersion = _requireInt(json, 'schema_version');
    if (schemaVersion != 1) {
      throw PackManifestException('Unsupported manifest schema_version $schemaVersion');
    }
    final rawChannels = json['channel_versions'];
    if (rawChannels is! Map<String, dynamic>) {
      throw PackManifestException('channel_versions missing');
    }
    final channels = <String, String>{};
    for (final channel in packChannels) {
      final value = rawChannels[channel];
      if (value is! String || value.isEmpty) {
        throw PackManifestException('channel_versions.$channel missing');
      }
      channels[channel] = value;
    }
    final rawPacks = json['packs'];
    if (rawPacks is! List<dynamic>) {
      throw PackManifestException('packs missing');
    }
    final packs = rawPacks
        .map((e) => Pack.fromJson(e as Map<String, dynamic>))
        .toList();
    final ids = <String>{};
    for (final pack in packs) {
      if (!ids.add(pack.id)) {
        throw PackManifestException('Duplicate pack id "${pack.id}"');
      }
    }
    return PackManifest(
      schemaVersion: schemaVersion,
      manifestVersion: _requireString(json, 'manifest_version'),
      generatedAt: _requireString(json, 'generated_at'),
      releaseTag: (json['release_tag'] as String?) ?? '',
      channelVersions: channels,
      packs: packs,
    );
  }

  Map<String, dynamic> toJson() => {
        'schema_version': schemaVersion,
        'manifest_version': manifestVersion,
        'generated_at': generatedAt,
        'release_tag': releaseTag,
        'channel_versions': channelVersions,
        'packs': packs.map((e) => e.toJson()).toList(),
      };
}

String _requireString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw PackManifestException('Missing or invalid "$key"');
  }
  return value;
}

int _requireInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! num || value < 0) {
    throw PackManifestException('Missing or invalid "$key"');
  }
  return value.toInt();
}

String _requireSha(Map<String, dynamic> json, String key) {
  final value = _requireString(json, key).toLowerCase();
  if (!_sha256Pattern.hasMatch(value)) {
    throw PackManifestException('Invalid SHA-256 in "$key"');
  }
  return value;
}

void _assertSafeRelativePath(String path, String field) {
  final normalized = path.replaceAll('\\', '/');
  if (normalized.startsWith('/') ||
      normalized.contains(':') ||
      normalized.split('/').any((part) => part == '..' || part == '.')) {
    throw PackManifestException('Unsafe path in $field: $path');
  }
}
