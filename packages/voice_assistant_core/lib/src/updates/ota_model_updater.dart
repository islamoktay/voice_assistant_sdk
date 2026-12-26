import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../logging/voice_logger.dart';

/// Pure-Dart streaming SHA-256 implementation (FIPS 180-4).
///
/// Supports incremental hashing via [add] / [close] so large model artifacts
/// (hundreds of MB) can be verified with constant memory overhead.
class Sha256 {
  /// Creates an incremental SHA-256 hasher.
  Sha256();

  static const int _blockSizeBytes = 64;

  static const List<int> _initialHash = <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];

  static const List<int> _roundConstants = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final Uint32List _hash = Uint32List.fromList(_initialHash);
  final Uint8List _block = Uint8List(_blockSizeBytes);
  final Uint32List _schedule = Uint32List(64);
  int _blockOffset = 0;
  int _totalBytes = 0;
  bool _closed = false;

  /// Computes the lowercase hex SHA-256 digest of [bytes].
  static String digestBytes(List<int> bytes) {
    final hasher = Sha256()..add(bytes);
    return hasher.close();
  }

  /// Computes the lowercase hex SHA-256 digest of UTF-8 encoded [input].
  static String digestString(String input) => digestBytes(utf8.encode(input));

  /// Streams [file] and returns its lowercase hex SHA-256 digest.
  static Future<String> digestFile(File file) async {
    final hasher = Sha256();
    await for (final chunk in file.openRead()) {
      hasher.add(chunk);
    }
    return hasher.close();
  }

  /// Feeds [chunk] into the running digest calculation.
  void add(List<int> chunk) {
    if (_closed) {
      throw StateError(
          'Cannot add bytes after Sha256.close() has been called.');
    }
    var index = 0;
    final length = chunk.length;
    _totalBytes += length;

    while (index < length) {
      final remainingBlock = _blockSizeBytes - _blockOffset;
      final remainingInput = length - index;
      final toCopy = math.min(remainingBlock, remainingInput);

      for (var i = 0; i < toCopy; i++) {
        _block[_blockOffset + i] = chunk[index + i] & 0xFF;
      }
      _blockOffset += toCopy;
      index += toCopy;

      if (_blockOffset == _blockSizeBytes) {
        _processBlock();
        _blockOffset = 0;
      }
    }
  }

  /// Finalizes padding and returns the lowercase 64-character hex digest.
  String close() {
    if (_closed) {
      throw StateError('Sha256.close() has already been called.');
    }
    _closed = true;

    final totalBits = _totalBytes * 8;
    _block[_blockOffset++] = 0x80;

    if (_blockOffset > 56) {
      while (_blockOffset < _blockSizeBytes) {
        _block[_blockOffset++] = 0;
      }
      _processBlock();
      _blockOffset = 0;
    }

    while (_blockOffset < 56) {
      _block[_blockOffset++] = 0;
    }

    final highBits = totalBits ~/ 0x100000000;
    final lowBits = totalBits & 0xFFFFFFFF;
    _writeUint32BigEndian(56, highBits);
    _writeUint32BigEndian(60, lowBits);
    _processBlock();

    final buffer = StringBuffer();
    for (final word in _hash) {
      buffer.write(word.toRadixString(16).padLeft(8, '0'));
    }
    return buffer.toString();
  }

  void _writeUint32BigEndian(int offset, int value) {
    _block[offset] = (value >>> 24) & 0xFF;
    _block[offset + 1] = (value >>> 16) & 0xFF;
    _block[offset + 2] = (value >>> 8) & 0xFF;
    _block[offset + 3] = value & 0xFF;
  }

  void _processBlock() {
    for (var i = 0; i < 16; i++) {
      final offset = i * 4;
      _schedule[i] = ((_block[offset] << 24) |
              (_block[offset + 1] << 16) |
              (_block[offset + 2] << 8) |
              _block[offset + 3]) &
          0xFFFFFFFF;
    }

    for (var i = 16; i < 64; i++) {
      final w15 = _schedule[i - 15];
      final w2 = _schedule[i - 2];
      final s0 = _rotr(w15, 7) ^ _rotr(w15, 18) ^ (w15 >>> 3);
      final s1 = _rotr(w2, 17) ^ _rotr(w2, 19) ^ (w2 >>> 10);
      _schedule[i] =
          (_schedule[i - 16] + s0 + _schedule[i - 7] + s1) & 0xFFFFFFFF;
    }

    var a = _hash[0];
    var b = _hash[1];
    var c = _hash[2];
    var d = _hash[3];
    var e = _hash[4];
    var f = _hash[5];
    var g = _hash[6];
    var h = _hash[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
      final temp1 =
          (h + s1 + ch + _roundConstants[i] + _schedule[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }

    _hash[0] = (_hash[0] + a) & 0xFFFFFFFF;
    _hash[1] = (_hash[1] + b) & 0xFFFFFFFF;
    _hash[2] = (_hash[2] + c) & 0xFFFFFFFF;
    _hash[3] = (_hash[3] + d) & 0xFFFFFFFF;
    _hash[4] = (_hash[4] + e) & 0xFFFFFFFF;
    _hash[5] = (_hash[5] + f) & 0xFFFFFFFF;
    _hash[6] = (_hash[6] + g) & 0xFFFFFFFF;
    _hash[7] = (_hash[7] + h) & 0xFFFFFFFF;
  }

  static int _rotr(int value, int bits) =>
      ((value >>> bits) | (value << (32 - bits))) & 0xFFFFFFFF;
}

/// Supported OTA model artifact formats.
///
/// Binary diffs (`bsdiff`) against offline-merged quantized GGUF weights are
/// intentionally unsupported; ship either dynamic LoRA adapters or quarterly
/// full-weight refreshes.
enum OtaArtifactKind {
  /// Small dynamic GGUF LoRA adapter layered onto a matching base model.
  loraAdapter,

  /// Complete quantized model weight refresh (e.g., Qwen3 0.6B `Q4_K_M`).
  fullModel,
}

/// Metadata describing an over-the-air model or LoRA adapter update.
@immutable
class OtaUpdateManifest {
  /// Creates an [OtaUpdateManifest].
  const OtaUpdateManifest({
    required this.version,
    required this.sha256,
    required this.baseModelVersion,
    required this.kind,
    required this.targetFileName,
    this.signature,
  });

  /// Semantic or release version identifier for the incoming artifact.
  final String version;

  /// Expected SHA-256 hex digest (case-insensitive, 64 hex characters).
  final String sha256;

  /// Required `base_model_version` compatibility tag for safe installation.
  final String baseModelVersion;

  /// Kind of artifact being installed.
  final OtaArtifactKind kind;

  /// Single filename (no directory traversal) inside the install directory.
  final String targetFileName;

  /// Optional detached cryptographic signature (e.g., base64/hex Ed25519)
  /// verified by [OtaModelUpdater.signatureVerifier] before swapping.
  final String? signature;
}

/// Optional cryptographic manifest signature verifier (e.g., Ed25519) invoked
/// by [OtaModelUpdater] after computing the staged artifact's SHA-256 digest.
typedef OtaSignatureVerifier = FutureOr<bool> Function({
  required OtaUpdateManifest manifest,
  required String computedSha256,
  required String signature,
});

/// Outcome classification for [OtaModelUpdater.applyUpdate].
enum OtaUpdateStatus {
  /// Artifact passed all checks and was atomically swapped into place.
  applied,

  /// Manifest fields were invalid or referenced an unsupported patch format.
  invalidManifest,

  /// Incoming artifact's `base_model_version` did not match the installed base.
  versionMismatch,

  /// Source artifact did not exist or was empty (0 bytes).
  sourceMissing,

  /// Computed SHA-256 digest did not match the manifest checksum.
  checksumMismatch,

  /// Cryptographic manifest signature was missing or failed verification.
  signatureInvalid,

  /// Staging, backup, or atomic POSIX `rename` failed due to an I/O error.
  ioError,
}

/// Immutable result returned by [OtaModelUpdater.applyUpdate].
@immutable
class OtaUpdateResult {
  /// Creates a successful [OtaUpdateResult].
  const OtaUpdateResult.success({
    required this.activePath,
    required this.computedSha256,
    required this.manifest,
    this.backupPath,
  })  : status = OtaUpdateStatus.applied,
        message = null;

  /// Creates a failed [OtaUpdateResult].
  const OtaUpdateResult.failure({
    required this.status,
    required this.message,
    this.manifest,
    this.computedSha256,
  })  : activePath = null,
        backupPath = null;

  /// Status describing whether the swap succeeded or why it was rejected.
  final OtaUpdateStatus status;

  /// Active destination path when [status] is [OtaUpdateStatus.applied].
  final String? activePath;

  /// Preserved last-known-good backup path when a prior artifact existed.
  final String? backupPath;

  /// Lowercase hex SHA-256 computed while staging the source file.
  final String? computedSha256;

  /// Manifest associated with this update attempt.
  final OtaUpdateManifest? manifest;

  /// Diagnostic description when [isSuccess] is `false`.
  final String? message;

  /// Whether the update was verified and atomically swapped into place.
  bool get isSuccess => status == OtaUpdateStatus.applied;
}

/// Safe offline-first OTA updater for LoRA adapters and full-weight refreshes.
///
/// Enforces:
/// 1. `base_model_version` compatibility tag matching.
/// 2. Manifest validation (rejects path traversal and `bsdiff` patches).
/// 3. Streaming SHA-256 checksum verification while staging to a temp file on
///    the same filesystem (preventing TOCTOU tampering and cross-device links).
/// 4. Backup of the prior active artifact followed by atomic POSIX `rename`.
class OtaModelUpdater {
  /// Creates an [OtaModelUpdater] targeting [installDir].
  ///
  /// When [stagingDir] is omitted, temporary files are created inside
  /// [installDir] so POSIX `rename(2)` remains atomic on the same filesystem.
  OtaModelUpdater({
    required this.installDir,
    required this.installedBaseModelVersion,
    Directory? stagingDir,
    this.backupSuffix = '.bak',
    this.signatureVerifier,
    this.requireSignature = false,
    this.logger,
  })  : stagingDir = stagingDir ?? installDir,
        assert(
          installedBaseModelVersion != '',
          'installedBaseModelVersion must be non-empty',
        ),
        assert(backupSuffix != '', 'backupSuffix must be non-empty'),
        assert(
          !requireSignature || signatureVerifier != null,
          'signatureVerifier must be provided when requireSignature is true',
        );

  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static final math.Random _random = math.Random.secure();
  static int _sequence = 0;

  /// Directory containing active model and adapter artifacts.
  final Directory installDir;

  /// Compatibility tag of the currently installed base model.
  final String installedBaseModelVersion;

  /// Directory used for staging temporary files prior to atomic swap.
  final Directory stagingDir;

  /// Suffix appended to the active file path when keeping the last-known-good
  /// backup (defaults to `.bak`).
  final String backupSuffix;

  /// Optional cryptographic signature verifier invoked before swapping.
  final OtaSignatureVerifier? signatureVerifier;

  /// When `true`, rejects any manifest lacking a valid verified signature.
  final bool requireSignature;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  /// Returns the active destination [File] for [targetFileName].
  File activeFileFor(String targetFileName) =>
      File(_joinPath(installDir.path, targetFileName));

  /// Returns the backup [File] path for [targetFileName].
  File backupFileFor(String targetFileName) =>
      File('${activeFileFor(targetFileName).path}$backupSuffix');

  /// Verifies [sourceFile] against [manifest], stages it to a temporary file,
  /// preserves the previous active file as a backup, and atomically swaps the
  /// staged file into place via POSIX `rename`.
  Future<OtaUpdateResult> applyUpdate({
    required File sourceFile,
    required OtaUpdateManifest manifest,
  }) async {
    final manifestError = _validateManifest(manifest);
    if (manifestError != null) {
      return OtaUpdateResult.failure(
        status: OtaUpdateStatus.invalidManifest,
        manifest: manifest,
        message: manifestError,
      );
    }

    if (manifest.baseModelVersion != installedBaseModelVersion) {
      return OtaUpdateResult.failure(
        status: OtaUpdateStatus.versionMismatch,
        manifest: manifest,
        message: 'Incompatible base_model_version: expected '
            '"$installedBaseModelVersion", got "${manifest.baseModelVersion}".',
      );
    }

    if (!await sourceFile.exists()) {
      return OtaUpdateResult.failure(
        status: OtaUpdateStatus.sourceMissing,
        manifest: manifest,
        message: 'Source update file does not exist: ${sourceFile.path}',
      );
    }

    final sourceLength = await sourceFile.length();
    if (sourceLength <= 0) {
      return OtaUpdateResult.failure(
        status: OtaUpdateStatus.sourceMissing,
        manifest: manifest,
        message: 'Source update file is empty (0 bytes): ${sourceFile.path}',
      );
    }

    final expectedDigest = manifest.sha256.toLowerCase();
    final activeFile = activeFileFor(manifest.targetFileName);
    final backupFile = backupFileFor(manifest.targetFileName);
    final nonce =
        '${DateTime.now().microsecondsSinceEpoch}_${_sequence++}_${_random.nextInt(1 << 32).toRadixString(16)}';
    final stagedFile = File(
      _joinPath(stagingDir.path, '.${manifest.targetFileName}.$nonce.staging'),
    );
    final backupTempFile = File('${backupFile.path}.$nonce.tmp');

    try {
      await installDir.create(recursive: true);
      await stagingDir.create(recursive: true);

      // Stream into the staged file while computing SHA-256 to avoid TOCTOU
      // mismatches and keep memory usage bounded for large model weights.
      final hasher = Sha256();
      final raf = await stagedFile.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in sourceFile.openRead()) {
          hasher.add(chunk);
          await raf.writeFrom(chunk);
        }
        await raf.flush();
      } finally {
        await raf.close();
      }

      final computedDigest = hasher.close();
      if (computedDigest != expectedDigest) {
        await _deleteIfExists(stagedFile);
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'OtaModelUpdater',
          message: 'OTA checksum mismatch',
          fields: <String, Object?>{
            'target': manifest.targetFileName,
            'version': manifest.version,
          },
        );
        return OtaUpdateResult.failure(
          status: OtaUpdateStatus.checksumMismatch,
          manifest: manifest,
          computedSha256: computedDigest,
          message: 'SHA-256 mismatch: expected $expectedDigest, '
              'got $computedDigest.',
        );
      }

      final verifier = signatureVerifier;
      final signature = manifest.signature;
      if (requireSignature && (signature == null || signature.trim().isEmpty)) {
        await _deleteIfExists(stagedFile);
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'OtaModelUpdater',
          message: 'OTA rejected: missing required signature',
          fields: <String, Object?>{
            'target': manifest.targetFileName,
            'version': manifest.version,
          },
        );
        return OtaUpdateResult.failure(
          status: OtaUpdateStatus.signatureInvalid,
          manifest: manifest,
          computedSha256: computedDigest,
          message: 'Manifest signature is required but missing.',
        );
      }
      if (verifier != null &&
          signature != null &&
          signature.trim().isNotEmpty) {
        final valid = await verifier(
          manifest: manifest,
          computedSha256: computedDigest,
          signature: signature.trim(),
        );
        if (!valid) {
          await _deleteIfExists(stagedFile);
          emitVoiceLog(
            logger,
            level: VoiceLogLevel.warning,
            component: 'OtaModelUpdater',
            message: 'OTA rejected: invalid signature',
            fields: <String, Object?>{
              'target': manifest.targetFileName,
              'version': manifest.version,
            },
          );
          return OtaUpdateResult.failure(
            status: OtaUpdateStatus.signatureInvalid,
            manifest: manifest,
            computedSha256: computedDigest,
            message: 'Manifest signature failed verification.',
          );
        }
      }

      String? preservedBackupPath;
      if (await activeFile.exists()) {
        await _copyFileFlushed(activeFile, backupTempFile);
        await backupTempFile.rename(backupFile.path);
        preservedBackupPath = backupFile.path;
      }

      await stagedFile.rename(activeFile.path);

      emitVoiceLog(
        logger,
        level: VoiceLogLevel.info,
        component: 'OtaModelUpdater',
        message: 'OTA artifact atomically swapped',
        fields: <String, Object?>{
          'target': manifest.targetFileName,
          'version': manifest.version,
          'bytes': sourceLength,
          'hasBackup': preservedBackupPath != null,
        },
      );

      return OtaUpdateResult.success(
        activePath: activeFile.path,
        backupPath: preservedBackupPath,
        computedSha256: computedDigest,
        manifest: manifest,
      );
    } on FileSystemException catch (error) {
      await _deleteIfExists(stagedFile);
      await _deleteIfExists(backupTempFile);
      return OtaUpdateResult.failure(
        status: OtaUpdateStatus.ioError,
        manifest: manifest,
        message: 'OTA update I/O failed: ${error.message}',
      );
    } catch (error) {
      await _deleteIfExists(stagedFile);
      await _deleteIfExists(backupTempFile);
      return OtaUpdateResult.failure(
        status: OtaUpdateStatus.ioError,
        manifest: manifest,
        message: 'OTA update failed unexpectedly: $error',
      );
    }
  }

  /// Atomically restores the last-known-good backup for [targetFileName] over
  /// the active artifact via POSIX `rename`.
  ///
  /// Returns `true` when the backup existed and was restored; `false` if no
  /// backup was present.
  Future<bool> rollback({required String targetFileName}) async {
    final nameError = _validateTargetFileName(targetFileName);
    if (nameError != null) {
      throw ArgumentError.value(targetFileName, 'targetFileName', nameError);
    }

    final activeFile = activeFileFor(targetFileName);
    final backupFile = backupFileFor(targetFileName);
    if (!await backupFile.exists()) {
      return false;
    }

    await backupFile.rename(activeFile.path);
    return true;
  }

  static String? _validateManifest(OtaUpdateManifest manifest) {
    if (manifest.version.trim().isEmpty) {
      return 'OtaUpdateManifest.version must be non-empty.';
    }
    if (manifest.baseModelVersion.trim().isEmpty) {
      return 'OtaUpdateManifest.baseModelVersion must be non-empty.';
    }
    if (!_sha256HexPattern.hasMatch(manifest.sha256)) {
      return 'OtaUpdateManifest.sha256 must be a 64-character hex string.';
    }
    return _validateTargetFileName(manifest.targetFileName);
  }

  static String? _validateTargetFileName(String targetFileName) {
    if (targetFileName.isEmpty ||
        targetFileName.trim() != targetFileName ||
        targetFileName == '.' ||
        targetFileName == '..' ||
        targetFileName.contains('/') ||
        targetFileName.contains(r'\') ||
        targetFileName.contains('\x00')) {
      return 'targetFileName must be a single safe filename without path '
          'separators.';
    }
    final lower = targetFileName.toLowerCase();
    if (lower.endsWith('.bsdiff') || lower.endsWith('.xdelta')) {
      return 'Binary diff patches ($targetFileName) are not supported; ship '
          'a dynamic LoRA adapter or full-weight refresh.';
    }
    return null;
  }

  static Future<void> _copyFileFlushed(File source, File destination) async {
    final raf = await destination.open(mode: FileMode.writeOnly);
    try {
      await for (final chunk in source.openRead()) {
        await raf.writeFrom(chunk);
      }
      await raf.flush();
    } finally {
      await raf.close();
    }
  }

  static Future<void> _deleteIfExists(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Best-effort cleanup of temporary files.
    }
  }

  static String _joinPath(String dir, String fileName) {
    if (dir.endsWith(Platform.pathSeparator)) {
      return '$dir$fileName';
    }
    return '$dir${Platform.pathSeparator}$fileName';
  }
}
