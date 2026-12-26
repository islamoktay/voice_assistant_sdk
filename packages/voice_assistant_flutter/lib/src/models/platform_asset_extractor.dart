import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../audio/method_channel_audio_backend.dart';

/// Result returned after extracting a bundled Flutter asset natively to disk
/// in bounded memory chunks.
@immutable
final class PlatformAssetExtractionResult {
  /// Creates a [PlatformAssetExtractionResult].
  const PlatformAssetExtractionResult({
    required this.bytesWritten,
    required this.sha256,
  });

  /// Exact number of bytes written to the destination file.
  final int bytesWritten;

  /// Lowercase 64-character hex SHA-256 digest computed while streaming.
  final String sha256;
}

/// Extracts a bundled Flutter asset directly to [destPath] without loading the
/// entire artifact into Dart heap memory (preventing OOM/Jetsam on 378+ MB
/// GGUF weights).
typedef AssetFileExtractor = Future<PlatformAssetExtractionResult> Function({
  required String assetKey,
  required String destPath,
});

/// Default [AssetFileExtractor] delegating streaming file extraction to
/// `VoiceAssistantFlutterPlugin` over [MethodChannel].
class MethodChannelAssetExtractor {
  /// Creates a [MethodChannelAssetExtractor].
  const MethodChannelAssetExtractor({
    MethodChannel? methodChannel,
  }) : _methodChannel = methodChannel ??
            const MethodChannel(
              MethodChannelAudioInputBackend.defaultMethodChannelName,
            );

  final MethodChannel _methodChannel;

  /// Streams [assetKey] directly into [destPath] in 1 MiB native chunks and
  /// returns written byte count and SHA-256 digest.
  Future<PlatformAssetExtractionResult> call({
    required String assetKey,
    required String destPath,
  }) async {
    final raw = await _methodChannel.invokeMapMethod<String, Object?>(
      'extractFlutterAsset',
      <String, Object?>{
        'assetKey': assetKey,
        'destPath': destPath,
      },
    );
    if (raw == null) {
      throw StateError(
        'Native extractFlutterAsset returned null for "$assetKey".',
      );
    }
    final bytes = raw['bytesWritten'];
    final sha256 = raw['sha256'];
    if (bytes is! int || sha256 is! String) {
      throw FormatException(
        'Unexpected extractFlutterAsset response payload: $raw',
      );
    }
    return PlatformAssetExtractionResult(
      bytesWritten: bytes,
      sha256: sha256.toLowerCase(),
    );
  }
}
