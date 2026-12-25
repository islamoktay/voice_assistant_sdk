import 'package:meta/meta.dart';

/// A candidate entity match returned by an [EntityResolver].
@immutable
class EntityCandidate {
  /// Creates an entity candidate.
  const EntityCandidate({
    required this.id,
    required this.displayLabel,
    required this.confidence,
  });

  /// Canonical host catalog identifier (e.g., `ITEM_WATER_500ML`).
  final String id;

  /// Human-readable label shown in quick-pick confirmation chips.
  final String displayLabel;

  /// Normalized confidence score in the range `[0.0, 1.0]`.
  final double confidence;
}

/// Resolution result mapping a natural-language entity string to catalog IDs.
@immutable
class EntityResolutionResult {
  /// Creates an entity resolution result.
  const EntityResolutionResult({
    required this.confidence,
    required this.candidates,
    this.resolvedId,
    this.highConfidenceThreshold = 0.8,
  });

  /// Best matching catalog ID when available.
  final String? resolvedId;

  /// Confidence score for [resolvedId] in `[0.0, 1.0]`.
  final double confidence;

  /// Ordered top candidates (typically top 3) for fallback quick-pick UI.
  final List<EntityCandidate> candidates;

  /// Minimum confidence required to treat [resolvedId] as a direct match.
  final double highConfidenceThreshold;

  /// Whether [resolvedId] meets or exceeds [highConfidenceThreshold].
  bool get isHighConfidence =>
      resolvedId != null && confidence >= highConfidenceThreshold;
}

/// Optional text normalization step (e.g., morphological suffix stemming).
abstract interface class TextNormalizer {
  /// Returns a normalized form of [input].
  String normalize(String input);
}

/// Resolves natural-language entity names emitted by the LLM against host data.
abstract interface class EntityResolver {
  /// Resolves [rawValue] for the given action [field].
  Future<EntityResolutionResult> resolve({
    required String field,
    required String rawValue,
  });
}
