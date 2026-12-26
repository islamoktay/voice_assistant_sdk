import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _FakeAudioInputBackend implements AudioInputBackend {
  _FakeAudioInputBackend({
    List<AudioInputRoute> initialRoutes = const <AudioInputRoute>[
      AudioInputRoute.builtInMic,
    ],
  }) : availableRoutes = List<AudioInputRoute>.from(initialRoutes);

  final StreamController<List<AudioInputRoute>> routeChangesController =
      StreamController<List<AudioInputRoute>>.broadcast();
  final StreamController<AudioInterruptionEvent> interruptionsController =
      StreamController<AudioInterruptionEvent>.broadcast();

  List<AudioInputRoute> availableRoutes;
  Int16List samplesToReturn = Int16List(16000);
  Completer<void>? startRecordingGate;
  Completer<List<AudioInputRoute>>? getRoutesGate;
  bool failBluetoothSelect = false;
  bool disposed = false;

  int startCount = 0;
  int stopCount = 0;
  int abortCount = 0;
  AudioCaptureConfig? lastConfig;
  AudioInputRoute? lastStartedRoute;
  final List<AudioInputRoute> selectedRoutes = <AudioInputRoute>[];

  @override
  Future<void> startRecording({
    required AudioCaptureConfig config,
    required AudioInputRoute route,
  }) async {
    startCount++;
    lastConfig = config;
    lastStartedRoute = route;
    final gate = startRecordingGate;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<Int16List> stopRecording() async {
    stopCount++;
    return samplesToReturn;
  }

  @override
  Future<void> abortRecording() async {
    abortCount++;
  }

  @override
  Future<List<AudioInputRoute>> getAvailableRoutes() async {
    final gate = getRoutesGate;
    if (gate != null) {
      return gate.future;
    }
    return List<AudioInputRoute>.from(availableRoutes);
  }

  @override
  Future<void> selectInputRoute(AudioInputRoute route) async {
    selectedRoutes.add(route);
    if (failBluetoothSelect && route == AudioInputRoute.bluetoothHeadset) {
      throw StateError('Bluetooth SCO link failed');
    }
  }

  @override
  Stream<List<AudioInputRoute>>? get routeChanges =>
      routeChangesController.stream;

  @override
  Stream<AudioInterruptionEvent>? get interruptions =>
      interruptionsController.stream;

  @override
  Future<void> dispose() async {
    disposed = true;
    await routeChangesController.close();
    await interruptionsController.close();
  }
}

class _FakeSttEngine implements SttEngine {
  int loadCount = 0;
  int transcribeCount = 0;
  Int16List? lastSamples;

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {
    loadCount++;
  }

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    transcribeCount++;
    lastSamples = pcm;
    return const SttTranscription(
      text: 'test transcript',
      language: 'en',
      averageConfidence: 0.95,
      duration: Duration(milliseconds: 50),
    );
  }

  @override
  Future<void> dispose() async {}
}

class _FakeLlmEngine implements LlmEngine {
  bool _loaded = false;
  int unloadCount = 0;
  int loadCount = 0;

  void markLoaded() {
    _loaded = true;
  }

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    loadCount++;
    _loaded = true;
  }

  @override
  Future<void> preWarm() async {}

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async =>
      const LlmGenerationResult(
        text: '{"tool":"reject_action","args":{}}',
        duration: Duration(milliseconds: 50),
        tokensGenerated: 8,
      );

  @override
  Future<void> unload() async {
    unloadCount++;
    _loaded = false;
  }

  @override
  Future<void> dispose() async {
    _loaded = false;
  }
}

class _FakeClock {
  _FakeClock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration delta) {
    now = now.add(delta);
  }
}

VoiceAssistantSdk _createSdk({
  required AudioInputAdapter audioAdapter,
  SttEngine? sttEngine,
  LlmEngine? llmEngine,
  VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
}) =>
    VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/models/stt.onnx',
          llmModelPath: '/models/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      audioInputAdapter: audioAdapter,
      sttEngine: sttEngine,
      llmEngine: llmEngine,
      config: config,
      validateModelFiles: false,
    );

void main() {
  group('PlatformAudioInputAdapter', () {
    test('enforces 16 kHz mono 16-bit PCM and AGC config defaults', () async {
      final backend = _FakeAudioInputBackend();
      final clock = _FakeClock(DateTime.utc(2026, 12, 25, 12));
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        clock: clock.call,
        onHapticAutoStop: () async {},
      );

      await adapter.startCapture();
      expect(backend.startCount, equals(1));
      expect(backend.lastConfig?.sampleRateHz, equals(16000));
      expect(backend.lastConfig?.channels, equals(1));
      expect(backend.lastConfig?.bitsPerSample, equals(16));
      expect(backend.lastConfig?.enableAgc, isTrue);
      expect(backend.lastConfig?.enableClippingProtection, isTrue);
      expect(backend.lastConfig?.agcLimiterThreshold, equals(0.95));

      clock.advance(const Duration(milliseconds: 500));
      final pcm = await adapter.stopCapture();
      expect(pcm.length, equals(16000));

      await adapter.dispose();
    });

    test('ignores rapid double-tap PTT bounce while already capturing',
        () async {
      final backend = _FakeAudioInputBackend();
      final clock = _FakeClock(DateTime.utc(2026, 12, 25, 12));
      final discardedDurations = <Duration>[];
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        clock: clock.call,
        onTapDiscarded: discardedDurations.add,
        onHapticAutoStop: () async {},
      );

      // Re-entrant double startCapture() while active only starts once.
      await Future.wait<void>(<Future<void>>[
        adapter.startCapture(),
        adapter.startCapture(),
      ]);
      await adapter.startCapture();
      expect(backend.startCount, equals(1));
      expect(adapter.isCapturing, isTrue);

      // Release after 120 ms (< 300 ms): discarded as accidental tap.
      clock.advance(const Duration(milliseconds: 120));
      final shortSamples = await adapter.stopCapture();
      expect(shortSamples, isEmpty);
      expect(backend.abortCount, equals(1));
      expect(backend.stopCount, equals(0));
      expect(discardedDurations,
          equals(<Duration>[const Duration(milliseconds: 120)]));

      // Extra stopCapture() after release is a safe no-op.
      final extraStop = await adapter.stopCapture();
      expect(extraStop, isEmpty);
      expect(backend.stopCount, equals(0));
      expect(backend.abortCount, equals(1));

      await adapter.dispose();
    });

    test('handles stopPtt() before startPtt() resolves without leaking mic',
        () async {
      final backend = _FakeAudioInputBackend()
        ..startRecordingGate = Completer<void>();
      final discardedDurations = <Duration>[];
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        onTapDiscarded: discardedDurations.add,
        onHapticAutoStop: () async {},
      );
      final stt = _FakeSttEngine();
      final sdk = _createSdk(audioAdapter: adapter, sttEngine: stt);
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      final startFuture = sdk.startPtt();
      // Give the microtask queue a tick so backend.startRecording is pending.
      await Future<void>.delayed(Duration.zero);
      expect(backend.startCount, equals(1));
      expect(sdk.state, equals(VoiceSessionState.listening));

      final stopFuture = sdk.stopPtt();
      backend.startRecordingGate!.complete();

      await Future.wait<void>(<Future<void>>[startFuture, stopFuture]);
      await Future<void>.delayed(Duration.zero);

      expect(backend.abortCount, equals(1));
      expect(backend.stopCount, equals(0));
      expect(adapter.isCapturing, isFalse);
      expect(stt.transcribeCount, equals(0));
      expect(discardedDurations, equals(<Duration>[Duration.zero]));
      expect(sdk.state, equals(VoiceSessionState.ready));
      expect(
        events.whereType<VoiceRejected>().map((e) => e.reason),
        contains(VoiceRejectionReason.utteranceTooShort),
      );

      await sub.cancel();
      await sdk.dispose();
    });

    test('skips backend.startRecording when stop arrives during route lookup',
        () async {
      final backend = _FakeAudioInputBackend()
        ..getRoutesGate = Completer<List<AudioInputRoute>>();
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        onHapticAutoStop: () async {},
      );

      final startFuture = adapter.startCapture();
      await Future<void>.delayed(Duration.zero);
      final stopFuture = adapter.stopCapture();

      backend.getRoutesGate!.complete(
        const <AudioInputRoute>[AudioInputRoute.wiredHeadset],
      );
      await startFuture;
      final samples = await stopFuture;

      expect(samples, isEmpty);
      expect(backend.startCount, equals(0));
      expect(backend.abortCount, equals(0));
      expect(adapter.isCapturing, isFalse);

      await adapter.dispose();
    });

    test('attenuates clipped/saturated ±32767 PCM and emits clipping report',
        () async {
      final backend = _FakeAudioInputBackend();
      final saturated = Int16List.fromList(<int>[
        32767,
        -32767,
        32767,
        -32768,
        32767,
        -32767,
      ]);
      backend.samplesToReturn = saturated;

      final clock = _FakeClock(DateTime.utc(2026, 12, 25, 12));
      final reports = <AudioClippingReport>[];
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        config: AudioCaptureConfig(
          agcLimiterThreshold: 0.95,
          enableClippingProtection: true,
        ),
        clock: clock.call,
        onClippingDetected: reports.add,
        onHapticAutoStop: () async {},
      );

      await adapter.startCapture();
      clock.advance(const Duration(seconds: 1));
      final protectedSamples = await adapter.stopCapture();

      final expectedCeiling = (32767 * 0.95).round();
      expect(reports, hasLength(1));
      expect(reports.single.totalSamples, equals(6));
      expect(reports.single.clippedSampleCount, equals(6));
      expect(reports.single.peakAbsoluteSample, equals(32768));
      expect(reports.single.clippingRatio, equals(1.0));
      expect(reports.single.wasAttenuated, isTrue);
      expect(reports.single.appliedGain, lessThan(1.0));

      for (final sample in protectedSamples) {
        expect(sample.abs(), lessThanOrEqualTo(expectedCeiling));
      }
      // Original backend buffer is not mutated in place.
      expect(saturated[0], equals(32767));
      expect(saturated[3], equals(-32768));

      await adapter.dispose();
    });

    test('aborts capture on OS audio-focus interruption mid-recording',
        () async {
      final backend = _FakeAudioInputBackend();
      final interruptions = <AudioInterruptionEvent>[];
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        onInterruption: interruptions.add,
        onHapticAutoStop: () async {},
      );
      final stt = _FakeSttEngine();
      final sdk = _createSdk(audioAdapter: adapter, sttEngine: stt);
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      await sdk.startPtt();
      expect(sdk.state, equals(VoiceSessionState.listening));
      expect(adapter.isCapturing, isTrue);

      backend.interruptionsController.add(
        const AudioInterruptionEvent(
          reason: AudioInterruptionReason.audioFocusLoss,
          message: 'Incoming cabin intercom call',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(interruptions, hasLength(1));
      expect(backend.abortCount, equals(1));
      expect(adapter.isCapturing, isFalse);
      expect(stt.transcribeCount, equals(0));
      expect(sdk.state, equals(VoiceSessionState.ready));

      final rejected = events.whereType<VoiceRejected>().single;
      expect(rejected.reason, equals(VoiceRejectionReason.audioInterrupted));
      expect(rejected.message, contains('Incoming cabin intercom call'));

      await sub.cancel();
      await sdk.dispose();
    });

    test('triggers haptic auto-stop when maxUtteranceDuration expires',
        () async {
      final backend = _FakeAudioInputBackend()
        ..samplesToReturn = Int16List.fromList(List<int>.filled(8000, 1200));
      var hapticCount = 0;
      Int16List? autoStoppedSamples;
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        config: AudioCaptureConfig(
          minUtteranceDuration: const Duration(milliseconds: 10),
          maxUtteranceDuration: const Duration(milliseconds: 40),
        ),
        onHapticAutoStop: () async {
          hapticCount++;
        },
        onAutoStop: (samples) {
          autoStoppedSamples = samples;
        },
      );
      final stt = _FakeSttEngine();
      final sdk = _createSdk(
        audioAdapter: adapter,
        sttEngine: stt,
        config: VoiceRuntimeConfig(
          minUtteranceDuration: const Duration(milliseconds: 10),
          maxUtteranceDuration: const Duration(seconds: 15),
        ),
      );
      await sdk.initialize();

      final captureEvents = <AudioCaptureEvent>[];
      final captureSub = adapter.captureEvents!.listen(captureEvents.add);

      await sdk.startPtt();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(hapticCount, equals(1));
      expect(backend.stopCount, equals(1));
      expect(autoStoppedSamples, isNotNull);
      expect(autoStoppedSamples!.length, equals(8000));
      expect(captureEvents.whereType<AudioCaptureMaxDuration>(), hasLength(1));
      expect(stt.transcribeCount, equals(1));
      expect(sdk.state, equals(VoiceSessionState.ready));

      await captureSub.cancel();
      await sdk.dispose();
    });

    test(
        'prioritizes Bluetooth > wired > built-in mic with disconnect fallback',
        () async {
      final backend = _FakeAudioInputBackend(
        initialRoutes: const <AudioInputRoute>[
          AudioInputRoute.builtInMic,
          AudioInputRoute.wiredHeadset,
          AudioInputRoute.bluetoothHeadset,
        ],
      );
      final transitions = <(AudioInputRoute, AudioInputRoute)>[];
      final adapter = PlatformAudioInputAdapter(
        backend: backend,
        onRouteChanged: (prev, next) => transitions.add((prev, next)),
        onHapticAutoStop: () async {},
      );

      await adapter.startCapture();
      expect(adapter.currentRoute, equals(AudioInputRoute.bluetoothHeadset));
      expect(
          backend.lastStartedRoute, equals(AudioInputRoute.bluetoothHeadset));

      // Bluetooth disconnects -> falls back to wired headset.
      backend.routeChangesController.add(
        const <AudioInputRoute>[
          AudioInputRoute.builtInMic,
          AudioInputRoute.wiredHeadset,
        ],
      );
      await Future<void>.delayed(Duration.zero);
      expect(adapter.currentRoute, equals(AudioInputRoute.wiredHeadset));

      // Wired disconnects -> falls back to built-in mic.
      backend.routeChangesController.add(const <AudioInputRoute>[]);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.currentRoute, equals(AudioInputRoute.builtInMic));

      expect(
        transitions,
        equals(<(AudioInputRoute, AudioInputRoute)>[
          (AudioInputRoute.builtInMic, AudioInputRoute.bluetoothHeadset),
          (AudioInputRoute.bluetoothHeadset, AudioInputRoute.wiredHeadset),
          (AudioInputRoute.wiredHeadset, AudioInputRoute.builtInMic),
        ]),
      );

      await adapter.dispose();

      // Also verify fallback when Bluetooth selection throws.
      final failingBackend = _FakeAudioInputBackend(
        initialRoutes: const <AudioInputRoute>[
          AudioInputRoute.bluetoothHeadset,
          AudioInputRoute.wiredHeadset,
          AudioInputRoute.builtInMic,
        ],
      )..failBluetoothSelect = true;
      final fallbackAdapter = PlatformAudioInputAdapter(
        backend: failingBackend,
        onHapticAutoStop: () async {},
      );
      await fallbackAdapter.startCapture();
      expect(
          fallbackAdapter.currentRoute, equals(AudioInputRoute.wiredHeadset));
      expect(
        failingBackend.lastStartedRoute,
        equals(AudioInputRoute.wiredHeadset),
      );
      await fallbackAdapter.dispose();
    });

    test(
        'prioritizes BLE Audio ahead of Classic Bluetooth, wired, and built-in',
        () {
      expect(
        AudioInputRoute.bluetoothLeHeadset.isWireless,
        isTrue,
      );
      expect(
        AudioInputRoute.bluetoothHeadset.isWireless,
        isTrue,
      );
      expect(
        AudioInputRoute.wiredHeadset.isWireless,
        isFalse,
      );
      expect(
        PlatformAudioInputAdapter.selectPreferredRoute(<AudioInputRoute>[
          AudioInputRoute.builtInMic,
          AudioInputRoute.wiredHeadset,
          AudioInputRoute.bluetoothHeadset,
          AudioInputRoute.bluetoothLeHeadset,
        ]),
        equals(AudioInputRoute.bluetoothLeHeadset),
      );
    });
  });

  group('VoiceAssistantController memory pressure forwarding', () {
    testWidgets(
      'forwards WidgetsBindingObserver.didHaveMemoryPressure to SDK while active',
      (tester) async {
        final backend = _FakeAudioInputBackend();
        final adapter = PlatformAudioInputAdapter(
          backend: backend,
          onHapticAutoStop: () async {},
        );
        final llm = _FakeLlmEngine();
        final sdk = _createSdk(audioAdapter: adapter, llmEngine: llm);
        final controller = VoiceAssistantController(sdk: sdk, ownsSdk: true);
        await controller.initialize();

        llm.markLoaded();
        expect(llm.isLoaded, isTrue);

        tester.binding.handleMemoryPressure();
        await tester.pump();

        expect(llm.unloadCount, equals(1));
        expect(llm.isLoaded, isFalse);

        // After dispose, observer is removed and further signals are ignored.
        controller.dispose();
        llm.markLoaded();
        tester.binding.handleMemoryPressure();
        await tester.pump();

        expect(llm.unloadCount, equals(1));
      },
    );
  });
}
