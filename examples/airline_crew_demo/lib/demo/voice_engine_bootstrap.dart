import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

import '../domain/airline_action_registry.dart';
import '../domain/airline_action_validator.dart';
import '../domain/catering_catalog.dart';
import '../domain/manifest_pii_redactor.dart';
import 'demo_voice_engines.dart';

/// Selectable execution profile for the airline crew demo app.
enum VoiceEngineProfile {
  /// Deterministic in-memory fake engines (no model files or native libraries
  /// required).
  demo,

  /// Real on-device FFI engines (`LlamaCppLlmEngine`, `SttNativeEngine`,
  /// `SileroVadEngine`) loaded via [FileSystemModelProvider] (MDM Option B).
  nativeOnDevice,
}

/// Resolves the initial [VoiceEngineProfile] from `--dart-define` flags.
///
/// Pass `--dart-define=VOICE_ENGINE_PROFILE=native` to start in native
/// on-device mode; defaults to [VoiceEngineProfile.demo].
VoiceEngineProfile resolveDefaultVoiceEngineProfile() {
  const raw = String.fromEnvironment('VOICE_ENGINE_PROFILE', defaultValue: '');
  return switch (raw.trim().toLowerCase()) {
    'native' ||
    'native_on_device' ||
    'nativeondevice' =>
      VoiceEngineProfile.nativeOnDevice,
    _ => VoiceEngineProfile.demo,
  };
}

/// Local filesystem paths and runtime knobs for provisioning on-device native
/// inference inside `airline_crew_demo`.
@immutable
class NativeModelConfig {
  /// Creates a [NativeModelConfig].
  const NativeModelConfig({
    this.sttModelPath = '',
    this.llmModelPath = '',
    this.vadModelPath,
    this.loraAdapterPath,
    this.llamaLibraryPath,
    this.sttLibraryPath,
    this.vadLibraryPath,
    this.cpuThreads = 4,
    this.maxContextTokens = 1024,
    this.enableVadNoiseSuppression = false,
    this.forcedLanguage,
    this.sttInitialPrompt,
    this.useGpu = false,
  });

  /// Reads model and native library paths from compile-time `--dart-define`
  /// environment variables.
  factory NativeModelConfig.fromEnvironment() {
    const vadPath = String.fromEnvironment('VOICE_VAD_MODEL_PATH');
    const loraPath = String.fromEnvironment('VOICE_LORA_ADAPTER_PATH');
    const llamaLib = String.fromEnvironment('VOICE_LLAMA_LIB_PATH');
    const sttLib = String.fromEnvironment('VOICE_STT_LIB_PATH');
    const vadLib = String.fromEnvironment('VOICE_VAD_LIB_PATH');
    const forcedLang = String.fromEnvironment('VOICE_FORCED_LANGUAGE');
    const sttPrompt = String.fromEnvironment('VOICE_STT_INITIAL_PROMPT');

    return NativeModelConfig(
      sttModelPath: const String.fromEnvironment('VOICE_STT_MODEL_PATH'),
      llmModelPath: const String.fromEnvironment('VOICE_LLM_MODEL_PATH'),
      vadModelPath: _nullIfBlank(vadPath),
      loraAdapterPath: _nullIfBlank(loraPath),
      llamaLibraryPath: _nullIfBlank(llamaLib),
      sttLibraryPath: _nullIfBlank(sttLib),
      vadLibraryPath: _nullIfBlank(vadLib),
      cpuThreads:
          const int.fromEnvironment('VOICE_CPU_THREADS', defaultValue: 4),
      maxContextTokens: const int.fromEnvironment(
        'VOICE_MAX_CONTEXT_TOKENS',
        defaultValue: 1024,
      ),
      enableVadNoiseSuppression: const bool.fromEnvironment(
        'VOICE_VAD_NOISE_SUPPRESSION',
        defaultValue: false,
      ),
      forcedLanguage: _nullIfBlank(forcedLang),
      sttInitialPrompt: _nullIfBlank(sttPrompt),
      useGpu: const bool.fromEnvironment(
        'VOICE_USE_GPU',
        defaultValue: false,
      ),
    );
  }

  /// Filesystem path to the local STT model (e.g. `ggml-base.bin`).
  final String sttModelPath;

  /// Filesystem path to the local LLM GGUF weights (e.g. Qwen3 0.6B `Q4_K_M`).
  final String llmModelPath;

  /// Optional filesystem path to the local Silero VAD model file.
  final String? vadModelPath;

  /// Optional filesystem path to a dynamic GGUF LoRA adapter.
  final String? loraAdapterPath;

  /// Optional explicit path to the stock `llama.cpp` shared library.
  final String? llamaLibraryPath;

  /// Optional explicit path to the stock `whisper.cpp` STT shared library.
  final String? sttLibraryPath;

  /// Optional explicit path to the stock Silero VAD shared library.
  final String? vadLibraryPath;

  /// Performance-core thread count passed to [VoiceRuntimeConfig].
  final int cpuThreads;

  /// KV-cache context token cap passed to [VoiceRuntimeConfig].
  final int maxContextTokens;

  /// Enables front-end cabin noise suppression on [SileroVadEngine].
  final bool enableVadNoiseSuppression;

  /// Optional ISO 639-1 language code forwarded to STT via [VoiceRuntimeConfig].
  final String? forcedLanguage;

  /// Optional domain vocabulary hint forwarded to STT via [VoiceRuntimeConfig].
  final String? sttInitialPrompt;

  /// Enables GPU offloading in native runtimes when supported.
  final bool useGpu;

  /// Returns `true` when all required and configured optional model files exist
  /// and are non-empty on disk.
  bool get isProvisioned => missingProvisionedPaths().isEmpty;

  /// Checks configured model paths and returns human-readable descriptions for
  /// every missing, blank, or empty artifact.
  List<String> missingProvisionedPaths() {
    final missing = <String>[];
    _checkFile(
      path: sttModelPath,
      label: 'STT model (VOICE_STT_MODEL_PATH)',
      required: true,
      out: missing,
    );
    _checkFile(
      path: llmModelPath,
      label: 'LLM model (VOICE_LLM_MODEL_PATH)',
      required: true,
      out: missing,
    );
    _checkFile(
      path: vadModelPath,
      label: 'VAD model (VOICE_VAD_MODEL_PATH)',
      required: false,
      out: missing,
    );
    _checkFile(
      path: loraAdapterPath,
      label: 'LoRA adapter (VOICE_LORA_ADAPTER_PATH)',
      required: false,
      out: missing,
    );
    return missing;
  }

  /// Converts configured filesystem paths into [ModelBundlePaths].
  ModelBundlePaths toModelBundlePaths() => ModelBundlePaths(
        sttModelPath: sttModelPath.trim(),
        llmModelPath: llmModelPath.trim(),
        vadModelPath: _nullIfBlank(vadModelPath),
        loraAdapterPath: _nullIfBlank(loraAdapterPath),
      );

  /// Converts runtime knobs into [VoiceRuntimeConfig].
  VoiceRuntimeConfig toRuntimeConfig() => VoiceRuntimeConfig(
        cpuThreads: cpuThreads,
        maxContextTokens: maxContextTokens,
        forcedLanguage: _nullIfBlank(forcedLanguage),
        sttInitialPrompt: _nullIfBlank(sttInitialPrompt),
        useGpu: useGpu,
      );

  static String? _nullIfBlank(String? value) {
    if (value == null) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static void _checkFile({
    required String? path,
    required String label,
    required bool required,
    required List<String> out,
  }) {
    final normalized = _nullIfBlank(path);
    if (normalized == null) {
      if (required) {
        out.add('$label is not configured');
      }
      return;
    }

    final file = File(normalized);
    if (!file.existsSync()) {
      out.add('$label not found at "$normalized"');
      return;
    }
    if (file.lengthSync() <= 0) {
      out.add('$label is empty at "$normalized"');
    }
  }
}

/// Formats a concise user-facing fallback notice when native model artifacts
/// are absent or unprovisioned.
String formatMissingModelsFallbackMessage(List<String> missingPaths) {
  final detail = missingPaths.join('; ');
  return 'Native on-device engines unavailable ($detail). '
      'Falling back to offline demo engines.';
}

/// Unified voice session returned by [bootstrapAirlineVoiceSession] for either
/// fake demo engines or real on-device native FFI engines.
class AirlineVoiceSession {
  /// Creates an [AirlineVoiceSession].
  AirlineVoiceSession({
    required this.controller,
    required this.telemetryStore,
    required this.validator,
    required this.requestedProfile,
    required this.activeProfile,
    required this.scenarios,
    this.modelProvider,
    this.llmEngine,
    this.sttEngine,
    this.vadEngine,
    this.engineBundle,
    this.sharedWorker,
    this.nativeModelConfig,
    this.fallbackMessage,
    this.setSelectedScenario,
    this.selectedScenario,
  });

  /// Adapts an existing [AirlineDemoSession] into an [AirlineVoiceSession].
  factory AirlineVoiceSession.fromDemo(
    AirlineDemoSession demo, {
    VoiceEngineProfile requestedProfile = VoiceEngineProfile.demo,
    String? fallbackMessage,
    NativeModelConfig? nativeModelConfig,
  }) =>
      AirlineVoiceSession(
        controller: demo.controller,
        telemetryStore: demo.telemetryStore,
        validator: demo.validator,
        requestedProfile: requestedProfile,
        activeProfile: VoiceEngineProfile.demo,
        scenarios: demo.scenarios,
        llmEngine: demo.llmEngine,
        nativeModelConfig: nativeModelConfig,
        fallbackMessage: fallbackMessage,
        setSelectedScenario: demo.setSelectedScenario,
        selectedScenario: demo.selectedScenario,
      );

  /// Flutter controller bridged to the underlying [VoiceAssistantSdk].
  final VoiceAssistantController controller;

  /// In-memory telemetry store capturing PII-redacted correction deltas.
  final InMemoryTelemetryStore telemetryStore;

  /// Host-side airline action validator (seat/location + quantity `> 20`).
  final AirlineActionValidator validator;

  /// Profile originally requested by the user or environment configuration.
  final VoiceEngineProfile requestedProfile;

  /// Profile actually active for this session (may be [VoiceEngineProfile.demo]
  /// if native fallback occurred).
  final VoiceEngineProfile activeProfile;

  /// Sample utterances available for simulation when running in demo mode.
  final List<DemoSampleUtterance> scenarios;

  /// Filesystem [ModelProvider] used when [activeProfile] is
  /// [VoiceEngineProfile.nativeOnDevice].
  final ModelProvider? modelProvider;

  /// Active Tier-2 [LlmEngine] (`LlamaCppLlmEngine` in native mode or
  /// [DemoLlmEngine] in demo mode).
  final LlmEngine? llmEngine;

  /// Active [SttEngine] (`SttNativeEngine` in native mode).
  final SttEngine? sttEngine;

  /// Active [VadEngine] (`SileroVadEngine` in native mode when configured).
  final VadEngine? vadEngine;

  /// Owned shared-isolate [NativeEngineBundle] created by
  /// [bootstrapAirlineVoiceSessionAsync], if any.
  final NativeEngineBundle? engineBundle;

  /// Shared [NativeWorkerIsolate] wired to the native engines, if any.
  ///
  /// Owned and disposed by this session only when [engineBundle] is non-null.
  final NativeWorkerIsolate? sharedWorker;

  /// Model path configuration associated with this session, if any.
  final NativeModelConfig? nativeModelConfig;

  /// Non-null when native engines could not be used and the session gracefully
  /// fell back to offline demo engines.
  final String? fallbackMessage;

  /// Selects the next scenario returned by fake STT/LLM engines (demo mode).
  final void Function(DemoSampleUtterance scenario)? setSelectedScenario;

  /// Reads the currently selected demo scenario (demo mode).
  final DemoSampleUtterance Function()? selectedScenario;

  /// Returns `true` when [requestedProfile] could not be activated and fell
  /// back to [VoiceEngineProfile.demo].
  bool get isUsingFallback =>
      requestedProfile != activeProfile && fallbackMessage != null;

  /// Disposes the underlying controller and SDK (including native engines).
  ///
  /// When this session owns an [engineBundle] (from
  /// [bootstrapAirlineVoiceSessionAsync]), schedules sequential SDK teardown
  /// followed by [NativeEngineBundle.dispose]. Prefer [disposeAsync] when you
  /// can await full worker isolate shutdown.
  void dispose() {
    unawaited(disposeAsync());
  }

  /// Disposes the underlying controller, SDK, and any owned [engineBundle]
  /// asynchronously so callers can await full worker isolate shutdown.
  Future<void> disposeAsync() async {
    final bundle = engineBundle;
    controller.dispose();
    if (bundle != null) {
      try {
        await controller.sdk.dispose();
      } finally {
        await bundle.dispose();
      }
    }
  }
}

/// Callback signature for constructing an [AirlineVoiceSession] for a given
/// [VoiceEngineProfile].
typedef AirlineSessionBootstrap = AirlineVoiceSession Function({
  required VoiceEngineProfile profile,
  required NativeModelConfig nativeConfig,
});

/// Bootstraps either deterministic demo engines or real on-device native FFI
/// engines (`LlamaCppLlmEngine`, `SttNativeEngine`, `SileroVadEngine`) backed
/// by [FileSystemModelProvider].
///
/// When [profile] is [VoiceEngineProfile.nativeOnDevice] and required model
/// artifacts are missing or empty, gracefully falls back to
/// [VoiceEngineProfile.demo] with a descriptive
/// [AirlineVoiceSession.fallbackMessage] instead of throwing.
AirlineVoiceSession bootstrapAirlineVoiceSession({
  required VoiceEngineProfile profile,
  NativeModelConfig? nativeConfig,
  AudioInputAdapter? audioInputAdapter,
  List<DemoSampleUtterance>? scenarios,
  Iterable<String> manifestPassengers = const <String>[
    'Ahmet Yılmaz',
    'Ayşe Demir',
    'John Smith',
  ],
  double skuHighConfidenceThreshold = 0.8,
  bool observeMemoryPressure = false,
  NativeWorkerIsolate? sharedWorker,
  NativeDriverFactory llamaDriverFactory = createLlamaCppNativeDriver,
  NativeSttDriverFactory sttDriverFactory = createWhisperCppSttDriver,
  NativeVadDriverFactory vadDriverFactory = createWhisperCppVadDriver,
}) {
  final availableScenarios = scenarios ?? defaultDemoScenarios;

  if (profile == VoiceEngineProfile.demo) {
    return AirlineVoiceSession.fromDemo(
      createAirlineDemoSession(
        scenarios: availableScenarios,
        manifestPassengers: manifestPassengers,
        skuHighConfidenceThreshold: skuHighConfidenceThreshold,
      ),
      nativeModelConfig: nativeConfig,
    );
  }

  final config = nativeConfig ?? NativeModelConfig.fromEnvironment();
  final missingPaths = config.missingProvisionedPaths();
  if (missingPaths.isNotEmpty) {
    return AirlineVoiceSession.fromDemo(
      createAirlineDemoSession(
        scenarios: availableScenarios,
        manifestPassengers: manifestPassengers,
        skuHighConfidenceThreshold: skuHighConfidenceThreshold,
      ),
      requestedProfile: VoiceEngineProfile.nativeOnDevice,
      nativeModelConfig: config,
      fallbackMessage: formatMissingModelsFallbackMessage(missingPaths),
    );
  }

  final modelPaths = config.toModelBundlePaths();
  final modelProvider = FileSystemModelProvider(paths: modelPaths);
  final telemetryStore = InMemoryTelemetryStore();
  final validator = AirlineActionValidator();
  final redactor = ManifestPiiRedactor(
    passengerNames: manifestPassengers,
    knownPnrs: const <String>['AB12CD'],
  );

  final llmEngine = LlamaCppLlmEngine(
    libraryPath: config.llamaLibraryPath,
    driverFactory: llamaDriverFactory,
    worker: sharedWorker,
    validateModelFiles: true,
  );
  final sttEngine = SttNativeEngine(
    libraryPath: config.sttLibraryPath,
    driverFactory: sttDriverFactory,
    worker: sharedWorker,
    validateModelFiles: true,
  );
  final vadEngine = modelPaths.vadModelPath == null
      ? null
      : SileroVadEngine(
          libraryPath: config.vadLibraryPath,
          config: SileroVadConfig(
            enableNoiseSuppression: config.enableVadNoiseSuppression,
          ),
          driverFactory: vadDriverFactory,
          worker: sharedWorker,
          validateModelFiles: true,
        );

  final sdk = VoiceAssistantSdk(
    modelProvider: modelProvider,
    actionRegistry: createAirlineActionRegistry(),
    entityResolver: createCateringEntityResolver(
      highConfidenceThreshold: skuHighConfidenceThreshold,
    ),
    piiRedactor: redactor,
    telemetryStore: telemetryStore,
    audioInputAdapter: audioInputAdapter ?? DemoAudioInputAdapter(),
    config: config.toRuntimeConfig(),
    vadEngine: vadEngine,
    sttEngine: sttEngine,
    llmEngine: llmEngine,
    actionValidator: validator.call,
    validateModelFiles: true,
  );

  final controller = VoiceAssistantController(
    sdk: sdk,
    ownsSdk: true,
    observeMemoryPressure: observeMemoryPressure,
  );

  return AirlineVoiceSession(
    controller: controller,
    telemetryStore: telemetryStore,
    validator: validator,
    requestedProfile: VoiceEngineProfile.nativeOnDevice,
    activeProfile: VoiceEngineProfile.nativeOnDevice,
    scenarios: availableScenarios,
    modelProvider: modelProvider,
    llmEngine: llmEngine,
    sttEngine: sttEngine,
    vadEngine: vadEngine,
    sharedWorker: sharedWorker,
    nativeModelConfig: config,
  );
}

/// Asynchronously bootstraps either deterministic demo engines or real
/// on-device native FFI engines backed by a single shared [NativeEngineBundle]
/// (one [NativeWorkerIsolate] shared across LLM, STT, and optional VAD).
///
/// When [profile] is [VoiceEngineProfile.nativeOnDevice] and required model
/// artifacts are missing or empty, gracefully falls back to
/// [VoiceEngineProfile.demo] without spawning a worker isolate.
Future<AirlineVoiceSession> bootstrapAirlineVoiceSessionAsync({
  required VoiceEngineProfile profile,
  NativeModelConfig? nativeConfig,
  AudioInputAdapter? audioInputAdapter,
  List<DemoSampleUtterance>? scenarios,
  Iterable<String> manifestPassengers = const <String>[
    'Ahmet Yılmaz',
    'Ayşe Demir',
    'John Smith',
  ],
  double skuHighConfidenceThreshold = 0.8,
  bool observeMemoryPressure = false,
  SileroVadConfig? vadConfig,
  Duration? llmInferenceTimeoutOverride,
  Duration? sttInferenceTimeoutOverride,
  NativeDriverFactory llamaDriverFactory = createLlamaCppNativeDriver,
  NativeSttDriverFactory sttDriverFactory = createWhisperCppSttDriver,
  NativeVadDriverFactory vadDriverFactory = createWhisperCppVadDriver,
}) async {
  final availableScenarios = scenarios ?? defaultDemoScenarios;
  final config = nativeConfig ?? NativeModelConfig.fromEnvironment();

  if (profile == VoiceEngineProfile.demo ||
      config.missingProvisionedPaths().isNotEmpty) {
    return bootstrapAirlineVoiceSession(
      profile: profile,
      nativeConfig: config,
      audioInputAdapter: audioInputAdapter,
      scenarios: availableScenarios,
      manifestPassengers: manifestPassengers,
      skuHighConfidenceThreshold: skuHighConfidenceThreshold,
      observeMemoryPressure: observeMemoryPressure,
      llamaDriverFactory: llamaDriverFactory,
      sttDriverFactory: sttDriverFactory,
      vadDriverFactory: vadDriverFactory,
    );
  }

  final modelPaths = config.toModelBundlePaths();
  final bundle = await NativeEngineBundle.create(
    llamaLibraryPath: config.llamaLibraryPath,
    whisperLibraryPath: config.sttLibraryPath ?? config.vadLibraryPath,
    includeVad: modelPaths.vadModelPath != null,
    vadConfig: vadConfig ??
        SileroVadConfig(
          enableNoiseSuppression: config.enableVadNoiseSuppression,
        ),
    validateModelFiles: true,
    llmInferenceTimeoutOverride: llmInferenceTimeoutOverride,
    sttInferenceTimeoutOverride: sttInferenceTimeoutOverride,
    llamaDriverFactory: llamaDriverFactory,
    sttDriverFactory: sttDriverFactory,
    vadDriverFactory: vadDriverFactory,
  );

  try {
    final modelProvider = FileSystemModelProvider(paths: modelPaths);
    final telemetryStore = InMemoryTelemetryStore();
    final validator = AirlineActionValidator();
    final redactor = ManifestPiiRedactor(
      passengerNames: manifestPassengers,
      knownPnrs: const <String>['AB12CD'],
    );

    final sdk = VoiceAssistantSdk(
      modelProvider: modelProvider,
      actionRegistry: createAirlineActionRegistry(),
      entityResolver: createCateringEntityResolver(
        highConfidenceThreshold: skuHighConfidenceThreshold,
      ),
      piiRedactor: redactor,
      telemetryStore: telemetryStore,
      audioInputAdapter: audioInputAdapter ?? DemoAudioInputAdapter(),
      config: config.toRuntimeConfig(),
      vadEngine: bundle.vadEngine,
      sttEngine: bundle.sttEngine,
      llmEngine: bundle.llmEngine,
      actionValidator: validator.call,
      validateModelFiles: true,
    );

    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: false,
      observeMemoryPressure: observeMemoryPressure,
    );

    return AirlineVoiceSession(
      controller: controller,
      telemetryStore: telemetryStore,
      validator: validator,
      requestedProfile: VoiceEngineProfile.nativeOnDevice,
      activeProfile: VoiceEngineProfile.nativeOnDevice,
      scenarios: availableScenarios,
      modelProvider: modelProvider,
      llmEngine: bundle.llmEngine,
      sttEngine: bundle.sttEngine,
      vadEngine: bundle.vadEngine,
      engineBundle: bundle,
      sharedWorker: bundle.worker,
      nativeModelConfig: config,
    );
  } catch (_) {
    await bundle.dispose();
    rethrow;
  }
}
