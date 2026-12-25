import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Asynchronous event emitted by an [AudioInputAdapter] when capture stops or
/// is interrupted outside an explicit [AudioInputAdapter.stopCapture] call.
sealed class AudioCaptureEvent {
  /// Creates an audio capture event.
  const AudioCaptureEvent();
}

/// Emitted when OS audio-focus loss or a hardware interruption aborts capture.
@immutable
final class AudioCaptureInterrupted extends AudioCaptureEvent {
  /// Creates an [AudioCaptureInterrupted] event.
  const AudioCaptureInterrupted({this.message});

  /// Optional diagnostic detail describing the interruption cause.
  final String? message;
}

/// Emitted when capture hits its maximum utterance duration guardrail.
@immutable
final class AudioCaptureMaxDuration extends AudioCaptureEvent {
  /// Creates an [AudioCaptureMaxDuration] event.
  ///
  /// When [samples] is provided, the SDK feeds them directly into the pipeline;
  /// otherwise it invokes [AudioInputAdapter.stopCapture].
  const AudioCaptureMaxDuration({this.samples});

  /// Optional PCM samples captured up to the max-duration boundary.
  final Int16List? samples;
}

/// Adapter providing microphone push-to-talk audio capture for the SDK.
abstract interface class AudioInputAdapter {
  /// Starts capturing mono 16-bit PCM audio.
  Future<void> startCapture();

  /// Stops capturing and returns the recorded 16-bit PCM samples.
  Future<Int16List> stopCapture();

  /// Aborts any active capture session and discards buffered audio.
  Future<void> abortCapture();

  /// Optional broadcast stream of asynchronous interruption and max-duration
  /// auto-stop events.
  Stream<AudioCaptureEvent>? get captureEvents;

  /// Releases any underlying audio session or hardware resources.
  Future<void> dispose();
}
