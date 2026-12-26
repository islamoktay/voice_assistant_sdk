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
}
