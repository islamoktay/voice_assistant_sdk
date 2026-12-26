import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Immutable configuration governing hands-free wake-word detection and
/// post-wake command capture.
@immutable
class WakeWordConfig {
  /// Creates a [WakeWordConfig].
  WakeWordConfig({
    required List<String> wakePhrases,
    this.sensitivity = 0.75,
    this.cooldown = const Duration(seconds: 2),
    this.silenceStopTimeout = const Duration(milliseconds: 1200),
    this.maxCommandDuration = const Duration(seconds: 12),
    this.noSpeechTimeout = const Duration(seconds: 5),
    this.speechEnergyThreshold = 400.0,
    this.sampleRateHz = 16000,
  })  : assert(wakePhrases.isNotEmpty, 'wakePhrases must not be empty'),
        assert(
          sensitivity > 0.0 && sensitivity <= 1.0,
          'sensitivity must be in (0.0, 1.0]',
        ),
        assert(!cooldown.isNegative, 'cooldown must be non-negative'),
        assert(
          silenceStopTimeout > Duration.zero,
          'silenceStopTimeout must be positive',
        ),
        assert(
          maxCommandDuration > Duration.zero,
          'maxCommandDuration must be positive',
        ),
        assert(
          noSpeechTimeout > Duration.zero,
          'noSpeechTimeout must be positive',
        ),
        assert(
          speechEnergyThreshold >= 0.0,
          'speechEnergyThreshold must be non-negative',
        ),
        assert(sampleRateHz > 0, 'sampleRateHz must be positive'),
        wakePhrases = List<String>.unmodifiable(
          wakePhrases.map((String p) => p.trim()),
        ) {
    for (final phrase in this.wakePhrases) {
      if (phrase.isEmpty) {
        throw ArgumentError.value(
          wakePhrases,
          'wakePhrases',
          'Wake phrases must not be empty or whitespace-only.',
        );
      }
    }
  }

  /// Accepted wake phrases (e.g., `['hey assistant', 'merhaba kabin']`).
  final List<String> wakePhrases;

  /// Detection sensitivity in `(0.0, 1.0]`. Higher values accept looser fuzzy
  /// matches (more recall, potentially more false triggers).
  final double sensitivity;

  /// Minimum quiet period enforced after a detection to avoid double triggers.
  final Duration cooldown;

  /// Trailing silence duration after speech onset that ends two-step capture.
  final Duration silenceStopTimeout;

  /// Hard upper bound on a hands-free command utterance.
  final Duration maxCommandDuration;

  /// Maximum wait for speech onset after a wake-word detection before returning
  /// quietly to wake-word listening.
  final Duration noSpeechTimeout;

  /// RMS energy threshold (Int16 scale `0..32768`) separating active speech
  /// from silence.
  final double speechEnergyThreshold;

  /// Expected PCM sample rate in Hz (default `16000`).
  final int sampleRateHz;
}

/// Detection event returned by [WakeWordEngine.processFrame] when a wake phrase
/// is spotted.
@immutable
class WakeWordDetection {
  /// Creates a [WakeWordDetection].
  const WakeWordDetection({
    required this.wakePhrase,
    required this.confidence,
    required this.detectedAt,
    this.trailingTranscript,
  });

  /// Configured wake phrase that matched.
  final String wakePhrase;

  /// Normalized match confidence in `[0.0, 1.0]`.
  final double confidence;

  /// UTC timestamp when the wake phrase was detected.
  final DateTime detectedAt;

  /// Optional words spoken immediately after the wake phrase in the same
  /// utterance (one-shot trigger, e.g., `"open inventory"` from
  /// `"Hey App, open inventory"`).
  final String? trailingTranscript;
}

/// Pluggable offline wake-word / keyword-spotting engine contract.
///
/// The SDK ships with [SttWakeWordEngine] (reuses the loaded [SttEngine] with
/// zero extra model weights). Host apps may also plug in a dedicated low-power
/// KWS runtime (such as Sherpa-ONNX KWS or openWakeWord) by implementing this
/// interface.
abstract interface class WakeWordEngine {
  /// Whether the wake-word detector is initialized and ready for audio frames.
  bool get isLoaded;

  /// Configures the wake-word engine with [config] and optional [modelPath].
  Future<void> load(WakeWordConfig config, {String? modelPath});

  /// Inspects the next mono 16-bit PCM frame and returns a [WakeWordDetection]
  /// if a configured wake phrase is matched, or `null` otherwise.
  Future<WakeWordDetection?> processFrame(
    Int16List pcmFrame, {
    int sampleRateHz = 16000,
  });

  /// Clears any rolling audio or detector state without unloading the engine.
  void reset();

  /// Releases resources owned by this wake-word engine.
  Future<void> dispose();
}
