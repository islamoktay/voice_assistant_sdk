import 'package:meta/meta.dart';

/// Immutable runtime configuration for [VoiceAssistantSdk].
@immutable
class VoiceRuntimeConfig {
  /// Creates a runtime configuration for local STT and LLM execution.
  ///
  /// Callers should ensure [minUtteranceDuration] is strictly less than
  /// [maxUtteranceDuration].
  const VoiceRuntimeConfig({
    this.cpuThreads = 4,
    this.idleUnloadAfter = const Duration(minutes: 3),
    this.maxUtteranceDuration = const Duration(seconds: 15),
    this.minUtteranceDuration = const Duration(milliseconds: 300),
    this.maxContextTokens = 1024,
    this.disableThinkingMode = true,
  })  : assert(cpuThreads > 0, 'cpuThreads must be positive'),
        assert(maxContextTokens > 0, 'maxContextTokens must be positive');

  /// Number of CPU threads allocated to native inference (pin to performance
  /// cores on big.LITTLE SoCs such as Exynos 1380).
  final int cpuThreads;

  /// Idle duration before unloading the LLM weights from memory.
  final Duration idleUnloadAfter;

  /// Hard upper bound for a single push-to-talk recording session.
  final Duration maxUtteranceDuration;

  /// Minimum utterance length required before invoking STT.
  final Duration minUtteranceDuration;

  /// Maximum context window size (KV cache cap) for the local LLM.
  final int maxContextTokens;

  /// Disables hybrid thinking output (`<think>...</think>`) when compiling
  /// chat prompts for strict JSON GBNF decoding (required for Qwen3 models).
  final bool disableThinkingMode;
}
