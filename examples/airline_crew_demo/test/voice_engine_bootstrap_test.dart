import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airline_crew_demo/demo/airline_crew_demo_app.dart';
import 'package:airline_crew_demo/demo/demo_voice_engines.dart';
import 'package:airline_crew_demo/demo/voice_engine_bootstrap.dart';
import 'package:airline_crew_demo/domain/airline_action_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

class _FakeNativeLlmDriver implements NativeLlmDriver {
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(ModelBundlePaths paths, VoiceRuntimeConfig config) {
    _loaded = true;
  }

  @override
  void preWarm() {}

  @override
  NativeGenerateOutput generate(
    LlmGenerationRequest request, {
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) =>
      NativeGenerateOutput(
        text: jsonEncode(const <String, Object?>{
          'tool': AirlineToolNames.navigate,
          'args': <String, Object?>{'target': 'seat:22F'},
        }),
        duration: const Duration(milliseconds: 5),
        tokensGenerated: 8,
      );

  @override
  bool validateGrammar(String grammarGbnf) => true;

  @override
  void unload() {
    _loaded = false;
  }

  @override
  void dispose() {
    _loaded = false;
  }
}

class _FakeNativeSttDriver implements NativeSttDriver {
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(String modelPath, VoiceRuntimeConfig config) {
    _loaded = true;
  }

  @override
  NativeSttOutput transcribe(
    Int16List pcm, {
    required int sampleRateHz,
    String? forcedLanguage,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) =>
      const NativeSttOutput(
        text: 'Go to seat 22F',
        language: 'en',
        averageConfidence: 0.95,
        duration: Duration(milliseconds: 10),
      );

  @override
  void unload() {
    _loaded = false;
  }

  @override
  void dispose() {
    _loaded = false;
  }
}

class _FakeNativeVadDriver implements NativeVadDriver {
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(String modelPath, {Map<String, Object?> options = const {}}) {
    _loaded = true;
  }

  @override
  NativeVadOutput trimSilence(
    Int16List pcm, {
    required int sampleRateHz,
    required bool enableNoiseSuppression,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) =>
      NativeVadOutput(
        pcm: pcm,
        duration: const Duration(milliseconds: 2),
      );

  @override
  void unload() {
    _loaded = false;
  }

  @override
  void dispose() {
    _loaded = false;
  }
}

class _FailingNativeSttDriver implements NativeSttDriver {
  @override
  bool get isLoaded => false;

  @override
  void load(String modelPath, VoiceRuntimeConfig config) {
    throw const NativeEngineException(
      code: NativeEngineErrorCode.libraryNotFound,
      message: 'libwhisper missing in test',
    );
  }

  @override
  NativeSttOutput transcribe(
    Int16List pcm, {
    required int sampleRateHz,
    String? forcedLanguage,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) =>
      throw UnimplementedError();

  @override
  void unload() {}

  @override
  void dispose() {}
}

NativeLlmDriver _fakeLlmDriverFactory(String? _) => _FakeNativeLlmDriver();
NativeSttDriver _fakeSttDriverFactory(String? _) => _FakeNativeSttDriver();
NativeVadDriver _fakeVadDriverFactory(String? _) => _FakeNativeVadDriver();
NativeSttDriver _failingSttDriverFactory(String? _) =>
    _FailingNativeSttDriver();

void main() {
  late Directory tempDir;
  late File sttFile;
  late File llmFile;
  late File vadFile;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('airline_demo_native_test_');
    sttFile = File('${tempDir.path}/ggml-base.bin')..writeAsBytesSync(<int>[1]);
    llmFile = File('${tempDir.path}/qwen3-0.6b-q4_k_m.gguf')
      ..writeAsBytesSync(<int>[2]);
    vadFile = File('${tempDir.path}/silero-vad.bin')
      ..writeAsBytesSync(<int>[3]);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('NativeModelConfig', () {
    test('flags missing, blank, and empty model artifacts', () {
      const blank = NativeModelConfig();
      expect(blank.isProvisioned, isFalse);
      expect(blank.missingProvisionedPaths(), hasLength(2));

      final emptyStt = File('${tempDir.path}/empty.bin')
        ..writeAsBytesSync(<int>[]);
      final config = NativeModelConfig(
        sttModelPath: emptyStt.path,
        llmModelPath: '${tempDir.path}/does-not-exist.gguf',
        vadModelPath: '${tempDir.path}/missing-vad.bin',
      );
      final missing = config.missingProvisionedPaths();
      expect(missing, hasLength(3));
      expect(missing[0], contains('empty'));
      expect(missing[1], contains('not found'));
      expect(missing[2], contains('not found'));
    });

    test('passes when required and optional files are provisioned', () {
      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        vadModelPath: vadFile.path,
      );
      expect(config.isProvisioned, isTrue);
      final bundle = config.toModelBundlePaths();
      expect(bundle.sttModelPath, equals(sttFile.path));
      expect(bundle.llmModelPath, equals(llmFile.path));
      expect(bundle.vadModelPath, equals(vadFile.path));
    });

    test(
        'forwards forcedLanguage, sttInitialPrompt, and useGpu into '
        'VoiceRuntimeConfig and normalizes blanks', () {
      final configured = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        forcedLanguage: 'tr',
        sttInitialPrompt: 'Cabin crew commands: seat 14A, kahve.',
        useGpu: true,
      ).toRuntimeConfig();
      expect(configured.forcedLanguage, equals('tr'));
      expect(
        configured.sttInitialPrompt,
        equals('Cabin crew commands: seat 14A, kahve.'),
      );
      expect(configured.useGpu, isTrue);

      final blankNormalized = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        forcedLanguage: '   ',
        sttInitialPrompt: '',
      ).toRuntimeConfig();
      expect(blankNormalized.forcedLanguage, isNull);
      expect(blankNormalized.sttInitialPrompt, isNull);
      expect(blankNormalized.useGpu, isFalse);
    });
  });

  group('AirlineActionRegistry bounds', () {
    test('sets maxItems on create_order orders (6) and items (8)', () {
      final registry = createAirlineActionRegistry();
      final orderSchema =
          registry.actionsForScreen(AirlineScreenIds.order).firstWhere(
                (ActionSchema action) =>
                    action.name == AirlineToolNames.createOrder,
              );
      final props =
          orderSchema.parametersSchema['properties']! as Map<String, Object?>;
      final orders = props['orders']! as Map<String, Object?>;
      final orderObj = orders['items']! as Map<String, Object?>;
      final orderObjProps = orderObj['properties']! as Map<String, Object?>;
      final items = orderObjProps['items']! as Map<String, Object?>;

      expect(orders['maxItems'], equals(6));
      expect(items['maxItems'], equals(8));
    });
  });

  group('bootstrapAirlineVoiceSession', () {
    test('returns deterministic demo session for demo profile', () async {
      final session = bootstrapAirlineVoiceSession(
        profile: VoiceEngineProfile.demo,
      );
      addTearDown(session.dispose);

      expect(session.requestedProfile, equals(VoiceEngineProfile.demo));
      expect(session.activeProfile, equals(VoiceEngineProfile.demo));
      expect(session.isUsingFallback, isFalse);
      expect(session.fallbackMessage, isNull);
      expect(session.llmEngine, isA<DemoLlmEngine>());
    });

    test('gracefully falls back to demo engines when models are missing',
        () async {
      final session = bootstrapAirlineVoiceSession(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: const NativeModelConfig(),
      );
      addTearDown(session.dispose);

      expect(
        session.requestedProfile,
        equals(VoiceEngineProfile.nativeOnDevice),
      );
      expect(session.activeProfile, equals(VoiceEngineProfile.demo));
      expect(session.isUsingFallback, isTrue);
      expect(session.fallbackMessage, contains('VOICE_STT_MODEL_PATH'));
      expect(session.fallbackMessage, contains('VOICE_LLM_MODEL_PATH'));
      expect(session.llmEngine, isA<DemoLlmEngine>());

      await session.controller.initialize();
      await pumpEventQueue();
      expect(session.controller.state, equals(VoiceSessionState.ready));
    });

    test(
        'wires FileSystemModelProvider, LlamaCppLlmEngine, SttNativeEngine, '
        'and SileroVadEngine when provisioned', () async {
      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        vadModelPath: vadFile.path,
        cpuThreads: 3,
        maxContextTokens: 512,
        enableVadNoiseSuppression: true,
      );

      final session = bootstrapAirlineVoiceSession(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: config,
        llamaDriverFactory: _fakeLlmDriverFactory,
        sttDriverFactory: _fakeSttDriverFactory,
        vadDriverFactory: _fakeVadDriverFactory,
      );
      addTearDown(session.dispose);

      expect(session.activeProfile, equals(VoiceEngineProfile.nativeOnDevice));
      expect(session.isUsingFallback, isFalse);
      expect(session.modelProvider, isA<FileSystemModelProvider>());
      expect(session.llmEngine, isA<LlamaCppLlmEngine>());
      expect(session.sttEngine, isA<SttNativeEngine>());
      expect(session.vadEngine, isA<SileroVadEngine>());
      expect(
        (session.vadEngine! as SileroVadEngine).enableNoiseSuppression,
        isTrue,
      );

      final events = <VoiceEvent>[];
      final sub = session.controller.sdk.events.listen((VoiceEvent event) {
        if (event is! VoiceStateChanged) {
          events.add(event);
        }
      });
      addTearDown(sub.cancel);

      await session.controller.initialize();
      session.controller.sdk.setActiveContext(
        const ScreenContext(screenId: AirlineScreenIds.home),
      );
      await session.controller.sdk.feedPcm(Int16List(16000));
      await pumpEventQueue();

      expect(events.last, isA<VoiceActionDraft>());
      final draft = events.last as VoiceActionDraft;
      expect(draft.tool, equals(AirlineToolNames.navigate));
      expect(draft.args['seat'], equals('22F'));
    });

    test('omits SileroVadEngine when vadModelPath is not configured', () {
      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
      );

      final session = bootstrapAirlineVoiceSession(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: config,
        llamaDriverFactory: _fakeLlmDriverFactory,
        sttDriverFactory: _fakeSttDriverFactory,
        vadDriverFactory: _fakeVadDriverFactory,
      );
      addTearDown(session.dispose);

      expect(session.activeProfile, equals(VoiceEngineProfile.nativeOnDevice));
      expect(session.llmEngine, isA<LlamaCppLlmEngine>());
      expect(session.sttEngine, isA<SttNativeEngine>());
      expect(session.vadEngine, isNull);
    });

    test('shares caller-provided NativeWorkerIsolate across native engines',
        () async {
      final worker = await NativeWorkerIsolate.spawn(
        driverFactory: _fakeLlmDriverFactory,
        sttDriverFactory: _fakeSttDriverFactory,
        vadDriverFactory: _fakeVadDriverFactory,
      );
      addTearDown(worker.dispose);

      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        vadModelPath: vadFile.path,
      );
      final session = bootstrapAirlineVoiceSession(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: config,
        sharedWorker: worker,
        llamaDriverFactory: _fakeLlmDriverFactory,
        sttDriverFactory: _fakeSttDriverFactory,
        vadDriverFactory: _fakeVadDriverFactory,
      );

      expect(session.sharedWorker, same(worker));
      expect(session.engineBundle, isNull);

      final events = <VoiceEvent>[];
      final sub = session.controller.sdk.events.listen((VoiceEvent event) {
        if (event is! VoiceStateChanged) {
          events.add(event);
        }
      });
      await session.controller.initialize();
      session.controller.sdk.setActiveContext(
        const ScreenContext(screenId: AirlineScreenIds.home),
      );
      await session.controller.sdk.feedPcm(Int16List(16000));
      await pumpEventQueue();
      expect(events.last, isA<VoiceActionDraft>());

      await sub.cancel();
      session.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Caller owns the shared worker isolate.
      expect(worker.isDisposed, isFalse);
    });
  });

  group('bootstrapAirlineVoiceSessionAsync', () {
    test('returns demo session and skips bundle for demo or missing models',
        () async {
      final demoSession = await bootstrapAirlineVoiceSessionAsync(
        profile: VoiceEngineProfile.demo,
      );
      addTearDown(demoSession.disposeAsync);
      expect(demoSession.activeProfile, equals(VoiceEngineProfile.demo));
      expect(demoSession.engineBundle, isNull);

      final fallbackSession = await bootstrapAirlineVoiceSessionAsync(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: const NativeModelConfig(),
      );
      addTearDown(fallbackSession.disposeAsync);
      expect(fallbackSession.isUsingFallback, isTrue);
      expect(fallbackSession.engineBundle, isNull);
    });

    test(
        'creates a shared NativeEngineBundle, forwards runtime options, and '
        'disposes worker cleanly', () async {
      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        vadModelPath: vadFile.path,
        forcedLanguage: 'tr',
        sttInitialPrompt: 'Cabin crew commands: seat 22F.',
        useGpu: true,
      );

      final session = await bootstrapAirlineVoiceSessionAsync(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: config,
        llamaDriverFactory: _fakeLlmDriverFactory,
        sttDriverFactory: _fakeSttDriverFactory,
        vadDriverFactory: _fakeVadDriverFactory,
      );

      expect(session.activeProfile, equals(VoiceEngineProfile.nativeOnDevice));
      expect(session.engineBundle, isNotNull);
      expect(session.sharedWorker, same(session.engineBundle!.worker));
      expect(session.controller.sdk.config.forcedLanguage, equals('tr'));
      expect(
        session.controller.sdk.config.sttInitialPrompt,
        equals('Cabin crew commands: seat 22F.'),
      );
      expect(session.controller.sdk.config.useGpu, isTrue);

      final events = <VoiceEvent>[];
      final sub = session.controller.sdk.events.listen((VoiceEvent event) {
        if (event is! VoiceStateChanged) {
          events.add(event);
        }
      });

      await session.controller.initialize();
      session.controller.sdk.setActiveContext(
        const ScreenContext(screenId: AirlineScreenIds.home),
      );
      await session.controller.sdk.feedPcm(Int16List(16000));
      await pumpEventQueue();
      expect(events.last, isA<VoiceActionDraft>());

      await sub.cancel();
      await session.disposeAsync();
      expect(session.engineBundle!.isDisposed, isTrue);
      expect(session.engineBundle!.worker.isDisposed, isTrue);
    });

    test('omits SileroVadEngine in bundle when vadModelPath is null', () async {
      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
      );

      final session = await bootstrapAirlineVoiceSessionAsync(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: config,
        llamaDriverFactory: _fakeLlmDriverFactory,
        sttDriverFactory: _fakeSttDriverFactory,
        vadDriverFactory: _fakeVadDriverFactory,
      );
      addTearDown(session.disposeAsync);

      expect(session.engineBundle, isNotNull);
      expect(session.vadEngine, isNull);
    });
  });

  group('AirlineCrewDemoApp engine profile toggle', () {
    testWidgets(
        'toggling to Native without local models shows graceful fallback '
        'banner and keeps demo controls usable', (WidgetTester tester) async {
      await tester.pumpWidget(
        const AirlineCrewDemoApp(
          initialEngineProfile: VoiceEngineProfile.demo,
          nativeModelConfig: NativeModelConfig(),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('native_fallback_banner')),
        findsNothing,
      );
      expect(find.text('Ready (offline demo engines)'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('engine_profile_native')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('native_fallback_banner')),
        findsOneWidget,
      );
      expect(find.textContaining('VOICE_STT_MODEL_PATH'), findsOneWidget);
      expect(
        find.text('Fallback active (offline demo engines)'),
        findsOneWidget,
      );

      // Demo simulation chips remain active after fallback.
      final navChip =
          find.byKey(const ValueKey<String>('scenario_chip_nav_seat'));
      await tester.ensureVisible(navChip);
      await tester.pumpAndSettle();
      await tester.tap(navChip);
      await tester.pumpAndSettle();
      expect(find.byType(GlanceAndTapDraftSheet), findsOneWidget);

      // Cancelling the draft clears controller.lastEvent and dismisses sheet.
      final cancelButton = find.text('Cancel');
      await tester.ensureVisible(cancelButton);
      await tester.pumpAndSettle();
      await tester.tap(cancelButton);
      await tester.pumpAndSettle();
      expect(find.byType(GlanceAndTapDraftSheet), findsNothing);
      expect(find.text('Draft cancelled'), findsOneWidget);

      // Confirming a draft also dismisses cleanly and clears lastEvent.
      await tester.ensureVisible(navChip);
      await tester.pumpAndSettle();
      await tester.tap(navChip);
      await tester.pumpAndSettle();
      final confirmButton = find.text('Confirm');
      await tester.ensureVisible(confirmButton);
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(find.byType(GlanceAndTapDraftSheet), findsNothing);
      expect(find.text('Committed Actions (1)'), findsOneWidget);

      // Switching back to Demo clears the fallback banner.
      final demoProfileChip =
          find.byKey(const ValueKey<String>('engine_profile_demo'));
      await tester.ensureVisible(demoProfileChip);
      await tester.pumpAndSettle();
      await tester.tap(demoProfileChip);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('native_fallback_banner')),
        findsNothing,
      );
      expect(find.text('Ready (offline demo engines)'), findsOneWidget);
    });

    testWidgets(
        'falls back gracefully when native library initialization fails',
        (WidgetTester tester) async {
      final config = NativeModelConfig(
        sttModelPath: sttFile.path,
        llmModelPath: llmFile.path,
        vadModelPath: vadFile.path,
      );

      await tester.pumpWidget(
        AirlineCrewDemoApp(
          initialEngineProfile: VoiceEngineProfile.nativeOnDevice,
          nativeModelConfig: config,
          sessionBootstrap: ({
            required VoiceEngineProfile profile,
            required NativeModelConfig nativeConfig,
          }) =>
              bootstrapAirlineVoiceSession(
            profile: profile,
            nativeConfig: nativeConfig,
            llamaDriverFactory: _fakeLlmDriverFactory,
            sttDriverFactory: _failingSttDriverFactory,
            vadDriverFactory: _fakeVadDriverFactory,
          ),
        ),
      );
      await tester.pump();
      // Worker isolate startup/error delivery runs outside FakeAsync.
      for (var i = 0; i < 40; i++) {
        if (find
            .byKey(const ValueKey<String>('native_fallback_banner'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('native_fallback_banner')),
        findsOneWidget,
      );
      expect(find.textContaining('libwhisper missing in test'), findsOneWidget);
      expect(
        find.text('Fallback active (offline demo engines)'),
        findsOneWidget,
      );

      // Tear down widget tree and allow NativeWorkerIsolate.dispose() timer
      // from the failed native session to settle before test invariants run.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    });

    testWidgets('clears controller.lastEvent on draft cancel and confirm',
        (WidgetTester tester) async {
      final session = createAirlineDemoSession();
      addTearDown(session.dispose);

      await tester.pumpWidget(AirlineCrewDemoApp(session: session));
      await tester.pumpAndSettle();

      final navChip =
          find.byKey(const ValueKey<String>('scenario_chip_nav_seat'));

      // Cancel flow.
      await tester.ensureVisible(navChip);
      await tester.pumpAndSettle();
      await tester.tap(navChip);
      await tester.pumpAndSettle();
      expect(session.controller.lastEvent, isA<VoiceActionDraft>());

      final cancelButton = find.text('Cancel');
      await tester.ensureVisible(cancelButton);
      await tester.pumpAndSettle();
      await tester.tap(cancelButton);
      await tester.pumpAndSettle();
      expect(session.controller.lastEvent, isNull);

      // Confirm flow.
      await tester.ensureVisible(navChip);
      await tester.pumpAndSettle();
      await tester.tap(navChip);
      await tester.pumpAndSettle();
      expect(session.controller.lastEvent, isA<VoiceActionDraft>());

      final confirmButton = find.text('Confirm');
      await tester.ensureVisible(confirmButton);
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(session.controller.lastEvent, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await session.controller.sdk.handleMemoryPressure();
    });
  });
}
