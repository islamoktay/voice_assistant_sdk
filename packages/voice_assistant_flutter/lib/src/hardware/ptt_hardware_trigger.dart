import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../voice_assistant_controller.dart';

/// Physical hardware source generating a push-to-talk trigger event.
enum PttTriggerSource {
  /// Dedicated physical Active Key (e.g., Samsung Galaxy Tab Active5).
  activeKey,

  /// Bluetooth headset or hands-free PTT button.
  bluetoothHeadset,

  /// Custom or vendor-specific external hardware button.
  custom,
}

/// Lifecycle transition for a hardware push-to-talk button.
enum PttHardwareEventType {
  /// Button pressed down (begins a hold).
  press,

  /// Button released (ends a hold).
  release,

  /// OS or hardware cancelled the active press (e.g., link drop, focus loss).
  cancel,
}

/// Normalized hardware push-to-talk event delivered by a platform source.
@immutable
final class PttHardwareEvent {
  /// Creates a [PttHardwareEvent].
  const PttHardwareEvent({
    required this.source,
    required this.type,
    this.isRepeat = false,
    this.keyCode,
    this.timestamp,
  });

  /// Physical device source that emitted this event.
  final PttTriggerSource source;

  /// Press, release, or cancel transition.
  final PttHardwareEventType type;

  /// Whether this event is an OS-generated key-repeat event (`repeatCount > 0`).
  final bool isRepeat;

  /// Optional platform key code for diagnostics (e.g., Android `KeyEvent`).
  final int? keyCode;

  /// Optional wall-clock or monotonic timestamp attached by the source.
  final DateTime? timestamp;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PttHardwareEvent &&
          other.source == source &&
          other.type == type &&
          other.isRepeat == isRepeat &&
          other.keyCode == keyCode &&
          other.timestamp == timestamp;

  @override
  int get hashCode => Object.hash(source, type, isRepeat, keyCode, timestamp);

  @override
  String toString() =>
      'PttHardwareEvent(source: $source, type: $type, isRepeat: $isRepeat, '
      'keyCode: $keyCode, timestamp: $timestamp)';
}

/// Injectable stream source emitting normalized [PttHardwareEvent]s.
abstract interface class PttHardwareEventSource {
  /// Stream of hardware PTT events from the underlying platform adapter.
  Stream<PttHardwareEvent> get events;

  /// Releases any resources owned by this event source.
  Future<void> dispose();
}

/// Opt-in [PttHardwareEventSource] backed by a Flutter [EventChannel].
///
/// Expected payload shape from native Android/iOS bridges is a `Map`:
/// ```dart
/// {
///   'source': 'active_key', // or 'bluetooth_headset', 'custom'
///   'type': 'press',        // or 'release', 'cancel'
///   'isRepeat': false,      // optional; also reads 'repeatCount' > 0
///   'keyCode': 1015,        // optional int
/// }
/// ```
///
/// Malformed or unrecognized payloads are silently ignored.
class EventChannelPttHardwareEventSource implements PttHardwareEventSource {
  /// Creates an [EventChannelPttHardwareEventSource] listening on [channelName].
  EventChannelPttHardwareEventSource({
    String channelName = defaultChannelName,
    EventChannel? channel,
  }) : _channel = channel ?? EventChannel(channelName);

  /// Default platform event channel name for hardware PTT triggers.
  static const String defaultChannelName =
      'voice_assistant_flutter/hardware_ptt';

  final EventChannel _channel;
  Stream<PttHardwareEvent>? _events;

  @override
  Stream<PttHardwareEvent> get events =>
      _events ??= _channel.receiveBroadcastStream().expand<PttHardwareEvent>(
        (Object? raw) {
          final parsed = parseEvent(raw);
          return parsed == null
              ? const <PttHardwareEvent>[]
              : <PttHardwareEvent>[parsed];
        },
      );

  /// Parses a raw [EventChannel] payload into a [PttHardwareEvent], returning
  /// `null` when the payload is missing required fields or uses unknown values.
  static PttHardwareEvent? parseEvent(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }

    final source = _parseSource(raw['source']);
    final type = _parseType(raw['type']);
    if (source == null || type == null) {
      return null;
    }

    final rawRepeat = raw['isRepeat'];
    final rawRepeatCount = raw['repeatCount'];
    final isRepeat = (rawRepeat is bool && rawRepeat) ||
        (rawRepeatCount is int && rawRepeatCount > 0);

    final rawKeyCode = raw['keyCode'];
    final keyCode = rawKeyCode is int ? rawKeyCode : null;

    final rawTimestampMs = raw['timestampMs'];
    final timestamp = rawTimestampMs is int
        ? DateTime.fromMillisecondsSinceEpoch(rawTimestampMs)
        : null;

    return PttHardwareEvent(
      source: source,
      type: type,
      isRepeat: isRepeat,
      keyCode: keyCode,
      timestamp: timestamp,
    );
  }

  static PttTriggerSource? _parseSource(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value) {
      'activeKey' || 'active_key' => PttTriggerSource.activeKey,
      'bluetoothHeadset' ||
      'bluetooth_headset' =>
        PttTriggerSource.bluetoothHeadset,
      'custom' => PttTriggerSource.custom,
      _ => null,
    };
  }

  static PttHardwareEventType? _parseType(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value) {
      'press' => PttHardwareEventType.press,
      'release' => PttHardwareEventType.release,
      'cancel' => PttHardwareEventType.cancel,
      _ => null,
    };
  }

  @override
  Future<void> dispose() async {
    _events = null;
  }
}

/// Callback invoked when asynchronous `startPtt` / `stopPtt` calls fail.
typedef PttTriggerErrorCallback = void Function(
  Object error,
  StackTrace stackTrace,
);

/// Opt-in adapter binding hardware PTT button events (Android Active Key on
/// Samsung Galaxy Tab Active5, Bluetooth headset PTT button, or custom keys)
/// to [VoiceAssistantController.startPtt] and [VoiceAssistantController.stopPtt].
///
/// Guarantees that repeated key-down events (both explicit OS `isRepeat` flags
/// and duplicate presses while a hold is already active) are debounced so
/// `startPtt()` fires strictly once per hold.
class PttHardwareTrigger {
  /// Creates a [PttHardwareTrigger] bound to [controller].
  ///
  /// The adapter is opt-in and does not subscribe to [source] until [attach] is
  /// called, unless [attachImmediately] is set to `true`.
  PttHardwareTrigger({
    required this.controller,
    this.source,
    this.ownsSource = false,
    Set<PttTriggerSource> enabledSources = defaultEnabledSources,
    this.onError,
    bool attachImmediately = false,
  }) : _enabledSources = Set<PttTriggerSource>.unmodifiable(enabledSources) {
    if (attachImmediately) {
      attach();
    }
  }

  /// Default set of hardware sources accepted by [PttHardwareTrigger].
  static const Set<PttTriggerSource> defaultEnabledSources = <PttTriggerSource>{
    PttTriggerSource.activeKey,
    PttTriggerSource.bluetoothHeadset,
    PttTriggerSource.custom,
  };

  /// Target controller whose PTT lifecycle is driven by hardware events.
  final VoiceAssistantController controller;

  /// Optional event stream source observed between [attach] and [detach].
  final PttHardwareEventSource? source;

  /// Whether [dispose] should also call [PttHardwareEventSource.dispose].
  final bool ownsSource;

  /// Optional error handler for failed async `startPtt` / `stopPtt` calls.
  final PttTriggerErrorCallback? onError;

  final Set<PttTriggerSource> _enabledSources;
  StreamSubscription<PttHardwareEvent>? _subscription;
  PttTriggerSource? _activeSource;
  bool _disposed = false;

  /// Hardware sources currently allowed to trigger PTT.
  Set<PttTriggerSource> get enabledSources => _enabledSources;

  /// Whether this trigger is actively subscribed to [source].
  bool get isAttached => _subscription != null;

  /// Whether a hardware button hold is currently active.
  bool get isPressed => _activeSource != null;

  /// Source owning the currently active hold, or `null` when idle.
  PttTriggerSource? get activeSource => _activeSource;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  /// Subscribes to [source] so incoming hardware events drive PTT.
  ///
  /// Safe to call multiple times; does nothing if already attached, disposed,
  /// or when no [source] was provided.
  void attach() {
    if (_disposed || _subscription != null) {
      return;
    }
    final eventSource = source;
    if (eventSource == null) {
      return;
    }
    _subscription = eventSource.events.listen(
      handleEvent,
      onError: _handleError,
    );
  }

  /// Unsubscribes from [source].
  ///
  /// When [stopActivePtt] is `true` (default) and a hold is currently active,
  /// ends the hold and calls [VoiceAssistantController.stopPtt] so the
  /// microphone cannot remain stuck open.
  Future<void> detach({bool stopActivePtt = true}) async {
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();

    if (stopActivePtt && _activeSource != null) {
      _activeSource = null;
      _dispatchStop();
    }
  }

  /// Processes a single normalized [PttHardwareEvent].
  ///
  /// Returns `true` when the event caused a state transition (`startPtt` or
  /// `stopPtt` was dispatched), and `false` when it was filtered, ignored, or
  /// debounced as a repeat.
  bool handleEvent(PttHardwareEvent event) {
    if (_disposed || !_enabledSources.contains(event.source)) {
      return false;
    }

    switch (event.type) {
      case PttHardwareEventType.press:
        if (event.isRepeat || _activeSource != null) {
          return false;
        }
        _activeSource = event.source;
        _dispatchStart();
        return true;

      case PttHardwareEventType.release:
        if (_activeSource != event.source) {
          return false;
        }
        _activeSource = null;
        _dispatchStop();
        return true;

      case PttHardwareEventType.cancel:
        if (_activeSource != event.source) {
          return false;
        }
        _activeSource = null;
        _dispatchAbort();
        return true;
    }
  }

  /// Adapts a Flutter [KeyEvent] into a [PttHardwareEvent] and routes it
  /// through [handleEvent].
  ///
  /// [KeyRepeatEvent] is automatically flagged with `isRepeat: true` and
  /// debounced.
  bool handleKeyEvent(
    KeyEvent event, {
    PttTriggerSource source = PttTriggerSource.activeKey,
  }) {
    final PttHardwareEvent normalized;
    if (event is KeyDownEvent) {
      normalized = PttHardwareEvent(
        source: source,
        type: PttHardwareEventType.press,
        keyCode: event.physicalKey.usbHidUsage,
      );
    } else if (event is KeyRepeatEvent) {
      normalized = PttHardwareEvent(
        source: source,
        type: PttHardwareEventType.press,
        isRepeat: true,
        keyCode: event.physicalKey.usbHidUsage,
      );
    } else if (event is KeyUpEvent) {
      normalized = PttHardwareEvent(
        source: source,
        type: PttHardwareEventType.release,
        keyCode: event.physicalKey.usbHidUsage,
      );
    } else {
      return false;
    }

    return handleEvent(normalized);
  }

  /// Detaches from [source], releases any active hold, and disposes [source]
  /// if [ownsSource] is `true`.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await detach();
    if (ownsSource) {
      await source?.dispose();
    }
  }

  void _dispatchStart() {
    final active = _activeSource;
    unawaited(
      controller.startPtt().catchError((Object error, StackTrace stackTrace) {
        if (_activeSource == active) {
          _activeSource = null;
        }
        _handleError(error, stackTrace);
      }),
    );
  }

  void _dispatchStop() {
    unawaited(controller.stopPtt().catchError(_handleError));
  }

  void _dispatchAbort() {
    unawaited(
      controller
          .abortListening(message: 'Hardware PTT hold was cancelled.')
          .catchError(_handleError),
    );
  }

  void _handleError(Object error, StackTrace stackTrace) {
    onError?.call(error, stackTrace);
  }
}
