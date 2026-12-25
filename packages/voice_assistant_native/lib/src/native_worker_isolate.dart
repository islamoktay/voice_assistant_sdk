import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Machine-readable error categories surfaced by [NativeEngineException].
enum NativeEngineErrorCode {
  /// The stock native dynamic library (e.g., `libllama.so` / `libllama.dylib`)
  /// could not be opened on the host platform.
  libraryNotFound,

  /// A required C symbol could not be resolved from the loaded native library.
  symbolMissing,

  /// The configured model or LoRA adapter file is missing or empty on disk.
  modelNotFound,

  /// Native model loading failed (invalid GGUF, incompatible ABI, or OOM).
  modelLoadFailed,

  /// Native inference context creation failed.
  contextInitFailed,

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

  /// Native tokenization, decode, or sampling failed at runtime.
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

/// Top-level or static factory function sent into the spawned worker isolate.
typedef NativeDriverFactory = NativeLlmDriver Function(String? libraryPath);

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
  });

  final String prompt;
  final String? grammarGbnf;
  final int maxTokens;
  final double temperature;
}

final class ValidateGrammarRequest extends WorkerRequest {
  const ValidateGrammarRequest({
    required super.id,
    required this.grammarGbnf,
  });

  final String grammarGbnf;
}

final class CancelLlmRequest extends WorkerRequest {
  const CancelLlmRequest({required super.id});
}

final class UnloadLlmRequest extends WorkerRequest {
  const UnloadLlmRequest({required super.id});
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
    required this.abortFlagAddress,
    required this.driverFactory,
  });

  final SendPort replyPort;
  final String? libraryPath;
  final int abortFlagAddress;
  final NativeDriverFactory driverFactory;
}

// ---------------------------------------------------------------------------
// Worker Isolate Controller (Main Isolate Side)
// ---------------------------------------------------------------------------

/// Dedicated background Dart [Isolate] client executing native LLM operations
/// off the Flutter UI thread.
///
/// Uses a native C-heap `Int32` abort flag shared by integer address between
/// isolates so cooperative cancellation can interrupt a synchronous native
/// `llama_decode` loop immediately without waiting for the worker's event loop.
class NativeWorkerIsolate {
  NativeWorkerIsolate._({
    required ReceivePort receivePort,
    required ReceivePort exitPort,
    required ReceivePort errorPort,
    required Pointer<Int32> abortFlag,
    required Completer<SendPort> readyCompleter,
  })  : _receivePort = receivePort,
        _exitPort = exitPort,
        _errorPort = errorPort,
        _abortFlag = abortFlag,
        _readyCompleter = readyCompleter {
    _receiveSub = _receivePort.listen(_onWorkerMessage);
    _exitSub = _exitPort.listen((_) => _onWorkerExited());
    _errorSub = _errorPort.listen(_onWorkerUncaughtError);
  }

  /// Spawns a new background worker isolate configured with [driverFactory].
  static Future<NativeWorkerIsolate> spawn({
    required NativeDriverFactory driverFactory,
    String? libraryPath,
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
    );

    final Isolate isolate;
    try {
      isolate = await Isolate.spawn<_WorkerInitMessage>(
        _workerIsolateEntryPoint,
        _WorkerInitMessage(
          replyPort: receivePort.sendPort,
          libraryPath: libraryPath,
          abortFlagAddress: abortFlag.address,
          driverFactory: driverFactory,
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

  late final StreamSubscription<Object?> _receiveSub;
  late final StreamSubscription<Object?> _exitSub;
  late final StreamSubscription<Object?> _errorSub;

  final Map<int, Completer<WorkerResponse>> _pending =
      <int, Completer<WorkerResponse>>{};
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

  /// Requests model loading inside the worker isolate.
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
      ),
    );
  }

  /// Triggers background page-cache pre-warming inside the worker isolate.
  Future<void> preWarm() async {
    await _send(PreWarmLlmRequest(id: _allocateId()));
  }

  /// Runs generation inside the worker isolate with optional cooperative
  /// [timeout].
  ///
  /// When [timeout] elapses, sets the shared native abort flag immediately and
  /// enqueues [CancelLlmRequest] so native decoding exits promptly, then throws
  /// [NativeEngineException] with [NativeEngineErrorCode.timeout].
  Future<NativeGenerateOutput> generate(
    LlmGenerationRequest request, {
    Duration? timeout,
  }) async {
    _ensureAlive();
    _resetAbortFlag();
    final requestId = _allocateId();
    final future = _sendWithId(
      requestId,
      GenerateLlmRequest(
        id: requestId,
        prompt: request.prompt,
        grammarGbnf: request.grammarGbnf,
        maxTokens: request.maxTokens,
        temperature: request.temperature,
      ),
    );

    final WorkerResponse response;
    if (timeout != null) {
      try {
        response = await future.timeout(
          timeout,
          onTimeout: () {
            requestAbort();
            // Do not await the cancelled response before surfacing the timeout,
            // but keep the entry ignored when it eventually arrives.
            _pending.remove(requestId);
            throw NativeEngineException(
              code: NativeEngineErrorCode.timeout,
              message:
                  'Native LLM generation exceeded timeout of ${timeout.inMilliseconds} ms.',
            );
          },
        );
      } on NativeEngineException {
        rethrow;
      }
    } else {
      response = await future;
    }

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

  /// Signals cooperative cancellation to any active native inference call.
  ///
  /// Safe to call even while the worker isolate is blocked inside C code.
  void requestAbort() {
    if (_abortFlagFreed) {
      return;
    }
    _abortFlag.value = 1;
    if (!_workerExited && !_isDisposed) {
      _sendPort?.send(CancelLlmRequest(id: _allocateId()));
    }
  }

  /// Unloads model weights and KV cache inside the worker isolate.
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

  int _allocateId() => _nextRequestId++;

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
    final completer = _pending.remove(message.id);
    if (completer == null || completer.isCompleted) {
      return;
    }
    if (message is WorkerErrorResponse) {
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

  Future<void> _cleanupPortsAndFlag() async {
    await _receiveSub.cancel();
    await _exitSub.cancel();
    await _errorSub.cancel();
    _receivePort.close();
    _exitPort.close();
    _errorPort.close();
    if (!_abortFlagFreed) {
      _abortFlagFreed = true;
      calloc.free(_abortFlag);
    }
  }
}

// ---------------------------------------------------------------------------
// Worker Isolate Entry Point (Background Isolate Side)
// ---------------------------------------------------------------------------

void _workerIsolateEntryPoint(_WorkerInitMessage init) {
  final commandPort = ReceivePort('voice_assistant_native_commands');
  final abortFlag = Pointer<Int32>.fromAddress(init.abortFlagAddress);

  final NativeLlmDriver driver;
  try {
    driver = init.driverFactory(init.libraryPath);
  } on NativeEngineException catch (error) {
    init.replyPort.send(
      WorkerErrorResponse(id: 0, code: error.code, message: error.message),
    );
    commandPort.close();
    return;
  } catch (error) {
    init.replyPort.send(
      WorkerErrorResponse(
        id: 0,
        code: NativeEngineErrorCode.libraryNotFound,
        message: error.toString(),
      ),
    );
    commandPort.close();
    return;
  }

  init.replyPort.send(commandPort.sendPort);

  commandPort.listen((Object? rawMessage) {
    if (rawMessage is! WorkerRequest) {
      return;
    }

    try {
      switch (rawMessage) {
        case LoadLlmRequest():
          driver.load(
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
            ),
          );
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case PreWarmLlmRequest():
          driver.preWarm();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case GenerateLlmRequest():
          final output = driver.generate(
            LlmGenerationRequest(
              prompt: rawMessage.prompt,
              grammarGbnf: rawMessage.grammarGbnf,
              maxTokens: rawMessage.maxTokens,
              temperature: rawMessage.temperature,
            ),
            isCancelled: () => abortFlag.value != 0,
            abortFlagAddress: init.abortFlagAddress,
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
          final isValid = driver.validateGrammar(rawMessage.grammarGbnf);
          init.replyPort.send(
            WorkerGrammarValidationResponse(
              id: rawMessage.id,
              isValid: isValid,
            ),
          );
        case CancelLlmRequest():
          abortFlag.value = 1;
        case UnloadLlmRequest():
          driver.unload();
          init.replyPort.send(WorkerAckResponse(id: rawMessage.id));
        case DisposeWorkerRequest():
          driver.dispose();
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
