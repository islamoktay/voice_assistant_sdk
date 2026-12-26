import 'dart:io';

import '../contracts/model_provider.dart';

/// [ModelProvider] that layers an OTA override directory on top of a base
/// [ModelProvider] (for example, [AssetBundleModelProvider] or
/// [FileSystemModelProvider]).
///
/// For each artifact (STT, LLM, optional VAD, optional LoRA adapter), if a
/// non-empty file matching its configured override filename exists inside
/// [overridesDir], that path is returned; otherwise the path resolved from
/// [baseProvider] is preserved.
class LayeredModelProvider implements ModelProvider {
  /// Creates a [LayeredModelProvider].
  const LayeredModelProvider({
    required this.baseProvider,
    required this.overridesDir,
    this.sttFileName,
    this.llmFileName,
    this.vadFileName,
    this.loraFileName,
  });

  /// Base provider serving initially provisioned or bundled model weights.
  final ModelProvider baseProvider;

  /// Directory containing OTA-installed override artifacts.
  final Directory overridesDir;

  /// Optional override filename for the STT model inside [overridesDir].
  final String? sttFileName;

  /// Optional override filename for the LLM model inside [overridesDir].
  final String? llmFileName;

  /// Optional override filename for the VAD model inside [overridesDir].
  final String? vadFileName;

  /// Optional override filename for the LoRA adapter inside [overridesDir].
  final String? loraFileName;

  @override
  Future<ModelBundlePaths> resolvePaths() async {
    final base = await baseProvider.resolvePaths();
    return ModelBundlePaths(
      sttModelPath: _resolveOverride(sttFileName) ?? base.sttModelPath,
      llmModelPath: _resolveOverride(llmFileName) ?? base.llmModelPath,
      vadModelPath: _resolveOverride(vadFileName) ?? base.vadModelPath,
      loraAdapterPath: _resolveOverride(loraFileName) ?? base.loraAdapterPath,
    );
  }

  String? _resolveOverride(String? fileName) {
    if (fileName == null || fileName.trim().isEmpty) {
      return null;
    }
    final separator = overridesDir.path.endsWith(Platform.pathSeparator)
        ? ''
        : Platform.pathSeparator;
    final candidate = File('${overridesDir.path}$separator$fileName');
    if (candidate.existsSync() && candidate.lengthSync() > 0) {
      return candidate.path;
    }
    return null;
  }
}
