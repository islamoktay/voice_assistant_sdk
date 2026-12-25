import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../config/voice_runtime_config.dart';

/// Output produced by an offline [SttEngine] transcription pass.
@immutable
class SttTranscription {
  /// Creates an [SttTranscription] result.
  const SttTranscription({
    required this.text,
    required this.duration,
    this.language,
    this.averageConfidence,
  }) : assert(
          averageConfidence == null ||
              (averageConfidence >= 0.0 && averageConfidence <= 1.0),
          'averageConfidence must be in [0.0, 1.0]',
        );

  /// Transcribed text in the spoken language.
  final String text;

  /// Optional detected or forced ISO 639-1 language code (e.g., `tr`, `en`).
  final String? language;

  /// Optional average token confidence score in `[0.0, 1.0]`.
  final double? averageConfidence;

  /// Measured inference duration.
  final Duration duration;
}

/// Offline speech-to-text engine interface.
///
/// Implementations must enforce transcription semantics only
/// (`task="transcribe"`) and never translate speech into another language.
abstract interface class SttEngine {
  /// Loads the STT model weights from [modelPath] using [config].
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  });

  /// Transcribes mono 16-bit [pcm] audio at [sampleRateHz] into text.
  ///
  /// Must always run in transcription mode (never translation). When
  /// [forcedLanguage] is provided (e.g., `tr` or `en`), implementations should
  /// constrain recognition to that language instead of auto-detecting.
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  });

  /// Releases any underlying native model resources.
  Future<void> dispose();
}
