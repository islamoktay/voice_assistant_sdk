import 'dart:io';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

/// Top-level factory creating a controllable fake driver inside a real spawned
/// worker isolate.
NativeLlmDriver _fakeDriverFactory(String? libraryPath) =>
    _FakeNativeLlmDriver(libraryPath: libraryPath);

class _FakeNativeLlmDriver implements NativeLlmDriver {
  _FakeNativeLlmDriver({required this.libraryPath});

  final String? libraryPath;
  bool _isLoaded = false;
  int _preWarmCount = 0;
  ModelBundlePaths? _lastPaths;
  VoiceRuntimeConfig? _lastConfig;

  @override
  bool get isLoaded => _isLoaded;

  @override
  void load(ModelBundlePaths paths, VoiceRuntimeConfig config) {
    if (paths.llmModelPath.contains('fail_load')) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.modelLoadFailed,
        message: 'Simulated model load failure.',
      );
    }
    _lastPaths = paths;
    _lastConfig = config;
    _isLoaded = true;
  }

  @override
  void preWarm() {
    if (_isLoaded) {
      _preWarmCount++;
    }
  }

  @override
  bool validateGrammar(String grammarGbnf) {
    if (!_isLoaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Not loaded.',
      );
    }
    if (grammarGbnf.contains('INVALID_GRAMMAR')) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.grammarInvalid,
        message: 'Simulated invalid GBNF grammar.',
      );
    }
    return grammarGbnf.contains('root ::=') || grammarGbnf.contains('root::=');
  }

  @override
  NativeGenerateOutput generate(
    LlmGenerationRequest request, {
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!_isLoaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Not loaded.',
      );
    }

    if (request.prompt.contains('__SLOW_LOOP__')) {
      final sw = Stopwatch()..start();
      while (sw.elapsed < const Duration(seconds: 5)) {
        if (isCancelled()) {
          sw.stop();
          return NativeGenerateOutput(
            text: '',
            duration: sw.elapsed,
            tokensGenerated: 0,
            cancelled: true,
          );
        }
        // Busy-wait briefly inside synchronous worker loop, mirroring a
        // blocking native decode step polled via the shared C-heap abort flag.
        sleep(const Duration(milliseconds: 5));
      }
      sw.stop();
      return NativeGenerateOutput(
        text: '{"tool":"reject_action","args":{}}',
        duration: sw.elapsed,
        tokensGenerated: 8,
      );
    }

    final grammar = request.grammarGbnf;
    if (grammar != null && grammar.contains('INVALID_GRAMMAR')) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.grammarInvalid,
        message: 'Simulated grammar parse error.',
      );
    }

    final config = _lastConfig!;
    final paths = _lastPaths!;
    final response =
        '{"prompt":"${request.prompt}","threads":${config.cpuThreads},'
        '"ctx":${config.maxContextTokens},"preWarm":$_preWarmCount,'
        '"hasGrammar":${grammar != null && grammar.isNotEmpty},'
        '"hasLora":${paths.loraAdapterPath != null},'
        '"abortFlagSet":${abortFlagAddress != 0}}';
    return NativeGenerateOutput(
      text: response,
      duration: const Duration(milliseconds: 12),
      tokensGenerated: 24,
    );
  }

  @override
  void unload() {
    _isLoaded = false;
  }

  @override
  void dispose() {
    _isLoaded = false;
  }
}

void main() {
  late Directory tempDir;
  late File fakeModelFile;
  late File emptyModelFile;
  late File fakeLoraFile;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('va_native_test_');
    fakeModelFile = File('${tempDir.path}/model.gguf')
      ..writeAsBytesSync(List<int>.filled(4096, 1));
    emptyModelFile = File('${tempDir.path}/empty.gguf')
      ..writeAsBytesSync(const <int>[]);
    fakeLoraFile = File('${tempDir.path}/adapter.gguf')
      ..writeAsBytesSync(List<int>.filled(512, 2));
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  ModelBundlePaths validPaths({String? loraPath}) => ModelBundlePaths(
        sttModelPath: '${tempDir.path}/stt.bin',
        llmModelPath: fakeModelFile.path,
        loraAdapterPath: loraPath,
      );

  group('PosixPageCacheHelper & LibraryResolver', () {
    test('reports positive runtime page size and 16 KB compatibility', () {
      const helper = PosixPageCacheHelper();
      final pageSize = helper.runtimePageSizeBytes();
      if (Platform.isMacOS || Platform.isLinux) {
        expect(pageSize, isNotNull);
        expect(pageSize!, greaterThan(0));
        expect(helper.is16KbPageCompatible(), isTrue);
      }
    });

    test('prefetchFile handles missing, empty, and valid files', () {
      const helper = PosixPageCacheHelper();
      expect(helper.prefetchFile('${tempDir.path}/missing.gguf'), isFalse);
      expect(helper.prefetchFile(emptyModelFile.path), isFalse);
      if (Platform.isMacOS || Platform.isLinux) {
        expect(helper.prefetchFile(fakeModelFile.path), isTrue);
      }
    });

    test('resolvePath prefers explicit path over defaults', () {
      expect(
        LlamaCppLibraryResolver.resolvePath(
          explicitPath: '  /opt/custom/libllama.dylib  ',
        ),
        '/opt/custom/libllama.dylib',
      );
      expect(LlamaCppLibraryResolver.resolvePath(), isNotNull);
    });

    test('verifyLlamaAbi passes on null/0 and throws on struct size mismatch',
        () {
      const helper = PosixPageCacheHelper();
      expect(() => helper.verifyLlamaAbi(), returnsNormally);
      expect(
        () => helper.verifyLlamaAbi(
          nativeModelParamsSize: 0,
          nativeContextParamsSize: 0,
        ),
        returnsNormally,
      );
      expect(
        () => helper.verifyLlamaAbi(nativeModelParamsSize: 1),
        throwsA(
          isA<NativeEngineException>()
              .having(
                  (e) => e.code, 'code', NativeEngineErrorCode.modelLoadFailed)
              .having(
                  (e) => e.message, 'message', contains('llama_model_params')),
        ),
      );
      expect(
        () => helper.verifyLlamaAbi(nativeContextParamsSize: 1),
        throwsA(
          isA<NativeEngineException>()
              .having(
                  (e) => e.code, 'code', NativeEngineErrorCode.modelLoadFailed)
              .having(
                (e) => e.message,
                'message',
                contains('llama_context_params'),
              ),
        ),
      );
    });

    test('verifyWhisperAbi passes on null/0 and throws on struct size mismatch',
        () {
      expect(() => verifyWhisperAbi(), returnsNormally);
      expect(() => verifyWhisperAbi(nativeFullParamsSize: 0), returnsNormally);
      expect(
        () => verifyWhisperAbi(nativeFullParamsSize: 1),
        throwsA(
          isA<NativeEngineException>()
              .having(
                  (e) => e.code, 'code', NativeEngineErrorCode.modelLoadFailed)
              .having(
                  (e) => e.message, 'message', contains('whisper_full_params')),
        ),
      );
    });
  });

  group('LlamaCppLlmEngine graceful error handling', () {
    test('throws modelNotFound when model file does not exist', () async {
      final engine = LlamaCppLlmEngine(driverFactory: _fakeDriverFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.load(
          ModelBundlePaths(
            sttModelPath: '${tempDir.path}/stt.bin',
            llmModelPath: '${tempDir.path}/nonexistent.gguf',
          ),
          VoiceRuntimeConfig.defaults,
        ),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );
      expect(engine.isLoaded, isFalse);
    });

    test('throws modelNotFound when model file is empty', () async {
      final engine = LlamaCppLlmEngine(driverFactory: _fakeDriverFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.load(
          ModelBundlePaths(
            sttModelPath: '${tempDir.path}/stt.bin',
            llmModelPath: emptyModelFile.path,
          ),
          VoiceRuntimeConfig.defaults,
        ),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );
    });

    test('throws modelNotFound when LoRA adapter file is missing', () async {
      final engine = LlamaCppLlmEngine(driverFactory: _fakeDriverFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.load(
          validPaths(loraPath: '${tempDir.path}/missing_lora.gguf'),
          VoiceRuntimeConfig.defaults,
        ),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );
    });

    test('throws libraryNotFound when stock libllama is absent', () async {
      final engine = LlamaCppLlmEngine(
        libraryPath: '${tempDir.path}/does_not_exist_libllama.dylib',
      );
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.load(validPaths(), VoiceRuntimeConfig.defaults),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.libraryNotFound,
          ),
        ),
      );
      expect(engine.isLoaded, isFalse);
    });

    test('throws notLoaded when generate or validateGrammar called unloaded',
        () async {
      final engine = LlamaCppLlmEngine(driverFactory: _fakeDriverFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.generate(const LlmGenerationRequest(prompt: 'hi')),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.notLoaded,
          ),
        ),
      );
      await expectLater(
        () => engine.validateGrammar('root ::= "ok"'),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.notLoaded,
          ),
        ),
      );
    });
  });

  group('NativeWorkerIsolate protocol & lifecycle', () {
    test('load, preWarm, generate (UTF-8 Turkish), grammar, unload, reload',
        () async {
      final engine = LlamaCppLlmEngine(driverFactory: _fakeDriverFactory);
      addTearDown(engine.dispose);

      final diagnostics = engine.inspectRuntime();
      expect(diagnostics.resolvedLibraryPath, isNotNull);

      // preWarm before load is a safe no-op.
      await engine.preWarm();

      final config = VoiceRuntimeConfig(
        cpuThreads: 3,
        maxContextTokens: 512,
      );
      await engine.load(validPaths(loraPath: fakeLoraFile.path), config);
      expect(engine.isLoaded, isTrue);

      await engine.preWarm();

      final compiled = const SchemaGbnfCompiler().compile(
        'test_screen',
        const <ActionSchema>[
          ActionSchema(
            name: 'navigate',
            description: 'Open screen',
            parametersSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'target': <String, Object?>{'type': 'string'},
              },
              'required': <String>['target'],
            },
          ),
        ],
      );
      expect(await engine.validateGrammar(compiled.gbnf), isTrue);

      const turkishPrompt = 'İç hatlar 14A\u2019ya 2 kahve götür — ğşıİöüç';
      final result = await engine.generate(
        LlmGenerationRequest(
          prompt: turkishPrompt,
          grammarGbnf: compiled.gbnf,
          maxTokens: 64,
        ),
      );
      expect(result.tokensGenerated, 24);
      expect(result.duration, const Duration(milliseconds: 12));
      expect(result.text, contains(turkishPrompt));
      expect(result.text, contains('"threads":3'));
      expect(result.text, contains('"ctx":512'));
      expect(result.text, contains('"preWarm":1'));
      expect(result.text, contains('"hasGrammar":true'));
      expect(result.text, contains('"hasLora":true'));
      expect(result.text, contains('"abortFlagSet":true'));

      // Unload keeps the engine reloadable.
      await engine.unload();
      expect(engine.isLoaded, isFalse);

      await engine.load(validPaths(), VoiceRuntimeConfig.defaults);
      expect(engine.isLoaded, isTrue);

      // Idempotent dispose.
      await engine.dispose();
      await engine.dispose();
      expect(engine.isLoaded, isFalse);

      await expectLater(
        () => engine.load(validPaths(), VoiceRuntimeConfig.defaults),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.disposed,
          ),
        ),
      );
    });

    test('propagates typed worker errors across the isolate boundary',
        () async {
      final engine = LlamaCppLlmEngine(driverFactory: _fakeDriverFactory);
      addTearDown(engine.dispose);

      await engine.load(validPaths(), VoiceRuntimeConfig.defaults);
      await expectLater(
        () => engine.validateGrammar('INVALID_GRAMMAR'),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.grammarInvalid,
          ),
        ),
      );
    });

    test('enforces cooperative timeout via shared native abort flag', () async {
      final engine = LlamaCppLlmEngine(
        driverFactory: _fakeDriverFactory,
        inferenceTimeoutOverride: const Duration(milliseconds: 80),
      );
      addTearDown(engine.dispose);

      await engine.load(validPaths(), VoiceRuntimeConfig.defaults);

      final sw = Stopwatch()..start();
      await expectLater(
        () => engine.generate(
          const LlmGenerationRequest(prompt: '__SLOW_LOOP__'),
        ),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.timeout,
          ),
        ),
      );
      sw.stop();

      // Must abort well before the 5-second simulated native loop.
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(engine.isGenerating, isFalse);
    });

    test('supports explicit cooperative cancellation mid-generation', () async {
      final engine = LlamaCppLlmEngine(
        driverFactory: _fakeDriverFactory,
        inferenceTimeoutOverride: const Duration(seconds: 5),
      );
      addTearDown(engine.dispose);

      await engine.load(validPaths(), VoiceRuntimeConfig.defaults);

      final future = engine.generate(
        const LlmGenerationRequest(prompt: '__SLOW_LOOP__'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      engine.cancelActiveGeneration();

      await expectLater(
        () => future,
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.cancelled,
          ),
        ),
      );
      expect(engine.isGenerating, isFalse);
    });

    test('guards against concurrent generate calls', () async {
      final engine = LlamaCppLlmEngine(
        driverFactory: _fakeDriverFactory,
        inferenceTimeoutOverride: const Duration(seconds: 5),
      );
      addTearDown(engine.dispose);

      await engine.load(validPaths(), VoiceRuntimeConfig.defaults);

      final first = engine.generate(
        const LlmGenerationRequest(prompt: '__SLOW_LOOP__'),
      );
      await expectLater(
        () => engine.generate(const LlmGenerationRequest(prompt: 'second')),
        throwsA(isA<StateError>()),
      );

      engine.cancelActiveGeneration();
      await expectLater(
        () => first,
        throwsA(isA<NativeEngineException>()),
      );
    });
  });
}
