/// Formats compact Qwen3 ChatML prompts with Schema-in-Prompt (SIP) context
/// and optional empty thinking-block prefill for strict JSON GBNF decoding.
class PromptTemplateFormatter {
  /// Creates a [PromptTemplateFormatter].
  const PromptTemplateFormatter({
    this.systemInstruction = defaultSystemInstruction,
  });

  /// ChatML turn-start delimiter.
  static const String imStart = '<|im_start|>';

  /// ChatML turn-end delimiter.
  static const String imEnd = '<|im_end|>';

  /// Empty Qwen3 thinking block prefilled when thinking mode is disabled so
  /// JSON GBNF logit masking never conflicts with `<think>` tokens.
  static const String emptyThinkPrefill = '<think>\n\n</think>\n';

  /// Default compact system instruction for constrained JSON tool selection.
  static const String defaultSystemInstruction =
      'Map the user voice transcript to one compact JSON tool call matching '
      'the active schema. Output JSON only. Use reject_action if out of scope.';

  /// System instruction injected ahead of the active schema.
  final String systemInstruction;

  /// Formats a Qwen3 ChatML prompt injecting [systemPromptSchema] and
  /// [transcript].
  ///
  /// Throws [ArgumentError] if [systemPromptSchema] or [transcript] is empty
  /// after trimming (and delimiter sanitization for [transcript]).
  String format({
    required String systemPromptSchema,
    required String transcript,
    String? screenId,
    Map<String, Object?> contextParams = const <String, Object?>{},
    bool disableThinkingMode = true,
  }) {
    final trimmedSchema = systemPromptSchema.trim();
    if (trimmedSchema.isEmpty) {
      throw ArgumentError.value(
        systemPromptSchema,
        'systemPromptSchema',
        'Must not be empty.',
      );
    }

    final cleanSchema = _sanitizeDelimiters(trimmedSchema).trim();
    if (cleanSchema.isEmpty) {
      throw ArgumentError.value(
        systemPromptSchema,
        'systemPromptSchema',
        'Must not be empty after removing control delimiters.',
      );
    }

    final trimmedTranscript = transcript.trim();
    if (trimmedTranscript.isEmpty) {
      throw ArgumentError.value(
        transcript,
        'transcript',
        'Must not be empty.',
      );
    }

    final cleanTranscript = _sanitizeDelimiters(trimmedTranscript).trim();
    if (cleanTranscript.isEmpty) {
      throw ArgumentError.value(
        transcript,
        'transcript',
        'Must not be empty after removing control delimiters.',
      );
    }

    final systemLines = <String>[];
    final trimmedInstruction = systemInstruction.trim();
    if (trimmedInstruction.isNotEmpty) {
      systemLines.add(trimmedInstruction);
    }

    final contextLine = _formatContextLine(
      screenId: screenId,
      contextParams: contextParams,
    );
    if (contextLine != null) {
      systemLines.add(contextLine);
    }

    systemLines.add(cleanSchema);

    final buffer = StringBuffer()
      ..write(imStart)
      ..writeln('system')
      ..write(systemLines.join('\n'))
      ..writeln(imEnd)
      ..write(imStart)
      ..writeln('user')
      ..write(cleanTranscript)
      ..writeln(imEnd)
      ..write(imStart)
      ..writeln('assistant');

    if (disableThinkingMode) {
      buffer.write(emptyThinkPrefill);
    }

    return buffer.toString();
  }

  String? _formatContextLine({
    required String? screenId,
    required Map<String, Object?> contextParams,
  }) {
    final cleanScreenId =
        screenId == null ? '' : _sanitizeDelimiters(screenId).trim();

    String? joinedParams;
    if (contextParams.isNotEmpty) {
      final sortedKeys = contextParams.keys.toList()..sort();
      final pairs = sortedKeys.map((key) {
        final cleanKey = _sanitizeDelimiters(key);
        final cleanValue = _sanitizeDelimiters('${contextParams[key]}');
        return '$cleanKey=$cleanValue';
      });
      joinedParams = pairs.join(', ');
    }

    if (cleanScreenId.isNotEmpty && joinedParams != null) {
      return 'Screen: $cleanScreenId ($joinedParams)';
    }
    if (cleanScreenId.isNotEmpty) {
      return 'Screen: $cleanScreenId';
    }
    if (joinedParams != null) {
      return 'Context: $joinedParams';
    }
    return null;
  }

  String _sanitizeDelimiters(String input) =>
      input.replaceAll(imStart, '').replaceAll(imEnd, '');
}
