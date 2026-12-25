import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _FakeKeyProvider implements TelemetryKeyProvider {
  String key = 'test-sqlcipher-key-256bit';
  int callCount = 0;

  @override
  Future<String> getOrCreateKey() async {
    callCount++;
    return key;
  }
}

class _RecordedStatement {
  const _RecordedStatement(this.sql, this.arguments);

  final String sql;
  final List<Object?> arguments;
}

class _FakeEncryptedDatabase implements EncryptedTelemetryDatabase {
  final Map<String, Map<String, Object?>> rows =
      <String, Map<String, Object?>>{};
  final List<_RecordedStatement> executed = <_RecordedStatement>[];

  String? openedPath;
  String? openedKey;
  int openCount = 0;
  int closeCount = 0;
  bool isOpen = false;
  bool tableCreated = false;
  bool indexCreated = false;

  @override
  Future<void> open({
    required String databasePath,
    required String encryptionKey,
  }) async {
    openCount++;
    openedPath = databasePath;
    openedKey = encryptionKey;
    isOpen = true;
  }

  @override
  Future<void> execute(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    if (!isOpen) {
      throw StateError('Database is not open.');
    }
    final normalized = sql.trim().replaceAll(RegExp(r'\s+'), ' ');
    executed.add(
      _RecordedStatement(normalized, List<Object?>.unmodifiable(arguments)),
    );

    if (normalized.startsWith('CREATE TABLE IF NOT EXISTS')) {
      tableCreated = true;
      return;
    }
    if (normalized.startsWith('CREATE INDEX IF NOT EXISTS')) {
      indexCreated = true;
      return;
    }
    if (normalized.startsWith('INSERT OR REPLACE INTO')) {
      final id = arguments[0]! as String;
      rows[id] = <String, Object?>{
        'id': id,
        'module': arguments[1],
        'redacted_transcript': arguments[2],
        'predicted_action_json': arguments[3],
        'actual_action_json': arguments[4],
        'delta_type': arguments[5],
        'recorded_at_ms': arguments[6],
      };
      return;
    }
    if (normalized.contains('WHERE recorded_at_ms < ?')) {
      final cutoffMs = arguments.single! as int;
      rows.removeWhere(
        (String _, Map<String, Object?> row) =>
            (row['recorded_at_ms']! as int) < cutoffMs,
      );
      return;
    }
    if (normalized.contains('WHERE id IN (')) {
      final ids = arguments.cast<String>().toSet();
      rows.removeWhere((String id, Map<String, Object?> _) => ids.contains(id));
      return;
    }
    throw UnsupportedError('Unexpected SQL in fake database: $normalized');
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    if (!isOpen) {
      throw StateError('Database is not open.');
    }
    final list = rows.values
        .map((Map<String, Object?> row) => Map<String, Object?>.of(row))
        .toList();
    list.sort((Map<String, Object?> a, Map<String, Object?> b) {
      final timeCmp =
          (a['recorded_at_ms']! as int).compareTo(b['recorded_at_ms']! as int);
      if (timeCmp != 0) {
        return timeCmp;
      }
      return (a['id']! as String).compareTo(b['id']! as String);
    });
    return list;
  }

  @override
  Future<void> close() async {
    closeCount++;
    isOpen = false;
  }
}

class _TestPiiRedactor implements PiiRedactor {
  const _TestPiiRedactor();

  static final RegExp _pnrPattern = RegExp(r'\b[A-Z0-9]{6}\b');
  static final RegExp _nameWithSuffixPattern = RegExp(
    r"([A-ZÇĞİÖŞÜ][a-zçğıöşü]+(?:\s+[A-ZÇĞİÖŞÜ][a-zçğıöşü]+)+)(['’][a-zçğıöşü]+)?",
  );

  @override
  String redact(String transcript) {
    var out = transcript.replaceAll(_pnrPattern, '[REF_REDACTED]');
    out = out.replaceAllMapped(_nameWithSuffixPattern, (Match match) {
      final suffix = match.group(2) ?? '';
      return '[NAME_REDACTED]$suffix';
    });
    return out;
  }
}

void main() {
  group('SqlCipherTelemetryStore', () {
    late DateTime nowUtc;
    late _FakeKeyProvider keyProvider;
    late _FakeEncryptedDatabase database;
    late SqlCipherTelemetryStore store;

    setUp(() {
      nowUtc = DateTime.utc(2026, 12, 25, 12, 0, 0);
      keyProvider = _FakeKeyProvider();
      database = _FakeEncryptedDatabase();
      store = SqlCipherTelemetryStore(
        database: database,
        keyProvider: keyProvider,
        databasePath: '/mock/app/telemetry.db',
        piiRedactor: const _TestPiiRedactor(),
        clock: () => nowUtc,
      );
    });

    tearDown(() async {
      await store.close();
    });

    test('opens database once with key provider key and creates schema',
        () async {
      await Future.wait(<Future<void>>[
        store.initialize(),
        store.initialize(),
        store.purgeExpired(),
      ]);

      expect(keyProvider.callCount, equals(1));
      expect(database.openCount, equals(1));
      expect(database.openedPath, equals('/mock/app/telemetry.db'));
      expect(database.openedKey, equals('test-sqlcipher-key-256bit'));
      expect(database.tableCreated, isTrue);
      expect(database.indexCreated, isTrue);
    });

    test('fails closed when key provider returns an empty key and can retry',
        () async {
      keyProvider.key = '   ';

      await expectLater(store.initialize(), throwsStateError);
      expect(database.openCount, equals(0));

      keyProvider.key = 'recovered-secret-key';
      await store.initialize();
      expect(database.openCount, equals(1));
      expect(database.openedKey, equals('recovered-secret-key'));
    });

    test('enforces PII redaction before every database write', () async {
      await store.recordDelta(
        CorrectionDelta(
          id: 'delta-pii-1',
          module: 'orders',
          redactedTranscript: "Ahmet Yılmaz'a AB9XY2 kaydı için 2 kahve",
          predictedAction: const <String, Object?>{
            'tool': 'create_order',
            'items': <Object?>[
              <String, Object?>{'sku': 'COFFEE', 'qty': 1},
            ],
          },
          actualAction: const <String, Object?>{
            'tool': 'create_order',
            'items': <Object?>[
              <String, Object?>{'sku': 'COFFEE', 'qty': 2},
            ],
          },
          deltaType: 'VALUE_CORRECTION',
          recordedAt: nowUtc,
        ),
      );

      final insert = database.executed.singleWhere(
        (_RecordedStatement stmt) =>
            stmt.sql.startsWith('INSERT OR REPLACE INTO'),
      );
      final persistedTranscript = insert.arguments[2]! as String;
      expect(persistedTranscript, isNot(contains('Ahmet Yılmaz')));
      expect(persistedTranscript, isNot(contains('AB9XY2')));
      expect(persistedTranscript, contains("[NAME_REDACTED]'a"));
      expect(persistedTranscript, contains('[REF_REDACTED]'));

      final pending = await store.pendingDeltas();
      expect(pending, hasLength(1));
      expect(pending.single.id, equals('delta-pii-1'));
      expect(pending.single.redactedTranscript, equals(persistedTranscript));
      expect(pending.single.recordedAt, equals(nowUtc));
      expect(
        () => pending.single.actualAction['extra'] = true,
        throwsUnsupportedError,
      );
    });

    test('purges deltas older than 7-day TTL on purgeExpired and pendingDeltas',
        () async {
      final expiredTime =
          nowUtc.subtract(const Duration(days: 7, milliseconds: 1));
      final boundaryTime = nowUtc.subtract(const Duration(days: 7));
      final freshTime = nowUtc.subtract(const Duration(days: 2));

      await store.recordDelta(
        CorrectionDelta(
          id: 'delta-expired',
          module: 'stock',
          redactedTranscript: 'old entry',
          predictedAction: const <String, Object?>{'qty': 1},
          actualAction: const <String, Object?>{'qty': 2},
          deltaType: 'VALUE_CORRECTION',
          recordedAt: expiredTime,
        ),
      );
      await store.recordDelta(
        CorrectionDelta(
          id: 'delta-boundary',
          module: 'stock',
          redactedTranscript: 'exact 7d entry',
          predictedAction: const <String, Object?>{'qty': 1},
          actualAction: const <String, Object?>{'qty': 1},
          deltaType: 'ACCEPTED',
          recordedAt: boundaryTime,
        ),
      );
      await store.recordDelta(
        CorrectionDelta(
          id: 'delta-fresh',
          module: 'stock',
          redactedTranscript: 'fresh entry',
          predictedAction: const <String, Object?>{'qty': 3},
          actualAction: const <String, Object?>{'qty': 4},
          deltaType: 'VALUE_CORRECTION',
          recordedAt: freshTime,
        ),
      );

      final pending = await store.pendingDeltas();
      expect(
        pending.map((CorrectionDelta d) => d.id).toList(),
        equals(<String>['delta-boundary', 'delta-fresh']),
      );
      expect(database.rows.containsKey('delta-expired'), isFalse);

      // Advance clock by 1 minute so delta-boundary crosses past the 7-day TTL.
      nowUtc = nowUtc.add(const Duration(minutes: 1));
      await store.purgeExpired();
      expect(database.rows.keys.toList(), equals(<String>['delta-fresh']));
    });

    test('deletes synced rows immediately in markSynced and chunks large lists',
        () async {
      final total = 520;
      for (var i = 0; i < total; i++) {
        await store.recordDelta(
          CorrectionDelta(
            id: 'd-$i',
            module: 'orders',
            redactedTranscript: 'entry $i',
            predictedAction: const <String, Object?>{},
            actualAction: const <String, Object?>{},
            deltaType: 'ACCEPTED',
            recordedAt: nowUtc,
          ),
        );
      }

      // Empty and unknown id calls are safe no-ops.
      await store.markSynced(const <String>[]);
      await store.markSynced(const <String>['does-not-exist']);
      expect(database.rows, hasLength(total));

      final toSync = List<String>.generate(510, (int i) => 'd-$i');
      await store.markSynced(<String>[...toSync, 'd-0']);

      final deleteStatements = database.executed
          .where((_RecordedStatement s) => s.sql.contains('WHERE id IN ('))
          .toList();
      // First call was unknown id (1), then 500, then 10.
      expect(deleteStatements, hasLength(3));
      expect(deleteStatements[1].arguments, hasLength(500));
      expect(deleteStatements[2].arguments, hasLength(10));

      final remaining = await store.pendingDeltas();
      expect(remaining, hasLength(10));
      expect(remaining.first.id, equals('d-510'));
      expect(remaining.last.id, equals('d-519'));
    });

    test('rejects blank delta id and throws after close', () async {
      await expectLater(
        store.recordDelta(
          CorrectionDelta(
            id: '   ',
            module: 'orders',
            redactedTranscript: 'ok',
            predictedAction: const <String, Object?>{},
            actualAction: const <String, Object?>{},
            deltaType: 'ACCEPTED',
            recordedAt: nowUtc,
          ),
        ),
        throwsArgumentError,
      );

      await store.initialize();
      await store.close();
      expect(database.closeCount, equals(1));
      expect(database.isOpen, isFalse);
      await expectLater(store.pendingDeltas(), throwsStateError);
    });

    test('integrates cleanly with VoiceAssistantSdk.recordConfirmedDelta',
        () async {
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: '/virtual/stt.bin',
            llmModelPath: '/virtual/llm.gguf',
          ),
        ),
        actionRegistry: InMemoryActionRegistry(),
        telemetryStore: store,
        piiRedactor: const _TestPiiRedactor(),
        validateModelFiles: false,
      );
      addTearDown(sdk.dispose);

      await sdk.recordConfirmedDelta(
        module: 'orders',
        rawTranscript: "Ayşe Demir'e Z9K2LM için çay ekle",
        predictedAction: const <String, Object?>{'item': 'coffee'},
        actualAction: const <String, Object?>{'item': 'tea'},
        deltaType: 'VALUE_CORRECTION',
        recordedAt: nowUtc,
      );

      final pending = await store.pendingDeltas();
      expect(pending, hasLength(1));
      final delta = pending.single;
      expect(delta.redactedTranscript, isNot(contains('Ayşe Demir')));
      expect(delta.redactedTranscript, isNot(contains('Z9K2LM')));
      expect(delta.redactedTranscript, contains("[NAME_REDACTED]'e"));
      expect(delta.redactedTranscript, contains('[REF_REDACTED]'));

      await store.markSynced(<String>[delta.id]);
      expect(await store.pendingDeltas(), isEmpty);
    });
  });
}
