import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _StubAudioAdapter implements AudioInputAdapter {
  int abortCount = 0;

  @override
  Future<void> startCapture() async {}

  @override
  Future<Int16List> stopCapture() async => Int16List(8000);

  @override
  Future<void> abortCapture() async {
    abortCount++;
  }

  @override
  Stream<AudioCaptureEvent>? get captureEvents => null;

  @override
  Future<void> dispose() async {}
}

class _CountingWakeSource implements WakeWordAudioStreamSource {
  int starts = 0;
  int stops = 0;
  final StreamController<Int16List> _ctrl =
      StreamController<Int16List>.broadcast();

  @override
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000}) {
    starts++;
    return _ctrl.stream;
  }

  @override
  Future<void> stopFrameStream() async {
    stops++;
  }

  @override
  Future<void> dispose() => _ctrl.close();
}

class _NoOpWakeEngine implements WakeWordEngine {
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(WakeWordConfig config, {String? modelPath}) async {
    _loaded = true;
  }

  @override
  Future<WakeWordDetection?> processFrame(
    Int16List pcmFrame, {
    int sampleRateHz = 16000,
  }) async =>
      null;

  @override
  void reset() {}

  @override
  Future<void> dispose() async {
    _loaded = false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'MethodChannelAudioInputBackend & PlatformTelemetryKeyProvider round-trip',
      () async {
    const channel =
        MethodChannel(MethodChannelAudioInputBackend.defaultMethodChannelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      switch (call.method) {
        case 'checkMicrophonePermission':
          return 'granted';
        case 'getAvailableRoutes':
          return <String>['bluetoothLeHeadset', 'builtInMic'];
        case 'stopRecording':
          final bytes = ByteData(4)
            ..setInt16(0, 1000, Endian.little)
            ..setInt16(2, -1000, Endian.little);
          return bytes.buffer.asUint8List();
        case 'getOrCreateTelemetryKey':
          return 'abc123key';
        default:
          return null;
      }
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final backend = MethodChannelAudioInputBackend();
    expect(
      await backend.checkMicrophonePermission(),
      MicrophonePermissionStatus.granted,
    );
    expect(
      await backend.getAvailableRoutes(),
      <AudioInputRoute>[
        AudioInputRoute.bluetoothLeHeadset,
        AudioInputRoute.builtInMic,
      ],
    );
    await backend.startRecording(
      config: AudioCaptureConfig.defaults,
      route: AudioInputRoute.bluetoothLeHeadset,
    );
    final pcm = await backend.stopRecording();
    expect(pcm, <int>[1000, -1000]);

    final keyProvider = PlatformTelemetryKeyProvider();
    expect(await keyProvider.getOrCreateKey(), 'abc123key');
  });

  test('AssetBundleModelProvider uses streaming fileExtractor when supplied',
      () async {
    final tmp = await Directory.systemTemp.createTemp('va_stream_ext_');
    addTearDown(() => tmp.delete(recursive: true));

    final payload = 'streaming-model-bytes';
    final expectedSha = Sha256.digestString(payload);
    final provider = AssetBundleModelProvider(
      spec: AssetModelBundleSpec(
        bundleVersion: 'v1',
        stt: AssetModelSpec(
          assetKey: 'assets/stt.bin',
          fileName: 'stt.bin',
          expectedSha256: expectedSha,
          expectedSizeBytes: payload.length,
        ),
        llm: AssetModelSpec(
          assetKey: 'assets/llm.gguf',
          fileName: 'llm.gguf',
          expectedSha256: expectedSha,
          expectedSizeBytes: payload.length,
        ),
      ),
      targetDirectoryProvider: () async => tmp,
      fileExtractor: ({
        required String assetKey,
        required String destPath,
      }) async {
        await File(destPath).writeAsString(payload);
        return PlatformAssetExtractionResult(
          bytesWritten: payload.length,
          sha256: expectedSha,
        );
      },
    );

    final resolved = await provider.resolvePaths();
    expect(File(resolved.sttModelPath).readAsStringSync(), payload);
    expect(File(resolved.llmModelPath).readAsStringSync(), payload);
  });

  test('WakeWordTrigger releases mic on PTT and reacquires on ready', () async {
    final audio = _StubAudioAdapter();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      audioInputAdapter: audio,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final source = _CountingWakeSource();
    final trigger = WakeWordTrigger(
      controller: controller,
      engine: _NoOpWakeEngine(),
      config: WakeWordConfig(wakePhrases: const <String>['hey app']),
      audioSource: source,
      releaseMicOnPtt: true,
      enableHapticFeedback: false,
    );
    addTearDown(trigger.dispose);

    await trigger.start();
    expect(source.starts, 1);

    await controller.startPtt();
    await Future<void>.delayed(Duration.zero);
    expect(source.stops, 1);

    await sdk.abortListening();
    await Future<void>.delayed(Duration.zero);
    expect(source.starts, 2);
  });

  test('VoiceAssistantController aborts active PTT on app background',
      () async {
    final audio = _StubAudioAdapter();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      audioInputAdapter: audio,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: true,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    await controller.startPtt();
    await Future<void>.delayed(Duration.zero);
    expect(controller.isListening, isTrue);

    controller.didChangeAppLifecycleState(AppLifecycleState.paused);
    await Future<void>.delayed(Duration.zero);

    expect(audio.abortCount, 1);
    expect(controller.isListening, isFalse);
    expect(controller.lastEvent, isA<VoiceRejected>());
  });

  testWidgets('GlanceAndTapDraftSheet validates JSON and supports Turkish copy',
      (WidgetTester tester) async {
    Map<String, Object?>? confirmed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GlanceAndTapDraftSheet(
            strings: const VoiceAssistantStrings.turkish(),
            draft: const VoiceActionDraft(
              tool: 'update_meta',
              args: <String, Object?>{
                'meta': <String, Object?>{'a': 1},
              },
              rawTranscript: 'meta güncelle',
              latency: Duration.zero,
            ),
            onConfirm: (Map<String, Object?> args) => confirmed = args,
            onCancel: () {},
          ),
        ),
      ),
    );

    expect(find.text('Onayla'), findsOneWidget);
    expect(find.text('İptal'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '{bad json');
    await tester.tap(find.text('Onayla'));
    await tester.pump();

    expect(find.text('Geçerli JSON girin'), findsOneWidget);
    expect(confirmed, isNull);
  });

  test('MethodChannelAudioInputBackend.requestMicrophonePermission round-trips',
      () async {
    const channel =
        MethodChannel(MethodChannelAudioInputBackend.defaultMethodChannelName);
    var lastIncludeBt = false;
    var nextResponse = 'granted';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'requestMicrophonePermission') {
        final args = call.arguments as Map<Object?, Object?>?;
        lastIncludeBt = args?['includeBluetoothConnect'] == true;
        return nextResponse;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final backend = MethodChannelAudioInputBackend();
    expect(
      await backend.requestMicrophonePermission(includeBluetoothConnect: true),
      MicrophonePermissionStatus.granted,
    );
    expect(lastIncludeBt, isTrue);

    nextResponse = 'denied';
    expect(
      await backend.requestMicrophonePermission(),
      MicrophonePermissionStatus.denied,
    );

    nextResponse = 'unexpected';
    expect(
      await backend.requestMicrophonePermission(),
      MicrophonePermissionStatus.unknown,
    );
  });

  test('sharedRouteChanges multiplexes route updates across consumers',
      () async {
    const routeChannelName = 'voice_assistant_flutter/test_shared_routes';
    const codec = StandardMethodCodec();
    var listenCalls = 0;
    var cancelCalls = 0;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(routeChannelName),
            (MethodCall call) async {
      if (call.method == 'listen') {
        listenCalls++;
      } else if (call.method == 'cancel') {
        cancelCalls++;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(routeChannelName),
        null,
      );
    });

    const routeChannel = EventChannel(routeChannelName);
    final backend = MethodChannelAudioInputBackend(routeChannel: routeChannel);
    final wakeSource =
        MethodChannelWakeWordAudioSource(routeChannel: routeChannel);

    final aEvents = <List<AudioInputRoute>>[];
    final bEvents = <List<AudioInputRoute>>[];
    final subA = backend.routeChanges.listen(aEvents.add);
    final subB = wakeSource.routeChanges.listen(bEvents.add);

    final envelope = codec.encodeSuccessEnvelope(
      const <String>['bluetoothLeHeadset', 'builtInMic'],
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(routeChannelName, envelope, (_) {});
    await Future<void>.delayed(Duration.zero);

    expect(listenCalls, 1);
    expect(aEvents.single, <AudioInputRoute>[
      AudioInputRoute.bluetoothLeHeadset,
      AudioInputRoute.builtInMic,
    ]);
    expect(bEvents.single, <AudioInputRoute>[
      AudioInputRoute.bluetoothLeHeadset,
      AudioInputRoute.builtInMic,
    ]);

    await subA.cancel();
    expect(cancelCalls, 0);
    await subB.cancel();
    expect(cancelCalls, 1);
  });

  test(
      'MethodChannelWakeWordAudioSource forwards startFrameStream error to stream',
      () async {
    const methodChannelName = 'voice_assistant_flutter/test_wake_method';
    const frameChannelName = 'voice_assistant_flutter/test_wake_frames';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(methodChannelName),
            (MethodCall call) async {
      if (call.method == 'startFrameStream') {
        throw PlatformException(
          code: 'FRAME_STREAM_FAILED',
          message: 'Mic permission denied',
        );
      }
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(frameChannelName),
            (MethodCall call) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(methodChannelName),
        null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(frameChannelName),
        null,
      );
    });

    final source = MethodChannelWakeWordAudioSource(
      methodChannel: const MethodChannel(methodChannelName),
      frameChannel: const EventChannel(frameChannelName),
    );
    final errorCompleter = Completer<Object>();
    final sub = source.startFrameStream().listen(
      (_) {},
      onError: (Object err) {
        if (!errorCompleter.isCompleted) {
          errorCompleter.complete(err);
        }
      },
    );
    final err = await errorCompleter.future.timeout(const Duration(seconds: 2));

    expect(err, isA<PlatformException>());
    await sub.cancel();
    await source.dispose();
  });

  test(
      'PlatformAudioInputAdapter awaits beforeCaptureStart (releaseForPtt) before startRecording',
      () async {
    final timeline = <String>[];
    final backend = _TimelineAudioBackend(timeline);
    final wakeSource = _DelayedStopWakeSource(timeline);

    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final trigger = WakeWordTrigger(
      controller: controller,
      engine: _NoOpWakeEngine(),
      config: WakeWordConfig(wakePhrases: const <String>['hey app']),
      audioSource: wakeSource,
      enableHapticFeedback: false,
    );
    addTearDown(trigger.dispose);
    await trigger.start();

    final adapter = PlatformAudioInputAdapter(
      backend: backend,
      beforeCaptureStart: trigger.releaseForPtt,
    );
    addTearDown(adapter.dispose);

    await adapter.startCapture();
    expect(
      timeline,
      <String>['wake_stop_start', 'wake_stop_end', 'ptt_start'],
    );
  });

  testWidgets('VoiceRejectedRetryBar supports permissionDenied in EN and TR',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VoiceRejectedRetryBar.fromEvent(
            event: const VoiceRejected(
              reason: VoiceRejectionReason.permissionDenied,
              rawTranscript: '',
            ),
            strings: const VoiceAssistantStrings.turkish(),
            onRetry: () {},
            onQuickEdit: () {},
          ),
        ),
      ),
    );
    expect(find.text('Mikrofon izni gerekli'), findsOneWidget);
    expect(find.byIcon(Icons.mic_off_outlined), findsOneWidget);
    expect(
      const VoiceAssistantStrings.english()
          .rejectionHeading(VoiceRejectionReason.permissionDenied),
      'Microphone permission is required',
    );
  });

  test(
      'WakeWordTrigger.releaseForPtt awaits in-flight stop and resume recovers',
      () async {
    final timeline = <String>[];
    final wakeSource = _DelayedStopWakeSource(timeline);
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final trigger = WakeWordTrigger(
      controller: controller,
      engine: _NoOpWakeEngine(),
      config: WakeWordConfig(wakePhrases: const <String>['hey app']),
      audioSource: wakeSource,
      maxQueuedFrames: 2,
      enableHapticFeedback: false,
    );
    addTearDown(trigger.dispose);
    await trigger.start();

    // Two concurrent releaseForPtt calls must share the same in-flight stop.
    await Future.wait(<Future<void>>[
      trigger.releaseForPtt(),
      trigger.releaseForPtt(),
    ]);
    expect(timeline, <String>['wake_stop_start', 'wake_stop_end']);

    // Pause while mic released, then resume -> must reacquire stream cleanly.
    trigger.pause();
    trigger.resume();
    expect(trigger.state, WakeWordTriggerState.listeningForWakeWord);
  });

  test('VoiceAssistantController.dispose is idempotent', () async {
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    await controller.initialize();
    controller.dispose();
    expect(() => controller.dispose(), returnsNormally);
  });

  test('PttHardwareTrigger routes cancel to abortListening and resets on error',
      () async {
    final audio = _StubAudioAdapter();
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      audioInputAdapter: audio,
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final trigger = PttHardwareTrigger(controller: controller);
    addTearDown(trigger.dispose);

    expect(
      trigger.handleEvent(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
        ),
      ),
      isTrue,
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.isListening, isTrue);

    expect(
      trigger.handleEvent(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.cancel,
        ),
      ),
      isTrue,
    );
    await Future<void>.delayed(Duration.zero);
    expect(audio.abortCount, 1);
    expect(controller.isListening, isFalse);
    expect(trigger.isPressed, isFalse);
  });

  testWidgets('GlanceAndTapDraftSheet checks container JSON type & keeps edits',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GlanceAndTapDraftSheet(
            strings: const VoiceAssistantStrings.turkish(),
            draft: const VoiceActionDraft(
              tool: 'update_tags',
              args: <String, Object?>{
                'tags': <Object?>['a'],
              },
              rawTranscript: 'etiket',
              latency: Duration.zero,
            ),
            onConfirm: (_) {},
            onCancel: () {},
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextFormField), '123');
    await tester.tap(find.text('Onayla'));
    await tester.pump();
    expect(find.text('Geçerli bir JSON dizisi girin'), findsOneWidget);

    // Equal-content rebuild must preserve in-progress text edits.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GlanceAndTapDraftSheet(
            strings: const VoiceAssistantStrings.turkish(),
            draft: const VoiceActionDraft(
              tool: 'update_tags',
              args: <String, Object?>{
                'tags': <Object?>['a'],
              },
              rawTranscript: 'etiket',
              latency: Duration(milliseconds: 5),
            ),
            onConfirm: (_) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    expect(find.text('123'), findsOneWidget);
  });

  testWidgets('PushToTalkButton supports null onQuickEdit and semantic onTap',
      (WidgetTester tester) async {
    final sdk = VoiceAssistantSdk(
      modelProvider: const FileSystemModelProvider(
        paths: ModelBundlePaths(
          sttModelPath: '/virtual/stt.bin',
          llmModelPath: '/virtual/llm.gguf',
        ),
      ),
      actionRegistry: InMemoryActionRegistry(),
      audioInputAdapter: _StubAudioAdapter(),
      validateModelFiles: false,
    );
    final controller = VoiceAssistantController(
      sdk: sdk,
      ownsSdk: true,
      observeMemoryPressure: false,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              PushToTalkButton(controller: controller),
              VoiceRejectedRetryBar.fromEvent(
                event: const VoiceRejected(
                  reason: VoiceRejectionReason.unrecognized,
                  rawTranscript: 'foo',
                ),
                onRetry: () {},
              ),
            ],
          ),
        ),
      ),
    );

    // Quick Edit button omitted when onQuickEdit is null.
    expect(find.text('Quick Edit'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);

    // Double-tap / semantic onTap toggles listening for screen-reader users.
    final handle = tester.ensureSemantics();
    final node = tester.getSemantics(find.byType(PushToTalkButton));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    handle.dispose();
  });

  test('SqlCipherTelemetryStore drains in-flight ops on close and redacts args',
      () async {
    final db = _SlowFakeEncryptedDb();
    final store = SqlCipherTelemetryStore(
      database: db,
      keyProvider: _StaticKeyProvider(),
      databasePath: '/virtual/telemetry.db',
      piiRedactor: _SimplePiiRedactor(),
    );

    final writeFuture = store.recordDelta(
      CorrectionDelta(
        id: 'd1',
        module: 'orders',
        redactedTranscript: 'secret',
        predictedAction: const <String, Object?>{
          'args': <String, Object?>{'note': 'call secret'},
        },
        actualAction: const <String, Object?>{
          'args': <String, Object?>{'note': 'ok'},
        },
        deltaType: 'EDITED',
        recordedAt: DateTime.utc(2026, 1, 1),
      ),
    );
    // Allow open to finish and insert to start.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final closeFuture = store.close();
    await Future.wait(<Future<void>>[writeFuture, closeFuture]);

    expect(db.closedAfterExecute, isTrue);
    expect(db.lastExecuteArgs.join('|'), isNot(contains('secret')));
    expect(db.lastExecuteArgs.join('|'), contains('[REDACTED]'));
  });
}

class _StaticKeyProvider implements TelemetryKeyProvider {
  @override
  Future<String> getOrCreateKey() async => 'test-key';
}

class _SimplePiiRedactor implements PiiRedactor {
  @override
  String redact(String transcript) =>
      transcript.replaceAll('secret', '[REDACTED]');
}

class _SlowFakeEncryptedDb implements EncryptedTelemetryDatabase {
  bool closed = false;
  bool closedAfterExecute = false;
  bool executing = false;
  List<Object?> lastExecuteArgs = const <Object?>[];

  @override
  Future<void> open({
    required String databasePath,
    required String encryptionKey,
  }) async {}

  @override
  Future<void> execute(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    if (sql.contains('INSERT')) {
      executing = true;
      lastExecuteArgs = arguments;
      await Future<void>.delayed(const Duration(milliseconds: 25));
      executing = false;
    }
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async =>
      const <Map<String, Object?>>[];

  @override
  Future<void> close() async {
    closed = true;
    closedAfterExecute = !executing;
  }
}

class _TimelineAudioBackend implements AudioInputBackend {
  _TimelineAudioBackend(this.timeline);

  final List<String> timeline;

  @override
  Future<void> startRecording({
    required AudioCaptureConfig config,
    required AudioInputRoute route,
  }) async {
    timeline.add('ptt_start');
  }

  @override
  Future<Int16List> stopRecording() async => Int16List(0);

  @override
  Future<void> abortRecording() async {}

  @override
  Future<List<AudioInputRoute>> getAvailableRoutes() async =>
      const <AudioInputRoute>[AudioInputRoute.builtInMic];

  @override
  Future<void> selectInputRoute(AudioInputRoute route) async {}

  @override
  Stream<List<AudioInputRoute>>? get routeChanges => null;

  @override
  Stream<AudioInterruptionEvent>? get interruptions => null;

  @override
  Future<void> dispose() async {}
}

class _DelayedStopWakeSource implements WakeWordAudioStreamSource {
  _DelayedStopWakeSource(this.timeline);

  final List<String> timeline;
  final StreamController<Int16List> _ctrl =
      StreamController<Int16List>.broadcast();

  @override
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000}) =>
      _ctrl.stream;

  @override
  Future<void> stopFrameStream() async {
    timeline.add('wake_stop_start');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    timeline.add('wake_stop_end');
  }

  @override
  Future<void> dispose() => _ctrl.close();
}
