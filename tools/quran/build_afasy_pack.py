#!/usr/bin/env python3
"""Build the Al-Afasy Quran audio archive pack for LiveFlow (Flutter app).

Run this locally (Windows/macOS/Linux, Python 3.10+, stdlib only) with your
own Al-Afasy MP3 files. It produces everything needed to publish the audio
as a GitHub-release archive pack that the app's PackInstaller can install:

  out/
    afasy-audio-001.tar        archive parts, each below the GitHub
    afasy-audio-002.tar        release-asset limit (default max 1900 MB)
    afasy_manifest.json        SHA-256 hash manifest (per-file entries)
    afasy_pack_entry.json      ready-to-paste pack object for
                               app/assets/data/liveflow_manifest.json
    UPLOAD.md                  the exact follow-up steps

Input layout: --source must contain the MP3 tree at the exact relative
paths stored in sacred_islam.db (quran_audio_segments.file_rel_path),
for example:

    <source>/quran/audio/ar.alafasy/2/ayat255.mp3

With --db <sacred_islam.db> the script validates coverage against the
database (every ar.alafasy row must exist as a file; the build aborts on
missing files unless --allow-incomplete is given). Files in --source that
the database does not reference are reported and excluded.

Design notes (see docs/quran_audio_pack.md):
  * The archive pack is a SEPARATE manifest pack
    (id "quran.audio.alafasy.archive", no "audio" block) because
    AppServices.installPack routes every pack WITH an audio block to the
    per-file lazy download; packs without one go through PackInstaller.
  * The existing "quran.audio.alafasy" descriptor pack (lazy per-file
    mirror download) stays untouched.
  * The hash manifest is shipped inside the pack as a direct file with
    target "quran/afasy_manifest.json" - exactly where QuranAudioService
    reads it - and can also be hosted separately for the lazy path.

No network access, no secrets. Tars are written deterministically
(sorted members, mtime 0, uid/gid 0, USTAR format).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import sqlite3
import sys
import tarfile
from datetime import datetime, timezone
from pathlib import Path

RECITER_ID = "ar.alafasy"
PATH_PREFIX = "quran/audio/ar.alafasy/"
HASH_MANIFEST_TARGET = "quran/afasy_manifest.json"
PACK_ID = "quran.audio.alafasy.archive"
GIB = 1024 * 1024 * 1024


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_db_rows(db_path: Path) -> list[str]:
    """Ordered file_rel_path rows for ar.alafasy from sacred_islam.db."""
    conn = sqlite3.connect("file:" + str(db_path) + "?mode=ro", uri=True)
    try:
        rows = conn.execute(
            "SELECT s.file_rel_path "
            "FROM quran_audio_segments s "
            "JOIN quran_ayahs a ON a.ayah_key = s.ayah_key "
            "WHERE s.reciter_id = ? "
            "ORDER BY a.surah_number, a.ayah_number",
            (RECITER_ID,),
        ).fetchall()
    finally:
        conn.close()
    return [str(r[0]).replace("\\", "/") for r in rows]


def collect_files(source: Path) -> dict[str, Path]:
    """All MP3s under source, keyed by their posix relative path."""
    found: dict[str, Path] = {}
    for path in sorted(source.rglob("*.mp3")):
        rel = path.relative_to(source).as_posix()
        found[rel] = path
    return found


def group_into_archives(
    entries: list[tuple[str, Path, int]],
    max_part_bytes: int,
) -> list[list[tuple[str, Path, int]]]:
    """Sequential grouping in DB order; a single file larger than the
    limit gets its own archive (and a warning by the caller)."""
    groups: list[list[tuple[str, Path, int]]] = []
    current: list[tuple[str, Path, int]] = []
    current_bytes = 0
    for entry in entries:
        size = entry[2]
        if current and current_bytes + size > max_part_bytes:
            groups.append(current)
            current = []
            current_bytes = 0
        current.append(entry)
        current_bytes += size
    if current:
        groups.append(current)
    return groups


def write_tar(members: list[tuple[str, Path, int]], out_path: Path) -> None:
    with tarfile.open(out_path, "w", format=tarfile.USTAR_FORMAT) as tar:
        for rel, path, _size in members:
            info = tar.gettarinfo(str(path), arcname=rel)
            info.mtime = 0
            info.uid = 0
            info.gid = 0
            info.uname = ""
            info.gname = ""
            with path.open("rb") as handle:
                tar.addfile(info, handle)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True,
                        help="Directory containing the MP3 tree "
                             "(<source>/quran/audio/ar.alafasy/...)")
    parser.add_argument("--out", required=True,
                        help="Output directory for tars and manifests")
    parser.add_argument("--db", default=None,
                        help="Optional sacred_islam.db for coverage "
                             "validation against quran_audio_segments")
    parser.add_argument("--release-tag", default="audio-v1",
                        help="GitHub release tag the assets will be "
                             "uploaded to (default: audio-v1)")
    parser.add_argument("--repo", default="FouaadAI/LiveFlow-Board",
                        help="GitHub repo slug for the download URLs")
    parser.add_argument("--version", default="1.0.0",
                        help="Version of the generated archive pack")
    parser.add_argument("--max-part-mb", type=int, default=1900,
                        help="Max size per tar part in MiB "
                             "(default 1900, safely below the 2 GB "
                             "GitHub release-asset limit)")
    parser.add_argument("--allow-incomplete", action="store_true",
                        help="Build even when DB rows are missing files")
    args = parser.parse_args()

    source = Path(args.source)
    out = Path(args.out)
    if not source.is_dir():
        print(f"error: --source {source} is not a directory", file=sys.stderr)
        return 2
    max_part_bytes = args.max_part_mb * 1024 * 1024
    if max_part_bytes >= 2 * GIB:
        print("error: --max-part-mb must stay below 2048 (GitHub asset "
              "limit is 2 GB per file)", file=sys.stderr)
        return 2

    found = collect_files(source)
    if not found:
        print(f"error: no MP3 files found under {source}", file=sys.stderr)
        return 2

    ordered: list[str]
    if args.db:
        rows = load_db_rows(Path(args.db))
        if not rows:
            print("error: no ar.alafasy rows found in --db", file=sys.stderr)
            return 2
        missing = [rel for rel in rows if rel not in found]
        extra = sorted(set(found) - set(rows))
        if extra:
            print(f"note: {len(extra)} file(s) not referenced by the DB "
                  "are excluded, e.g. " + ", ".join(extra[:5]))
        if missing:
            print(f"error: {len(missing)} DB segment(s) missing as files, "
                  "e.g. " + ", ".join(missing[:10]), file=sys.stderr)
            if not args.allow_incomplete:
                print("refusing to build an incomplete pack "
                      "(use --allow-incomplete to override)",
                      file=sys.stderr)
                return 1
        ordered = [rel for rel in rows if rel in found]
    else:
        ordered = sorted(found)
        print("note: no --db given; packing every MP3 found, sorted by "
              "path. Coverage against sacred_islam.db is NOT validated.")

    print(f"hashing {len(ordered)} files ...")
    entries: list[tuple[str, Path, int]] = []
    segments: dict[str, dict[str, object]] = {}
    total_bytes = 0
    for rel in ordered:
        path = found[rel]
        size = path.stat().st_size
        segments[rel] = {"sha256": sha256_file(path), "size_bytes": size}
        entries.append((rel, path, size))
        total_bytes += size

    groups = group_into_archives(entries, max_part_bytes)
    print(f"grouped into {len(groups)} archive(s), "
          f"{total_bytes / GIB:.2f} GiB total")

    out.mkdir(parents=True, exist_ok=True)
    base_url = (f"https://github.com/{args.repo}/releases/download/"
                f"{args.release_tag}")
    archives_json = []
    pack_size_bytes = 0
    for index, group in enumerate(groups, start=1):
        name = f"afasy-audio-{index:03d}.tar"
        tar_path = out / name
        write_tar(group, tar_path)
        tar_size = tar_path.stat().st_size
        tar_sha = sha256_file(tar_path)
        if tar_size >= 2 * GIB:
            print(f"error: {name} is {tar_size} bytes, over the 2 GB "
                  "GitHub asset limit; lower --max-part-mb",
                  file=sys.stderr)
            return 1
        pack_size_bytes += tar_size
        archives_json.append({
            "id": f"quran-audio-alafasy-{index:03d}",
            "format": "tar",
            "parts": [{
                "name": name,
                "urls": [f"{base_url}/{name}"],
                "size_bytes": tar_size,
                "sha256": tar_sha,
            }],
            "members": [{
                "archive_path": rel,
                "target_path": rel,
                "size_bytes": size,
                "sha256": segments[rel]["sha256"],
            } for rel, _path, size in group],
        })
        print(f"  {name}: {len(group)} files, {tar_size / (1024*1024):.1f} MiB")

    written_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    hash_manifest = {
        "reciter": RECITER_ID,
        "written_at": written_at,
        "count": len(segments),
        "segments": segments,
        "offline_only": True,
    }
    hash_manifest_path = out / "afasy_manifest.json"
    hash_manifest_path.write_text(
        json.dumps(hash_manifest, ensure_ascii=False, indent=1,
                   sort_keys=True),
        encoding="utf-8")
    manifest_size = hash_manifest_path.stat().st_size
    manifest_sha = sha256_file(hash_manifest_path)
    pack_size_bytes += manifest_size

    pack_entry = {
        "id": PACK_ID,
        "type": "audio",
        "channel": "packs",
        "version": args.version,
        "title": "Quran audio (Alafasy) - archive pack",
        "description": "Complete per-ayah MP3 recitation for ar.alafasy as "
                       "tar archives (PackInstaller). Installs the same "
                       "files the lazy per-file download would fetch, "
                       "plus the SHA-256 hash manifest.",
        "size_bytes": pack_size_bytes,
        "min_free_storage_mb": math.ceil(pack_size_bytes / (1024 * 1024)) + 256,
        "min_free_ram_mb": 0,
        "changelog": f"Archive pack built {written_at} from local MP3s "
                     f"({len(segments)} segments, {len(groups)} tar part(s)).",
        "bundled": False,
        "requires": ["db.content"],
        "archives": archives_json,
        "files": [{
            "target_path": HASH_MANIFEST_TARGET,
            "urls": [f"{base_url}/afasy_manifest.json"],
            "size_bytes": manifest_size,
            "sha256": manifest_sha,
        }],
    }
    (out / "afasy_pack_entry.json").write_text(
        json.dumps(pack_entry, ensure_ascii=False, indent=1),
        encoding="utf-8")

    upload = "\n".join([
        "# Al-Afasy archive pack - follow-up steps",
        "",
        f"Segments: {len(segments)} | Archives: {len(groups)} | "
        f"Total: {total_bytes / GIB:.2f} GiB",
        "",
        "1. Create the GitHub release (tag `" + args.release_tag + "`) in",
        f"   https://github.com/{args.repo}/releases and upload ALL files",
        "   from this output directory (the .tar parts and",
        "   afasy_manifest.json) as release assets.",
        "2. Paste the object from afasy_pack_entry.json into the `packs`",
        "   array of app/assets/data/liveflow_manifest.json (in addition",
        "   to the existing quran.audio.alafasy descriptor - do not",
        "   replace it) and bump manifest_version there.",
        "3. Rebuild the app / ship the updated bundled manifest.",
        "4. Optional (lazy per-file mirror): host the loose MP3 tree plus",
        "   afasy_manifest.json on any static HTTP host and enter its",
        "   base URL under Settings > Quran audio. GitHub release assets",
        "   cannot serve the per-file paths (asset names contain no '/').",
        "",
    ])
    (out / "UPLOAD.md").write_text(upload, encoding="utf-8")

    print(f"done. Outputs in {out}: "
          f"{len(groups)} tar part(s), afasy_manifest.json, "
          "afasy_pack_entry.json, UPLOAD.md")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
