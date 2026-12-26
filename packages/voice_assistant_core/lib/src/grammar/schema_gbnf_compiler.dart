import 'package:meta/meta.dart';

import '../contracts/action_registry.dart';

/// Exception thrown when an [ActionSchema] cannot be compiled into a valid,
/// bounded GBNF grammar.
class SchemaCompilationException implements Exception {
  /// Creates a [SchemaCompilationException].
  const SchemaCompilationException(this.message, {this.path});

  /// Human-readable description of the compilation failure.
  final String message;

  /// Optional dot/bracket path pinpointing the offending schema node.
  final String? path;

  @override
  String toString() {
    final nodePath = path;
    if (nodePath == null || nodePath.isEmpty) {
      return 'SchemaCompilationException: $message';
    }
    return 'SchemaCompilationException($nodePath): $message';
  }
}

/// Output of [SchemaGbnfCompiler.compile] for a single active screen.
@immutable
class CompiledScreenGrammar {
  /// Creates a compiled screen grammar bundle.
  CompiledScreenGrammar({
    required this.screenId,
    required this.gbnf,
    required this.systemPromptSchema,
    required List<String> allowedToolNames,
  }) : allowedToolNames = List<String>.unmodifiable(allowedToolNames);

  /// Screen identifier for which this grammar was compiled.
  final String screenId;

  /// GBNF grammar constraining model output to compact, whitespace-free JSON
  /// matching the screen's allowed tools.
  final String gbnf;

  /// Compact Schema-in-Prompt (SIP) description for the LLM system prompt.
  final String systemPromptSchema;

  /// Unmodifiable list of tool names permitted by [gbnf], always including
  /// `reject_action`.
  final List<String> allowedToolNames;
}

/// Compiles a screen's [ActionSchema] list into a compact `llama.cpp` GBNF
/// grammar and matching Schema-in-Prompt (SIP) summary.
class SchemaGbnfCompiler {
  /// Creates a [SchemaGbnfCompiler].
  const SchemaGbnfCompiler();

  /// Canonical fallback tool name always injected when absent so out-of-domain
  /// queries resolve safely.
  static const String rejectActionName = 'reject_action';

  /// Default fallback schema injected when [rejectActionName] is not already
  /// declared in the active screen's actions.
  static const ActionSchema defaultRejectAction = ActionSchema(
    name: rejectActionName,
    description: 'Use when the request is out of scope or unclear.',
    parametersSchema: <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{},
    },
  );

  /// Compiles [actions] for [screenId] into a [CompiledScreenGrammar].
  ///
  /// Throws [ArgumentError] if [screenId] is blank.
  /// Throws [SchemaCompilationException] on duplicate tool names, invalid
  /// schema shapes, unsupported JSON Schema keywords (`oneOf`, `anyOf`, `$ref`,
  /// `allOf`, etc.), or recursive schemas.
  CompiledScreenGrammar compile(
    String screenId,
    List<ActionSchema> actions,
  ) {
    final trimmedScreenId = screenId.trim();
    if (trimmedScreenId.isEmpty) {
      throw ArgumentError.value(screenId, 'screenId', 'Must not be empty.');
    }

    final seenToolNames = <String>{};
    final effectiveActions = <ActionSchema>[];
    var hasRejectAction = false;

    for (var i = 0; i < actions.length; i++) {
      final action = actions[i];
      if (action.name.trim().isEmpty) {
        throw SchemaCompilationException(
          'Action name must not be empty.',
          path: 'actions[$i]',
        );
      }
      _assertNoControlChars(action.name, 'actions[$i].name');
      if (!seenToolNames.add(action.name)) {
        throw SchemaCompilationException(
          'Duplicate action name "${action.name}".',
          path: action.name,
        );
      }
      if (action.name == rejectActionName) {
        hasRejectAction = true;
      }
      effectiveActions.add(action);
    }

    if (!hasRejectAction) {
      effectiveActions.add(defaultRejectAction);
    }

    final session = _CompileSession();
    final actionRules = <String>[];
    final sipLines = <String>[];
    final allowedToolNames = <String>[];

    for (final action in effectiveActions) {
      allowedToolNames.add(action.name);
      final actionRuleName = session.allocateRuleName(action.name);
      final argsExpr = session.compileObjectSchema(
        action.parametersSchema,
        nameHint: actionRuleName,
        path: action.name,
        activeNodes: Set<Map<String, Object?>>.identity(),
      );
      final escapedToolName = _escapeJsonAndGbnfLiteral(action.name);
      final actionExpr = argsExpr == '"{}"'
          ? _gbnfLiteral('{"tool":"$escapedToolName","args":{}}')
          : '${_gbnfLiteral('{"tool":"$escapedToolName","args":')} $argsExpr '
              '"}"';
      session.addRule(actionRuleName, actionExpr);
      actionRules.add(actionRuleName);

      sipLines.add(session.formatActionSip(action));
    }

    final gbnfBuffer = StringBuffer()
      ..writeln('root ::= ${actionRules.join(' | ')}');

    for (final entry in session.rules) {
      gbnfBuffer.writeln('${entry.name} ::= ${entry.expression}');
    }

    for (final primitive in session.usedPrimitives) {
      gbnfBuffer.writeln('$primitive ::= ${_primitiveDefinitions[primitive]}');
    }

    final sipBuffer = StringBuffer()
      ..writeln('Tools (JSON {"tool":"<name>","args":{...}}):');
    for (final line in sipLines) {
      sipBuffer.writeln(line);
    }

    return CompiledScreenGrammar(
      screenId: trimmedScreenId,
      gbnf: gbnfBuffer.toString().trimRight(),
      systemPromptSchema: sipBuffer.toString().trimRight(),
      allowedToolNames: allowedToolNames,
    );
  }

  static const Map<String, String> _primitiveDefinitions = <String, String>{
    _CompileSession.safeStrRule: r'[^"\\\x00-\x1F]+',
    _CompileSession.safeCharRule: r'[^"\\\x00-\x1F]',
    _CompileSession.posIntRule: '[1-9][0-9]*',
    _CompileSession.nonNegIntRule: '"0" | [1-9][0-9]*',
    _CompileSession.intRule: '"-"? ("0" | [1-9][0-9]*)',
    _CompileSession.numRule: '"-"? ("0" | [1-9][0-9]*) ("." [0-9]+)?',
    _CompileSession.boolRule: '"true" | "false"',
  };
}

final class _GbnfRule {
  const _GbnfRule(this.name, this.expression);

  final String name;
  final String expression;
}

class _CompileSession {
  static const String safeStrRule = 'safe-str';
  static const String safeCharRule = 'safe-char';
  static const String posIntRule = 'pos-int';
  static const String nonNegIntRule = 'non-neg-int';
  static const String intRule = 'int';
  static const String numRule = 'num';
  static const String boolRule = 'bool';

  static const Set<String> _reservedNames = <String>{
    'root',
    safeStrRule,
    safeCharRule,
    posIntRule,
    nonNegIntRule,
    intRule,
    numRule,
    boolRule,
  };

  static const Set<String> _unsupportedKeywords = <String>{
    'oneOf',
    'anyOf',
    'allOf',
    'not',
    r'$ref',
    r'$defs',
    'definitions',
    'if',
    'then',
    'else',
    'patternProperties',
    'dependencies',
    'dependentRequired',
    'dependentSchemas',
    'unevaluatedProperties',
    'prefixItems',
  };

  static const int _maxRepetitionBound = 32;
  static const int _maxStringLengthBound = 64;

  final List<_GbnfRule> rules = <_GbnfRule>[];
  final Set<String> _allocatedNames = Set<String>.from(_reservedNames);
  final Set<String> usedPrimitives = <String>{};

  String allocateRuleName(String rawHint) {
    final normalized = _toDashedLowercase(rawHint);
    final base = normalized.isEmpty ? 'node' : normalized;
    if (_allocatedNames.add(base)) {
      return base;
    }
    var suffix = 2;
    while (!_allocatedNames.add('$base-$suffix')) {
      suffix++;
    }
    return '$base-$suffix';
  }

  void addRule(String name, String expression) {
    rules.add(_GbnfRule(name, expression));
  }

  String compileObjectSchema(
    Map<String, Object?> schema, {
    required String nameHint,
    required String path,
    required Set<Map<String, Object?>> activeNodes,
  }) {
    _validateCommonKeywords(schema, path, activeNodes);
    final type = schema['type'];
    if (type != 'object') {
      throw SchemaCompilationException(
        'Action parametersSchema must have "type": "object", got "$type".',
        path: path,
      );
    }

    activeNodes.add(schema);
    try {
      return _compileObjectBody(
        schema,
        nameHint: nameHint,
        path: path,
        activeNodes: activeNodes,
      );
    } finally {
      activeNodes.remove(schema);
    }
  }

  String _compileNode(
    Map<String, Object?> schema, {
    required String nameHint,
    required String path,
    required Set<Map<String, Object?>> activeNodes,
  }) {
    _validateCommonKeywords(schema, path, activeNodes);

    final type = schema['type'];
    if (type is! String) {
      throw SchemaCompilationException(
        'Schema node must declare a string "type" keyword.',
        path: path,
      );
    }

    activeNodes.add(schema);
    try {
      return switch (type) {
        'object' => _compileObjectBody(
            schema,
            nameHint: nameHint,
            path: path,
            activeNodes: activeNodes,
          ),
        'array' => _compileArrayBody(
            schema,
            nameHint: nameHint,
            path: path,
            activeNodes: activeNodes,
          ),
        'string' => _compileStringBody(schema, path: path),
        'integer' => _compileIntegerBody(schema, path: path),
        'number' => _compileNumberBody(schema, path: path),
        'boolean' => _usePrimitive(boolRule),
        _ => throw SchemaCompilationException(
            'Unsupported JSON Schema type "$type". Supported types: '
            'object, array, string, integer, number, boolean.',
            path: path,
          ),
      };
    } finally {
      activeNodes.remove(schema);
    }
  }

  String _compileObjectBody(
    Map<String, Object?> schema, {
    required String nameHint,
    required String path,
    required Set<Map<String, Object?>> activeNodes,
  }) {
    final additionalProps = schema['additionalProperties'];
    if (additionalProps != null && additionalProps != false) {
      throw SchemaCompilationException(
        'Unsupported keyword "additionalProperties" with value '
        '"$additionalProps". Only false (or omitted) is supported.',
        path: path,
      );
    }

    final rawProperties = schema['properties'];
    final properties = <String, Map<String, Object?>>{};
    if (rawProperties != null) {
      if (rawProperties is! Map<Object?, Object?>) {
        throw SchemaCompilationException(
          '"properties" must be a JSON object.',
          path: path,
        );
      }
      for (final entry in rawProperties.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || key.isEmpty) {
          throw SchemaCompilationException(
            'Property name must be a non-empty string.',
            path: path,
          );
        }
        _assertNoControlChars(key, '$path.$key');
        if (value is! Map<String, Object?>) {
          throw SchemaCompilationException(
            'Property "$key" schema must be a Map<String, Object?>.',
            path: '$path.$key',
          );
        }
        properties[key] = value;
      }
    }

    final requiredSet = _parseRequired(schema['required'], properties, path);

    if (properties.isEmpty) {
      return _gbnfLiteral('{}');
    }

    final compiledProps = <_CompiledProperty>[];
    for (final entry in properties.entries) {
      final propName = entry.key;
      final propSchema = entry.value;
      final propPath = '$path.$propName';
      final propHint = '$nameHint-$propName';
      final expr = _compileNode(
        propSchema,
        nameHint: propHint,
        path: propPath,
        activeNodes: activeNodes,
      );

      final isComplex =
          propSchema['type'] == 'object' || propSchema['type'] == 'array';
      final valueRef = isComplex
          ? _defineRule(propHint, expr)
          : (expr.contains('|') ? '($expr)' : expr);

      final escapedKey = _escapeJsonAndGbnfLiteral(propName);
      compiledProps.add(
        _CompiledProperty(
          name: propName,
          pairWithKey: '${_gbnfLiteral('"$escapedKey":')} $valueRef',
          isRequired: requiredSet.contains(propName),
        ),
      );
    }

    final firstRequiredIndex = compiledProps.indexWhere((p) => p.isRequired);
    if (firstRequiredIndex == -1) {
      return _buildAllOptionalObject(compiledProps, nameHint: nameHint);
    }

    final parts = <String>[_gbnfLiteral('{')];
    for (var i = 0; i < firstRequiredIndex; i++) {
      parts.add('(${compiledProps[i].pairWithKey} ${_gbnfLiteral(',')})?');
    }
    parts.add(compiledProps[firstRequiredIndex].pairWithKey);
    for (var i = firstRequiredIndex + 1; i < compiledProps.length; i++) {
      final prop = compiledProps[i];
      if (prop.isRequired) {
        parts
          ..add(_gbnfLiteral(','))
          ..add(prop.pairWithKey);
      } else {
        parts.add('(${_gbnfLiteral(',')} ${prop.pairWithKey})?');
      }
    }
    parts.add(_gbnfLiteral('}'));
    return parts.join(' ');
  }

  /// Emits an acyclic O(N) tail chain so every non-empty ordered subset of
  /// optional keys (plus `{}`) is valid with zero duplicate keys or stray
  /// commas.
  String _buildAllOptionalObject(
    List<_CompiledProperty> props, {
    required String nameHint,
  }) {
    if (props.length == 1) {
      return '${_gbnfLiteral('{')} (${props.first.pairWithKey})? '
          '${_gbnfLiteral('}')}';
    }

    // Build suffix rules from the back so each branch references only later
    // indices (strictly acyclic DAG).
    final suffixRules = List<String?>.filled(props.length, null);
    for (var i = props.length - 2; i >= 0; i--) {
      final nextProp = props[i + 1];
      final nextSuffix = suffixRules[i + 1];
      final nextTerm = '(${_gbnfLiteral(',')} ${nextProp.pairWithKey})?';
      final expr = nextSuffix == null ? nextTerm : '$nextTerm $nextSuffix';
      suffixRules[i] = _defineRule('$nameHint-after-${nextProp.name}', expr);
    }

    final branches = <String>[];
    for (var i = 0; i < props.length; i++) {
      final suffix = suffixRules[i];
      branches.add(
        suffix == null
            ? props[i].pairWithKey
            : '${props[i].pairWithKey} $suffix',
      );
    }
    return '${_gbnfLiteral('{')} (${branches.join(' | ')})? '
        '${_gbnfLiteral('}')}';
  }

  String _compileArrayBody(
    Map<String, Object?> schema, {
    required String nameHint,
    required String path,
    required Set<Map<String, Object?>> activeNodes,
  }) {
    final rawItems = schema['items'];
    if (rawItems is! Map<String, Object?>) {
      throw SchemaCompilationException(
        'Array schema must define an "items" Map<String, Object?> schema.',
        path: path,
      );
    }

    final rawMinItems = schema['minItems'];
    var minItems = 0;
    if (rawMinItems != null) {
      if (rawMinItems is! int || rawMinItems < 0) {
        throw SchemaCompilationException(
          '"minItems" must be a non-negative integer, got "$rawMinItems".',
          path: path,
        );
      }
      if (rawMinItems > _maxRepetitionBound) {
        throw SchemaCompilationException(
          '"minItems" ($rawMinItems) exceeds maximum supported bound '
          '($_maxRepetitionBound).',
          path: path,
        );
      }
      minItems = rawMinItems;
    }

    final rawMaxItems = schema['maxItems'];
    int? maxItems;
    if (rawMaxItems != null) {
      if (rawMaxItems is! int || rawMaxItems < 0) {
        throw SchemaCompilationException(
          '"maxItems" must be a non-negative integer, got "$rawMaxItems".',
          path: path,
        );
      }
      if (rawMaxItems > _maxRepetitionBound) {
        throw SchemaCompilationException(
          '"maxItems" ($rawMaxItems) exceeds maximum supported bound '
          '($_maxRepetitionBound).',
          path: path,
        );
      }
      if (rawMaxItems < minItems) {
        throw SchemaCompilationException(
          '"maxItems" ($rawMaxItems) must be >= "minItems" ($minItems).',
          path: path,
        );
      }
      maxItems = rawMaxItems;
    }

    if (maxItems == 0) {
      // Validate the item schema in an isolated session so no unreachable item
      // rules or unused primitives leak into the emitted grammar.
      _CompileSession()._compileNode(
        rawItems,
        nameHint: '$nameHint-item',
        path: '$path[]',
        activeNodes: activeNodes,
      );
      return '${_gbnfLiteral('[')} ${_gbnfLiteral(']')}';
    }

    final itemExpr = _compileNode(
      rawItems,
      nameHint: '$nameHint-item',
      path: '$path[]',
      activeNodes: activeNodes,
    );
    final itemRule = _defineRule('$nameHint-item', itemExpr);

    if (minItems == 0) {
      if (maxItems == null) {
        return '${_gbnfLiteral('[')} '
            '($itemRule (${_gbnfLiteral(',')} $itemRule)*)? '
            '${_gbnfLiteral(']')}';
      }
      final tail = _buildOptionalArrayTail(itemRule, maxItems - 1);
      final body = tail.isEmpty ? '($itemRule)?' : '($itemRule $tail)?';
      return '${_gbnfLiteral('[')} $body ${_gbnfLiteral(']')}';
    }

    final parts = <String>[_gbnfLiteral('['), itemRule];
    for (var i = 1; i < minItems; i++) {
      parts
        ..add(_gbnfLiteral(','))
        ..add(itemRule);
    }
    if (maxItems == null) {
      parts.add('(${_gbnfLiteral(',')} $itemRule)*');
    } else {
      final tail = _buildOptionalArrayTail(itemRule, maxItems - minItems);
      if (tail.isNotEmpty) {
        parts.add(tail);
      }
    }
    parts.add(_gbnfLiteral(']'));
    return parts.join(' ');
  }

  String _buildOptionalArrayTail(String itemRule, int optionalCount) {
    if (optionalCount <= 0) {
      return '';
    }
    var tail = '';
    for (var i = 0; i < optionalCount; i++) {
      final commaItem = '${_gbnfLiteral(',')} $itemRule';
      tail = tail.isEmpty ? '($commaItem)?' : '($commaItem $tail)?';
    }
    return tail;
  }

  String _compileStringBody(
    Map<String, Object?> schema, {
    required String path,
  }) {
    final hasEnum = schema.containsKey('enum');
    final hasPattern = schema.containsKey('pattern');
    if (hasEnum && hasPattern) {
      throw SchemaCompilationException(
        'String schema cannot combine "enum" and "pattern".',
        path: path,
      );
    }

    if (hasEnum) {
      final rawEnum = schema['enum'];
      if (rawEnum is! List<Object?> || rawEnum.isEmpty) {
        throw SchemaCompilationException(
          '"enum" must be a non-empty list of strings.',
          path: path,
        );
      }
      final alternatives = <String>[];
      for (var i = 0; i < rawEnum.length; i++) {
        final item = rawEnum[i];
        if (item is! String) {
          throw SchemaCompilationException(
            'String enum entry at index $i must be a string, got "$item".',
            path: path,
          );
        }
        _assertNoControlChars(item, '$path.enum[$i]');
        alternatives.add(_gbnfLiteral('"${_escapeJsonAndGbnfLiteral(item)}"'));
      }
      return alternatives.length == 1
          ? alternatives.first
          : '(${alternatives.join(' | ')})';
    }

    if (hasPattern) {
      final rawPattern = schema['pattern'];
      if (rawPattern is! String || rawPattern.isEmpty) {
        throw SchemaCompilationException(
          '"pattern" must be a non-empty string.',
          path: path,
        );
      }
      _assertNoControlChars(rawPattern, '$path.pattern');
      final body = _RegexToGbnfTranslator(
        rawPattern,
        path: '$path.pattern',
        maxRepetition: _maxRepetitionBound,
      ).translate();
      final quote = _gbnfLiteral('"');
      return '$quote $body $quote';
    }

    final quote = _gbnfLiteral('"');
    final rawMinLength = schema['minLength'];
    final rawMaxLength = schema['maxLength'];
    var minLength = 0;
    int? maxLength;

    if (rawMinLength != null) {
      if (rawMinLength is! int || rawMinLength < 0) {
        throw SchemaCompilationException(
          '"minLength" must be a non-negative integer, got "$rawMinLength".',
          path: path,
        );
      }
      minLength = rawMinLength;
    }
    if (rawMaxLength != null) {
      if (rawMaxLength is! int || rawMaxLength < 0) {
        throw SchemaCompilationException(
          '"maxLength" must be a non-negative integer, got "$rawMaxLength".',
          path: path,
        );
      }
      if (rawMaxLength < minLength) {
        throw SchemaCompilationException(
          '"maxLength" ($rawMaxLength) must be >= "minLength" ($minLength).',
          path: path,
        );
      }
      maxLength = rawMaxLength;
    }

    if (maxLength != null && maxLength <= _maxStringLengthBound) {
      if (maxLength == 0) {
        return _gbnfLiteral('""');
      }
      final ch = _usePrimitive(safeCharRule);
      final parts = <String>[
        for (var i = 0; i < minLength; i++) ch,
        for (var i = minLength; i < maxLength; i++) '$ch?',
      ];
      return '$quote ${parts.join(' ')} $quote';
    }

    if (minLength > 0 &&
        maxLength == null &&
        minLength <= _maxStringLengthBound) {
      final ch = _usePrimitive(safeCharRule);
      final parts = <String>[
        for (var i = 0; i < minLength; i++) ch,
        '$ch*',
      ];
      return '$quote ${parts.join(' ')} $quote';
    }

    return '$quote ${_usePrimitive(safeStrRule)} $quote';
  }

  String _compileIntegerBody(
    Map<String, Object?> schema, {
    required String path,
  }) {
    final rawMinimum = schema['minimum'];
    final rawMaximum = schema['maximum'];
    if (rawMinimum != null && rawMinimum is! int) {
      throw SchemaCompilationException(
        '"minimum" must be an integer, got "$rawMinimum".',
        path: path,
      );
    }
    if (rawMaximum != null && rawMaximum is! int) {
      throw SchemaCompilationException(
        '"maximum" must be an integer, got "$rawMaximum".',
        path: path,
      );
    }
    if (rawMinimum is int && rawMaximum is int && rawMaximum < rawMinimum) {
      throw SchemaCompilationException(
        '"maximum" ($rawMaximum) must be >= "minimum" ($rawMinimum).',
        path: path,
      );
    }
    if (rawMinimum is int && rawMinimum >= 1) {
      return _usePrimitive(posIntRule);
    }
    if (rawMinimum == 0) {
      return _usePrimitive(nonNegIntRule);
    }
    return _usePrimitive(intRule);
  }

  String _compileNumberBody(
    Map<String, Object?> schema, {
    required String path,
  }) {
    final rawMinimum = schema['minimum'];
    final rawMaximum = schema['maximum'];
    if (rawMinimum != null && (rawMinimum is! num || !rawMinimum.isFinite)) {
      throw SchemaCompilationException(
        '"minimum" must be a finite number, got "$rawMinimum".',
        path: path,
      );
    }
    if (rawMaximum != null && (rawMaximum is! num || !rawMaximum.isFinite)) {
      throw SchemaCompilationException(
        '"maximum" must be a finite number, got "$rawMaximum".',
        path: path,
      );
    }
    if (rawMinimum is num && rawMaximum is num && rawMaximum < rawMinimum) {
      throw SchemaCompilationException(
        '"maximum" ($rawMaximum) must be >= "minimum" ($rawMinimum).',
        path: path,
      );
    }
    return _usePrimitive(numRule);
  }

  Set<String> _parseRequired(
    Object? rawRequired,
    Map<String, Map<String, Object?>> properties,
    String path,
  ) {
    if (rawRequired == null) {
      return const <String>{};
    }
    if (rawRequired is! List<Object?>) {
      throw SchemaCompilationException(
        '"required" must be a list of property name strings.',
        path: path,
      );
    }
    final result = <String>{};
    for (final item in rawRequired) {
      if (item is! String) {
        throw SchemaCompilationException(
          '"required" entries must be strings, got "$item".',
          path: path,
        );
      }
      if (!properties.containsKey(item)) {
        throw SchemaCompilationException(
          'Required property "$item" is not declared in "properties".',
          path: path,
        );
      }
      result.add(item);
    }
    return result;
  }

  void _validateCommonKeywords(
    Map<String, Object?> schema,
    String path,
    Set<Map<String, Object?>> activeNodes,
  ) {
    if (activeNodes.contains(schema)) {
      throw SchemaCompilationException(
        'Unbounded recursive schema detected.',
        path: path,
      );
    }
    for (final key in schema.keys) {
      if (_unsupportedKeywords.contains(key)) {
        throw SchemaCompilationException(
          'Unsupported JSON Schema keyword "$key".',
          path: path,
        );
      }
    }
  }

  String _defineRule(String hint, String expression) {
    final name = allocateRuleName(hint);
    addRule(name, expression);
    return name;
  }

  String _usePrimitive(String name) {
    usedPrimitives.add(name);
    return name;
  }

  String formatActionSip(ActionSchema action) {
    final rawProps = action.parametersSchema['properties'];
    final rawRequired = action.parametersSchema['required'];
    final requiredSet = <String>{
      if (rawRequired is List<Object?>)
        for (final item in rawRequired)
          if (item is String) item,
    };

    final paramSignatures = <String>[];
    if (rawProps is Map<Object?, Object?>) {
      for (final entry in rawProps.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is Map<String, Object?>) {
          final optionalMark = requiredSet.contains(key) ? '' : '?';
          paramSignatures.add('$key$optionalMark:${_formatTypeSip(value)}');
        }
      }
    }

    final cleanDescription = action.description.trim();
    final descSuffix = cleanDescription.isEmpty ? '' : ': $cleanDescription';
    return '- ${action.name}(${paramSignatures.join(',')})$descSuffix';
  }

  String _formatTypeSip(Map<String, Object?> schema) {
    final type = schema['type'];
    return switch (type) {
      'string' => _formatStringSip(schema),
      'integer' => _formatIntegerSip(schema),
      'number' => _formatNumberSip(schema),
      'boolean' => 'bool',
      'array' => _formatArraySip(schema),
      'object' => _formatObjectSip(schema),
      _ => '$type',
    };
  }

  String _formatStringSip(Map<String, Object?> schema) {
    final rawEnum = schema['enum'];
    if (rawEnum is List<Object?>) {
      return rawEnum.map((e) => '"$e"').join('|');
    }
    final rawPattern = schema['pattern'];
    if (rawPattern is String) {
      return 'str(/$rawPattern/)';
    }
    final minLength = schema['minLength'];
    final maxLength = schema['maxLength'];
    if (minLength is int || maxLength is int) {
      final bounds = <String>[
        if (minLength is int) 'min=$minLength',
        if (maxLength is int) 'max=$maxLength',
      ];
      return 'str(${bounds.join(',')})';
    }
    return 'str';
  }

  String _formatIntegerSip(Map<String, Object?> schema) {
    final minimum = schema['minimum'];
    final maximum = schema['maximum'];
    if (minimum is int && maximum is int) {
      return 'int[$minimum..$maximum]';
    }
    if (minimum is int) {
      return 'int>=$minimum';
    }
    if (maximum is int) {
      return 'int<=$maximum';
    }
    return 'int';
  }

  String _formatNumberSip(Map<String, Object?> schema) {
    final minimum = schema['minimum'];
    final maximum = schema['maximum'];
    if (minimum is num && maximum is num) {
      return 'num[$minimum..$maximum]';
    }
    if (minimum is num) {
      return 'num>=$minimum';
    }
    if (maximum is num) {
      return 'num<=$maximum';
    }
    return 'num';
  }

  String _formatArraySip(Map<String, Object?> schema) {
    final rawItems = schema['items'];
    final itemSig =
        rawItems is Map<String, Object?> ? _formatTypeSip(rawItems) : 'unknown';
    final bounds = <String>[];
    final minItems = schema['minItems'];
    if (minItems is int && minItems > 0) {
      bounds.add('min=$minItems');
    }
    final maxItems = schema['maxItems'];
    if (maxItems is int) {
      bounds.add('max=$maxItems');
    }
    if (bounds.isEmpty) {
      return 'array<$itemSig>';
    }
    return 'array<$itemSig,${bounds.join(',')}>';
  }

  String _formatObjectSip(Map<String, Object?> schema) {
    final rawProps = schema['properties'];
    final rawRequired = schema['required'];
    final requiredSet = <String>{
      if (rawRequired is List<Object?>)
        for (final item in rawRequired)
          if (item is String) item,
    };
    if (rawProps is! Map<Object?, Object?> || rawProps.isEmpty) {
      return '{}';
    }
    final fields = <String>[];
    for (final entry in rawProps.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is String && value is Map<String, Object?>) {
        final optionalMark = requiredSet.contains(key) ? '' : '?';
        fields.add('$key$optionalMark:${_formatTypeSip(value)}');
      }
    }
    return '{${fields.join(',')}}';
  }
}

final class _CompiledProperty {
  const _CompiledProperty({
    required this.name,
    required this.pairWithKey,
    required this.isRequired,
  });

  final String name;
  final String pairWithKey;
  final bool isRequired;
}

/// Translates a bounded subset of regular expression patterns into GBNF
/// fragments compatible with stock `llama.cpp`.
///
/// Supports anchors (`^` at start, `$` at end), grouping `(...)` and `(?:...)`,
/// alternation `|`, character classes `[...]`, shorthands (`\d`, `\w`, `\s`),
/// `.` (excluding `"`, `\`, and control chars), escaped literals, and
/// quantifiers `?`, `*`, `+`, `{n}`, `{n,}`, `{n,m}` (expanded for universal
/// `llama.cpp` compatibility).
class _RegexToGbnfTranslator {
  _RegexToGbnfTranslator(
    String rawPattern, {
    required this.path,
    required this.maxRepetition,
  }) : _pattern = _stripOuterAnchors(rawPattern);

  final String _pattern;
  final String path;
  final int maxRepetition;
  int _index = 0;

  static String _stripOuterAnchors(String raw) {
    var result = raw;
    if (result.startsWith('^')) {
      result = result.substring(1);
    }
    if (result.endsWith(r'$') && !_isEscaped(result, result.length - 1)) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  static bool _isEscaped(String source, int index) {
    var backslashes = 0;
    for (var i = index - 1; i >= 0 && source[i] == r'\'; i--) {
      backslashes++;
    }
    return backslashes.isOdd;
  }

  String translate() {
    if (_pattern.isEmpty) {
      throw SchemaCompilationException(
        'Regex pattern matches nothing after stripping anchors.',
        path: path,
      );
    }
    final expr = _parseAlternation();
    if (_index < _pattern.length) {
      throw SchemaCompilationException(
        'Unexpected character "${_pattern[_index]}" at index $_index in '
        'pattern "$_pattern".',
        path: path,
      );
    }
    return expr;
  }

  String _parseAlternation() {
    final branches = <String>[_parseSequence()];
    while (_index < _pattern.length && _pattern[_index] == '|') {
      _index++;
      branches.add(_parseSequence());
    }
    return branches.length == 1 ? branches.first : branches.join(' | ');
  }

  String _parseSequence() {
    final terms = <String>[];
    final literalBuffer = StringBuffer();

    void flushLiteral() {
      if (literalBuffer.isNotEmpty) {
        final escaped = _escapeJsonAndGbnfLiteral(literalBuffer.toString());
        terms.add(_gbnfLiteral(escaped));
        literalBuffer.clear();
      }
    }

    while (_index < _pattern.length) {
      final ch = _pattern[_index];
      if (ch == '|' || ch == ')') {
        break;
      }
      if (ch == '^' || ch == r'$') {
        throw SchemaCompilationException(
          'Unsupported anchor "$ch" inside pattern "$_pattern".',
          path: path,
        );
      }

      if (ch == '(' || ch == '[' || ch == '.' || ch == r'\') {
        final atom = _parseAtom();
        final quantifier = _parseQuantifier();
        if (quantifier == null) {
          if (atom.isSingleLiteral) {
            literalBuffer.write(atom.rawLiteral);
          } else {
            flushLiteral();
            terms.add(atom.gbnf);
          }
        } else {
          flushLiteral();
          terms.add(_applyQuantifier(atom.gbnf, quantifier));
        }
        continue;
      }

      if (ch == '?' || ch == '*' || ch == '+' || ch == '{') {
        throw SchemaCompilationException(
          'Dangling quantifier "$ch" at index $_index in pattern "$_pattern".',
          path: path,
        );
      }

      final nextQuantifier = _peekHasQuantifier(_index + 1);
      if (nextQuantifier) {
        flushLiteral();
        _index++;
        final quantifier = _parseQuantifier()!;
        final atom = _gbnfLiteral(_escapeJsonAndGbnfLiteral(ch));
        terms.add(_applyQuantifier(atom, quantifier));
      } else {
        literalBuffer.write(ch);
        _index++;
      }
    }

    flushLiteral();
    if (terms.isEmpty) {
      throw SchemaCompilationException(
        'Empty branch in pattern "$_pattern".',
        path: path,
      );
    }
    return terms.join(' ');
  }

  bool _peekHasQuantifier(int index) {
    if (index >= _pattern.length) {
      return false;
    }
    final ch = _pattern[index];
    return ch == '?' || ch == '*' || ch == '+' || ch == '{';
  }

  _RegexAtom _parseAtom() {
    final ch = _pattern[_index];
    if (ch == '(') {
      _index++;
      if (_index < _pattern.length && _pattern[_index] == '?') {
        if (_index + 1 < _pattern.length && _pattern[_index + 1] == ':') {
          _index += 2;
        } else {
          throw SchemaCompilationException(
            'Unsupported group construct in pattern "$_pattern".',
            path: path,
          );
        }
      }
      final inner = _parseAlternation();
      if (_index >= _pattern.length || _pattern[_index] != ')') {
        throw SchemaCompilationException(
          'Unclosed "(" in pattern "$_pattern".',
          path: path,
        );
      }
      _index++;
      return _RegexAtom.gbnf('($inner)');
    }

    if (ch == '[') {
      return _RegexAtom.gbnf(_parseCharClass());
    }

    if (ch == '.') {
      _index++;
      return _RegexAtom.gbnf(r'[^"\\\x00-\x1F]');
    }

    // ch == r'\'
    _index++;
    if (_index >= _pattern.length) {
      throw SchemaCompilationException(
        'Trailing backslash in pattern "$_pattern".',
        path: path,
      );
    }
    final escaped = _pattern[_index++];
    return switch (escaped) {
      'd' => _RegexAtom.gbnf('[0-9]'),
      'w' => _RegexAtom.gbnf('[A-Za-z0-9_]'),
      's' => _RegexAtom.gbnf('[ ]'),
      't' || 'n' || 'r' => throw SchemaCompilationException(
          'Control character escape "\\$escaped" is not allowed in JSON '
          'string patterns.',
          path: path,
        ),
      '0' ||
      '1' ||
      '2' ||
      '3' ||
      '4' ||
      '5' ||
      '6' ||
      '7' ||
      '8' ||
      '9' =>
        throw SchemaCompilationException(
          'Backreference "\\$escaped" is not supported in pattern "$_pattern".',
          path: path,
        ),
      _ => _RegexAtom.literal(escaped),
    };
  }

  String _parseCharClass() {
    final start = _index;
    _index++; // consume '['
    final buffer = StringBuffer('[');

    var isNegated = false;
    if (_index < _pattern.length && _pattern[_index] == '^') {
      isNegated = true;
      buffer.write('^');
      _index++;
    }

    var hasContent = false;
    var hasQuote = false;
    var hasBackslash = false;
    var hasControlRange = false;
    while (_index < _pattern.length) {
      final ch = _pattern[_index];
      if (ch == ']' && hasContent) {
        _index++;
        // Ensure negated character classes never emit unescaped quotes,
        // backslashes, or JSON control characters that would break JSON syntax.
        if (isNegated) {
          if (!hasQuote) {
            buffer.write(r'\"');
          }
          if (!hasBackslash) {
            buffer.write(r'\\');
          }
          if (!hasControlRange) {
            buffer.write(r'\x00-\x1F');
          }
        }
        buffer.write(']');
        return buffer.toString();
      }
      if (ch == r'\') {
        if (_index + 1 >= _pattern.length) {
          throw SchemaCompilationException(
            'Trailing backslash inside character class in "$_pattern".',
            path: path,
          );
        }
        final next = _pattern[_index + 1];
        if (next == 't' || next == 'n' || next == 'r') {
          throw SchemaCompilationException(
            'Control character escape "\\$next" is not allowed inside '
            'character class.',
            path: path,
          );
        }
        if (next == 'd') {
          buffer.write('0-9');
        } else if (next == 'w') {
          buffer.write('A-Za-z0-9_');
        } else {
          if (next == '"') {
            hasQuote = true;
          } else if (next == r'\') {
            hasBackslash = true;
          } else if (next == 'x' &&
              _pattern.substring(_index).startsWith(r'\x00-\x1F')) {
            hasControlRange = true;
          }
          buffer
            ..write(r'\')
            ..write(next);
        }
        _index += 2;
        hasContent = true;
        continue;
      }
      if (ch == '"') {
        hasQuote = true;
        buffer.write(r'\"');
      } else {
        buffer.write(ch);
      }
      _index++;
      hasContent = true;
    }

    throw SchemaCompilationException(
      'Unclosed "[" at index $start in pattern "$_pattern".',
      path: path,
    );
  }

  _Quantifier? _parseQuantifier() {
    if (_index >= _pattern.length) {
      return null;
    }
    final ch = _pattern[_index];
    if (ch == '?' || ch == '*' || ch == '+') {
      _index++;
      if (_index < _pattern.length && _pattern[_index] == '?') {
        throw SchemaCompilationException(
          'Lazy quantifier "$ch?" is not supported in pattern "$_pattern".',
          path: path,
        );
      }
      return switch (ch) {
        '?' => const _Quantifier.symbol('?'),
        '*' => const _Quantifier.symbol('*'),
        _ => const _Quantifier.symbol('+'),
      };
    }

    if (ch != '{') {
      return null;
    }

    final closeIndex = _pattern.indexOf('}', _index + 1);
    if (closeIndex == -1) {
      throw SchemaCompilationException(
        'Unclosed "{" quantifier in pattern "$_pattern".',
        path: path,
      );
    }

    final body = _pattern.substring(_index + 1, closeIndex);
    final match = RegExp(r'^(\d+)(?:,(\d*))?$').firstMatch(body);
    if (match == null) {
      throw SchemaCompilationException(
        'Invalid repetition quantifier "{$body}" in pattern "$_pattern".',
        path: path,
      );
    }

    final min = int.parse(match.group(1)!);
    final maxGroup = match.group(2);
    final int? max;
    if (maxGroup == null) {
      max = min;
    } else if (maxGroup.isEmpty) {
      max = null;
    } else {
      max = int.parse(maxGroup);
    }

    if (min > maxRepetition || (max != null && max > maxRepetition)) {
      throw SchemaCompilationException(
        'Repetition quantifier "{$body}" exceeds maximum supported bound '
        '($maxRepetition).',
        path: path,
      );
    }
    if (max != null && max < min) {
      throw SchemaCompilationException(
        'Invalid repetition quantifier "{$body}": max < min.',
        path: path,
      );
    }
    if (max == 0) {
      throw SchemaCompilationException(
        'Repetition quantifier "{$body}" matches zero characters.',
        path: path,
      );
    }

    _index = closeIndex + 1;
    if (_index < _pattern.length && _pattern[_index] == '?') {
      throw SchemaCompilationException(
        'Lazy quantifier "{$body}?" is not supported in pattern "$_pattern".',
        path: path,
      );
    }
    return _Quantifier.range(min, max);
  }

  String _applyQuantifier(String atom, _Quantifier quantifier) {
    final symbol = quantifier.symbol;
    if (symbol != null) {
      return '$atom$symbol';
    }

    final min = quantifier.min!;
    final max = quantifier.max;
    final parts = <String>[];
    for (var i = 0; i < min; i++) {
      parts.add(atom);
    }
    if (max == null) {
      if (min == 0) {
        parts.add('$atom*');
      } else {
        parts[parts.length - 1] = '$atom+';
      }
    } else {
      for (var i = min; i < max; i++) {
        parts.add('$atom?');
      }
    }
    return parts.join(' ');
  }
}

final class _RegexAtom {
  const _RegexAtom.gbnf(this.gbnf) : rawLiteral = null;

  _RegexAtom.literal(String literal)
      : rawLiteral = literal,
        gbnf = _gbnfLiteral(_escapeJsonAndGbnfLiteral(literal));

  final String gbnf;
  final String? rawLiteral;

  bool get isSingleLiteral => rawLiteral != null;
}

final class _Quantifier {
  const _Quantifier.symbol(this.symbol)
      : min = null,
        max = null;

  const _Quantifier.range(this.min, this.max) : symbol = null;

  final String? symbol;
  final int? min;
  final int? max;
}

String _toDashedLowercase(String input) {
  final buffer = StringBuffer();
  var previousWasDash = true;
  for (var i = 0; i < input.length; i++) {
    final code = input.codeUnitAt(i);
    final isUpper = code >= 0x41 && code <= 0x5A;
    final isLower = code >= 0x61 && code <= 0x7A;
    final isDigit = code >= 0x30 && code <= 0x39;
    if (isUpper) {
      buffer.writeCharCode(code + 32);
      previousWasDash = false;
    } else if (isLower || isDigit) {
      buffer.writeCharCode(code);
      previousWasDash = false;
    } else if (!previousWasDash) {
      buffer.write('-');
      previousWasDash = true;
    }
  }
  final result = buffer.toString();
  final trimmed =
      result.endsWith('-') ? result.substring(0, result.length - 1) : result;
  if (trimmed.isEmpty) {
    return '';
  }
  final firstCode = trimmed.codeUnitAt(0);
  if (firstCode >= 0x30 && firstCode <= 0x39) {
    return 'r-$trimmed';
  }
  return trimmed;
}

void _assertNoControlChars(String value, String path) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x20 || code == 0x7F) {
      throw SchemaCompilationException(
        'Unescaped control character (0x${code.toRadixString(16)}) is not '
        'allowed.',
        path: path,
      );
    }
  }
}

/// Escapes [value] for inclusion as a JSON string payload inside a GBNF
/// double-quoted literal.
String _escapeJsonAndGbnfLiteral(String value) {
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final ch = value[i];
    if (ch == r'\') {
      buffer.write(r'\\');
    } else if (ch == '"') {
      buffer.write(r'\"');
    } else {
      buffer.write(ch);
    }
  }
  return buffer.toString();
}

/// Wraps an already-escaped payload into a GBNF double-quoted string literal.
String _gbnfLiteral(String payload) {
  final buffer = StringBuffer('"');
  for (var i = 0; i < payload.length; i++) {
    final ch = payload[i];
    if (ch == r'\') {
      buffer.write(r'\\');
    } else if (ch == '"') {
      buffer.write(r'\"');
    } else {
      buffer.write(ch);
    }
  }
  buffer.write('"');
  return buffer.toString();
}
