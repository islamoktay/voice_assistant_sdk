# voice_assistant_native

Dart FFI bindings and background `Isolate` worker wrapping unmodified stock
`llama.cpp` for offline-first local LLM inference.

## Architectural Rules

- **Zero model weights or native binaries in git:** Never commit `.gguf`,
  `.onnx`, `.bin`, `.so`, `.dylib`, or `.xcframework` files.
- **Stock upstream `llama.cpp` only:** Load model weights via local filesystem
  paths (`ModelBundlePaths`, MDM Option B) with zero custom
  `AAsset_openFileDescriptor` C++ forks.
- **Background Isolate execution:** All synchronous FFI inference executes on a
  dedicated worker isolate so Flutter UI remains at 60 fps.
- **Cooperative cancellation:** A shared C-heap `Int32` abort flag interrupts
  in-flight `llama_decode` calls immediately on timeout, `unload()`, or
  `dispose()`.
- **UTF-8 safe Turkish decoding:** Token bytes from `llama_token_to_piece` are
  accumulated in a `BytesBuilder` and decoded as UTF-8 once after generation so
  multi-byte Turkish characters (`ğ`, `ş`, `ı`, `İ`, `ö`, `ü`, `ç`) split
  across BPE tokens round-trip cleanly.

## Android 15+ 16 KB ELF Alignment

`android/build.gradle` and `android/CMakeLists.txt` configure:

- NDK r28+ (`28.0.12674087` default, override via `-PvoiceAssistantNdkVersion=...`)
- `-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON`
- `-Wl,-z,max-page-size=16384`
- `packaging.jniLibs.useLegacyPackaging = false`
- Runtime page-size inspection via `sysconf(_SC_PAGESIZE)` in both
  `src/page_size_check.c` and `PosixPageCacheHelper.runtimePageSizeBytes()`

Pass `-PllamaCppDir=/path/to/stock/llama.cpp` when building Android binaries.

## Provisional Defaults (Pending T07 Hardware Gate)

- Primary model target: Qwen3 0.6B (`Q4_K_M`, thinking disabled)
- Thread count: `VoiceRuntimeConfig.cpuThreads` (default `4`)
- Context cap: `VoiceRuntimeConfig.maxContextTokens` (default `1024`)

## Opt-In Desktop Native Smoke Test

When stock `libllama.dylib` / `libllama.so` and a local GGUF model are present,
run the opt-in smoke test:

```bash
VOICE_ASSISTANT_LLAMA_LIB=/path/to/libllama.dylib \
VOICE_ASSISTANT_TEST_GGUF=/path/to/qwen3-0.6b-q4_k_m.gguf \
dart test test/native_smoke_test.dart
```

Without those environment variables, the smoke test skips cleanly.
