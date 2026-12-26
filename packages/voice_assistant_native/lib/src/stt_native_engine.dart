import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'llama_cpp_bindings.dart';
import 'native_worker_isolate.dart';

// ---------------------------------------------------------------------------
// Stock whisper.cpp C API Bindings (ggml-org/whisper.cpp v1.9.6 ABI)
// ---------------------------------------------------------------------------
//
// Provisional pre-T07 default STT runtime using unmodified upstream stock
// `whisper.cpp` (unified `ggml` stack with `llama.cpp`), loaded via local
// filesystem paths (MDM Option B — zero custom asset-loader forks).
//
// Transcription semantics (`task="transcribe"`, `translate = false`) are
// unconditionally enforced. Post-T07, `sherpa_onnx` can be swapped in behind
// [SttEngine] by supplying an alternate [NativeSttDriverFactory].

/// Opaque handle to `struct whisper_context`.
final class WhisperContext extends Opaque {}

/// Mirror of `struct whisper_context_params` in stock `include/whisper.h`.
final class WhisperContextParams extends Struct {
  @Bool()
  external bool useGpu;

  @Bool()
  external bool flashAttn;

  @Int32()
  external int gpuDevice;

  @Bool()
  external bool dtwTokenTimestamps;

  @Int32()
  external int dtwAheadsPreset;

  @Int32()
  external int dtwNTop;

  @Size()
  external int dtwAheadsNHeads;

  external Pointer<Void> dtwAheadsHeads;

  @Size()
  external int dtwMemSize;
}

/// Mirror of `struct whisper_vad_params` in stock `include/whisper.h`.
final class WhisperVadParams extends Struct {
  @Float()
  external double threshold;

  @Int32()
  external int minSpeechDurationMs;

  @Int32()
  external int minSilenceDurationMs;

  @Float()
  external double maxSpeechDurationS;

  @Int32()
  external int speechPadMs;

  @Float()
  external double samplesOverlap;
}

/// Mirror of greedy sub-struct inside `struct whisper_full_params`.
final class WhisperGreedyParams extends Struct {
  @Int32()
  external int bestOf;
}

/// Mirror of beam-search sub-struct inside `struct whisper_full_params`.
final class WhisperBeamSearchParams extends Struct {
  @Int32()
  external int beamSize;

  @Float()
  external double patience;
}

/// Mirror of `struct whisper_full_params` in stock `include/whisper.h`
/// (`ggml-org/whisper.cpp` v1.7.x).
final class WhisperFullParams extends Struct {
  @Int32()
  external int strategy;

  @Int32()
  external int nThreads;

  @Int32()
  external int nMaxTextCtx;

  @Int32()
  external int offsetMs;

  @Int32()
  external int durationMs;

  @Bool()
  external bool translate;

  @Bool()
  external bool noContext;

  @Bool()
  external bool noTimestamps;

  @Bool()
  external bool singleSegment;

  @Bool()
  external bool printSpecial;

  @Bool()
  external bool printProgress;

  @Bool()
  external bool printRealtime;

  @Bool()
  external bool printTimestamps;

  @Bool()
  external bool tokenTimestamps;

  @Float()
  external double tholdPt;

  @Float()
  external double tholdPtsum;

  @Int32()
  external int maxLen;

  @Bool()
  external bool splitOnWord;

  @Int32()
  external int maxTokens;

  @Bool()
  external bool debugMode;

  @Int32()
  external int audioCtx;

  @Bool()
  external bool tdrzEnable;

  external Pointer<Utf8> suppressRegex;

  external Pointer<Utf8> initialPrompt;

  @Bool()
  external bool carryInitialPrompt;

  external Pointer<Int32> promptTokens;

  @Int32()
  external int promptNTokens;

  external Pointer<Utf8> language;

  @Bool()
  external bool detectLanguage;

  @Bool()
  external bool suppressBlank;

  @Bool()
  external bool suppressNst;

  @Float()
  external double temperature;

  @Float()
  external double maxInitialTs;

  @Float()
  external double lengthPenalty;

  @Float()
  external double temperatureInc;

  @Float()
  external double entropyThold;

  @Float()
  external double logprobThold;

  @Float()
  external double noSpeechThold;

  external WhisperGreedyParams greedy;
  external WhisperBeamSearchParams beamSearch;

  external Pointer<Void> newSegmentCallback;
  external Pointer<Void> newSegmentCallbackUserData;

  external Pointer<Void> progressCallback;
  external Pointer<Void> progressCallbackUserData;

  external Pointer<Void> encoderBeginCallback;
  external Pointer<Void> encoderBeginCallbackUserData;

  external Pointer<NativeFunction<Bool Function(Pointer<Void>)>> abortCallback;
  external Pointer<Void> abortCallbackUserData;

  external Pointer<Void> logitsFilterCallback;
  external Pointer<Void> logitsFilterCallbackUserData;

  external Pointer<Pointer<Void>> grammarRules;

  @Size()
  external int nGrammarRules;

  @Size()
  external int iStartRule;

  @Float()
  external double grammarPenalty;

  @Bool()
  external bool vad;

  external Pointer<Utf8> vadModelPath;

  external WhisperVadParams vadParams;
}

// Native function typedefs.
typedef _WhisperContextDefaultParamsNative = WhisperContextParams Function();
typedef _WhisperContextDefaultParamsDart = WhisperContextParams Function();

typedef _WhisperInitFromFileWithParamsNative = Pointer<WhisperContext> Function(
  Pointer<Utf8>,
  WhisperContextParams,
);
typedef _WhisperInitFromFileWithParamsDart = Pointer<WhisperContext> Function(
  Pointer<Utf8>,
  WhisperContextParams,
);

typedef _WhisperFreeNative = Void Function(Pointer<WhisperContext>);
typedef _WhisperFreeDart = void Function(Pointer<WhisperContext>);

typedef _WhisperFullDefaultParamsNative = WhisperFullParams Function(Int32);
typedef _WhisperFullDefaultParamsDart = WhisperFullParams Function(int);

typedef _WhisperFullDefaultParamsByRefNative = Pointer<WhisperFullParams>
    Function(Int32);
typedef _WhisperFullDefaultParamsByRefDart = Pointer<WhisperFullParams>
    Function(int);

typedef _WhisperFreeParamsNative = Void Function(Pointer<WhisperFullParams>);
typedef _WhisperFreeParamsDart = void Function(Pointer<WhisperFullParams>);

typedef _WhisperFullNative = Int32 Function(
  Pointer<WhisperContext>,
  WhisperFullParams,
  Pointer<Float>,
  Int32,
);
typedef _WhisperFullDart = int Function(
  Pointer<WhisperContext>,
  WhisperFullParams,
  Pointer<Float>,
  int,
);

typedef _WhisperFullNSegmentsNative = Int32 Function(Pointer<WhisperContext>);
typedef _WhisperFullNSegmentsDart = int Function(Pointer<WhisperContext>);

typedef _WhisperFullGetSegmentTextNative = Pointer<Utf8> Function(
  Pointer<WhisperContext>,
  Int32,
);
typedef _WhisperFullGetSegmentTextDart = Pointer<Utf8> Function(
  Pointer<WhisperContext>,
  int,
);

typedef _WhisperFullNTokensNative = Int32 Function(
  Pointer<WhisperContext>,
  Int32,
);
typedef _WhisperFullNTokensDart = int Function(
  Pointer<WhisperContext>,
  int,
);

typedef _WhisperFullGetTokenPNative = Float Function(
  Pointer<WhisperContext>,
  Int32,
  Int32,
);
typedef _WhisperFullGetTokenPDart = double Function(
  Pointer<WhisperContext>,
  int,
  int,
);

typedef _WhisperFullGetTokenIdNative = Int32 Function(
  Pointer<WhisperContext>,
  Int32,
  Int32,
);
typedef _WhisperFullGetTokenIdDart = int Function(
  Pointer<WhisperContext>,
  int,
  int,
);

typedef _WhisperTokenEotNative = Int32 Function(Pointer<WhisperContext>);
typedef _WhisperTokenEotDart = int Function(Pointer<WhisperContext>);

typedef _WhisperFullLangIdNative = Int32 Function(Pointer<WhisperContext>);
typedef _WhisperFullLangIdDart = int Function(Pointer<WhisperContext>);

typedef _WhisperLangStrNative = Pointer<Utf8> Function(Int32);
typedef _WhisperLangStrDart = Pointer<Utf8> Function(int);

// ---------------------------------------------------------------------------
// Library Resolution & PCM Helpers
// ---------------------------------------------------------------------------

/// Expected audio sample rate for stock `whisper.cpp` and Silero VAD.
const int whisperExpectedSampleRateHz = 16000;

/// Resolves and opens the stock `whisper.cpp` shared library.
final class WhisperCppLibraryResolver {
  const WhisperCppLibraryResolver._();

  /// Environment variable checked when no explicit library path is passed.
  static const String envVarName = 'VOICE_ASSISTANT_WHISPER_LIB';

  /// Returns the default candidate library name for the current platform, or
  /// `null` on platforms that link statically (e.g., iOS).
  static String? defaultLibraryName() {
    if (Platform.isAndroid || Platform.isLinux) {
      return 'libwhisper.so';
    }
    if (Platform.isMacOS) {
      return 'libwhisper.dylib';
    }
    if (Platform.isWindows) {
      return 'whisper.dll';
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
  /// (e.g. Homebrew `ggml` 1.3.0 paired with standalone `whisper.cpp` 1.9.6).
  ///
  /// Safe to call repeatedly; silently returns when the symbol is unavailable
  /// (such as statically linked builds that do not ship plugin backends).
  static void ensureGgmlBackendsLoaded(
    DynamicLibrary whisperLibrary, {
    String? explicitWhisperPath,
  }) {
    if (_ggmlBackendsLoaded) {
      return;
    }

    DynamicLibrary? candidate;
    if (whisperLibrary.providesSymbol('ggml_backend_load_all')) {
      candidate = whisperLibrary;
    } else if (DynamicLibrary.process()
        .providesSymbol('ggml_backend_load_all')) {
      candidate = DynamicLibrary.process();
    } else {
      final ggmlName = Platform.isMacOS
          ? 'libggml.dylib'
          : (Platform.isAndroid || Platform.isLinux ? 'libggml.so' : null);
      if (ggmlName != null) {
        final pathsToTry = <String>[];
        if (explicitWhisperPath != null &&
            explicitWhisperPath.trim().isNotEmpty) {
          final parentDir = File(explicitWhisperPath.trim()).parent.path;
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

  /// Opens the stock `whisper.cpp` [DynamicLibrary], throwing a typed
  /// [NativeEngineException] with [NativeEngineErrorCode.libraryNotFound] on
  /// failure.
  static DynamicLibrary open({String? explicitPath}) {
    final resolved = resolvePath(explicitPath: explicitPath);
    if (Platform.isIOS && explicitPath == null) {
      try {
        return DynamicLibrary.open('whisper.framework/whisper');
      } catch (openError) {
        try {
          final process = DynamicLibrary.process();
          if (process.providesSymbol('whisper_init_from_file_with_params')) {
            return process;
          }
        } catch (_) {
          // Fall through to typed error below.
        }
        throw NativeEngineException(
          code: NativeEngineErrorCode.libraryNotFound,
          message: 'Failed to load whisper.framework/whisper or locate '
              'whisper_init_from_file_with_params in the iOS process image.',
          cause: openError,
        );
      }
    }

    if (resolved == null) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message: 'No stock whisper.cpp library configured for '
            '${Platform.operatingSystem}.',
      );
    }

    try {
      return DynamicLibrary.open(resolved);
    } catch (error) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message: 'Failed to load stock whisper.cpp library "$resolved". '
            'Provide a valid path or set $envVarName.',
        cause: error,
      );
    }
  }
}

/// Converts mono signed 16-bit PCM samples into normalized `float32` samples
/// in `[-1.0, 1.0]` as expected by stock `whisper.cpp` and Silero VAD.
Float32List convertPcm16ToFloat32(Int16List pcm) {
  final out = Float32List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    final normalized = pcm[i] / 32768.0;
    if (normalized > 1.0) {
      out[i] = 1.0;
    } else if (normalized < -1.0) {
      out[i] = -1.0;
    } else {
      out[i] = normalized;
    }
  }
  return out;
}

/// Normalizes an optional ISO 639-1 language tag (e.g., `"TR"` or `" tr "`)
/// for `whisper.cpp`, returning `null` when empty or `"auto"`.
String? normalizeSttLanguage(String? language) {
  if (language == null) {
    return null;
  }
  final normalized = language.trim().toLowerCase();
  if (normalized.isEmpty || normalized == 'auto') {
    return null;
  }
  return normalized;
}

// ---------------------------------------------------------------------------
// Stock whisper.cpp NativeSttDriver
// ---------------------------------------------------------------------------

bool _whisperAbortCallback(Pointer<Void> userData) {
  if (userData == nullptr) {
    return false;
  }
  return userData.cast<Int32>().value != 0;
}

/// Top-level factory creating a stock `whisper.cpp` [NativeSttDriver] inside
/// the background worker isolate.
NativeSttDriver createWhisperCppSttDriver(String? libraryPath) {
  final lib = WhisperCppLibraryResolver.open(explicitPath: libraryPath);
  WhisperCppLibraryResolver.ensureGgmlBackendsLoaded(
    lib,
    explicitWhisperPath: libraryPath,
  );
  return WhisperCppNativeSttDriver(lib);
}

/// Verifies that Dart's mirrored [WhisperFullParams] matches the C ABI size
/// reported by `va_whisper_full_params_size()` when compiled with
/// `VA_CHECK_WHISPER_ABI`.
///
/// Throws [NativeEngineException] with [NativeEngineErrorCode.modelLoadFailed]
/// on mismatch.
void verifyWhisperAbi({
  int? nativeFullParamsSize,
  PosixPageCacheHelper pageCacheHelper = const PosixPageCacheHelper(),
}) {
  final nativeSize =
      nativeFullParamsSize ?? pageCacheHelper.nativeWhisperFullParamsSize();
  final dartSize = sizeOf<WhisperFullParams>();
  if (nativeSize != null && nativeSize > 0 && nativeSize != dartSize) {
    throw NativeEngineException(
      code: NativeEngineErrorCode.modelLoadFailed,
      message: 'whisper.cpp C-ABI mismatch for whisper_full_params: '
          'native=$nativeSize bytes, dart=$dartSize bytes. '
          'Rebuild against pinned whisper.cpp '
          '${PosixPageCacheHelper.pinnedWhisperRef}.',
    );
  }
}

/// Synchronous `dart:ffi` STT driver wrapping unmodified stock `whisper.cpp`.
///
/// Always enforces `task="transcribe"` (`params.translate = false`).
class WhisperCppNativeSttDriver implements NativeSttDriver {
  /// Resolves required and optional C symbols from [library].
  WhisperCppNativeSttDriver(
    DynamicLibrary library, {
    PosixPageCacheHelper pageCacheHelper = const PosixPageCacheHelper(),
  }) {
    verifyWhisperAbi(pageCacheHelper: pageCacheHelper);
    try {
      _contextDefaultParams = library.lookupFunction<
          _WhisperContextDefaultParamsNative,
          _WhisperContextDefaultParamsDart>('whisper_context_default_params');
      _initFromFileWithParams = library.lookupFunction<
              _WhisperInitFromFileWithParamsNative,
              _WhisperInitFromFileWithParamsDart>(
          'whisper_init_from_file_with_params');
      _free = library
          .lookupFunction<_WhisperFreeNative, _WhisperFreeDart>('whisper_free');
      _fullDefaultParams = library.lookupFunction<
          _WhisperFullDefaultParamsNative,
          _WhisperFullDefaultParamsDart>('whisper_full_default_params');
      _full = library
          .lookupFunction<_WhisperFullNative, _WhisperFullDart>('whisper_full');
      _fullNSegments = library.lookupFunction<_WhisperFullNSegmentsNative,
          _WhisperFullNSegmentsDart>('whisper_full_n_segments');
      _fullGetSegmentText = library.lookupFunction<
          _WhisperFullGetSegmentTextNative,
          _WhisperFullGetSegmentTextDart>('whisper_full_get_segment_text');
    } catch (error) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.symbolMissing,
        message:
            'Stock whisper.cpp library is missing a required C API symbol.',
        cause: error,
      );
    }

    // Optional helpers whose availability varies across whisper.cpp releases.
    _fullDefaultParamsByRef =
        library.providesSymbol('whisper_full_default_params_by_ref')
            ? library.lookupFunction<_WhisperFullDefaultParamsByRefNative,
                _WhisperFullDefaultParamsByRefDart>(
                'whisper_full_default_params_by_ref',
              )
            : null;
    _freeParams = library.providesSymbol('whisper_free_params')
        ? library.lookupFunction<_WhisperFreeParamsNative,
            _WhisperFreeParamsDart>('whisper_free_params')
        : null;
    _fullNTokens = library.providesSymbol('whisper_full_n_tokens')
        ? library.lookupFunction<_WhisperFullNTokensNative,
            _WhisperFullNTokensDart>('whisper_full_n_tokens')
        : null;
    _fullGetTokenP = library.providesSymbol('whisper_full_get_token_p')
        ? library.lookupFunction<_WhisperFullGetTokenPNative,
            _WhisperFullGetTokenPDart>('whisper_full_get_token_p')
        : null;
    _fullGetTokenId = library.providesSymbol('whisper_full_get_token_id')
        ? library.lookupFunction<_WhisperFullGetTokenIdNative,
            _WhisperFullGetTokenIdDart>('whisper_full_get_token_id')
        : null;
    _tokenEot = library.providesSymbol('whisper_token_eot')
        ? library.lookupFunction<_WhisperTokenEotNative, _WhisperTokenEotDart>(
            'whisper_token_eot',
          )
        : null;
    _fullLangId = library.providesSymbol('whisper_full_lang_id')
        ? library.lookupFunction<_WhisperFullLangIdNative,
            _WhisperFullLangIdDart>('whisper_full_lang_id')
        : null;
    _langStr = library.providesSymbol('whisper_lang_str')
        ? library.lookupFunction<_WhisperLangStrNative, _WhisperLangStrDart>(
            'whisper_lang_str',
          )
        : null;
  }

  /// Fixed task invariant required by [SttEngine] (never `"translate"`).
  static const String taskMode = 'transcribe';

  static const int _samplingGreedy = 0;

  static final Pointer<NativeFunction<Bool Function(Pointer<Void>)>>
      _abortCallbackPtr = Pointer.fromFunction<Bool Function(Pointer<Void>)>(
    _whisperAbortCallback,
    false,
  );

  late final _WhisperContextDefaultParamsDart _contextDefaultParams;
  late final _WhisperInitFromFileWithParamsDart _initFromFileWithParams;
  late final _WhisperFreeDart _free;
  late final _WhisperFullDefaultParamsDart _fullDefaultParams;
  late final _WhisperFullDart _full;
  late final _WhisperFullNSegmentsDart _fullNSegments;
  late final _WhisperFullGetSegmentTextDart _fullGetSegmentText;

  late final _WhisperFullDefaultParamsByRefDart? _fullDefaultParamsByRef;
  late final _WhisperFreeParamsDart? _freeParams;
  late final _WhisperFullNTokensDart? _fullNTokens;
  late final _WhisperFullGetTokenPDart? _fullGetTokenP;
  late final _WhisperFullGetTokenIdDart? _fullGetTokenId;
  late final _WhisperTokenEotDart? _tokenEot;
  late final _WhisperFullLangIdDart? _fullLangId;
  late final _WhisperLangStrDart? _langStr;

  Pointer<WhisperContext> _context = nullptr;
  int _cpuThreads = VoiceRuntimeConfig.defaults.cpuThreads;
  String? _initialPrompt;
  bool _disposed = false;

  @override
  bool get isLoaded => _context != nullptr && !_disposed;

  @override
  void load(String modelPath, VoiceRuntimeConfig config) {
    if (_disposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'WhisperCppNativeSttDriver has already been disposed.',
      );
    }

    unload();

    final file = File(modelPath);
    if (!file.existsSync() || file.lengthSync() <= 0) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: 'STT model file not found or empty: "$modelPath".',
      );
    }

    final pathPtr = modelPath.toNativeUtf8();
    try {
      final ctxParams = _contextDefaultParams();
      ctxParams.useGpu = config.useGpu;
      ctxParams.flashAttn = false;

      _context = _initFromFileWithParams(pathPtr, ctxParams);
      if (_context == nullptr) {
        throw NativeEngineException(
          code: NativeEngineErrorCode.modelLoadFailed,
          message:
              'whisper_init_from_file_with_params returned null for "$modelPath".',
        );
      }
      _cpuThreads = config.cpuThreads;
      _initialPrompt = config.sttInitialPrompt?.trim();
    } finally {
      calloc.free(pathPtr);
    }
  }

  @override
  NativeSttOutput transcribe(
    Int16List pcm, {
    required int sampleRateHz,
    String? forcedLanguage,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!isLoaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot transcribe before loading an STT model.',
      );
    }
    if (sampleRateHz != whisperExpectedSampleRateHz) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.inferenceFailed,
        message: 'Unsupported STT sample rate $sampleRateHz Hz. '
            'Expected $whisperExpectedSampleRateHz Hz mono 16-bit PCM.',
      );
    }

    final stopwatch = Stopwatch()..start();
    if (pcm.isEmpty) {
      stopwatch.stop();
      return NativeSttOutput(
        text: '',
        duration: stopwatch.elapsed,
        language: normalizeSttLanguage(forcedLanguage),
      );
    }
    if (isCancelled()) {
      stopwatch.stop();
      return NativeSttOutput(
        text: '',
        duration: stopwatch.elapsed,
        cancelled: true,
      );
    }

    final floatSamples = convertPcm16ToFloat32(pcm);
    final samplesPtr = calloc<Float>(floatSamples.length);
    Pointer<Utf8> langPtr = nullptr;
    Pointer<Utf8> initialPromptPtr = nullptr;
    Pointer<WhisperFullParams> heapParamsPtr = nullptr;

    try {
      samplesPtr.asTypedList(floatSamples.length).setAll(0, floatSamples);

      final normalizedLang = normalizeSttLanguage(forcedLanguage);
      langPtr = (normalizedLang ?? 'auto').toNativeUtf8();

      final byRef = _fullDefaultParamsByRef;
      final WhisperFullParams params;
      if (byRef != null) {
        heapParamsPtr = byRef(_samplingGreedy);
        params = heapParamsPtr.ref;
      } else {
        params = _fullDefaultParams(_samplingGreedy);
      }

      // Enforce transcription semantics only (never translation) and pin
      // CPU threads from VoiceRuntimeConfig.cpuThreads.
      params.nThreads = _cpuThreads;
      params.translate = false;
      params.noContext = true;
      params.noTimestamps = true;
      params.singleSegment = false;
      params.printSpecial = false;
      params.printProgress = false;
      params.printRealtime = false;
      params.printTimestamps = false;
      params.language = langPtr;
      final promptHint = _initialPrompt;
      if (promptHint != null && promptHint.isNotEmpty) {
        initialPromptPtr = promptHint.toNativeUtf8();
        params.initialPrompt = initialPromptPtr;
      }
      // In whisper.cpp, setting detect_language = true stops right after
      // language identification without decoding text. Passing language="auto"
      // with detect_language = false performs auto-detection AND transcription.
      params.detectLanguage = false;
      params.temperature = 0.0;
      params.vad = false;

      if (abortFlagAddress != 0) {
        params.abortCallback = _abortCallbackPtr;
        params.abortCallbackUserData =
            Pointer<Void>.fromAddress(abortFlagAddress);
      }

      final status = _full(_context, params, samplesPtr, floatSamples.length);
      if (isCancelled()) {
        stopwatch.stop();
        return NativeSttOutput(
          text: '',
          duration: stopwatch.elapsed,
          cancelled: true,
        );
      }
      if (status != 0) {
        throw NativeEngineException(
          code: NativeEngineErrorCode.inferenceFailed,
          message: 'whisper_full failed with status $status.',
        );
      }

      final segmentCount = _fullNSegments(_context);
      final buffer = StringBuffer();
      var confidenceSum = 0.0;
      var confidenceCount = 0;

      final eotToken = _tokenEot?.call(_context);
      final nTokensFn = _fullNTokens;
      final tokenPFn = _fullGetTokenP;
      final tokenIdFn = _fullGetTokenId;

      for (var i = 0; i < segmentCount; i++) {
        final textPtr = _fullGetSegmentText(_context, i);
        if (textPtr != nullptr) {
          buffer.write(textPtr.toDartString());
        }

        if (nTokensFn != null && tokenPFn != null) {
          final tokenCount = nTokensFn(_context, i);
          for (var j = 0; j < tokenCount; j++) {
            if (eotToken != null && tokenIdFn != null) {
              final tokenId = tokenIdFn(_context, i, j);
              if (tokenId >= eotToken) {
                continue;
              }
            }
            final prob = tokenPFn(_context, i, j);
            if (!prob.isNaN && prob.isFinite) {
              confidenceSum += prob.clamp(0.0, 1.0);
              confidenceCount++;
            }
          }
        }
      }

      String? resolvedLanguage = normalizedLang;
      if (resolvedLanguage == null) {
        final langIdFn = _fullLangId;
        final langStrFn = _langStr;
        if (langIdFn != null && langStrFn != null) {
          final id = langIdFn(_context);
          if (id >= 0) {
            final strPtr = langStrFn(id);
            if (strPtr != nullptr) {
              resolvedLanguage = normalizeSttLanguage(strPtr.toDartString());
            }
          }
        }
      }

      final avgConfidence = confidenceCount > 0
          ? (confidenceSum / confidenceCount).clamp(0.0, 1.0)
          : null;

      stopwatch.stop();
      return NativeSttOutput(
        text: buffer.toString().trim(),
        duration: stopwatch.elapsed,
        language: resolvedLanguage,
        averageConfidence: avgConfidence,
      );
    } finally {
      if (heapParamsPtr != nullptr) {
        _freeParams?.call(heapParamsPtr);
      }
      if (initialPromptPtr != nullptr) {
        calloc.free(initialPromptPtr);
      }
      if (langPtr != nullptr) {
        calloc.free(langPtr);
      }
      calloc.free(samplesPtr);
    }
  }

  @override
  void unload() {
    if (_context != nullptr) {
      _free(_context);
      _context = nullptr;
    }
    _initialPrompt = null;
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unload();
  }
}

// ---------------------------------------------------------------------------
// SttNativeEngine (Main Isolate Facade Implementing SttEngine)
// ---------------------------------------------------------------------------

/// Offline [SttEngine] backed by a synchronous [NativeSttDriver] running inside
/// a background [NativeWorkerIsolate].
///
/// Defaults to stock `whisper.cpp` (unified `ggml` stack with `llama.cpp`,
/// `task="transcribe"` unconditionally enforced) as the provisional pre-T07
/// runtime. Pass a custom [driverFactory] (or [worker]) to swap in
/// `sherpa_onnx` or share a single worker isolate across LLM, STT, and VAD.
class SttNativeEngine implements SttEngine, CancellableEngine {
  /// Creates an [SttNativeEngine].
  SttNativeEngine({
    this.libraryPath,
    NativeSttDriverFactory driverFactory = createWhisperCppSttDriver,
    NativeWorkerIsolate? worker,
    this.validateModelFiles = true,
    Duration? inferenceTimeoutOverride,
    this.logger,
  })  : _driverFactory = driverFactory,
        _externalWorker = worker,
        _ownsWorker = worker == null,
        _inferenceTimeoutOverride = inferenceTimeoutOverride;

  /// Optional explicit path to the stock STT shared library (`libwhisper.*`).
  final String? libraryPath;

  /// Whether [load] validates that the model file exists and is non-empty
  /// before dispatching to the worker isolate.
  final bool validateModelFiles;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  final NativeSttDriverFactory _driverFactory;
  final NativeWorkerIsolate? _externalWorker;
  final bool _ownsWorker;
  final Duration? _inferenceTimeoutOverride;

  NativeWorkerIsolate? _worker;
  VoiceRuntimeConfig? _config;
  bool _isLoaded = false;
  bool _isTranscribing = false;
  bool _isDisposed = false;

  /// Whether the STT model is currently loaded.
  bool get isLoaded => _isLoaded && !_isDisposed;

  /// Whether a transcription request is currently active.
  bool get isTranscribing => _isTranscribing;

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {
    _ensureNotDisposed();

    if (validateModelFiles) {
      _validateFileExists(modelPath, label: 'STT model');
    }

    final worker = await _ensureWorker();
    await worker.loadStt(modelPath, config);
    if (_isDisposed) {
      if (_ownsWorker) {
        await worker.dispose();
      } else {
        await worker.unloadStt();
      }
      return;
    }

    _config = config;
    _isLoaded = true;
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'SttNativeEngine',
      message: 'STT model loaded',
      fields: <String, Object?>{
        'cpuThreads': config.cpuThreads,
        'useGpu': config.useGpu,
        'forcedLanguage': config.forcedLanguage ?? 'auto',
      },
    );
  }

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = whisperExpectedSampleRateHz,
    String? forcedLanguage,
  }) async {
    _ensureNotDisposed();
    final worker = _worker ?? _externalWorker;
    if (!isLoaded || worker == null || worker.isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot transcribe when STT engine is not loaded.',
      );
    }
    if (sampleRateHz != whisperExpectedSampleRateHz) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.inferenceFailed,
        message: 'Unsupported STT sample rate $sampleRateHz Hz. '
            'Expected $whisperExpectedSampleRateHz Hz mono 16-bit PCM.',
      );
    }
    if (_isTranscribing) {
      throw StateError(
        'SttNativeEngine.transcribe called while another transcription is active.',
      );
    }

    final normalizedLang = normalizeSttLanguage(forcedLanguage);
    if (pcm.isEmpty) {
      return SttTranscription(
        text: '',
        language: normalizedLang,
        duration: Duration.zero,
      );
    }

    final timeout = _inferenceTimeoutOverride ??
        _config?.inferenceTimeout ??
        VoiceRuntimeConfig.defaults.inferenceTimeout;

    _isTranscribing = true;
    try {
      final output = await worker.transcribe(
        pcm,
        sampleRateHz: sampleRateHz,
        forcedLanguage: normalizedLang,
        timeout: timeout,
      );
      if (output.cancelled) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.cancelled,
          message: 'Native STT transcription was cancelled.',
        );
      }
      return SttTranscription(
        text: output.text,
        language: output.language,
        averageConfidence: output.averageConfidence,
        duration: output.duration,
      );
    } finally {
      _isTranscribing = false;
    }
  }

  /// Requests cooperative cancellation of any in-flight [transcribe] call.
  void cancelActiveTranscription() {
    (_worker ?? _externalWorker)?.requestAbort();
  }

  @override
  void cancelActiveOperation() => cancelActiveTranscription();

  /// Releases loaded STT model weights while keeping the engine reloadable.
  Future<void> unload() async {
    _isLoaded = false;
    final worker = _worker ?? _externalWorker;
    if (worker == null || worker.isDisposed) {
      return;
    }
    if (_isTranscribing) {
      worker.requestAbort();
    }
    await worker.unloadStt();
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _isLoaded = false;

    final worker = _worker ?? _externalWorker;
    _worker = null;
    if (worker == null || worker.isDisposed) {
      return;
    }

    if (_ownsWorker) {
      await worker.dispose();
    } else {
      if (_isTranscribing) {
        worker.requestAbort();
      }
      await worker.unloadStt();
    }
  }

  Future<NativeWorkerIsolate> _ensureWorker() async {
    final external = _externalWorker;
    if (external != null) {
      if (external.isDisposed) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.disposed,
          message: 'Shared NativeWorkerIsolate has already been disposed.',
        );
      }
      _worker = external;
      return external;
    }

    final existing = _worker;
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final spawned = await NativeWorkerIsolate.spawn(
      sttDriverFactory: _driverFactory,
      sttLibraryPath: libraryPath,
      logger: logger,
    );
    if (_isDisposed) {
      await spawned.dispose();
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'SttNativeEngine was disposed during startup.',
      );
    }
    _worker = spawned;
    return spawned;
  }

  void _ensureNotDisposed() {
    if (_isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'SttNativeEngine has been disposed.',
      );
    }
  }

  static void _validateFileExists(String path, {required String label}) {
    final file = File(path);
    if (!file.existsSync()) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: '$label file does not exist: "$path".',
      );
    }
    if (file.lengthSync() <= 0) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: '$label file is empty: "$path".',
      );
    }
  }
}
