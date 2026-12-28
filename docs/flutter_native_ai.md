# Native AI (llama.cpp / whisper.cpp / Piper) — build notes

Status: Runde 2, 2026-12-27; Piper engine added 2026-12-28 (Change-Set
4b). This document is referenced by the CMakeLists of
`app/android/native_llama`, `app/android/native_whisper` and
`app/android/native_piper`.

## Layout

| Piece | Path |
|---|---|
| LLM JNI wrapper | `app/android/native_llama/src/main/cpp/lf_llama.cpp` (`.h`) |
| STT JNI wrapper | `app/android/native_whisper/src/main/cpp/lf_whisper.cpp` (`.h`) |
| TTS engine wrapper | `app/android/native_piper/src/main/cpp/lf_piper.cpp` (`.h`) → `libliveflow_piper.so` |
| JNI facade (dlopen) | `app/android/app/src/main/cpp/liveflow_ai.cpp` → `libliveflow_ai.so` |
| Kotlin bridge | `app/android/app/src/main/kotlin/com/fouaadai/liveflow/NativeAi.kt` |
| espeak data prep | `app/android/app/src/main/kotlin/com/fouaadai/liveflow/PiperData.kt` (extracts the bundled `espeak-ng-data.zip` asset once, publishes `ESPEAK_DATA_PATH`) |
| Vendored sources | `app/android/third_party/llama.cpp`, `app/android/third_party/whisper.cpp`, `app/android/third_party/piper1-gpl`, `app/android/third_party/espeak-ng`, `app/android/third_party/onnxruntime-android` (not in git; fetched, see below) |
| Fetch script | `tools/flutter/fetch_native_sources.ps1` |
| espeak data generator | `tools/flutter/build_espeak_data.sh` (host-only, see "Piper" below) |

The two engine modules build their engines statically into separate
shared libraries (`libliveflow_llama.so`, `libliveflow_whisper.so`) with
hidden symbols (`-Wl,--exclude-libs,ALL`), because llama.cpp and
whisper.cpp each carry their own ggml copy. The app module only builds
the small `liveflow_ai` facade, which dlopens the engine libraries at
runtime.

## Pinned versions

| Engine | Tag | Commit | Verified |
|---|---|---|---|
| llama.cpp | `v1.2.0` | `7b923e60af99239b876f33c192b736623ab573cf` | GitHub tags API + header check, 2026-12-27 |
| whisper.cpp | `v1.9.6` | `96ec4d9823e9d0211944172da35f9f29134af990` | GitHub tags API + header check, 2026-12-27 |
| piper1-gpl | `v1.9.2` | `d38c23a6bfcd8f35341a01f44136883a622402bd` | GitHub tags API + header check (`libpiper/include/piper.h`), 2026-12-28 |
| espeak-ng | — (commit pin) | `212928b394a96e8fd2096616bfd54e17845c48f6` | The pin libpiper v1.9.2's own build uses; header check (`src/include/espeak-ng/speak_lib.h`), 2026-12-28 |
| onnxruntime-android | `1.22.0` | Maven AAR SHA-256 `04a4617a…dbfe2` | libpiper's pinned onnxruntime version; AAR hash-checked by the fetch script, 2026-12-28 |

Every symbol and struct field used by `lf_llama.cpp` / `lf_whisper.cpp`
was checked against the pinned `include/llama.h` / `include/whisper.h`.

**API note (important):** at llama.cpp v1.2.0 the `llama_batch_ext_*`
functions and `llama_process()` used by `lf_llama.cpp` are the *current*
upstream API. The older `llama_batch_init` / `llama_batch_free` /
`llama_encode` / `llama_decode` are marked `DEPRECATED` in `llama.h`
("use llama_batch_ext_init instead" etc.), and `llama_model_params` uses
`load_mode = LLAMA_LOAD_MODE_MMAP`. Do not rewrite `lf_llama.cpp` back
to the deprecated API.

## Fetching the sources

From the repository root (Windows):

```powershell
powershell -ExecutionPolicy Bypass -File tools\flutter\fetch_native_sources.ps1
```

The script downloads the release archives, verifies the expected
marker headers (`include/llama.h`, `include/whisper.h`,
`libpiper/include/piper.h`, `src/include/espeak-ng/speak_lib.h`) and
installs the trees into `app/android/third_party/`. For
onnxruntime-android it downloads the official Maven AAR, verifies its
SHA-256 and stages only `headers/` (as `include/`) and
`jni/arm64-v8a/libonnxruntime.so` — the AAR ships no Prefab metadata, so
`:native_piper`'s CMake imports the library from the staging dir and
its `build.gradle.kts` packages the `.so` via a `jniLibs` source dir.
The script is idempotent and needs no git installation.
`app/android/.gitignore` keeps `third_party/` out of git.

Without this step the native modules cannot configure — CMake fails on
the missing `add_subdirectory` targets. That is intentional: the engine
sources are large and are not vendored into the repository.

## Prerequisites

- Flutter SDK matching `app/pubspec.yaml` (README: Flutter 3.41.8 /
  Dart 3.11.5).
- Android SDK with:
  - NDK `28.2.13676358` (pinned in all three native `build.gradle.kts`),
  - CMake `3.22.1` (pinned in all three native `build.gradle.kts`),
  - compileSdk 36.
- ABI scope: `arm64-v8a` only (`abiFilters` in all native modules).

## Build

```powershell
cd app
flutter build apk --release
```

Gradle builds `:native_llama`, `:native_whisper` and `:native_piper`
via their `externalNativeBuild` CMake projects as part of the app
build; no separate native build step exists.

## Piper (`:native_piper`)

`libliveflow_piper.so` bundles libpiper's C++ core (`piper.cpp`,
`chinese_phonemizer.cpp` from piper1-gpl v1.9.2), espeak-ng (static,
phonemizer only — no audio output, no mbrola/sonic/pcaudio/klatt/
speech-player) and links the prebuilt `libonnxruntime.so` (1.22.0).
`lf_piper.cpp` implements the facade contract
(`lf_piper_load/synthesize/unload/loaded`): load reads the voice config
(`<model>.onnx.json`), synthesis collects libpiper's float chunks and
writes a 16-bit PCM WAV for the CS4 playback chain.

- **espeak-ng-data** cannot be compiled in the Android cross build
  (espeak-ng's CMake compiles data only in non-cross builds, by running
  the host binary). The data tree is therefore generated once on a host
  from the same pinned espeak-ng commit with libpiper's option set
  (`tools/flutter/build_espeak_data.sh`) and bundled as ONE module
  asset, `app/android/native_piper/src/main/assets/espeak-ng-data.zip`
  (9.2 MB, 365 files, 18.4 MB uncompressed). The single archive is a
  deliberate transport decision: the project's upload path cannot
  transfer the 365 individual binary files, while one zip stays below
  its size limit and is uploaded as a single file. The archive's
  entries are the tree's relative paths (no leading directory), so
  extraction reproduces the tree as-is. At runtime `PiperData.kt`
  extracts the archive once — atomically, into a temp directory that
  is renamed into place, with a stamp recording entry count and total
  size — into `filesDir/espeak-ng-data` and publishes the path via the
  `ESPEAK_DATA_PATH` environment variable, which `lf_piper_load` reads;
  without a valid data dir the load fails honestly
  (`ESPEAK_DATA_UNAVAILABLE`) and the device voice serves.
- **Phonemizer scope (honest):** only voices whose config declares
  `phoneme_type` `espeak` (or none) are accepted. Pinyin voices need
  the g2pW dictionaries and Japanese voices the OpenJTalk system
  dictionary (~107 MB); upstream treats both as on-demand downloads,
  neither is bundled, so `lf_piper_load` rejects those voices with
  `PHONEMIZER_UNSUPPORTED` and the device voice serves for them. The
  Japanese phonemizer class is a documented link stub
  (`lf_piper_japanese_stub.cpp`) whose `load()` fails — exactly
  piper_create()'s no-dictionary behaviour.
- The whole engine was verified on a Linux host before the first CI
  build: the shipping CMake project and shim were compiled for the
  host and synthesized real, non-silent WAVs for a German
  (de_DE-thorsten-medium) and an Arabic (ar_JO-kareem-medium) voice,
  including the `length_scale` tempo path and the honest failure
  paths. The Android CI build remains the compile proof for the NDK
  cross build and the Gradle packaging.

## Fallbacks when the native build is absent

The app is fully functional without the engine libraries:

- `NativeAi.kt` loads `libliveflow_ai.so` in a guarded block; on
  `UnsatisfiedLinkError` (or any load failure) every native entry point
  reports `NATIVE_UNAVAILABLE`.
- Speech-to-text then falls back to the platform/plugin path, TTS to
  `flutter_tts` (see `NativeAi.kt` header comment). The Piper path is
  fully wired AND the engine library is bundled (`:native_piper`,
  above): with the voice pack installed, Piper speaks and the settings
  show the Piper engine label; without the pack — or for the pinyin /
  japanese voices whose phonemizer data is not bundled — the Dart
  probe and the load gates keep the device voice in service, honestly
  labelled. No layer claims Piper while the engine or its data is
  absent.
- The Dart side treats the native engine as an optional accelerator:
  model management, downloads, content and all offline features work
  without it; only on-device LLM chat and Whisper transcription require
  the libraries.

## Updating a pin

1. Pick the new tag from the project's GitHub tags/releases.
2. Update tag + commit in `tools/flutter/fetch_native_sources.ps1` and
   in the table above.
3. Re-check every symbol used by `lf_llama.cpp` / `lf_whisper.cpp` /
   `lf_piper.cpp` against the new headers (the llama.cpp C API is still
   evolving; the batch API changed once already). For an espeak-ng pin
   change, also regenerate the bundled data
   (`tools/flutter/build_espeak_data.sh`) and bump `DATA_STAMP` in
   `PiperData.kt`.
4. Run the fetch script, then a full release build.
