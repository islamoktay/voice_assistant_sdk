import 'package:meta/meta.dart';

/// An anonymized user correction tuple recorded after Glance-and-Tap review.
@immutable
class CorrectionDelta {
  /// Creates a correction delta record.
  const CorrectionDelta({
    required this.id,
    required this.module,
    required this.redactedTranscript,
    required this.predictedAction,
    required this.actualAction,
    required this.deltaType,
    required this.recordedAt,
  }) : assert(id != '', 'CorrectionDelta.id must be non-empty');

  /// Unique identifier for this delta record, used for idempotent sync and
  /// immediate deletion in [TelemetryStore.markSynced].
  final String id;

  /// Screen or module identifier where the interaction occurred.
  final String module;

  /// Transcript already passed through [PiiRedactor].
  final String redactedTranscript;

  /// Action payload predicted by the voice pipeline.
  final Map<String, Object?> predictedAction;

  /// Action payload confirmed by the user after any edits.
  final Map<String, Object?> actualAction;

  /// Categorization of the edit (e.g., `VALUE_CORRECTION`, `ACCEPTED`).
  final String deltaType;

  /// UTC timestamp of the recorded correction.
  final DateTime recordedAt;
}

/// Storage abstraction for encrypted offline correction deltas (e.g., SQLCipher).
abstract interface class TelemetryStore {
  /// Persists a single PII-redacted [delta].
  Future<void> recordDelta(CorrectionDelta delta);

  /// Returns unsynced deltas queued for the next ground-sync upload.
  Future<List<CorrectionDelta>> pendingDeltas();

  /// Deletes the deltas identified by [deltaIds] immediately after a confirmed
  /// ground-sync upload.
  Future<void> markSynced(List<String> deltaIds);

  /// Deletes expired unsynced deltas (e.g., past the 7-day TTL).
  Future<void> purgeExpired();
}

/// Default no-op [TelemetryStore] when offline telemetry is disabled.
class NoOpTelemetryStore implements TelemetryStore {
  /// Creates a no-op telemetry store.
  const NoOpTelemetryStore();

  @override
  Future<void> recordDelta(CorrectionDelta delta) async {}

  @override
  Future<List<CorrectionDelta>> pendingDeltas() async =>
      const <CorrectionDelta>[];

  @override
  Future<void> markSynced(List<String> deltaIds) async {}

  @override
  Future<void> purgeExpired() async {}
}
