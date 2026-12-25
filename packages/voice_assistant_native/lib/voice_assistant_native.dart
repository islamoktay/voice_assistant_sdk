/// Dart FFI native inference plugin wrapping unmodified stock `llama.cpp`
/// inside a dedicated background Isolate.
library;

export 'src/llama_cpp_bindings.dart'
    show
        LlamaCppLibraryResolver,
        LlamaCppNativeDriver,
        PosixPageCacheHelper,
        createLlamaCppNativeDriver;
export 'src/llama_cpp_llm_engine.dart'
    show LlamaCppLlmEngine, NativeRuntimeDiagnostics;
export 'src/native_worker_isolate.dart'
    show
        NativeDriverFactory,
        NativeEngineErrorCode,
        NativeEngineException,
        NativeGenerateOutput,
        NativeLlmDriver,
        NativeWorkerIsolate;
