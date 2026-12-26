import 'package:flutter/services.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

/// Concrete [EncryptedTelemetryDatabase] backed by native SQLCipher on Android
/// (`net.zetetic:sqlcipher-android`) and iOS (`SQLCipher` pod).
class PlatformSqlCipherDatabase implements EncryptedTelemetryDatabase {
  /// Creates a [PlatformSqlCipherDatabase].
  PlatformSqlCipherDatabase({
    MethodChannel? methodChannel,
    this.logger,
  }) : _methodChannel =
            methodChannel ?? const MethodChannel(defaultChannelName);

  /// Default platform channel name implemented by `VoiceAssistantSqlCipherPlugin`.
  static const String defaultChannelName = 'voice_assistant_sqlcipher/db';

  final MethodChannel _methodChannel;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  bool _isOpen = false;

  @override
  Future<void> open({
    required String databasePath,
    required String encryptionKey,
  }) async {
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.debug,
      component: 'PlatformSqlCipherDatabase',
      message: 'Opening encrypted SQLCipher database',
      fields: <String, Object?>{'path': databasePath},
    );
    await _methodChannel.invokeMethod<void>(
      'open',
      <String, Object?>{
        'path': databasePath,
        'key': encryptionKey,
      },
    );
    _isOpen = true;
  }

  @override
  Future<void> execute(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    _ensureOpen();
    await _methodChannel.invokeMethod<void>(
      'execute',
      <String, Object?>{
        'sql': sql,
        'arguments': arguments,
      },
    );
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?> arguments = const <Object?>[],
  ]) async {
    _ensureOpen();
    final rawRows = await _methodChannel.invokeListMethod<Object?>(
      'query',
      <String, Object?>{
        'sql': sql,
        'arguments': arguments,
      },
    );
    if (rawRows == null || rawRows.isEmpty) {
      return const <Map<String, Object?>>[];
    }
    final rows = <Map<String, Object?>>[];
    for (final rawRow in rawRows) {
      if (rawRow is Map<Object?, Object?>) {
        rows.add(<String, Object?>{
          for (final entry in rawRow.entries) '${entry.key}': entry.value,
        });
      }
    }
    return rows;
  }

  @override
  Future<void> close() async {
    if (!_isOpen) {
      return;
    }
    _isOpen = false;
    await _methodChannel.invokeMethod<void>('close');
  }

  void _ensureOpen() {
    if (!_isOpen) {
      throw StateError('PlatformSqlCipherDatabase is not open.');
    }
  }
}
