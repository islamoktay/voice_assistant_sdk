import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _StubAudioAdapter implements AudioInputAdapter {
  _StubAudioAdapter({this.startError});

  int startCount = 0;
  int stopCount = 0;
  Object? startError;
  Object? stopError;

  @override
  Future<void> startCapture() async {
    startCount++;
    final error = startError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<Int16List> stopCapture() async {
    stopCount++;
    final error = stopError;
    if (error != null) {
      throw error;
    }
    return Int16List(8000);
  }

  @override
  Future<void> abortCapture() async {}

  @override
  Stream<AudioCaptureEvent>? get captureEvents => null;

  @override
  Future<void> dispose() async {}
}

class _BlockingSttEngine implements SttEngine {
  _BlockingSttEngine(this.completer);

  final Completer<SttTranscription> completer;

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
  }) =>
      completer.future;

  @override
  Future<void> dispose() async {}
}

class _FailingModelProvider implements ModelProvider {
  const _FailingModelProvider();

  @override
  Future<ModelBundlePaths> resolvePaths() async {
    throw StateError('Missing model bundle');
  }
}

VoiceAssistantSdk _createSdk({
  AudioInputAdapter? audio,
  SttEngine? sttEngine,
  ModelProvider? modelProvider,
}) {
  return VoiceAssistantSdk(
    modelProvider: modelProvider ??
        const FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: '/models/stt.onnx',
            llmModelPath: '/models/llm.gguf',
          ),
        ),
    actionRegistry: InMemoryActionRegistry(),
    audioInputAdapter: audio,
    sttEngine: sttEngine,
    validateModelFiles: false,
  );
}

void main() {
  testWidgets('PushToTalkButton starts on press-down and stops on release',
      (tester) async {
    final audio = _StubAudioAdapter();
    final controller = VoiceAssistantController(
      sdk: _createSdk(audio: audio),
      ownsSdk: true,
    );
    await controller.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    expect(controller.canStartPtt, isTrue);
    expect(controller.isProcessing, isFalse);

    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();

    expect(audio.startCount, equals(1));
    expect(controller.isListening, isTrue);
    expect(controller.canStartPtt, isFalse);
    expect(find.byIcon(Icons.mic), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();

    expect(audio.stopCount, equals(1));
    expect(controller.isListening, isFalse);
    expect(controller.canStartPtt, isTrue);
    expect(find.byIcon(Icons.mic_none), findsOneWidget);

    controller.dispose();
  });

  testWidgets(
      'PushToTalkButton keeps PTT active when pointer drifts 40 px while holding',
      (tester) async {
    final audio = _StubAudioAdapter();
    final controller = VoiceAssistantController(
      sdk: _createSdk(audio: audio),
      ownsSdk: true,
    );
    await controller.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    final startPos = tester.getCenter(find.byType(PushToTalkButton));
    final gesture = await tester.startGesture(startPos);
    await tester.pump();

    expect(audio.startCount, equals(1));
    expect(controller.isListening, isTrue);

    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();

    expect(audio.stopCount, equals(0));
    expect(controller.isListening, isTrue);
    expect(find.byIcon(Icons.mic), findsOneWidget);

    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();

    expect(audio.stopCount, equals(0));
    expect(controller.isListening, isTrue);

    await gesture.up();
    await tester.pumpAndSettle();

    expect(audio.stopCount, equals(1));
    expect(controller.isListening, isFalse);

    controller.dispose();
  });

  testWidgets(
      'PushToTalkButton ignores taps when uninitialized and shows muted surface',
      (tester) async {
    final audio = _StubAudioAdapter();
    final controller = VoiceAssistantController(
      sdk: _createSdk(audio: audio),
      ownsSdk: true,
    );

    final theme = ThemeData.light();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    expect(controller.canStartPtt, isFalse);
    final container = tester.widget<Container>(
      find.descendant(
        of: find.byType(PushToTalkButton),
        matching: find.byType(Container),
      ),
    );
    final decoration = container.decoration as BoxDecoration?;
    expect(
        decoration?.color, equals(theme.colorScheme.surfaceContainerHighest));

    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(audio.startCount, equals(0));
    expect(audio.stopCount, equals(0));

    controller.dispose();
  });

  testWidgets('PushToTalkButton ignores taps when controller is in error state',
      (tester) async {
    final audio = _StubAudioAdapter();
    final controller = VoiceAssistantController(
      sdk: _createSdk(
        audio: audio,
        modelProvider: const _FailingModelProvider(),
      ),
      ownsSdk: true,
    );

    await expectLater(controller.initialize(), throwsStateError);
    await tester.pump();
    expect(controller.state, equals(VoiceSessionState.error));
    expect(controller.canStartPtt, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(audio.startCount, equals(0));
    expect(audio.stopCount, equals(0));

    controller.dispose();
  });

  testWidgets(
      'PushToTalkButton shows CircularProgressIndicator and ignores taps while processing',
      (tester) async {
    final sttCompleter = Completer<SttTranscription>();
    final audio = _StubAudioAdapter();
    final controller = VoiceAssistantController(
      sdk: _createSdk(
        audio: audio,
        sttEngine: _BlockingSttEngine(sttCompleter),
      ),
      ownsSdk: true,
    );
    await controller.initialize();

    final theme = ThemeData.light();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    final hold = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();
    await hold.up();
    await tester.pump();

    expect(controller.isProcessing, isTrue);
    expect(controller.canStartPtt, isFalse);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    final container = tester.widget<Container>(
      find.descendant(
        of: find.byType(PushToTalkButton),
        matching: find.byType(Container),
      ),
    );
    final decoration = container.decoration as BoxDecoration?;
    expect(
        decoration?.color, equals(theme.colorScheme.surfaceContainerHighest));

    // Pressing during processing must be ignored with no exception.
    final secondTap = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();
    await secondTap.up();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(audio.startCount, equals(1));

    sttCompleter.complete(
      const SttTranscription(
        text: '',
        language: 'en',
        duration: Duration(milliseconds: 500),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.isProcessing, isFalse);
    expect(controller.canStartPtt, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.mic_none), findsOneWidget);

    controller.dispose();
  });

  testWidgets(
      'PushToTalkButton forwards async startPtt/stopPtt errors to controller.onError',
      (tester) async {
    final errors = <Object>[];
    final audio = _StubAudioAdapter(
      startError: StateError('mic unavailable'),
    );
    final controller = VoiceAssistantController(
      sdk: _createSdk(audio: audio),
      ownsSdk: true,
      onError: (error, _) => errors.add(error),
    );
    await controller.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    final firstTap = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();
    await firstTap.up();
    await tester.pump();

    expect(errors, hasLength(1));
    expect(errors.first, isA<StateError>());
    expect(controller.canStartPtt, isTrue);

    audio
      ..startError = null
      ..stopError = StateError('stop failed');

    final secondTap = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();
    await secondTap.up();
    await tester.pump();

    expect(errors, hasLength(2));
    expect(errors.last.toString(), contains('stop failed'));

    controller.dispose();
  });

  test('VoiceAssistantController.clearLastEvent notifies only when non-null',
      () async {
    final audio = _StubAudioAdapter();
    final controller = VoiceAssistantController(
      sdk: _createSdk(audio: audio),
      ownsSdk: true,
    );
    await controller.initialize();

    var notifications = 0;
    controller.addListener(() => notifications++);

    // Clearing when already null must not notify listeners.
    expect(controller.lastEvent, isNull);
    controller.clearLastEvent();
    expect(notifications, equals(0));

    // Emit a non-state event via feedPcm with an utterance below minimum duration.
    await controller.sdk.feedPcm(Int16List(10));
    await Future<void>.delayed(Duration.zero);

    expect(controller.lastEvent, isA<VoiceRejected>());
    final beforeClear = notifications;

    controller.clearLastEvent();
    expect(controller.lastEvent, isNull);
    expect(notifications, equals(beforeClear + 1));

    // Calling clearLastEvent again is a no-op.
    controller.clearLastEvent();
    expect(notifications, equals(beforeClear + 1));

    controller.dispose();
    // Safe after dispose.
    controller.clearLastEvent();
  });
}
