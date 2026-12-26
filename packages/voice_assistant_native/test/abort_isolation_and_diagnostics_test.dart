import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

class _SlowOrFastFakeLlmDriver implements NativeLlmDriver {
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
    if (request.prompt == 'SLOW') {
      final deadline = DateTime.now().add(const Duration(milliseconds: 800));
      while (DateTime.now().isBefore(deadline)) {
        if (isCancelled()) {
          return const NativeGenerateOutput(
            text: '',
            duration: Duration(milliseconds: 10),
            tokensGenerated: 0,
            cancelled: true,
          );
        }
        sleep(const Duration(milliseconds: 10));
      }
    }
    return NativeGenerateOutput(
      text: 'OK:${request.prompt}',
      duration: const Duration(milliseconds: 5),
      tokensGenerated: 2,
    );
  }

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

NativeLlmDriver _createSlowOrFastDriver(String? _) =>
    _SlowOrFastFakeLlmDriver();

class _FakeSttDriver implements NativeSttDriver {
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
      NativeSttOutput(
        text: isCancelled() ? '' : 'hello',
        duration: const Duration(milliseconds: 2),
        cancelled: isCancelled(),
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

class _FakeVadDriver implements NativeVadDriver {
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
        pcm: isCancelled() ? Int16List(0) : pcm,
        duration: const Duration(milliseconds: 2),
        cancelled: isCancelled(),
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

NativeSttDriver _createFakeSttDriver(String? _) => _FakeSttDriver();
NativeVadDriver _createFakeVadDriver(String? _) => _FakeVadDriver();

void main() {
  test('NativeWorkerIsolate isolates per-request abort flags across timeouts',
      () async {
    final logs = VoiceLogBuffer();
    final worker = await NativeWorkerIsolate.spawn(
      driverFactory: _createSlowOrFastDriver,
      logger: logs.call,
    );
    addTearDown(worker.dispose);

    await worker.load(
      const ModelBundlePaths(
        sttModelPath: '/virtual/stt.bin',
        llmModelPath: '/virtual/llm.gguf',
      ),
      VoiceRuntimeConfig.defaults,
    );

    // Timeout the first slow request; its dedicated abort flag is raised.
    await expectLater(
      worker.generate(
        const LlmGenerationRequest(prompt: 'SLOW'),
        timeout: const Duration(milliseconds: 40),
      ),
      throwsA(
        isA<NativeEngineException>().having(
          (NativeEngineException e) => e.code,
          'code',
          NativeEngineErrorCode.timeout,
        ),
      ),
    );

    // Immediately issue a fast request; it must NOT inherit request 1's abort
    // flag and must succeed cleanly.
    final second = await worker.generate(
      const LlmGenerationRequest(prompt: 'FAST'),
      timeout: const Duration(seconds: 2),
    );
    expect(second.text, 'OK:FAST');
    expect(second.cancelled, isFalse);

    // Wait briefly so late cancelled reply frees request 1's abort flag.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(worker.activeAbortFlagCount, 0);
    expect(
      logs.entries.any(
        (VoiceLogEntry e) => e.message.contains('timed out'),
      ),
      isTrue,
    );
  });

  test('Native engines implement CancellableEngine and expose contextOverflow',
      () async {
    final worker = await NativeWorkerIsolate.spawn(
      driverFactory: _createSlowOrFastDriver,
    );
    addTearDown(worker.dispose);

    final llm = LlamaCppLlmEngine(worker: worker, validateModelFiles: false);
    final stt = SttNativeEngine(worker: worker, validateModelFiles: false);
    final vad = SileroVadEngine(worker: worker, validateModelFiles: false);

    expect(llm, isA<CancellableEngine>());
    expect(stt, isA<CancellableEngine>());
    expect(vad, isA<CancellableEngine>());

    expect(NativeEngineErrorCode.values,
        contains(NativeEngineErrorCode.contextOverflow));
    expect(
      convertPcm16ToFloat32(Int16List.fromList(<int>[0, 16384, -16384])).length,
      3,
    );
  });

  test(
      'requestAbort and unload do not poison subsequent VAD/STT/LLM calls on shared worker',
      () async {
    final bundle = await NativeEngineBundle.create(
      includeVad: true,
      validateModelFiles: false,
      llamaDriverFactory: _createSlowOrFastDriver,
      sttDriverFactory: _createFakeSttDriver,
      vadDriverFactory: _createFakeVadDriver,
    );
    addTearDown(bundle.dispose);

    await bundle.vadEngine!.load('/virtual/vad.bin');
    await bundle.sttEngine.load('/virtual/stt.bin');
    await bundle.llmEngine.load(
      const ModelBundlePaths(
        sttModelPath: '/virtual/stt.bin',
        llmModelPath: '/virtual/llm.gguf',
        vadModelPath: '/virtual/vad.bin',
      ),
      VoiceRuntimeConfig.defaults,
    );

    // Simulate idle unload + global requestAbort (e.g., screen switch or timer).
    await bundle.llmEngine.unload();
    bundle.worker.requestAbort();

    // VAD and STT remain loaded and must NOT be poisoned.
    final trimmed = await bundle.vadEngine!.trimSilence(Int16List(1600));
    expect(trimmed.length, 1600);
    final stt = await bundle.sttEngine.transcribe(Int16List(1600));
    expect(stt.text, 'hello');

    // Reloaded LLM must also succeed cleanly.
    await bundle.llmEngine.load(
      const ModelBundlePaths(
        sttModelPath: '/virtual/stt.bin',
        llmModelPath: '/virtual/llm.gguf',
      ),
      VoiceRuntimeConfig.defaults,
    );
    final gen = await bundle.llmEngine.generate(
      const LlmGenerationRequest(prompt: 'AFTER_UNLOAD'),
    );
    expect(gen.text, 'OK:AFTER_UNLOAD');
  });
}
