import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _FakeRoutableAudioSource implements RoutableWakeWordAudioStreamSource {
  _FakeRoutableAudioSource({
    required this.availableRoutes,
    this.currentSampleRateHz = 16000,
  });

  final StreamController<Int16List> controller =
      StreamController<Int16List>.broadcast();
  final StreamController<List<AudioInputRoute>> routeChangesController =
      StreamController<List<AudioInputRoute>>.broadcast();

  List<AudioInputRoute> availableRoutes;
  final List<AudioInputRoute> selectedRoutes = <AudioInputRoute>[];

  @override
  int currentSampleRateHz;

  @override
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000}) =>
      controller.stream;

  @override
  Future<void> stopFrameStream() async {}

  @override
  Future<List<AudioInputRoute>> getAvailableRoutes() async =>
      List<AudioInputRoute>.from(availableRoutes);

  @override
  Future<void> selectInputRoute(AudioInputRoute route) async {
    selectedRoutes.add(route);
  }

  @override
  Stream<List<AudioInputRoute>>? get routeChanges =>
      routeChangesController.stream;

  @override
  Future<void> dispose() async {
    await controller.close();
    await routeChangesController.close();
  }
}

class _FakeAudioSource implements WakeWordAudioStreamSource {
  final StreamController<Int16List> controller =
      StreamController<Int16List>.broadcast();
  int startCount = 0;
  int stopCount = 0;

  @override
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000}) {
    startCount++;
    return controller.stream;
  }

  @override
  Future<void> stopFrameStream() async {
    stopCount++;
  }

  @override
  Future<void> dispose() => controller.close();
}

class _FakeSttEngine implements SttEngine {
  _FakeSttEngine(this.responses);

  final List<String> responses;
  int callCount = 0;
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
    lastPcm = pcm;
    final idx = callCount < responses.length ? callCount : responses.length - 1;
    callCount++;
    return SttTranscription(
      text: responses[idx],
      language: 'en',
      averageConfidence: 0.95,
      duration: const Duration(milliseconds: 20),
    );
  }

  @override
  Future<void> dispose() async {}
}

class _StubAudioAdapter implements AudioInputAdapter {
  @override
  Stream<AudioCaptureEvent>? get captureEvents => null;

  @override
  Future<void> startCapture() async {}

  @override
  Future<Int16List> stopCapture() async => Int16List(8000);

  @override
  Future<void> abortCapture() async {}

  @override
  Future<void> dispose() async {}
}

Int16List _tone(int samples) {
  final out = Int16List(samples);
  for (var i = 0; i < samples; i++) {
    out[i] = i.isEven ? 3500 : -3500;
  }
  return out;
}

Int16List _silence(int samples) => Int16List(samples);

Future<void> _flush() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late ActionRegistry registry;

  setUp(() {
    registry = InMemoryActionRegistry()
      ..registerGlobalActions(const <ActionSchema>[
        ActionSchema(
          name: 'navigate',
          description: 'Navigate.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'target': <String, Object?>{'type': 'string'},
            },
            'required': <String>['target'],
          },
          fastPathPatterns: <String>[r'^open (?<target>[a-z_]+)$'],
        ),
      ]);
  });

  test('one-shot wake phrase dispatches trailing transcript immediately',
      () async {
    final wakeStt = _FakeSttEngine(<String>['Hey App, open inventory']);
    final sdkStt = _FakeSttEngine(<String>['unused']);
    final source = _FakeAudioSource();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: registry,
      sttEngine: sdkStt,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();

    var hapticCalls = 0;
    final trigger = WakeWordTrigger(
      controller: controller,
      engine: SttWakeWordEngine(
        sttEngine: wakeStt,
        checkInterval: const Duration(milliseconds: 250),
      ),
      config: WakeWordConfig(
        wakePhrases: <String>['hey app'],
        cooldown: const Duration(seconds: 2),
      ),
      audioSource: source,
      onHapticTrigger: () async {
        hapticCalls++;
      },
    );

    await trigger.start();
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    source.controller.add(_tone(4000));
    await _flush();

    expect(hapticCalls, equals(1));
    expect(sdkStt.callCount, equals(0));
    final draft = controller.lastEvent;
    expect(draft, isA<VoiceActionDraft>());
    final actionDraft = draft! as VoiceActionDraft;
    expect(actionDraft.tool, equals('navigate'));
    expect(actionDraft.args['target'], equals('inventory'));
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    trigger.dispose();
    controller.dispose();
    await source.dispose();
  });

  test('two-step wake phrase captures speech until silenceStopTimeout',
      () async {
    final wakeStt = _FakeSttEngine(<String>['Hey App']);
    final sdkStt = _FakeSttEngine(<String>['open inventory']);
    final source = _FakeAudioSource();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: registry,
      sttEngine: sdkStt,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();

    final trigger = WakeWordTrigger(
      controller: controller,
      engine: SttWakeWordEngine(
        sttEngine: wakeStt,
        checkInterval: const Duration(milliseconds: 250),
      ),
      config: WakeWordConfig(
        wakePhrases: <String>['hey app'],
        silenceStopTimeout: const Duration(milliseconds: 500),
      ),
      audioSource: source,
      enableHapticFeedback: false,
    );

    await trigger.start();
    source.controller.add(_tone(4000));
    await _flush();
    expect(trigger.state, WakeWordTriggerState.capturingCommand);

    // 250 ms speech + 500 ms silence triggers dispatch via feedPcm.
    source.controller.add(_tone(4000));
    source.controller.add(_silence(4000));
    source.controller.add(_silence(4000));
    await _flush();

    expect(sdkStt.callCount, equals(1));
    final draft = controller.lastEvent;
    expect(draft, isA<VoiceActionDraft>());
    expect((draft! as VoiceActionDraft).args['target'], equals('inventory'));
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    trigger.dispose();
    controller.dispose();
    await source.dispose();
  });

  test('maxCommandDuration auto-stops continuous speech and dispatches',
      () async {
    final wakeStt = _FakeSttEngine(<String>['Hey App']);
    final sdkStt = _FakeSttEngine(<String>['open inventory']);
    final source = _FakeAudioSource();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: registry,
      sttEngine: sdkStt,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();

    final trigger = WakeWordTrigger(
      controller: controller,
      engine: SttWakeWordEngine(
        sttEngine: wakeStt,
        checkInterval: const Duration(milliseconds: 250),
      ),
      config: WakeWordConfig(
        wakePhrases: <String>['hey app'],
        maxCommandDuration: const Duration(milliseconds: 750),
      ),
      audioSource: source,
      enableHapticFeedback: false,
    );

    await trigger.start();
    source.controller.add(_tone(4000));
    await _flush();
    expect(trigger.state, WakeWordTriggerState.capturingCommand);

    // Continuous speech (no silence) hits maxCommandDuration at 750 ms.
    source.controller.add(_tone(4000));
    source.controller.add(_tone(4000));
    source.controller.add(_tone(4000));
    await _flush();

    expect(sdkStt.callCount, equals(1));
    expect(controller.lastEvent, isA<VoiceActionDraft>());

    trigger.dispose();
    controller.dispose();
    await source.dispose();
  });

  test('noSpeechTimeout returns quietly to wake listening', () async {
    final wakeStt = _FakeSttEngine(<String>['Hey App']);
    final sdkStt = _FakeSttEngine(<String>['unused']);
    final source = _FakeAudioSource();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: registry,
      sttEngine: sdkStt,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();

    final trigger = WakeWordTrigger(
      controller: controller,
      engine: SttWakeWordEngine(
        sttEngine: wakeStt,
        checkInterval: const Duration(milliseconds: 250),
      ),
      config: WakeWordConfig(
        wakePhrases: <String>['hey app'],
        noSpeechTimeout: const Duration(milliseconds: 500),
      ),
      audioSource: source,
      enableHapticFeedback: false,
    );

    await trigger.start();
    source.controller.add(_tone(4000));
    await _flush();
    expect(trigger.state, WakeWordTriggerState.capturingCommand);

    source.controller.add(_silence(4000));
    source.controller.add(_silence(4000));
    await _flush();

    expect(sdkStt.callCount, equals(0));
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    trigger.dispose();
    controller.dispose();
    await source.dispose();
  });

  test('manual PTT pauses wake-word scanning and auto-resumes after stopPtt',
      () async {
    final wakeStt = _FakeSttEngine(<String>['Hey App']);
    final sdkStt = _FakeSttEngine(<String>['open inventory']);
    final source = _FakeAudioSource();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: registry,
      sttEngine: sdkStt,
      audioInputAdapter: _StubAudioAdapter(),
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();

    final trigger = WakeWordTrigger(
      controller: controller,
      engine: SttWakeWordEngine(sttEngine: wakeStt),
      config: WakeWordConfig(wakePhrases: <String>['hey app']),
      audioSource: source,
      enableHapticFeedback: false,
    );

    await trigger.start();
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    await controller.startPtt();
    expect(trigger.state, WakeWordTriggerState.paused);

    await controller.stopPtt();
    await _flush();
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    trigger.pause();
    expect(trigger.state, WakeWordTriggerState.paused);
    trigger.resume();
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);

    await trigger.stop();
    expect(trigger.state, WakeWordTriggerState.stopped);
    expect(source.stopCount, greaterThanOrEqualTo(1));

    trigger.dispose();
    controller.dispose();
    await source.dispose();
  });

  test(
      'selects wireless headphones, hot-swaps on disconnect, and resamples 8 kHz HFP',
      () async {
    final wakeStt = _FakeSttEngine(<String>['Hey App, open inventory']);
    final sdkStt = _FakeSttEngine(<String>['unused']);
    final source = _FakeRoutableAudioSource(
      availableRoutes: <AudioInputRoute>[
        AudioInputRoute.builtInMic,
        AudioInputRoute.bluetoothHeadset,
        AudioInputRoute.bluetoothLeHeadset,
      ],
      currentSampleRateHz: 8000,
    );
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
      ),
      actionRegistry: registry,
      sttEngine: sdkStt,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();

    final routeTransitions = <String>[];
    final trigger = WakeWordTrigger(
      controller: controller,
      engine: SttWakeWordEngine(
        sttEngine: wakeStt,
        checkInterval: const Duration(milliseconds: 500),
      ),
      config: WakeWordConfig(wakePhrases: <String>['hey app']),
      audioSource: source,
      enableHapticFeedback: false,
      onRouteChanged: (AudioInputRoute prev, AudioInputRoute next) {
        routeTransitions.add('${prev.name}->${next.name}');
      },
    );

    await trigger.start();
    expect(trigger.currentRoute, equals(AudioInputRoute.bluetoothLeHeadset));
    expect(trigger.currentRoute.isWireless, isTrue);

    // 500 ms at 8 kHz HFP CVSD (4000 samples) -> resampled & detected.
    source.controller.add(_tone(4000));
    await _flush();
    expect(controller.lastEvent, isA<VoiceActionDraft>());

    // Wireless earbuds disconnect -> falls back cleanly to built-in mic.
    source.routeChangesController
        .add(const <AudioInputRoute>[AudioInputRoute.builtInMic]);
    await _flush();
    expect(trigger.currentRoute, equals(AudioInputRoute.builtInMic));

    // Classic Bluetooth headset reconnects -> hot-swaps back to wireless.
    source.routeChangesController.add(const <AudioInputRoute>[
      AudioInputRoute.builtInMic,
      AudioInputRoute.bluetoothHeadset,
    ]);
    await _flush();
    expect(trigger.currentRoute, equals(AudioInputRoute.bluetoothHeadset));
    expect(
      routeTransitions,
      equals(<String>[
        'builtInMic->bluetoothLeHeadset',
        'bluetoothLeHeadset->builtInMic',
        'builtInMic->bluetoothHeadset',
      ]),
    );

    trigger.dispose();
    controller.dispose();
    await source.dispose();
  });
}
