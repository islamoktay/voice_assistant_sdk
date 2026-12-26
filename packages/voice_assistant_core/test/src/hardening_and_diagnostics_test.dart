import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class _CancellableFakeStt implements SttEngine, CancellableEngine {
  _CancellableFakeStt({this.transcript = 'hello', this.delay});

  String transcript;
  Duration? delay;
  int cancelCount = 0;
  int loadCount = 0;

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {
    loadCount++;
  }

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    if (delay != null) {
      await Future<void>.delayed(delay!);
    }
    return SttTranscription(
      text: transcript,
      language: forcedLanguage ?? 'en',
      duration: const Duration(milliseconds: 5),
    );
  }

  @override
  void cancelActiveOperation() {
    cancelCount++;
  }

  @override
  Future<void> dispose() async {}
}

class _CancellableFakeLlm implements LlmEngine, CancellableEngine {
  _CancellableFakeLlm({required this.output});

  String output;
  bool loaded = false;
  int callCount = 0;
  int cancelCount = 0;
  int? lastMaxTokens;

  @override
  bool get isLoaded => loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    loaded = true;
  }

  @override
  Future<void> preWarm() async {}

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    callCount++;
    lastMaxTokens = request.maxTokens;
    return LlmGenerationResult(
      text: output,
      duration: const Duration(milliseconds: 10),
      tokensGenerated: 12,
    );
  }

  @override
  Future<void> unload() async {
    loaded = false;
  }

  @override
  void cancelActiveOperation() {
    cancelCount++;
  }

  @override
  Future<void> dispose() async {
    loaded = false;
  }
}

class _PurgeCountingTelemetryStore extends NoOpTelemetryStore {
  int purgeCalls = 0;

  @override
  Future<void> purgeExpired() async {
    purgeCalls++;
  }
}

class _MultiFieldResolver implements EntityResolver {
  @override
  Future<EntityResolutionResult> resolve({
    required String field,
    required String rawValue,
  }) async {
    if (rawValue == 'ambig_a') {
      return const EntityResolutionResult(
        resolvedId: 'A1',
        confidence: 0.5,
        candidates: <EntityCandidate>[
          EntityCandidate(id: 'A1', displayLabel: 'Option A1', confidence: 0.5),
          EntityCandidate(id: 'A2', displayLabel: 'Option A2', confidence: 0.4),
        ],
      );
    }
    if (rawValue == 'ambig_b') {
      return const EntityResolutionResult(
        resolvedId: 'B1',
        confidence: 0.5,
        candidates: <EntityCandidate>[
          EntityCandidate(id: 'B1', displayLabel: 'Option B1', confidence: 0.5),
        ],
      );
    }
    return EntityResolutionResult(
      resolvedId: rawValue.toUpperCase(),
      confidence: 0.95,
      candidates: <EntityCandidate>[
        EntityCandidate(
          id: rawValue.toUpperCase(),
          displayLabel: rawValue,
          confidence: 0.95,
        ),
      ],
    );
  }
}

class _LayeredSwitchModelProvider implements ModelProvider {
  _LayeredSwitchModelProvider({
    required this.initial,
    required this.reverted,
  });

  final ModelBundlePaths initial;
  final ModelBundlePaths reverted;
  bool useReverted = false;
  int resolveCalls = 0;

  @override
  Future<ModelBundlePaths> resolvePaths() async {
    resolveCalls++;
    return useReverted ? reverted : initial;
  }
}

class _FailingOnceStt implements SttEngine {
  final List<String> loadedPaths = <String>[];

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {
    loadedPaths.add(modelPath);
    if (modelPath.contains('bad')) {
      throw StateError('Simulated STT load failure');
    }
  }

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async =>
      const SttTranscription(
        text: 'ok',
        language: 'en',
        duration: Duration(milliseconds: 5),
      );

  @override
  Future<void> dispose() async {}
}

class _FailingOnceLlm implements LlmEngine {
  _FailingOnceLlm({required this.output});

  final String output;
  final List<String> loadedPaths = <String>[];
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    loadedPaths.add(paths.llmModelPath);
    if (paths.llmModelPath.contains('bad')) {
      throw StateError('Simulated LLM load failure');
    }
    _loaded = true;
  }

  @override
  Future<void> preWarm() async {}

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async =>
      LlmGenerationResult(
        text: output,
        duration: const Duration(milliseconds: 10),
        tokensGenerated: 8,
      );

  @override
  Future<void> unload() async {
    _loaded = false;
  }

  @override
  Future<void> dispose() async {
    _loaded = false;
  }
}

class _SimpleNameRedactor implements PiiRedactor {
  const _SimpleNameRedactor();

  @override
  String redact(String transcript) => transcript.replaceAll('Ahmet', '[NAME]');
}

class _InMemoryCaptureTelemetryStore extends NoOpTelemetryStore {
  final List<CorrectionDelta> deltas = <CorrectionDelta>[];

  @override
  Future<void> recordDelta(CorrectionDelta delta) async {
    deltas.add(delta);
  }
}

class _ThrowingLlm implements LlmEngine {
  bool _loaded = true;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    _loaded = true;
  }

  @override
  Future<void> preWarm() async {}

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    throw StateError('Simulated native context overflow');
  }

  @override
  Future<void> unload() async {
    _loaded = false;
  }

  @override
  Future<void> dispose() async {
    _loaded = false;
  }
}

void main() {
  test(
      'VoiceLogBuffer enforces ring cap, minLevel, and swallows handler errors',
      () {
    final buffer = VoiceLogBuffer(
      maxEntries: 2,
      minLevel: VoiceLogLevel.info,
    );
    emitVoiceLog(
      buffer.call,
      level: VoiceLogLevel.debug,
      component: 'Test',
      message: 'ignored',
    );
    emitVoiceLog(
      buffer.call,
      level: VoiceLogLevel.info,
      component: 'Test',
      message: 'first',
      fields: <String, Object?>{'k': 1},
    );
    emitVoiceLog(
      buffer.call,
      level: VoiceLogLevel.warning,
      component: 'Test',
      message: 'second',
    );
    emitVoiceLog(
      buffer.call,
      level: VoiceLogLevel.error,
      component: 'Test',
      message: 'third',
      error: StateError('boom'),
    );

    expect(buffer.entries, hasLength(2));
    expect(buffer.entries.first.message, 'second');
    expect(buffer.entries.last.message, 'third');
    expect(buffer.dump(header: 'diag'), contains('error=Bad state: boom'));

    // Throwing logger must never crash callers.
    expect(
      () => emitVoiceLog(
        (_) => throw StateError('handler bug'),
        level: VoiceLogLevel.error,
        component: 'Test',
        message: 'safe',
      ),
      returnsNormally,
    );
  });

  test(
      'SchemaGbnfCompiler supports number, integer maximum, and string lengths',
      () {
    const compiler = SchemaGbnfCompiler();
    final compiled = compiler.compile(
      'metrics',
      const <ActionSchema>[
        ActionSchema(
          name: 'set_metric',
          description: 'Set bounded metric.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'ratio': <String, Object?>{
                'type': 'number',
                'minimum': 0.0,
                'maximum': 1.0,
              },
              'count': <String, Object?>{
                'type': 'integer',
                'minimum': 1,
                'maximum': 10,
              },
              'note': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': 4,
              },
            },
            'required': <String>['ratio', 'count'],
          },
        ),
      ],
    );

    expect(compiled.gbnf, contains('num ::='));
    expect(compiled.gbnf, contains('pos-int ::='));
    expect(compiled.gbnf, contains('safe-char ::='));
    expect(compiled.systemPromptSchema, contains('num[0.0..1.0]'));
    expect(compiled.systemPromptSchema, contains('int[1..10]'));
    expect(compiled.systemPromptSchema, contains('str(min=1,max=4)'));
  });

  test('SDK coerces Tier-1 types and falls back to Tier-2 on invalid coercion',
      () async {
    final logs = VoiceLogBuffer();
    final stt = _CancellableFakeStt(transcript: 'qty 5 active true');
    final llm = _CancellableFakeLlm(
      output: '{"tool":"set_flag","args":{"qty":9,"active":false}}',
    );
    final registry = InMemoryActionRegistry()
      ..registerGlobalActions(const <ActionSchema>[
        ActionSchema(
          name: 'set_flag',
          description: 'Set qty and active.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'qty': <String, Object?>{'type': 'integer', 'minimum': 1},
              'active': <String, Object?>{'type': 'boolean'},
            },
            'required': <String>['qty', 'active'],
          },
          fastPathPatterns: <String>[
            r'^qty (?<qty>\S+) active (?<active>\S+)$',
          ],
        ),
      ]);

    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: registry,
      sttEngine: stt,
      llmEngine: llm,
      validateModelFiles: false,
      logger: logs.call,
      config: VoiceRuntimeConfig(maxOutputTokens: 77),
    );
    addTearDown(sdk.dispose);

    final events = <VoiceEvent>[];
    sdk.events.listen(events.add);
    await sdk.initialize();

    // Valid Tier-1 coercion bypasses LLM and emits VoiceStageTimings.
    await sdk.feedPcm(Int16List(8000));
    await Future<void>.delayed(Duration.zero);
    final draft1 = events.whereType<VoiceActionDraft>().last;
    expect(draft1.args['qty'], 5);
    expect(draft1.args['active'], isTrue);
    expect(draft1.stageTimings, isNotNull);
    expect(llm.callCount, 0);

    // Invalid Tier-1 capture falls through to Tier-2 LLM with maxOutputTokens=77.
    stt.transcript = 'qty bad active true';
    await sdk.feedPcm(Int16List(8000));
    await Future<void>.delayed(Duration.zero);
    final draft2 = events.whereType<VoiceActionDraft>().last;
    expect(draft2.args['qty'], 9);
    expect(llm.callCount, 1);
    expect(llm.lastMaxTokens, 77);
  });

  test('SDK resolveLowConfidence chains multiple entities and runs validator',
      () async {
    final stt = _CancellableFakeStt(transcript: 'multi item');
    final llm = _CancellableFakeLlm(
      output:
          '{"tool":"submit_pair","args":{"items":[{"name":"ambig_a"},{"name":"ambig_b"}]}}',
    );
    final registry = InMemoryActionRegistry()
      ..registerGlobalActions(const <ActionSchema>[
        ActionSchema(
          name: 'submit_pair',
          description: 'Submit two items.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'items': <String, Object?>{
                'type': 'array',
                'minItems': 2,
                'maxItems': 4,
                'items': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'name': <String, Object?>{'type': 'string'},
                  },
                  'required': <String>['name'],
                },
              },
            },
            'required': <String>['items'],
          },
          entityFields: <String>['items[].name'],
        ),
      ]);

    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: registry,
      entityResolver: _MultiFieldResolver(),
      sttEngine: stt,
      llmEngine: llm,
      validateModelFiles: false,
      actionValidator: ({
        required String tool,
        required Map<String, Object?> args,
        required String rawTranscript,
        ScreenContext? context,
      }) =>
          const ActionValidationResult.allow(
        warnings: <String>['Validated after disambiguation'],
      ),
    );
    addTearDown(sdk.dispose);

    final events = <VoiceEvent>[];
    sdk.events.listen(events.add);
    await sdk.initialize();

    await sdk.feedPcm(Int16List(8000));
    await Future<void>.delayed(Duration.zero);
    final firstLow = events.whereType<VoiceLowConfidence>().last;
    expect(firstLow.field, 'items[0].name');

    await sdk.resolveLowConfidence(firstLow, firstLow.candidates.first);
    await Future<void>.delayed(Duration.zero);
    final secondLow = events.whereType<VoiceLowConfidence>().last;
    expect(secondLow.field, 'items[1].name');

    await sdk.resolveLowConfidence(secondLow, secondLow.candidates.first);
    await Future<void>.delayed(Duration.zero);
    final draft = events.whereType<VoiceActionDraft>().last;
    expect(draft.warnings, contains('Validated after disambiguation'));
    final items = draft.args['items']! as List<Object?>;
    expect((items[0]! as Map<String, Object?>)['name'], 'A1');
    expect((items[1]! as Map<String, Object?>)['name'], 'B1');
  });

  test(
      'SDK cancels CancellableEngine on timeout, reloads models, and purges TTL',
      () async {
    final stt = _CancellableFakeStt(
      delay: const Duration(milliseconds: 200),
    );
    final telemetry = _PurgeCountingTelemetryStore();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      sttEngine: stt,
      telemetryStore: telemetry,
      validateModelFiles: false,
      config: VoiceRuntimeConfig(
        inferenceTimeout: const Duration(milliseconds: 40),
      ),
    );
    addTearDown(sdk.dispose);

    await sdk.initialize();
    expect(telemetry.purgeCalls, 1);

    await sdk.feedPcm(Int16List(8000));
    expect(stt.cancelCount, 1);

    await sdk.reloadModels();
    expect(stt.loadCount, 2);
  });

  test('OtaModelUpdater enforces optional signature verification', () async {
    final tmp = await Directory.systemTemp.createTemp('va_ota_sig_');
    addTearDown(() => tmp.delete(recursive: true));

    final src = File('${tmp.path}/adapter.gguf')..writeAsStringSync('weights');
    final digest = await Sha256.digestFile(src);

    final updater = OtaModelUpdater(
      installDir: tmp,
      installedBaseModelVersion: 'qwen3-0.6b-v1',
      requireSignature: true,
      signatureVerifier: ({
        required OtaUpdateManifest manifest,
        required String computedSha256,
        required String signature,
      }) =>
          signature == 'valid-sig',
    );

    final missingSig = await updater.applyUpdate(
      sourceFile: src,
      manifest: OtaUpdateManifest(
        version: '1.1.0',
        sha256: digest,
        baseModelVersion: 'qwen3-0.6b-v1',
        kind: OtaArtifactKind.loraAdapter,
        targetFileName: 'active.gguf',
      ),
    );
    expect(missingSig.status, OtaUpdateStatus.signatureInvalid);

    final badSig = await updater.applyUpdate(
      sourceFile: src,
      manifest: OtaUpdateManifest(
        version: '1.1.0',
        sha256: digest,
        baseModelVersion: 'qwen3-0.6b-v1',
        kind: OtaArtifactKind.loraAdapter,
        targetFileName: 'active.gguf',
        signature: 'wrong',
      ),
    );
    expect(badSig.status, OtaUpdateStatus.signatureInvalid);

    final okSig = await updater.applyUpdate(
      sourceFile: src,
      manifest: OtaUpdateManifest(
        version: '1.1.0',
        sha256: digest,
        baseModelVersion: 'qwen3-0.6b-v1',
        kind: OtaArtifactKind.loraAdapter,
        targetFileName: 'active.gguf',
        signature: 'valid-sig',
      ),
    );
    expect(okSig.isSuccess, isTrue);
  });

  test('FileRollbackStateStore persists state and recovers from mid-load crash',
      () async {
    final tmp = await Directory.systemTemp.createTemp('va_rb_state_');
    addTearDown(() => tmp.delete(recursive: true));

    final active = File('${tmp.path}/model.gguf')..writeAsStringSync('bad');
    final backup = File('${tmp.path}/model.gguf.bak')
      ..writeAsStringSync('good');
    final stateFile = File('${tmp.path}/watchdog.json');

    final first = RollbackWatchdog(
      stateStore: FileRollbackStateStore(stateFile),
      activeArtifactPath: active.path,
      lastKnownGoodPath: backup.path,
    );
    first.registerArtifactTransition(
      activePath: active.path,
      lastKnownGoodPath: backup.path,
    );
    await first.beginLoadAttempt();
    await first.dispose();

    // Simulate process restart after native crash mid-load.
    final restarted = RollbackWatchdog(
      stateStore: FileRollbackStateStore(stateFile),
    );
    addTearDown(restarted.dispose);
    final rollback = await restarted.initialize();
    expect(rollback, isNotNull);
    expect(rollback!.reverted, isTrue);
    expect(active.readAsStringSync(), 'good');
  });

  test('LayeredModelProvider prefers non-empty override over base bundle',
      () async {
    final tmp = await Directory.systemTemp.createTemp('va_layered_');
    addTearDown(() => tmp.delete(recursive: true));

    final overrides = Directory('${tmp.path}/ota')..createSync();
    final otaLlm = File('${overrides.path}/llm.gguf')
      ..writeAsStringSync('ota-llm');

    final provider = LayeredModelProvider(
      baseProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/base/stt.bin',
          llmModelPath: '/base/llm.gguf',
          vadModelPath: '/base/vad.bin',
        ),
      ),
      overridesDir: overrides,
      llmFileName: 'llm.gguf',
      sttFileName: 'stt.bin',
    );

    final resolved = await provider.resolvePaths();
    expect(resolved.llmModelPath, otaLlm.path);
    expect(resolved.sttModelPath, '/base/stt.bin');
    expect(resolved.vadModelPath, '/base/vad.bin');
  });

  test('SDK enforces maxItems during runtime array schema validation',
      () async {
    final stt = _CancellableFakeStt(transcript: 'too many');
    final llm = _CancellableFakeLlm(
      output: '{"tool":"add_tags","args":{"tags":["a","b","c"]}}',
    );
    final registry = InMemoryActionRegistry()
      ..registerGlobalActions(const <ActionSchema>[
        ActionSchema(
          name: 'add_tags',
          description: 'Add at most 2 tags.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'tags': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'maxItems': 2,
                'items': <String, Object?>{'type': 'string'},
              },
            },
            'required': <String>['tags'],
          },
        ),
      ]);

    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: registry,
      sttEngine: stt,
      llmEngine: llm,
      validateModelFiles: false,
    );
    addTearDown(sdk.dispose);

    final events = <VoiceEvent>[];
    sdk.events.listen(events.add);
    await sdk.initialize();

    await sdk.feedPcm(Int16List(8000));
    await Future<void>.delayed(Duration.zero);

    final rejected = events.whereType<VoiceRejected>().last;
    expect(rejected.reason, VoiceRejectionReason.unrecognized);
    expect(rejected.message, contains('at most 2'));
  });

  test('SDK re-resolves model paths after rollback on initialize and LLM load',
      () async {
    final sttProvider = _LayeredSwitchModelProvider(
      initial: const ModelBundlePaths(
        sttModelPath: '/override/bad_stt.bin',
        llmModelPath: '/base/llm.gguf',
      ),
      reverted: const ModelBundlePaths(
        sttModelPath: '/base/good_stt.bin',
        llmModelPath: '/base/llm.gguf',
      ),
    );
    final stt = _FailingOnceStt();
    final sttWatchdog = RollbackWatchdog(
      activeArtifactPath: '/override/bad_stt.bin',
      lastKnownGoodPath: '/base/good_stt.bin',
      rollbackAction: (String active, String backup) async {
        sttProvider.useReverted = true;
      },
    );
    addTearDown(sttWatchdog.dispose);

    final sttSdk = VoiceAssistantSdk(
      modelProvider: sttProvider,
      actionRegistry: InMemoryActionRegistry(),
      sttEngine: stt,
      rollbackWatchdog: sttWatchdog,
      validateModelFiles: false,
    );
    addTearDown(sttSdk.dispose);

    await sttSdk.initialize();
    expect(sttSdk.state, VoiceSessionState.ready);
    expect(stt.loadedPaths, <String>[
      '/override/bad_stt.bin',
      '/base/good_stt.bin',
    ]);

    final llmProvider = _LayeredSwitchModelProvider(
      initial: const ModelBundlePaths(
        sttModelPath: '/base/good_stt.bin',
        llmModelPath: '/override/bad_llm.gguf',
      ),
      reverted: const ModelBundlePaths(
        sttModelPath: '/base/good_stt.bin',
        llmModelPath: '/base/good_llm.gguf',
      ),
    );
    final llm = _FailingOnceLlm(
      output: '{"tool":"ping","args":{}}',
    );
    final llmWatchdog = RollbackWatchdog(
      activeArtifactPath: '/override/bad_llm.gguf',
      lastKnownGoodPath: '/base/good_llm.gguf',
      rollbackAction: (String active, String backup) async {
        llmProvider.useReverted = true;
      },
    );
    addTearDown(llmWatchdog.dispose);

    final registry = InMemoryActionRegistry()
      ..registerGlobalActions(const <ActionSchema>[
        ActionSchema(
          name: 'ping',
          description: 'Ping.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{},
          },
        ),
      ]);

    final llmSdk = VoiceAssistantSdk(
      modelProvider: llmProvider,
      actionRegistry: registry,
      sttEngine: _CancellableFakeStt(transcript: 'ping please'),
      llmEngine: llm,
      rollbackWatchdog: llmWatchdog,
      validateModelFiles: false,
    );
    addTearDown(llmSdk.dispose);

    final events = <VoiceEvent>[];
    llmSdk.events.listen(events.add);
    await llmSdk.initialize();
    await llmSdk.feedPcm(Int16List(8000));
    await Future<void>.delayed(Duration.zero);

    expect(llm.loadedPaths, <String>[
      '/override/bad_llm.gguf',
      '/base/good_llm.gguf',
    ]);
    expect(events.whereType<VoiceActionDraft>().single.tool, 'ping');
  });

  test('VoiceRejectionReason includes permissionDenied', () {
    const event = VoiceRejected(
      reason: VoiceRejectionReason.permissionDenied,
      rawTranscript: '',
      message: 'Mic denied',
    );
    expect(event.reason, VoiceRejectionReason.permissionDenied);
  });

  test('recordConfirmedDelta redacts PII recursively inside action payloads',
      () async {
    final store = _InMemoryCaptureTelemetryStore();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      piiRedactor: const _SimpleNameRedactor(),
      telemetryStore: store,
      validateModelFiles: false,
    );
    addTearDown(sdk.dispose);
    await sdk.initialize();

    await sdk.recordConfirmedDelta(
      module: 'notes',
      rawTranscript: 'Ahmet note',
      predictedAction: <String, Object?>{
        'tool': 'add_note',
        'args': <String, Object?>{
          'note': 'Call Ahmet',
          'tags': <Object?>['Ahmet', 42],
        },
      },
      actualAction: <String, Object?>{
        'tool': 'add_note',
        'args': <String, Object?>{'note': 'Email Ahmet'},
      },
      deltaType: 'EDITED',
    );

    final saved = store.deltas.single;
    expect(saved.redactedTranscript, '[NAME] note');
    final predArgs = saved.predictedAction['args']! as Map<String, Object?>;
    expect(predArgs['note'], 'Call [NAME]');
    expect(predArgs['tags'], <Object?>['[NAME]', 42]);
    final actArgs = saved.actualAction['args']! as Map<String, Object?>;
    expect(actArgs['note'], 'Email [NAME]');
  });

  test('initialize records load failure once when rollback cannot revert',
      () async {
    final rollbackEvents = <RollbackEvent>[];
    final watchdog = RollbackWatchdog();
    final sub = watchdog.onRollback.listen(rollbackEvents.add);
    addTearDown(() async {
      await sub.cancel();
      await watchdog.dispose();
    });

    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/override/bad_stt.bin',
          llmModelPath: '/base/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      sttEngine: _FailingOnceStt(),
      rollbackWatchdog: watchdog,
      validateModelFiles: false,
    );
    addTearDown(sdk.dispose);

    await expectLater(sdk.initialize(), throwsA(isA<StateError>()));
    await Future<void>.delayed(Duration.zero);
    expect(rollbackEvents, hasLength(1));
    expect(rollbackEvents.single.reverted, isFalse);
  });

  test('reloadModels rolls back and retries once on load failure', () async {
    final provider = _LayeredSwitchModelProvider(
      initial: const ModelBundlePaths(
        sttModelPath: '/override/bad_stt.bin',
        llmModelPath: '/base/llm.gguf',
      ),
      reverted: const ModelBundlePaths(
        sttModelPath: '/base/good_stt.bin',
        llmModelPath: '/base/llm.gguf',
      ),
    );
    final stt = _FailingOnceStt();
    final watchdog = RollbackWatchdog(
      activeArtifactPath: '/override/bad_stt.bin',
      lastKnownGoodPath: '/base/good_stt.bin',
      rollbackAction: (String active, String backup) async {
        provider.useReverted = true;
      },
    );
    addTearDown(watchdog.dispose);

    final sdk = VoiceAssistantSdk(
      modelProvider: provider,
      actionRegistry: InMemoryActionRegistry(),
      sttEngine: stt,
      rollbackWatchdog: watchdog,
      validateModelFiles: false,
    );
    addTearDown(sdk.dispose);

    await sdk.reloadModels();
    expect(sdk.state, VoiceSessionState.ready);
    expect(stt.loadedPaths, <String>[
      '/override/bad_stt.bin',
      '/base/good_stt.bin',
    ]);
  });

  test('LLM runtime exceptions emit VoiceRejected and return SDK to ready',
      () async {
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      sttEngine: _CancellableFakeStt(transcript: 'unmatched phrase'),
      llmEngine: _ThrowingLlm(),
      validateModelFiles: false,
    );
    addTearDown(sdk.dispose);

    final events = <VoiceEvent>[];
    sdk.events.listen(events.add);
    await sdk.initialize();

    await sdk.feedPcm(Int16List(8000));
    await Future<void>.delayed(Duration.zero);

    expect(sdk.state, VoiceSessionState.ready);
    final rejected = events.whereType<VoiceRejected>().last;
    expect(rejected.reason, VoiceRejectionReason.unrecognized);
    expect(rejected.rawTranscript, 'unmatched phrase');
    expect(rejected.message, contains('context overflow'));
  });

  test('SchemaGbnfCompiler protects negated char classes for JSON safety', () {
    const compiler = SchemaGbnfCompiler();
    final compiled = compiler.compile(
      'regex_safe',
      const <ActionSchema>[
        ActionSchema(
          name: 'set_code',
          description: 'Set code.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'code': <String, Object?>{
                'type': 'string',
                'pattern': r'^[^;]+$',
              },
            },
            'required': <String>['code'],
          },
        ),
      ],
    );

    expect(compiled.gbnf, contains(r'[^;\"\\\x00-\x1F]+'));
  });
}
