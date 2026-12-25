import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:meta/meta.dart';

/// Trigger that caused [RollbackWatchdog] to attempt an artifact revert.
enum RollbackReason {
  /// Loading the active model or adapter artifact failed.
  loadFailure,

  /// Rolling Voice Edit Rate exceeded [RollbackWatchdog.maxEditRate].
  editRateExceeded,
}

/// Callback invoked by [RollbackWatchdog] to revert [activePath] to
/// [lastKnownGoodPath].
///
/// Implementations should perform an atomic restore (e.g., POSIX `rename`) so
/// the active path is never left missing.
typedef RollbackAction = Future<void> Function(
  String activePath,
  String lastKnownGoodPath,
);

/// Event emitted when [RollbackWatchdog] attempts to revert to a
/// last-known-good artifact.
@immutable
class RollbackEvent {
  /// Creates a [RollbackEvent].
  const RollbackEvent({
    required this.reason,
    required this.activeArtifactPath,
    required this.occurredAt,
    required this.reverted,
    this.lastKnownGoodPath,
    this.observedEditRate,
    this.cause,
  });

  /// Reason the rollback was triggered.
  final RollbackReason reason;

  /// Active artifact path that triggered the rollback.
  final String activeArtifactPath;

  /// Last-known-good backup path targeted for restoration, if any.
  final String? lastKnownGoodPath;

  /// Observed rolling Voice Edit Rate when [reason] is
  /// [RollbackReason.editRateExceeded].
  final double? observedEditRate;

  /// Underlying error object for [RollbackReason.loadFailure] or revert I/O
  /// failures.
  final Object? cause;

  /// UTC timestamp when the rollback attempt occurred.
  final DateTime occurredAt;

  /// Whether the rollback action succeeded and restored the prior artifact.
  final bool reverted;
}

/// Monitors artifact health, rolling Voice Edit Rate, and the remote
/// kill-switch flag for safe offline model rollouts.
///
/// Automatically reverts to the last-known-good artifact when:
/// - A model or adapter load fails via [recordLoadFailure].
/// - The rolling Voice Edit Rate exceeds [maxEditRate] (default `0.15`, i.e.,
///   `15%`) after at least [minSamplesBeforeRollback] confirmed deltas.
///
/// Hosts own the lifecycle of [RollbackWatchdog] and should call [dispose] when
/// it is no longer needed.
class RollbackWatchdog {
  /// Creates a [RollbackWatchdog].
  RollbackWatchdog({
    this.maxEditRate = 0.15,
    this.rollingWindowSize = 20,
    this.minSamplesBeforeRollback = 5,
    bool killSwitchEnabled = false,
    String? activeArtifactPath,
    String? lastKnownGoodPath,
    RollbackAction? rollbackAction,
  })  : assert(
          maxEditRate >= 0.0 && maxEditRate <= 1.0,
          'maxEditRate must be between 0.0 and 1.0',
        ),
        assert(rollingWindowSize > 0, 'rollingWindowSize must be positive'),
        assert(
          minSamplesBeforeRollback > 0 &&
              minSamplesBeforeRollback <= rollingWindowSize,
          'minSamplesBeforeRollback must be in 1..rollingWindowSize',
        ),
        _killSwitchEnabled = killSwitchEnabled,
        _activeArtifactPath = activeArtifactPath,
        _lastKnownGoodPath = lastKnownGoodPath,
        _rollbackAction = rollbackAction ?? _defaultAtomicRenameRollback;

  /// Canonical `deltaType` recorded when the user accepts a draft without edits.
  static const String acceptedDeltaType = 'ACCEPTED';

  /// Rolling Voice Edit Rate threshold above which automatic rollback triggers
  /// (defaults to `0.15`, i.e., `15%`).
  final double maxEditRate;

  /// Maximum number of recent confirmed deltas retained in the rolling window.
  final int rollingWindowSize;

  /// Minimum number of samples required before edit-rate rollback can trigger.
  final int minSamplesBeforeRollback;

  final RollbackAction _rollbackAction;
  final Queue<bool> _recentOutcomes = Queue<bool>();
  final StreamController<RollbackEvent> _rollbackController =
      StreamController<RollbackEvent>.broadcast();

  bool _killSwitchEnabled;
  String? _activeArtifactPath;
  String? _lastKnownGoodPath;
  bool _rollbackInFlight = false;
  bool _disposed = false;

  /// Broadcast stream of rollback attempts triggered by load failures or high
  /// rolling Voice Edit Rate.
  Stream<RollbackEvent> get onRollback => _rollbackController.stream;

  /// Whether the remote kill-switch is currently disabling voice mutations.
  bool get killSwitchEnabled => _killSwitchEnabled;

  /// Path to the currently active model or adapter artifact, if tracked.
  String? get activeArtifactPath => _activeArtifactPath;

  /// Path to the preserved last-known-good backup artifact, if available.
  String? get lastKnownGoodPath => _lastKnownGoodPath;

  /// Whether a last-known-good artifact is registered for rollback.
  bool get hasLastKnownGood =>
      _activeArtifactPath != null && _lastKnownGoodPath != null;

  /// Number of confirmed deltas currently in the rolling window.
  int get sampleCount => _recentOutcomes.length;

  /// Number of edited deltas currently in the rolling window.
  int get editedCount => _recentOutcomes.where((edited) => edited).length;

  /// Current rolling Voice Edit Rate in `[0.0, 1.0]` (`0.0` when empty).
  double get currentEditRate {
    if (_recentOutcomes.isEmpty) {
      return 0.0;
    }
    return editedCount / _recentOutcomes.length;
  }

  /// Updates the remote kill-switch flag disabling voice mutations gracefully.
  void setKillSwitch(bool enabled) {
    _killSwitchEnabled = enabled;
  }

  /// Records a successful OTA transition to [activePath] with its
  /// [lastKnownGoodPath] backup.
  ///
  /// When [resetWindow] is `true` (default), clears the rolling Voice Edit Rate
  /// history so prior-version edits do not count against the new artifact.
  void registerArtifactTransition({
    required String activePath,
    required String? lastKnownGoodPath,
    bool resetWindow = true,
  }) {
    _activeArtifactPath = activePath;
    _lastKnownGoodPath = lastKnownGoodPath;
    if (resetWindow) {
      _recentOutcomes.clear();
    }
  }

  /// Records a confirmed delta type into the rolling Voice Edit Rate window.
  ///
  /// Any [deltaType] other than `'ACCEPTED'` (case-insensitive) counts as a
  /// user edit.
  Future<RollbackEvent?> recordDeltaType(
    String deltaType, {
    DateTime? recordedAt,
  }) {
    final wasEdited = deltaType.trim().toUpperCase() != acceptedDeltaType;
    return recordOutcome(wasEdited: wasEdited, recordedAt: recordedAt);
  }

  /// Records a single confirmed interaction outcome into the rolling window and
  /// triggers automatic rollback if the rolling edit rate exceeds [maxEditRate]
  /// after [minSamplesBeforeRollback] samples.
  Future<RollbackEvent?> recordOutcome({
    required bool wasEdited,
    DateTime? recordedAt,
  }) async {
    if (_disposed) {
      return null;
    }

    _recentOutcomes.addLast(wasEdited);
    while (_recentOutcomes.length > rollingWindowSize) {
      _recentOutcomes.removeFirst();
    }

    if (_recentOutcomes.length < minSamplesBeforeRollback) {
      return null;
    }

    final observedRate = currentEditRate;
    if (observedRate <= maxEditRate) {
      return null;
    }

    return _performRollback(
      reason: RollbackReason.editRateExceeded,
      observedEditRate: observedRate,
      recordedAt: recordedAt,
    );
  }

  /// Triggers an immediate rollback to the last-known-good artifact following a
  /// runtime load failure.
  Future<RollbackEvent?> recordLoadFailure({
    Object? cause,
    DateTime? recordedAt,
  }) async {
    if (_disposed) {
      return null;
    }
    return _performRollback(
      reason: RollbackReason.loadFailure,
      cause: cause,
      recordedAt: recordedAt,
    );
  }

  /// Closes the [onRollback] event stream.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _rollbackController.close();
  }

  Future<RollbackEvent?> _performRollback({
    required RollbackReason reason,
    double? observedEditRate,
    Object? cause,
    DateTime? recordedAt,
  }) async {
    if (_rollbackInFlight) {
      return null;
    }

    final activePath = _activeArtifactPath;
    final backupPath = _lastKnownGoodPath;
    final timestamp = (recordedAt ?? DateTime.now()).toUtc();

    if (activePath == null || backupPath == null) {
      final event = RollbackEvent(
        reason: reason,
        activeArtifactPath: activePath ?? '',
        lastKnownGoodPath: backupPath,
        observedEditRate: observedEditRate,
        cause: cause,
        occurredAt: timestamp,
        reverted: false,
      );
      _emit(event);
      return event;
    }

    _rollbackInFlight = true;
    try {
      await _rollbackAction(activePath, backupPath);
      _lastKnownGoodPath = null;
      _recentOutcomes.clear();

      final event = RollbackEvent(
        reason: reason,
        activeArtifactPath: activePath,
        lastKnownGoodPath: backupPath,
        observedEditRate: observedEditRate,
        cause: cause,
        occurredAt: timestamp,
        reverted: true,
      );
      _emit(event);
      return event;
    } catch (error) {
      final event = RollbackEvent(
        reason: reason,
        activeArtifactPath: activePath,
        lastKnownGoodPath: backupPath,
        observedEditRate: observedEditRate,
        cause: error,
        occurredAt: timestamp,
        reverted: false,
      );
      _emit(event);
      return event;
    } finally {
      _rollbackInFlight = false;
    }
  }

  void _emit(RollbackEvent event) {
    if (!_rollbackController.isClosed) {
      _rollbackController.add(event);
    }
  }

  static Future<void> _defaultAtomicRenameRollback(
    String activePath,
    String lastKnownGoodPath,
  ) async {
    final backupFile = File(lastKnownGoodPath);
    if (!await backupFile.exists()) {
      throw FileSystemException(
        'Last-known-good artifact does not exist.',
        lastKnownGoodPath,
      );
    }
    await backupFile.rename(activePath);
  }
}
