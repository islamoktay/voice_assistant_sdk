import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Machine-readable error categories surfaced by [NativeEngineException].
enum NativeEngineErrorCode {
  /// The stock native dynamic library (e.g., `libllama.so` / `libllama.dylib` /
  /// `libwhisper.so` / `libwhisper.dylib`) could not be opened on the host.
  libraryNotFound,

  /// A required C symbol could not be resolved from the loaded native library.
  symbolMissing,

  /// The configured model or LoRA adapter file is missing or empty on disk.
  modelNotFound,

  /// Native model loading failed (invalid GGUF/model, incompatible ABI, OOM).
  modelLoadFailed,

  /// Native inference context creation failed.
  contextInitFailed,

  /// Prompt token count exceeded the configured `maxContextTokens` KV cap.
  contextOverflow,

  /// The provided GBNF grammar could not be parsed by `llama.cpp`.
  grammarInvalid,

  /// An operation requiring a loaded model was called while unloaded.
  notLoaded,

  /// The engine or worker isolate has already been disposed.
  disposed,

  /// Inference was cancelled cooperatively via the native abort flag.
  cancelled,

  /// Inference exceeded the configured timeout and cooperative abort fired.
  timeout,

  /// Native tokenization, decode, audio processing, or sampling failed.
  inferenceFailed,

  /// The background worker isolate exited unexpectedly.
  workerExited,
}

/// Exception thrown by `voice_assistant_native` when native loading, FFI
/// dispatch, grammar parsing, or worker isolate orchestration fails.
class NativeEngineException implements Exception {
  /// Creates a [NativeEngineException].
  const NativeEngineException({
    required this.code,
    required this.message,
    this.cause,
  });

  /// Machine-readable error classification.
  final NativeEngineErrorCode code;

  /// Human-readable error message suitable for logs and diagnostics.
  final String message;

  /// Optional underlying exception or error string.
  final Object? cause;

  @override
  String toString() => 'NativeEngineException(${code.name}): $message';
}

/// Synchronous result returned by a [NativeLlmDriver] inside the worker
/// isolate.
@immutable
class NativeGenerateOutput {
  /// Creates a [NativeGenerateOutput].
  const NativeGenerateOutput({
    required this.text,
    required this.duration,
    required this.tokensGenerated,
    this.cancelled = false,
  });

  /// Decoded UTF-8 output text (safe for multi-byte Turkish characters).
  final String text;

  /// Measured inference duration inside the worker isolate.
  final Duration duration;

  /// Number of generated tokens prior to EOG, `maxTokens`, or cancellation.
  final int tokensGenerated;

  /// Whether generation terminated early due to cooperative cancellation.
  final bool cancelled;
}

/// Synchronous result returned by a [NativeSttDriver] inside the worker
/// isolate.
@immutable
class NativeSttOutput {
  /// Creates a [NativeSttOutput].
  const NativeSttOutput({
    required this.text,
    required this.duration,
    this.language,
    this.averageConfidence,
    this.cancelled = false,
  });

  /// Transcribed text in the spoken language (never translated).
  final String text;

  /// Measured inference duration inside the worker isolate.
  final Duration duration;

  /// Optional detected or forced ISO 639-1 language code.
  final String? language;

  /// Optional average token confidence score in `[0.0, 1.0]`.
  final double? averageConfidence;

  /// Whether transcription terminated early due to cooperative cancellation.
  final bool cancelled;
}

/// Synchronous result returned by a [NativeVadDriver] inside the worker
/// isolate.
@immutable
class NativeVadOutput {
  /// Creates a [NativeVadOutput].
  const NativeVadOutput({
    required this.pcm,
    required this.duration,
    this.cancelled = false,
  });

  /// Trimmed mono 16-bit PCM speech audio (empty when no speech detected).
  final Int16List pcm;

  /// Measured VAD processing duration inside the worker isolate.
  final Duration duration;

  /// Whether VAD processing terminated early due to cooperative cancellation.
  final bool cancelled;
}

/// Abstraction over a synchronous native LLM backend executed inside
/// [NativeWorkerIsolate].
///
/// Implementations may be backed by stock `llama.cpp` via `dart:ffi` or by
/// lightweight fakes for isolate-protocol unit tests.
abstract interface class NativeLlmDriver {
  /// Whether model weights and context are currently loaded.
  bool get isLoaded;

  /// Loads model weights and initializes the inference context.
  void load(ModelBundlePaths paths, VoiceRuntimeConfig config);

  /// Performs page-cache pre-warming (e.g., `madvise(MADV_WILLNEED)`).
  void preWarm();

  /// Generates text synchronously, polling [isCancelled] cooperatively and
  /// passing [abortFlagAddress] (if non-zero) to native abort callbacks.
  NativeGenerateOutput generate(
    LlmGenerationRequest request, {
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  });

  /// Validates that [grammarGbnf] is accepted by the native grammar parser.
  ///
  /// Throws [NativeEngineException] with [NativeEngineErrorCode.notLoaded] if
  /// no model/vocabulary is loaded, or [NativeEngineErrorCode.grammarInvalid]
  /// if compilation fails.
  bool validateGrammar(String grammarGbnf);

  /// Releases model weights and KV cache while keeping the driver reloadable.
  void unload();

  /// Permanently frees all native resources held by this driver.
  void dispose();
}

/// Abstraction over a synchronous native STT backend executed inside
/// [NativeWorkerIsolate].
///
/// Implementations must enforce transcription semantics only
/// (`task="transcribe"`) and never translate speech into another language.
abstract interface class NativeSttDriver {
  /// Whether model weights and context are currently loaded.
  bool get isLoaded;

  /// Loads STT model weights and configures runtime options (e.g., threads).
  void load(String modelPath, VoiceRuntimeConfig config);

  /// Transcribes mono 16-bit [pcm] audio synchronously, polling [isCancelled]
  /// cooperatively and passing [abortFlagAddress] (if non-zero) to native
  /// abort callbacks.
  NativeSttOutput transcribe(
    Int16List pcm, {
    required int sampleRateHz,
    String? forcedLanguage,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  });

  /// Releases model weights while keeping the driver reloadable.
  void unload();

  /// Permanently frees all native resources held by this driver.
  void dispose();
}

/// Abstraction over a synchronous native VAD backend executed inside
/// [NativeWorkerIsolate].
abstract interface class NativeVadDriver {
  /// Whether model weights and context are currently loaded.
  bool get isLoaded;

  /// Loads VAD model weights and configures runtime parameters.
  ///
  /// [options] carries backend-agnostic parameters (e.g., threshold, padding,
  /// CPU threads, noise-suppression toggle) as a sendable map so
  /// [NativeWorkerIsolate] stays decoupled from any specific VAD runtime.
  void load(String modelPath, {Map<String, Object?> options = const {}});

  /// Trims silence from mono 16-bit [pcm] audio synchronously, polling
  /// [isCancelled] cooperatively and passing [abortFlagAddress] (if non-zero)
  /// to native abort callbacks.
  NativeVadOutput trimSilence(
    Int16List pcm, {
    required int sampleRateHz,
    required bool enableNoiseSuppression,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  });

  /// Releases model weights while keeping the driver reloadable.
  void unload();

  /// Permanently frees all native resources held by this driver.
  void dispose();
}

/// Top-level or static factory creating a [NativeLlmDriver] in the worker.
typedef NativeDriverFactory = NativeLlmDriver Function(String? libraryPath);

/// Top-level or static factory creating a [NativeSttDriver] in the worker.
typedef NativeSttDriverFactory = NativeSttDriver Function(String? libraryPath);

/// Top-level or static factory creating a [NativeVadDriver] in the worker.
typedef NativeVadDriverFactory = NativeVadDriver Function(String? libraryPath);

// ---------------------------------------------------------------------------
// Isolate Message Protocol
// ---------------------------------------------------------------------------

/// Base class for messages sent from the main isolate to the worker isolate.
@immutable
sealed class WorkerRequest {
  const WorkerRequest({required this.id});

  /// Monotonic correlation ID matching the corresponding [WorkerResponse].
  final int id;
}

final class LoadLlmRequest extends WorkerRequest {
  const LoadLlmRequest({
    required super.id,
    required this.sttModelPath,
    required this.llmModelPath,
    required this.loraAdapterPath,
    required this.vadModelPath,
    required this.cpuThreads,
    required this.maxContextTokens,
    required this.idleUnloadMs,
    required this.maxUtteranceMs,
    required this.minUtteranceMs,
    required this.inferenceTimeoutMs,
    required this.disableThinkingMode,
    this.forcedLanguage,
    this.sttInitialPrompt,
    this.useGpu = false,
  });

  final String sttModelPath;
  final String llmModelPath;
  final String? loraAdapterPath;
  final String? vadModelPath;
  final int cpuThreads;
  final int maxContextTokens;
  final int idleUnloadMs;
  final int maxUtteranceMs;
  final int minUtteranceMs;
  final int inferenceTimeoutMs;
  final bool disableThinkingMode;
  final String? forcedLanguage;
  final String? sttInitialPrompt;
  final bool useGpu;
}

final class PreWarmLlmRequest extends WorkerRequest {
  const PreWarmLlmRequest({required super.id});
}

final class GenerateLlmRequest extends WorkerRequest {
  const GenerateLlmRequest({
    required super.id,
    required this.prompt,
    required this.grammarGbnf,
    required this.maxTokens,
    required this.temperature,
    this.abortFlagAddress = 0,
  });

  final String prompt;
  final String? grammarGbnf;
  final int maxTokens;
  final double temperature;
  final int abortFlagAddress;
}

final class ValidateGrammarRequest extends WorkerRequest {
  const ValidateGrammarRequest({
    required super.id,
    required this.grammarGbnf,
  });

  final String grammarGbnf;
}

final class UnloadLlmRequest extends WorkerRequest {
  const UnloadLlmRequest({required super.id});
}

final class LoadSttRequest extends WorkerRequest {
  const LoadSttRequest({
    required super.id,
    required this.modelPath,
    required this.cpuThreads,
    required this.maxContextTokens,
    required this.idleUnloadMs,
    required this.maxUtteranceMs,
    required this.minUtteranceMs,
    required this.inferenceTimeoutMs,
    required this.disableThinkingMode,
    this.forcedLanguage,
    this.sttInitialPrompt,
    this.useGpu = false,
  });

  final String modelPath;
  final int cpuThreads;
  final int maxContextTokens;
  final int idleUnloadMs;
  final int maxUtteranceMs;
  final int minUtteranceMs;
  final int inferenceTimeoutMs;
  final bool disableThinkingMode;
  final String? forcedLanguage;
  final String? sttInitialPrompt;
  final bool useGpu;
}

final class TranscribeSttRequest extends WorkerRequest {
  const TranscribeSttRequest({
    required super.id,
    required this.pcm,
    required this.sampleRateHz,
    required this.forcedLanguage,
    this.abortFlagAddress = 0,
  });

  final Int16List pcm;
  final int sampleRateHz;
  final String? forcedLanguage;
  final int abortFlagAddress;
}

final class UnloadSttRequest extends WorkerRequest {
  const UnloadSttRequest({required super.id});
}

final class LoadVadRequest extends WorkerRequest {
  const LoadVadRequest({
    required super.id,
    required this.modelPath,
    required this.options,
  });

  final String modelPath;
  final Map<String, Object?> options;
}

final class TrimSilenceVadRequest extends WorkerRequest {
  const TrimSilenceVadRequest({
    required super.id,
    required this.pcm,
    required this.sampleRateHz,
    required this.enableNoiseSuppression,
    this.abortFlagAddress = 0,
  });

  final Int16List pcm;
  final int sampleRateHz;
  final bool enableNoiseSuppression;
  final int abortFlagAddress;
}

final class UnloadVadRequest extends WorkerRequest {
  const UnloadVadRequest({required super.id});
}

final class CancelLlmRequest extends WorkerRequest {
  const CancelLlmRequest({required super.id});
}

final class DisposeWorkerRequest extends WorkerRequest {
  const DisposeWorkerRequest({required super.id});
}

/// Base class for messages sent from the worker isolate to the main isolate.
@immutable
sealed class WorkerResponse {
  const WorkerResponse({required this.id});

  /// Correlation ID of the originating [WorkerRequest].
  final int id;
}

final class WorkerAckResponse extends WorkerResponse {
  const WorkerAckResponse({required super.id});
}

final class WorkerGenerateResponse extends WorkerResponse {
  const WorkerGenerateResponse({
    required super.id,
    required this.text,
    required this.durationMicroseconds,
    required this.tokensGenerated,
    required this.cancelled,
  });

  final String text;
  final int durationMicroseconds;
  final int tokensGenerated;
  final bool cancelled;
}

final class WorkerSttResponse extends WorkerResponse {
  const WorkerSttResponse({
    required super.id,
    required this.text,
    required this.durationMicroseconds,
    required this.language,
    required this.averageConfidence,
    required this.cancelled,
  });

  final String text;
  final int durationMicroseconds;
  final String? language;
  final double? averageConfidence;
  final bool cancelled;
}

final class WorkerVadResponse extends WorkerResponse {
  const WorkerVadResponse({
    required super.id,
    required this.pcm,
    required this.durationMicroseconds,
    required this.cancelled,
  });

  final Int16List pcm;
  final int durationMicroseconds;
  final bool cancelled;
}

final class WorkerGrammarValidationResponse extends WorkerResponse {
  const WorkerGrammarValidationResponse({
    required super.id,
    required this.isValid,
  });

  final bool isValid;
}

final class WorkerErrorResponse extends WorkerResponse {
  const WorkerErrorResponse({
    required super.id,
    required this.code,
    required this.message,
  });

  final NativeEngineErrorCode code;
  final String message;
}

/// Startup payload passed to [_workerIsolateEntryPoint].
final class _WorkerInitMessage {
  const _WorkerInitMessage({
    required this.replyPort,
    required this.libraryPath,
    required this.sttLibraryPath,
    required this.vadLibraryPath,
    required this.abortFlagAddress,
    required this.driverFactory,
    required this.sttDriverFactory,
    required this.vadDriverFactory,
  });

  final SendPort replyPort;
  final String? libraryPath;
  final String? sttLibraryPath;
  final String? vadLibraryPath;
  final int abortFlagAddress;
  final NativeDriverFactory? driverFactory;
  final NativeSttDriverFactory? sttDriverFactory;
  final NativeVadDriverFactory? vadDriverFactory;
}

// ---------------------------------------------------------------------------
// Worker Isolate Controller (Main Isolate Side)
// ---------------------------------------------------------------------------

/// Dedicated background Dart [Isolate] client executing native LLM, STT, and
/// VAD operations off the Flutter UI thread.
///
/// Uses a native C-heap `Int32` abort flag shared by integer address between
/// isolates so cooperative cancellation can interrupt a synchronous native
/// inference loop immediately without waiting for the worker's event loop.
class NativeWorkerIsolate {
  NativeWorkerIsolate._({
    required ReceivePort receivePort,
    required ReceivePort exitPort,
    required ReceivePort errorPort,
    required Pointer<Int32> abortFlag,
    required Completer<SendPort> readyCompleter,
    required VoiceLogger? logger,
  })  : _receivePort = receivePort,
        _exitPort = exitPort,
        _errorPort = errorPort,
        _abortFlag = abortFlag,
        _readyCompleter = readyCompleter,
        _logger = logger {
    _receiveSub = _receivePort.listen(_onWorkerMessage);
    _exitSub = _exitPort.listen((_) => _onWorkerExited());
    _errorSub = _errorPort.listen(_onWorkerUncaughtError);
  }

  /// Spawns a new background worker isolate configured with optional LLM, STT,
  /// and VAD driver factories.
  ///
  /// Each driver is instantiated lazily inside the worker when its first
  /// corresponding `load*` request arrives, allowing a single shared isolate to
  /// host LLM, STT, and VAD backends independently.
  static Future<NativeWorkerIsolate> spawn({
    NativeDriverFactory? driverFactory,
    NativeSttDriverFactory? sttDriverFactory,
    NativeVadDriverFactory? vadDriverFactory,
    String? libraryPath,
    String? sttLibraryPath,
    String? vadLibraryPath,
    VoiceLogger? logger,
  }) async {
    final receivePort = ReceivePort('voice_assistant_native_responses');
    final exitPort = ReceivePort('voice_assistant_native_exit');
    final errorPort = ReceivePort('voice_assistant_native_error');
    final abortFlag = calloc<Int32>(1);
    abortFlag.value = 0;

    final readyCompleter = Completer<SendPort>();
    final wrapper = NativeWorkerIsolate._(
      receivePort: receivePort,
      exitPort: exitPort,
      errorPort: errorPort,
      abortFlag: abortFlag,
      readyCompleter: readyCompleter,
      logger: logger,
    );

    final Isolate isolate;
    try {
      isolate = await Isolate.spawn<_WorkerInitMessage>(
        _workerIsolateEntryPoint,
        _WorkerInitMessage(
          replyPort: receivePort.sendPort,
          libraryPath: libraryPath,
          sttLibraryPath: sttLibraryPath,
          vadLibraryPath: vadLibraryPath,
          abortFlagAddress: abortFlag.address,
          driverFactory: driverFactory,
          sttDriverFactory: sttDriverFactory,
          vadDriverFactory: vadDriverFactory,
        ),
        onExit: exitPort.sendPort,
        onError: errorPort.sendPort,
        debugName: 'voice_assistant_native_worker',
      );
    } catch (error) {
      await wrapper._cleanupPortsAndFlag();
      throw NativeEngineException(
        code: NativeEngineErrorCode.workerExited,
        message: 'Failed to spawn native worker isolate.',
        cause: error,
      );
    }

    wrapper._isolate = isolate;

    final SendPort sendPort;
    try {
      sendPort = await readyCompleter.future;
    } catch (_) {
      await wrapper._cleanupPortsAndFlag();
      rethrow;
    }

    wrapper._sendPort = sendPort;
    return wrapper;
  }

  Isolate? _isolate;
  SendPort? _sendPort;
  final ReceivePort _receivePort;
  final ReceivePort _exitPort;
  final ReceivePort _errorPort;
  final Pointer<Int32> _abortFlag;
  final Completer<SendPort> _readyCompleter;
  final VoiceLogger? _logger;

  late final StreamSubscription<Object?> _receiveSub;
  late final StreamSubscription<Object?> _exitSub;
  late final StreamSubscription<Object?> _errorSub;

  final Map<int, Completer<WorkerResponse>> _pending =
      <int, Completer<WorkerResponse>>{};
  final Map<int, Pointer<Int32>> _requestAbortFlags = <int, Pointer<Int32>>{};
  final Completer<void> _exitedCompleter = Completer<void>();

  int _nextRequestId = 1;
  bool _isDisposed = false;
  bool _workerExited = false;
  bool _abortFlagFreed = false;

  /// Whether [dispose] has been called or the worker isolate has exited.
  bool get isDisposed => _isDisposed || _workerExited;

  /// Raw address of the shared cooperative abort flag.
  @visibleForTesting
  int get abortFlagAddress => _abortFlag.address;

  /// Returns the dedicated abort flag address for an active request, or `null`
  /// if that request has already completed and freed its slot.
  @visibleForTesting
  int? abortFlagAddressForRequest(int requestId) =>
      _requestAbortFlags[requestId]?.address;

  /// Number of per-request abort flags currently awaiting worker replies.
  @visibleForTesting
  int get activeAbortFlagCount => _requestAbortFlags.length;

  /// Requests LLM model loading inside the worker isolate.
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    _resetAbortFlag();
    await _send(
      LoadLlmRequest(
        id: _allocateId(),
        sttModelPath: paths.sttModelPath,
        llmModelPath: paths.llmModelPath,
        loraAdapterPath: paths.loraAdapterPath,
        vadModelPath: paths.vadModelPath,
        cpuThreads: config.cpuThreads,
        maxContextTokens: config.maxContextTokens,
        idleUnloadMs: config.idleUnloadAfter.inMilliseconds,
        maxUtteranceMs: config.maxUtteranceDuration.inMilliseconds,
        minUtteranceMs: config.minUtteranceDuration.inMilliseconds,
        inferenceTimeoutMs: config.inferenceTimeout.inMilliseconds,
        disableThinkingMode: config.disableThinkingMode,
        forcedLanguage: config.forcedLanguage,
        sttInitialPrompt: config.sttInitialPrompt,
        useGpu: config.useGpu,
      ),
    );
  }

  /// Triggers background page-cache pre-warming inside the worker isolate.
  Future<void> preWarm() async {
    await _send(PreWarmLlmRequest(id: _allocateId()));
  }

  /// Runs LLM generation inside the worker isolate with optional cooperative
  /// [timeout].
  Future<NativeGenerateOutput> generate(
    LlmGenerationRequest request, {
    Duration? timeout,
  }) async {
    _ensureAlive();
    final requestId = _allocateId();
    final reqAbortFlag = _allocateRequestAbortFlag(requestId);
    final response = await _awaitWithTimeout(
      requestId: requestId,
      future: _sendWithId(
        requestId,
        GenerateLlmRequest(
          id: requestId,
          prompt: request.prompt,
          grammarGbnf: request.grammarGbnf,
          maxTokens: request.maxTokens,
          temperature: request.temperature,
          abortFlagAddress: reqAbortFlag.address,
        ),
      ),
      timeout: timeout,
      operationLabel: 'LLM generation',
    );

    if (response is WorkerGenerateResponse) {
      return NativeGenerateOutput(
        text: response.text,
        duration: Duration(microseconds: response.durationMicroseconds),
        tokensGenerated: response.tokensGenerated,
        cancelled: response.cancelled,
      );
    }

    throw NativeEngineException(
      code: NativeEngineErrorCode.inferenceFailed,
      message: 'Unexpected worker response type: ${response.runtimeType}.',
    );
  }

  /// Validates [grammarGbnf] against the native grammar parser.
  Future<bool> validateGrammar(String grammarGbnf) async {
    final response = await _send(
      ValidateGrammarRequest(id: _allocateId(), grammarGbnf: grammarGbnf),
    );
    if (response is WorkerGrammarValidationResponse) {
      return response.isValid;
    }
    return false;
  }

  /// Requests STT model loading inside the worker isolate.
  Future<void> loadStt(String modelPath, VoiceRuntimeConfig config) async {
    _resetAbortFlag();
    await _send(
      LoadSttRequest(
        id: _allocateId(),
        modelPath: modelPath,
        cpuThreads: config.cpuThreads,
        maxContextTokens: config.maxContextTokens,
        idleUnloadMs: config.idleUnloadAfter.inMilliseconds,
        maxUtteranceMs: config.maxUtteranceDuration.inMilliseconds,
        minUtteranceMs: config.minUtteranceDuration.inMilliseconds,
        inferenceTimeoutMs: config.inferenceTimeout.inMilliseconds,
        disableThinkingMode: config.disableThinkingMode,
        forcedLanguage: config.forcedLanguage,
        sttInitialPrompt: config.sttInitialPrompt,
        useGpu: config.useGpu,
      ),
    );
  }

  /// Runs STT transcription inside the worker isolate with optional
  /// cooperative [timeout].
  Future<NativeSttOutput> transcribe(
    Int16List pcm, {
    required int sampleRateHz,
    String? forcedLanguage,
    Duration? timeout,
  }) async {
    _ensureAlive();
    final requestId = _allocateId();
    final reqAbortFlag = _allocateRequestAbortFlag(requestId);
    final response = await _awaitWithTimeout(
      requestId: requestId,
      future: _sendWithId(
        requestId,
        TranscribeSttRequest(
          id: requestId,
          pcm: pcm,
          sampleRateHz: sampleRateHz,
          forcedLanguage: forcedLanguage,
          abortFlagAddress: reqAbortFlag.address,
        ),
      ),
      timeout: timeout,
      operationLabel: 'STT transcription',
    );

    if (response is WorkerSttResponse) {
      return NativeSttOutput(
        text: response.text,
        duration: Duration(microseconds: response.durationMicroseconds),
        language: response.language,
        averageConfidence: response.averageConfidence,
        cancelled: response.cancelled,
      );
    }

    throw NativeEngineException(
      code: NativeEngineErrorCode.inferenceFailed,
      message: 'Unexpected worker response type: ${response.runtimeType}.',
    );
  }

  /// Unloads STT model weights inside the worker isolate.
  Future<void> unloadStt() async {
    if (_workerExited || _isDisposed) {
      return;
    }
    await _send(UnloadSttRequest(id: _allocateId()));
  }

  /// Requests VAD model loading inside the worker isolate.
  Future<void> loadVad(
    String modelPath, {
    Map<String, Object?> options = const <String, Object?>{},
  }) async {
    _resetAbortFlag();
    await _send(
      LoadVadRequest(
        id: _allocateId(),
        modelPath: modelPath,
        options: Map<String, Object?>.unmodifiable(options),
      ),
    );
  }

  /// Runs VAD silence trimming inside the worker isolate with optional
  /// cooperative [timeout].
  Future<NativeVadOutput> trimSilence(
    Int16List pcm, {
    required int sampleRateHz,
    required bool enableNoiseSuppression,
    Duration? timeout,
  }) async {
    _ensureAlive();
    final requestId = _allocateId();
    final reqAbortFlag = _allocateRequestAbortFlag(requestId);
    final response = await _awaitWithTimeout(
      requestId: requestId,
      future: _sendWithId(
        requestId,
        TrimSilenceVadRequest(
          id: requestId,
          pcm: pcm,
          sampleRateHz: sampleRateHz,
          enableNoiseSuppression: enableNoiseSuppression,
          abortFlagAddress: reqAbortFlag.address,
        ),
      ),
      timeout: timeout,
      operationLabel: 'VAD trimSilence',
    );

    if (response is WorkerVadResponse) {
      return NativeVadOutput(
        pcm: response.pcm,
        duration: Duration(microseconds: response.durationMicroseconds),
        cancelled: response.cancelled,
      );
    }

    throw NativeEngineException(
      code: NativeEngineErrorCode.inferenceFailed,
      message: 'Unexpected worker response type: ${response.runtimeType}.',
    );
  }

  /// Unloads VAD model weights inside the worker isolate.
  Future<void> unloadVad() async {
    if (_workerExited || _isDisposed) {
      return;
    }
    await _send(UnloadVadRequest(id: _allocateId()));
  }

  /// Signals cooperative cancellation to currently active native inference
  /// calls using isolated per-request abort flags.
  ///
  /// Safe to call even while the worker isolate is blocked inside C code.
  /// Never sets the permanent worker-shutdown flag ([_abortFlag]), so
  /// subsequent requests (for example, VAD/STT after an idle LLM unload or
  /// screen switch) continue to run cleanly.
  void requestAbort({int? requestId}) {
    if (requestId != null) {
      final flag = _requestAbortFlags[requestId];
      if (flag != null) {
        flag.value = 1;
      }
      return;
    }
    for (final flag in _requestAbortFlags.values) {
      flag.value = 1;
    }
  }

  /// Unloads LLM model weights and KV cache inside the worker isolate.
  Future<void> unload() async {
    if (_workerExited || _isDisposed) {
      return;
    }
    requestAbort();
    await _send(UnloadLlmRequest(id: _allocateId()));
  }

  /// Disposes the worker isolate and frees the shared native abort flag once
  /// the isolate has exited.
  Future<void> dispose({
    Duration shutdownTimeout = const Duration(seconds: 2),
  }) async {
    if (_isDisposed) {
      await _exitedCompleter.future;
      return;
    }
    _isDisposed = true;
    if (!_abortFlagFreed) {
      _abortFlag.value = 1;
    }

    if (!_workerExited) {
      try {
        final disposeId = _allocateId();
        await _sendWithId(
          disposeId,
          DisposeWorkerRequest(id: disposeId),
          allowDisposing: true,
        ).timeout(shutdownTimeout);
      } catch (_) {
        // Force-terminate below if graceful shutdown did not finish in time.
      }
    }

    if (!_workerExited) {
      try {
        await _exitedCompleter.future.timeout(shutdownTimeout);
      } on TimeoutException {
        _isolate?.kill(priority: Isolate.immediate);
        await _exitedCompleter.future.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {},
        );
      }
    }

    _failAllPending(
      const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'Native worker isolate was disposed.',
      ),
    );
    await _cleanupPortsAndFlag();
  }

  Future<WorkerResponse> _awaitWithTimeout({
    required int requestId,
    required Future<WorkerResponse> future,
    required Duration? timeout,
    required String operationLabel,
  }) async {
    if (timeout == null) {
      return future;
    }
    return future.timeout(
      timeout,
      onTimeout: () {
        // Set only this request's abort flag so any follow-up request starts
        // with its own clean flag and cannot clear this unwind signal.
        requestAbort(requestId: requestId);
        emitVoiceLog(
          _logger,
          level: VoiceLogLevel.warning,
          component: 'NativeWorkerIsolate',
          message: 'Native operation timed out; abort flag raised',
          fields: <String, Object?>{
            'requestId': requestId,
            'operation': operationLabel,
            'timeoutMs': timeout.inMilliseconds,
          },
        );
        // Do not await the cancelled response before surfacing the timeout;
        // drop the late reply (and free its abort flag) when it arrives.
        _pending.remove(requestId);
        throw NativeEngineException(
          code: NativeEngineErrorCode.timeout,
          message: 'Native $operationLabel exceeded timeout of '
              '${timeout.inMilliseconds} ms.',
        );
      },
    );
  }

  int _allocateId() => _nextRequestId++;

  Pointer<Int32> _allocateRequestAbortFlag(int requestId) {
    final flag = calloc<Int32>(1);
    flag.value = 0;
    _requestAbortFlags[requestId] = flag;
    return flag;
  }

  void _freeRequestAbortFlag(int requestId) {
    final flag = _requestAbortFlags.remove(requestId);
    if (flag != null) {
      calloc.free(flag);
    }
  }

  void _resetAbortFlag() {
    if (!_abortFlagFreed) {
      _abortFlag.value = 0;
    }
  }

  void _ensureAlive() {
    if (_isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'Native worker isolate has been disposed.',
      );
    }
    if (_workerExited) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.workerExited,
        message: 'Native worker isolate has exited unexpectedly.',
      );
    }
  }

  Future<WorkerResponse> _send(WorkerRequest request) =>
      _sendWithId(request.id, request);

  Future<WorkerResponse> _sendWithId(
    int id,
    WorkerRequest request, {
    bool allowDisposing = false,
  }) {
    if (!allowDisposing) {
      _ensureAlive();
    } else if (_workerExited) {
      return Future<WorkerResponse>.value(WorkerAckResponse(id: id));
    }

    final sendPort = _sendPort;
    if (sendPort == null) {
      return Future<WorkerResponse>.error(
        const NativeEngineException(
          code: NativeEngineErrorCode.workerExited,
          message: 'Native worker isolate is not ready.',
        ),
      );
    }

    final completer = Completer<WorkerResponse>();
    _pending[id] = completer;
    sendPort.send(request);
    return completer.future;
  }

  void _onWorkerMessage(Object? message) {
    if (!_readyCompleter.isCompleted) {
      if (message is SendPort) {
        _readyCompleter.complete(message);
        return;
      }
      if (message is WorkerErrorResponse) {
        _readyCompleter.completeError(
          NativeEngineException(code: message.code, message: message.message),
        );
        return;
      }
    }
    if (message is! WorkerResponse) {
      return;
    }
    // Always free per-request abort flag only after the worker finishes
    // executing that request (safe even if caller already timed out).
    _freeRequestAbortFlag(message.id);
    final completer = _pending.remove(message.id);
    if (completer == null || completer.isCompleted) {
      return;
    }
    if (message is WorkerErrorResponse) {
      emitVoiceLog(
        _logger,
        level: VoiceLogLevel.error,
        component: 'NativeWorkerIsolate',
        message: 'Worker returned error response',
        fields: <String, Object?>{
          'requestId': message.id,
          'code': message.code.name,
          'detail': message.message,
        },
      );
      completer.completeError(
        NativeEngineException(code: message.code, message: message.message),
      );
    } else {
      completer.complete(message);
    }
  }

  void _onWorkerUncaughtError(Object? message) {
    final details = message is List<Object?> && message.isNotEmpty
        ? message.first.toString()
        : message.toString();
    _failAllPending(
      NativeEngineException(
        code: NativeEngineErrorCode.workerExited,
        message: 'Uncaught error in native worker isolate: $details',
      ),
    );
  }

  void _onWorkerExited() {
    _workerExited = true;
    if (!_readyCompleter.isCompleted) {
      _readyCompleter.completeError(
        const NativeEngineException(
          code: NativeEngineErrorCode.workerExited,
          message: 'Native worker isolate exited before completing startup.',
        ),
      );
    }
    _failAllPending(
      const NativeEngineException(
        code: NativeEngineErrorCode.workerExited,
        message: 'Native worker isolate exited before completing request.',
      ),
    );
    if (_isDisposed) {
      _freeNativeFlagsIfExited();
    }
    if (!_exitedCompleter.isCompleted) {
      _exitedCompleter.complete();
    }
  }

  void _failAllPending(NativeEngineException error) {
    final pendingEntries = _pending.values.toList(growable: false);
    _pending.clear();
    for (final completer in pendingEntries) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }

  /// Frees remaining C-heap abort flags only after the worker isolate has
  /// exited so an uninterruptible C FFI call (e.g., Metal `llama_decode` or
  /// `whisper_vad_segments_from_samples`) cannot dereference freed memory.
  void _freeNativeFlagsIfExited() {
    if (!_workerExited) {
      return;
    }
    final remaining = _requestAbortFlags.values.toList(growable: false);
    _requestAbortFlags.clear();
    for (final flag in remaining) {
      calloc.free(flag);
    }
    if (!_abortFlagFreed) {
      _abortFlagFreed = true;
      calloc.free(_abortFlag);
    }
  }

  Future<void> _cleanupPortsAndFlag() async {
    await _receiveSub.cancel();
    await _exitSub.cancel();
    await _errorSub.cancel();
    _receivePort.close();
    _exitPort.close();
    _errorPort.close();
    _freeNativeFlagsIfExited();
  }
}

// ---------------------------------------------------------------------------
// Worker Isolate Entry Point (Background Isolate Side)
// ---------------------------------------------------------------------------

void _workerIsolateEntryPoint(_WorkerInitMessage init) {
  final commandPort = ReceivePort('voice_assistant_native_commands');
  final abortFlag = Pointer<Int32>.fromAddress(init.abortFlagAddress);

  NativeLlmDriver? llmDriver;
  NativeSttDriver? sttDriver;
  NativeVadDriver? vadDriver;

  NativeLlmDriver requireLlmDriver() {
    final existing = llmDriver;
    if (existing != null) {
      return existing;
    }
    final factory = init.driverFactory;
    if (factory == null) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message: 'No LLM driver factory configured for this worker isolate.',
      );
    }
    return llmDriver = factory(init.libraryPath);
  }

  NativeSttDriver requireSttDriver() {
    final existing = sttDriver;
    if (existing != null) {
      return existing;
    }
    final factory = init.sttDriverFactory;
    if (factory == null) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message: 'No STT driver factory configured for this worker isolate.',
      );
    }
    return sttDriver = factory(init.sttLibraryPath ?? init.libraryPath);
  }

  NativeVadDriver requireVadDriver() {
    final existing = vadDriver;
    if (existing != null) {
      return existing;
    }
    final factory = init.vadDriverFactory;
    if (factory == null) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.libraryNotFound,
        message: 'No VAD driver factory configured for this worker isolate.',
      );
    }
    return vadDriver = factory(init.vadLibraryPath ?? init.sttLibraryPath);
  }

  init.replyPort.send(commandPort.sendPort);

  commandPort.listen((Object? rawMessage) {
    if (rawMessage is! WorkerRequest) {
      return;
    }

    try {
      switch (rawMessage) {
        case LoadLlmRequest():
          requireLlmDriver().load(
            ModelBundlePaths(
              sttModelPath: rawMessage.sttModelPath,
              llmModelPath: rawMessage.llmModelPath,
              loraAdapterPath: rawMessage.loraAdapterPath,
              vadModelPath: rawMessage.vadModelPath,
            ),
            VoiceRuntimeConfig(
              cpuThreads: rawMessage.cpuThreads,
              maxContextTokens: rawMessage.maxContextTokens,
              idleUnloadAfter: Duration(milliseconds: rawMessage.idleUnloadMs),
              maxUtteranceDuration:
                  Duration(milliseconds: rawMessage.maxUtteranceMs),
              minUtteranceDuration:
                  Duration(milliseconds: rawMessage.minUtteranceMs),
              inferenceTimeout:
                  Duration(milliseconds: rawMessage.inferenceTimeoutMs),
              disableThinkingMode: rawMessage.disableThinkingMode,
              forcedLanguage: rawMessage.forcedLanguage,
              sttInitialPrompt: rawMessage.sttInitialPrompt,
              useGpu: rawMessage.useGpu,
            ),
          );
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case PreWarmLlmRequest():
          llmDriver?.preWarm();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case GenerateLlmRequest():
          final active = llmDriver;
          if (active == null) {
            throw const NativeEngineException(
              code: NativeEngineErrorCode.notLoaded,
              message: 'Cannot generate when LLM driver is not loaded.',
            );
          }
          final reqFlagAddr = rawMessage.abortFlagAddress != 0
              ? rawMessage.abortFlagAddress
              : init.abortFlagAddress;
          final reqFlag = Pointer<Int32>.fromAddress(reqFlagAddr);
          final output = active.generate(
            LlmGenerationRequest(
              prompt: rawMessage.prompt,
              grammarGbnf: rawMessage.grammarGbnf,
              maxTokens: rawMessage.maxTokens,
              temperature: rawMessage.temperature,
            ),
            isCancelled: () => reqFlag.value != 0 || abortFlag.value != 0,
            abortFlagAddress: reqFlagAddr,
          );
          init.replyPort.send(
            WorkerGenerateResponse(
              id: rawMessage.id,
              text: output.text,
              durationMicroseconds: output.duration.inMicroseconds,
              tokensGenerated: output.tokensGenerated,
              cancelled: output.cancelled,
            ),
          );
        case ValidateGrammarRequest():
          final active = llmDriver;
          if (active == null) {
            throw const NativeEngineException(
              code: NativeEngineErrorCode.notLoaded,
              message: 'Cannot validate grammar when LLM driver is not loaded.',
            );
          }
          final isValid = active.validateGrammar(rawMessage.grammarGbnf);
          init.replyPort.send(
            WorkerGrammarValidationResponse(
              id: rawMessage.id,
              isValid: isValid,
            ),
          );
        case UnloadLlmRequest():
          llmDriver?.unload();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case LoadSttRequest():
          requireSttDriver().load(
            rawMessage.modelPath,
            VoiceRuntimeConfig(
              cpuThreads: rawMessage.cpuThreads,
              maxContextTokens: rawMessage.maxContextTokens,
              idleUnloadAfter: Duration(milliseconds: rawMessage.idleUnloadMs),
              maxUtteranceDuration:
                  Duration(milliseconds: rawMessage.maxUtteranceMs),
              minUtteranceDuration:
                  Duration(milliseconds: rawMessage.minUtteranceMs),
              inferenceTimeout:
                  Duration(milliseconds: rawMessage.inferenceTimeoutMs),
              disableThinkingMode: rawMessage.disableThinkingMode,
              forcedLanguage: rawMessage.forcedLanguage,
              sttInitialPrompt: rawMessage.sttInitialPrompt,
              useGpu: rawMessage.useGpu,
            ),
          );
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case TranscribeSttRequest():
          final active = sttDriver;
          if (active == null) {
            throw const NativeEngineException(
              code: NativeEngineErrorCode.notLoaded,
              message: 'Cannot transcribe when STT driver is not loaded.',
            );
          }
          final reqFlagAddr = rawMessage.abortFlagAddress != 0
              ? rawMessage.abortFlagAddress
              : init.abortFlagAddress;
          final reqFlag = Pointer<Int32>.fromAddress(reqFlagAddr);
          final output = active.transcribe(
            rawMessage.pcm,
            sampleRateHz: rawMessage.sampleRateHz,
            forcedLanguage: rawMessage.forcedLanguage,
            isCancelled: () => reqFlag.value != 0 || abortFlag.value != 0,
            abortFlagAddress: reqFlagAddr,
          );
          init.replyPort.send(
            WorkerSttResponse(
              id: rawMessage.id,
              text: output.text,
              durationMicroseconds: output.duration.inMicroseconds,
              language: output.language,
              averageConfidence: output.averageConfidence,
              cancelled: output.cancelled,
            ),
          );
        case UnloadSttRequest():
          sttDriver?.unload();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case LoadVadRequest():
          requireVadDriver().load(
            rawMessage.modelPath,
            options: rawMessage.options,
          );
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case TrimSilenceVadRequest():
          final active = vadDriver;
          if (active == null) {
            throw const NativeEngineException(
              code: NativeEngineErrorCode.notLoaded,
              message: 'Cannot trim silence when VAD driver is not loaded.',
            );
          }
          final reqFlagAddr = rawMessage.abortFlagAddress != 0
              ? rawMessage.abortFlagAddress
              : init.abortFlagAddress;
          final reqFlag = Pointer<Int32>.fromAddress(reqFlagAddr);
          final output = active.trimSilence(
            rawMessage.pcm,
            sampleRateHz: rawMessage.sampleRateHz,
            enableNoiseSuppression: rawMessage.enableNoiseSuppression,
            isCancelled: () => reqFlag.value != 0 || abortFlag.value != 0,
            abortFlagAddress: reqFlagAddr,
          );
          init.replyPort.send(
            WorkerVadResponse(
              id: rawMessage.id,
              pcm: output.pcm,
              durationMicroseconds: output.duration.inMicroseconds,
              cancelled: output.cancelled,
            ),
          );
        case UnloadVadRequest():
          vadDriver?.unload();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case CancelLlmRequest():
          // No-op: per-request abort flags cancel active requests without
          // poisoning the permanent worker-shutdown flag.
          break;
        case DisposeWorkerRequest():
          llmDriver?.dispose();
          sttDriver?.dispose();
          vadDriver?.dispose();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
          commandPort.close();
      }
    } on NativeEngineException catch (error) {
      init.replyPort.send(
        WorkerErrorResponse(
          id: rawMessage.id,
          code: error.code,
          message: error.message,
        ),
      );
    } catch (error) {
      init.replyPort.send(
        WorkerErrorResponse(
          id: rawMessage.id,
          code: NativeEngineErrorCode.inferenceFailed,
          message: error.toString(),
        ),
      );
    }
  });
}
