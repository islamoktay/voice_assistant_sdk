#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__unix__) || defined(__APPLE__) || defined(__ANDROID__)
#include <unistd.h>
#endif

#if defined(VA_CHECK_LLAMA_ABI) && __has_include("llama.h")
#include "llama.h"
#endif

#if defined(VA_CHECK_WHISPER_ABI) && __has_include("whisper.h")
#include "whisper.h"
#endif

#if defined(_WIN32)
#define VA_EXPORT __declspec(dllexport)
#else
#define VA_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Returns the runtime OS memory page size in bytes using sysconf(_SC_PAGESIZE).
 * Returns -1 when unavailable on the host platform.
 */
VA_EXPORT int64_t va_runtime_page_size(void) {
#if defined(__unix__) || defined(__APPLE__) || defined(__ANDROID__)
  long page_size = sysconf(_SC_PAGESIZE);
  return page_size > 0 ? (int64_t)page_size : -1;
#else
  return -1;
#endif
}

/**
 * Returns true when the runtime page size is at least 16384 bytes (Android 15+
 * 16 KB page-size environments) or evenly divides 16384 (standard 4 KB pages).
 * Returns false if sysconf(_SC_PAGESIZE) fails or reports an unexpected size.
 */
VA_EXPORT bool va_is_16kb_page_compatible(void) {
  int64_t page_size = va_runtime_page_size();
  if (page_size <= 0) {
    return false;
  }
  return page_size == 16384 || (16384 % page_size == 0);
}

/**
 * Reports sizeof(struct llama_model_params) compiled into this build, or 0
 * when llama.h was not present during compilation (used by ABI drift checks).
 */
VA_EXPORT size_t va_llama_model_params_size(void) {
#if defined(VA_CHECK_LLAMA_ABI) && __has_include("llama.h")
  return sizeof(struct llama_model_params);
#else
  return 0;
#endif
}

/**
 * Reports sizeof(struct llama_context_params) compiled into this build, or 0
 * when llama.h was not present during compilation.
 */
VA_EXPORT size_t va_llama_context_params_size(void) {
#if defined(VA_CHECK_LLAMA_ABI) && __has_include("llama.h")
  return sizeof(struct llama_context_params);
#else
  return 0;
#endif
}

/**
 * Reports sizeof(struct whisper_full_params) compiled into this build, or 0
 * when whisper.h was not present during compilation.
 */
VA_EXPORT size_t va_whisper_full_params_size(void) {
#if defined(VA_CHECK_WHISPER_ABI) && __has_include("whisper.h")
  return sizeof(struct whisper_full_params);
#else
  return 0;
#endif
}

#ifdef __cplusplus
}
#endif
