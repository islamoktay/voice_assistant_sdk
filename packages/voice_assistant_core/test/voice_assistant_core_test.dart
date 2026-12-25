import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class _FakeAudioInputAdapter implements AudioInputAdapter {
  bool started = false;
  bool stopped = false;
  bool aborted = false;
  bool disposed = false;
  Int16List nextSamples = Int16List(8000); // 500 ms at 16 kHz
  final StreamController<AudioCaptureEvent> _captureController =
      StreamController<AudioCaptureEvent>.broadcast();

  void emitCaptureEvent(AudioCaptureEvent event) {
    _captureController.add(event);
  }

  @override
  Stream<AudioCaptureEvent> get captureEvents => _captureController.stream;

  @override
  Future<void> startCapture() async {
    started = true;
  }

  @override
  Future<Int16List> stopCapture() async {
    stopped = true;
    return nextSamples;
  }

  @override
  Future<void> abortCapture() async {
    aborted = true;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _captureController.close();
  }
}

class _FakeVadEngine implements VadEngine {
  bool loaded = false;
  bool disposed = false;
  int trimCalls = 0;
  Int16List Function(Int16List pcm)? onTrim;

  @override
  Future<void> load(String modelPath) async {
    loaded = true;
  }

  @override
  Future<Int16List> trimSilence(
    Int16List pcm, {
    int sampleRateHz = 16000,
  }) async {
    trimCalls++;
    final callback = onTrim;
    if (callback != null) {
      return callback(pcm);
    }
    return pcm;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeSttEngine implements SttEngine {
  bool loaded = false;
  bool disposed = false;
  int transcribeCalls = 0;
  String? lastForcedLanguage;
  Future<SttTranscription> Function(Int16List pcm)? onTranscribe;

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {
    loaded = true;
  }

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    transcribeCalls++;
    lastForcedLanguage = forcedLanguage;
    final callback = onTranscribe;
    if (callback != null) {
      return callback(pcm);
    }
    return const SttTranscription(
      text: 'hello',
      duration: Duration(milliseconds: 50),
    );
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeLlmEngine implements LlmEngine {
  bool _loaded = false;
  bool disposed = false;
  int loadCalls = 0;
  int preWarmCalls = 0;
  int generateCalls = 0;
  int unloadCalls = 0;
  LlmGenerationRequest? lastRequest;
  Future<LlmGenerationResult> Function(LlmGenerationRequest request)?
      onGenerate;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    loadCalls++;
    _loaded = true;
  }

  @override
  Future<void> preWarm() async {
    preWarmCalls++;
  }

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    generateCalls++;
    lastRequest = request;
    final callback = onGenerate;
    if (callback != null) {
      return callback(request);
    }
    return const LlmGenerationResult(
      text: '{"tool":"reject_action","args":{}}',
      duration: Duration(milliseconds: 80),
      tokensGenerated: 8,
    );
  }

  @override
  Future<void> unload() async {
    unloadCalls++;
    _loaded = false;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _loaded = false;
  }
}

class _RecordingTelemetryStore implements TelemetryStore {
  final List<CorrectionDelta> deltas = <CorrectionDelta>[];
  final List<String> syncedIds = <String>[];

  @override
  Future<void> recordDelta(CorrectionDelta delta) async {
    deltas.add(delta);
  }

  @override
  Future<List<CorrectionDelta>> pendingDeltas() async =>
      List<CorrectionDelta>.unmodifiable(deltas);

  @override
  Future<void> markSynced(List<String> deltaIds) async {
    syncedIds.addAll(deltaIds);
    final ids = deltaIds.toSet();
    deltas.removeWhere((CorrectionDelta delta) => ids.contains(delta.id));
  }

  @override
  Future<void> purgeExpired() async {}
}

class _TestPiiRedactor implements PiiRedactor {
  const _TestPiiRedactor();

  static final RegExp _pnrPattern = RegExp(r'\b[A-Z0-9]{6}\b');
  static final RegExp _nameWithSuffixPattern = RegExp(
    r"([A-ZÇĞİÖŞÜ][a-zçğıöşü]+(?:\s+[A-ZÇĞİÖŞÜ][a-zçğıöşü]+)+)(['’][a-zçğıöşü]+)?",
  );

  @override
  String redact(String transcript) {
    var out = transcript.replaceAll(_pnrPattern, '[REF_REDACTED]');
    out = out.replaceAllMapped(_nameWithSuffixPattern, (match) {
      final suffix = match.group(2) ?? '';
      return '[NAME_REDACTED]$suffix';
    });
    return out;
  }
}

Future<void> _flushMicrotasks() async {
  await Future<void>.delayed(Duration.zero);
}

void main() {
  const defaultPaths = ModelBundlePaths(
    sttModelPath: '/models/whisper_base_int8.onnx',
    llmModelPath: '/models/qwen3_0_6b_q4_k_m.gguf',
    vadModelPath: '/models/silero_vad.onnx',
  );

  ActionSchema createOrderSchema() => const ActionSchema(
        name: 'create_order',
        description: 'Create an item order for one or more positions.',
        parametersSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'target': <String, Object?>{
              'type': 'string',
              'pattern': r'^[0-9]+[A-F]$',
            },
            'items': <String, Object?>{
              'type': 'array',
              'minItems': 1,
              'items': <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'item_name': <String, Object?>{'type': 'string'},
                  'quantity': <String, Object?>{
                    'type': 'integer',
                    'minimum': 1,
                  },
                },
                'required': <String>['item_name', 'quantity'],
                'additionalProperties': false,
              },
            },
          },
          'required': <String>['target', 'items'],
          'additionalProperties': false,
        },
        entityFields: <String>['items[].item_name'],
      );

  ActionSchema adjustItemSchema() => const ActionSchema(
        name: 'adjust_item',
        description: 'Adjust count for a single catalog item.',
        parametersSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'item_name': <String, Object?>{'type': 'string'},
            'delta': <String, Object?>{'type': 'integer', 'minimum': 1},
            'mode': <String, Object?>{
              'type': 'string',
              'enum': <String>['add', 'remove'],
            },
          },
          'required': <String>['item_name', 'delta'],
          'additionalProperties': false,
        },
        entityFields: <String>['item_name'],
      );

  ActionSchema openScreenSchema() => const ActionSchema(
        name: 'open_screen',
        description: 'Navigate to a screen.',
        parametersSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'screen': <String, Object?>{'type': 'string'},
          },
          'required': <String>['screen'],
        },
        fastPathPatterns: <String>[
          r'^open (?<screen>\w+)$',
          'inventory screen',
        ],
      );

  group('VoiceRuntimeConfig', () {
    test('provides expected defaults', () {
      final config = VoiceRuntimeConfig();
      expect(config.cpuThreads, equals(4));
      expect(config.idleUnloadAfter, equals(const Duration(minutes: 3)));
      expect(config.maxUtteranceDuration, equals(const Duration(seconds: 15)));
      expect(
        config.minUtteranceDuration,
        equals(const Duration(milliseconds: 300)),
      );
      expect(config.inferenceTimeout, equals(const Duration(seconds: 8)));
      expect(config.maxContextTokens, equals(1024));
      expect(config.disableThinkingMode, isTrue);
      expect(config.forcedLanguage, isNull);
      expect(config.sttInitialPrompt, isNull);
      expect(config.useGpu, isFalse);
      expect(
        VoiceRuntimeConfig.defaults.inferenceTimeout,
        equals(const Duration(seconds: 8)),
      );
      expect(VoiceRuntimeConfig.defaults.forcedLanguage, isNull);
      expect(VoiceRuntimeConfig.defaults.sttInitialPrompt, isNull);
      expect(VoiceRuntimeConfig.defaults.useGpu, isFalse);
    });

    test('accepts forcedLanguage, sttInitialPrompt, and useGpu overrides', () {
      final config = VoiceRuntimeConfig(
        forcedLanguage: 'tr',
        sttInitialPrompt: 'water, coffee, tea',
        useGpu: true,
      );
      expect(config.forcedLanguage, equals('tr'));
      expect(config.sttInitialPrompt, equals('water, coffee, tea'));
      expect(config.useGpu, isTrue);
    });

    test('enforces duration assertions', () {
      expect(
        () => VoiceRuntimeConfig(
          minUtteranceDuration: const Duration(seconds: 5),
          maxUtteranceDuration: const Duration(seconds: 5),
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => VoiceRuntimeConfig(
          minUtteranceDuration: const Duration(seconds: 10),
          maxUtteranceDuration: const Duration(seconds: 5),
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => VoiceRuntimeConfig(idleUnloadAfter: Duration.zero),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => VoiceRuntimeConfig(inferenceTimeout: Duration.zero),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('InMemoryActionRegistry', () {
    test('combines global and screen-scoped actions', () {
      final registry = InMemoryActionRegistry()
        ..registerGlobalActions(const <ActionSchema>[
          ActionSchema(
            name: 'navigate',
            description: 'Navigate to a screen',
            parametersSchema: <String, Object?>{'type': 'object'},
          ),
        ])
        ..registerScreenActions('orders', const <ActionSchema>[
          ActionSchema(
            name: 'create_order',
            description: 'Create an order',
            parametersSchema: <String, Object?>{'type': 'object'},
          ),
        ]);

      expect(
        registry.actionsForScreen('orders').map((a) => a.name).toList(),
        equals(<String>['navigate', 'create_order']),
      );
      expect(
        registry.actionsForScreen('stock').map((a) => a.name).toList(),
        equals(<String>['navigate']),
      );
    });
  });

  group('FileSystemModelProvider', () {
    test('returns configured bundle paths', () async {
      const provider = FileSystemModelProvider(paths: defaultPaths);
      final resolved = await provider.resolvePaths();
      expect(resolved.sttModelPath, equals(defaultPaths.sttModelPath));
      expect(resolved.llmModelPath, equals(defaultPaths.llmModelPath));
      expect(resolved.vadModelPath, equals(defaultPaths.vadModelPath));
    });
  });

  group('VoiceAssistantSdk lifecycle & validation', () {
    late _FakeAudioInputAdapter audio;
    late VoiceAssistantSdk sdk;

    setUp(() {
      audio = _FakeAudioInputAdapter();
      sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        audioInputAdapter: audio,
        validateModelFiles: false,
      );
    });

    tearDown(() async {
      await sdk.dispose();
    });

    test('transitions lifecycle states cleanly', () async {
      final states = <VoiceSessionState>[];
      final sub = sdk.events.listen((event) {
        if (event is VoiceStateChanged) {
          states.add(event.state);
        }
      });

      expect(sdk.state, equals(VoiceSessionState.uninitialized));

      await sdk.initialize();
      expect(sdk.state, equals(VoiceSessionState.ready));
      expect(sdk.resolvedModels, isNotNull);

      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));
      expect(sdk.activeContext?.screenId, equals('orders'));

      await sdk.startPtt();
      expect(sdk.state, equals(VoiceSessionState.listening));
      expect(audio.started, isTrue);

      await sdk.stopPtt();
      expect(audio.stopped, isTrue);
      expect(sdk.state, equals(VoiceSessionState.ready));

      await sdk.dispose();
      expect(audio.disposed, isTrue);
      expect(sdk.state, equals(VoiceSessionState.disposed));

      await sub.cancel();
      expect(
        states,
        equals(<VoiceSessionState>[
          VoiceSessionState.ready,
          VoiceSessionState.listening,
          VoiceSessionState.processing,
          VoiceSessionState.ready,
          VoiceSessionState.disposed,
        ]),
      );
    });

    test('rejects utterances shorter than minUtteranceDuration', () async {
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      // 1600 samples at 16 kHz = 100 ms (< 300 ms default minimum).
      await sdk.feedPcm(Int16List(1600));
      await _flushMicrotasks();
      await sub.cancel();

      final rejection = events.whereType<VoiceRejected>().single;
      expect(rejection.reason, equals(VoiceRejectionReason.utteranceTooShort));
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('throws when calling startPtt before initialize', () async {
      await expectLater(sdk.startPtt(), throwsStateError);
    });

    test('stopPtt before startPtt is a safe no-op', () async {
      await sdk.initialize();
      await sdk.stopPtt();
      expect(audio.stopped, isFalse);
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('validates model file existence and non-zero size', () async {
      final tempDir = await Directory.systemTemp.createTemp('voice_sdk_t05_');
      addTearDown(() => tempDir.delete(recursive: true));

      final missingSdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: '${tempDir.path}/missing_stt.onnx',
            llmModelPath: '${tempDir.path}/missing_llm.gguf',
          ),
        ),
        actionRegistry: InMemoryActionRegistry(),
      );
      await expectLater(
        missingSdk.initialize(),
        throwsA(isA<FileSystemException>()),
      );
      expect(missingSdk.state, equals(VoiceSessionState.error));
      await missingSdk.dispose();

      final sttFile = File('${tempDir.path}/stt.onnx')
        ..writeAsBytesSync(<int>[]);
      final llmFile = File('${tempDir.path}/llm.gguf')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final emptySdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: sttFile.path,
            llmModelPath: llmFile.path,
          ),
        ),
        actionRegistry: InMemoryActionRegistry(),
      );
      await expectLater(
        emptySdk.initialize(),
        throwsA(isA<FileSystemException>()),
      );
      expect(emptySdk.state, equals(VoiceSessionState.error));
      await emptySdk.dispose();

      sttFile.writeAsBytesSync(<int>[4, 5, 6]);
      final validSdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: sttFile.path,
            llmModelPath: llmFile.path,
          ),
        ),
        actionRegistry: InMemoryActionRegistry(),
      );
      await validSdk.initialize();
      expect(validSdk.state, equals(VoiceSessionState.ready));
      await validSdk.dispose();
    });

    test('supports custom modelFileValidator hook', () async {
      ModelBundlePaths? validated;
      final customSdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        modelFileValidator: (paths) {
          validated = paths;
        },
      );
      await customSdk.initialize();
      expect(validated, same(defaultPaths));
      await customSdk.dispose();
    });
  });

  group('VoiceAssistantSdk 3-stage pipeline', () {
    late _FakeAudioInputAdapter audio;
    late _FakeVadEngine vad;
    late _FakeSttEngine stt;
    late _FakeLlmEngine llm;
    late InMemoryActionRegistry registry;
    late FuzzyCatalogEntityResolver resolver;

    setUp(() {
      audio = _FakeAudioInputAdapter();
      vad = _FakeVadEngine();
      stt = _FakeSttEngine();
      llm = _FakeLlmEngine();
      registry = InMemoryActionRegistry()
        ..registerGlobalActions(<ActionSchema>[openScreenSchema()])
        ..registerScreenActions(
          'orders',
          <ActionSchema>[createOrderSchema(), adjustItemSchema()],
        );
      resolver = FuzzyCatalogEntityResolver(
        normalizers: const <TextNormalizer>[TurkishSuffixStemmer()],
        entries: const <CatalogEntry>[
          CatalogEntry(
            id: 'ITEM_WATER',
            displayLabel: 'Water',
            aliases: <String>['su', 'mineral water'],
            field: 'item_name',
          ),
          CatalogEntry(
            id: 'ITEM_COFFEE',
            displayLabel: 'Coffee',
            aliases: <String>['kahve'],
            field: 'item_name',
          ),
          CatalogEntry(
            id: 'ITEM_TEA',
            displayLabel: 'Tea',
            aliases: <String>['çay'],
            field: 'item_name',
          ),
          CatalogEntry(
            id: 'ITEM_JUICE',
            displayLabel: 'Orange Juice',
            aliases: <String>['portakal suyu'],
            field: 'item_name',
          ),
        ],
      );
    });

    VoiceAssistantSdk buildSdk({
      VoiceRuntimeConfig? config,
      ActionValidator? actionValidator,
      EntityResolver? entityResolver,
      TelemetryStore telemetryStore = const NoOpTelemetryStore(),
      PiiRedactor piiRedactor = const NoOpPiiRedactor(),
    }) =>
        VoiceAssistantSdk(
          modelProvider: const FileSystemModelProvider(paths: defaultPaths),
          actionRegistry: registry,
          audioInputAdapter: audio,
          vadEngine: vad,
          sttEngine: stt,
          llmEngine: llm,
          entityResolver: entityResolver ?? resolver,
          actionValidator: actionValidator,
          telemetryStore: telemetryStore,
          piiRedactor: piiRedactor,
          config: config ?? VoiceRuntimeConfig.defaults,
          validateModelFiles: false,
        );

    test('forwards config.forcedLanguage to SttEngine.transcribe', () async {
      final defaultSdk = buildSdk();
      addTearDown(defaultSdk.dispose);
      await defaultSdk.initialize();

      stt.lastForcedLanguage = 'sentinel';
      await defaultSdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      expect(stt.lastForcedLanguage, isNull);

      final forcedSdk = buildSdk(
        config: VoiceRuntimeConfig(forcedLanguage: 'tr'),
      );
      addTearDown(forcedSdk.dispose);
      await forcedSdk.initialize();

      await forcedSdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      expect(stt.lastForcedLanguage, equals('tr'));
    });

    test('Tier-1 fast path bypasses LLM with zero LLM calls', () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'open settings',
            duration: Duration(milliseconds: 40),
          );

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      expect(llm.loadCalls, equals(0));
      expect(llm.generateCalls, equals(0));
      final draft = events.whereType<VoiceActionDraft>().single;
      expect(draft.tool, equals('open_screen'));
      expect(draft.args, equals(<String, Object?>{'screen': 'settings'}));
      expect(draft.rawTranscript, equals('open settings'));
      expect(draft.latency, greaterThanOrEqualTo(Duration.zero));
    });

    test('falls back to global actions when activeContext is null', () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();

      // No setActiveContext call -> Tier-1 uses global actions.
      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'open summary',
            duration: Duration(milliseconds: 30),
          );

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      final draft = events.whereType<VoiceActionDraft>().single;
      expect(draft.tool, equals('open_screen'));
      expect(draft.args, equals(<String, Object?>{'screen': 'summary'}));
      expect(llm.generateCalls, equals(0));

      // Tier-2 with null activeContext still builds grammar over global actions.
      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'please switch over to the dashboard',
            duration: Duration(milliseconds: 30),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text: '{"tool":"open_screen","args":{"screen":"dashboard"}}',
            duration: Duration(milliseconds: 50),
            tokensGenerated: 10,
          );

      final tier2Events = <VoiceEvent>[];
      final sub2 = sdk.events.listen(tier2Events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub2.cancel();

      expect(llm.generateCalls, equals(1));
      final tier2Draft = tier2Events.whereType<VoiceActionDraft>().single;
      expect(tier2Draft.tool, equals('open_screen'));
      expect(tier2Draft.args, equals(<String, Object?>{'screen': 'dashboard'}));
    });

    test(
        'Tier-2 LLM lazy-loads, disables thinking, passes GBNF, resolves nested entities',
        () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(
        const ScreenContext(
          screenId: 'orders',
          contextParams: <String, Object?>{'zone': 'A'},
        ),
      );

      expect(llm.isLoaded, isFalse);

      stt.onTranscribe = (_) async => const SttTranscription(
            text: '14A için 2 kahveler ve 1 su',
            duration: Duration(milliseconds: 45),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text:
                '{"tool":"create_order","args":{"target":"14A","items":[{"item_name":"kahveler","quantity":2},{"item_name":"su","quantity":1}]}}',
            duration: Duration(milliseconds: 90),
            tokensGenerated: 24,
          );

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      expect(llm.loadCalls, equals(1));
      expect(llm.isLoaded, isTrue);
      expect(llm.lastRequest?.prompt, contains('<think>\n\n</think>\n'));
      expect(llm.lastRequest?.prompt, contains('Screen: orders (zone=A)'));
      expect(llm.lastRequest?.grammarGbnf, contains('root ::='));
      expect(llm.lastRequest?.grammarGbnf, contains('create-order'));
      expect(llm.lastRequest?.grammarGbnf, contains('reject-action'));

      final draft = events.whereType<VoiceActionDraft>().single;
      expect(draft.tool, equals('create_order'));
      expect(
        draft.args,
        equals(<String, Object?>{
          'target': '14A',
          'items': <Object?>[
            <String, Object?>{'item_name': 'ITEM_COFFEE', 'quantity': 2},
            <String, Object?>{'item_name': 'ITEM_WATER', 'quantity': 1},
          ],
        }),
      );
      expect(draft.warnings, isEmpty);
    });

    test('emits VoiceLowConfidence for ambiguous nested array entityField',
        () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      stt.onTranscribe = (_) async => const SttTranscription(
            text: '14A add mystery drink',
            duration: Duration(milliseconds: 40),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text:
                '{"tool":"create_order","args":{"target":"14A","items":[{"item_name":"watr beverage","quantity":1}]}}',
            duration: Duration(milliseconds: 70),
            tokensGenerated: 20,
          );

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      final lowConfidence = events.whereType<VoiceLowConfidence>().single;
      expect(lowConfidence.tool, equals('create_order'));
      expect(lowConfidence.field, equals('items[0].item_name'));
      expect(lowConfidence.candidates, isNotEmpty);
      expect(lowConfidence.candidates.length, lessThanOrEqualTo(3));
      expect(events.whereType<VoiceActionDraft>(), isEmpty);
    });

    test('routes reject_action to VoiceRejected(outOfDomain)', () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'what is the weather outside',
            duration: Duration(milliseconds: 30),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text: '{"tool":"reject_action","args":{}}',
            duration: Duration(milliseconds: 50),
            tokensGenerated: 8,
          );

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      final rejection = events.whereType<VoiceRejected>().single;
      expect(rejection.reason, equals(VoiceRejectionReason.outOfDomain));
      expect(rejection.rawTranscript, equals('what is the weather outside'));
    });

    test('supports host validator allow, allow-with-warnings, and reject',
        () async {
      ActionValidationResult nextResult = const ActionValidationResult.allow();
      final sdk = buildSdk(
        actionValidator: ({
          required tool,
          required args,
          required rawTranscript,
          context,
        }) =>
            nextResult,
      );
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'add 25 coffee',
            duration: Duration(milliseconds: 30),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text:
                '{"tool":"adjust_item","args":{"item_name":"coffee","delta":25}}',
            duration: Duration(milliseconds: 60),
            tokensGenerated: 14,
          );

      // Allow with no warnings
      var events = <VoiceEvent>[];
      var sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();
      expect(events.whereType<VoiceActionDraft>().single.warnings, isEmpty);

      // Allow with warning
      nextResult = const ActionValidationResult.allow(
        warnings: <String>['High quantity (> 20) — double check.'],
      );
      events = <VoiceEvent>[];
      sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();
      expect(
        events.whereType<VoiceActionDraft>().single.warnings,
        equals(<String>['High quantity (> 20) — double check.']),
      );

      // Reject
      nextResult = const ActionValidationResult.reject(
        reason: VoiceRejectionReason.outOfDomain,
        message: 'Target position out of valid range.',
      );
      events = <VoiceEvent>[];
      sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();
      final rejection = events.whereType<VoiceRejected>().single;
      expect(rejection.reason, equals(VoiceRejectionReason.outOfDomain));
      expect(rejection.message, equals('Target position out of valid range.'));
      expect(events.whereType<VoiceActionDraft>(), isEmpty);
    });

    test('handles all-silence PCM returned by VAD without invoking STT',
        () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();

      vad.onTrim = (_) => Int16List(0);

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      expect(vad.trimCalls, equals(1));
      expect(stt.transcribeCalls, equals(0));
      expect(llm.generateCalls, equals(0));
      final rejection = events.whereType<VoiceRejected>().single;
      expect(rejection.reason, equals(VoiceRejectionReason.unrecognized));
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('handles audio interruption and max-duration auto-stop events',
        () async {
      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      await sdk.startPtt();
      audio.emitCaptureEvent(
        const AudioCaptureInterrupted(message: 'Incoming call'),
      );
      await _flushMicrotasks();

      expect(audio.aborted, isTrue);
      expect(sdk.state, equals(VoiceSessionState.ready));
      final interruption = events.whereType<VoiceRejected>().single;
      expect(
          interruption.reason, equals(VoiceRejectionReason.audioInterrupted));
      expect(interruption.message, equals('Incoming call'));

      // Max-duration auto-stop with direct samples
      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'open settings',
            duration: Duration(milliseconds: 20),
          );
      await sdk.startPtt();
      audio.emitCaptureEvent(
        AudioCaptureMaxDuration(samples: Int16List(8000)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();

      final draft = events.whereType<VoiceActionDraft>().single;
      expect(draft.tool, equals('open_screen'));
      expect(sdk.state, equals(VoiceSessionState.ready));
    });
  });

  group('VoiceAssistantSdk concurrency, watchdog & memory', () {
    late _FakeAudioInputAdapter audio;
    late _FakeSttEngine stt;
    late _FakeLlmEngine llm;
    late InMemoryActionRegistry registry;

    setUp(() {
      audio = _FakeAudioInputAdapter();
      stt = _FakeSttEngine();
      llm = _FakeLlmEngine();
      registry = InMemoryActionRegistry()
        ..registerScreenActions('orders', const <ActionSchema>[
          ActionSchema(
            name: 'ping',
            description: 'Simple ping action.',
            parametersSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'count': <String, Object?>{'type': 'integer', 'minimum': 1},
              },
              'required': <String>['count'],
              'additionalProperties': false,
            },
          ),
        ]);
    });

    VoiceAssistantSdk buildSdk({VoiceRuntimeConfig? config}) =>
        VoiceAssistantSdk(
          modelProvider: const FileSystemModelProvider(paths: defaultPaths),
          actionRegistry: registry,
          audioInputAdapter: audio,
          sttEngine: stt,
          llmEngine: llm,
          config: config ?? VoiceRuntimeConfig.defaults,
          validateModelFiles: false,
        );

    test('guards startPtt while processing', () async {
      final completer = Completer<SttTranscription>();
      stt.onTranscribe = (_) => completer.future;

      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();

      final feedFuture = sdk.feedPcm(Int16List(8000));
      expect(sdk.state, equals(VoiceSessionState.processing));
      await expectLater(sdk.startPtt(), throwsStateError);

      completer.complete(
        const SttTranscription(text: '', duration: Duration.zero),
      );
      await feedFuture;
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('drops stale result when setActiveContext runs mid-inference',
        () async {
      final llmCompleter = Completer<LlmGenerationResult>();
      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'send ping',
            duration: Duration(milliseconds: 20),
          );
      llm.onGenerate = (_) => llmCompleter.future;

      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      final feedFuture = sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      expect(sdk.state, equals(VoiceSessionState.processing));

      sdk.setActiveContext(const ScreenContext(screenId: 'other_screen'));
      llmCompleter.complete(
        const LlmGenerationResult(
          text: '{"tool":"ping","args":{"count":1}}',
          duration: Duration(milliseconds: 50),
          tokensGenerated: 6,
        ),
      );
      await feedFuture;
      await _flushMicrotasks();
      await sub.cancel();

      expect(events.whereType<VoiceActionDraft>(), isEmpty);
      expect(events.whereType<VoiceRejected>(), isEmpty);
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('handles dispose mid-inference safely', () async {
      final llmCompleter = Completer<LlmGenerationResult>();
      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'send ping',
            duration: Duration(milliseconds: 20),
          );
      llm.onGenerate = (_) => llmCompleter.future;

      final sdk = buildSdk();
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      final feedFuture = sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();

      await sdk.dispose();
      llmCompleter.complete(
        const LlmGenerationResult(
          text: '{"tool":"ping","args":{"count":1}}',
          duration: Duration(milliseconds: 50),
          tokensGenerated: 6,
        ),
      );
      await feedFuture;
      await sub.cancel();

      expect(sdk.state, equals(VoiceSessionState.disposed));
      expect(llm.disposed, isTrue);
      expect(events.whereType<VoiceActionDraft>(), isEmpty);
    });

    test('enforces inferenceTimeout and recovers to ready', () async {
      final neverComplete = Completer<SttTranscription>();
      stt.onTranscribe = (_) => neverComplete.future;

      final sdk = buildSdk(
        config: VoiceRuntimeConfig(
          inferenceTimeout: const Duration(milliseconds: 60),
        ),
      );
      addTearDown(sdk.dispose);
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      await sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sub.cancel();

      expect(sdk.state, equals(VoiceSessionState.ready));
      final rejection = events.whereType<VoiceRejected>().single;
      expect(rejection.reason, equals(VoiceRejectionReason.unrecognized));
      expect(rejection.message, contains('timed out'));

      // Completing late must not throw or emit stale events.
      neverComplete.complete(
        const SttTranscription(text: 'late', duration: Duration.zero),
      );
      await _flushMicrotasks();
    });

    test('preWarms on startPtt and unloads LLM after idleUnloadAfter',
        () async {
      final sdk = buildSdk(
        config: VoiceRuntimeConfig(
          idleUnloadAfter: const Duration(milliseconds: 80),
        ),
      );
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'send ping',
            duration: Duration(milliseconds: 10),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text: '{"tool":"ping","args":{"count":1}}',
            duration: Duration(milliseconds: 10),
            tokensGenerated: 5,
          );

      // Lazy-load LLM via Tier-2 inference.
      await sdk.feedPcm(Int16List(8000));
      expect(llm.isLoaded, isTrue);

      // startPtt triggers preWarm and resets idle unload timer.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await sdk.startPtt();
      expect(llm.preWarmCalls, equals(1));
      expect(llm.unloadCalls, equals(0));
      await sdk.stopPtt();

      // Wait for idle unload watchdog to fire.
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(llm.unloadCalls, equals(1));
      expect(llm.isLoaded, isFalse);
    });

    test('handleMemoryPressure unloads immediately only when idle', () async {
      final completer = Completer<LlmGenerationResult>();
      stt.onTranscribe = (_) async => const SttTranscription(
            text: 'send ping',
            duration: Duration(milliseconds: 10),
          );
      llm.onGenerate = (_) async => const LlmGenerationResult(
            text: '{"tool":"ping","args":{"count":1}}',
            duration: Duration(milliseconds: 10),
            tokensGenerated: 5,
          );

      final sdk = buildSdk();
      addTearDown(sdk.dispose);
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));

      await sdk.feedPcm(Int16List(8000));
      expect(llm.isLoaded, isTrue);

      // Idle -> unloads immediately.
      await sdk.handleMemoryPressure();
      expect(llm.isLoaded, isFalse);
      expect(llm.unloadCalls, equals(1));

      // Reload, then simulate processing -> must not unload mid-inference.
      llm.onGenerate = (_) => completer.future;
      final inFlight = sdk.feedPcm(Int16List(8000));
      await _flushMicrotasks();
      await sdk.handleMemoryPressure();
      expect(llm.unloadCalls, equals(1));

      completer.complete(
        const LlmGenerationResult(
          text: '{"tool":"ping","args":{"count":2}}',
          duration: Duration(milliseconds: 10),
          tokensGenerated: 5,
        ),
      );
      await inFlight;
      expect(llm.isLoaded, isTrue);
    });
  });

  group('VoiceAssistantSdk strict LLM JSON validation', () {
    late _FakeSttEngine stt;
    late _FakeLlmEngine llm;
    late VoiceAssistantSdk sdk;

    setUp(() async {
      stt = _FakeSttEngine()
        ..onTranscribe = (_) async => const SttTranscription(
              text: 'do something',
              duration: Duration(milliseconds: 15),
            );
      llm = _FakeLlmEngine();
      final registry = InMemoryActionRegistry()
        ..registerScreenActions('orders', const <ActionSchema>[
          ActionSchema(
            name: 'update_qty',
            description: 'Update item count.',
            parametersSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'code': <String, Object?>{
                  'type': 'string',
                  'pattern': r'^[0-9]+[A-F]$',
                },
                'count': <String, Object?>{'type': 'integer', 'minimum': 1},
                'mode': <String, Object?>{
                  'type': 'string',
                  'enum': <String>['set', 'add'],
                },
                'flag': <String, Object?>{'type': 'boolean'},
              },
              'required': <String>['code', 'count'],
              'additionalProperties': false,
            },
          ),
        ]);

      sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: registry,
        sttEngine: stt,
        llmEngine: llm,
        validateModelFiles: false,
      );
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));
    });

    tearDown(() async {
      await sdk.dispose();
    });

    final invalidOutputs = <String, (String, VoiceRejectionReason)>{
      'empty output': ('   ', VoiceRejectionReason.unrecognized),
      'malformed truncated JSON': (
        '{"tool":"update_qty","args":{"code":"14A"',
        VoiceRejectionReason.unrecognized,
      ),
      'thinking tag leakage': (
        '<think>let me decide</think>\n{"tool":"update_qty","args":{"code":"14A","count":2}}',
        VoiceRejectionReason.unrecognized,
      ),
      'unknown tool name': (
        '{"tool":"delete_everything","args":{}}',
        VoiceRejectionReason.outOfDomain,
      ),
      'missing required field': (
        '{"tool":"update_qty","args":{"code":"14A"}}',
        VoiceRejectionReason.unrecognized,
      ),
      'wrong JSON value type (string instead of int)': (
        '{"tool":"update_qty","args":{"code":"14A","count":"two"}}',
        VoiceRejectionReason.unrecognized,
      ),
      'wrong JSON value type (double instead of int)': (
        '{"tool":"update_qty","args":{"code":"14A","count":2.5}}',
        VoiceRejectionReason.unrecognized,
      ),
      'integer below minimum': (
        '{"tool":"update_qty","args":{"code":"14A","count":0}}',
        VoiceRejectionReason.unrecognized,
      ),
      'pattern mismatch': (
        '{"tool":"update_qty","args":{"code":"INVALID","count":1}}',
        VoiceRejectionReason.unrecognized,
      ),
      'enum mismatch': (
        '{"tool":"update_qty","args":{"code":"14A","count":1,"mode":"drop"}}',
        VoiceRejectionReason.unrecognized,
      ),
      'wrong boolean type': (
        '{"tool":"update_qty","args":{"code":"14A","count":1,"flag":"true"}}',
        VoiceRejectionReason.unrecognized,
      ),
      'unexpected extra property': (
        '{"tool":"update_qty","args":{"code":"14A","count":1,"extra":1}}',
        VoiceRejectionReason.unrecognized,
      ),
    };

    invalidOutputs.forEach((label, spec) {
      test('rejects $label', () async {
        llm.onGenerate = (_) async => LlmGenerationResult(
              text: spec.$1,
              duration: const Duration(milliseconds: 20),
              tokensGenerated: 8,
            );

        final events = <VoiceEvent>[];
        final sub = sdk.events.listen(events.add);
        await sdk.feedPcm(Int16List(8000));
        await _flushMicrotasks();
        await sub.cancel();

        final rejection = events.whereType<VoiceRejected>().single;
        expect(rejection.reason, equals(spec.$2));
        expect(events.whereType<VoiceActionDraft>(), isEmpty);
      });
    });
  });

  group('VoiceAssistantSdk telemetry & PII redaction', () {
    test('redacts adversarial Turkish names and codes before telemetry write',
        () async {
      final store = _RecordingTelemetryStore();
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        telemetryStore: store,
        piiRedactor: const _TestPiiRedactor(),
        validateModelFiles: false,
      );
      addTearDown(sdk.dispose);

      await sdk.recordConfirmedDelta(
        module: 'orders',
        rawTranscript: "Ahmet Yılmaz'a AB9XY2 kaydı için 2 su ekle",
        predictedAction: const <String, Object?>{'quantity': 1},
        actualAction: const <String, Object?>{'quantity': 2},
        deltaType: 'VALUE_CORRECTION',
      );

      expect(store.deltas, hasLength(1));
      final delta = store.deltas.single;
      expect(delta.id, isNotEmpty);
      expect(delta.redactedTranscript, isNot(contains('Ahmet Yılmaz')));
      expect(delta.redactedTranscript, isNot(contains('AB9XY2')));
      expect(delta.redactedTranscript, contains("[NAME_REDACTED]'a"));
      expect(delta.redactedTranscript, contains('[REF_REDACTED]'));
      expect(delta.recordedAt.isUtc, isTrue);
    });

    test('assigns unique ids and supports explicit id and markSynced',
        () async {
      final store = _RecordingTelemetryStore();
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        telemetryStore: store,
        validateModelFiles: false,
      );
      addTearDown(sdk.dispose);

      await sdk.recordConfirmedDelta(
        module: 'orders',
        rawTranscript: 'one water',
        predictedAction: const <String, Object?>{'quantity': 1},
        actualAction: const <String, Object?>{'quantity': 1},
        deltaType: 'ACCEPTED',
      );
      await sdk.recordConfirmedDelta(
        module: 'orders',
        rawTranscript: 'two waters',
        predictedAction: const <String, Object?>{'quantity': 1},
        actualAction: const <String, Object?>{'quantity': 2},
        deltaType: 'VALUE_CORRECTION',
      );
      await sdk.recordConfirmedDelta(
        id: 'explicit-id-42',
        module: 'orders',
        rawTranscript: 'three waters',
        predictedAction: const <String, Object?>{'quantity': 2},
        actualAction: const <String, Object?>{'quantity': 3},
        deltaType: 'VALUE_CORRECTION',
      );

      final ids = store.deltas.map((CorrectionDelta d) => d.id).toList();
      expect(ids.toSet(), hasLength(3));
      expect(ids.last, equals('explicit-id-42'));

      await store.markSynced(<String>[ids.first, 'explicit-id-42']);
      final remaining = await store.pendingDeltas();
      expect(remaining, hasLength(1));
      expect(remaining.single.id, equals(ids[1]));

      const noOp = NoOpTelemetryStore();
      await noOp.markSynced(<String>['any']);
      expect(await noOp.pendingDeltas(), isEmpty);
    });

    test('refreshCatalog updates FuzzyCatalogEntityResolver live', () async {
      final resolver = FuzzyCatalogEntityResolver(
        entries: const <CatalogEntry>[
          CatalogEntry(id: 'ITEM_OLD', displayLabel: 'Sparkling Water'),
        ],
      );
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        entityResolver: resolver,
        validateModelFiles: false,
      );
      addTearDown(sdk.dispose);

      final updated = sdk.refreshCatalog(const <CatalogEntry>[
        CatalogEntry(id: 'ITEM_NEW', displayLabel: 'Green Tea'),
      ]);
      expect(updated, isTrue);

      final newMatch = await resolver.resolve(
        field: 'item_name',
        rawValue: 'Green Tea',
      );
      expect(newMatch.isHighConfidence, isTrue);
      expect(newMatch.resolvedId, equals('ITEM_NEW'));

      final oldMatch = await resolver.resolve(
        field: 'item_name',
        rawValue: 'Sparkling Water',
      );
      expect(oldMatch.isHighConfidence, isFalse);

      final sdkWithoutResolver = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        validateModelFiles: false,
      );
      addTearDown(sdkWithoutResolver.dispose);
      expect(
        sdkWithoutResolver.refreshCatalog(const <CatalogEntry>[]),
        isFalse,
      );
    });
  });
}
