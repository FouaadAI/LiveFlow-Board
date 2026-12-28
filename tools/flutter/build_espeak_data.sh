#!/usr/bin/env bash
# build_espeak_data.sh — regenerates the espeak-ng data archive that
# is bundled as the single :native_piper asset
# (app/android/native_piper/src/main/assets/espeak-ng-data.zip).
#
# Why this exists: espeak-ng compiles its data (phontab/phondata, the
# per-language *_dict files, intonations) by running the freshly built
# host binary, and its CMake only does that in NON-cross builds
# (cmake/data.cmake is skipped when CMAKE_CROSSCOMPILING). The Android
# build therefore cannot produce the data; it is generated once on a
# host from the exact pinned espeak-ng commit that :native_piper links
# (212928b394a96e8fd2096616bfd54e17845c48f6, the pin libpiper v1.9.2
# uses) with libpiper's espeak-ng option set. The compiled data is
# platform independent for little-endian targets (x86_64 host ->
# arm64 device, both LE).
#
# The generated tree is packed into ONE zip archive (entries = the
# tree's relative paths, no leading directory) instead of being
# committed as 365 individual asset files: the project's upload path
# cannot transfer the individual binary files, while the single
# archive stays below its size limit and is uploaded as one file.
# At runtime PiperData.kt extracts the archive once into
# filesDir/espeak-ng-data (see docs/flutter_native_ai.md).
#
# Usage (Linux/macOS host with cmake, a C/C++ compiler, curl, unzip,
# python3):
#   bash tools/flutter/build_espeak_data.sh
# It replaces app/android/native_piper/src/main/assets/espeak-ng-data.zip
# and prints the archive size and SHA-256. When the espeak-ng pin
# changes, also bump STAMP_NAME in PiperData.kt so devices re-extract
# the new tree.
set -euo pipefail

ESPEAK_SHA=212928b394a96e8fd2096616bfd54e17845c48f6

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ASSETS_DIR="$REPO_ROOT/app/android/native_piper/src/main/assets"
ZIP_PATH="$ASSETS_DIR/espeak-ng-data.zip"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading espeak-ng @ $ESPEAK_SHA"
curl -sL -o "$WORK/espeak-ng.zip" \
    "https://github.com/espeak-ng/espeak-ng/archive/$ESPEAK_SHA.zip"
unzip -q "$WORK/espeak-ng.zip" -d "$WORK"
SRC="$WORK/espeak-ng-$ESPEAK_SHA"

echo "Configuring host build (libpiper option set)"
cmake -S "$SRC" -B "$WORK/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DUSE_ASYNC=OFF -DUSE_MBROLA=OFF -DUSE_LIBSONIC=OFF \
    -DUSE_LIBPCAUDIO=OFF -DUSE_KLATT=OFF -DUSE_SPEECHPLAYER=OFF \
    -DEXTRA_cmn=ON -DEXTRA_ru=ON \
    -DENABLE_TESTS=OFF

echo "Building (library + compiled data)"
cmake --build "$WORK/build" -j

test -f "$WORK/build/espeak-ng-data/phontab"
test -f "$WORK/build/espeak-ng-data/phondata"

echo "Packing data tree into $ZIP_PATH"
mkdir -p "$ASSETS_DIR"
# An earlier layout shipped the tree itself as assets; never leave it
# in place next to the archive (the build would bundle both).
rm -rf "$ASSETS_DIR/espeak-ng-data"
python3 - "$WORK/build/espeak-ng-data" "$ZIP_PATH" <<'PYEOF'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
entries = []
for root, dirs, files in os.walk(src):
    dirs.sort()
    for name in sorted(files):
        full = os.path.join(root, name)
        entries.append((full, os.path.relpath(full, src)))
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for full, arc in entries:
        info = zipfile.ZipInfo(arc, date_time=(2026, 12, 28, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        with open(full, "rb") as fh:
            z.writestr(info, fh.read())
print(f"packed {len(entries)} files")
PYEOF
ls -l "$ZIP_PATH"
sha256sum "$ZIP_PATH"
echo "Done. Upload the regenerated archive (binary, web UI) together with the pin change."
