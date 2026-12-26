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

## Flutter FFI Plugin Registration

`voice_assistant_native` is registered in `pubspec.yaml` as a Flutter FFI plugin
(`ffiPlugin: true` for Android and iOS) so host Flutter apps automatically wire
Gradle/CMake and CocoaPods native build configs. All code under `lib/` remains
pure Dart FFI with zero `package:flutter/` or `dart:ui` imports.

## Self-Contained App Distribution (Android & iOS)

Run `scripts/build_native_libs.sh` once per platform before `flutter build`:

```bash
# Android arm64-v8a (NDK r28+, 16 KB ELF aligned -> android/src/main/jniLibs/arm64-v8a/)
ANDROID_NDK_HOME=/path/to/ndk/28.x ./scripts/build_native_libs.sh --platform android

# iOS xcframeworks (-> ios/Frameworks/)
./scripts/build_native_libs.sh --platform ios

# macOS local development (Homebrew stock dylibs)
./scripts/build_native_libs.sh --platform macos
```

Both `android/src/main/jniLibs/` and `ios/Frameworks/` are gitignored and
automatically packaged by Gradle and `voice_assistant_native.podspec` during
normal `flutter build apk` / `flutter build ipa` / `pod install` runs.

## Android 15+ 16 KB ELF Alignment

`android/build.gradle` and `android/CMakeLists.txt` configure:

- NDK r28+ (`28.0.12674087` default, override via `-PvoiceAssistantNdkVersion=...`)
- `-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON`
- `-Wl,-z,max-page-size=16384`
- `packaging.jniLibs.useLegacyPackaging = false`
- Runtime page-size inspection via `sysconf(_SC_PAGESIZE)` in both
  `src/page_size_check.c` and `PosixPageCacheHelper.runtimePageSizeBytes()`

Pass stock upstream source paths via Gradle properties when building Android
artifacts:

```bash
# Build with llama.cpp
flutter build apk -PllamaCppDir=/path/to/stock/llama.cpp

# Build with whisper.cpp
flutter build apk -PwhisperCppDir=/path/to/stock/whisper.cpp
```

> **Unified `ggml` note:** Stock `llama.cpp` and `whisper.cpp` each bundle
> their own `ggml` subdirectory. Passing both `-PllamaCppDir` and
> `-PwhisperCppDir` into the same CMake configure can trigger duplicate `ggml`
> targets unless you build against a unified/external `ggml` or package one
> runtime as a prebuilt 16 KB-aligned `.so`.

## iOS CocoaPods Build

`ios/voice_assistant_native.podspec` compiles `src/page_size_check.c` and
auto-discovers prebuilt `llama.xcframework` / `whisper.xcframework` placed in
gitignored `ios/Frameworks/` (by `scripts/build_native_libs.sh --platform ios`).
Alternatively, stock upstream source directories can be supplied at
`pod install` time:

```bash
VOICE_ASSISTANT_LLAMA_CPP_DIR=/path/to/stock/llama.cpp \
VOICE_ASSISTANT_WHISPER_CPP_DIR=/path/to/stock/whisper.cpp \
pod install
```

Expected artifact paths relative to those directories:

- `$VOICE_ASSISTANT_LLAMA_CPP_DIR/build-apple/llama.xcframework`
- `$VOICE_ASSISTANT_WHISPER_CPP_DIR/build-apple/whisper.xcframework`

Neither model weights nor precompiled `.xcframework` / `.so` binaries are
committed to git.

## Provisional Defaults (Pending T07 Hardware Gate)

- Primary model target: Qwen3 0.6B (`Q4_K_M`, thinking disabled)
- Thread count: `VoiceRuntimeConfig.cpuThreads` (default `4`)
- Context cap: `VoiceRuntimeConfig.maxContextTokens` (default `1024`)

## Opt-In Desktop Native Smoke Tests

When stock `libllama.dylib` / `libllama.so`, `libwhisper.dylib` / `libwhisper.so`,
and local models are present, run the opt-in smoke tests:

```bash
VOICE_ASSISTANT_LLAMA_LIB=/path/to/libllama.dylib \
VOICE_ASSISTANT_TEST_GGUF=/path/to/qwen3-0.6b-q4_k_m.gguf \
flutter test test/native_smoke_test.dart

VOICE_ASSISTANT_WHISPER_LIB=/path/to/libwhisper.dylib \
VOICE_ASSISTANT_TEST_WHISPER_MODEL=/path/to/ggml-base.bin \
VOICE_ASSISTANT_TEST_VAD_MODEL=/path/to/ggml-silero-v5.1.2.bin \
flutter test test/stt_vad_smoke_test.dart
```

Without those environment variables, the smoke tests skip cleanly.
