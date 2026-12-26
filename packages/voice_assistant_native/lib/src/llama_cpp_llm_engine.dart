import 'dart:io';

import 'package:meta/meta.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'llama_cpp_bindings.dart';
import 'native_worker_isolate.dart';

/// Diagnostic snapshot of the host native runtime environment.
@immutable
class NativeRuntimeDiagnostics {
  /// Creates a [NativeRuntimeDiagnostics] snapshot.
  const NativeRuntimeDiagnostics({
    required this.runtimePageSizeBytes,
    required this.is16KbPageCompatible,
    required this.resolvedLibraryPath,
  });

  /// OS page size reported by `sysconf(_SC_PAGESIZE)`, or `null` if unknown.
  final int? runtimePageSizeBytes;

  /// Whether the runtime page size satisfies Android 15+ 16 KB alignment.
  final bool is16KbPageCompatible;

  /// Resolved path or name of the stock `llama.cpp` library.
  final String? resolvedLibraryPath;
}

/// Stock `llama.cpp` implementation of [LlmEngine] backed by `dart:ffi` running
/// inside a dedicated background Dart [Isolate].
///
/// Consumes local filesystem paths from [ModelBundlePaths] (Option B — zero
/// custom `AAsset_openFileDescriptor` C++ forks), supports GBNF grammar
/// sampling, KV cache caps via [VoiceRuntimeConfig.maxContextTokens],
/// performance-core thread hints via [VoiceRuntimeConfig.cpuThreads], async
/// `madvise(MADV_WILLNEED)` pre-warming, cooperative timeout/abort handling,
/// and memory-releasing [unload] / [dispose] lifecycle methods.
class LlamaCppLlmEngine implements LlmEngine, CancellableEngine {
  /// Creates a [LlamaCppLlmEngine].
  ///
  /// Supply [libraryPath] to override the default platform dynamic library
  /// resolution (`libllama.dylib`, `libllama.so`, or `DynamicLibrary.process()`
  /// on iOS). Supply [driverFactory] in tests to run a fake driver inside the
  /// real background worker isolate. Supply [worker] to share a single
  /// [NativeWorkerIsolate] across LLM, STT, and VAD; when provided, [dispose]
  /// unloads the LLM driver instead of disposing the shared worker.
  LlamaCppLlmEngine({
    this.libraryPath,
    NativeDriverFactory driverFactory = createLlamaCppNativeDriver,
    NativeWorkerIsolate? worker,
    this.validateModelFiles = true,
    Duration? inferenceTimeoutOverride,
    PosixPageCacheHelper pageCacheHelper = const PosixPageCacheHelper(),
    this.logger,
  })  : _driverFactory = driverFactory,
        _externalWorker = worker,
        _ownsWorker = worker == null,
        _inferenceTimeoutOverride = inferenceTimeoutOverride,
        _pageCacheHelper = pageCacheHelper;

  /// Optional explicit filesystem path to the stock `llama.cpp` shared library.
  final String? libraryPath;

  /// Whether [load] validates that model/adapter files exist and are non-empty
  /// before spawning the worker isolate.
  final bool validateModelFiles;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  final NativeDriverFactory _driverFactory;
  final NativeWorkerIsolate? _externalWorker;
  final bool _ownsWorker;
  final Duration? _inferenceTimeoutOverride;
  final PosixPageCacheHelper _pageCacheHelper;

  NativeWorkerIsolate? _worker;
  VoiceRuntimeConfig? _config;
  bool _isLoaded = false;
  bool _isGenerating = false;
  bool _isDisposed = false;

  @override
  bool get isLoaded => _isLoaded && !_isDisposed;

  /// Whether the engine is currently executing a generation request.
  bool get isGenerating => _isGenerating;

  /// Queries host runtime diagnostics (`sysconf(_SC_PAGESIZE)` and library
  /// resolution).
  NativeRuntimeDiagnostics inspectRuntime() => NativeRuntimeDiagnostics(
        runtimePageSizeBytes: _pageCacheHelper.runtimePageSizeBytes(),
        is16KbPageCompatible: _pageCacheHelper.is16KbPageCompatible(),
        resolvedLibraryPath:
            LlamaCppLibraryResolver.resolvePath(explicitPath: libraryPath),
      );

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    _ensureNotDisposed();

    if (validateModelFiles) {
      _validateFileExists(paths.llmModelPath, label: 'LLM model');
      final loraPath = paths.loraAdapterPath;
      if (loraPath != null) {
        _validateFileExists(loraPath, label: 'LoRA adapter');
      }
    }

    final worker = await _ensureWorker();
    await worker.load(paths, config);
    if (_isDisposed) {
      if (_ownsWorker) {
        await worker.dispose();
      } else {
        await worker.unload();
      }
      return;
    }

    _config = config;
    _isLoaded = true;
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'LlamaCppLlmEngine',
      message: 'LLM model loaded',
      fields: <String, Object?>{
        'cpuThreads': config.cpuThreads,
        'maxContextTokens': config.maxContextTokens,
        'useGpu': config.useGpu,
        'hasLora': paths.loraAdapterPath != null,
      },
    );
  }

  @override
  Future<void> preWarm() async {
    if (!isLoaded) {
      return;
    }
    final worker = _worker ?? _externalWorker;
    if (worker == null || worker.isDisposed) {
      return;
    }
    try {
      await worker.preWarm();
    } catch (_) {
      // Pre-warming is a latency hint only; never block or fail a PTT press.
    }
  }

  /// Validates [grammarGbnf] against the loaded stock `llama.cpp` grammar
  /// parser inside the worker isolate.
  Future<bool> validateGrammar(String grammarGbnf) async {
    _ensureNotDisposed();
    final worker = _worker ?? _externalWorker;
    if (!isLoaded || worker == null || worker.isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot validate grammar when LLM engine is not loaded.',
      );
    }
    return worker.validateGrammar(grammarGbnf);
  }

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    _ensureNotDisposed();
    final worker = _worker ?? _externalWorker;
    if (!isLoaded || worker == null || worker.isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot generate when LLM engine is not loaded.',
      );
    }
    if (_isGenerating) {
      throw StateError(
        'LlamaCppLlmEngine.generate called while another generation is active.',
      );
    }

    final timeout = _inferenceTimeoutOverride ??
        _config?.inferenceTimeout ??
        VoiceRuntimeConfig.defaults.inferenceTimeout;

    _isGenerating = true;
    try {
      final output = await worker.generate(request, timeout: timeout);
      if (output.cancelled) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.cancelled,
          message: 'Native LLM generation was cancelled.',
        );
      }
      return LlmGenerationResult(
        text: output.text,
        duration: output.duration,
        tokensGenerated: output.tokensGenerated,
      );
    } finally {
      _isGenerating = false;
    }
  }

  /// Requests cooperative cancellation of any in-flight [generate] call.
  void cancelActiveGeneration() {
    (_worker ?? _externalWorker)?.requestAbort();
  }

  @override
  void cancelActiveOperation() => cancelActiveGeneration();

  @override
  Future<void> unload() async {
    _isLoaded = false;
    final worker = _worker ?? _externalWorker;
    if (worker == null || worker.isDisposed) {
      return;
    }
    await worker.unload();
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
      await worker.unload();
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
      driverFactory: _driverFactory,
      libraryPath: libraryPath,
      logger: logger,
    );
    if (_isDisposed) {
      await spawned.dispose();
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'LlamaCppLlmEngine was disposed during startup.',
      );
    }
    _worker = spawned;
    return spawned;
  }

  void _ensureNotDisposed() {
    if (_isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'LlamaCppLlmEngine has been disposed.',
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
