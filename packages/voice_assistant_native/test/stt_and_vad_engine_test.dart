import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

// Top-level factories executed inside spawned NativeWorkerIsolate instances.
NativeLlmDriver _fakeLlmFactory(String? libraryPath) => _FakeLlmDriver();
NativeSttDriver _fakeSttFactory(String? libraryPath) => _FakeSttDriver();
NativeVadDriver _fakeVadFactory(String? libraryPath) => _FakeVadDriver();

class _FakeLlmDriver implements NativeLlmDriver {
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
  }) {
    return NativeGenerateOutput(
      text: '{"tool":"reject_action","args":{}}',
      duration: const Duration(milliseconds: 5),
      tokensGenerated: 8,
    );
  }

  @override
  bool validateGrammar(String grammarGbnf) => _loaded;

  @override
  void unload() {
    _loaded = false;
  }

  @override
  void dispose() {
    _loaded = false;
  }
}

class _FakeSttDriver implements NativeSttDriver {
  bool _loaded = false;
  VoiceRuntimeConfig? _config;

  @override
  bool get isLoaded => _loaded;

  @override
  void load(String modelPath, VoiceRuntimeConfig config) {
    if (modelPath.contains('fail_load')) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.modelLoadFailed,
        message: 'Simulated STT model load failure.',
      );
    }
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
    // Sentinel negative sample triggers cooperative slow loop for timeout /
    // cancellation tests.
    if (pcm.isNotEmpty &&
        pcm[0] == -32768 &&
        pcm.length >= 2 &&
        pcm[1] == 1234) {
      final sw = Stopwatch()..start();
      while (sw.elapsed < const Duration(seconds: 5)) {
        if (isCancelled()) {
          sw.stop();
          return NativeSttOutput(
            text: '',
            duration: sw.elapsed,
            cancelled: true,
          );
        }
        sleep(const Duration(milliseconds: 5));
      }
      sw.stop();
      return NativeSttOutput(
        text: 'late',
        duration: sw.elapsed,
      );
    }

    final threads = _config?.cpuThreads ?? 0;
    final lang = forcedLanguage ?? 'tr';
    final task = WhisperCppNativeSttDriver.taskMode;
    final abortOk = abortFlagAddress != 0;
    // Emit Turkish UTF-8 text confirming task=transcribe, threads, and abort flag.
    return NativeSttOutput(
      text: 'Koltuk 14A\u2019ya iki kahve '
          '[task=$task,threads=$threads,rate=$sampleRateHz,abort=$abortOk]',
      duration: const Duration(milliseconds: 18),
      language: lang,
      averageConfidence: 0.94,
    );
  }

  @override
  void unload() {
    _loaded = false;
  }

  @override
  void dispose() {
    _loaded = false;
  }
}

class _FakeVadDriver implements NativeVadDriver {
  bool _loaded = false;
  Map<String, Object?> _options = const <String, Object?>{};
  final CabinNoiseSuppressor _suppressor = const CabinNoiseSuppressor();

  @override
  bool get isLoaded => _loaded;

  @override
  void load(
    String modelPath, {
    Map<String, Object?> options = const <String, Object?>{},
  }) {
    if (modelPath.contains('fail_load')) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.modelLoadFailed,
        message: 'Simulated VAD model load failure.',
      );
    }
    _options = Map<String, Object?>.from(options);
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

    // Sentinel pattern for cooperative timeout/cancel tests.
    if (pcm.isNotEmpty &&
        pcm[0] == -32768 &&
        pcm.length >= 2 &&
        pcm[1] == 5678) {
      final sw = Stopwatch()..start();
      while (sw.elapsed < const Duration(seconds: 5)) {
        if (isCancelled()) {
          sw.stop();
          return NativeVadOutput(
            pcm: Int16List(0),
            duration: sw.elapsed,
            cancelled: true,
          );
        }
        sleep(const Duration(milliseconds: 5));
      }
      sw.stop();
      return NativeVadOutput(pcm: Int16List(0), duration: sw.elapsed);
    }

    final detectionPcm = enableNoiseSuppression
        ? _suppressor.process(pcm, sampleRateHz: sampleRateHz)
        : pcm;

    final absThreshold =
        ((_options['threshold'] as num?)?.toDouble() ?? 0.5) * 1000;
    var first = -1;
    var last = -1;
    for (var i = 0; i < detectionPcm.length; i++) {
      if (detectionPcm[i].abs() >= absThreshold) {
        if (first < 0) {
          first = i;
        }
        last = i;
      }
    }
    if (first < 0 || last < first) {
      return NativeVadOutput(
        pcm: Int16List(0),
        duration: const Duration(milliseconds: 3),
      );
    }

    final returnSuppressed =
        (_options['returnSuppressedAudio'] as bool?) ?? false;
    final source =
        (enableNoiseSuppression && returnSuppressed) ? detectionPcm : pcm;
    return NativeVadOutput(
      pcm: Int16List.fromList(source.sublist(first, last + 1)),
      duration: const Duration(milliseconds: 4),
    );
  }

  @override
  void unload() {
    _loaded = false;
  }

  @override
  void dispose() {
    _loaded = false;
  }
}

void main() {
  late Directory tempDir;
  late File fakeSttModel;
  late File fakeVadModel;
  late File fakeLlmModel;
  late File emptyModel;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('va_stt_vad_test_');
    fakeSttModel = File('${tempDir.path}/ggml-base.bin')
      ..writeAsBytesSync(List<int>.filled(2048, 3));
    fakeVadModel = File('${tempDir.path}/ggml-silero-vad.bin')
      ..writeAsBytesSync(List<int>.filled(1024, 4));
    fakeLlmModel = File('${tempDir.path}/qwen3.gguf')
      ..writeAsBytesSync(List<int>.filled(2048, 5));
    emptyModel = File('${tempDir.path}/empty.bin')
      ..writeAsBytesSync(const <int>[]);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('PCM, language & resolver helpers', () {
    test('convertPcm16ToFloat32 normalizes and bounds signed 16-bit samples',
        () {
      final pcm =
          Int16List.fromList(const <int>[-32768, -16384, 0, 16384, 32767]);
      final floats = convertPcm16ToFloat32(pcm);
      expect(floats.length, 5);
      expect(floats[0], closeTo(-1.0, 1e-6));
      expect(floats[1], closeTo(-0.5, 1e-6));
      expect(floats[2], 0.0);
      expect(floats[3], closeTo(0.5, 1e-6));
      expect(floats[4], lessThanOrEqualTo(1.0));
      expect(floats[4], greaterThan(0.999));
    });

    test('normalizeSttLanguage handles casing, whitespace, and auto', () {
      expect(normalizeSttLanguage(null), isNull);
      expect(normalizeSttLanguage(''), isNull);
      expect(normalizeSttLanguage('   '), isNull);
      expect(normalizeSttLanguage('AUTO'), isNull);
      expect(normalizeSttLanguage('  TR '), 'tr');
      expect(normalizeSttLanguage('EN'), 'en');
    });

    test('WhisperCppLibraryResolver prefers explicit path over defaults', () {
      expect(
        WhisperCppLibraryResolver.resolvePath(
          explicitPath: '  /opt/custom/libwhisper.dylib  ',
        ),
        '/opt/custom/libwhisper.dylib',
      );
      expect(WhisperCppLibraryResolver.resolvePath(), isNotNull);
    });

    test('WhisperCppNativeSttDriver enforces transcribe task invariant', () {
      expect(WhisperCppNativeSttDriver.taskMode, 'transcribe');
    });
  });

  group('CabinNoiseSuppressor & sliceVadSegments', () {
    test('handles empty and single-sample buffers cleanly', () {
      const suppressor = CabinNoiseSuppressor();
      expect(suppressor.process(Int16List(0)), isEmpty);
      expect(
          suppressor.process(Int16List.fromList(const <int>[42])), <int>[42]);
    });

    test('attenuates low-frequency cabin rumble while preserving 1 kHz speech',
        () {
      const sampleRate = 16000;
      const sampleCount = 3200; // 200 ms
      final lowRumble = Int16List(sampleCount);
      final speechTone = Int16List(sampleCount);
      for (var i = 0; i < sampleCount; i++) {
        final t = i / sampleRate;
        lowRumble[i] = (math.sin(2 * math.pi * 40 * t) * 12000).round();
        speechTone[i] = (math.sin(2 * math.pi * 1000 * t) * 12000).round();
      }

      const suppressor = CabinNoiseSuppressor(highPassCutoffHz: 130.0);
      final filteredRumble = suppressor.process(lowRumble);
      final filteredSpeech = suppressor.process(speechTone);

      double rms(Int16List s) {
        var sum = 0.0;
        for (var i = 320; i < s.length; i++) {
          sum += s[i] * s[i];
        }
        return math.sqrt(sum / (s.length - 320));
      }

      expect(rms(filteredRumble), lessThan(rms(lowRumble) * 0.5));
      expect(rms(filteredSpeech), greaterThan(rms(speechTone) * 0.8));
    });

    test('softly attenuates quiet background hiss while preserving loud speech',
        () {
      const sampleRate = 16000;
      const sampleCount = 6400; // 400 ms (200 ms noise + 200 ms speech)
      final mixed = Int16List(sampleCount);
      for (var i = 0; i < 3200; i++) {
        final t = i / sampleRate;
        mixed[i] = (math.sin(2 * math.pi * 600 * t) * 400).round();
      }
      for (var i = 3200; i < sampleCount; i++) {
        final t = i / sampleRate;
        mixed[i] = (math.sin(2 * math.pi * 1000 * t) * 10000).round();
      }

      const suppressor = CabinNoiseSuppressor();
      final filtered = suppressor.process(mixed);

      double segmentRms(Int16List s, int start, int end) {
        var sum = 0.0;
        for (var i = start; i < end; i++) {
          sum += s[i] * s[i];
        }
        return math.sqrt(sum / (end - start));
      }

      final origNoise = segmentRms(mixed, 800, 2800);
      final filtNoise = segmentRms(filtered, 800, 2800);
      final origSpeech = segmentRms(mixed, 4000, 6000);
      final filtSpeech = segmentRms(filtered, 4000, 6000);

      expect(filtNoise, lessThan(origNoise * 0.5));
      expect(filtSpeech, greaterThan(origSpeech * 0.8));
    });

    test('sliceVadSegments merges overlaps and clamps indices', () {
      final pcm = Int16List.fromList(List<int>.generate(1600, (i) => i));
      final sliced = sliceVadSegments(
        pcm,
        const <VadSpeechSegment>[
          VadSpeechSegment(startCentiseconds: -5, endCentiseconds: 2),
          VadSpeechSegment(startCentiseconds: 1.5, endCentiseconds: 3),
          VadSpeechSegment(startCentiseconds: 8, endCentiseconds: 20),
        ],
        sampleRateHz: 16000,
      );
      // [0, 480) merged + [1280, 1600) = 480 + 320 = 800 samples.
      expect(sliced.length, 800);
      expect(sliced.first, 0);
      expect(sliced[479], 479);
      expect(sliced[480], 1280);
      expect(sliced.last, 1599);
    });
  });

  group('SttNativeEngine lifecycle & worker protocol', () {
    test('validates missing/empty model files and absent library', () async {
      final engine = SttNativeEngine(driverFactory: _fakeSttFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.load('${tempDir.path}/missing.bin'),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );
      await expectLater(
        () => engine.load(emptyModel.path),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );

      final missingLibEngine = SttNativeEngine(
        libraryPath: '${tempDir.path}/no_such_libwhisper.dylib',
      );
      addTearDown(missingLibEngine.dispose);
      await expectLater(
        () => missingLibEngine.load(fakeSttModel.path),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.libraryNotFound,
          ),
        ),
      );
    });

    test('transcribes with task=transcribe, cpuThreads, and forcedLanguage',
        () async {
      final engine = SttNativeEngine(driverFactory: _fakeSttFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.transcribe(Int16List(160)),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.notLoaded,
          ),
        ),
      );

      await engine.load(
        fakeSttModel.path,
        config: VoiceRuntimeConfig(cpuThreads: 3),
      );
      expect(engine.isLoaded, isTrue);

      // Reject non-16 kHz PCM loudly instead of silently distorting pitch.
      await expectLater(
        () => engine.transcribe(Int16List(160), sampleRateHz: 8000),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.inferenceFailed,
          ),
        ),
      );

      // Empty PCM returns empty transcription without crashing.
      final emptyResult = await engine.transcribe(
        Int16List(0),
        forcedLanguage: ' TR ',
      );
      expect(emptyResult.text, isEmpty);
      expect(emptyResult.language, 'tr');

      final result = await engine.transcribe(
        Int16List.fromList(List<int>.filled(320, 1000)),
        forcedLanguage: 'TR',
      );
      expect(result.language, 'tr');
      expect(result.averageConfidence, 0.94);
      expect(result.text, contains('Koltuk 14A\u2019ya iki kahve'));
      expect(result.text, contains('task=transcribe'));
      expect(result.text, contains('threads=3'));
      expect(result.text, contains('rate=16000'));
      expect(result.text, contains('abort=true'));

      // Unload & reload.
      await engine.unload();
      expect(engine.isLoaded, isFalse);
      await engine.load(fakeSttModel.path);
      expect(engine.isLoaded, isTrue);

      // Idempotent dispose.
      await engine.dispose();
      await engine.dispose();
      await expectLater(
        () => engine.load(fakeSttModel.path),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.disposed,
          ),
        ),
      );
    });

    test('enforces cooperative timeout and explicit cancellation', () async {
      final engine = SttNativeEngine(
        driverFactory: _fakeSttFactory,
        inferenceTimeoutOverride: const Duration(milliseconds: 80),
      );
      addTearDown(engine.dispose);
      await engine.load(fakeSttModel.path);

      final slowSentinel = Int16List.fromList(const <int>[-32768, 1234, 0, 0]);
      final sw = Stopwatch()..start();
      await expectLater(
        () => engine.transcribe(slowSentinel),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.timeout,
          ),
        ),
      );
      sw.stop();
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(engine.isTranscribing, isFalse);

      // Explicit cancel on a longer timeout.
      final cancelEngine = SttNativeEngine(
        driverFactory: _fakeSttFactory,
        inferenceTimeoutOverride: const Duration(seconds: 5),
      );
      addTearDown(cancelEngine.dispose);
      await cancelEngine.load(fakeSttModel.path);

      final future = cancelEngine.transcribe(slowSentinel);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancelEngine.cancelActiveTranscription();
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
      expect(cancelEngine.isTranscribing, isFalse);
    });

    test('guards against concurrent transcribe calls', () async {
      final engine = SttNativeEngine(
        driverFactory: _fakeSttFactory,
        inferenceTimeoutOverride: const Duration(seconds: 5),
      );
      addTearDown(engine.dispose);
      await engine.load(fakeSttModel.path);

      final slowSentinel = Int16List.fromList(const <int>[-32768, 1234, 0, 0]);
      final first = engine.transcribe(slowSentinel);
      await expectLater(
        () => engine.transcribe(Int16List(160)),
        throwsA(isA<StateError>()),
      );
      engine.cancelActiveTranscription();
      await expectLater(
        () => first,
        throwsA(isA<NativeEngineException>()),
      );
    });
  });

  group('SileroVadEngine lifecycle, noise toggle & worker protocol', () {
    test('validates missing/empty model files and absent library', () async {
      final engine = SileroVadEngine(driverFactory: _fakeVadFactory);
      addTearDown(engine.dispose);

      await expectLater(
        () => engine.load('${tempDir.path}/missing_vad.bin'),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );
      await expectLater(
        () => engine.load(emptyModel.path),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.modelNotFound,
          ),
        ),
      );

      final missingLibEngine = SileroVadEngine(
        libraryPath: '${tempDir.path}/no_such_libwhisper.dylib',
      );
      addTearDown(missingLibEngine.dispose);
      await expectLater(
        () => missingLibEngine.load(fakeVadModel.path),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.libraryNotFound,
          ),
        ),
      );
    });

    test(
        'trims leading/trailing silence, returns empty on pure silence, '
        'and supports noise-suppression toggle', () async {
      final engine = SileroVadEngine(
        driverFactory: _fakeVadFactory,
        config: SileroVadConfig(
          threshold: 0.5,
          enableNoiseSuppression: true,
        ),
      );
      addTearDown(engine.dispose);

      expect(engine.enableNoiseSuppression, isTrue);
      await expectLater(
        () => engine.trimSilence(Int16List(160)),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.notLoaded,
          ),
        ),
      );

      await engine.load(fakeVadModel.path);
      expect(engine.isLoaded, isTrue);

      // Empty input short-circuits to empty Int16List.
      expect(await engine.trimSilence(Int16List(0)), isEmpty);

      // Sample rate guard.
      await expectLater(
        () => engine.trimSilence(Int16List(160), sampleRateHz: 44100),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.inferenceFailed,
          ),
        ),
      );

      // Pure silence returns empty Int16List.
      expect(await engine.trimSilence(Int16List(640)), isEmpty);

      // Speech surrounded by silence trims cleanly.
      final pcm = Int16List(640);
      for (var i = 200; i < 440; i++) {
        pcm[i] = (math.sin(2 * math.pi * 1000 * (i / 16000.0)) * 8000).round();
      }
      final trimmed = await engine.trimSilence(pcm);
      expect(trimmed, isNotEmpty);
      expect(trimmed.length, lessThan(pcm.length));
    });

    test('enforces cooperative timeout and explicit cancellation', () async {
      final engine = SileroVadEngine(
        driverFactory: _fakeVadFactory,
        inferenceTimeoutOverride: const Duration(milliseconds: 80),
      );
      addTearDown(engine.dispose);
      await engine.load(fakeVadModel.path);

      final slowSentinel = Int16List.fromList(const <int>[-32768, 5678, 0, 0]);
      final sw = Stopwatch()..start();
      await expectLater(
        () => engine.trimSilence(slowSentinel),
        throwsA(
          isA<NativeEngineException>().having(
            (e) => e.code,
            'code',
            NativeEngineErrorCode.timeout,
          ),
        ),
      );
      sw.stop();
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(engine.isProcessing, isFalse);
    });
  });

  group('Shared single NativeWorkerIsolate hosting LLM + STT + VAD', () {
    test('runs all three drivers inside one isolate and disposes cleanly',
        () async {
      final worker = await NativeWorkerIsolate.spawn(
        driverFactory: _fakeLlmFactory,
        sttDriverFactory: _fakeSttFactory,
        vadDriverFactory: _fakeVadFactory,
      );
      addTearDown(worker.dispose);

      final vad = SileroVadEngine(
        worker: worker,
        config: SileroVadConfig(enableNoiseSuppression: true),
      );
      final stt = SttNativeEngine(worker: worker);

      await vad.load(fakeVadModel.path);
      await stt.load(fakeSttModel.path);
      await worker.load(
        ModelBundlePaths(
          sttModelPath: fakeSttModel.path,
          llmModelPath: fakeLlmModel.path,
          vadModelPath: fakeVadModel.path,
        ),
        VoiceRuntimeConfig.defaults,
      );

      final speech = Int16List(320);
      for (var i = 80; i < 240; i++) {
        speech[i] =
            (math.sin(2 * math.pi * 1000 * (i / 16000.0)) * 9000).round();
      }
      final trimmed = await vad.trimSilence(speech);
      expect(trimmed, isNotEmpty);

      final transcription = await stt.transcribe(trimmed, forcedLanguage: 'tr');
      expect(transcription.text, contains('task=transcribe'));

      final llmOut = await worker.generate(
        const LlmGenerationRequest(prompt: 'test'),
      );
      expect(llmOut.text, contains('reject_action'));

      // Disposing engines that do NOT own the shared worker only unloads them.
      await vad.dispose();
      await stt.dispose();
      expect(worker.isDisposed, isFalse);

      await worker.dispose();
      expect(worker.isDisposed, isTrue);
    });
  });
}
