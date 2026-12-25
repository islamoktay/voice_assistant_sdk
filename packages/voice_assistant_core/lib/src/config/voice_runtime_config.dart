import 'package:meta/meta.dart';

/// Immutable runtime configuration for [VoiceAssistantSdk].
@immutable
class VoiceRuntimeConfig {
  /// Creates a runtime configuration for local STT and LLM execution.
  ///
  /// Asserts that [cpuThreads] and [maxContextTokens] are positive,
  /// [minUtteranceDuration] is strictly less than [maxUtteranceDuration], and
  /// both [idleUnloadAfter] and [inferenceTimeout] are strictly positive.
  ///
  /// Note: This constructor is non-`const` because Dart does not allow
  /// [Duration] comparisons inside `const` constructor assertions. Use
  /// [defaults] when a compile-time constant default instance is required.
  VoiceRuntimeConfig({
    this.cpuThreads = 4,
    this.idleUnloadAfter = const Duration(minutes: 3),
    this.maxUtteranceDuration = const Duration(seconds: 15),
    this.minUtteranceDuration = const Duration(milliseconds: 300),
    this.inferenceTimeout = const Duration(seconds: 8),
    this.maxContextTokens = 1024,
    this.disableThinkingMode = true,
    this.forcedLanguage,
    this.sttInitialPrompt,
    this.useGpu = false,
  })  : assert(cpuThreads > 0, 'cpuThreads must be positive'),
        assert(maxContextTokens > 0, 'maxContextTokens must be positive'),
        assert(
          minUtteranceDuration < maxUtteranceDuration,
          'minUtteranceDuration must be strictly less than maxUtteranceDuration',
        ),
        assert(
          idleUnloadAfter > Duration.zero,
          'idleUnloadAfter must be positive',
        ),
        assert(
          inferenceTimeout > Duration.zero,
          'inferenceTimeout must be positive',
        );

  const VoiceRuntimeConfig._unchecked({
    required this.cpuThreads,
    required this.idleUnloadAfter,
    required this.maxUtteranceDuration,
    required this.minUtteranceDuration,
    required this.inferenceTimeout,
    required this.maxContextTokens,
    required this.disableThinkingMode,
    required this.forcedLanguage,
    required this.sttInitialPrompt,
    required this.useGpu,
  });

  /// Compile-time constant default runtime configuration.
  static const VoiceRuntimeConfig defaults = VoiceRuntimeConfig._unchecked(
    cpuThreads: 4,
    idleUnloadAfter: Duration(minutes: 3),
    maxUtteranceDuration: Duration(seconds: 15),
    minUtteranceDuration: Duration(milliseconds: 300),
    inferenceTimeout: Duration(seconds: 8),
    maxContextTokens: 1024,
    disableThinkingMode: true,
    forcedLanguage: null,
    sttInitialPrompt: null,
    useGpu: false,
  );

  /// Number of CPU threads allocated to native inference (pin to performance
  /// cores on big.LITTLE SoCs such as Exynos 1380).
  final int cpuThreads;

  /// Idle duration before unloading the LLM weights from memory.
  final Duration idleUnloadAfter;

  /// Hard upper bound for a single push-to-talk recording session.
  final Duration maxUtteranceDuration;

  /// Minimum utterance length required before invoking STT.
  final Duration minUtteranceDuration;

  /// Maximum duration allowed for an end-to-end inference pass before timing
  /// out and returning the SDK to the ready state.
  final Duration inferenceTimeout;

  /// Maximum context window size (KV cache cap) for the local LLM.
  final int maxContextTokens;

  /// Disables hybrid thinking output (`<think>...</think>`) when compiling
  /// chat prompts for strict JSON GBNF decoding (required for Qwen3 models).
  final bool disableThinkingMode;

  /// Optional ISO 639-1 language code (e.g., `tr`, `en`) forwarded to STT to
  /// constrain transcription instead of auto-detecting.
  final String? forcedLanguage;

  /// Optional domain prompt hint for STT to bias recognition toward expected
  /// vocabulary. `null` disables the hint.
  final String? sttInitialPrompt;

  /// Enables GPU offloading in native inference runtimes when supported.
  /// Defaults to `false` (CPU-only safe default).
  final bool useGpu;
}
