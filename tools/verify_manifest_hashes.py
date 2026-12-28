#!/usr/bin/env python3
"""Verify LiveFlow pack manifest hashes against local archive files.

Guards against the assets-v1 inconsistency class (manifest member hashes
recorded from a different build than the files packed into the release
tars): the app's PackInstaller verifies every part and every member
against this manifest and refuses the whole install on any mismatch.

For every pack with archives it checks, using the files found in
--archives-dir (file names exactly as in the manifest, e.g.
liveflow-storage.tar, liveflow-models-llm.tar.part-aa):

  1. each part: size + SHA-256 against the manifest part entry,
  2. the assembled tar: every declared member's size + SHA-256,
  3. members missing from the tar are failures; undeclared tar entries
     are reported as warnings (the installer ignores them).

Packs whose part files are absent are reported as SKIP (exit stays 0)
unless --require-all is given. Exit code 1 on any FAIL.

Usage:
  python3 tools/verify_manifest_hashes.py --archives-dir /path/to/parts
  python3 tools/verify_manifest_hashes.py --archives-dir . --pack db.content --require-all

Stdlib only. Needs temporary disk space up to the largest assembled tar
in the archives dir (the assembled copy is deleted after each pack).
"""
import argparse
import hashlib
import json
import os
import sys
import tarfile

CHUNK = 1024 * 1024


def sha256_stream(read_chunk):
    h = hashlib.sha256()
    size = 0
    while True:
        chunk = read_chunk()
        if not chunk:
            break
        h.update(chunk)
        size += len(chunk)
    return size, h.hexdigest()


def sha256_file(path):
    with open(path, "rb") as f:
        return sha256_stream(lambda: f.read(CHUNK))


def norm(name):
    while name.startswith("./"):
        name = name[2:]
    return name


def verify_pack(pack, archives_dir):
    """Returns (status, lines): status in OK/FAIL/SKIP."""
    lines = []
    failures = 0
    for archive in pack.get("archives", []):
        part_paths = []
        missing = []
        for part in archive["parts"]:
            candidate = os.path.join(archives_dir, part["name"])
            if os.path.isfile(candidate):
                part_paths.append(candidate)
            else:
                missing.append(part["name"])
        if missing:
            return "SKIP", [f"  SKIP {pack['id']}/{archive['id']}: "
                            f"missing part file(s): {', '.join(missing)}"]
        for part, path in zip(archive["parts"], part_paths):
            size, digest = sha256_file(path)
            ok = size == part["size_bytes"] and digest == part["sha256"]
            if not ok:
                failures += 1
            lines.append(
                f"  {'OK  ' if ok else 'FAIL'} part {part['name']}: "
                f"size {size} (manifest {part['size_bytes']}), "
                f"sha256 {digest[:16]}... (manifest {part['sha256'][:16]}...)")
        # Assemble (single part is used in place).
        assembled = None
        tar_path = part_paths[0]
        if len(part_paths) > 1:
            assembled = os.path.join(
                archives_dir, f".assembled-{archive['id']}.tar")
            with open(assembled, "wb") as out:
                for path in part_paths:
                    with open(path, "rb") as f:
                        while True:
                            chunk = f.read(CHUNK)
                            if not chunk:
                                break
                            out.write(chunk)
            tar_path = assembled
        try:
            expected = {m["archive_path"]: m for m in archive.get("members", [])}
            seen = set()
            with tarfile.open(tar_path, mode="r:*") as tf:
                for member in tf:
                    if not member.isfile():
                        continue
                    name = norm(member.name)
                    fobj = tf.extractfile(member)
                    size, digest = sha256_stream(lambda: fobj.read(CHUNK))
                    seen.add(name)
                    exp = expected.get(name)
                    if exp is None:
                        lines.append(f"  WARN member {name}: not declared "
                                     f"in manifest (installer ignores it)")
                        continue
                    ok = (size == exp["size_bytes"]
                          and digest == exp["sha256"])
                    if not ok:
                        failures += 1
                    lines.append(
                        f"  {'OK  ' if ok else 'FAIL'} member {name}: "
                        f"size {size} (manifest {exp['size_bytes']}), "
                        f"sha256 {digest[:16]}... "
                        f"(manifest {exp['sha256'][:16]}...)")
            for name in expected:
                if name not in seen:
                    failures += 1
                    lines.append(f"  FAIL member {name}: missing in tar")
        finally:
            if assembled:
                try:
                    os.remove(assembled)
                except OSError:
                    pass
    return ("FAIL" if failures else "OK"), lines


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    here = os.path.dirname(os.path.abspath(__file__))
    default_manifest = os.path.join(
        here, "..", "app", "assets", "data", "liveflow_manifest.json")
    parser.add_argument("--manifest", default=default_manifest)
    parser.add_argument("--archives-dir", required=True,
                        help="directory containing the archive part files")
    parser.add_argument("--pack", action="append", dest="packs",
                        help="only check this pack id (repeatable)")
    parser.add_argument("--require-all", action="store_true",
                        help="treat SKIP (missing part files) as failure")
    args = parser.parse_args()

    with open(args.manifest) as f:
        manifest = json.load(f)

    any_fail = False
    for pack in manifest["packs"]:
        if not pack.get("archives"):
            continue
        if args.packs and pack["id"] not in args.packs:
            continue
        status, lines = verify_pack(pack, args.archives_dir)
        print(f"[{status}] {pack['id']}")
        for line in lines:
            print(line)
        if status == "FAIL" or (status == "SKIP" and args.require_all):
            any_fail = True
    print("RESULT:", "FAIL" if any_fail else "OK")
    return 1 if any_fail else 0


if __name__ == "__main__":
    sys.exit(main())
