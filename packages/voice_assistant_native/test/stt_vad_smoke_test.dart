import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

/// Opt-in local native smoke test for stock `whisper.cpp` STT and Silero VAD.
///
/// Enable STT smoke test by setting:
///   VOICE_ASSISTANT_WHISPER_LIB=/path/to/libwhisper.dylib (or .so)
///   VOICE_ASSISTANT_TEST_WHISPER_MODEL=/path/to/ggml-base.bin
///
/// Enable Silero VAD smoke test by setting:
///   VOICE_ASSISTANT_WHISPER_LIB=/path/to/libwhisper.dylib (or .so)
///   VOICE_ASSISTANT_TEST_VAD_MODEL=/path/to/ggml-silero-v5.1.2.bin
void main() {
  final whisperLib = Platform.environment[WhisperCppLibraryResolver.envVarName];
  final sttModelPath =
      Platform.environment['VOICE_ASSISTANT_TEST_WHISPER_MODEL'];
  final vadModelPath = Platform.environment['VOICE_ASSISTANT_TEST_VAD_MODEL'];

  final skipStt = whisperLib == null ||
      whisperLib.trim().isEmpty ||
      sttModelPath == null ||
      sttModelPath.trim().isEmpty;

  final skipVad = whisperLib == null ||
      whisperLib.trim().isEmpty ||
      vadModelPath == null ||
      vadModelPath.trim().isEmpty;

  test(
    'stock whisper.cpp loads model and transcribes silence safely',
    () async {
      final logs = VoiceLogBuffer(
        mirrorToStdout:
            Platform.environment['VOICE_ASSISTANT_TEST_LOGS'] == '1',
      );
      final engine = SttNativeEngine(
        libraryPath: whisperLib,
        logger: logs.call,
      );
      addTearDown(engine.dispose);

      await engine.load(
        sttModelPath!,
        config: VoiceRuntimeConfig(
          cpuThreads: 4,
          inferenceTimeout: const Duration(seconds: 20),
        ),
      );
      expect(engine.isLoaded, isTrue);

      // 1 second of 16 kHz mono silence verifies full C FFI round-trip.
      final silence = Int16List(whisperExpectedSampleRateHz);
      final result = await engine.transcribe(silence, forcedLanguage: 'tr');
      // ignore: avoid_print
      print(
        'SMOKE_RESULT(stt): lang=${result.language} '
        'ms=${result.duration.inMilliseconds} '
        'chars=${result.text.length}',
      );
      expect(result.duration, greaterThan(Duration.zero));
    },
    skip: skipStt
        ? 'Set VOICE_ASSISTANT_WHISPER_LIB and VOICE_ASSISTANT_TEST_WHISPER_MODEL '
            'to run the opt-in whisper.cpp STT smoke test.'
        : false,
  );

  test(
    'stock whisper.cpp Silero VAD loads model and returns empty on silence',
    () async {
      final logs = VoiceLogBuffer(
        mirrorToStdout:
            Platform.environment['VOICE_ASSISTANT_TEST_LOGS'] == '1',
      );
      final engine = SileroVadEngine(
        libraryPath: whisperLib,
        config: SileroVadConfig(enableNoiseSuppression: true),
        logger: logs.call,
      );
      addTearDown(engine.dispose);

      await engine.load(vadModelPath!);
      expect(engine.isLoaded, isTrue);

      final silence = Int16List(whisperExpectedSampleRateHz);
      final sw = Stopwatch()..start();
      final trimmed = await engine.trimSilence(silence);
      sw.stop();
      // ignore: avoid_print
      print(
        'SMOKE_RESULT(vad): inputSamples=${silence.length} '
        'outputSamples=${trimmed.length} ms=${sw.elapsedMilliseconds}',
      );
      expect(trimmed, isEmpty);
    },
    skip: skipVad
        ? 'Set VOICE_ASSISTANT_WHISPER_LIB and VOICE_ASSISTANT_TEST_VAD_MODEL '
            'to run the opt-in Silero VAD smoke test.'
        : false,
  );
}
