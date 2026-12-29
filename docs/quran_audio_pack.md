# Quran audio (Al-Afasy) — pack concept

Status: Runde 2, 2026-12-27. Code: `app/lib/core/audio/quran_audio_service.dart`,
`app/lib/core/download/pack_installer.dart`, `app/lib/core/services/app_services.dart`.

## Starting point

`sacred_islam.db` carries 149,664 audio segments; for the reciter
`ar.alafasy` there are 6,236 ayah files with relative paths like
`quran/audio/ar.alafasy/2/ayat255.mp3`. No audio bytes ship anywhere yet:
the bundled manifest's `quran.audio.alafasy` entry is a descriptor only
(`default_mirrors: []`, `source_configured: false`, `size_bytes: 0`).

Two delivery paths exist by design and stay side by side:

| Path | Mechanism | Use |
|---|---|---|
| **Archive pack** (this concept) | `PackInstaller`: tar parts from a GitHub release, per-member SHA-256 verification, staging + atomic swap | Bulk-install the complete recitation once |
| **Lazy per-file download** (unchanged) | `QuranAudioService.downloadSegments` via `DownloadManager`, hash-manifest-gated | Fill gaps / re-fetch single ayahs from a plain HTTP mirror |

## Routing constraint that shapes the design

`AppServices.installPack` sends every pack that has an `audio` block to
`QuranAudioService.installPack` (the lazy path). Only packs **without**
an audio block go through `PackInstaller`. Therefore the archive pack is
a **separate manifest pack**:

- id `quran.audio.alafasy.archive`, type `audio`, channel `packs`,
  `requires: ["db.content"]`, **no `audio` block**,
- the existing `quran.audio.alafasy` descriptor stays untouched and keeps
  driving the lazy path and the audio UI metadata.

## Archive layout

- One tar per part, parts filled sequentially in surah/ayah order
  (database order), each part below the GitHub release-asset limit:
  default cap 1,900 MiB (hard-checked < 2 GB by the build script).
- Tar member names are the database relative paths
  (`quran/audio/ar.alafasy/<surah>/<file>.mp3`); each member's
  `target_path` is identical, so installed files land exactly where
  `QuranAudioService.localPathFor` looks for them.
- Every part and every member carries size + SHA-256 in the manifest;
  `PackInstaller` verifies parts after download and members after
  extraction, installs into staging and swaps atomically (rollback on
  any failure).
- The hash manifest `afasy_manifest.json` ships **inside the pack** as a
  direct file with target `quran/afasy_manifest.json` — the path
  `QuranAudioService.hashManifestPath` reads — so after an archive
  install the lazy path can verify/repair single files without any
  separate manifest download.

## Hash manifest format

Same contract as `setup/preinstalled_afasy.py` (which the Dart loader
already mirrors). `QuranAudioService.loadHashManifest` accepts the
`segments` shape below (also a `files` key or a flat map):

```json
{
  "reciter": "ar.alafasy",
  "written_at": "2026-12-27T00:00:00Z",
  "count": 6236,
  "segments": {
    "quran/audio/ar.alafasy/1/ayat1.mp3": {"sha256": "<64 hex>", "size_bytes": 12345}
  },
  "offline_only": true
}
```

A template with placeholder values lives at
`tools/quran/afasy_manifest.template.json`. Downloads are refused when
an entry is missing (`AUDIO_HASH_MISSING`) — the manifest is the safety
anchor of both paths.

## Building the pack (Fouaad, local)

```powershell
python tools\quran\build_afasy_pack.py `
  --source D:\afasy_mp3 `
  --db D:\sacred_islam.db `
  --out D:\afasy_pack_out
```

`--source` must contain the tree `<source>\quran\audio\ar.alafasy\...`.
With `--db`, coverage is validated against all 6,236 database rows and
the build aborts on missing files (override: `--allow-incomplete`).
The script writes the tar parts, `afasy_manifest.json`, a ready-to-paste
`afasy_pack_entry.json` (the new pack object for
`app/assets/data/liveflow_manifest.json`) and `UPLOAD.md` with the exact
follow-up steps: create the `audio-v1` release, upload all parts + the
hash manifest as assets, paste the pack entry, bump `manifest_version`.

## Further reciters — the generic model (Phase 2, 2026-12-29)

Alafasy is no longer a special case in the code; it is the first
instance of a generic two-pack shape that any reciter can use:

- **Descriptor pack** `quran.audio.<slug>` (`type: audio` WITH an
  `audio` block): carries the reciter metadata (`reciter_id`,
  `segment_count`, `path_prefix`, `hash_manifest`, `url_template`) and
  drives the lazy per-file mirror download.
- **Archive pack** `quran.audio.<slug>.archive` (`type: audio`, NO
  `audio` block, with archives): the complete recitation as one
  hash-verified archive, installed by PackInstaller. Its reciter is
  read from its members' target paths (`quran/audio/<reciter_id>/…`),
  not from a naming convention.

`PackManifest.audioDescriptorPackForReciter(id)` /
`audioArchivePackForReciter(id)` resolve the pair for any reciter;
`Pack.audioReciterSlug` / `Pack.audioReciterId` expose the mapping.
The `audio` block is now also documented in
`docs/pack_manifest_schema.json` (`$defs/AudioPackSpec`, additive).

**Hash manifests are per reciter.** A pack's declared
`audio.hash_manifest` wins. The default reciter `ar.alafasy` keeps the
legacy path `quran/afasy_manifest.json` — a shipped contract (the
archive delivers exactly that file; the settings URL points at it).
Every other reciter resolves to
`quran/<reciter_id with non-alphanumerics as '_'>_manifest.json`
(e.g. `en.walk` → `quran/en_walk_manifest.json`), so reciters can
never collide on one manifest. `QuranAudioService` caches parsed
manifests per resolved path, and `removePackFiles` removes only the
removed reciter's tree + manifest. The settings hash-manifest URL
remains the DEFAULT reciter's URL; other reciters use a manifest that
is already on disk (delivered by their pack or placed by the user).

**Downloaded segments are an LRU cache, archive files are not.**
Mirror/lazy downloads land in the same `quran/audio/<reciter_id>/`
tree the archive installs into, so ownership is decided per file: a
file covered by an installed pack's member/direct-file list is pack
property and is never evicted; everything else is cache.
`AudioSegmentCache` tracks last-access times (downloads and playback
stamp them) and evicts least-recently-used segments once the total
passes the limit from Settings → Quran audio (default 500 MiB ≈ 60 %
of the complete Alafasy recitation; steps 100/250/500/1024/2048 MiB
or unlimited). The storage screen reports the cache separately from
pack storage, without double counting.

**What a new reciter still needs (NOT done in Phase 2):** segment
rows in `sacred_islam.db` (`quran_audio_segments` + `reciters`), the
audio files themselves, a hash manifest built from them, and — before
any distribution — a cleared redistribution licence for that
recitation. Phase 2 ships the model capability only; no new reciter
data, no new manifest entries, and no licence decisions were made.
The bundled manifest still contains exactly the Alafasy pair.

## Honest limits

- **GitHub releases cannot serve the lazy path.** Release assets are
  flat files; the per-file URL template needs paths containing `/`
  (`.../quran/audio/ar.alafasy/2/ayat255.mp3`), which asset names cannot
  contain. The lazy mirror therefore needs a plain static HTTP host for
  the loose MP3 tree (base URL entered under Settings > Quran audio).
  GitHub releases serve the archive pack only.
- The repository is private; release-asset URLs follow the same pattern
  as the existing `assets-v1` packs. Anonymous downloadability depends
  on the repo's visibility, as with the existing packs.
- No audio data is created or shipped by this concept — Fouaad packs his
  own MP3s locally with the build script.
- Total size depends on the MP3 bitrate of Fouaad's files; the script
  reports it and splits parts accordingly. Nothing is capped or
  re-encoded.
