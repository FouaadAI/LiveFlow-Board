#!/usr/bin/env bash
# build_espeak_data.sh — regenerates the espeak-ng-data tree that is
# bundled as :native_piper assets
# (app/android/native_piper/src/main/assets/espeak-ng-data).
#
# Why this exists: espeak-ng compiles its data (phontab/phondata, the
# per-language *_dict files, intonations) by running the freshly built
# host binary, and its CMake only does that in NON-cross builds
# (cmake/data.cmake is skipped when CMAKE_CROSSCOMPILING). The Android
# build therefore cannot produce the data; it is generated once on a
# host from the exact pinned espeak-ng commit that :native_piper links
# (212928b394a96e8fd2096616bfd54e17845c48f6, the pin libpiper v1.9.2
# uses) with libpiper's espeak-ng option set, and the resulting tree is
# committed as module assets. The compiled data is platform independent
# for little-endian targets (x86_64 host -> arm64 device, both LE).
#
# Usage (Linux/macOS host with cmake, a C/C++ compiler, curl, unzip):
#   bash tools/flutter/build_espeak_data.sh
# It replaces app/android/native_piper/src/main/assets/espeak-ng-data
# and prints the tree size. When the espeak-ng pin changes, also bump
# DATA_STAMP in PiperData.kt so devices re-extract the new tree.
set -euo pipefail

ESPEAK_SHA=212928b394a96e8fd2096616bfd54e17845c48f6

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ASSETS_DIR="$REPO_ROOT/app/android/native_piper/src/main/assets/espeak-ng-data"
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

echo "Installing data tree to $ASSETS_DIR"
rm -rf "$ASSETS_DIR"
mkdir -p "$(dirname "$ASSETS_DIR")"
cp -r "$WORK/build/espeak-ng-data" "$ASSETS_DIR"
du -sh "$ASSETS_DIR"
echo "Done. Commit the regenerated assets together with the pin change."
