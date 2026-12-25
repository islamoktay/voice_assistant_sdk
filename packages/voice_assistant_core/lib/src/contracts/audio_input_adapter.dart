import 'dart:typed_data';

/// Adapter providing microphone push-to-talk audio capture for the SDK.
abstract interface class AudioInputAdapter {
  /// Starts capturing mono 16-bit PCM audio.
  Future<void> startCapture();

  /// Stops capturing and returns the recorded 16-bit PCM samples.
  Future<Int16List> stopCapture();

  /// Releases any underlying audio session or hardware resources.
  Future<void> dispose();
}
