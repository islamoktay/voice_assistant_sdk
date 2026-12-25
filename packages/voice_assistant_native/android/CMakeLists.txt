cmake_minimum_required(VERSION 3.22.1)
project(voice_assistant_native LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Android 15+ 16 KB ELF segment alignment (requires NDK r28+ and
# -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON passed by Gradle).
set(VA_16KB_LINKER_FLAGS "-Wl,-z,max-page-size=16384")

add_library(voice_assistant_page_size SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../src/page_size_check.c"
)

target_link_options(voice_assistant_page_size PRIVATE ${VA_16KB_LINKER_FLAGS})

# Stock upstream llama.cpp integration (Option B: zero custom asset loaders,
# zero forks). Pass -DLLAMA_CPP_DIR=/path/to/llama.cpp when building Android
# artifacts containing libllama.so.
if(DEFINED LLAMA_CPP_DIR AND EXISTS "${LLAMA_CPP_DIR}/CMakeLists.txt")
  set(BUILD_SHARED_LIBS ON CACHE BOOL "Build shared libraries" FORCE)
  set(LLAMA_BUILD_TESTS OFF CACHE BOOL "Disable llama.cpp tests" FORCE)
  set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "Disable llama.cpp examples" FORCE)
  set(LLAMA_BUILD_SERVER OFF CACHE BOOL "Disable llama.cpp server" FORCE)
  set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "Disable llama.cpp tools" FORCE)
  set(LLAMA_CURL OFF CACHE BOOL "Disable curl dependency" FORCE)
  set(GGML_OPENMP OFF CACHE BOOL "Disable OpenMP on Android" FORCE)

  add_subdirectory("${LLAMA_CPP_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/llama_cpp")

  if(TARGET llama)
    target_link_options(llama PRIVATE ${VA_16KB_LINKER_FLAGS})
  endif()
endif()

# Stock upstream whisper.cpp integration (Option B: zero custom asset loaders,
# zero forks). Pass -DWHISPER_CPP_DIR=/path/to/whisper.cpp when building
# Android artifacts containing libwhisper.so.
#
# NOTE: If both LLAMA_CPP_DIR and WHISPER_CPP_DIR are supplied in the same
# CMake configure, stock llama.cpp and whisper.cpp both bundle their own ggml
# subdirectory and can collide on duplicate ggml targets. To ship both in one
# APK, either build one runtime separately as a prebuilt 16 KB-aligned .so or
# configure a unified/shared ggml build (e.g., matching ggml revision with
# external/system ggml flags supported by your pinned upstream revisions).
if(DEFINED WHISPER_CPP_DIR AND EXISTS "${WHISPER_CPP_DIR}/CMakeLists.txt")
  set(BUILD_SHARED_LIBS ON CACHE BOOL "Build shared libraries" FORCE)
  set(WHISPER_BUILD_TESTS OFF CACHE BOOL "Disable whisper.cpp tests" FORCE)
  set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "Disable whisper.cpp examples" FORCE)
  set(WHISPER_BUILD_SERVER OFF CACHE BOOL "Disable whisper.cpp server" FORCE)
  set(WHISPER_CURL OFF CACHE BOOL "Disable whisper.cpp curl dependency" FORCE)
  set(GGML_OPENMP OFF CACHE BOOL "Disable OpenMP on Android" FORCE)

  if(DEFINED LLAMA_CPP_DIR AND EXISTS "${LLAMA_CPP_DIR}/CMakeLists.txt")
    message(WARNING
      "Both LLAMA_CPP_DIR and WHISPER_CPP_DIR are set. Upstream llama.cpp and "
      "whisper.cpp bundle ggml; use a unified/external ggml build or separate "
      "runtime builds to avoid duplicate ggml targets."
    )
  endif()

  add_subdirectory("${WHISPER_CPP_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/whisper_cpp")

  if(TARGET whisper)
    target_link_options(whisper PRIVATE ${VA_16KB_LINKER_FLAGS})
  endif()
endif()
