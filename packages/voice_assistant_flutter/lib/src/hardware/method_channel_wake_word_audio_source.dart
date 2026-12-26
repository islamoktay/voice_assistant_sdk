import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import '../audio/method_channel_audio_backend.dart';
import '../audio/platform_audio_input_adapter.dart';
import '../hardware/wake_word_trigger.dart';

/// Concrete Android/iOS [RoutableWakeWordAudioStreamSource] backed by
/// `VoiceAssistantFlutterPlugin` platform channels.
class MethodChannelWakeWordAudioSource
    implements RoutableWakeWordAudioStreamSource {
  /// Creates a [MethodChannelWakeWordAudioSource].
  MethodChannelWakeWordAudioSource({
    MethodChannel? methodChannel,
    EventChannel? frameChannel,
    EventChannel? routeChannel,
    this.logger,
  })  : _methodChannel = methodChannel ??
            const MethodChannel(
              MethodChannelAudioInputBackend.defaultMethodChannelName,
            ),
        _frameChannel =
            frameChannel ?? const EventChannel(defaultFrameChannelName),
        _routeChannel = routeChannel ??
            const EventChannel(
              MethodChannelAudioInputBackend.defaultRouteChannelName,
            );

  /// Default event channel streaming continuous PCM16 frames for wake-wording.
  static const String defaultFrameChannelName =
      'voice_assistant_flutter/audio_frames';

  final MethodChannel _methodChannel;
  final EventChannel _frameChannel;
  final EventChannel _routeChannel;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  int _currentSampleRateHz = 16000;
  StreamController<Int16List>? _frameController;
  StreamSubscription<Object?>? _frameSub;
  int _streamGeneration = 0;

  @override
  int get currentSampleRateHz => _currentSampleRateHz;

  @override
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000}) {
    _currentSampleRateHz = sampleRateHz;
    final generation = ++_streamGeneration;
    final previousSub = _frameSub;
    _frameSub = null;
    final previousController = _frameController;
    _frameController = null;
    final cleanupFuture = _cancelResources(previousSub, previousController);

    var invokeStarted = false;
    late final StreamController<Int16List> controller;
    controller = StreamController<Int16List>.broadcast(
      onListen: () {
        if (invokeStarted ||
            controller.isClosed ||
            generation != _streamGeneration) {
          return;
        }
        invokeStarted = true;

        unawaited(
          cleanupFuture.then((_) {
            if (controller.isClosed || generation != _streamGeneration) {
              return;
            }
            // Subscribe to the native EventChannel before invoking
            // startFrameStream so initial frames are never dropped and
            // MethodChannel errors propagate directly to stream listeners.
            _frameSub = _frameChannel.receiveBroadcastStream().listen(
              (Object? raw) {
                if (raw is Uint8List &&
                    raw.isNotEmpty &&
                    !controller.isClosed &&
                    generation == _streamGeneration) {
                  controller.add(
                    MethodChannelAudioInputBackend.decodeLittleEndianPcm16(raw),
                  );
                }
              },
              onError: (Object error, StackTrace stackTrace) {
                if (!controller.isClosed && generation == _streamGeneration) {
                  controller.addError(error, stackTrace);
                }
              },
            );

            unawaited(
              _methodChannel.invokeMethod<int>(
                'startFrameStream',
                <String, Object?>{'sampleRateHz': sampleRateHz},
              ).then((int? actualRate) {
                if (actualRate != null &&
                    actualRate > 0 &&
                    generation == _streamGeneration) {
                  _currentSampleRateHz = actualRate;
                }
              }).catchError((Object error, StackTrace stackTrace) {
                emitVoiceLog(
                  logger,
                  level: VoiceLogLevel.error,
                  component: 'MethodChannelWakeWordAudioSource',
                  message: 'Failed to start native wake-word frame stream',
                  error: error,
                  stackTrace: stackTrace,
                );
                if (!controller.isClosed && generation == _streamGeneration) {
                  controller.addError(error, stackTrace);
                }
              }),
            );
          }),
        );
      },
      onCancel: () {
        if (generation == _streamGeneration) {
          unawaited(stopFrameStream());
        }
      },
    );
    _frameController = controller;

    return controller.stream;
  }

  @override
  Future<void> stopFrameStream() async {
    _streamGeneration++;
    await _cancelResources(_frameSub, _frameController);
    _frameSub = null;
    _frameController = null;
    try {
      await _methodChannel.invokeMethod<void>('stopFrameStream');
    } catch (error, stackTrace) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.warning,
        component: 'MethodChannelWakeWordAudioSource',
        message: 'Failed to stop native wake-word frame stream',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static Future<void> _cancelResources(
    StreamSubscription<Object?>? sub,
    StreamController<Int16List>? controller,
  ) async {
    await sub?.cancel();
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
  }

  @override
  Future<List<AudioInputRoute>> getAvailableRoutes() async {
    final raw =
        await _methodChannel.invokeListMethod<String>('getAvailableRoutes');
    if (raw == null || raw.isEmpty) {
      return const <AudioInputRoute>[AudioInputRoute.builtInMic];
    }
    return MethodChannelAudioInputBackend.parseRoutes(raw);
  }

  @override
  Future<void> selectInputRoute(AudioInputRoute route) async {
    await _methodChannel.invokeMethod<void>(
      'selectInputRoute',
      <String, Object?>{'route': route.name},
    );
  }

  @override
  Stream<List<AudioInputRoute>> get routeChanges =>
      MethodChannelAudioInputBackend.sharedRouteChanges(_routeChannel);

  @override
  Future<void> dispose() async {
    await stopFrameStream();
  }
}
