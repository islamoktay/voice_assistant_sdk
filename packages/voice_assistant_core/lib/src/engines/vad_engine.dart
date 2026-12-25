import 'dart:typed_data';

/// Voice activity detection (VAD) engine used to trim leading/trailing silence
/// before invoking speech-to-text inference.
abstract interface class VadEngine {
  /// Loads the VAD model weights from [modelPath].
  Future<void> load(String modelPath);

  /// Trims silence from mono 16-bit [pcm] audio at [sampleRateHz].
  ///
  /// Returns an empty [Int16List] when no speech is detected.
  Future<Int16List> trimSilence(
    Int16List pcm, {
    int sampleRateHz = 16000,
  });

  /// Releases any underlying native model resources.
  Future<void> dispose();
}
