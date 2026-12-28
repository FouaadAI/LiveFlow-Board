cmake_minimum_required(VERSION 3.22.1)
project(liveflow_piper C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# piper1-gpl and espeak-ng are vendored under app/android/third_party
# (pinned commits, see docs/flutter_native_ai.md) and onnxruntime-android
# is staged there from the pinned Maven AAR; all three are fetched by
# tools/flutter/fetch_native_sources.ps1 and are not in git.
set(THIRD_PARTY "${CMAKE_CURRENT_SOURCE_DIR}/../../../../third_party")
set(PIPER_DIR "${THIRD_PARTY}/piper1-gpl/libpiper")
set(ESPEAK_DIR "${THIRD_PARTY}/espeak-ng")

# ---- espeak-ng (phonemizer for libpiper) ----
# Static, no audio output and no optional extras: libpiper only needs the
# phonemizer (espeak_Initialize with AUDIO_OUTPUT_SYNCHRONOUS never opens
# an audio device). The option set mirrors the one libpiper's own build
# pins for espeak-ng. The data files (espeak-ng-data) are NOT built here:
# espeak-ng only compiles them in non-cross builds, so they are generated
# once on a host (tools/flutter/build_espeak_data.sh) and bundled as
# assets of this module.
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(USE_ASYNC OFF CACHE BOOL "" FORCE)
set(USE_MBROLA OFF CACHE BOOL "" FORCE)
set(USE_LIBSONIC OFF CACHE BOOL "" FORCE)
set(USE_LIBPCAUDIO OFF CACHE BOOL "" FORCE)
set(USE_KLATT OFF CACHE BOOL "" FORCE)
set(USE_SPEECHPLAYER OFF CACHE BOOL "" FORCE)
set(EXTRA_cmn ON CACHE BOOL "" FORCE)
set(EXTRA_ru ON CACHE BOOL "" FORCE)
set(ENABLE_TESTS OFF CACHE BOOL "" FORCE)
# N_PATH_HOME sizes espeak-ng's data directory buffer. It defaults to
# PATH_MAX on Linux but only 160 bytes elsewhere, and a longer path is
# silently truncated (same fix libpiper applies in its espeak-ng build).
set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -D_FILE_OFFSET_BITS=64 -DN_PATH_HOME=4096")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -D_FILE_OFFSET_BITS=64 -DN_PATH_HOME=4096")
add_subdirectory("${ESPEAK_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/espeak-ng" EXCLUDE_FROM_ALL)

# ---- onnxruntime (prebuilt, pinned 1.22.0 = libpiper's pinned version) ----
if(ANDROID)
    # Staged from the official Maven AAR com.microsoft.onnxruntime:
    # onnxruntime-android:1.22.0 (the AAR ships no Prefab metadata, so the
    # library is imported directly; Gradle packages it via the jniLibs
    # source dir configured in this module's build.gradle.kts).
    add_library(onnxruntime SHARED IMPORTED)
    set_target_properties(onnxruntime PROPERTIES
        IMPORTED_LOCATION "${THIRD_PARTY}/onnxruntime-android/jni/${ANDROID_ABI}/libonnxruntime.so"
        INTERFACE_INCLUDE_DIRECTORIES "${THIRD_PARTY}/onnxruntime-android/include")
else()
    # Host verification builds: ONNXRUNTIME_DIR points at a Microsoft
    # release archive layout (include/ + lib/), as in libpiper's build.
    if(NOT DEFINED ONNXRUNTIME_DIR)
        message(FATAL_ERROR "Host build needs -DONNXRUNTIME_DIR=<onnxruntime release dir>")
    endif()
    add_library(onnxruntime SHARED IMPORTED)
    set_target_properties(onnxruntime PROPERTIES
        IMPORTED_LOCATION "${ONNXRUNTIME_DIR}/lib/libonnxruntime.so"
        INTERFACE_INCLUDE_DIRECTORIES "${ONNXRUNTIME_DIR}/include")
endif()

# ---- libliveflow_piper.so ----
# libpiper's C++ core (piper.cpp) is compiled in, with two deliberate
# scope cuts, both enforced honestly at runtime:
#  - chinese_phonemizer.cpp is compiled (piper.cpp references it), but
#    lf_piper_load rejects pinyin voices: the g2pW dictionaries are not
#    bundled, so the phonemizer would have no data.
#  - japanese_phonemizer.cpp is replaced by lf_piper_japanese_stub.cpp:
#    the OpenJTalk dictionary (~107 MB) is an on-demand download in
#    upstream's design and is not bundled; the stub's load() fails,
#    which is exactly piper_create()'s no-dictionary behaviour.
add_library(liveflow_piper SHARED
    lf_piper.cpp
    lf_piper_japanese_stub.cpp
    "${PIPER_DIR}/src/piper.cpp"
    "${PIPER_DIR}/src/chinese_phonemizer.cpp")
target_include_directories(liveflow_piper PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${PIPER_DIR}/include"
    "${PIPER_DIR}/src"
    "${ESPEAK_DIR}/src/include")
target_compile_definitions(liveflow_piper PRIVATE PIPER_VERSION="1.9.2")
target_link_libraries(liveflow_piper PRIVATE espeak-ng ucd onnxruntime)
target_link_options(liveflow_piper PRIVATE "-Wl,--exclude-libs,ALL")
