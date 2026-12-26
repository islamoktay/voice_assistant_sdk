import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'platform_audio_input_adapter.dart';

/// Platform microphone permission status returned by
/// [MethodChannelAudioInputBackend.checkMicrophonePermission].
enum MicrophonePermissionStatus {
  /// Microphone access is granted.
  granted,

  /// Microphone access has been denied or restricted.
  denied,

  /// Permission status could not be determined.
  unknown,
}

/// Concrete Android/iOS [AudioInputBackend] communicating with
/// `VoiceAssistantFlutterPlugin` over Flutter platform channels.
///
/// Supports:
/// - 16 kHz mono 16-bit PCM capture (`AudioRecord` / `AVAudioEngine`).
/// - Hardware AGC toggle.
/// - Bluetooth LE Audio / SCO / wired headset / built-in mic routing and live
///   route-change events.
/// - OS audio-focus / interruption abort events.
/// - Microphone permission status queries.
class MethodChannelAudioInputBackend implements AudioInputBackend {
  /// Creates a [MethodChannelAudioInputBackend].
  MethodChannelAudioInputBackend({
    MethodChannel? methodChannel,
    EventChannel? routeChannel,
    EventChannel? interruptionChannel,
    this.logger,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel(defaultMethodChannelName),
        _routeChannel =
            routeChannel ?? const EventChannel(defaultRouteChannelName),
        _interruptionChannel = interruptionChannel ??
            const EventChannel(defaultInterruptionChannelName);

  /// Default method channel implemented by `VoiceAssistantFlutterPlugin`.
  static const String defaultMethodChannelName =
      'voice_assistant_flutter/platform';

  /// Default event channel streaming updated available input routes.
  static const String defaultRouteChannelName =
      'voice_assistant_flutter/audio_routes';

  /// Default event channel streaming OS audio interruptions.
  static const String defaultInterruptionChannelName =
      'voice_assistant_flutter/audio_interruptions';

  /// Ref-counted multiplexer so multiple Dart consumers (e.g. PTT backend and
  /// wake-word audio source) share one native `EventChannel` subscription on
  /// `voice_assistant_flutter/audio_routes` without overwriting the single
  /// native `routeSink`.
  static final Map<String, _SharedRouteChannelHub> _routeHubs =
      <String, _SharedRouteChannelHub>{};

  /// Returns a multiplexed broadcast stream of parsed [AudioInputRoute] lists
  /// for [channel]. The underlying native subscription is opened on first
  /// listener and cancelled automatically when the last listener cancels.
  static Stream<List<AudioInputRoute>> sharedRouteChanges(
    EventChannel channel,
  ) {
    final hub = _routeHubs.putIfAbsent(
      channel.name,
      () => _SharedRouteChannelHub(
        channel: channel,
        onEmpty: () => _routeHubs.remove(channel.name),
      ),
    );
    return hub.stream;
  }

  final MethodChannel _methodChannel;
  final EventChannel _routeChannel;
  final EventChannel _interruptionChannel;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  Stream<List<AudioInputRoute>>? _routeChanges;
  Stream<AudioInterruptionEvent>? _interruptions;

  /// Queries current OS microphone permission status without prompting.
  Future<MicrophonePermissionStatus> checkMicrophonePermission() async {
    try {
      final raw = await _methodChannel.invokeMethod<String>(
        'checkMicrophonePermission',
      );
      return _parsePermissionStatus(raw);
    } catch (error, stackTrace) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.warning,
        component: 'MethodChannelAudioInputBackend',
        message: 'Failed to check microphone permission',
        error: error,
        stackTrace: stackTrace,
      );
      return MicrophonePermissionStatus.unknown;
    }
  }

  /// Requests OS microphone permission (and optionally Android 12+
  /// `BLUETOOTH_CONNECT` when [includeBluetoothConnect] is `true`).
  Future<MicrophonePermissionStatus> requestMicrophonePermission({
    bool includeBluetoothConnect = false,
  }) async {
    try {
      final raw = await _methodChannel.invokeMethod<String>(
        'requestMicrophonePermission',
        <String, Object?>{
          'includeBluetoothConnect': includeBluetoothConnect,
        },
      );
      return _parsePermissionStatus(raw);
    } catch (error, stackTrace) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.warning,
        component: 'MethodChannelAudioInputBackend',
        message: 'Failed to request microphone permission',
        error: error,
        stackTrace: stackTrace,
      );
      return MicrophonePermissionStatus.unknown;
    }
  }

  static MicrophonePermissionStatus _parsePermissionStatus(String? raw) =>
      switch (raw) {
        'granted' => MicrophonePermissionStatus.granted,
        'denied' => MicrophonePermissionStatus.denied,
        _ => MicrophonePermissionStatus.unknown,
      };

  @override
  Future<void> startRecording({
    required AudioCaptureConfig config,
    required AudioInputRoute route,
  }) async {
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.debug,
      component: 'MethodChannelAudioInputBackend',
      message: 'Starting native recording',
      fields: <String, Object?>{
        'route': route.name,
        'sampleRateHz': config.sampleRateHz,
        'enableAgc': config.enableAgc,
      },
    );
    await _methodChannel.invokeMethod<void>(
      'startRecording',
      <String, Object?>{
        'sampleRateHz': config.sampleRateHz,
        'channels': config.channels,
        'bitsPerSample': config.bitsPerSample,
        'enableAgc': config.enableAgc,
        'route': route.name,
      },
    );
  }

  @override
  Future<Int16List> stopRecording() async {
    final raw = await _methodChannel.invokeMethod<Uint8List>('stopRecording');
    if (raw == null || raw.isEmpty) {
      return Int16List(0);
    }
    return decodeLittleEndianPcm16(raw);
  }

  @override
  Future<void> abortRecording() async {
    await _methodChannel.invokeMethod<void>('abortRecording');
  }

  @override
  Future<List<AudioInputRoute>> getAvailableRoutes() async {
    final raw =
        await _methodChannel.invokeListMethod<String>('getAvailableRoutes');
    if (raw == null || raw.isEmpty) {
      return const <AudioInputRoute>[AudioInputRoute.builtInMic];
    }
    return parseRoutes(raw);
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
      _routeChanges ??= sharedRouteChanges(_routeChannel);

  @override
  Stream<AudioInterruptionEvent> get interruptions =>
      _interruptions ??= _interruptionChannel
          .receiveBroadcastStream()
          .expand<AudioInterruptionEvent>(
        (Object? raw) {
          final event = parseInterruption(raw);
          return event == null
              ? const <AudioInterruptionEvent>[]
              : <AudioInterruptionEvent>[event];
        },
      );

  @override
  Future<void> dispose() async {
    _routeChanges = null;
    _interruptions = null;
  }

  /// Decodes little-endian signed 16-bit PCM bytes into an [Int16List].
  static Int16List decodeLittleEndianPcm16(Uint8List bytes) {
    final evenLength = bytes.length & ~1;
    if (evenLength == 0) {
      return Int16List(0);
    }
    final data = ByteData.sublistView(bytes, 0, evenLength);
    final samples = Int16List(evenLength ~/ 2);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = data.getInt16(i * 2, Endian.little);
    }
    return samples;
  }

  /// Maps platform string route identifiers to [AudioInputRoute] values.
  static List<AudioInputRoute> parseRoutes(Iterable<String> rawRoutes) {
    final result = <AudioInputRoute>[];
    for (final raw in rawRoutes) {
      final parsed = switch (raw) {
        'bluetoothLeHeadset' ||
        'bluetooth_le_headset' =>
          AudioInputRoute.bluetoothLeHeadset,
        'bluetoothHeadset' ||
        'bluetooth_headset' =>
          AudioInputRoute.bluetoothHeadset,
        'wiredHeadset' || 'wired_headset' => AudioInputRoute.wiredHeadset,
        'builtInMic' || 'built_in_mic' => AudioInputRoute.builtInMic,
        _ => null,
      };
      if (parsed != null && !result.contains(parsed)) {
        result.add(parsed);
      }
    }
    if (result.isEmpty) {
      result.add(AudioInputRoute.builtInMic);
    }
    return result;
  }

  /// Parses an OS interruption payload emitted on [defaultInterruptionChannelName].
  static AudioInterruptionEvent? parseInterruption(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final rawReason = raw['reason'];
    final reason = switch (rawReason) {
      'audioFocusLoss' ||
      'audio_focus_loss' =>
        AudioInterruptionReason.audioFocusLoss,
      'audioFocusLossTransient' ||
      'audio_focus_loss_transient' =>
        AudioInterruptionReason.audioFocusLossTransient,
      'hardwareDisconnect' ||
      'hardware_disconnect' =>
        AudioInterruptionReason.hardwareDisconnect,
      'systemError' || 'system_error' => AudioInterruptionReason.systemError,
      _ => AudioInterruptionReason.systemError,
    };
    final message = raw['message'] is String ? raw['message'] as String : null;
    return AudioInterruptionEvent(reason: reason, message: message);
  }
}

final class _SharedRouteChannelHub {
  _SharedRouteChannelHub({
    required this.channel,
    required this.onEmpty,
  }) {
    _controller = StreamController<List<AudioInputRoute>>.broadcast(
      onListen: _start,
      onCancel: _stop,
    );
  }

  final EventChannel channel;
  final void Function() onEmpty;

  late final StreamController<List<AudioInputRoute>> _controller;
  StreamSubscription<Object?>? _nativeSub;

  Stream<List<AudioInputRoute>> get stream => _controller.stream;

  void _start() {
    if (_nativeSub != null) {
      return;
    }
    _nativeSub = channel.receiveBroadcastStream().listen(
      (Object? raw) {
        if (raw is List<Object?>) {
          _controller.add(
            MethodChannelAudioInputBackend.parseRoutes(
              raw.whereType<String>(),
            ),
          );
        } else {
          _controller.add(
            const <AudioInputRoute>[AudioInputRoute.builtInMic],
          );
        }
      },
      onError: _controller.addError,
    );
  }

  void _stop() {
    final sub = _nativeSub;
    _nativeSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    onEmpty();
  }
}
