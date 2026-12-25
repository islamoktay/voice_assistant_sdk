import 'package:meta/meta.dart';

import '../config/voice_runtime_config.dart';
import '../contracts/model_provider.dart';

/// Request payload sent to an offline [LlmEngine] for constrained decoding.
@immutable
class LlmGenerationRequest {
  /// Creates an [LlmGenerationRequest].
  const LlmGenerationRequest({
    required this.prompt,
    this.grammarGbnf,
    this.maxTokens = 128,
    this.temperature = 0.0,
  })  : assert(maxTokens > 0, 'maxTokens must be positive'),
        assert(temperature >= 0.0, 'temperature must be non-negative');

  /// Fully formatted chat prompt text.
  final String prompt;

  /// Optional GBNF grammar constraining token generation.
  final String? grammarGbnf;

  /// Maximum number of tokens to generate.
  final int maxTokens;

  /// Sampling temperature (`0.0` for greedy deterministic decoding).
  final double temperature;
}

/// Output produced by an offline [LlmEngine] generation call.
@immutable
class LlmGenerationResult {
  /// Creates an [LlmGenerationResult].
  const LlmGenerationResult({
    required this.text,
    required this.duration,
    required this.tokensGenerated,
  }) : assert(tokensGenerated >= 0, 'tokensGenerated must be non-negative');

  /// Raw generated text output.
  final String text;

  /// Measured inference duration.
  final Duration duration;

  /// Number of tokens generated during decoding.
  final int tokensGenerated;
}

/// Offline large language model engine interface for local constrained JSON
/// tool-calling inference.
abstract interface class LlmEngine {
  /// Whether model weights and context are currently loaded in memory.
  bool get isLoaded;

  /// Loads model weights (and optional adapter) specified by [paths] using
  /// [config].
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config);

  /// Performs asynchronous page-cache pre-warming (e.g.,
  /// `madvise(MADV_WILLNEED)`) to reduce first-token latency on PTT press.
  Future<void> preWarm();

  /// Generates text for [request], honoring optional GBNF grammar constraints.
  Future<LlmGenerationResult> generate(LlmGenerationRequest request);

  /// Releases model weights and KV cache from memory while remaining
  /// reloadable via [load].
  Future<void> unload();

  /// Permanently releases all underlying native resources.
  Future<void> dispose();
}
