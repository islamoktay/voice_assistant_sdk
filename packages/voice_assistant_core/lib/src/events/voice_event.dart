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
}

/// Sealed event hierarchy emitted by [VoiceAssistantSdk.events].
sealed class VoiceEvent {
  /// Creates a voice event.
  const VoiceEvent();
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
