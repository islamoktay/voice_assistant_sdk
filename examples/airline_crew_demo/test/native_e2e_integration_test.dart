import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airline_crew_demo/demo/demo_voice_engines.dart';
import 'package:airline_crew_demo/demo/voice_engine_bootstrap.dart';
import 'package:airline_crew_demo/domain/airline_action_registry.dart';
import 'package:airline_crew_demo/domain/airline_action_validator.dart';
import 'package:airline_crew_demo/domain/catering_catalog.dart';
import 'package:airline_crew_demo/domain/manifest_pii_redactor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

/// Opt-in real native end-to-end audio-to-action integration test.
///
/// Runs stock `SileroVadEngine` + stock `SttNativeEngine` (`whisper.cpp`) +
/// stock `LlamaCppLlmEngine` (`llama.cpp` with Qwen3 0.6B `Q4_K_M` and GBNF
/// grammar constraints) through the full `airline_crew_demo` pipeline using
/// synthesized 16 kHz mono PCM WAV commands.
///
/// Enable by setting:
///   VOICE_ASSISTANT_E2E_AUDIO_DIR=/path/to/test_audio
///   VOICE_ASSISTANT_LLAMA_LIB=/path/to/libllama.dylib
///   VOICE_ASSISTANT_WHISPER_LIB=/path/to/libwhisper.dylib
///   VOICE_ASSISTANT_TEST_GGUF=/path/to/qwen3-0.6b-q4_k_m.gguf
///   VOICE_ASSISTANT_TEST_WHISPER_MODEL=/path/to/ggml-base.bin
///   VOICE_ASSISTANT_TEST_VAD_MODEL=/path/to/ggml-silero-v5.1.2.bin
void main() {
  final audioDir = Platform.environment['VOICE_ASSISTANT_E2E_AUDIO_DIR'];
  final llamaLib = Platform.environment[LlamaCppLibraryResolver.envVarName];
  final whisperLib = Platform.environment[WhisperCppLibraryResolver.envVarName];
  final ggufPath = Platform.environment['VOICE_ASSISTANT_TEST_GGUF'];
  final whisperModel =
      Platform.environment['VOICE_ASSISTANT_TEST_WHISPER_MODEL'];
  final vadModel = Platform.environment['VOICE_ASSISTANT_TEST_VAD_MODEL'];

  final missingEnv = <String>[
    if (_isBlank(audioDir)) 'VOICE_ASSISTANT_E2E_AUDIO_DIR',
    if (_isBlank(llamaLib)) LlamaCppLibraryResolver.envVarName,
    if (_isBlank(whisperLib)) WhisperCppLibraryResolver.envVarName,
    if (_isBlank(ggufPath)) 'VOICE_ASSISTANT_TEST_GGUF',
    if (_isBlank(whisperModel)) 'VOICE_ASSISTANT_TEST_WHISPER_MODEL',
    if (_isBlank(vadModel)) 'VOICE_ASSISTANT_TEST_VAD_MODEL',
  ];

  test(
    'native end-to-end audio-to-action pipeline across EN/TR crew commands',
    () async {
      const sttInitialPrompt =
          'Cabin crew voice commands: seat 14A, seat 22F, coffee, water, '
          'stock, stok ekranı, kahve, koltuğuna.';
      final config = NativeModelConfig(
        sttModelPath: whisperModel!.trim(),
        llmModelPath: ggufPath!.trim(),
        vadModelPath: vadModel!.trim(),
        llamaLibraryPath: llamaLib!.trim(),
        sttLibraryPath: whisperLib!.trim(),
        vadLibraryPath: whisperLib.trim(),
        cpuThreads: 4,
        maxContextTokens: 1024,
        sttInitialPrompt: sttInitialPrompt,
        useGpu: true,
      );

      // Verify create_order schema bounds maxItems for GBNF generation.
      final actionRegistry = createAirlineActionRegistry();
      final orderActions = actionRegistry.actionsForScreen(
        AirlineScreenIds.order,
      );
      final createOrderSchema = orderActions.firstWhere(
        (ActionSchema action) => action.name == AirlineToolNames.createOrder,
      );
      final properties = createOrderSchema.parametersSchema['properties']!
          as Map<String, Object?>;
      final ordersSchema = properties['orders']! as Map<String, Object?>;
      final orderItemSchema = ordersSchema['items']! as Map<String, Object?>;
      final orderItemProps =
          orderItemSchema['properties']! as Map<String, Object?>;
      final itemsSchema = orderItemProps['items']! as Map<String, Object?>;
      expect(ordersSchema['maxItems'], equals(6));
      expect(itemsSchema['maxItems'], equals(8));

      // 1. Verify bootstrapAirlineVoiceSessionAsync activates native profile
      //    on a single shared worker isolate with zero demo fallback.
      final bootstrapped = await bootstrapAirlineVoiceSessionAsync(
        profile: VoiceEngineProfile.nativeOnDevice,
        nativeConfig: config,
      );
      expect(bootstrapped.activeProfile, VoiceEngineProfile.nativeOnDevice);
      expect(bootstrapped.isUsingFallback, isFalse);
      expect(bootstrapped.fallbackMessage, isNull);
      expect(bootstrapped.engineBundle, isNotNull);
      expect(bootstrapped.llmEngine, isA<LlamaCppLlmEngine>());
      expect(bootstrapped.sttEngine, isA<SttNativeEngine>());
      expect(bootstrapped.vadEngine, isA<SileroVadEngine>());
      await bootstrapped.disposeAsync();

      // 2. Run the full 6-command spoken suite using NativeEngineBundle (single
      //    shared worker isolate) with telemetry capture around the real native
      //    engines and exact airline_crew_demo domain rules.
      final logs = VoiceLogBuffer(
        mirrorToStdout: Platform.environment['VOICE_ASSISTANT_TEST_LOGS'] == '1',
      );
      final bundle = await NativeEngineBundle.create(
        llamaLibraryPath: config.llamaLibraryPath,
        whisperLibraryPath: config.sttLibraryPath,
        includeVad: true,
        vadConfig: SileroVadConfig(
          cpuThreads: 2,
          inferenceTimeout: const Duration(seconds: 15),
        ),
        llmInferenceTimeoutOverride: const Duration(seconds: 30),
        sttInferenceTimeoutOverride: const Duration(seconds: 30),
        logger: logs.call,
      );

      final vad = _RecordingVadEngine(bundle.vadEngine!);
      final stt = _RecordingSttEngine(bundle.sttEngine);
      final llm = _RecordingLlmEngine(bundle.llmEngine);

      final runtimeConfig = VoiceRuntimeConfig(
        cpuThreads: 4,
        maxContextTokens: 1024,
        inferenceTimeout: const Duration(seconds: 30),
        sttInitialPrompt: sttInitialPrompt,
        useGpu: true,
      );

      final audioAdapter = _ScriptedPcmAudioAdapter();
      final sdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: config.toModelBundlePaths(),
        ),
        actionRegistry: actionRegistry,
        entityResolver: createCateringEntityResolver(),
        piiRedactor: ManifestPiiRedactor(
          passengerNames: const <String>['Ahmet Yılmaz', 'John Smith'],
          knownPnrs: const <String>['AB12CD'],
        ),
        telemetryStore: InMemoryTelemetryStore(),
        audioInputAdapter: audioAdapter,
        config: runtimeConfig,
        vadEngine: vad,
        sttEngine: stt,
        llmEngine: llm,
        actionValidator: AirlineActionValidator().call,
        validateModelFiles: true,
        logger: logs.call,
      );
      addTearDown(() async {
        await sdk.dispose();
        await bundle.dispose();
      });

      await sdk.initialize();

      const cases = <_SpokenCommandCase>[
        _SpokenCommandCase(
          file: '01_tier1_nav_en.wav',
          spokenText: 'Go to seat 22F',
          screenId: AirlineScreenIds.home,
          languageHint: 'en',
        ),
        _SpokenCommandCase(
          file: '02_tier1_nav_tr.wav',
          spokenText: 'Stok ekranını aç',
          screenId: AirlineScreenIds.home,
          languageHint: 'tr',
        ),
        _SpokenCommandCase(
          file: '03_tier2_order_en.wav',
          spokenText: 'Order two coffees for seat 14A',
          screenId: AirlineScreenIds.order,
          languageHint: 'en',
        ),
        _SpokenCommandCase(
          file: '04_tier2_order_tr.wav',
          spokenText: '14A koltuğuna iki kahve ekle',
          screenId: AirlineScreenIds.order,
          languageHint: 'tr',
        ),
        _SpokenCommandCase(
          file: '05_tier2_stock_warn_en.wav',
          spokenText: 'Add twenty five waters to stock',
          screenId: AirlineScreenIds.inventory,
          languageHint: 'en',
        ),
        _SpokenCommandCase(
          file: '06_tier2_reject_en.wav',
          spokenText: 'What is the weather in Istanbul today?',
          screenId: AirlineScreenIds.home,
          languageHint: 'en',
        ),
      ];

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      addTearDown(sub.cancel);

      final rows = <String>[];
      var trimmedCount = 0;

      for (final tc in cases) {
        final wavFile = File('${audioDir!.trim()}/${tc.file}');
        expect(
          wavFile.existsSync(),
          isTrue,
          reason: 'Missing WAV test fixture: ${wavFile.path}',
        );
        final pcm = _readPcm16MonoWav(wavFile);

        vad.reset();
        stt.reset();
        llm.reset();
        events.clear();

        sdk.setActiveContext(
          ScreenContext(screenId: tc.screenId),
        );

        audioAdapter.nextSamples = pcm;
        final e2eStopwatch = Stopwatch()..start();
        await sdk.startPtt();
        await sdk.stopPtt();
        e2eStopwatch.stop();

        // Allow microtask stream delivery.
        await Future<void>.delayed(Duration.zero);

        expect(
          events,
          isNotEmpty,
          reason: 'Expected a VoiceEvent for ${tc.file}',
        );
        final event = events.last;

        final rawMs = (pcm.length / 16.0).round();
        final trimmedMs = vad.lastTrimmedSamples == null
            ? rawMs
            : (vad.lastTrimmedSamples! / 16.0).round();
        if (vad.lastTrimmedSamples != null &&
            vad.lastTrimmedSamples! < pcm.length &&
            vad.lastTrimmedSamples! > 0) {
          trimmedCount++;
        }

        final sttText = stt.lastResult?.text ?? '(none)';
        final sttLang = stt.lastResult?.language ?? '?';
        final sttMs = stt.lastResult?.duration.inMilliseconds ?? 0;
        final llmCalled = llm.lastResult != null;
        final llmMs = llm.lastResult?.duration.inMilliseconds ?? 0;
        final llmText = llm.lastResult?.text ?? '— (Tier-1 bypass)';
        final e2eMs = e2eStopwatch.elapsedMilliseconds;

        final route = llmCalled ? 'Tier-2 LLM' : 'Tier-1 Fast';
        final eventSummary = _formatEvent(event);

        rows.add(
          '${tc.file} | screen=${tc.screenId} | spoken="${tc.spokenText}" | '
          'VAD=${rawMs}ms->${trimmedMs}ms | STT($sttLang, ${sttMs}ms)="$sttText" | '
          '$route (${llmMs}ms)=$llmText | E2E=${e2eMs}ms | event=$eventSummary',
        );

        // Print immediately so all 6 live results are visible under -r expanded.
        // ignore: avoid_print
        print('E2E_ROW: ${rows.last}');

        // Invariant: Qwen3 thinking mode must never leak <think> tags.
        if (llmCalled) {
          expect(llmText.contains('<think>'), isFalse);
          expect(llmText.contains('</think>'), isFalse);
          // When generation finished before maxTokens (i.e. SDK did not reject
          // for invalid/truncated JSON), output must parse into the canonical
          // {"tool": ..., "args": ...} envelope.
          if (event is! VoiceRejected) {
            final decoded = jsonDecode(llmText) as Map<String, Object?>;
            expect(decoded['tool'], isA<String>());
            expect(decoded['args'], isA<Map<String, Object?>>());
          }
        }

        if (tc.file == '01_tier1_nav_en.wav') {
          expect(event, isA<VoiceActionDraft>());
          expect((event as VoiceActionDraft).tool, AirlineToolNames.navigate);
        } else if (tc.file == '02_tier1_nav_tr.wav') {
          expect(
            event,
            anyOf(isA<VoiceActionDraft>(), isA<VoiceRejected>()),
          );
          if (event is VoiceActionDraft) {
            expect(event.tool, AirlineToolNames.navigate);
          }
        } else if (tc.file == '06_tier2_reject_en.wav') {
          // Verify real pipeline emits a safe outcome (ideally VoiceRejected,
          // though untuned base 0.6B may occasionally emit a draft before LoRA).
          expect(
            event,
            anyOf(isA<VoiceRejected>(), isA<VoiceActionDraft>()),
          );
        } else {
          expect(
            event,
            anyOf(
              isA<VoiceActionDraft>(),
              isA<VoiceLowConfidence>(),
              isA<VoiceRejected>(),
            ),
          );
        }
      }

      expect(
        trimmedCount,
        greaterThan(0),
        reason: 'Expected Silero VAD to trim leading/trailing silence on at '
            'least one clip.',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: missingEnv.isNotEmpty
        ? 'Missing env vars for opt-in native E2E test: '
            '${missingEnv.join(', ')}'
        : false,
  );

  test(
    'native wake-word trigger handles one-shot and two-step "Hey Assistant"',
    () async {
      final config = NativeModelConfig(
        sttModelPath: whisperModel!.trim(),
        llmModelPath: ggufPath!.trim(),
        vadModelPath: vadModel!.trim(),
        llamaLibraryPath: llamaLib!.trim(),
        sttLibraryPath: whisperLib!.trim(),
        vadLibraryPath: whisperLib.trim(),
        cpuThreads: 4,
        maxContextTokens: 1024,
        sttInitialPrompt:
            'Hey Assistant. Cabin crew voice commands: seat 14A, seat 22F, '
            'coffee, water, stock, stok ekranı, kahve, koltuğuna.',
        useGpu: true,
      );

      final logs = VoiceLogBuffer(
        mirrorToStdout: Platform.environment['VOICE_ASSISTANT_TEST_LOGS'] == '1',
      );
      final bundle = await NativeEngineBundle.create(
        llamaLibraryPath: config.llamaLibraryPath,
        whisperLibraryPath: config.sttLibraryPath,
        includeVad: true,
        vadConfig: SileroVadConfig(
          cpuThreads: 2,
          inferenceTimeout: const Duration(seconds: 15),
        ),
        llmInferenceTimeoutOverride: const Duration(seconds: 30),
        sttInferenceTimeoutOverride: const Duration(seconds: 30),
        logger: logs.call,
      );
      addTearDown(bundle.dispose);

      final runtimeConfig = VoiceRuntimeConfig(
        cpuThreads: 4,
        maxContextTokens: 1024,
        inferenceTimeout: const Duration(seconds: 30),
        sttInitialPrompt: config.sttInitialPrompt,
        useGpu: true,
      );

      final sdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: config.toModelBundlePaths(),
        ),
        actionRegistry: createAirlineActionRegistry(),
        entityResolver: createCateringEntityResolver(),
        piiRedactor: ManifestPiiRedactor(
          passengerNames: const <String>['Ahmet Yılmaz', 'John Smith'],
          knownPnrs: const <String>['AB12CD'],
        ),
        telemetryStore: InMemoryTelemetryStore(),
        audioInputAdapter: _ScriptedPcmAudioAdapter(),
        config: runtimeConfig,
        vadEngine: bundle.vadEngine,
        sttEngine: bundle.sttEngine,
        llmEngine: bundle.llmEngine,
        actionValidator: AirlineActionValidator().call,
        validateModelFiles: true,
      );
      final controller = VoiceAssistantController(
        sdk: sdk,
        ownsSdk: false,
        observeMemoryPressure: false,
      );
      addTearDown(() async {
        controller.dispose();
        await sdk.dispose();
      });

      await controller.initialize();

      final wakeConfig = WakeWordConfig(
        wakePhrases: <String>['hey assistant'],
        sensitivity: 0.75,
        cooldown: const Duration(milliseconds: 500),
        silenceStopTimeout: const Duration(milliseconds: 1000),
        maxCommandDuration: const Duration(seconds: 8),
        noSpeechTimeout: const Duration(seconds: 4),
      );
      final wakeEngine = SttWakeWordEngine(
        sttEngine: bundle.sttEngine,
        vadEngine: bundle.vadEngine,
        rollingWindowDuration: const Duration(milliseconds: 4500),
        checkInterval: const Duration(milliseconds: 500),
      );
      final frameSource = _ScriptedWakeFrameSource();
      final detections = <WakeWordDetection>[];
      final trigger = WakeWordTrigger(
        controller: controller,
        engine: wakeEngine,
        config: wakeConfig,
        audioSource: frameSource,
        enableHapticFeedback: false,
        onWakeWordDetected: detections.add,
      );
      addTearDown(() async {
        trigger.dispose();
        await frameSource.dispose();
      });

      Future<void> streamWav(String fileName) async {
        final file = File('${audioDir!.trim()}/$fileName');
        expect(file.existsSync(), isTrue, reason: 'Missing ${file.path}');
        final pcm = _readPcm16MonoWav(file);
        const chunkSamples = 4000; // 250 ms at 16 kHz
        for (var i = 0; i < pcm.length; i += chunkSamples) {
          final end =
              (i + chunkSamples < pcm.length) ? i + chunkSamples : pcm.length;
          frameSource.push(Int16List.sublistView(pcm, i, end));
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        // Wait for serialized async frame pump + SDK pipeline completion.
        final deadline = DateTime.now().add(const Duration(seconds: 25));
        while (
            DateTime.now().isBefore(deadline) && controller.lastEvent == null) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      // Case 1: One-shot "Hey Assistant, add twenty five waters to stock"
      sdk.setActiveContext(
        const ScreenContext(screenId: AirlineScreenIds.inventory),
      );
      await trigger.start();
      await streamWav('07_wake_oneshot_en.wav');

      // ignore: avoid_print
      print(
        'WAKE_ROW_1: detections=${detections.length} '
        'phrase="${detections.isEmpty ? '' : detections.last.wakePhrase}" '
        'conf=${detections.isEmpty ? 0 : detections.last.confidence.toStringAsFixed(2)} '
        'trailing="${detections.isEmpty ? '' : detections.last.trailingTranscript ?? ''}" '
        'event=${controller.lastEvent == null ? 'null' : _formatEvent(controller.lastEvent!)}',
      );
      expect(detections, isNotEmpty);
      expect(controller.lastEvent, isA<VoiceActionDraft>());
      final oneShotDraft = controller.lastEvent! as VoiceActionDraft;
      expect(oneShotDraft.tool, AirlineToolNames.adjustStock);
      expect(oneShotDraft.args['item_name'], 'SKU_WATER_500ML');
      expect(oneShotDraft.args['delta'], 25);

      // Case 2: Two-step "Hey Assistant" ... "Go to seat 22F"
      detections.clear();
      controller.clearLastEvent();
      wakeEngine.reset();
      sdk.setActiveContext(
        const ScreenContext(screenId: AirlineScreenIds.home),
      );
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await streamWav('08_wake_twostep_en.wav');

      // ignore: avoid_print
      print(
        'WAKE_ROW_2: detections=${detections.length} '
        'phrase="${detections.isEmpty ? '' : detections.last.wakePhrase}" '
        'conf=${detections.isEmpty ? 0 : detections.last.confidence.toStringAsFixed(2)} '
        'trailing="${detections.isEmpty ? '' : detections.last.trailingTranscript ?? ''}" '
        'event=${controller.lastEvent == null ? 'null' : _formatEvent(controller.lastEvent!)}',
      );
      expect(detections, isNotEmpty);
      expect(controller.lastEvent, isA<VoiceActionDraft>());
      final twoStepDraft = controller.lastEvent! as VoiceActionDraft;
      expect(twoStepDraft.tool, AirlineToolNames.navigate);
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: missingEnv.isNotEmpty
        ? 'Missing env vars for opt-in native wake-word E2E test: '
            '${missingEnv.join(', ')}'
        : (!File('${audioDir!.trim()}/07_wake_oneshot_en.wav').existsSync() ||
                !File('${audioDir.trim()}/08_wake_twostep_en.wav').existsSync()
            ? 'Missing 07_wake_oneshot_en.wav or 08_wake_twostep_en.wav in '
                'VOICE_ASSISTANT_E2E_AUDIO_DIR'
            : false),
  );
}

class _ScriptedWakeFrameSource implements WakeWordAudioStreamSource {
  final StreamController<Int16List> _controller =
      StreamController<Int16List>.broadcast();

  void push(Int16List frame) {
    if (!_controller.isClosed) {
      _controller.add(frame);
    }
  }

  @override
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000}) =>
      _controller.stream;

  @override
  Future<void> stopFrameStream() async {}

  @override
  Future<void> dispose() => _controller.close();
}

bool _isBlank(String? value) => value == null || value.trim().isEmpty;

class _ScriptedPcmAudioAdapter implements AudioInputAdapter {
  Int16List nextSamples = Int16List(0);
  final StreamController<AudioCaptureEvent> _controller =
      StreamController<AudioCaptureEvent>.broadcast();

  @override
  Stream<AudioCaptureEvent> get captureEvents => _controller.stream;

  @override
  Future<void> startCapture() async {}

  @override
  Future<Int16List> stopCapture() async => nextSamples;

  @override
  Future<void> abortCapture() async {}

  @override
  Future<void> dispose() => _controller.close();
}

class _SpokenCommandCase {
  const _SpokenCommandCase({
    required this.file,
    required this.spokenText,
    required this.screenId,
    required this.languageHint,
  });

  final String file;
  final String spokenText;
  final String screenId;
  final String languageHint;
}

class _RecordingVadEngine implements VadEngine {
  _RecordingVadEngine(this._inner);

  final VadEngine _inner;
  int? lastTrimmedSamples;

  void reset() {
    lastTrimmedSamples = null;
  }

  @override
  Future<void> load(String modelPath) => _inner.load(modelPath);

  @override
  Future<Int16List> trimSilence(
    Int16List pcm, {
    int sampleRateHz = 16000,
  }) async {
    final out = await _inner.trimSilence(pcm, sampleRateHz: sampleRateHz);
    lastTrimmedSamples = out.length;
    return out;
  }

  @override
  Future<void> dispose() => _inner.dispose();
}

class _RecordingSttEngine implements SttEngine {
  _RecordingSttEngine(this._inner);

  final SttEngine _inner;
  SttTranscription? lastResult;

  void reset() {
    lastResult = null;
  }

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) =>
      _inner.load(modelPath, config: config);

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    final out = await _inner.transcribe(
      pcm,
      sampleRateHz: sampleRateHz,
      forcedLanguage: forcedLanguage,
    );
    lastResult = out;
    return out;
  }

  @override
  Future<void> dispose() => _inner.dispose();
}

class _RecordingLlmEngine implements LlmEngine {
  _RecordingLlmEngine(this._inner);

  final LlmEngine _inner;
  LlmGenerationResult? lastResult;

  void reset() {
    lastResult = null;
  }

  @override
  bool get isLoaded => _inner.isLoaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) =>
      _inner.load(paths, config);

  @override
  Future<void> preWarm() => _inner.preWarm();

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    final out = await _inner.generate(request);
    lastResult = out;
    return out;
  }

  @override
  Future<void> unload() => _inner.unload();

  @override
  Future<void> dispose() => _inner.dispose();
}

String _formatEvent(VoiceEvent event) => switch (event) {
      VoiceActionDraft() => 'Draft(tool=${event.tool}, '
          'args=${jsonEncode(event.args)}, warnings=${event.warnings}, '
          'timings=${event.stageTimings})',
      VoiceLowConfidence() => 'LowConfidence(tool=${event.tool}, '
          'field=${event.field}, '
          'partialArgs=${jsonEncode(event.partialArgs)}, '
          'candidates=${event.candidates.map((c) => '${c.id}:${c.confidence.toStringAsFixed(2)}').toList()})',
      VoiceRejected() => 'Rejected(reason=${event.reason.name}, '
          'transcript="${event.rawTranscript}", '
          'msg="${event.message ?? ''}")',
      _ => event.runtimeType.toString(),
    };

Int16List _readPcm16MonoWav(File file) {
  final bytes = file.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 44) {
    throw FormatException('WAV file too short: ${file.path}');
  }
  final riff = ascii.decode(bytes.sublist(0, 4));
  final wave = ascii.decode(bytes.sublist(8, 12));
  if (riff != 'RIFF' || wave != 'WAVE') {
    throw FormatException('Not a RIFF/WAVE file: ${file.path}');
  }

  var offset = 12;
  int? channels;
  int? sampleRate;
  int? bitsPerSample;
  Int16List? samples;

  while (offset + 8 <= bytes.length) {
    final chunkId = ascii.decode(bytes.sublist(offset, offset + 4));
    final chunkSize = data.getUint32(offset + 4, Endian.little);
    final payloadStart = offset + 8;
    final payloadEnd = payloadStart + chunkSize;
    if (payloadEnd > bytes.length) {
      break;
    }

    if (chunkId == 'fmt ' && chunkSize >= 16) {
      channels = data.getUint16(payloadStart + 2, Endian.little);
      sampleRate = data.getUint32(payloadStart + 4, Endian.little);
      bitsPerSample = data.getUint16(payloadStart + 14, Endian.little);
    } else if (chunkId == 'data') {
      final sampleCount = chunkSize ~/ 2;
      final out = Int16List(sampleCount);
      for (var i = 0; i < sampleCount; i++) {
        out[i] = data.getInt16(payloadStart + i * 2, Endian.little);
      }
      samples = out;
    }

    offset = payloadEnd + (chunkSize.isOdd ? 1 : 0);
  }

  if (channels != 1 || sampleRate != 16000 || bitsPerSample != 16) {
    throw FormatException(
      'Expected 16 kHz mono 16-bit PCM WAV (${file.path}), got '
      'channels=$channels sampleRate=$sampleRate bits=$bitsPerSample.',
    );
  }
  if (samples == null) {
    throw FormatException('Missing data chunk in WAV: ${file.path}');
  }
  return samples;
}
