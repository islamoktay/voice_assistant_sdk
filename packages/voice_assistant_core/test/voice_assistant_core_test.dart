import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class _FakeAudioInputAdapter implements AudioInputAdapter {
  bool started = false;
  bool stopped = false;
  bool disposed = false;
  Int16List nextSamples = Int16List(8000); // 500 ms at 16 kHz

  @override
  Future<void> startCapture() async {
    started = true;
  }

  @override
  Future<Int16List> stopCapture() async {
    stopped = true;
    return nextSamples;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  const defaultPaths = ModelBundlePaths(
    sttModelPath: '/models/whisper_base_int8.onnx',
    llmModelPath: '/models/qwen3_0_6b_q4_k_m.gguf',
    vadModelPath: '/models/silero_vad.onnx',
  );

  group('VoiceRuntimeConfig', () {
    test('provides expected defaults', () {
      const config = VoiceRuntimeConfig();
      expect(config.cpuThreads, equals(4));
      expect(config.idleUnloadAfter, equals(const Duration(minutes: 3)));
      expect(config.maxUtteranceDuration, equals(const Duration(seconds: 15)));
      expect(
        config.minUtteranceDuration,
        equals(const Duration(milliseconds: 300)),
      );
      expect(config.maxContextTokens, equals(1024));
      expect(config.disableThinkingMode, isTrue);
    });
  });

  group('InMemoryActionRegistry', () {
    test('combines global and screen-scoped actions', () {
      final registry = InMemoryActionRegistry()
        ..registerGlobalActions(const <ActionSchema>[
          ActionSchema(
            name: 'navigate',
            description: 'Navigate to a screen',
            parametersSchema: <String, Object?>{'type': 'object'},
          ),
        ])
        ..registerScreenActions('orders', const <ActionSchema>[
          ActionSchema(
            name: 'create_order',
            description: 'Create an order',
            parametersSchema: <String, Object?>{'type': 'object'},
          ),
        ]);

      expect(
        registry.actionsForScreen('orders').map((a) => a.name).toList(),
        equals(<String>['navigate', 'create_order']),
      );
      expect(
        registry.actionsForScreen('stock').map((a) => a.name).toList(),
        equals(<String>['navigate']),
      );
    });
  });

  group('FileSystemModelProvider', () {
    test('returns configured bundle paths', () async {
      const provider = FileSystemModelProvider(paths: defaultPaths);
      final resolved = await provider.resolvePaths();
      expect(resolved.sttModelPath, equals(defaultPaths.sttModelPath));
      expect(resolved.llmModelPath, equals(defaultPaths.llmModelPath));
      expect(resolved.vadModelPath, equals(defaultPaths.vadModelPath));
    });
  });

  group('VoiceAssistantSdk', () {
    late _FakeAudioInputAdapter audio;
    late VoiceAssistantSdk sdk;

    setUp(() {
      audio = _FakeAudioInputAdapter();
      sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(paths: defaultPaths),
        actionRegistry: InMemoryActionRegistry(),
        audioInputAdapter: audio,
      );
    });

    tearDown(() async {
      await sdk.dispose();
    });

    test('transitions lifecycle states cleanly', () async {
      final states = <VoiceSessionState>[];
      final sub = sdk.events.listen((event) {
        if (event is VoiceStateChanged) {
          states.add(event.state);
        }
      });

      expect(sdk.state, equals(VoiceSessionState.uninitialized));

      await sdk.initialize();
      expect(sdk.state, equals(VoiceSessionState.ready));
      expect(sdk.resolvedModels, isNotNull);

      sdk.setActiveContext(const ScreenContext(screenId: 'orders'));
      expect(sdk.activeContext?.screenId, equals('orders'));

      await sdk.startPtt();
      expect(sdk.state, equals(VoiceSessionState.listening));
      expect(audio.started, isTrue);

      await sdk.stopPtt();
      expect(audio.stopped, isTrue);
      expect(sdk.state, equals(VoiceSessionState.ready));

      await sdk.dispose();
      expect(audio.disposed, isTrue);
      expect(sdk.state, equals(VoiceSessionState.disposed));

      await sub.cancel();
      expect(
        states,
        equals(<VoiceSessionState>[
          VoiceSessionState.ready,
          VoiceSessionState.listening,
          VoiceSessionState.processing,
          VoiceSessionState.ready,
          VoiceSessionState.disposed,
        ]),
      );
    });

    test('rejects utterances shorter than minUtteranceDuration', () async {
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      // 1600 samples at 16 kHz = 100 ms (< 300 ms default minimum).
      await sdk.feedPcm(Int16List(1600));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      final rejection = events.whereType<VoiceRejected>().single;
      expect(rejection.reason, equals(VoiceRejectionReason.utteranceTooShort));
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('throws when calling startPtt before initialize', () async {
      await expectLater(sdk.startPtt(), throwsStateError);
    });
  });
}
