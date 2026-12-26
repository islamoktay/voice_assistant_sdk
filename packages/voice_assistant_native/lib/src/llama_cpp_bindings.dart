import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'native_worker_isolate.dart';

// ---------------------------------------------------------------------------
// Stock llama.cpp C API Bindings (ggml-org/llama.cpp modern C ABI)
// ---------------------------------------------------------------------------
//
// Targets unmodified upstream stock `llama.cpp` shared libraries loaded via
// filesystem paths (MDM Option B — zero custom `AAsset_openFileDescriptor`
// forks).
//
// ABI Reference: `include/llama.h` (modern vocab/sampler-chain API:
// `llama_model_load_from_file`, `llama_init_from_model`,
// `llama_model_get_vocab`, `llama_sampler_chain_init`,
// `llama_sampler_init_grammar`).

/// Opaque handle to `struct llama_model`.
final class LlamaModel extends Opaque {}

/// Opaque handle to `struct llama_context`.
final class LlamaContext extends Opaque {}

/// Opaque handle to `struct llama_vocab`.
final class LlamaVocab extends Opaque {}

/// Opaque handle to `struct llama_sampler`.
final class LlamaSampler extends Opaque {}

/// Opaque handle to `struct llama_memory_i` (newer `llama.cpp` KV API).
final class LlamaMemory extends Opaque {}

/// Opaque handle to `struct llama_adapter_lora`.
final class LlamaAdapterLora extends Opaque {}

/// Mirror of `struct llama_model_params` in stock `include/llama.h` (1.2.0+).
final class LlamaModelParams extends Struct {
  external Pointer<Pointer<Void>> devices;
  external Pointer<Void> tensorBuftOverrides;

  @Int32()
  external int nGpuLayers;

  @Int32()
  external int splitMode;

  @Int32()
  external int loadMode;

  @Int32()
  external int lazyMode;

  @Int32()
  external int mainGpu;

  external Pointer<Float> tensorSplit;
  external Pointer<Void> progressCallback;
  external Pointer<Void> progressCallbackUserData;
  external Pointer<Void> kvOverrides;

  @Bool()
  external bool vocabOnly;

  @Bool()
  external bool checkTensors;

  @Bool()
  external bool useExtraBufts;

  @Bool()
  external bool noHost;

  @Bool()
  external bool noAlloc;

  @Bool()
  external bool loadMtp;
}

/// Mirror of `struct llama_context_params` in stock `include/llama.h` (1.2.0+).
final class LlamaContextParams extends Struct {
  @Uint32()
  external int nCtx;

  @Uint32()
  external int nBatch;

  @Uint32()
  external int nUbatch;

  @Uint32()
  external int nSeqMax;

  @Uint32()
  external int nRsSeq;

  @Uint32()
  external int nOutputsMax;

  @Uint32()
  external int nOutputsMaxPerSeq;

  @Int32()
  external int nThreads;

  @Int32()
  external int nThreadsBatch;

  @Int32()
  external int ctxType;

  @Int32()
  external int ropeScalingType;

  @Int32()
  external int poolingType;

  @Int32()
  external int attentionType;

  @Int32()
  external int flashAttnType;

  @Float()
  external double ropeFreqBase;

  @Float()
  external double ropeFreqScale;

  @Float()
  external double yarnExtFactor;

  @Float()
  external double yarnAttnFactor;

  @Float()
  external double yarnBetaFast;

  @Float()
  external double yarnBetaSlow;

  @Uint32()
  external int yarnOrigCtx;

  external Pointer<Void> cbEval;
  external Pointer<Void> cbEvalUserData;

  @Int32()
  external int typeK;

  @Int32()
  external int typeV;

  @Size()
  external int moeCacheSize;

  @Float()
  external double moeCacheCpuShare;

  external Pointer<NativeFunction<Bool Function(Pointer<Void>)>> abortCallback;
  external Pointer<Void> abortCallbackUserData;

  @Bool()
  external bool embeddings;

  @Bool()
  external bool offloadKqv;

  @Bool()
  external bool noPerf;

  @Bool()
  external bool opOffload;

  @Bool()
  external bool swaFull;

  @Bool()
  external bool kvUnified;

  external Pointer<Void> samplers;

  @Size()
  external int nSamplers;

  external Pointer<LlamaContext> ctxOther;
}

/// Mirror of `struct llama_batch` in stock `include/llama.h`.
final class LlamaBatch extends Struct {
  @Int32()
  external int nTokens;

  external Pointer<Int32> token;
  external Pointer<Float> embd;
  external Pointer<Int32> pos;
  external Pointer<Int32> nSeqId;
  external Pointer<Pointer<Int32>> seqId;
  external Pointer<Int8> logits;
}

/// Mirror of `struct llama_sampler_chain_params` in stock `include/llama.h`.
final class LlamaSamplerChainParams extends Struct {
  @Bool()
  external bool noPerf;
}

// Native function typedefs.
typedef _LlamaBackendInitNative = Void Function();
typedef _LlamaBackendInitDart = void Function();

typedef _LlamaBackendFreeNative = Void Function();
typedef _LlamaBackendFreeDart = void Function();

typedef _LlamaModelDefaultParamsNative = LlamaModelParams Function();
typedef _LlamaModelDefaultParamsDart = LlamaModelParams Function();

typedef _LlamaContextDefaultParamsNative = LlamaContextParams Function();
typedef _LlamaContextDefaultParamsDart = LlamaContextParams Function();

typedef _LlamaSamplerChainDefaultParamsNative = LlamaSamplerChainParams
    Function();
typedef _LlamaSamplerChainDefaultParamsDart = LlamaSamplerChainParams
    Function();

typedef _LlamaModelLoadFromFileNative = Pointer<LlamaModel> Function(
  Pointer<Utf8>,
  LlamaModelParams,
);
typedef _LlamaModelLoadFromFileDart = Pointer<LlamaModel> Function(
  Pointer<Utf8>,
  LlamaModelParams,
);

typedef _LlamaModelFreeNative = Void Function(Pointer<LlamaModel>);
typedef _LlamaModelFreeDart = void Function(Pointer<LlamaModel>);

typedef _LlamaModelGetVocabNative = Pointer<LlamaVocab> Function(
  Pointer<LlamaModel>,
);
typedef _LlamaModelGetVocabDart = Pointer<LlamaVocab> Function(
  Pointer<LlamaModel>,
);

typedef _LlamaInitFromModelNative = Pointer<LlamaContext> Function(
  Pointer<LlamaModel>,
  LlamaContextParams,
);
typedef _LlamaInitFromModelDart = Pointer<LlamaContext> Function(
  Pointer<LlamaModel>,
  LlamaContextParams,
);

typedef _LlamaFreeNative = Void Function(Pointer<LlamaContext>);
typedef _LlamaFreeDart = void Function(Pointer<LlamaContext>);

typedef _LlamaGetMemoryNative = Pointer<LlamaMemory> Function(
  Pointer<LlamaContext>,
);
typedef _LlamaGetMemoryDart = Pointer<LlamaMemory> Function(
  Pointer<LlamaContext>,
);

typedef _LlamaMemoryClearNative = Void Function(Pointer<LlamaMemory>, Bool);
typedef _LlamaMemoryClearDart = void Function(Pointer<LlamaMemory>, bool);

typedef _LlamaKvCacheClearNative = Void Function(Pointer<LlamaContext>);
typedef _LlamaKvCacheClearDart = void Function(Pointer<LlamaContext>);

typedef _LlamaSetAbortCallbackNative = Void Function(
  Pointer<LlamaContext>,
  Pointer<NativeFunction<Bool Function(Pointer<Void>)>>,
  Pointer<Void>,
);
typedef _LlamaSetAbortCallbackDart = void Function(
  Pointer<LlamaContext>,
  Pointer<NativeFunction<Bool Function(Pointer<Void>)>>,
  Pointer<Void>,
);

typedef _LlamaTokenizeNative = Int32 Function(
  Pointer<LlamaVocab>,
  Pointer<Char>,
  Int32,
  Pointer<Int32>,
  Int32,
  Bool,
  Bool,
);
typedef _LlamaTokenizeDart = int Function(
  Pointer<LlamaVocab>,
  Pointer<Char>,
  int,
  Pointer<Int32>,
  int,
  bool,
  bool,
);

typedef _LlamaTokenToPieceNative = Int32 Function(
  Pointer<LlamaVocab>,
  Int32,
  Pointer<Char>,
  Int32,
  Int32,
  Bool,
);
typedef _LlamaTokenToPieceDart = int Function(
  Pointer<LlamaVocab>,
  int,
  Pointer<Char>,
  int,
  int,
  bool,
);

typedef _LlamaVocabIsEogNative = Bool Function(Pointer<LlamaVocab>, Int32);
typedef _LlamaVocabIsEogDart = bool Function(Pointer<LlamaVocab>, int);

typedef _LlamaBatchGetOneNative = LlamaBatch Function(
  Pointer<Int32>,
  Int32,
);
typedef _LlamaBatchGetOneDart = LlamaBatch Function(
  Pointer<Int32>,
  int,
);

typedef _LlamaDecodeNative = Int32 Function(Pointer<LlamaContext>, LlamaBatch);
typedef _LlamaDecodeDart = int Function(Pointer<LlamaContext>, LlamaBatch);

typedef _LlamaSamplerChainInitNative = Pointer<LlamaSampler> Function(
  LlamaSamplerChainParams,
);
typedef _LlamaSamplerChainInitDart = Pointer<LlamaSampler> Function(
  LlamaSamplerChainParams,
);

typedef _LlamaSamplerChainAddNative = Void Function(
  Pointer<LlamaSampler>,
  Pointer<LlamaSampler>,
);
typedef _LlamaSamplerChainAddDart = void Function(
  Pointer<LlamaSampler>,
  Pointer<LlamaSampler>,
);

typedef _LlamaSamplerInitGrammarNative = Pointer<LlamaSampler> Function(
  Pointer<LlamaVocab>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _LlamaSamplerInitGrammarDart = Pointer<LlamaSampler> Function(
  Pointer<LlamaVocab>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);

typedef _LlamaSamplerInitGreedyNative = Pointer<LlamaSampler> Function();
typedef _LlamaSamplerInitGreedyDart = Pointer<LlamaSampler> Function();

typedef _LlamaSamplerInitTempNative = Pointer<LlamaSampler> Function(Float);
typedef _LlamaSamplerInitTempDart = Pointer<LlamaSampler> Function(double);

typedef _LlamaSamplerInitDistNative = Pointer<LlamaSampler> Function(Uint32);
typedef _LlamaSamplerInitDistDart = Pointer<LlamaSampler> Function(int);

typedef _LlamaSamplerSampleNative = Int32 Function(
  Pointer<LlamaSampler>,
  Pointer<LlamaContext>,
  Int32,
);
typedef _LlamaSamplerSampleDart = int Function(
  Pointer<LlamaSampler>,
  Pointer<LlamaContext>,
  int,
);

typedef _LlamaSamplerFreeNative = Void Function(Pointer<LlamaSampler>);
typedef _LlamaSamplerFreeDart = void Function(Pointer<LlamaSampler>);

typedef _LlamaAdapterLoraInitNative = Pointer<LlamaAdapterLora> Function(
  Pointer<LlamaModel>,
  Pointer<Utf8>,
);
typedef _LlamaAdapterLoraInitDart = Pointer<LlamaAdapterLora> Function(
  Pointer<LlamaModel>,
  Pointer<Utf8>,
);

typedef _LlamaAdapterLoraFreeNative = Void Function(Pointer<LlamaAdapterLora>);
typedef _LlamaAdapterLoraFreeDart = void Function(Pointer<LlamaAdapterLora>);

typedef _LlamaSetAdapterLoraNative = Int32 Function(
  Pointer<LlamaContext>,
  Pointer<LlamaAdapterLora>,
  Float,
);
typedef _LlamaSetAdapterLoraDart = int Function(
  Pointer<LlamaContext>,
  Pointer<LlamaAdapterLora>,
  double,
);

typedef _LlamaSetAdaptersLoraNative = Int32 Function(
  Pointer<LlamaContext>,
  Pointer<Pointer<LlamaAdapterLora>>,
  Size,
  Pointer<Float>,
);
typedef _LlamaSetAdaptersLoraDart = int Function(
  Pointer<LlamaContext>,
  Pointer<Pointer<LlamaAdapterLora>>,
  int,
  Pointer<Float>,
);

// ---------------------------------------------------------------------------
// Library Resolution & POSIX Page-Cache / Page-Size Utilities
// ---------------------------------------------------------------------------

/// Resolves and opens the stock `llama.cpp` shared library.
final class LlamaCppLibraryResolver {
  const LlamaCppLibraryResolver._();

  /// Environment variable checked when no explicit library path is passed.
  static const String envVarName = 'VOICE_ASSISTANT_LLAMA_LIB';

  /// Returns the default candidate library name for the current platform, or
  /// `null` on platforms that link statically (e.g., iOS `DynamicLibrary.process`).
  static String? defaultLibraryName() {
    if (Platform.isAndroid || Platform.isLinux) {
      return 'libllama.so';
    }
    if (Platform.isMacOS) {
      return 'libllama.dylib';
    }
    if (Platform.isWindows) {
      return 'llama.dll';
    }
    return null;
  }

  /// Resolves the library path to open given an optional [explicitPath] and
  /// environment variable fallback.
  static String? resolvePath({String? explicitPath}) {
    if (explicitPath != null && explicitPath.trim().isNotEmpty) {
      return explicitPath.trim();
    }
    final envPath = Platform.environment[envVarName];
    if (envPath != null && envPath.trim().isNotEmpty) {
      return envPath.trim();
    }
    return defaultLibraryName();
  }

  static bool _ggmlBackendsLoaded = false;

  /// Calls `ggml_backend_load_all()` once when dynamic `ggml` backends are used
  /// so GPU/CPU backends register even when `LlamaCppLlmEngine` initializes
  /// without `SttNativeEngine`.
  static void ensureGgmlBackendsLoaded(
    DynamicLibrary llamaLibrary, {
    String? explicitLlamaPath,
  }) {
    if (_ggmlBackendsLoaded) {
      return;
    }

    DynamicLibrary? candidate;
    if (llamaLibrary.providesSymbol('ggml_backend_load_all')) {
      candidate = llamaLibrary;
    } else if (DynamicLibrary.process()
        .providesSymbol('ggml_backend_load_all')) {
      candidate = DynamicLibrary.process();
    } else {
      final ggmlName = Platform.isMacOS
          ? 'libggml.dylib'
          : (Platform.isAndroid || Platform.isLinux ? 'libggml.so' : null);
      if (ggmlName != null) {
        final pathsToTry = <String>[];
        if (explicitLlamaPath != null && explicitLlamaPath.trim().isNotEmpty) {
          final parentDir = File(explicitLlamaPath.trim()).parent.path;
          pathsToTry.add('$parentDir${Platform.pathSeparator}$ggmlName');
        }
        pathsToTry.add(ggmlName);

        for (final path in pathsToTry) {
          try {
            final lib = DynamicLibrary.open(path);
            if (lib.providesSymbol('ggml_backend_load_all')) {
              candidate = lib;
              break;
            }
          } catch (_) {
            // Try next candidate path.
          }
        }
      }
    }

    if (candidate == null) {
      return;
    }

    try {
      final loadAll =
          candidate.lookupFunction<Void Function(), void Function()>(
        'ggml_backend_load_all',
      );
      loadAll();
      _ggmlBackendsLoaded = true;
    } catch (_) {
      // Do not fail initialization if dynamic backend probing is unsupported.
    }
  }

  /// Opens the stock `llama.cpp` [DynamicLibrary], throwing a typed
  /// [NativeEngineException] with [NativeEngineErrorCode.libraryNotFound] on
  /// failure.
  static DynamicLibrary open({String? explicitPath}) {
    final resolved = resolvePath(explicitPath: explicitPath);
    if (Platform.isIOS && explicitPath == null) {
      try {
        return DynamicLibrary.open('llama.framework/llama');
      } catch (openError) {
        try {
          final process = DynamicLibrary.process();
          if (process.providesSymbol('llama_backend_init')) {
            return process;
          }
        } catch (_) {
          // Fall through to typed error below.
        }
        throw NativeEngineException(
          code: NativeEngineErrorCode.libraryNotFound,
          message: 'Failed to load llama.framework/llama or locate '
              'llama_backend_init in the iOS process image.',
          cause: openError,
        );
      }
    }

    if (resolved == null) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message:
            'No stock llama.cpp library configured for ${Platform.operatingSystem}.',
      );
    }

    try {
      return DynamicLibrary.open(resolved);
    } catch (error) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message: 'Failed to load stock llama.cpp library "$resolved". '
            'Provide a valid path or set $envVarName.',
        cause: error,
      );
    }
  }
}

typedef _SysconfNative = Long Function(Int32);
typedef _SysconfDart = int Function(int);

typedef _OpenNative = Int32 Function(Pointer<Utf8>, Int32);
typedef _OpenDart = int Function(Pointer<Utf8>, int);

typedef _CloseNative = Int32 Function(Int32);
typedef _CloseDart = int Function(int);

typedef _MmapNative = Pointer<Void> Function(
  Pointer<Void>,
  Size,
  Int32,
  Int32,
  Int32,
  Int64,
);
typedef _MmapDart = Pointer<Void> Function(
  Pointer<Void>,
  int,
  int,
  int,
  int,
  int,
);

typedef _MadviseNative = Int32 Function(Pointer<Void>, Size, Int32);
typedef _MadviseDart = int Function(Pointer<Void>, int, int);

typedef _MunmapNative = Int32 Function(Pointer<Void>, Size);
typedef _MunmapDart = int Function(Pointer<Void>, int);

typedef _VaRuntimePageSizeNative = Int64 Function();
typedef _VaRuntimePageSizeDart = int Function();

typedef _VaAbiSizeNative = Size Function();
typedef _VaAbiSizeDart = int Function();

/// Pure-POSIX helper for runtime page-size checks (Android 15+ 16 KB
/// page-size validation via `va_runtime_page_size` from `page_size_check.c`),
/// C-ABI struct-size verification, and `madvise(MADV_WILLNEED)` model
/// pre-warming.
class PosixPageCacheHelper {
  /// Creates a [PosixPageCacheHelper].
  const PosixPageCacheHelper();

  /// Pinned upstream `llama.cpp` release matching the mirrored Dart FFI structs.
  static const String pinnedLlamaRef = 'v1.2.0';

  /// Pinned upstream `whisper.cpp` release matching the mirrored Dart FFI structs.
  static const String pinnedWhisperRef = 'v1.9.6';

  static const int _oRdOnly = 0;
  static const int _protRead = 1;
  static const int _mapPrivate = 2;
  static const int _madvWillNeed = 3;
  static const int _mapFailedAddress = -1;

  static DynamicLibrary? _pageSizeLib;
  static bool _pageSizeLibAttempted = false;

  static int? _scPagesizeConstant() {
    if (Platform.isMacOS || Platform.isIOS) {
      return 29;
    }
    if (Platform.isLinux) {
      return 30;
    }
    // Never hardcode glibc's 30 on Android (Bionic uses 39). Android resolves
    // through libvoice_assistant_page_size.so (va_runtime_page_size).
    return null;
  }

  static DynamicLibrary? _openPageSizeHelperLib() {
    try {
      final process = DynamicLibrary.process();
      if (process.providesSymbol('va_runtime_page_size')) {
        return process;
      }
    } catch (_) {
      // Fall through to shared helper library lookup on Android.
    }

    if (Platform.isAndroid) {
      if (!_pageSizeLibAttempted) {
        _pageSizeLibAttempted = true;
        try {
          _pageSizeLib = DynamicLibrary.open('libvoice_assistant_page_size.so');
        } catch (_) {
          _pageSizeLib = null;
        }
      }
      final lib = _pageSizeLib;
      if (lib != null && lib.providesSymbol('va_runtime_page_size')) {
        return lib;
      }
    }
    return null;
  }

  static int? _queryNativePageSizeHelper() {
    final lib = _openPageSizeHelperLib();
    if (lib == null || !lib.providesSymbol('va_runtime_page_size')) {
      return null;
    }
    try {
      final fn =
          lib.lookupFunction<_VaRuntimePageSizeNative, _VaRuntimePageSizeDart>(
              'va_runtime_page_size');
      final value = fn();
      return value > 0 ? value : null;
    } catch (_) {
      return null;
    }
  }

  static int? _queryAbiSizeSymbol(String symbolName) {
    final lib = _openPageSizeHelperLib();
    if (lib == null || !lib.providesSymbol(symbolName)) {
      return null;
    }
    try {
      final fn = lib.lookupFunction<_VaAbiSizeNative, _VaAbiSizeDart>(
        symbolName,
      );
      final value = fn();
      return value > 0 ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// Queries `va_llama_model_params_size()` when compiled with
  /// `VA_CHECK_LLAMA_ABI`, returning `null` if unavailable or `0`.
  int? nativeLlamaModelParamsSize() =>
      _queryAbiSizeSymbol('va_llama_model_params_size');

  /// Queries `va_llama_context_params_size()` when compiled with
  /// `VA_CHECK_LLAMA_ABI`, returning `null` if unavailable or `0`.
  int? nativeLlamaContextParamsSize() =>
      _queryAbiSizeSymbol('va_llama_context_params_size');

  /// Queries `va_whisper_full_params_size()` when compiled with
  /// `VA_CHECK_WHISPER_ABI`, returning `null` if unavailable or `0`.
  int? nativeWhisperFullParamsSize() =>
      _queryAbiSizeSymbol('va_whisper_full_params_size');

  /// Asserts that mirrored Dart `llama.cpp` parameter structs match the C ABI
  /// sizes reported by `page_size_check.c` (when compiled with
  /// `VA_CHECK_LLAMA_ABI`).
  ///
  /// Throws [NativeEngineException] with [NativeEngineErrorCode.modelLoadFailed]
  /// if a non-zero native size differs from the Dart struct size.
  void verifyLlamaAbi({
    int? nativeModelParamsSize,
    int? nativeContextParamsSize,
  }) {
    final modelSize = nativeModelParamsSize ?? nativeLlamaModelParamsSize();
    final dartModelSize = sizeOf<LlamaModelParams>();
    if (modelSize != null && modelSize > 0 && modelSize != dartModelSize) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelLoadFailed,
        message: 'llama.cpp C-ABI mismatch for llama_model_params: '
            'native=$modelSize bytes, dart=$dartModelSize bytes. '
            'Rebuild against pinned llama.cpp $pinnedLlamaRef.',
      );
    }

    final contextSize =
        nativeContextParamsSize ?? nativeLlamaContextParamsSize();
    final dartContextSize = sizeOf<LlamaContextParams>();
    if (contextSize != null &&
        contextSize > 0 &&
        contextSize != dartContextSize) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelLoadFailed,
        message: 'llama.cpp C-ABI mismatch for llama_context_params: '
            'native=$contextSize bytes, dart=$dartContextSize bytes. '
            'Rebuild against pinned llama.cpp $pinnedLlamaRef.',
      );
    }
  }

  /// Queries `va_runtime_page_size()` (Android/iOS) or `sysconf(_SC_PAGESIZE)`
  /// (desktop macOS/Linux) and returns the OS memory page size in bytes, or
  /// `null` on unsupported platforms.
  int? runtimePageSizeBytes() {
    final helperResult = _queryNativePageSizeHelper();
    if (helperResult != null) {
      return helperResult;
    }
    final name = _scPagesizeConstant();
    if (name == null) {
      return null;
    }
    try {
      final sysconf = DynamicLibrary.process()
          .lookupFunction<_SysconfNative, _SysconfDart>('sysconf');
      final result = sysconf(name);
      return result > 0 ? result : null;
    } catch (_) {
      return null;
    }
  }

  /// Returns whether the runtime page size is compatible with 16 KB ELF
  /// alignment (4 KB, 8 KB, or 16 KB pages).
  bool is16KbPageCompatible() {
    final pageSize = runtimePageSizeBytes();
    if (pageSize == null || pageSize <= 0) {
      return false;
    }
    return pageSize == 16384 || (16384 % pageSize == 0);
  }

  /// Hints the OS kernel to page in [filePath] asynchronously via
  /// `madvise(MADV_WILLNEED)` without holding the mapping open.
  ///
  /// Returns `true` when the kernel accepted the hint, or `false` when the file
  /// is absent/empty, the platform is non-POSIX, or the syscall fails.
  bool prefetchFile(String filePath) {
    if (!(Platform.isLinux ||
        Platform.isAndroid ||
        Platform.isMacOS ||
        Platform.isIOS)) {
      return false;
    }

    final file = File(filePath);
    if (!file.existsSync()) {
      return false;
    }
    final length = file.lengthSync();
    if (length <= 0) {
      return false;
    }

    final process = DynamicLibrary.process();
    final _OpenDart open;
    final _CloseDart close;
    final _MmapDart mmap;
    final _MadviseDart madvise;
    final _MunmapDart munmap;
    try {
      open = process.lookupFunction<_OpenNative, _OpenDart>('open');
      close = process.lookupFunction<_CloseNative, _CloseDart>('close');
      mmap = process.lookupFunction<_MmapNative, _MmapDart>('mmap');
      madvise = process.lookupFunction<_MadviseNative, _MadviseDart>('madvise');
      munmap = process.lookupFunction<_MunmapNative, _MunmapDart>('munmap');
    } catch (_) {
      return false;
    }

    final pathPtr = filePath.toNativeUtf8();
    int fd = -1;
    Pointer<Void> mapped = Pointer<Void>.fromAddress(_mapFailedAddress);
    try {
      fd = open(pathPtr, _oRdOnly);
      if (fd < 0) {
        return false;
      }

      mapped = mmap(nullptr, length, _protRead, _mapPrivate, fd, 0);
      if (mapped.address == _mapFailedAddress) {
        return false;
      }

      return madvise(mapped, length, _madvWillNeed) == 0;
    } catch (_) {
      return false;
    } finally {
      if (mapped.address != _mapFailedAddress) {
        munmap(mapped, length);
      }
      if (fd >= 0) {
        close(fd);
      }
      calloc.free(pathPtr);
    }
  }
}

// ---------------------------------------------------------------------------
// Stock llama.cpp NativeLlmDriver
// ---------------------------------------------------------------------------

bool _nativeAbortCallback(Pointer<Void> userData) {
  if (userData == nullptr) {
    return false;
  }
  return userData.cast<Int32>().value != 0;
}

/// Top-level factory creating a stock `llama.cpp` [NativeLlmDriver] inside the
/// background worker isolate.
NativeLlmDriver createLlamaCppNativeDriver(String? libraryPath) {
  final lib = LlamaCppLibraryResolver.open(explicitPath: libraryPath);
  LlamaCppLibraryResolver.ensureGgmlBackendsLoaded(
    lib,
    explicitLlamaPath: libraryPath,
  );
  return LlamaCppNativeDriver(lib);
}

/// Synchronous `dart:ffi` driver wrapping unmodified stock `llama.cpp`.
class LlamaCppNativeDriver implements NativeLlmDriver {
  /// Resolves required and optional C symbols from [library].
  LlamaCppNativeDriver(
    DynamicLibrary library, {
    PosixPageCacheHelper pageCacheHelper = const PosixPageCacheHelper(),
  }) : _pageCacheHelper = pageCacheHelper {
    _pageCacheHelper.verifyLlamaAbi();
    try {
      _backendInit = library.lookupFunction<_LlamaBackendInitNative,
          _LlamaBackendInitDart>('llama_backend_init');
      _backendFree = library.lookupFunction<_LlamaBackendFreeNative,
          _LlamaBackendFreeDart>('llama_backend_free');
      _modelDefaultParams = library.lookupFunction<
          _LlamaModelDefaultParamsNative,
          _LlamaModelDefaultParamsDart>('llama_model_default_params');
      _contextDefaultParams = library.lookupFunction<
          _LlamaContextDefaultParamsNative,
          _LlamaContextDefaultParamsDart>('llama_context_default_params');
      _samplerChainDefaultParams = library.lookupFunction<
              _LlamaSamplerChainDefaultParamsNative,
              _LlamaSamplerChainDefaultParamsDart>(
          'llama_sampler_chain_default_params');
      _modelLoadFromFile = library.lookupFunction<_LlamaModelLoadFromFileNative,
          _LlamaModelLoadFromFileDart>('llama_model_load_from_file');
      _modelFree =
          library.lookupFunction<_LlamaModelFreeNative, _LlamaModelFreeDart>(
              'llama_model_free');
      _modelGetVocab = library.lookupFunction<_LlamaModelGetVocabNative,
          _LlamaModelGetVocabDart>('llama_model_get_vocab');
      _initFromModel = library.lookupFunction<_LlamaInitFromModelNative,
          _LlamaInitFromModelDart>('llama_init_from_model');
      _contextFree = library
          .lookupFunction<_LlamaFreeNative, _LlamaFreeDart>('llama_free');
      _tokenize =
          library.lookupFunction<_LlamaTokenizeNative, _LlamaTokenizeDart>(
              'llama_tokenize');
      _tokenToPiece = library.lookupFunction<_LlamaTokenToPieceNative,
          _LlamaTokenToPieceDart>('llama_token_to_piece');
      _vocabIsEog =
          library.lookupFunction<_LlamaVocabIsEogNative, _LlamaVocabIsEogDart>(
              'llama_vocab_is_eog');
      _batchGetOne = library.lookupFunction<_LlamaBatchGetOneNative,
          _LlamaBatchGetOneDart>('llama_batch_get_one');
      _decode = library
          .lookupFunction<_LlamaDecodeNative, _LlamaDecodeDart>('llama_decode');
      _samplerChainInit = library.lookupFunction<_LlamaSamplerChainInitNative,
          _LlamaSamplerChainInitDart>('llama_sampler_chain_init');
      _samplerChainAdd = library.lookupFunction<_LlamaSamplerChainAddNative,
          _LlamaSamplerChainAddDart>('llama_sampler_chain_add');
      _samplerInitGrammar = library.lookupFunction<
          _LlamaSamplerInitGrammarNative,
          _LlamaSamplerInitGrammarDart>('llama_sampler_init_grammar');
      _samplerInitGreedy = library.lookupFunction<_LlamaSamplerInitGreedyNative,
          _LlamaSamplerInitGreedyDart>('llama_sampler_init_greedy');
      _samplerInitTemp = library.lookupFunction<_LlamaSamplerInitTempNative,
          _LlamaSamplerInitTempDart>('llama_sampler_init_temp');
      _samplerInitDist = library.lookupFunction<_LlamaSamplerInitDistNative,
          _LlamaSamplerInitDistDart>('llama_sampler_init_dist');
      _samplerSample = library.lookupFunction<_LlamaSamplerSampleNative,
          _LlamaSamplerSampleDart>('llama_sampler_sample');
      _samplerFree = library.lookupFunction<_LlamaSamplerFreeNative,
          _LlamaSamplerFreeDart>('llama_sampler_free');
    } catch (error) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.symbolMissing,
        message: 'Stock llama.cpp library is missing a required C API symbol.',
        cause: error,
      );
    }

    // Optional symbols whose presence varies across upstream llama.cpp tags.
    _getMemory = library.providesSymbol('llama_get_memory')
        ? library.lookupFunction<_LlamaGetMemoryNative, _LlamaGetMemoryDart>(
            'llama_get_memory',
          )
        : null;
    _memoryClear = library.providesSymbol('llama_memory_clear')
        ? library
            .lookupFunction<_LlamaMemoryClearNative, _LlamaMemoryClearDart>(
            'llama_memory_clear',
          )
        : null;
    _kvCacheClear = library.providesSymbol('llama_kv_cache_clear')
        ? library
            .lookupFunction<_LlamaKvCacheClearNative, _LlamaKvCacheClearDart>(
            'llama_kv_cache_clear',
          )
        : null;
    _setAbortCallback = library.providesSymbol('llama_set_abort_callback')
        ? library.lookupFunction<_LlamaSetAbortCallbackNative,
            _LlamaSetAbortCallbackDart>('llama_set_abort_callback')
        : null;
    _adapterLoraInit = library.providesSymbol('llama_adapter_lora_init')
        ? library.lookupFunction<_LlamaAdapterLoraInitNative,
            _LlamaAdapterLoraInitDart>('llama_adapter_lora_init')
        : null;
    _adapterLoraFree = library.providesSymbol('llama_adapter_lora_free')
        ? library.lookupFunction<_LlamaAdapterLoraFreeNative,
            _LlamaAdapterLoraFreeDart>('llama_adapter_lora_free')
        : null;
    _setAdapterLora = library.providesSymbol('llama_set_adapter_lora')
        ? library.lookupFunction<_LlamaSetAdapterLoraNative,
            _LlamaSetAdapterLoraDart>('llama_set_adapter_lora')
        : null;
    _setAdaptersLora = library.providesSymbol('llama_set_adapters_lora')
        ? library.lookupFunction<_LlamaSetAdaptersLoraNative,
            _LlamaSetAdaptersLoraDart>('llama_set_adapters_lora')
        : null;

    if (!_backendInitialized) {
      _backendInit();
      _backendInitialized = true;
    }
  }

  static bool _backendInitialized = false;

  final PosixPageCacheHelper _pageCacheHelper;

  late final _LlamaBackendInitDart _backendInit;
  late final _LlamaBackendFreeDart _backendFree;
  late final _LlamaModelDefaultParamsDart _modelDefaultParams;
  late final _LlamaContextDefaultParamsDart _contextDefaultParams;
  late final _LlamaSamplerChainDefaultParamsDart _samplerChainDefaultParams;
  late final _LlamaModelLoadFromFileDart _modelLoadFromFile;
  late final _LlamaModelFreeDart _modelFree;
  late final _LlamaModelGetVocabDart _modelGetVocab;
  late final _LlamaInitFromModelDart _initFromModel;
  late final _LlamaFreeDart _contextFree;
  late final _LlamaTokenizeDart _tokenize;
  late final _LlamaTokenToPieceDart _tokenToPiece;
  late final _LlamaVocabIsEogDart _vocabIsEog;
  late final _LlamaBatchGetOneDart _batchGetOne;
  late final _LlamaDecodeDart _decode;
  late final _LlamaSamplerChainInitDart _samplerChainInit;
  late final _LlamaSamplerChainAddDart _samplerChainAdd;
  late final _LlamaSamplerInitGrammarDart _samplerInitGrammar;
  late final _LlamaSamplerInitGreedyDart _samplerInitGreedy;
  late final _LlamaSamplerInitTempDart _samplerInitTemp;
  late final _LlamaSamplerInitDistDart _samplerInitDist;
  late final _LlamaSamplerSampleDart _samplerSample;
  late final _LlamaSamplerFreeDart _samplerFree;

  late final _LlamaGetMemoryDart? _getMemory;
  late final _LlamaMemoryClearDart? _memoryClear;
  late final _LlamaKvCacheClearDart? _kvCacheClear;
  late final _LlamaSetAbortCallbackDart? _setAbortCallback;
  late final _LlamaAdapterLoraInitDart? _adapterLoraInit;
  late final _LlamaAdapterLoraFreeDart? _adapterLoraFree;
  late final _LlamaSetAdapterLoraDart? _setAdapterLora;
  late final _LlamaSetAdaptersLoraDart? _setAdaptersLora;

  static final Pointer<NativeFunction<Bool Function(Pointer<Void>)>>
      _abortCallbackPtr = Pointer.fromFunction<Bool Function(Pointer<Void>)>(
    _nativeAbortCallback,
    false,
  );

  Pointer<LlamaModel> _model = nullptr;
  Pointer<LlamaContext> _context = nullptr;
  Pointer<LlamaVocab> _vocab = nullptr;
  Pointer<LlamaAdapterLora> _loraAdapter = nullptr;
  ModelBundlePaths? _loadedPaths;
  int _maxContextTokens = VoiceRuntimeConfig.defaults.maxContextTokens;
  bool _disposed = false;

  @override
  bool get isLoaded => _model != nullptr && _context != nullptr && !_disposed;

  @override
  void load(ModelBundlePaths paths, VoiceRuntimeConfig config) {
    if (_disposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'LlamaCppNativeDriver has already been disposed.',
      );
    }

    unload();

    final modelFile = File(paths.llmModelPath);
    if (!modelFile.existsSync() || modelFile.lengthSync() <= 0) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: 'LLM model file not found or empty: "${paths.llmModelPath}".',
      );
    }

    final loraPath = paths.loraAdapterPath;
    if (loraPath != null) {
      final loraFile = File(loraPath);
      if (!loraFile.existsSync() || loraFile.lengthSync() <= 0) {
        throw NativeEngineException(
          code: NativeEngineErrorCode.modelNotFound,
          message: 'LoRA adapter file not found or empty: "$loraPath".',
        );
      }
    }

    final modelPathPtr = paths.llmModelPath.toNativeUtf8();
    try {
      final modelParams = _modelDefaultParams();
      modelParams.nGpuLayers = config.useGpu ? -1 : 0;
      // LLAMA_LOAD_MODE_MMAP = 1 (memory-map stock GGUF weights without mlock).
      modelParams.loadMode = 1;

      _model = _modelLoadFromFile(modelPathPtr, modelParams);
      if (_model == nullptr) {
        throw NativeEngineException(
          code: NativeEngineErrorCode.modelLoadFailed,
          message: 'llama_model_load_from_file returned null for '
              '"${paths.llmModelPath}".',
        );
      }
    } finally {
      calloc.free(modelPathPtr);
    }

    try {
      _vocab = _modelGetVocab(_model);
      final ctxParams = _contextDefaultParams();
      ctxParams.nCtx = config.maxContextTokens;
      ctxParams.nBatch = config.maxContextTokens;
      ctxParams.nThreads = config.cpuThreads;
      ctxParams.nThreadsBatch = config.cpuThreads;
      ctxParams.noPerf = true;

      _context = _initFromModel(_model, ctxParams);
      if (_context == nullptr) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.contextInitFailed,
          message: 'llama_init_from_model returned null.',
        );
      }

      if (loraPath != null) {
        final initLora = _adapterLoraInit;
        final setLora = _setAdapterLora;
        final setLoras = _setAdaptersLora;
        if (initLora == null || (setLora == null && setLoras == null)) {
          throw const NativeEngineException(
            code: NativeEngineErrorCode.symbolMissing,
            message: 'Loaded llama.cpp library does not expose LoRA APIs.',
          );
        }
        final loraPathPtr = loraPath.toNativeUtf8();
        try {
          _loraAdapter = initLora(_model, loraPathPtr);
          if (_loraAdapter == nullptr) {
            throw NativeEngineException(
              code: NativeEngineErrorCode.modelLoadFailed,
              message: 'Failed to load LoRA adapter "$loraPath".',
            );
          }
          final int status;
          if (setLoras != null) {
            final adaptersPtr = calloc<Pointer<LlamaAdapterLora>>(1);
            final scalesPtr = calloc<Float>(1);
            try {
              adaptersPtr.value = _loraAdapter;
              scalesPtr.value = 1.0;
              status = setLoras(_context, adaptersPtr, 1, scalesPtr);
            } finally {
              calloc.free(adaptersPtr);
              calloc.free(scalesPtr);
            }
          } else {
            status = setLora!(_context, _loraAdapter, 1.0);
          }
          if (status != 0) {
            throw NativeEngineException(
              code: NativeEngineErrorCode.modelLoadFailed,
              message: 'llama_set_adapters_lora failed with status $status.',
            );
          }
        } finally {
          calloc.free(loraPathPtr);
        }
      }

      _loadedPaths = paths;
      _maxContextTokens = config.maxContextTokens;
    } catch (_) {
      unload();
      rethrow;
    }
  }

  @override
  void preWarm() {
    final paths = _loadedPaths;
    if (!isLoaded || paths == null) {
      return;
    }
    _pageCacheHelper.prefetchFile(paths.llmModelPath);
    final loraPath = paths.loraAdapterPath;
    if (loraPath != null) {
      _pageCacheHelper.prefetchFile(loraPath);
    }
  }

  @override
  bool validateGrammar(String grammarGbnf) {
    if (!isLoaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot validate GBNF grammar before loading a model.',
      );
    }
    final grammarPtr = grammarGbnf.toNativeUtf8();
    final rootPtr = 'root'.toNativeUtf8();
    try {
      final sampler = _samplerInitGrammar(_vocab, grammarPtr, rootPtr);
      if (sampler == nullptr) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.grammarInvalid,
          message: 'llama_sampler_init_grammar rejected the GBNF grammar.',
        );
      }
      _samplerFree(sampler);
      return true;
    } finally {
      calloc.free(grammarPtr);
      calloc.free(rootPtr);
    }
  }

  @override
  NativeGenerateOutput generate(
    LlmGenerationRequest request, {
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!isLoaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot generate before loading a model.',
      );
    }

    final stopwatch = Stopwatch()..start();
    _clearKvCache();

    final setAbort = _setAbortCallback;
    if (setAbort != null && abortFlagAddress != 0) {
      setAbort(
        _context,
        _abortCallbackPtr,
        Pointer<Void>.fromAddress(abortFlagAddress),
      );
    }

    Pointer<LlamaSampler> samplerChain = nullptr;
    Pointer<Int32> promptTokensPtr = nullptr;
    Pointer<Int32> singleTokenPtr = nullptr;
    Pointer<Char> pieceBuf = nullptr;

    try {
      // Encode prompt as UTF-8 bytes so multi-byte Turkish characters pass
      // exact byte counts to llama_tokenize (never UTF-16 code unit length).
      final promptBytes = utf8.encode(request.prompt);
      final promptPtr = malloc<Uint8>(promptBytes.length);
      int nPromptTokens;
      try {
        promptPtr.asTypedList(promptBytes.length).setAll(0, promptBytes);
        final negCount = _tokenize(
          _vocab,
          promptPtr.cast<Char>(),
          promptBytes.length,
          nullptr,
          0,
          true,
          true,
        );
        nPromptTokens = negCount < 0 ? -negCount : negCount;
        if (nPromptTokens <= 0) {
          throw const NativeEngineException(
            code: NativeEngineErrorCode.inferenceFailed,
            message: 'llama_tokenize returned no tokens for prompt.',
          );
        }

        promptTokensPtr = calloc<Int32>(nPromptTokens);
        final actual = _tokenize(
          _vocab,
          promptPtr.cast<Char>(),
          promptBytes.length,
          promptTokensPtr,
          nPromptTokens,
          true,
          true,
        );
        if (actual < 0) {
          throw NativeEngineException(
            code: NativeEngineErrorCode.inferenceFailed,
            message: 'llama_tokenize failed with status $actual.',
          );
        }
        nPromptTokens = actual;
      } finally {
        malloc.free(promptPtr);
      }

      if (nPromptTokens >= _maxContextTokens) {
        throw NativeEngineException(
          code: NativeEngineErrorCode.contextOverflow,
          message: 'Prompt requires $nPromptTokens tokens, exceeding '
              'maxContextTokens=$_maxContextTokens.',
        );
      }

      if (isCancelled()) {
        stopwatch.stop();
        return NativeGenerateOutput(
          text: '',
          duration: stopwatch.elapsed,
          tokensGenerated: 0,
          cancelled: true,
        );
      }

      // Build sampler chain with optional GBNF grammar constraint.
      final chainParams = _samplerChainDefaultParams();
      chainParams.noPerf = true;
      samplerChain = _samplerChainInit(chainParams);

      final grammar = request.grammarGbnf;
      if (grammar != null && grammar.isNotEmpty) {
        final grammarPtr = grammar.toNativeUtf8();
        final rootPtr = 'root'.toNativeUtf8();
        try {
          final grammarSampler =
              _samplerInitGrammar(_vocab, grammarPtr, rootPtr);
          if (grammarSampler == nullptr) {
            throw const NativeEngineException(
              code: NativeEngineErrorCode.grammarInvalid,
              message: 'llama_sampler_init_grammar rejected the GBNF grammar.',
            );
          }
          _samplerChainAdd(samplerChain, grammarSampler);
        } finally {
          calloc.free(grammarPtr);
          calloc.free(rootPtr);
        }
      }

      if (request.temperature <= 0.0) {
        _samplerChainAdd(samplerChain, _samplerInitGreedy());
      } else {
        _samplerChainAdd(samplerChain, _samplerInitTemp(request.temperature));
        _samplerChainAdd(samplerChain, _samplerInitDist(0));
      }

      // Prompt prefill.
      final prefillBatch = _batchGetOne(promptTokensPtr, nPromptTokens);
      final prefillStatus = _decode(_context, prefillBatch);
      if (prefillStatus != 0) {
        if (isCancelled()) {
          stopwatch.stop();
          return NativeGenerateOutput(
            text: '',
            duration: stopwatch.elapsed,
            tokensGenerated: 0,
            cancelled: true,
          );
        }
        throw NativeEngineException(
          code: NativeEngineErrorCode.inferenceFailed,
          message: 'Prompt prefill llama_decode failed with $prefillStatus.',
        );
      }

      // Token-by-token decode loop accumulating raw UTF-8 bytes so multi-byte
      // Turkish diacritics split across BPE tokens decode cleanly at the end.
      final outputBytes = BytesBuilder(copy: false);
      const pieceBufCapacity = 256;
      pieceBuf = calloc<Char>(pieceBufCapacity);
      singleTokenPtr = calloc<Int32>(1);

      var generatedCount = 0;
      var cancelled = false;
      final remainingCtx = _maxContextTokens - nPromptTokens;
      final maxGenerateTokens = math.min(request.maxTokens, remainingCtx);

      for (var i = 0; i < maxGenerateTokens; i++) {
        if (isCancelled()) {
          cancelled = true;
          break;
        }

        final nextToken = _samplerSample(samplerChain, _context, -1);
        if (_vocabIsEog(_vocab, nextToken)) {
          break;
        }
        // Note: llama_sampler_sample() already calls llama_sampler_accept()
        // internally in stock llama.cpp; accepting a second time corrupts the
        // GBNF grammar stack.

        final pieceLen = _tokenToPiece(
          _vocab,
          nextToken,
          pieceBuf,
          pieceBufCapacity,
          0,
          false,
        );
        if (pieceLen > 0) {
          final slice =
              pieceBuf.cast<Uint8>().asTypedList(pieceLen).sublist(0, pieceLen);
          outputBytes.add(slice);
        } else if (pieceLen < 0) {
          final required = -pieceLen;
          final bigBuf = calloc<Char>(required);
          try {
            final retryLen = _tokenToPiece(
              _vocab,
              nextToken,
              bigBuf,
              required,
              0,
              false,
            );
            if (retryLen > 0) {
              outputBytes.add(
                bigBuf.cast<Uint8>().asTypedList(retryLen).sublist(0, retryLen),
              );
            }
          } finally {
            calloc.free(bigBuf);
          }
        }

        generatedCount++;
        singleTokenPtr.value = nextToken;
        final nextBatch = _batchGetOne(singleTokenPtr, 1);
        final decodeStatus = _decode(_context, nextBatch);
        if (decodeStatus != 0) {
          if (isCancelled()) {
            cancelled = true;
            break;
          }
          throw NativeEngineException(
            code: NativeEngineErrorCode.inferenceFailed,
            message: 'Decode step failed with status $decodeStatus.',
          );
        }
      }

      stopwatch.stop();
      final decodedText = utf8.decode(
        outputBytes.takeBytes(),
        allowMalformed: true,
      );
      return NativeGenerateOutput(
        text: decodedText,
        duration: stopwatch.elapsed,
        tokensGenerated: generatedCount,
        cancelled: cancelled,
      );
    } finally {
      if (setAbort != null && abortFlagAddress != 0) {
        setAbort(_context, nullptr, nullptr);
      }
      if (pieceBuf != nullptr) {
        calloc.free(pieceBuf);
      }
      if (singleTokenPtr != nullptr) {
        calloc.free(singleTokenPtr);
      }
      if (promptTokensPtr != nullptr) {
        calloc.free(promptTokensPtr);
      }
      if (samplerChain != nullptr) {
        _samplerFree(samplerChain);
      }
    }
  }

  void _clearKvCache() {
    final getMemory = _getMemory;
    final memoryClear = _memoryClear;
    if (getMemory != null && memoryClear != null) {
      final memory = getMemory(_context);
      if (memory != nullptr) {
        memoryClear(memory, true);
        return;
      }
    }
    final kvClear = _kvCacheClear;
    if (kvClear != null) {
      kvClear(_context);
    }
  }

  @override
  void unload() {
    if (_loraAdapter != nullptr) {
      _adapterLoraFree?.call(_loraAdapter);
      _loraAdapter = nullptr;
    }
    if (_context != nullptr) {
      _contextFree(_context);
      _context = nullptr;
    }
    if (_model != nullptr) {
      _modelFree(_model);
      _model = nullptr;
    }
    _vocab = nullptr;
    _loadedPaths = null;
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unload();
    // Intentionally do not call _backendFree() because backend state is
    // process-global and may still be used by STT/VAD or a recreated engine.
    final _ = _backendFree;
  }
}
