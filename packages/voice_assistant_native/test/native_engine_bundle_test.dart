import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

// Isolate-local counters verifying all drivers run in a single worker isolate.
int _llmUnloadCount = 0;
int _sttUnloadCount = 0;
int _vadUnloadCount = 0;
int _llmDisposeCount = 0;
int _sttDisposeCount = 0;
int _vadDisposeCount = 0;

int _currentIsolateId() => identityHashCode(Isolate.current);

NativeLlmDriver _fakeLlmFactory(String? libraryPath) => _FakeBundleLlmDriver();
NativeSttDriver _fakeSttFactory(String? libraryPath) => _FakeBundleSttDriver();
NativeVadDriver _fakeVadFactory(String? libraryPath) => _FakeBundleVadDriver();

class _FakeBundleLlmDriver implements NativeLlmDriver {
  bool _loaded = false;
  VoiceRuntimeConfig? _config;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(ModelBundlePaths paths, VoiceRuntimeConfig config) {
    _config = config;
    _loaded = true;
  }

  @override
  void preWarm() {}

  @override
  bool validateGrammar(String grammarGbnf) => _loaded;

  @override
  NativeGenerateOutput generate(
    LlmGenerationRequest request, {
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!_loaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'LLM driver not loaded.',
      );
    }
    final cfg = _config!;
    return NativeGenerateOutput(
      text: 'iso=${_currentIsolateId()};'
          'useGpu=${cfg.useGpu};'
          'prompt=${cfg.sttInitialPrompt ?? ""};'
          'lang=${cfg.forcedLanguage ?? ""};'
          'unloads=$_llmUnloadCount,$_sttUnloadCount,$_vadUnloadCount;'
          'disposes=$_llmDisposeCount,$_sttDisposeCount,$_vadDisposeCount',
      duration: const Duration(milliseconds: 5),
      tokensGenerated: 10,
    );
  }

  @override
  void unload() {
    _llmUnloadCount++;
    _loaded = false;
  }

  @override
  void dispose() {
    _llmDisposeCount++;
    _loaded = false;
  }
}

class _FakeBundleSttDriver implements NativeSttDriver {
  bool _loaded = false;
  VoiceRuntimeConfig? _config;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(String modelPath, VoiceRuntimeConfig config) {
    _config = config;
    _loaded = true;
  }

  @override
  NativeSttOutput transcribe(
    Int16List pcm, {
    required int sampleRateHz,
    String? forcedLanguage,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!_loaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'STT driver not loaded.',
      );
    }
    final cfg = _config!;
    return NativeSttOutput(
      text: 'iso=${_currentIsolateId()};'
          'useGpu=${cfg.useGpu};'
          'prompt=${cfg.sttInitialPrompt ?? ""};'
          'cfgLang=${cfg.forcedLanguage ?? ""};'
          'reqLang=${forcedLanguage ?? ""};'
          'unloads=$_llmUnloadCount,$_sttUnloadCount,$_vadUnloadCount',
      duration: const Duration(milliseconds: 7),
      language: forcedLanguage ?? cfg.forcedLanguage,
      averageConfidence: 0.91,
    );
  }

  @override
  void unload() {
    _sttUnloadCount++;
    _loaded = false;
  }

  @override
  void dispose() {
    _sttDisposeCount++;
    _loaded = false;
  }
}

class _FakeBundleVadDriver implements NativeVadDriver {
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(
    String modelPath, {
    Map<String, Object?> options = const <String, Object?>{},
  }) {
    _loaded = true;
  }

  @override
  NativeVadOutput trimSilence(
    Int16List pcm, {
    required int sampleRateHz,
    required bool enableNoiseSuppression,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!_loaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'VAD driver not loaded.',
      );
    }
    // Encode the worker isolate id into the first two int16 samples so tests
    // can assert VAD ran in the same isolate as LLM and STT.
    final isoId = _currentIsolateId() & 0x7FFF;
    return NativeVadOutput(
      pcm: Int16List.fromList(<int>[isoId, pcm.length]),
      duration: const Duration(milliseconds: 2),
    );
  }

  @override
  void unload() {
    _vadUnloadCount++;
    _loaded = false;
  }

  @override
  void dispose() {
    _vadDisposeCount++;
    _loaded = false;
  }
}

String _extractTag(String text, String key) {
  final match = RegExp('$key=([^;]+)').firstMatch(text);
  return match?.group(1) ?? '';
}

void main() {
  late Directory tempDir;
  late File fakeLlmModel;
  late File fakeSttModel;
  late File fakeVadModel;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('va_bundle_test_');
    fakeLlmModel = File('${tempDir.path}/qwen3.gguf')
      ..writeAsBytesSync(List<int>.filled(1024, 1));
    fakeSttModel = File('${tempDir.path}/ggml-whisper.bin')
      ..writeAsBytesSync(List<int>.filled(1024, 2));
    fakeVadModel = File('${tempDir.path}/ggml-silero-vad.bin')
      ..writeAsBytesSync(List<int>.filled(1024, 3));
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  ModelBundlePaths validPaths() => ModelBundlePaths(
        sttModelPath: fakeSttModel.path,
        llmModelPath: fakeLlmModel.path,
        vadModelPath: fakeVadModel.path,
      );

  Int16List sampleSpeech() {
    final pcm = Int16List(320);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = (math.sin(2 * math.pi * 800 * (i / 16000.0)) * 5000).round();
    }
    return pcm;
  }

  group('Shared-worker LlamaCppLlmEngine disposal', () {
    test('dispose() unloads LLM driver without disposing shared worker',
        () async {
      final worker = await NativeWorkerIsolate.spawn(
        driverFactory: _fakeLlmFactory,
        sttDriverFactory: _fakeSttFactory,
      );
      addTearDown(worker.dispose);

      final llm = LlamaCppLlmEngine(worker: worker);
      final stt = SttNativeEngine(worker: worker);
      addTearDown(stt.dispose);

      await llm.load(validPaths(), VoiceRuntimeConfig.defaults);
      await stt.load(fakeSttModel.path);
      expect(llm.isLoaded, isTrue);
      expect(stt.isLoaded, isTrue);

      await llm.dispose();
      await llm.dispose(); // idempotent
      expect(llm.isLoaded, isFalse);
      expect(worker.isDisposed, isFalse);

      await expectLater(
        () => llm.generate(const LlmGenerationRequest(prompt: 'after')),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.disposed,
          ),
        ),
      );

      // STT on the same shared worker remains functional and observes the LLM
      // unload (not worker disposal).
      final sttOut = await stt.transcribe(sampleSpeech());
      expect(_extractTag(sttOut.text, 'unloads'), startsWith('1,'));

      await stt.dispose();
      expect(worker.isDisposed, isFalse);

      await worker.dispose();
      expect(worker.isDisposed, isTrue);
    });

    test('load() throws disposed when external shared worker is disposed',
        () async {
      final worker = await NativeWorkerIsolate.spawn(
        driverFactory: _fakeLlmFactory,
      );
      await worker.dispose();

      final llm = LlamaCppLlmEngine(worker: worker);
      addTearDown(llm.dispose);

      await expectLater(
        () => llm.load(validPaths(), VoiceRuntimeConfig.defaults),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.disposed,
          ),
        ),
      );
    });
  });

  group('NativeEngineBundle lifecycle & single-isolate guarantee', () {
    test('create() runs LLM, STT, and VAD inside one worker isolate', () async {
      final bundle = await NativeEngineBundle.create(
        llamaDriverFactory: _fakeLlmFactory,
        sttDriverFactory: _fakeSttFactory,
        vadDriverFactory: _fakeVadFactory,
        vadConfig: SileroVadConfig(enableNoiseSuppression: false),
      );
      addTearDown(bundle.dispose);

      expect(bundle.vadEngine, isNotNull);
      expect(bundle.worker.isDisposed, isFalse);

      final config = VoiceRuntimeConfig(
        cpuThreads: 2,
        maxContextTokens: 512,
        forcedLanguage: 'tr',
        sttInitialPrompt: 'TK1923 İstanbul kabin kahve çay',
        useGpu: true,
      );

      await bundle.vadEngine!.load(fakeVadModel.path);
      await bundle.sttEngine.load(fakeSttModel.path, config: config);
      await bundle.llmEngine.load(validPaths(), config);

      final vadOut = await bundle.vadEngine!.trimSilence(sampleSpeech());
      final sttOut = await bundle.sttEngine.transcribe(
        sampleSpeech(),
        forcedLanguage: 'tr',
      );
      final llmOut = await bundle.llmEngine.generate(
        const LlmGenerationRequest(prompt: 'test'),
      );

      final llmIso = _extractTag(llmOut.text, 'iso');
      final sttIso = _extractTag(sttOut.text, 'iso');
      expect(llmIso, isNotEmpty);
      expect(llmIso, equals(sttIso));
      expect(vadOut.first, equals(int.parse(llmIso) & 0x7FFF));

      // Config forwarding: useGpu, sttInitialPrompt, and forcedLanguage.
      expect(_extractTag(llmOut.text, 'useGpu'), 'true');
      expect(
        _extractTag(llmOut.text, 'prompt'),
        'TK1923 İstanbul kabin kahve çay',
      );
      expect(_extractTag(llmOut.text, 'lang'), 'tr');

      expect(_extractTag(sttOut.text, 'useGpu'), 'true');
      expect(
        _extractTag(sttOut.text, 'prompt'),
        'TK1923 İstanbul kabin kahve çay',
      );
      expect(_extractTag(sttOut.text, 'cfgLang'), 'tr');
      expect(_extractTag(sttOut.text, 'reqLang'), 'tr');

      // Disposing the bundle unloads all engines and disposes the worker once.
      await bundle.dispose();
      await bundle.dispose(); // idempotent
      expect(bundle.isDisposed, isTrue);
      expect(bundle.worker.isDisposed, isTrue);
      expect(bundle.llmEngine.isLoaded, isFalse);
      expect(bundle.sttEngine.isLoaded, isFalse);
      expect(bundle.vadEngine!.isLoaded, isFalse);
    });

    test('create(includeVad: false) omits vadEngine cleanly', () async {
      final bundle = await NativeEngineBundle.create(
        includeVad: false,
        llamaDriverFactory: _fakeLlmFactory,
        sttDriverFactory: _fakeSttFactory,
        vadDriverFactory: _fakeVadFactory,
      );
      addTearDown(bundle.dispose);

      expect(bundle.vadEngine, isNull);

      final cpuConfig = VoiceRuntimeConfig.defaults;
      await bundle.sttEngine.load(fakeSttModel.path, config: cpuConfig);
      await bundle.llmEngine.load(validPaths(), cpuConfig);

      final sttOut = await bundle.sttEngine.transcribe(sampleSpeech());
      final llmOut = await bundle.llmEngine.generate(
        const LlmGenerationRequest(prompt: 'cpu'),
      );
      expect(_extractTag(sttOut.text, 'useGpu'), 'false');
      expect(_extractTag(llmOut.text, 'useGpu'), 'false');
      expect(_extractTag(sttOut.text, 'iso'), _extractTag(llmOut.text, 'iso'));

      await bundle.dispose();
      expect(bundle.worker.isDisposed, isTrue);
    });
  });
}
