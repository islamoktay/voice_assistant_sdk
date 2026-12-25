import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

import '../domain/airline_action_registry.dart';
import '../domain/airline_action_validator.dart';
import '../domain/catering_catalog.dart';
import '../domain/manifest_pii_redactor.dart';

/// Sample offline utterance scenario used to exercise the full SDK pipeline
/// without bundled model weights or native binaries.
class DemoSampleUtterance {
  /// Creates a [DemoSampleUtterance].
  const DemoSampleUtterance({
    required this.id,
    required this.label,
    required this.screenId,
    required this.transcript,
    this.simulatedLlmResponse,
  });

  /// Stable identifier for UI keys and tests.
  final String id;

  /// Short chip label shown in the demo UI.
  final String label;

  /// Target screen context for this scenario.
  final String screenId;

  /// Simulated STT transcript.
  final String transcript;

  /// Optional compact JSON string returned by [DemoLlmEngine] when Tier-1
  /// routing does not intercept [transcript].
  final Map<String, Object?>? simulatedLlmResponse;
}

/// Curated bilingual crew utterances exercising Tier-1 navigation, stock
/// adjustments, high-quantity warnings (`> 20`), multi-seat orders, low-
/// confidence SKU disambiguation, cabin locations, PII redaction, and rejects.
final List<DemoSampleUtterance> defaultDemoScenarios = <DemoSampleUtterance>[
  const DemoSampleUtterance(
    id: 'nav_seat',
    label: 'Go to seat 22F (Tier-1)',
    screenId: AirlineScreenIds.home,
    transcript: 'Go to seat 22F',
  ),
  const DemoSampleUtterance(
    id: 'nav_inventory_tr',
    label: 'Stok ekranını aç (Tier-1)',
    screenId: AirlineScreenIds.home,
    transcript: 'Stok ekranını aç',
  ),
  const DemoSampleUtterance(
    id: 'stock_high_qty',
    label: 'Add 25 waters (warn >20)',
    screenId: AirlineScreenIds.inventory,
    transcript: 'Küçük su stoğuna 25 adet ekle',
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.adjustStock,
      'args': <String, Object?>{
        'item_name': 'küçük su',
        'delta': 25,
        'reason': 'restock',
      },
    },
  ),
  const DemoSampleUtterance(
    id: 'order_multi_seat',
    label: 'Multi-seat order (18C/19A)',
    screenId: AirlineScreenIds.order,
    transcript: "18C'ye bir Türk kahvesi, 19A'ya iki portakal suyu",
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.createOrder,
      'args': <String, Object?>{
        'orders': <Map<String, Object?>>[
          <String, Object?>{
            'seat': '18C',
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'item_name': 'Türk kahvesi',
                'quantity': 1,
              },
            ],
          },
          <String, Object?>{
            'seat': '19A',
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'item_name': 'portakal suyu',
                'quantity': 2,
              },
            ],
          },
        ],
      },
    },
  ),
  const DemoSampleUtterance(
    id: 'order_pii',
    label: 'Order with PII (redacted)',
    screenId: AirlineScreenIds.order,
    transcript: "Ahmet Yılmaz'a 14A'da PNR AB12CD için bir çay ver",
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.createOrder,
      'args': <String, Object?>{
        'orders': <Map<String, Object?>>[
          <String, Object?>{
            'seat': '14A',
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'item_name': 'çay',
                'quantity': 1,
              },
            ],
          },
        ],
      },
    },
  ),
  const DemoSampleUtterance(
    id: 'order_ambiguous_sku',
    label: 'Ambiguous item (quick-pick)',
    screenId: AirlineScreenIds.order,
    transcript: 'One hot drink for seat 14A',
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.createOrder,
      'args': <String, Object?>{
        'orders': <Map<String, Object?>>[
          <String, Object?>{
            'seat': '14A',
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'item_name': 'kafe',
                'quantity': 1,
              },
            ],
          },
        ],
      },
    },
  ),
  const DemoSampleUtterance(
    id: 'cabin_log_galley',
    label: 'GALLEY_FWD issue',
    screenId: AirlineScreenIds.cabinLog,
    transcript: 'Log oven fault in GALLEY_FWD',
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.fillFormField,
      'args': <String, Object?>{
        'location': AirlineCabinLocations.galleyFwd,
        'field': 'issue',
        'value': 'Oven fault',
        'severity': 'high',
      },
    },
  ),
  const DemoSampleUtterance(
    id: 'cabin_log_door',
    label: 'DOOR_1R check',
    screenId: AirlineScreenIds.cabinLog,
    transcript: 'DOOR_1R seal check complete',
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.fillFormField,
      'args': <String, Object?>{
        'location': AirlineCabinLocations.door1R,
        'field': 'status',
        'value': 'Seal check complete',
        'severity': 'low',
      },
    },
  ),
  const DemoSampleUtterance(
    id: 'out_of_domain',
    label: 'Weather query (reject)',
    screenId: AirlineScreenIds.home,
    transcript: "Yarın İstanbul'da hava nasıl olacak?",
    simulatedLlmResponse: <String, Object?>{
      'tool': AirlineToolNames.rejectAction,
      'args': <String, Object?>{},
    },
  ),
];

/// In-memory [TelemetryStore] allowing the reference app and tests to inspect
/// PII-redacted correction deltas locally without external dependencies.
class InMemoryTelemetryStore implements TelemetryStore {
  final List<CorrectionDelta> _deltas = <CorrectionDelta>[];

  /// Immutable snapshot of all recorded deltas.
  List<CorrectionDelta> get deltas =>
      List<CorrectionDelta>.unmodifiable(_deltas);

  @override
  Future<void> recordDelta(CorrectionDelta delta) async {
    _deltas.add(delta);
  }

  @override
  Future<List<CorrectionDelta>> pendingDeltas() async =>
      List<CorrectionDelta>.unmodifiable(_deltas);

  @override
  Future<void> markSynced(List<String> deltaIds) async {
    if (deltaIds.isEmpty) {
      return;
    }
    final synced = deltaIds.toSet();
    _deltas.removeWhere((CorrectionDelta delta) => synced.contains(delta.id));
  }

  @override
  Future<void> purgeExpired() async {
    final cutoff = DateTime.now().toUtc().subtract(const Duration(days: 7));
    _deltas.removeWhere(
      (CorrectionDelta delta) => delta.recordedAt.isBefore(cutoff),
    );
  }
}

/// Deterministic fake [VadEngine] passing non-empty PCM through unchanged.
class DemoVadEngine implements VadEngine {
  @override
  Future<void> load(String modelPath) async {}

  @override
  Future<Int16List> trimSilence(
    Int16List pcm, {
    int sampleRateHz = 16000,
  }) async =>
      pcm;

  @override
  Future<void> dispose() async {}
}

/// Deterministic fake [SttEngine] emitting the currently queued scenario's
/// transcript.
class DemoSttEngine implements SttEngine {
  DemoSttEngine({required this.activeScenario});

  /// Returns the scenario to transcribe on the next call.
  final DemoSampleUtterance Function() activeScenario;

  @override
  Future<void> load(String modelPath, {VoiceRuntimeConfig? config}) async {}

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    final scenario = activeScenario();
    return SttTranscription(
      text: scenario.transcript,
      language: forcedLanguage ?? 'tr',
      averageConfidence: 0.94,
      duration: Duration(milliseconds: (pcm.length * 1000) ~/ sampleRateHz),
    );
  }

  @override
  Future<void> dispose() async {}
}

/// Deterministic fake [LlmEngine] returning the active scenario's simulated
/// structured JSON payload.
class DemoLlmEngine implements LlmEngine {
  DemoLlmEngine({required this.activeScenario});

  /// Returns the scenario providing the simulated LLM output.
  final DemoSampleUtterance Function() activeScenario;

  bool _isLoaded = false;

  /// Count of Tier-2 LLM invocations (used by tests to verify Tier-1 bypass).
  int generateCalls = 0;

  @override
  bool get isLoaded => _isLoaded;

  @override
  Future<void> load(
    ModelBundlePaths paths,
    VoiceRuntimeConfig config,
  ) async {
    _isLoaded = true;
  }

  @override
  Future<void> preWarm() async {}

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    generateCalls++;
    final payload = activeScenario().simulatedLlmResponse ??
        const <String, Object?>{
          'tool': AirlineToolNames.rejectAction,
          'args': <String, Object?>{},
        };
    return LlmGenerationResult(
      text: jsonEncode(payload),
      duration: const Duration(milliseconds: 12),
      tokensGenerated: 16,
    );
  }

  @override
  Future<void> unload() async {
    _isLoaded = false;
  }

  @override
  Future<void> dispose() async {
    _isLoaded = false;
  }
}

/// Fake [AudioInputAdapter] generating a 1-second 16 kHz PCM buffer on stop so
/// [PushToTalkButton] works cleanly on any platform without mic permissions.
class DemoAudioInputAdapter implements AudioInputAdapter {
  final StreamController<AudioCaptureEvent> _controller =
      StreamController<AudioCaptureEvent>.broadcast();

  @override
  Stream<AudioCaptureEvent>? get captureEvents => _controller.stream;

  @override
  Future<void> startCapture() async {}

  @override
  Future<Int16List> stopCapture() async => Int16List(16000);

  @override
  Future<void> abortCapture() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

/// Bundle holding the wired demo SDK session and inspectable adapters.
class AirlineDemoSession {
  /// Creates an [AirlineDemoSession].
  AirlineDemoSession({
    required this.controller,
    required this.telemetryStore,
    required this.validator,
    required this.llmEngine,
    required this.scenarios,
    required this.setSelectedScenario,
    required this.selectedScenario,
  });

  /// Flutter controller bridged to the SDK.
  final VoiceAssistantController controller;

  /// In-memory telemetry store capturing redacted correction deltas.
  final InMemoryTelemetryStore telemetryStore;

  /// Host-side airline action validator (seat/location + quantity `> 20`).
  final AirlineActionValidator validator;

  /// Fake Tier-2 LLM engine (tracks call count).
  final DemoLlmEngine llmEngine;

  /// Available sample utterances.
  final List<DemoSampleUtterance> scenarios;

  /// Selects the next scenario returned by the fake STT/LLM engines.
  final void Function(DemoSampleUtterance scenario) setSelectedScenario;

  /// Reads the currently selected scenario.
  final DemoSampleUtterance Function() selectedScenario;

  /// Disposes the underlying controller and SDK.
  void dispose() => controller.dispose();
}

/// Creates a fully wired offline [AirlineDemoSession] using fake engines and
/// real airline domain logic (schemas, `TurkishSuffixStemmer` SKU resolver,
/// seat/location + quantity validator, and `ManifestPiiRedactor`).
AirlineDemoSession createAirlineDemoSession({
  List<DemoSampleUtterance>? scenarios,
  Iterable<String> manifestPassengers = const <String>[
    'Ahmet Yılmaz',
    'Ayşe Demir',
    'John Smith',
  ],
  double skuHighConfidenceThreshold = 0.8,
}) {
  final availableScenarios = scenarios ?? defaultDemoScenarios;
  var currentScenario = availableScenarios.first;

  final telemetryStore = InMemoryTelemetryStore();
  final validator = AirlineActionValidator();
  final redactor = ManifestPiiRedactor(
    passengerNames: manifestPassengers,
    knownPnrs: const <String>['AB12CD'],
  );
  final llmEngine = DemoLlmEngine(activeScenario: () => currentScenario);

  final sdk = VoiceAssistantSdk(
    modelProvider: const FileSystemModelProvider(
      paths: ModelBundlePaths(
        sttModelPath: 'demo://whisper-base-int8.bin',
        llmModelPath: 'demo://qwen3-0.6b-q4_k_m.gguf',
        vadModelPath: 'demo://silero-vad.onnx',
      ),
    ),
    actionRegistry: createAirlineActionRegistry(),
    entityResolver: createCateringEntityResolver(
      highConfidenceThreshold: skuHighConfidenceThreshold,
    ),
    piiRedactor: redactor,
    telemetryStore: telemetryStore,
    audioInputAdapter: DemoAudioInputAdapter(),
    vadEngine: DemoVadEngine(),
    sttEngine: DemoSttEngine(activeScenario: () => currentScenario),
    llmEngine: llmEngine,
    actionValidator: validator.call,
    // Virtual paths are used for fake demo engines until T14b wires native FFI.
    validateModelFiles: false,
  );

  final controller = VoiceAssistantController(
    sdk: sdk,
    ownsSdk: true,
    observeMemoryPressure: false,
  );

  return AirlineDemoSession(
    controller: controller,
    telemetryStore: telemetryStore,
    validator: validator,
    llmEngine: llmEngine,
    scenarios: availableScenarios,
    setSelectedScenario: (DemoSampleUtterance scenario) {
      currentScenario = scenario;
    },
    selectedScenario: () => currentScenario,
  );
}
