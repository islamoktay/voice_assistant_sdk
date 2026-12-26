import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_sqlcipher/voice_assistant_sqlcipher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PlatformSqlCipherDatabase bridges open, execute, query, and close',
      () async {
    const channel = MethodChannel(PlatformSqlCipherDatabase.defaultChannelName);
    final calls = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call.method);
      if (call.method == 'query') {
        return <Map<Object?, Object?>>[
          <Object?, Object?>{'id': 'd1', 'value': 42},
        ];
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final db = PlatformSqlCipherDatabase();
    await expectLater(db.execute('SELECT 1'), throwsStateError);

    await db.open(databasePath: '/tmp/test.db', encryptionKey: 'secret');
    await db.execute('INSERT INTO t VALUES (?)', <Object?>['d1']);
    final rows = await db.query('SELECT id, value FROM t');
    expect(rows, <Map<String, Object?>>[
      <String, Object?>{'id': 'd1', 'value': 42},
    ]);

    await db.close();
    expect(calls, <String>['open', 'execute', 'query', 'close']);
  });
}
