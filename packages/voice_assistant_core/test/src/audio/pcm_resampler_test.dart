import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class _CapturingSttEngine implements SttEngine {
  _CapturingSttEngine(this.transcript);

  final String transcript;
  int? lastSampleRateHz;
  Int16List? lastPcm;

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {}

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    lastSampleRateHz = sampleRateHz;
    lastPcm = pcm;
    return SttTranscription(
      text: transcript,
      language: 'en',
      averageConfidence: 0.95,
      duration: const Duration(milliseconds: 20),
    );
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('PcmResampler', () {
    test('returns identical instance when sample rates already match', () {
      final input = Int16List.fromList(<int>[100, -200, 300]);
      final output = PcmResampler.resample(
        input,
        fromSampleRateHz: 16000,
        toSampleRateHz: 16000,
      );
      expect(identical(output, input), isTrue);
    });

    test(
        'upsamples 8 kHz Bluetooth HFP CVSD to 16 kHz with linear interpolation',
        () {
      final input = Int16List.fromList(<int>[0, 1000, 2000, 0]);
      final output = PcmResampler.resample(
        input,
        fromSampleRateHz: 8000,
        toSampleRateHz: 16000,
      );
      expect(output.length, equals(8));
      expect(output[0], equals(0));
      expect(output[1], equals(500));
      expect(output[2], equals(1000));
      expect(output[3], equals(1500));
      expect(output[4], equals(2000));
    });

    test('downsamples 48 kHz, 44.1 kHz, and 24 kHz to 16 kHz safely', () {
      final p48 = Int16List(48000)..fillRange(0, 48000, 20000);
      final out48 = PcmResampler.resample(p48, fromSampleRateHz: 48000);
      expect(out48.length, equals(16000));
      expect(out48.every((int s) => s >= -32768 && s <= 32767), isTrue);

      final p44 = Int16List(44100);
      final out44 = PcmResampler.resample(p44, fromSampleRateHz: 44100);
      expect(out44.length, equals(16000));

      final p24 = Int16List(24000);
      final out24 = PcmResampler.resample(p24, fromSampleRateHz: 24000);
      expect(out24.length, equals(16000));
    });

    test('downmixes interleaved stereo PCM to mono', () {
      final stereo = Int16List.fromList(<int>[1000, -1000, 4000, 2000]);
      final mono = PcmResampler.downmixToMono(stereo, channels: 2);
      expect(mono, equals(Int16List.fromList(<int>[0, 3000])));
    });
  });

  test('VoiceAssistantSdk.feedPcm resamples 8 kHz and 48 kHz audio to 16 kHz',
      () async {
    final stt = _CapturingSttEngine('hello');
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: InMemoryActionRegistry(),
      sttEngine: stt,
      validateModelFiles: false,
    );
    await sdk.initialize();

    // 500 ms at 8 kHz = 4000 samples -> resampled to 8000 samples at 16 kHz.
    await sdk.feedPcm(Int16List(4000), sampleRateHz: 8000);
    expect(stt.lastSampleRateHz, equals(16000));
    expect(stt.lastPcm!.length, equals(8000));

    // 500 ms at 48 kHz = 24000 samples -> resampled to 8000 samples at 16 kHz.
    await sdk.feedPcm(Int16List(24000), sampleRateHz: 48000);
    expect(stt.lastSampleRateHz, equals(16000));
    expect(stt.lastPcm!.length, equals(8000));

    await sdk.dispose();
  });

  test('SttWakeWordEngine resamples 8 kHz Bluetooth HFP frames to 16 kHz',
      () async {
    final stt = _CapturingSttEngine('Hey Assistant');
    final engine = SttWakeWordEngine(
      sttEngine: stt,
      checkInterval: const Duration(milliseconds: 500),
    );
    await engine.load(WakeWordConfig(wakePhrases: <String>['hey assistant']));

    final hfpFrame = Int16List(4000); // 500 ms at 8 kHz
    for (var i = 0; i < hfpFrame.length; i++) {
      hfpFrame[i] = i.isEven ? 3000 : -3000;
    }

    final detection = await engine.processFrame(hfpFrame, sampleRateHz: 8000);
    expect(detection, isNotNull);
    expect(detection!.wakePhrase, equals('hey assistant'));
    expect(stt.lastSampleRateHz, equals(16000));
    expect(stt.lastPcm!.length, equals(8000));

    await engine.dispose();
  });
}
