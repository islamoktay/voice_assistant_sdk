import 'dart:async';
import 'dart:convert';

import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Supplies the encryption key protecting a [SqlCipherTelemetryStore] database.
///
/// Production implementations should retrieve or generate a random key backed
/// by platform hardware-protected storage (Android Keystore or iOS Keychain).
abstract interface class TelemetryKeyProvider {
  /// Returns an existing non-empty encryption key, or securely generates and
  /// persists a new key on first launch.
  Future<String> getOrCreateKey();
}

/// Minimal database adapter interface executed against an encrypted SQLite
/// engine (such as SQLCipher).
///
/// All queries executed by [SqlCipherTelemetryStore] use positional `?`
/// parameter bindings.
abstract interface class EncryptedTelemetryDatabase {
  /// Opens the database at [databasePath] unlocked with [encryptionKey].
  Future<void> open({
    required String databasePath,
    required String encryptionKey,
  });

  /// Executes a DDL or DML statement (e.g., `CREATE TABLE`, `INSERT`, `DELETE`).
  Future<void> execute(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]);

  /// Executes a `SELECT` statement and returns rows as column-name maps.
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]);

  /// Closes the underlying database connection and releases native handles.
  Future<void> close();
}

/// Offline [TelemetryStore] backed by an injectable encrypted SQLite database
/// ([EncryptedTelemetryDatabase]) and Keystore/Keychain key provider
/// ([TelemetryKeyProvider]).
///
/// Enforces privacy invariants by construction:
/// - Refuses to open the database if [keyProvider] returns an empty/blank key.
/// - Runs [piiRedactor] on [CorrectionDelta.redactedTranscript] prior to every
///   write (defense-in-depth alongside `VoiceAssistantSdk.recordConfirmedDelta`).
/// - Expires and deletes rows older than [retentionPeriod] (default: 7 days)
///   during initialization, [purgeExpired], and [pendingDeltas].
/// - Immediately deletes synced rows in [markSynced] using chunked deletes.
class SqlCipherTelemetryStore implements TelemetryStore {
  /// Creates a [SqlCipherTelemetryStore].
  ///
  /// The supplied [piiRedactor] should be idempotent because transcripts
  /// recorded via `VoiceAssistantSdk.recordConfirmedDelta` are redacted before
  /// reaching [recordDelta] as well.
  SqlCipherTelemetryStore({
    required this.database,
    required this.keyProvider,
    required this.databasePath,
    required this.piiRedactor,
    this.retentionPeriod = defaultRetentionPeriod,
    DateTime Function()? clock,
  })  : assert(databasePath != '', 'databasePath must be non-empty'),
        assert(
          retentionPeriod > Duration.zero,
          'retentionPeriod must be positive',
        ),
        _clock = clock ?? DateTime.now;

  /// Default time-to-live for unsynced offline correction deltas.
  static const Duration defaultRetentionPeriod = Duration(days: 7);

  /// SQL table storing encrypted correction delta rows.
  static const String tableName = 'voice_correction_deltas';

  static const int _deleteChunkSize = 500;

  /// Injected encrypted database adapter (e.g., SQLCipher bridge).
  final EncryptedTelemetryDatabase database;

  /// Injected Keystore/Keychain key provider supplying the DB encryption key.
  final TelemetryKeyProvider keyProvider;

  /// Local filesystem path for the encrypted telemetry SQLite file.
  final String databasePath;

  /// Mandatory transcript redactor invoked prior to every database write.
  final PiiRedactor piiRedactor;

  /// Maximum age before unsynced deltas are purged (default: 7 days).
  final Duration retentionPeriod;

  final DateTime Function() _clock;
  Future<void>? _openFuture;
  bool _isOpen = false;
  bool _isClosed = false;
  int _inFlightOps = 0;
  Completer<void>? _drainCompleter;

  Future<T> _runDbOp<T>(Future<T> Function() action) async {
    await _ensureOpen();
    if (_isClosed) {
      throw StateError('SqlCipherTelemetryStore has been closed.');
    }
    _inFlightOps++;
    try {
      return await action();
    } finally {
      _inFlightOps--;
      if (_inFlightOps == 0) {
        final drain = _drainCompleter;
        _drainCompleter = null;
        if (drain != null && !drain.isCompleted) {
          drain.complete();
        }
      }
    }
  }

  Object? _redactValue(Object? value) {
    if (value is String) {
      return piiRedactor.redact(value);
    }
    if (value is Map<Object?, Object?>) {
      return <String, Object?>{
        for (final entry in value.entries)
          '${entry.key}': _redactValue(entry.value),
      };
    }
    if (value is List<Object?>) {
      return value.map(_redactValue).toList(growable: false);
    }
    return value;
  }

  /// Opens the encrypted database, ensures schema/index creation, and purges
  /// any expired rows left from prior sessions.
  ///
  /// Calling [initialize] explicitly is optional; store methods invoke it
  /// lazily when needed.
  Future<void> initialize() => _ensureOpen();

  @override
  Future<void> recordDelta(CorrectionDelta delta) async {
    if (delta.id.trim().isEmpty) {
      throw ArgumentError.value(
        delta.id,
        'delta.id',
        'Must be a non-empty unique identifier.',
      );
    }

    await _runDbOp(() async {
      final redactedTranscript = piiRedactor.redact(delta.redactedTranscript);
      final predictedJson = jsonEncode(_redactValue(delta.predictedAction));
      final actualJson = jsonEncode(_redactValue(delta.actualAction));
      final recordedAtMs = delta.recordedAt.toUtc().millisecondsSinceEpoch;

      await database.execute(
        '''
INSERT OR REPLACE INTO $tableName (
  id,
  module,
  redacted_transcript,
  predicted_action_json,
  actual_action_json,
  delta_type,
  recorded_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?)
''',
        <Object?>[
          delta.id,
          delta.module,
          redactedTranscript,
          predictedJson,
          actualJson,
          delta.deltaType,
          recordedAtMs,
        ],
      );
    });
  }

  @override
  Future<List<CorrectionDelta>> pendingDeltas() async {
    return _runDbOp(() async {
      await _purgeExpiredInternal();

      final rows = await database.query(
        '''
SELECT
  id,
  module,
  redacted_transcript,
  predicted_action_json,
  actual_action_json,
  delta_type,
  recorded_at_ms
FROM $tableName
ORDER BY recorded_at_ms ASC, id ASC
''',
      );

      final deltas = rows.map(_rowToDelta).toList(growable: false);
      return List<CorrectionDelta>.unmodifiable(deltas);
    });
  }

  @override
  Future<void> markSynced(List<String> deltaIds) async {
    if (deltaIds.isEmpty) {
      return;
    }

    final uniqueIds = deltaIds
        .where((String id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (uniqueIds.isEmpty) {
      return;
    }

    await _runDbOp(() async {
      for (var start = 0; start < uniqueIds.length; start += _deleteChunkSize) {
        final end = (start + _deleteChunkSize < uniqueIds.length)
            ? start + _deleteChunkSize
            : uniqueIds.length;
        final chunk = uniqueIds.sublist(start, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        await database.execute(
          'DELETE FROM $tableName WHERE id IN ($placeholders)',
          chunk.cast<Object?>(),
        );
      }
    });
  }

  @override
  Future<void> purgeExpired() async {
    await _runDbOp(_purgeExpiredInternal);
  }

  /// Closes the underlying encrypted database connection after draining any
  /// in-flight operations.
  Future<void> close() async {
    if (_isClosed) {
      return;
    }
    _isClosed = true;
    final pendingOpen = _openFuture;
    _openFuture = null;
    if (pendingOpen != null) {
      try {
        await pendingOpen;
      } catch (_) {
        // Opening already failed; nothing to close.
      }
    }
    if (_inFlightOps > 0) {
      final drain = _drainCompleter ??= Completer<void>();
      await drain.future;
    }
    if (_isOpen) {
      _isOpen = false;
      await database.close();
    }
  }

  Future<void> _ensureOpen() {
    if (_isClosed) {
      throw StateError('SqlCipherTelemetryStore has been closed.');
    }
    final existing = _openFuture;
    if (existing != null) {
      return existing;
    }
    final future = _openAndMigrate();
    _openFuture = future;
    return future;
  }

  Future<void> _openAndMigrate() async {
    try {
      final key = await keyProvider.getOrCreateKey();
      if (_isClosed) {
        throw StateError('SqlCipherTelemetryStore has been closed.');
      }
      if (key.trim().isEmpty) {
        throw StateError(
          'TelemetryKeyProvider returned an empty encryption key.',
        );
      }

      await database.open(
        databasePath: databasePath,
        encryptionKey: key,
      );
      _isOpen = true;

      await database.execute(
        '''
CREATE TABLE IF NOT EXISTS $tableName (
  id TEXT PRIMARY KEY NOT NULL,
  module TEXT NOT NULL,
  redacted_transcript TEXT NOT NULL,
  predicted_action_json TEXT NOT NULL,
  actual_action_json TEXT NOT NULL,
  delta_type TEXT NOT NULL,
  recorded_at_ms INTEGER NOT NULL
)
''',
      );
      await database.execute(
        '''
CREATE INDEX IF NOT EXISTS idx_${tableName}_recorded_at
ON $tableName (recorded_at_ms)
''',
      );

      await _purgeExpiredInternal();
    } catch (_) {
      _openFuture = null;
      if (_isOpen) {
        _isOpen = false;
        try {
          await database.close();
        } catch (_) {
          // Best-effort cleanup after initialization error.
        }
      }
      rethrow;
    }
  }

  Future<void> _purgeExpiredInternal() async {
    final cutoffMs =
        _clock().toUtc().subtract(retentionPeriod).millisecondsSinceEpoch;
    await database.execute(
      'DELETE FROM $tableName WHERE recorded_at_ms < ?',
      <Object?>[cutoffMs],
    );
  }

  static CorrectionDelta _rowToDelta(Map<String, Object?> row) {
    final id = _requireString(row, 'id');
    final module = _requireString(row, 'module');
    final redactedTranscript = _requireString(row, 'redacted_transcript');
    final predictedJson = _requireString(row, 'predicted_action_json');
    final actualJson = _requireString(row, 'actual_action_json');
    final deltaType = _requireString(row, 'delta_type');
    final recordedAtMs = _requireInt(row, 'recorded_at_ms');

    return CorrectionDelta(
      id: id,
      module: module,
      redactedTranscript: redactedTranscript,
      predictedAction: _decodeActionMap(predictedJson, 'predicted_action_json'),
      actualAction: _decodeActionMap(actualJson, 'actual_action_json'),
      deltaType: deltaType,
      recordedAt: DateTime.fromMillisecondsSinceEpoch(
        recordedAtMs,
        isUtc: true,
      ),
    );
  }

  static String _requireString(Map<String, Object?> row, String column) {
    final value = row[column];
    if (value is String) {
      return value;
    }
    throw FormatException(
      'Expected String for column "$column", got ${value.runtimeType}.',
    );
  }

  static int _requireInt(Map<String, Object?> row, String column) {
    final value = row[column];
    if (value is int) {
      return value;
    }
    throw FormatException(
      'Expected int for column "$column", got ${value.runtimeType}.',
    );
  }

  static Map<String, Object?> _decodeActionMap(String rawJson, String column) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<Object?, Object?>) {
      throw FormatException(
        'Expected JSON object in column "$column", got ${decoded.runtimeType}.',
      );
    }
    return _deepFreezeMap(decoded);
  }

  static Map<String, Object?> _deepFreezeMap(Map<Object?, Object?> source) {
    final frozen = <String, Object?>{};
    for (final entry in source.entries) {
      frozen['${entry.key}'] = _deepFreezeValue(entry.value);
    }
    return Map<String, Object?>.unmodifiable(frozen);
  }

  static Object? _deepFreezeValue(Object? value) {
    if (value is Map<Object?, Object?>) {
      return _deepFreezeMap(value);
    }
    if (value is List<Object?>) {
      return List<Object?>.unmodifiable(value.map(_deepFreezeValue));
    }
    return value;
  }
}
