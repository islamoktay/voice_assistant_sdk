import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _StubAudioAdapter implements AudioInputAdapter {
  int startCount = 0;
  int stopCount = 0;

  @override
  Future<void> startCapture() async {
    startCount++;
  }

  @override
  Future<Int16List> stopCapture() async {
    stopCount++;
    return Int16List(8000);
  }

  @override
  Future<void> abortCapture() async {}

  @override
  Stream<AudioCaptureEvent>? get captureEvents => null;

  @override
  Future<void> dispose() async {}
}

void main() {
  testWidgets('PushToTalkButton starts on press-down and stops on release',
      (tester) async {
    final audio = _StubAudioAdapter();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/models/stt.onnx',
          llmModelPath: '/models/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      audioInputAdapter: audio,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(sdk: sdk, ownsSdk: true);
    await controller.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PushToTalkButton(controller: controller)),
        ),
      ),
    );

    expect(find.byIcon(Icons.mic_none), findsOneWidget);

    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PushToTalkButton)));
    await tester.pump();

    expect(audio.startCount, equals(1));
    expect(controller.isListening, isTrue);
    expect(find.byIcon(Icons.mic), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();

    expect(audio.stopCount, equals(1));
    expect(controller.isListening, isFalse);
    expect(find.byIcon(Icons.mic_none), findsOneWidget);

    controller.dispose();
  });
}
