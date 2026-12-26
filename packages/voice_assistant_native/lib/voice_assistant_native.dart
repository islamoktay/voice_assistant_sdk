/// Dart FFI native inference plugin wrapping unmodified stock `llama.cpp`,
/// `whisper.cpp` (provisional pre-T07 STT default), and Silero VAD inside a
/// dedicated background Isolate.
library;

export 'src/llama_cpp_bindings.dart'
    show
        LlamaCppLibraryResolver,
        LlamaCppNativeDriver,
        PosixPageCacheHelper,
        createLlamaCppNativeDriver;
export 'src/llama_cpp_llm_engine.dart'
    show LlamaCppLlmEngine, NativeRuntimeDiagnostics;
export 'src/native_engine_bundle.dart' show NativeEngineBundle;
export 'src/native_worker_isolate.dart'
    show
        NativeDriverFactory,
        NativeEngineErrorCode,
        NativeEngineException,
        NativeGenerateOutput,
        NativeLlmDriver,
        NativeSttDriver,
        NativeSttDriverFactory,
        NativeSttOutput,
        NativeVadDriver,
        NativeVadDriverFactory,
        NativeVadOutput,
        NativeWorkerIsolate;
export 'src/silero_vad_engine.dart'
    show
        CabinNoiseSuppressor,
        SileroVadConfig,
        SileroVadEngine,
        VadSpeechSegment,
        WhisperCppSileroVadDriver,
        createWhisperCppVadDriver,
        sliceVadSegments;
export 'src/stt_native_engine.dart'
    show
        SttNativeEngine,
        WhisperCppLibraryResolver,
        WhisperCppNativeSttDriver,
        convertPcm16ToFloat32,
        createWhisperCppSttDriver,
        normalizeSttLanguage,
        verifyWhisperAbi,
        whisperExpectedSampleRateHz;
