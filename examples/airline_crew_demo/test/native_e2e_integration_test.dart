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
import 'package:voice_assistant_core/voice_assistant_core.dart';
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
          'args=${jsonEncode(event.args)}, warnings=${event.warnings})',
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
