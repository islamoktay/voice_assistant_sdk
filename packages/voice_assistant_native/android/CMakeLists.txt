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
