cmake_minimum_required(VERSION 3.22.1)
project(liveflow_whisper C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# whisper.cpp is vendored under app/android/third_party (pinned commit, see
# docs/flutter_native_ai.md). It ships its own ggml copy, so it is built as a
# separate shared library with private symbols.
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(WHISPER_CURL OFF CACHE BOOL "" FORCE)
set(WHISPER_SDL2 OFF CACHE BOOL "" FORCE)
set(WHISPER_ALL_WARNINGS OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_CCACHE OFF CACHE BOOL "" FORCE)
set(GGML_ALL_WARNINGS OFF CACHE BOOL "" FORCE)

set(WHISPER_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../third_party/whisper.cpp")
add_subdirectory("${WHISPER_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/whisper.cpp" EXCLUDE_FROM_ALL)

add_library(liveflow_whisper SHARED lf_whisper.cpp)
target_include_directories(liveflow_whisper PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${WHISPER_DIR}/include"
    "${WHISPER_DIR}/ggml/include")
target_link_libraries(liveflow_whisper PRIVATE whisper)
target_link_options(liveflow_whisper PRIVATE "-Wl,--exclude-libs,ALL")
