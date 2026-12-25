import 'package:meta/meta.dart';

/// Filesystem locations of local model artifacts used by native runtimes.
@immutable
class ModelBundlePaths {
  /// Creates a model bundle descriptor.
  const ModelBundlePaths({
    required this.sttModelPath,
    required this.llmModelPath,
    this.loraAdapterPath,
    this.vadModelPath,
  });

  /// Path to the offline STT model (e.g., Whisper `int8` ONNX or ggml file).
  final String sttModelPath;

  /// Path to the quantized LLM GGUF weights (e.g., Qwen3 0.6B `Q4_K_M`).
  final String llmModelPath;

  /// Optional path to a dynamic GGUF LoRA adapter.
  final String? loraAdapterPath;

  /// Optional path to the Silero VAD model file.
  final String? vadModelPath;
}

/// Abstracts local model provisioning and path resolution.
abstract interface class ModelProvider {
  /// Resolves verified local filesystem paths for all required model artifacts.
  Future<ModelBundlePaths> resolvePaths();
}

/// [ModelProvider] backed by pre-provisioned filesystem paths (MDM Option B).
class FileSystemModelProvider implements ModelProvider {
  /// Creates a filesystem-backed model provider.
  const FileSystemModelProvider({required ModelBundlePaths paths})
      : _paths = paths;

  final ModelBundlePaths _paths;

  @override
  Future<ModelBundlePaths> resolvePaths() async => _paths;
}
