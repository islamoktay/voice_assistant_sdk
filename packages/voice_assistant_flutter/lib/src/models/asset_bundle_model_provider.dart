import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'platform_asset_extractor.dart';

/// Describes a single model file bundled inside Flutter's `AssetBundle`.
@immutable
class AssetModelSpec {
  /// Creates an [AssetModelSpec].
  const AssetModelSpec({
    required this.assetKey,
    required this.fileName,
    this.expectedSha256,
    this.expectedSizeBytes,
  })  : assert(assetKey != '', 'assetKey must not be empty'),
        assert(fileName != '', 'fileName must not be empty'),
        assert(
          fileName != '.' && fileName != '..',
          'fileName must be a single file name',
        ),
        assert(
          expectedSizeBytes == null || expectedSizeBytes > 0,
          'expectedSizeBytes must be positive when provided',
        );

  /// Flutter asset key declared under `flutter.assets` in `pubspec.yaml`
  /// (e.g., `'assets/models/qwen3-0.6b-q4_k_m.gguf'`).
  final String assetKey;

  /// Single target filename written inside the versioned extraction directory
  /// (must not contain path separators or directory traversal).
  final String fileName;

  /// Optional expected lowercase/uppercase 64-character hex SHA-256 digest.
  final String? expectedSha256;

  /// Optional expected byte length verified after extraction and on fast-path
  /// cache checks.
  final int? expectedSizeBytes;
}

/// Describes a versioned set of model artifacts bundled inside Flutter assets
/// for self-contained, zero-MDM offline deployment.
@immutable
class AssetModelBundleSpec {
  /// Creates an [AssetModelBundleSpec].
  const AssetModelBundleSpec({
    required this.bundleVersion,
    required this.stt,
    required this.llm,
    this.vad,
    this.loraAdapter,
  })  : assert(bundleVersion != '', 'bundleVersion must not be empty'),
        assert(
          bundleVersion != '.' && bundleVersion != '..',
          'bundleVersion must be a safe directory segment',
        );

  /// Version identifier used to isolate extracted model directories and trigger
  /// clean upgrades (e.g., `'v1.0.0'`).
  final String bundleVersion;

  /// Required STT model specification (e.g., `ggml-base.bin`).
  final AssetModelSpec stt;

  /// Required LLM model specification (e.g., `qwen3-0.6b-q4_k_m.gguf`).
  final AssetModelSpec llm;

  /// Optional Silero VAD model specification.
  final AssetModelSpec? vad;

  /// Optional dynamic GGUF LoRA adapter specification.
  final AssetModelSpec? loraAdapter;
}

/// Progress snapshot emitted while extracting bundled model assets to local
/// filesystem storage on first launch or bundle version upgrade.
@immutable
class ModelProvisioningProgress {
  /// Creates a [ModelProvisioningProgress].
  const ModelProvisioningProgress({
    required this.artifactName,
    required this.completedFiles,
    required this.totalFiles,
    required this.bytesWritten,
    this.totalBytes,
  });

  /// Logical file name currently being extracted.
  final String artifactName;

  /// Number of model files fully extracted and verified so far.
  final int completedFiles;

  /// Total number of model files in the bundle.
  final int totalFiles;

  /// Bytes written so far for [artifactName].
  final int bytesWritten;

  /// Expected total byte count for [artifactName], when known.
  final int? totalBytes;
}

/// Optional callback that streams raw bytes for [assetKey] instead of loading
/// the entire asset into memory via [AssetBundle.load].
typedef AssetStreamLoader = FutureOr<Stream<List<int>>> Function(
  String assetKey,
);

/// Self-contained zero-MDM [ModelProvider] that extracts bundled Flutter assets
/// once into a versioned local filesystem directory and returns regular
/// [ModelBundlePaths] so stock `llama.cpp` / `whisper.cpp` / Silero VAD run
/// unmodified with zero custom C++ asset-loader forks.
///
/// Key guarantees:
/// - **Fast-path caching:** Subsequent launches verify `.provisioned.json` and
///   file sizes/checksums without re-copying assets.
/// - **Atomic writes & checksum checks:** Each artifact streams to `.tmp`,
///   computes streaming SHA-256 while writing, validates optional size/digest,
///   and atomically renames into place.
/// - **Version upgrades:** Changing [AssetModelBundleSpec.bundleVersion]
///   extracts into a fresh directory and optionally deletes older sibling
///   versions.
/// - **Concurrency safety:** Simultaneous [resolvePaths] calls share a single
///   in-flight extraction pass.
class AssetBundleModelProvider implements ModelProvider {
  /// Creates an [AssetBundleModelProvider].
  AssetBundleModelProvider({
    required this.spec,
    required this.targetDirectoryProvider,
    AssetBundle? assetBundle,
    this.streamLoader,
    this.fileExtractor,
    this.usePlatformStreamingExtractor = true,
    this.onProgress,
    this.cleanupOldVersions = true,
    this.subdirectoryName = 'voice_models',
    this.logger,
  })  : assert(subdirectoryName != '', 'subdirectoryName must not be empty'),
        _assetBundle = assetBundle;

  static const String _manifestFileName = '.provisioned.json';
  static const int _copyChunkSizeBytes = 1024 * 1024; // 1 MiB

  /// Versioned asset bundle descriptor.
  final AssetModelBundleSpec spec;

  /// Supplies the host app's writable root directory (for example,
  /// `getApplicationSupportDirectory` from `path_provider`).
  final Future<Directory> Function() targetDirectoryProvider;

  /// Optional streaming asset loader used instead of [AssetBundle.load].
  final AssetStreamLoader? streamLoader;

  /// Optional native zero-OOM file-to-file asset extractor (defaults to
  /// [MethodChannelAssetExtractor] on Android/iOS when
  /// [usePlatformStreamingExtractor] is `true`).
  final AssetFileExtractor? fileExtractor;

  /// Whether Android/iOS uses native 1 MiB chunked asset extraction instead of
  /// buffering the entire model inside the Dart heap via [AssetBundle.load].
  final bool usePlatformStreamingExtractor;

  /// Optional callback invoked during extraction with byte-level progress.
  final ValueChanged<ModelProvisioningProgress>? onProgress;

  /// Whether older sibling version directories are deleted after a successful
  /// extraction of [spec].
  final bool cleanupOldVersions;

  /// Subdirectory under [targetDirectoryProvider] storing extracted versions.
  final String subdirectoryName;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  final AssetBundle? _assetBundle;
  Future<ModelBundlePaths>? _inFlight;

  @override
  Future<ModelBundlePaths> resolvePaths() async {
    final existing = _inFlight;
    if (existing != null) {
      return existing;
    }

    final future = _resolveInternal();
    _inFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }
  }

  Future<ModelBundlePaths> _resolveInternal() async {
    _validateSafeSegment(spec.bundleVersion, label: 'bundleVersion');
    _validateSafeSegment(subdirectoryName, label: 'subdirectoryName');

    final items = _collectSpecs();
    for (final item in items) {
      _validateSafeSegment(item.fileName, label: 'fileName');
      final expectedDigest = item.expectedSha256;
      if (expectedDigest != null &&
          !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expectedDigest.trim())) {
        throw ArgumentError.value(
          expectedDigest,
          'expectedSha256',
          'Must be a 64-character hex SHA-256 digest for "${item.fileName}".',
        );
      }
    }

    final rootDir = await targetDirectoryProvider();
    final modelsRootDir = Directory(
      '${rootDir.path}${Platform.pathSeparator}$subdirectoryName',
    );
    final versionDir = Directory(
      '${modelsRootDir.path}${Platform.pathSeparator}${spec.bundleVersion}',
    );

    final cachedPaths = _tryLoadCachedPaths(versionDir, items);
    if (cachedPaths != null) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.debug,
        component: 'AssetBundleModelProvider',
        message: 'Using cached provisioned model bundle',
        fields: <String, Object?>{'version': spec.bundleVersion},
      );
      return cachedPaths;
    }

    await versionDir.create(recursive: true);

    final manifestFiles = <String, Map<String, Object?>>{};
    final totalFiles = items.length;
    for (var i = 0; i < totalFiles; i++) {
      final item = items[i];
      final destFile = File(
        '${versionDir.path}${Platform.pathSeparator}${item.fileName}',
      );
      final record = await _extractArtifact(
        item: item,
        destFile: destFile,
        completedFiles: i,
        totalFiles: totalFiles,
      );
      manifestFiles[item.fileName] = record;
    }

    final manifestFile = File(
      '${versionDir.path}${Platform.pathSeparator}$_manifestFileName',
    );
    final manifestTmp = File('${manifestFile.path}.tmp');
    final manifestJson = jsonEncode(<String, Object?>{
      'bundleVersion': spec.bundleVersion,
      'files': manifestFiles,
    });
    await manifestTmp.writeAsString(manifestJson, flush: true);
    await manifestTmp.rename(manifestFile.path);

    if (cleanupOldVersions) {
      await _removeOldVersionDirs(modelsRootDir, versionDir);
    }

    return _buildBundlePaths(versionDir);
  }

  List<AssetModelSpec> _collectSpecs() => <AssetModelSpec>[
        spec.stt,
        spec.llm,
        if (spec.vad != null) spec.vad!,
        if (spec.loraAdapter != null) spec.loraAdapter!,
      ];

  ModelBundlePaths? _tryLoadCachedPaths(
    Directory versionDir,
    List<AssetModelSpec> items,
  ) {
    final manifestFile = File(
      '${versionDir.path}${Platform.pathSeparator}$_manifestFileName',
    );
    if (!manifestFile.existsSync()) {
      return null;
    }

    final Map<String, Object?> decoded;
    try {
      final raw = jsonDecode(manifestFile.readAsStringSync());
      if (raw is! Map<String, Object?>) {
        return null;
      }
      decoded = raw;
    } catch (_) {
      return null;
    }

    if (decoded['bundleVersion'] != spec.bundleVersion) {
      return null;
    }

    final rawFiles = decoded['files'];
    if (rawFiles is! Map<String, Object?>) {
      return null;
    }

    for (final item in items) {
      final entry = rawFiles[item.fileName];
      if (entry is! Map<String, Object?>) {
        return null;
      }
      final recordedSize = entry['size'];
      final recordedSha = entry['sha256'];
      if (recordedSize is! int || recordedSize <= 0 || recordedSha is! String) {
        return null;
      }

      final file = File(
        '${versionDir.path}${Platform.pathSeparator}${item.fileName}',
      );
      if (!file.existsSync()) {
        return null;
      }
      final actualSize = file.lengthSync();
      if (actualSize <= 0 || actualSize != recordedSize) {
        return null;
      }
      if (item.expectedSizeBytes != null &&
          actualSize != item.expectedSizeBytes) {
        return null;
      }
      if (item.expectedSha256 != null &&
          recordedSha.toLowerCase() != item.expectedSha256!.toLowerCase()) {
        return null;
      }
    }

    return _buildBundlePaths(versionDir);
  }

  Future<Map<String, Object?>> _extractArtifact({
    required AssetModelSpec item,
    required File destFile,
    required int completedFiles,
    required int totalFiles,
  }) async {
    final tmpFile = File('${destFile.path}.tmp');
    if (tmpFile.existsSync()) {
      await tmpFile.delete();
    }

    final hasher = Sha256();
    var bytesWritten = 0;
    int? totalBytes = item.expectedSizeBytes;
    IOSink? sink;

    try {
      // Zero-OOM native streaming path on Android/iOS (or explicit fileExtractor).
      final explicitExtractor = fileExtractor;
      if (explicitExtractor == null &&
          _assetBundle != null &&
          usePlatformStreamingExtractor &&
          (Platform.isAndroid || Platform.isIOS)) {
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'AssetBundleModelProvider',
          message:
              'Custom assetBundle bypasses zero-OOM native streaming extraction',
          fields: <String, Object?>{'assetKey': item.assetKey},
        );
      }
      final useNativeDefault = explicitExtractor == null &&
          streamLoader == null &&
          _assetBundle == null &&
          usePlatformStreamingExtractor &&
          (Platform.isAndroid || Platform.isIOS);
      final activeExtractor = explicitExtractor ??
          (useNativeDefault ? const MethodChannelAssetExtractor().call : null);

      if (activeExtractor != null) {
        try {
          emitVoiceLog(
            logger,
            level: VoiceLogLevel.info,
            component: 'AssetBundleModelProvider',
            message: 'Extracting asset via streaming native extractor',
            fields: <String, Object?>{
              'assetKey': item.assetKey,
              'fileName': item.fileName,
            },
          );
          onProgress?.call(
            ModelProvisioningProgress(
              artifactName: item.fileName,
              completedFiles: completedFiles,
              totalFiles: totalFiles,
              bytesWritten: 0,
              totalBytes: totalBytes,
            ),
          );
          final result = await activeExtractor(
            assetKey: item.assetKey,
            destPath: tmpFile.path,
          );
          bytesWritten = result.bytesWritten;
          if (bytesWritten <= 0) {
            throw StateError(
              'Extracted asset "${item.assetKey}" (${item.fileName}) is empty.',
            );
          }
          if (item.expectedSizeBytes != null &&
              bytesWritten != item.expectedSizeBytes) {
            throw StateError(
              'Asset "${item.fileName}" size mismatch: expected '
              '${item.expectedSizeBytes} bytes, got $bytesWritten bytes.',
            );
          }
          final expectedSha = item.expectedSha256?.trim().toLowerCase();
          if (expectedSha != null &&
              result.sha256.toLowerCase() != expectedSha) {
            throw StateError(
              'Asset "${item.fileName}" SHA-256 mismatch: expected '
              '$expectedSha, got ${result.sha256}.',
            );
          }
          onProgress?.call(
            ModelProvisioningProgress(
              artifactName: item.fileName,
              completedFiles: completedFiles,
              totalFiles: totalFiles,
              bytesWritten: bytesWritten,
              totalBytes: totalBytes ?? bytesWritten,
            ),
          );
          await tmpFile.rename(destFile.path);
          return <String, Object?>{
            'size': bytesWritten,
            'sha256': result.sha256.toLowerCase(),
          };
        } on MissingPluginException {
          if (explicitExtractor != null) {
            rethrow;
          }
          emitVoiceLog(
            logger,
            level: VoiceLogLevel.debug,
            component: 'AssetBundleModelProvider',
            message:
                'Native asset extractor unavailable; falling back to AssetBundle',
            fields: <String, Object?>{'assetKey': item.assetKey},
          );
        }
      }

      sink = tmpFile.openWrite(mode: FileMode.writeOnly);

      final loader = streamLoader;
      if (loader != null) {
        final stream = await loader(item.assetKey);
        await for (final chunk in stream) {
          if (chunk.isEmpty) {
            continue;
          }
          sink.add(chunk);
          hasher.add(chunk);
          bytesWritten += chunk.length;
          onProgress?.call(
            ModelProvisioningProgress(
              artifactName: item.fileName,
              completedFiles: completedFiles,
              totalFiles: totalFiles,
              bytesWritten: bytesWritten,
              totalBytes: totalBytes,
            ),
          );
        }
      } else {
        final bundle = _assetBundle ?? rootBundle;
        final data = await bundle.load(item.assetKey);
        totalBytes ??= data.lengthInBytes;
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        for (var offset = 0;
            offset < bytes.length;
            offset += _copyChunkSizeBytes) {
          final end = (offset + _copyChunkSizeBytes < bytes.length)
              ? offset + _copyChunkSizeBytes
              : bytes.length;
          final chunk = Uint8List.sublistView(bytes, offset, end);
          sink.add(chunk);
          hasher.add(chunk);
          bytesWritten += chunk.length;
          onProgress?.call(
            ModelProvisioningProgress(
              artifactName: item.fileName,
              completedFiles: completedFiles,
              totalFiles: totalFiles,
              bytesWritten: bytesWritten,
              totalBytes: totalBytes,
            ),
          );
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (bytesWritten <= 0) {
        throw StateError(
          'Extracted asset "${item.assetKey}" (${item.fileName}) is empty.',
        );
      }
      if (item.expectedSizeBytes != null &&
          bytesWritten != item.expectedSizeBytes) {
        throw StateError(
          'Asset "${item.fileName}" size mismatch: expected '
          '${item.expectedSizeBytes} bytes, got $bytesWritten bytes.',
        );
      }

      final digest = hasher.close();
      final expectedSha = item.expectedSha256?.trim().toLowerCase();
      if (expectedSha != null && digest != expectedSha) {
        throw StateError(
          'Asset "${item.fileName}" SHA-256 mismatch: expected '
          '$expectedSha, got $digest.',
        );
      }

      await tmpFile.rename(destFile.path);
      return <String, Object?>{
        'size': bytesWritten,
        'sha256': digest,
      };
    } catch (_) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      if (tmpFile.existsSync()) {
        try {
          await tmpFile.delete();
        } catch (_) {
          // Best-effort cleanup.
        }
      }
      rethrow;
    }
  }

  Future<void> _removeOldVersionDirs(
    Directory modelsRootDir,
    Directory activeVersionDir,
  ) async {
    if (!modelsRootDir.existsSync()) {
      return;
    }
    try {
      await for (final entity in modelsRootDir.list(followLinks: false)) {
        if (entity is Directory && entity.path != activeVersionDir.path) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {
            // Ignore cleanup failures for locked/unrelated directories.
          }
        }
      }
    } catch (_) {
      // Best-effort old version cleanup.
    }
  }

  ModelBundlePaths _buildBundlePaths(Directory versionDir) => ModelBundlePaths(
        sttModelPath:
            '${versionDir.path}${Platform.pathSeparator}${spec.stt.fileName}',
        llmModelPath:
            '${versionDir.path}${Platform.pathSeparator}${spec.llm.fileName}',
        vadModelPath: spec.vad == null
            ? null
            : '${versionDir.path}${Platform.pathSeparator}${spec.vad!.fileName}',
        loraAdapterPath: spec.loraAdapter == null
            ? null
            : '${versionDir.path}${Platform.pathSeparator}${spec.loraAdapter!.fileName}',
      );

  static void _validateSafeSegment(String segment, {required String label}) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\\') ||
        segment.contains('..')) {
      throw ArgumentError.value(
        segment,
        label,
        'Must be a single safe path segment without separators or "..".',
      );
    }
  }
}
