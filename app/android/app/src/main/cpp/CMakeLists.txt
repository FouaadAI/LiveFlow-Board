cmake_minimum_required(VERSION 3.22.1)
project(liveflow_ai C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# JNI facade that dlopens libliveflow_llama.so and libliveflow_whisper.so
# (built by the :native_llama and :native_whisper modules). Piper is not
# bundled; the Kotlin side reports NATIVE_UNAVAILABLE for TTS.
add_library(liveflow_ai SHARED liveflow_ai.cpp)
target_link_libraries(liveflow_ai PRIVATE dl log)
