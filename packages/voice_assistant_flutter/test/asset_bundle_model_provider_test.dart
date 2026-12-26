import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this.assets, {this.loadDelay = Duration.zero});

  final Map<String, Uint8List> assets;
  final Duration loadDelay;
  int loadCount = 0;

  @override
  Future<ByteData> load(String key) async {
    loadCount++;
    if (loadDelay > Duration.zero) {
      await Future<void>.delayed(loadDelay);
    }
    final bytes = assets[key];
    if (bytes == null) {
      throw StateError('Missing fake asset: $key');
    }
    return ByteData.sublistView(bytes);
  }
}

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('asset_model_provider_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('extracts bundle with VAD and LoRA, reports progress, and caches',
      () async {
    final sttBytes = _bytes('whisper-base-weights');
    final llmBytes = _bytes('qwen3-0.6b-weights');
    final vadBytes = _bytes('silero-vad-weights');
    final loraBytes = _bytes('domain-lora-weights');

    final bundle = _FakeAssetBundle(<String, Uint8List>{
      'assets/models/stt.bin': sttBytes,
      'assets/models/llm.gguf': llmBytes,
      'assets/models/vad.bin': vadBytes,
      'assets/models/lora.gguf': loraBytes,
    });

    final progressEvents = <ModelProvisioningProgress>[];
    final provider = AssetBundleModelProvider(
      spec: AssetModelBundleSpec(
        bundleVersion: 'v1.0.0',
        stt: AssetModelSpec(
          assetKey: 'assets/models/stt.bin',
          fileName: 'stt.bin',
          expectedSha256: Sha256.digestBytes(sttBytes),
          expectedSizeBytes: sttBytes.length,
        ),
        llm: AssetModelSpec(
          assetKey: 'assets/models/llm.gguf',
          fileName: 'llm.gguf',
          expectedSha256: Sha256.digestBytes(llmBytes),
          expectedSizeBytes: llmBytes.length,
        ),
        vad: AssetModelSpec(
          assetKey: 'assets/models/vad.bin',
          fileName: 'vad.bin',
          expectedSha256: Sha256.digestBytes(vadBytes),
          expectedSizeBytes: vadBytes.length,
        ),
        loraAdapter: AssetModelSpec(
          assetKey: 'assets/models/lora.gguf',
          fileName: 'lora.gguf',
          expectedSha256: Sha256.digestBytes(loraBytes),
          expectedSizeBytes: loraBytes.length,
        ),
      ),
      targetDirectoryProvider: () async => tempDir,
      assetBundle: bundle,
      onProgress: progressEvents.add,
    );

    final paths = await provider.resolvePaths();
    expect(bundle.loadCount, equals(4));
    expect(File(paths.sttModelPath).readAsBytesSync(), equals(sttBytes));
    expect(File(paths.llmModelPath).readAsBytesSync(), equals(llmBytes));
    expect(File(paths.vadModelPath!).readAsBytesSync(), equals(vadBytes));
    expect(File(paths.loraAdapterPath!).readAsBytesSync(), equals(loraBytes));
    expect(progressEvents.length, equals(4));
    expect(progressEvents.last.totalFiles, equals(4));
    expect(progressEvents.last.completedFiles, equals(3));

    final manifest = File(
      '${File(paths.sttModelPath).parent.path}${Platform.pathSeparator}.provisioned.json',
    );
    expect(manifest.existsSync(), isTrue);

    // Second call hits fast path without re-reading AssetBundle.
    final cachedPaths = await provider.resolvePaths();
    expect(cachedPaths.sttModelPath, equals(paths.sttModelPath));
    expect(cachedPaths.llmModelPath, equals(paths.llmModelPath));
    expect(bundle.loadCount, equals(4));
  });

  test('throws and removes .tmp file on SHA-256 mismatch', () async {
    final sttBytes = _bytes('actual-stt-data');
    final bundle = _FakeAssetBundle(<String, Uint8List>{
      'assets/models/stt.bin': sttBytes,
      'assets/models/llm.gguf': _bytes('llm-data'),
    });

    final provider = AssetBundleModelProvider(
      spec: AssetModelBundleSpec(
        bundleVersion: 'v1.0.0',
        stt: AssetModelSpec(
          assetKey: 'assets/models/stt.bin',
          fileName: 'stt.bin',
          expectedSha256: '0' * 64,
        ),
        llm: const AssetModelSpec(
          assetKey: 'assets/models/llm.gguf',
          fileName: 'llm.gguf',
        ),
      ),
      targetDirectoryProvider: () async => tempDir,
      assetBundle: bundle,
    );

    await expectLater(
      provider.resolvePaths(),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains('SHA-256 mismatch'),
        ),
      ),
    );

    final versionDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}voice_models${Platform.pathSeparator}v1.0.0',
    );
    expect(
      File('${versionDir.path}${Platform.pathSeparator}stt.bin.tmp')
          .existsSync(),
      isFalse,
    );
    expect(
      File('${versionDir.path}${Platform.pathSeparator}stt.bin').existsSync(),
      isFalse,
    );
  });

  test('upgrades version and cleans up older sibling directories', () async {
    final bundle = _FakeAssetBundle(<String, Uint8List>{
      'assets/models/stt.bin': _bytes('stt-v1'),
      'assets/models/llm.gguf': _bytes('llm-v1'),
    });

    final v1Provider = AssetBundleModelProvider(
      spec: const AssetModelBundleSpec(
        bundleVersion: 'v1',
        stt: AssetModelSpec(
          assetKey: 'assets/models/stt.bin',
          fileName: 'stt.bin',
        ),
        llm: AssetModelSpec(
          assetKey: 'assets/models/llm.gguf',
          fileName: 'llm.gguf',
        ),
      ),
      targetDirectoryProvider: () async => tempDir,
      assetBundle: bundle,
    );
    final v1Paths = await v1Provider.resolvePaths();
    final v1Dir = File(v1Paths.sttModelPath).parent;
    expect(v1Dir.existsSync(), isTrue);

    final v2Provider = AssetBundleModelProvider(
      spec: const AssetModelBundleSpec(
        bundleVersion: 'v2',
        stt: AssetModelSpec(
          assetKey: 'assets/models/stt.bin',
          fileName: 'stt.bin',
        ),
        llm: AssetModelSpec(
          assetKey: 'assets/models/llm.gguf',
          fileName: 'llm.gguf',
        ),
      ),
      targetDirectoryProvider: () async => tempDir,
      assetBundle: bundle,
      cleanupOldVersions: true,
    );
    final v2Paths = await v2Provider.resolvePaths();
    expect(File(v2Paths.sttModelPath).existsSync(), isTrue);
    expect(v1Dir.existsSync(), isFalse);
  });

  test('deduplicates concurrent resolvePaths calls into one extraction pass',
      () async {
    final bundle = _FakeAssetBundle(
      <String, Uint8List>{
        'assets/models/stt.bin': _bytes('stt'),
        'assets/models/llm.gguf': _bytes('llm'),
      },
      loadDelay: const Duration(milliseconds: 25),
    );

    final provider = AssetBundleModelProvider(
      spec: const AssetModelBundleSpec(
        bundleVersion: 'v1',
        stt: AssetModelSpec(
          assetKey: 'assets/models/stt.bin',
          fileName: 'stt.bin',
        ),
        llm: AssetModelSpec(
          assetKey: 'assets/models/llm.gguf',
          fileName: 'llm.gguf',
        ),
      ),
      targetDirectoryProvider: () async => tempDir,
      assetBundle: bundle,
    );

    final results =
        await Future.wait<ModelBundlePaths>(<Future<ModelBundlePaths>>[
      provider.resolvePaths(),
      provider.resolvePaths(),
      provider.resolvePaths(),
    ]);

    expect(bundle.loadCount, equals(2));
    expect(results[0].llmModelPath, equals(results[1].llmModelPath));
    expect(results[1].sttModelPath, equals(results[2].sttModelPath));
  });

  test('uses custom streamLoader without calling AssetBundle.load', () async {
    final bundle = _FakeAssetBundle(<String, Uint8List>{});
    final streamedKeys = <String>[];

    final provider = AssetBundleModelProvider(
      spec: const AssetModelBundleSpec(
        bundleVersion: 'v1',
        stt: AssetModelSpec(
          assetKey: 'assets/models/stt.bin',
          fileName: 'stt.bin',
        ),
        llm: AssetModelSpec(
          assetKey: 'assets/models/llm.gguf',
          fileName: 'llm.gguf',
        ),
      ),
      targetDirectoryProvider: () async => tempDir,
      assetBundle: bundle,
      streamLoader: (String key) {
        streamedKeys.add(key);
        return Stream<List<int>>.fromIterable(<List<int>>[
          utf8.encode('chunk-1-'),
          utf8.encode(key),
        ]);
      },
    );

    final paths = await provider.resolvePaths();
    expect(bundle.loadCount, equals(0));
    expect(
      streamedKeys,
      equals(<String>['assets/models/stt.bin', 'assets/models/llm.gguf']),
    );
    expect(
      File(paths.sttModelPath).readAsStringSync(),
      equals('chunk-1-assets/models/stt.bin'),
    );
    expect(
      File(paths.llmModelPath).readAsStringSync(),
      equals('chunk-1-assets/models/llm.gguf'),
    );
  });
}
