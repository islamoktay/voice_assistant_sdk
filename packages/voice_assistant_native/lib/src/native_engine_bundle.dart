import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'llama_cpp_bindings.dart';
import 'llama_cpp_llm_engine.dart';
import 'native_worker_isolate.dart';
import 'silero_vad_engine.dart';
import 'stt_native_engine.dart';

/// Shared single-isolate bundle hosting [LlamaCppLlmEngine], [SttNativeEngine],
/// and an optional [SileroVadEngine] on one [NativeWorkerIsolate].
class NativeEngineBundle {
  NativeEngineBundle._({
    required this.worker,
    required this.llmEngine,
    required this.sttEngine,
    required this.vadEngine,
  });

  /// Spawns one shared [NativeWorkerIsolate] hosting LLM, STT, and optional VAD
  /// drivers and constructs engine facades wired to that single worker.
  static Future<NativeEngineBundle> create({
    String? llamaLibraryPath,
    String? whisperLibraryPath,
    bool includeVad = true,
    SileroVadConfig vadConfig = SileroVadConfig.defaults,
    bool validateModelFiles = true,
    Duration? llmInferenceTimeoutOverride,
    Duration? sttInferenceTimeoutOverride,
    NativeDriverFactory llamaDriverFactory = createLlamaCppNativeDriver,
    NativeSttDriverFactory sttDriverFactory = createWhisperCppSttDriver,
    NativeVadDriverFactory vadDriverFactory = createWhisperCppVadDriver,
    VoiceLogger? logger,
  }) async {
    final worker = await NativeWorkerIsolate.spawn(
      driverFactory: llamaDriverFactory,
      sttDriverFactory: sttDriverFactory,
      vadDriverFactory: includeVad ? vadDriverFactory : null,
      libraryPath: llamaLibraryPath,
      sttLibraryPath: whisperLibraryPath,
      vadLibraryPath: includeVad ? whisperLibraryPath : null,
      logger: logger,
    );

    final llmEngine = LlamaCppLlmEngine(
      libraryPath: llamaLibraryPath,
      driverFactory: llamaDriverFactory,
      worker: worker,
      validateModelFiles: validateModelFiles,
      inferenceTimeoutOverride: llmInferenceTimeoutOverride,
      logger: logger,
    );
    final sttEngine = SttNativeEngine(
      libraryPath: whisperLibraryPath,
      driverFactory: sttDriverFactory,
      worker: worker,
      validateModelFiles: validateModelFiles,
      inferenceTimeoutOverride: sttInferenceTimeoutOverride,
      logger: logger,
    );
    final vadEngine = includeVad
        ? SileroVadEngine(
            libraryPath: whisperLibraryPath,
            config: vadConfig,
            driverFactory: vadDriverFactory,
            worker: worker,
            validateModelFiles: validateModelFiles,
            logger: logger,
          )
        : null;

    return NativeEngineBundle._(
      worker: worker,
      llmEngine: llmEngine,
      sttEngine: sttEngine,
      vadEngine: vadEngine,
    );
  }

  /// Shared background worker isolate hosting all configured native drivers.
  final NativeWorkerIsolate worker;

  /// LLM engine facade wired to [worker] (non-owning).
  final LlamaCppLlmEngine llmEngine;

  /// STT engine facade wired to [worker] (non-owning).
  final SttNativeEngine sttEngine;

  /// Optional VAD engine facade wired to [worker] (non-owning), or `null` when
  /// created with `includeVad: false`.
  final SileroVadEngine? vadEngine;

  bool _isDisposed = false;

  /// Whether [dispose] has been called on this bundle.
  bool get isDisposed => _isDisposed;

  /// Unloads all engines cleanly and disposes the shared [worker] once.
  ///
  /// Safe to call multiple times (idempotent).
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    try {
      await vadEngine?.dispose();
      await sttEngine.dispose();
      await llmEngine.dispose();
    } finally {
      await worker.dispose();
    }
  }
}
