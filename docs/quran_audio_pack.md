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
