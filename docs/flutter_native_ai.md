# Native AI (llama.cpp / whisper.cpp) — build notes

Status: Runde 2, 2026-12-27. This document is referenced by the CMakeLists
of `app/android/native_llama` and `app/android/native_whisper`.

## Layout

| Piece | Path |
|---|---|
| LLM JNI wrapper | `app/android/native_llama/src/main/cpp/lf_llama.cpp` (`.h`) |
| STT JNI wrapper | `app/android/native_whisper/src/main/cpp/lf_whisper.cpp` (`.h`) |
| JNI facade (dlopen) | `app/android/app/src/main/cpp/liveflow_ai.cpp` → `libliveflow_ai.so` |
| Kotlin bridge | `app/android/app/src/main/kotlin/com/fouaadai/liveflow/NativeAi.kt` |
| Vendored sources | `app/android/third_party/llama.cpp`, `app/android/third_party/whisper.cpp` (not in git; fetched, see below) |
| Fetch script | `tools/flutter/fetch_native_sources.ps1` |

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

The script downloads the two release archives, verifies the expected
marker headers (`include/llama.h`, `include/whisper.h`) and installs the
trees into `app/android/third_party/`. It is idempotent and needs no git
installation. `app/android/.gitignore` keeps `third_party/` out of git.

Without this step the native modules cannot configure — CMake fails on
the missing `add_subdirectory` targets. That is intentional: the engine
sources are large and are not vendored into the repository.

## Prerequisites

- Flutter SDK matching `app/pubspec.yaml` (README: Flutter 3.41.8 /
  Dart 3.11.5).
- Android SDK with:
  - NDK `28.2.13676358` (pinned in both native `build.gradle.kts`),
  - CMake `3.22.1` (pinned in both native `build.gradle.kts`),
  - compileSdk 36.
- ABI scope: `arm64-v8a` only (`abiFilters` in both native modules).

## Build

```powershell
cd app
flutter build apk --release
```

Gradle builds `:native_llama` and `:native_whisper` via their
`externalNativeBuild` CMake projects as part of the app build; no
separate native build step exists.

## Fallbacks when the native build is absent

The app is fully functional without the engine libraries:

- `NativeAi.kt` loads `libliveflow_ai.so` in a guarded block; on
  `UnsatisfiedLinkError` (or any load failure) every native entry point
  reports `NATIVE_UNAVAILABLE`.
- Speech-to-text then falls back to the platform/plugin path, TTS to
  `flutter_tts` (see `NativeAi.kt` header comment). The Piper path is
  fully wired — Dart composite backend with pack voice selection,
  Kotlin channel handlers and the JNI facade entry points
  (`lf_piper_load` / `lf_piper_synthesize` / `lf_piper_unload` /
  `lf_piper_loaded` in an optional `libliveflow_piper.so`) — but the
  Piper **engine library itself is not bundled yet**: the facade then
  reports `piper: false` in the runtime status, the Dart probe vetoes
  synthesis and the device voice serves. No layer claims Piper while
  the engine is absent.
- The Dart side treats the native engine as an optional accelerator:
  model management, downloads, content and all offline features work
  without it; only on-device LLM chat and Whisper transcription require
  the libraries.

## Updating a pin

1. Pick the new tag from the project's GitHub tags/releases.
2. Update tag + commit in `tools/flutter/fetch_native_sources.ps1` and
   in the table above.
3. Re-check every symbol used by `lf_llama.cpp` / `lf_whisper.cpp`
   against the new headers (the llama.cpp C API is still evolving; the
   batch API changed once already).
4. Run the fetch script, then a full release build.
