import 'package:meta/meta.dart';

import '../contracts/entity_resolver.dart';

/// Lifecycle state of a [VoiceAssistantSdk] session.
enum VoiceSessionState {
  /// SDK has been constructed but [initialize] has not completed.
  uninitialized,

  /// Native runtimes/models are ready for push-to-talk capture.
  ready,

  /// Actively capturing user audio.
  listening,

  /// Running VAD, STT, routing, and/or constrained LLM decoding.
  processing,

  /// Recoverable or fatal error occurred.
  error,

  /// SDK has been permanently disposed and released its resources.
  disposed,
}

/// Reason why a voice utterance did not yield an actionable draft.
enum VoiceRejectionReason {
  /// Utterance falls outside the active screen and global action schemas.
  outOfDomain,

  /// Utterance could not be mapped unambiguously to a single action.
  ambiguous,

  /// STT output was empty, noisy, or below confidence threshold.
  unrecognized,

  /// Capture was aborted due to an OS audio-focus interruption.
  audioInterrupted,

  /// Captured buffer was shorter than [VoiceRuntimeConfig.minUtteranceDuration].
  utteranceTooShort,

  /// Microphone permission was denied by the user or OS.
  permissionDenied,
}

/// Sealed event hierarchy emitted by [VoiceAssistantSdk.events].
sealed class VoiceEvent {
  /// Creates a voice event.
  const VoiceEvent();
}

/// Per-stage latency measurements for an end-to-end voice pipeline pass.
@immutable
final class VoiceStageTimings {
  /// Creates a [VoiceStageTimings] snapshot.
  const VoiceStageTimings({
    required this.total,
    this.vad,
    this.stt,
    this.tier1,
    this.llm,
    this.entityResolution,
    this.validation,
  });

  /// Time spent in VAD silence trimming, when executed.
  final Duration? vad;

  /// Time spent in offline STT transcription, when executed.
  final Duration? stt;

  /// Time spent in deterministic Tier-1 intent routing, when executed.
  final Duration? tier1;

  /// Time spent in Tier-2 LLM generation (including lazy load if triggered).
  final Duration? llm;

  /// Time spent resolving catalog entity fields, when executed.
  final Duration? entityResolution;

  /// Time spent running the host `ActionValidator`, when executed.
  final Duration? validation;

  /// End-to-end elapsed latency for the pipeline pass.
  final Duration total;

  /// Returns a compact map of populated stage durations in milliseconds.
  Map<String, int> toMillisecondsMap() => <String, int>{
        if (vad != null) 'vadMs': vad!.inMilliseconds,
        if (stt != null) 'sttMs': stt!.inMilliseconds,
        if (tier1 != null) 'tier1Ms': tier1!.inMilliseconds,
        if (llm != null) 'llmMs': llm!.inMilliseconds,
        if (entityResolution != null)
          'entityMs': entityResolution!.inMilliseconds,
        if (validation != null) 'validationMs': validation!.inMilliseconds,
        'totalMs': total.inMilliseconds,
      };

  @override
  String toString() {
    final parts = <String>[
      if (vad != null) 'vad=${vad!.inMilliseconds}ms',
      if (stt != null) 'stt=${stt!.inMilliseconds}ms',
      if (tier1 != null) 'tier1=${tier1!.inMilliseconds}ms',
      if (llm != null) 'llm=${llm!.inMilliseconds}ms',
      if (entityResolution != null)
        'entity=${entityResolution!.inMilliseconds}ms',
      if (validation != null) 'validation=${validation!.inMilliseconds}ms',
      'total=${total.inMilliseconds}ms',
    ];
    return 'VoiceStageTimings(${parts.join(', ')})';
  }
}

/// A validated draft action ready for Glance-and-Tap user confirmation.
@immutable
final class VoiceActionDraft extends VoiceEvent {
  /// Creates a draft action event.
  const VoiceActionDraft({
    required this.tool,
    required this.args,
    required this.rawTranscript,
    required this.latency,
    this.warnings = const <String>[],
    this.stageTimings,
  });

  /// Canonical tool name from [ActionRegistry].
  final String tool;

  /// Validated, normalized argument payload.
  final Map<String, Object?> args;

  /// Raw STT transcript that produced this draft.
  final String rawTranscript;

  /// Measured end-to-end processing latency.
  final Duration latency;

  /// Optional non-fatal warnings emitted by the host validator (e.g., high
  /// quantity review flags).
  final List<String> warnings;

  /// Optional per-stage latency breakdown for diagnostics and budget tracking.
  final VoiceStageTimings? stageTimings;
}

/// Partial draft requiring user disambiguation via quick-pick chips.
@immutable
final class VoiceLowConfidence extends VoiceEvent {
  /// Creates a low-confidence event.
  const VoiceLowConfidence({
    required this.tool,
    required this.field,
    required this.partialArgs,
    required this.candidates,
    required this.rawTranscript,
  });

  /// Target tool name.
  final String tool;

  /// Argument field requiring disambiguation.
  final String field;

  /// Partially resolved argument map.
  final Map<String, Object?> partialArgs;

  /// Ranked entity candidates (typically top 3) to display.
  final List<EntityCandidate> candidates;

  /// Raw STT transcript that produced this partial draft.
  final String rawTranscript;
}

/// Utterance rejected or aborted; host UI should offer retry & quick-edit.
@immutable
final class VoiceRejected extends VoiceEvent {
  /// Creates a rejection event.
  const VoiceRejected({
    required this.reason,
    required this.rawTranscript,
    this.message,
  });

  /// Categorized rejection reason.
  final VoiceRejectionReason reason;

  /// Raw STT transcript (may be empty if capture aborted early).
  final String rawTranscript;

  /// Optional diagnostic message for UI or logging.
  final String? message;
}

/// Notification emitted whenever [VoiceAssistantSdk.state] changes.
@immutable
final class VoiceStateChanged extends VoiceEvent {
  /// Creates a state-change event.
  const VoiceStateChanged({required this.state});

  /// Updated session state.
  final VoiceSessionState state;
}
