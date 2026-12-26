import 'dart:convert';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

void main() {
  group('SchemaGbnfCompiler', () {
    const compiler = SchemaGbnfCompiler();

    test('compiles single-action screen and injects reject_action fallback',
        () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'set_count',
          description: 'Set the current item count.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'item': <String, Object?>{'type': 'string'},
              'count': <String, Object?>{'type': 'integer', 'minimum': 1},
            },
            'required': <String>['item', 'count'],
          },
        ),
      ];

      final compiled = compiler.compile('inventory_screen', actions);

      expect(compiled.screenId, equals('inventory_screen'));
      expect(
        compiled.allowedToolNames,
        equals(<String>['set_count', 'reject_action']),
      );
      expect(
        compiled.gbnf,
        contains('root ::= set-count | reject-action'),
      );
      expect(
        compiled.gbnf,
        contains(r'safe-str ::= [^"\\\x00-\x1F]+'),
      );
      expect(compiled.gbnf, contains('pos-int ::= [1-9][0-9]*'));
      expect(
        compiled.gbnf,
        contains(
          r'reject-action ::= "{\"tool\":\"reject_action\",\"args\":{}}"',
        ),
      );
      expect(
        compiled.systemPromptSchema,
        contains(
            '- set_count(item:str,count:int>=1): Set the current item count.'),
      );
      expect(compiled.systemPromptSchema, contains('- reject_action():'));
      _assertValidGbnf(compiled.gbnf);
    });

    test('does not duplicate reject_action when caller already supplies it',
        () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'reject_action',
          description: 'Custom reject handler.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'reason': <String, Object?>{'type': 'string'},
            },
          },
        ),
      ];

      final compiled = compiler.compile('fallback_screen', actions);

      expect(compiled.allowedToolNames, equals(<String>['reject_action']));
      expect(
        compiled.gbnf,
        contains('root ::= reject-action'),
      );
      expect(compiled.gbnf, contains(r'\"reason\":'));
      expect(compiled.systemPromptSchema, contains('Custom reject handler.'));
      _assertValidGbnf(compiled.gbnf);
    });

    test(
        'compiles optional fields with mixed required and all-optional objects',
        () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'mixed_action',
          description: 'Leading optional, required, trailing optional.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'lead_opt': <String, Object?>{'type': 'boolean'},
              'target': <String, Object?>{'type': 'string'},
              'trail_opt': <String, Object?>{'type': 'integer'},
            },
            'required': <String>['target'],
          },
        ),
        ActionSchema(
          name: 'all_optional',
          description: 'Three optional fields.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'alpha': <String, Object?>{'type': 'string'},
              'beta': <String, Object?>{'type': 'boolean'},
              'gamma': <String, Object?>{'type': 'integer', 'minimum': 0},
            },
          },
        ),
      ];

      final compiled = compiler.compile('options_screen', actions);

      expect(compiled.gbnf, contains('bool ::= "true" | "false"'));
      expect(compiled.gbnf, contains('int ::= "-"? ("0" | [1-9][0-9]*)'));
      expect(compiled.gbnf, contains('non-neg-int ::= "0" | [1-9][0-9]*'));
      expect(
        compiled.gbnf,
        contains('mixed-action ::= '),
      );
      expect(
        compiled.gbnf,
        contains('all-optional ::= '),
      );
      expect(
        compiled.systemPromptSchema,
        contains(
          '- mixed_action(lead_opt?:bool,target:str,trail_opt?:int)',
        ),
      );
      expect(
        compiled.systemPromptSchema,
        contains(
          '- all_optional(alpha?:str,beta?:bool,gamma?:int>=0)',
        ),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test('compiles single optional field without unnecessary suffix rules', () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'toggle_note',
          description: 'Optional single note.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'note': <String, Object?>{'type': 'string'},
            },
          },
        ),
      ];

      final compiled = compiler.compile('note_screen', actions);

      expect(compiled.gbnf, isNot(contains('after-')));
      _assertValidGbnf(compiled.gbnf);
    });

    test('compiles string enum preserving Turkish UTF-8 diacritics', () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'set_category',
          description: 'Pick category.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'category': <String, Object?>{
                'type': 'string',
                'enum': <String>['soğuk', 'sıcak', 'çiğ', 'İSTANBUL'],
              },
              'mode': <String, Object?>{
                'type': 'string',
                'enum': <String>['single'],
              },
            },
            'required': <String>['category', 'mode'],
          },
        ),
      ];

      final compiled = compiler.compile('turkish_screen', actions);

      expect(compiled.gbnf, contains(r'\"soğuk\"'));
      expect(compiled.gbnf, contains(r'\"sıcak\"'));
      expect(compiled.gbnf, contains(r'\"çiğ\"'));
      expect(compiled.gbnf, contains(r'\"İSTANBUL\"'));
      expect(
        compiled.systemPromptSchema,
        contains('category:"soğuk"|"sıcak"|"çiğ"|"İSTANBUL"'),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test('compiles regex pattern rules for seat/location codes', () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'select_location',
          description: 'Select seat or location code.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'seat': <String, Object?>{
                'type': 'string',
                'pattern': r'^[0-9]{1,2}[A-F]$',
              },
              'zone': <String, Object?>{
                'type': 'string',
                'pattern': r'^(ZONE_A|ZONE_B|BAY_2)$',
              },
              'tag': <String, Object?>{
                'type': 'string',
                'pattern': r'^\d{2}-[A-Za-z]+$',
              },
            },
            'required': <String>['seat', 'zone'],
          },
        ),
      ];

      final compiled = compiler.compile('location_screen', actions);

      expect(compiled.gbnf, contains('[0-9] [0-9]? [A-F]'));
      expect(compiled.gbnf, contains('("ZONE_A" | "ZONE_B" | "BAY_2")'));
      expect(compiled.gbnf, contains('[0-9] [0-9] "-" [A-Za-z]+'));
      expect(
        compiled.systemPromptSchema,
        contains(r'seat:str(/^[0-9]{1,2}[A-F]$/)'),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test('compiles nested multi-seat create_order arrays with minItems', () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'create_order',
          description: 'Create an order across one or more seats.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'orders': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'items': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'seat': <String, Object?>{
                      'type': 'string',
                      'pattern': r'^[0-9]{1,2}[A-F]$',
                    },
                    'items': <String, Object?>{
                      'type': 'array',
                      'minItems': 1,
                      'items': <String, Object?>{
                        'type': 'object',
                        'properties': <String, Object?>{
                          'item_name': <String, Object?>{'type': 'string'},
                          'quantity': <String, Object?>{
                            'type': 'integer',
                            'minimum': 1,
                          },
                        },
                        'required': <String>['item_name', 'quantity'],
                      },
                    },
                  },
                  'required': <String>['seat', 'items'],
                },
              },
              'note': <String, Object?>{'type': 'string'},
            },
            'required': <String>['orders'],
          },
        ),
      ];

      final compiled = compiler.compile('order_screen', actions);

      expect(compiled.gbnf, contains('create-order-orders-item ::= '));
      expect(
        compiled.gbnf,
        contains('create-order-orders-item-items-item ::= '),
      );
      expect(compiled.gbnf, contains('pos-int'));
      expect(compiled.gbnf, contains(r'safe-str ::= [^"\\\x00-\x1F]+'));
      expect(
        compiled.systemPromptSchema,
        contains(r'orders:array<{seat:str(/^[0-9]{1,2}[A-F]$/),items:array<'),
      );
      _assertValidGbnf(compiled.gbnf);

      // Verify the intended compact JSON payload parses cleanly with no
      // extraneous whitespace.
      final sampleJson = jsonDecode(
        '{"tool":"create_order","args":{"orders":[{"seat":"14A",'
        '"items":[{"item_name":"çay","quantity":2}]}]}}',
      ) as Map<String, Object?>;
      expect(sampleJson['tool'], equals('create_order'));
    });

    test('fails fast on unsupported JSON Schema keywords', () {
      const unsupportedSchemas = <Map<String, Object?>>[
        <String, Object?>{
          'type': 'object',
          'oneOf': <Object?>[],
        },
        <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'x': <String, Object?>{'anyOf': <Object?>[]},
          },
        },
        <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'x': <String, Object?>{r'$ref': '#/definitions/item'},
          },
        },
        <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'x': <String, Object?>{'allOf': <Object?>[]},
          },
        },
        <String, Object?>{
          'type': 'object',
          'additionalProperties': true,
        },
        <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'empty_val': <String, Object?>{'type': 'null'},
          },
        },
      ];

      for (final schema in unsupportedSchemas) {
        expect(
          () => compiler.compile(
            'bad_screen',
            <ActionSchema>[
              ActionSchema(
                name: 'bad_action',
                description: 'Invalid schema.',
                parametersSchema: schema,
              ),
            ],
          ),
          throwsA(isA<SchemaCompilationException>()),
          reason: 'Expected rejection for schema: $schema',
        );
      }
    });

    test('fails fast on unbounded recursive Dart schema graphs', () {
      final recursive = <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      };
      final props = recursive['properties']! as Map<String, Object?>;
      props['self'] = recursive;

      expect(
        () => compiler.compile(
          'recursive_screen',
          <ActionSchema>[
            ActionSchema(
              name: 'recurse',
              description: 'Unbounded self reference.',
              parametersSchema: recursive,
            ),
          ],
        ),
        throwsA(isA<SchemaCompilationException>()),
      );
    });

    test('fails fast on blank screenId, duplicate names, and invalid rules',
        () {
      expect(
        () => compiler.compile('   ', const <ActionSchema>[]),
        throwsArgumentError,
      );

      expect(
        () => compiler.compile(
          'dup_screen',
          const <ActionSchema>[
            ActionSchema(
              name: 'ping',
              description: 'One.',
              parametersSchema: <String, Object?>{'type': 'object'},
            ),
            ActionSchema(
              name: 'ping',
              description: 'Two.',
              parametersSchema: <String, Object?>{'type': 'object'},
            ),
          ],
        ),
        throwsA(isA<SchemaCompilationException>()),
      );

      expect(
        () => compiler.compile(
          'missing_req',
          const <ActionSchema>[
            ActionSchema(
              name: 'bad_req',
              description: 'Required field absent from properties.',
              parametersSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'a': <String, Object?>{'type': 'string'},
                },
                'required': <String>['b'],
              },
            ),
          ],
        ),
        throwsA(isA<SchemaCompilationException>()),
      );

      expect(
        () => compiler.compile(
          'ctrl_enum',
          const <ActionSchema>[
            ActionSchema(
              name: 'bad_enum',
              description: 'Control character in enum.',
              parametersSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'v': <String, Object?>{
                    'type': 'string',
                    'enum': <String>['ok\nbad'],
                  },
                },
              },
            ),
          ],
        ),
        throwsA(isA<SchemaCompilationException>()),
      );

      expect(
        () => compiler.compile(
          'bad_pattern',
          const <ActionSchema>[
            ActionSchema(
              name: 'bad_pat',
              description: 'Unbounded huge repetition.',
              parametersSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'code': <String, Object?>{
                    'type': 'string',
                    'pattern': r'^[A-Z]{1,999}$',
                  },
                },
              },
            ),
          ],
        ),
        throwsA(isA<SchemaCompilationException>()),
      );
    });

    test('deduplicates colliding dashed-lowercase rule names safely', () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'do_action',
          description: 'Underscore variant.',
          parametersSchema: <String, Object?>{'type': 'object'},
        ),
        ActionSchema(
          name: 'do-action',
          description: 'Dash variant.',
          parametersSchema: <String, Object?>{'type': 'object'},
        ),
        ActionSchema(
          name: 'int',
          description: 'Matches primitive name.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'value': <String, Object?>{'type': 'integer'},
            },
            'required': <String>['value'],
          },
        ),
      ];

      final compiled = compiler.compile('collision_screen', actions);
      expect(
        compiled.allowedToolNames,
        equals(<String>['do_action', 'do-action', 'int', 'reject_action']),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test('compiles empty action list to reject_action only', () {
      final compiled = compiler.compile('empty_screen', const <ActionSchema>[]);

      expect(compiled.allowedToolNames, equals(<String>['reject_action']));
      expect(compiled.gbnf, contains('root ::= reject-action'));
      expect(
        compiled.gbnf,
        contains(
          r'reject-action ::= "{\"tool\":\"reject_action\",\"args\":{}}"',
        ),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test(
        'escapes quotes and backslashes in enum literals and minItems 0 arrays',
        () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'tag_items',
          description: 'Tag optional list of items.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'label': <String, Object?>{
                'type': 'string',
                'enum': <String>[r'a"b', r'c\d'],
              },
              'tags': <String, Object?>{
                'type': 'array',
                'minItems': 0,
                'items': <String, Object?>{'type': 'string'},
              },
            },
            'required': <String>['label'],
          },
        ),
      ];

      final compiled = compiler.compile('escape_screen', actions);

      expect(compiled.gbnf, contains(r'"\"a\\\"b\""'));
      expect(compiled.gbnf, contains(r'"\"c\\\\d\""'));
      expect(
        compiled.gbnf,
        contains(
          'tag-items-tags ::= "[" (tag-items-tags-item ("," tag-items-tags-item)*)? "]"',
        ),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test('compiles array schemas with maxItems bounds and formats SIP', () {
      const actions = <ActionSchema>[
        ActionSchema(
          name: 'bounded_arrays',
          description: 'Test maxItems boundary encodings.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'empty_only': <String, Object?>{
                'type': 'array',
                'maxItems': 0,
                'items': <String, Object?>{'type': 'string'},
              },
              'exact_two': <String, Object?>{
                'type': 'array',
                'minItems': 2,
                'maxItems': 2,
                'items': <String, Object?>{'type': 'boolean'},
              },
              'zero_to_three': <String, Object?>{
                'type': 'array',
                'maxItems': 3,
                'items': <String, Object?>{'type': 'integer', 'minimum': 1},
              },
              'one_to_four': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'maxItems': 4,
                'items': <String, Object?>{'type': 'string'},
              },
              'up_to_limit': <String, Object?>{
                'type': 'array',
                'maxItems': 32,
                'items': <String, Object?>{'type': 'boolean'},
              },
            },
          },
        ),
      ];

      final compiled = compiler.compile('max_items_screen', actions);

      expect(
        compiled.gbnf,
        contains('bounded-arrays-empty-only ::= "[" "]"'),
      );
      expect(
        compiled.gbnf,
        isNot(contains('bounded-arrays-empty-only-item')),
      );
      expect(
        compiled.gbnf,
        contains(
          'bounded-arrays-exact-two ::= "[" bounded-arrays-exact-two-item '
          '"," bounded-arrays-exact-two-item "]"',
        ),
      );
      expect(
        compiled.gbnf,
        contains(
          'bounded-arrays-zero-to-three ::= "[" '
          '(bounded-arrays-zero-to-three-item '
          '("," bounded-arrays-zero-to-three-item '
          '("," bounded-arrays-zero-to-three-item)?)?)? "]"',
        ),
      );
      expect(
        compiled.gbnf,
        contains(
          'bounded-arrays-one-to-four ::= "[" bounded-arrays-one-to-four-item '
          '("," bounded-arrays-one-to-four-item '
          '("," bounded-arrays-one-to-four-item '
          '("," bounded-arrays-one-to-four-item)?)?)? "]"',
        ),
      );
      expect(
        compiled.systemPromptSchema,
        contains('empty_only?:array<str,max=0>'),
      );
      expect(
        compiled.systemPromptSchema,
        contains('exact_two?:array<bool,min=2,max=2>'),
      );
      expect(
        compiled.systemPromptSchema,
        contains('zero_to_three?:array<int>=1,max=3>'),
      );
      expect(
        compiled.systemPromptSchema,
        contains('one_to_four?:array<str,min=1,max=4>'),
      );
      expect(
        compiled.systemPromptSchema,
        contains('up_to_limit?:array<bool,max=32>'),
      );
      _assertValidGbnf(compiled.gbnf);
    });

    test('fails fast on invalid or contradictory maxItems values', () {
      final invalidCases = <Map<String, Object?>>[
        <String, Object?>{
          'type': 'array',
          'minItems': 3,
          'maxItems': 2,
          'items': <String, Object?>{'type': 'string'},
        },
        <String, Object?>{
          'type': 'array',
          'maxItems': 33,
          'items': <String, Object?>{'type': 'string'},
        },
        <String, Object?>{
          'type': 'array',
          'maxItems': -1,
          'items': <String, Object?>{'type': 'string'},
        },
        <String, Object?>{
          'type': 'array',
          'maxItems': '4',
          'items': <String, Object?>{'type': 'string'},
        },
        <String, Object?>{
          'type': 'array',
          'maxItems': 0,
          'items': <String, Object?>{'type': 'null'},
        },
      ];

      for (final arraySchema in invalidCases) {
        expect(
          () => compiler.compile(
            'invalid_max_items',
            <ActionSchema>[
              ActionSchema(
                name: 'bad_array',
                description: 'Invalid maxItems array.',
                parametersSchema: <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'items': arraySchema,
                  },
                },
              ),
            ],
          ),
          throwsA(
            isA<SchemaCompilationException>().having(
              (SchemaCompilationException e) => e.path,
              'path',
              startsWith('bad_array.items'),
            ),
          ),
          reason: 'Expected SchemaCompilationException for $arraySchema',
        );
      }
    });

    test('compiles complex screen well within latency budget (< 50 ms)', () {
      final actions = List<ActionSchema>.generate(
        8,
        (i) => ActionSchema(
          name: 'action_$i',
          description: 'Synthetic action $i for compilation latency test.',
          parametersSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'code': <String, Object?>{
                'type': 'string',
                'pattern': r'^[0-9]{1,2}[A-F]$',
              },
              'mode': <String, Object?>{
                'type': 'string',
                'enum': <String>['add', 'remove', 'güncelle'],
              },
              'entries': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'items': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'label': <String, Object?>{'type': 'string'},
                    'qty': <String, Object?>{'type': 'integer', 'minimum': 1},
                    'urgent': <String, Object?>{'type': 'boolean'},
                  },
                  'required': <String>['label', 'qty'],
                },
              },
            },
            'required': <String>['code', 'entries'],
          },
        ),
      );

      final stopwatch = Stopwatch()..start();
      final compiled = compiler.compile('latency_screen', actions);
      stopwatch.stop();

      expect(stopwatch.elapsedMilliseconds, lessThan(50));
      _assertValidGbnf(compiled.gbnf);
    });
  });
}

/// Lightweight GBNF syntax & integrity self-check verifying:
/// - every rule name matches `^[a-z][a-z0-9-]*$` and is unique
/// - no unescaped ASCII control characters anywhere in rule lines
/// - balanced `"..."` quotes, `[...]` char classes, and `(...)` groups
/// - every referenced rule is defined and every defined rule is reachable from
///   `root`
/// - generated JSON literal punctuation has no extraneous whitespace
void _assertValidGbnf(String gbnf) {
  final ruleDefs = <String, String>{};
  final ruleNamePattern = RegExp(r'^[a-z][a-z0-9-]*$');

  for (final rawLine in gbnf.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }

    for (var i = 0; i < line.length; i++) {
      final code = line.codeUnitAt(i);
      expect(
        code >= 0x20 && code != 0x7F,
        isTrue,
        reason: 'Unexpected control char 0x${code.toRadixString(16)} in: $line',
      );
    }

    final sepIndex = line.indexOf(' ::= ');
    expect(
      sepIndex,
      greaterThan(0),
      reason: 'Missing " ::= " separator in line: $line',
    );
    final name = line.substring(0, sepIndex);
    final rhs = line.substring(sepIndex + 5);

    expect(
      ruleNamePattern.hasMatch(name),
      isTrue,
      reason: 'Rule name "$name" must be dashed-lowercase.',
    );
    expect(
      ruleDefs.containsKey(name),
      isFalse,
      reason: 'Duplicate rule definition "$name".',
    );
    expect(rhs.isNotEmpty, isTrue, reason: 'Empty RHS for rule "$name".');
    ruleDefs[name] = rhs;
  }

  expect(ruleDefs.containsKey('root'), isTrue, reason: 'Missing root rule.');

  final references = <String, Set<String>>{};
  for (final entry in ruleDefs.entries) {
    final refs = _extractAndValidateRhs(entry.key, entry.value);
    references[entry.key] = refs;
    for (final ref in refs) {
      expect(
        ruleDefs.containsKey(ref),
        isTrue,
        reason: 'Rule "${entry.key}" references undefined rule "$ref".',
      );
    }
  }

  // Verify reachability from root (no dead rules).
  final visited = <String>{};
  final stack = <String>['root'];
  while (stack.isNotEmpty) {
    final current = stack.removeLast();
    if (!visited.add(current)) {
      continue;
    }
    stack.addAll(references[current] ?? const <String>{});
  }

  expect(
    visited,
    equals(ruleDefs.keys.toSet()),
    reason:
        'Found unreachable rules: ${ruleDefs.keys.toSet().difference(visited)}',
  );
}

Set<String> _extractAndValidateRhs(String ruleName, String rhs) {
  final refs = <String>{};
  var parenDepth = 0;
  var i = 0;

  while (i < rhs.length) {
    final ch = rhs[i];
    if (ch == ' ') {
      i++;
      continue;
    }
    if (ch == '"') {
      final literal = StringBuffer();
      i++;
      var closed = false;
      while (i < rhs.length) {
        final cur = rhs[i];
        if (cur == r'\') {
          expect(
            i + 1 < rhs.length,
            isTrue,
            reason: 'Trailing backslash in literal for "$ruleName": $rhs',
          );
          literal.write(rhs[i + 1]);
          i += 2;
          continue;
        }
        if (cur == '"') {
          closed = true;
          i++;
          break;
        }
        literal.write(cur);
        i++;
      }
      expect(
        closed,
        isTrue,
        reason: 'Unclosed string literal in "$ruleName": $rhs',
      );
      final value = literal.toString();
      expect(
        value,
        isNot(contains(': ')),
        reason: 'Found non-compact JSON ": " in "$ruleName": $value',
      );
      expect(
        value,
        isNot(contains(', ')),
        reason: 'Found non-compact JSON ", " in "$ruleName": $value',
      );
      continue;
    }
    if (ch == '[') {
      i++;
      var closed = false;
      while (i < rhs.length) {
        final cur = rhs[i];
        if (cur == r'\') {
          expect(
            i + 1 < rhs.length,
            isTrue,
            reason: 'Trailing backslash in char class for "$ruleName": $rhs',
          );
          i += 2;
          continue;
        }
        if (cur == ']') {
          closed = true;
          i++;
          break;
        }
        i++;
      }
      expect(
        closed,
        isTrue,
        reason: 'Unclosed "[" in "$ruleName": $rhs',
      );
      continue;
    }
    if (ch == '(') {
      parenDepth++;
      i++;
      continue;
    }
    if (ch == ')') {
      parenDepth--;
      expect(
        parenDepth >= 0,
        isTrue,
        reason: 'Unmatched ")" in "$ruleName": $rhs',
      );
      i++;
      continue;
    }
    if (ch == '|' || ch == '?' || ch == '*' || ch == '+') {
      i++;
      continue;
    }
    final idMatch = RegExp(r'[a-z][a-z0-9-]*').matchAsPrefix(rhs, i);
    expect(
      idMatch,
      isNotNull,
      reason: 'Unexpected token at index $i in "$ruleName": $rhs',
    );
    refs.add(idMatch!.group(0)!);
    i = idMatch.end;
  }

  expect(
    parenDepth,
    equals(0),
    reason: 'Unclosed "(" in "$ruleName": $rhs',
  );
  return refs;
}
