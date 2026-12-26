import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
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

class _FakePttHardwareEventSource implements PttHardwareEventSource {
  final StreamController<PttHardwareEvent> controller =
      StreamController<PttHardwareEvent>.broadcast();
  bool disposed = false;

  void emit(PttHardwareEvent event) {
    controller.add(event);
  }

  @override
  Stream<PttHardwareEvent> get events => controller.stream;

  @override
  Future<void> dispose() async {
    disposed = true;
    await controller.close();
  }
}

class _FakeController extends VoiceAssistantController {
  _FakeController({
    required super.sdk,
    this.startError,
    this.stopError,
  }) : super(ownsSdk: true, observeMemoryPressure: false);

  final Object? startError;
  final Object? stopError;
  int startCalls = 0;
  int stopCalls = 0;
  int abortCalls = 0;

  @override
  Future<void> startPtt() async {
    startCalls++;
    if (startError != null) {
      throw startError!;
    }
    return super.startPtt();
  }

  @override
  Future<void> stopPtt() async {
    stopCalls++;
    if (stopError != null) {
      throw stopError!;
    }
    return super.stopPtt();
  }

  @override
  Future<void> abortListening({String? message}) async {
    abortCalls++;
    return super.abortListening(message: message);
  }
}

_FakeController _createController({
  _StubAudioAdapter? audio,
  Object? startError,
  Object? stopError,
}) {
  final sdk = VoiceAssistantSdk(
    modelProvider: const FileSystemModelProvider(
      paths: ModelBundlePaths(
        sttModelPath: '/models/stt.onnx',
        llmModelPath: '/models/llm.gguf',
      ),
    ),
    actionRegistry: InMemoryActionRegistry(),
    audioInputAdapter: audio ?? _StubAudioAdapter(),
    validateModelFiles: false,
  );
  return _FakeController(
    sdk: sdk,
    startError: startError,
    stopError: stopError,
  );
}

void main() {
  group('PttHardwareTrigger', () {
    test('is opt-in until attach() is called and detaches cleanly', () async {
      final audio = _StubAudioAdapter();
      final controller = _createController(audio: audio);
      await controller.initialize();
      final source = _FakePttHardwareEventSource();
      final trigger =
          PttHardwareTrigger(controller: controller, source: source);

      expect(trigger.isAttached, isFalse);

      // Events before attach() are ignored.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.startCalls, equals(0));
      expect(trigger.isPressed, isFalse);

      // Attach enables event binding; calling attach() twice is idempotent.
      trigger.attach();
      trigger.attach();
      expect(trigger.isAttached, isTrue);

      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.startCalls, equals(1));
      expect(audio.startCount, equals(1));
      expect(trigger.isPressed, isTrue);
      expect(trigger.activeSource, equals(PttTriggerSource.activeKey));

      // Detaching while held stops active PTT so the mic does not stay open.
      await trigger.detach();
      await Future<void>.delayed(Duration.zero);
      expect(trigger.isAttached, isFalse);
      expect(trigger.isPressed, isFalse);
      expect(controller.stopCalls, equals(1));
      expect(audio.stopCount, equals(1));

      await trigger.dispose();
      await source.dispose();
      controller.dispose();
    });

    test('debounces repeated Active Key key-down events during a single hold',
        () async {
      final audio = _StubAudioAdapter();
      final controller = _createController(audio: audio);
      await controller.initialize();
      final source = _FakePttHardwareEventSource();
      final trigger = PttHardwareTrigger(
        controller: controller,
        source: source,
        ownsSource: true,
        attachImmediately: true,
      );

      // Initial press starts PTT.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
          keyCode: 1015,
        ),
      );
      // OS key repeat events flagged with isRepeat: true are ignored.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
          isRepeat: true,
          keyCode: 1015,
        ),
      );
      // Duplicate press even without isRepeat flag is ignored while held.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
          keyCode: 1015,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.startCalls, equals(1));
      expect(audio.startCount, equals(1));
      expect(controller.isListening, isTrue);

      // Release ends the hold and stops PTT once.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.release,
          keyCode: 1015,
        ),
      );
      // Duplicate release is ignored.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.release,
          keyCode: 1015,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.stopCalls, equals(1));
      expect(audio.stopCount, equals(1));
      expect(controller.isListening, isFalse);

      // A subsequent distinct hold starts PTT again.
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.press,
          keyCode: 1015,
        ),
      );
      source.emit(
        const PttHardwareEvent(
          source: PttTriggerSource.activeKey,
          type: PttHardwareEventType.cancel,
          keyCode: 1015,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.startCalls, equals(2));
      expect(controller.stopCalls, equals(1));
      expect(controller.abortCalls, equals(1));
      expect(trigger.isPressed, isFalse);

      await trigger.dispose();
      expect(source.disposed, isTrue);
      controller.dispose();
    });

    test('binds Bluetooth headset PTT and prevents cross-source release',
        () async {
      final controller = _createController();
      await controller.initialize();
      final trigger = PttHardwareTrigger(controller: controller);

      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.bluetoothHeadset,
            type: PttHardwareEventType.press,
          ),
        ),
        isTrue,
      );
      expect(
        trigger.activeSource,
        equals(PttTriggerSource.bluetoothHeadset),
      );

      // Press or release from another source does not hijack or end the hold.
      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.press,
          ),
        ),
        isFalse,
      );
      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.release,
          ),
        ),
        isFalse,
      );
      expect(trigger.isPressed, isTrue);
      expect(controller.startCalls, equals(1));
      expect(controller.stopCalls, equals(0));

      // Matching Bluetooth release stops PTT.
      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.bluetoothHeadset,
            type: PttHardwareEventType.release,
          ),
        ),
        isTrue,
      );
      await Future<void>.delayed(Duration.zero);

      expect(trigger.isPressed, isFalse);
      expect(controller.stopCalls, equals(1));

      await trigger.dispose();
      controller.dispose();
    });

    test('respects enabledSources filter', () async {
      final controller = _createController();
      await controller.initialize();
      final trigger = PttHardwareTrigger(
        controller: controller,
        enabledSources: const <PttTriggerSource>{
          PttTriggerSource.bluetoothHeadset,
        },
      );

      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.press,
          ),
        ),
        isFalse,
      );
      expect(controller.startCalls, equals(0));

      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.bluetoothHeadset,
            type: PttHardwareEventType.press,
          ),
        ),
        isTrue,
      );
      expect(controller.startCalls, equals(1));

      await trigger.dispose();
      controller.dispose();
    });

    test('handleKeyEvent debounces KeyRepeatEvent from Flutter keyboard input',
        () async {
      final controller = _createController();
      await controller.initialize();
      final trigger = PttHardwareTrigger(controller: controller);

      final down = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.f12,
        logicalKey: LogicalKeyboardKey.f12,
        timeStamp: Duration.zero,
      );
      final repeat = KeyRepeatEvent(
        physicalKey: PhysicalKeyboardKey.f12,
        logicalKey: LogicalKeyboardKey.f12,
        timeStamp: const Duration(milliseconds: 500),
      );
      final up = KeyUpEvent(
        physicalKey: PhysicalKeyboardKey.f12,
        logicalKey: LogicalKeyboardKey.f12,
        timeStamp: const Duration(seconds: 1),
      );

      expect(trigger.handleKeyEvent(down), isTrue);
      expect(trigger.handleKeyEvent(repeat), isFalse);
      expect(trigger.handleKeyEvent(repeat), isFalse);
      expect(trigger.handleKeyEvent(up), isTrue);
      await Future<void>.delayed(Duration.zero);

      expect(controller.startCalls, equals(1));
      expect(controller.stopCalls, equals(1));

      await trigger.dispose();
      controller.dispose();
    });

    test('ignores orphan release/cancel and events after dispose()', () async {
      final controller = _createController();
      await controller.initialize();
      final trigger = PttHardwareTrigger(controller: controller);

      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.release,
          ),
        ),
        isFalse,
      );
      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.bluetoothHeadset,
            type: PttHardwareEventType.cancel,
          ),
        ),
        isFalse,
      );
      expect(controller.stopCalls, equals(0));

      await trigger.dispose();
      expect(trigger.isDisposed, isTrue);

      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.press,
          ),
        ),
        isFalse,
      );
      expect(controller.startCalls, equals(0));

      controller.dispose();
    });

    test('forwards async controller errors to onError callback', () async {
      final capturedErrors = <Object>[];
      final controller = _createController(
        startError: StateError('mic unavailable'),
        stopError: StateError('stop failed'),
      );
      await controller.initialize();
      final trigger = PttHardwareTrigger(
        controller: controller,
        onError: (error, _) => capturedErrors.add(error),
      );

      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.press,
          ),
        ),
        isTrue,
      );
      expect(
        trigger.handleEvent(
          const PttHardwareEvent(
            source: PttTriggerSource.activeKey,
            type: PttHardwareEventType.release,
          ),
        ),
        isTrue,
      );
      await Future<void>.delayed(Duration.zero);

      expect(capturedErrors, hasLength(2));
      expect(capturedErrors[0], isA<StateError>());
      expect(capturedErrors[1], isA<StateError>());

      await trigger.dispose();
      controller.dispose();
    });
  });

  group('EventChannelPttHardwareEventSource.parseEvent', () {
    test('parses valid snake_case and camelCase payloads and repeatCount', () {
      final activePress = EventChannelPttHardwareEventSource.parseEvent(
        <Object?, Object?>{
          'source': 'active_key',
          'type': 'press',
          'repeatCount': 2,
          'keyCode': 1015,
          'timestampMs': 1700000000000,
        },
      );
      expect(activePress, isNotNull);
      expect(activePress!.source, equals(PttTriggerSource.activeKey));
      expect(activePress.type, equals(PttHardwareEventType.press));
      expect(activePress.isRepeat, isTrue);
      expect(activePress.keyCode, equals(1015));
      expect(
        activePress.timestamp,
        equals(DateTime.fromMillisecondsSinceEpoch(1700000000000)),
      );

      final btRelease = EventChannelPttHardwareEventSource.parseEvent(
        <Object?, Object?>{
          'source': 'bluetoothHeadset',
          'type': 'release',
          'isRepeat': false,
        },
      );
      expect(btRelease, isNotNull);
      expect(btRelease!.source, equals(PttTriggerSource.bluetoothHeadset));
      expect(btRelease.type, equals(PttHardwareEventType.release));
      expect(btRelease.isRepeat, isFalse);
      expect(btRelease.keyCode, isNull);
    });

    test('returns null for malformed or unknown payloads', () {
      expect(EventChannelPttHardwareEventSource.parseEvent('invalid'), isNull);
      expect(
        EventChannelPttHardwareEventSource.parseEvent(
          <Object?, Object?>{'source': 'unknown', 'type': 'press'},
        ),
        isNull,
      );
      expect(
        EventChannelPttHardwareEventSource.parseEvent(
          <Object?, Object?>{'source': 'active_key', 'type': 'hold'},
        ),
        isNull,
      );
      expect(
        EventChannelPttHardwareEventSource.parseEvent(
          <Object?, Object?>{'type': 'press'},
        ),
        isNull,
      );
    });
  });

  group('PttHardwareEvent value semantics', () {
    test('supports equality, hashCode, and readable toString', () {
      final ts = DateTime.utc(2026, 12, 25, 12);
      final a = PttHardwareEvent(
        source: PttTriggerSource.activeKey,
        type: PttHardwareEventType.press,
        keyCode: 1015,
        timestamp: ts,
      );
      final b = PttHardwareEvent(
        source: PttTriggerSource.activeKey,
        type: PttHardwareEventType.press,
        keyCode: 1015,
        timestamp: ts,
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a.toString(), contains('activeKey'));
      expect(a.toString(), contains('1015'));
    });
  });
}
