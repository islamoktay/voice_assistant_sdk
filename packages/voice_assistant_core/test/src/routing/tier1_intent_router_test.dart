import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

void main() {
  group('Tier1IntentRouter', () {
    const router = Tier1IntentRouter();

    const navigateSeatAction = ActionSchema(
      name: 'navigate_to_seat',
      description: 'Jump directly to a seat record.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'seat': <String, Object?>{'type': 'string'},
        },
        'required': <String>['seat'],
      },
      fastPathPatterns: <String>[
        r'^go to seat (?<seat>[0-9]{1,2}[A-Za-z])$',
        r"^(?<seat>[0-9]{1,2}[A-Za-z])'?(?:ya|ye) git$",
      ],
    );

    const openStockAction = ActionSchema(
      name: 'open_stock',
      description: 'Open the stock overview screen.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
      fastPathPatterns: <String>[
        'Stok ekranını aç',
        'Open inventory',
      ],
    );

    const cancelAction = ActionSchema(
      name: 'cancel_flow',
      description: 'Cancel the current flow.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
      fastPathPatterns: <String>[
        'İptal et',
        'Işıkları aç',
      ],
    );

    const actions = <ActionSchema>[
      navigateSeatAction,
      openStockAction,
      cancelAction,
    ];

    test('matches exact regex and captures named groups with original casing',
        () {
      final result = router.match('Go to seat 22F', actions);

      expect(result, isNotNull);
      expect(result!.tool, equals('navigate_to_seat'));
      expect(result.args, equals(<String, Object?>{'seat': '22F'}));
      expect(result.score, equals(1.0));
      expect(
        result.matchedPattern,
        equals(r'^go to seat (?<seat>[0-9]{1,2}[A-Za-z])$'),
      );
    });

    test('handles punctuation and extra whitespace on regex capture', () {
      final result = router.match('  Go   to seat 14A!  ', actions);

      expect(result, isNotNull);
      expect(result!.tool, equals('navigate_to_seat'));
      expect(result.args, equals(<String, Object?>{'seat': '14A'}));
      expect(result.score, equals(1.0));
    });

    test('matches exact Turkish navigation literal phrase', () {
      final result = router.match('Stok ekranını aç', actions);

      expect(result, isNotNull);
      expect(result!.tool, equals('open_stock'));
      expect(result.args, isEmpty);
      expect(result.score, equals(1.0));
      expect(result.matchedPattern, equals('Stok ekranını aç'));
    });

    test('matches minor typos via normalized Levenshtein distance', () {
      final turkishTypo = router.match('Stok ekranın aç', actions);
      expect(turkishTypo, isNotNull);
      expect(turkishTypo!.tool, equals('open_stock'));
      expect(turkishTypo.score, greaterThanOrEqualTo(0.85));
      expect(turkishTypo.score, lessThan(1.0));

      final englishTypo = router.match('Open invetory', actions);
      expect(englishTypo, isNotNull);
      expect(englishTypo!.tool, equals('open_stock'));
      expect(englishTypo.score, greaterThanOrEqualTo(0.85));
      expect(englishTypo.score, lessThan(1.0));
    });

    test('selects highest-scoring fuzzy match across actions', () {
      const candidateActions = <ActionSchema>[
        ActionSchema(
          name: 'open_settings',
          description: 'Open settings.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>['open settings'],
        ),
        ActionSchema(
          name: 'open_setting',
          description: 'Open single setting.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>['open setings'],
        ),
      ];

      final result = router.match('open seting', candidateActions);
      expect(result, isNotNull);
      expect(result!.tool, equals('open_setting'));
    });

    test('handles Turkish İ/I/ı/i case-folding and English I fallback', () {
      final turkishUpperI = router.match('STOK EKRANINI AÇ', actions);
      expect(turkishUpperI, isNotNull);
      expect(turkishUpperI!.tool, equals('open_stock'));
      expect(turkishUpperI.score, equals(1.0));

      final dottedCapitalI = router.match('İPTAL ET', actions);
      expect(dottedCapitalI, isNotNull);
      expect(dottedCapitalI!.tool, equals('cancel_flow'));
      expect(dottedCapitalI.score, equals(1.0));

      final dotlessTurkishPhrase = router.match('IŞIKLARI AÇ', actions);
      expect(dotlessTurkishPhrase, isNotNull);
      expect(dotlessTurkishPhrase!.tool, equals('cancel_flow'));
      expect(dotlessTurkishPhrase.score, equals(1.0));

      final englishUpperI = router.match('OPEN INVENTORY', actions);
      expect(englishUpperI, isNotNull);
      expect(englishUpperI!.tool, equals('open_stock'));
      expect(englishUpperI.score, equals(1.0));

      // Regex with Turkish İ/I literals and named capture.
      const regexActions = <ActionSchema>[
        ActionSchema(
          name: 'open_city',
          description: 'Open city.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>[
            r"^(?<city>istanbul|ankara)'?(?:a|e) git$",
            r'^IŞIKLARI (?<state>aÇ|kapat)$',
          ],
        ),
      ];

      final cityMatch = router.match('İSTANBUL’a git', regexActions);
      expect(cityMatch, isNotNull);
      expect(cityMatch!.tool, equals('open_city'));
      expect(cityMatch.args, equals(<String, Object?>{'city': 'istanbul'}));

      final lightMatch = router.match('ışıkları aç', regexActions);
      expect(lightMatch, isNotNull);
      expect(lightMatch!.args, equals(<String, Object?>{'state': 'aç'}));
    });

    test('handles NFD combining diacritics equivalent to NFC', () {
      // "Stok ekranını aç" encoded with NFD combining cedilla (c + U+0327).
      const nfdTurkish = 'Stok ekranını ac\u0327';
      final stockMatch = router.match(nfdTurkish, actions);
      expect(stockMatch, isNotNull);
      expect(stockMatch!.tool, equals('open_stock'));
      expect(stockMatch.score, equals(1.0));

      // "İptal et" with I + combining dot above (U+0307) and i + U+0307.
      final nfdCapitalI = router.match('I\u0307ptal et', actions);
      expect(nfdCapitalI, isNotNull);
      expect(nfdCapitalI!.tool, equals('cancel_flow'));
      expect(nfdCapitalI.score, equals(1.0));

      final nfdLowerI = router.match('i\u0307ptal et', actions);
      expect(nfdLowerI, isNotNull);
      expect(nfdLowerI!.tool, equals('cancel_flow'));
      expect(nfdLowerI.score, equals(1.0));

      // "Işıkları aç" with s + combining cedilla (U+0327) and c + U+0327.
      final nfdSAndC = router.match('Is\u0327ıkları ac\u0327', actions);
      expect(nfdSAndC, isNotNull);
      expect(nfdSAndC!.tool, equals('cancel_flow'));
      expect(nfdSAndC.score, equals(1.0));
    });

    test('handles apostrophe variants in regex and literal patterns', () {
      final straight = router.match("22F'ye git", actions);
      expect(straight, isNotNull);
      expect(straight!.tool, equals('navigate_to_seat'));
      expect(straight.args, equals(<String, Object?>{'seat': '22F'}));

      final curly = router.match('22F’ye git', actions);
      expect(curly, isNotNull);
      expect(curly!.tool, equals('navigate_to_seat'));
      expect(curly.args, equals(<String, Object?>{'seat': '22F'}));

      final modifierApostrophe = router.match('22Fʼye git', actions);
      expect(modifierApostrophe, isNotNull);
      expect(modifierApostrophe!.tool, equals('navigate_to_seat'));
      expect(modifierApostrophe.args, equals(<String, Object?>{'seat': '22F'}));

      const literalWithApostrophe = <ActionSchema>[
        ActionSchema(
          name: 'go_14a',
          description: 'Go to 14A.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>["14A'ya git"],
        ),
      ];
      final literalCurly = router.match('14A’ya git', literalWithApostrophe);
      expect(literalCurly, isNotNull);
      expect(literalCurly!.tool, equals('go_14a'));
      expect(literalCurly.score, equals(1.0));
    });

    test('preserves regex escapes, group names, and character class ranges',
        () {
      const patternActions = <ActionSchema>[
        ActionSchema(
          name: 'select_slot',
          description: 'Select slot.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>[
            r'^İST (?<slotId>\d+[G-I])$',
          ],
        ),
        ActionSchema(
          name: 'tag_word',
          description: 'Tag word.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>[
            r'^IŞIK (?<label>\p{L}+)$',
          ],
        ),
      ];

      final valid = router.match('İST 12H', patternActions);
      expect(valid, isNotNull);
      expect(valid!.args, equals(<String, Object?>{'slotId': '12H'}));

      // Lowercase 'i' forces Turkish fallback where [G-I] must not widen to [G-ı].
      final validFallback = router.match('ist 12H', patternActions);
      expect(validFallback, isNotNull);
      expect(validFallback!.args, equals(<String, Object?>{'slotId': '12h'}));

      expect(router.match('ist 12ç', patternActions), isNull);
      expect(router.match('ist 12_', patternActions), isNull);
      expect(router.match('ist 12Z', patternActions), isNull);

      // \p{L} and (?<label>...) must remain intact during Turkish folding.
      final unicodeEscape = router.match('ışık mavi', patternActions);
      expect(unicodeEscape, isNotNull);
      expect(unicodeEscape!.tool, equals('tag_word'));
      expect(unicodeEscape.args, equals(<String, Object?>{'label': 'mavi'}));
    });

    test('omits unmatched optional named groups from args', () {
      const optionalActions = <ActionSchema>[
        ActionSchema(
          name: 'open_target',
          description: 'Open target.',
          parametersSchema: <String, Object?>{'type': 'object'},
          fastPathPatterns: <String>[
            r'^open (?<section>stock|orders)(?: (?<zone>[a-z]))?$',
          ],
        ),
      ];

      final withoutZone = router.match('open stock', optionalActions);
      expect(withoutZone, isNotNull);
      expect(withoutZone!.args, equals(<String, Object?>{'section': 'stock'}));
      expect(withoutZone.args.containsKey('zone'), isFalse);

      final withZone = router.match('open orders B', optionalActions);
      expect(withZone, isNotNull);
      expect(
        withZone!.args,
        equals(<String, Object?>{'section': 'orders', 'zone': 'B'}),
      );
    });

    test('returns null for non-matches, empty input, and compound phrases', () {
      expect(router.match('', actions), isNull);
      expect(router.match('   ... !!  ', actions), isNull);
      expect(router.match('Two coffees and a water please', actions), isNull);
      expect(
        router.match('Stok ekranını aç ve kahve ekle', actions),
        isNull,
      );
      expect(
        router.match('Go to seat 22F and add two waters', actions),
        isNull,
      );
    });

    test('respects custom fuzzyThreshold', () {
      const strictRouter = Tier1IntentRouter(fuzzyThreshold: 0.98);
      expect(strictRouter.match('Open invetory', actions), isNull);

      const lenientRouter = Tier1IntentRouter(fuzzyThreshold: 0.75);
      final match = lenientRouter.match('Open invtry', actions);
      expect(match, isNotNull);
      expect(match!.tool, equals('open_stock'));
    });

    test('validates threshold and score bounds', () {
      expect(
        () => Tier1IntentRouter(fuzzyThreshold: 1.5),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => Tier1RouteMatch(
          tool: 'test',
          score: -0.1,
          matchedPattern: 'test',
        ),
        throwsA(isA<AssertionError>()),
      );
    });
  });
}
