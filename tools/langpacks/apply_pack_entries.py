#!/usr/bin/env python3
"""Merge the Stufe-0 language-pack entries into the real pack manifest.

Run this ONLY after the pack archives have actually been uploaded to the
family releases (lang-quran-v1, lang-adhkar-v1, lang-kids-v1) - the entries
point at those release URLs, and the app trusts the manifest.

    python3 tools/langpacks/apply_pack_entries.py \
        [--entries tools/langpacks/pack_entries.json] \
        [--manifest app/assets/data/liveflow_manifest.json] \
        [--manifest-version 2026.12.28.4] [--databases-version 1.1.0]

Idempotent: entries whose id already exists in the manifest are replaced,
new ones are appended (grouped quran, adhkar, kids). Bumps manifest_version,
channel_versions.manifest and channel_versions.databases and refreshes
generated_at (UTC). Writes the manifest back as indent=2 JSON.
"""
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--entries", default=str(Path(__file__).with_name("pack_entries.json")))
    ap.add_argument("--manifest", default="app/assets/data/liveflow_manifest.json")
    ap.add_argument("--manifest-version", default="2026.12.28.4")
    ap.add_argument("--databases-version", default="1.1.0")
    args = ap.parse_args()

    entries = json.loads(Path(args.entries).read_text(encoding="utf-8"))
    manifest_path = Path(args.manifest)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    by_id = {p["id"]: p for p in manifest["packs"]}
    order = []
    for pack in manifest["packs"]:
        order.append(pack["id"])
    for entry in entries:
        if entry["id"] not in by_id:
            order.append(entry["id"])
        by_id[entry["id"]] = entry
    manifest["packs"] = [by_id[i] for i in order]
    manifest["manifest_version"] = args.manifest_version
    manifest["channel_versions"]["manifest"] = args.manifest_version
    manifest["channel_versions"]["databases"] = args.databases_version
    manifest["generated_at"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    manifest_path.write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"{manifest_path}: {len(manifest['packs'])} packs, "
          f"manifest_version {args.manifest_version}, "
          f"databases channel {args.databases_version}")


if __name__ == "__main__":
    main()
