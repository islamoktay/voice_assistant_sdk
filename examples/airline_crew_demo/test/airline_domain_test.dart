import 'dart:io';
import 'dart:typed_data';

import 'package:airline_crew_demo/demo/demo_voice_engines.dart';
import 'package:airline_crew_demo/domain/airline_action_registry.dart';
import 'package:airline_crew_demo/domain/airline_action_validator.dart';
import 'package:airline_crew_demo/domain/catering_catalog.dart';
import 'package:airline_crew_demo/domain/manifest_pii_redactor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

void main() {
  group('AirlineActionRegistry', () {
    test('registers required tools and compiles GBNF grammar for every screen',
        () {
      final registry = createAirlineActionRegistry();
      const compiler = SchemaGbnfCompiler();

      for (final screenId in AirlineScreenIds.all) {
        final actions = registry.actionsForScreen(screenId);
        final compiled = compiler.compile(screenId, actions);
        expect(compiled.allowedToolNames, contains(AirlineToolNames.navigate));
        expect(
          compiled.allowedToolNames,
          contains(AirlineToolNames.rejectAction),
        );
        expect(compiled.gbnf, isNotEmpty);
      }

      final inventoryTools = registry
          .actionsForScreen(AirlineScreenIds.inventory)
          .map((ActionSchema a) => a.name);
      expect(inventoryTools, contains(AirlineToolNames.adjustStock));

      final orderSchema = registry
          .actionsForScreen(AirlineScreenIds.order)
          .firstWhere(
              (ActionSchema a) => a.name == AirlineToolNames.createOrder);
      expect(orderSchema.entityFields,
          equals(<String>['orders[].items[].item_name']));

      final cabinLogSchema =
          registry.actionsForScreen(AirlineScreenIds.cabinLog).firstWhere(
                (ActionSchema a) => a.name == AirlineToolNames.fillFormField,
              );
      final props = cabinLogSchema.parametersSchema['properties']!
          as Map<String, Object?>;
      final locationSchema = props['location']! as Map<String, Object?>;
      final allowedLocations = locationSchema['enum']! as List<String>;
      expect(
        allowedLocations,
        containsAll(<String>[
          AirlineCabinLocations.galleyFwd,
          AirlineCabinLocations.lav2L,
          AirlineCabinLocations.door1R,
        ]),
      );
    });
  });

  group('Catering SKU resolver with TurkishSuffixStemmer', () {
    test('resolves Turkish inflected catering items with high confidence',
        () async {
      final resolver = createCateringEntityResolver();

      final kahveler = await resolver.resolve(
        field: cateringItemField,
        rawValue: 'kahveler',
      );
      expect(kahveler.isHighConfidence, isTrue);
      expect(kahveler.resolvedId, equals('SKU_FILTER_COFFEE'));

      final water = await resolver.resolve(
        field: cateringItemField,
        rawValue: "küçük su'dan",
      );
      expect(water.isHighConfidence, isTrue);
      expect(water.resolvedId, equals('SKU_WATER_500ML'));

      final toast = await resolver.resolve(
        field: cateringItemField,
        rawValue: 'tost',
      );
      expect(toast.isHighConfidence, isTrue);
      expect(toast.resolvedId, equals('SKU_TOAST_CHEESE'));

      final turkishCoffee = await resolver.resolve(
        field: cateringItemField,
        rawValue: 'Türk kahvesi',
      );
      expect(turkishCoffee.isHighConfidence, isTrue);
      expect(turkishCoffee.resolvedId, equals('SKU_TURKISH_COFFEE'));
    });

    test('returns top-3 low-confidence candidates for ambiguous query',
        () async {
      final resolver = createCateringEntityResolver(
        highConfidenceThreshold: 0.9,
      );

      final result = await resolver.resolve(
        field: cateringItemField,
        rawValue: 'kafe',
      );
      expect(result.isHighConfidence, isFalse);
      expect(result.candidates, isNotEmpty);
      expect(result.candidates.length, lessThanOrEqualTo(3));
    });
  });

  group('AirlineActionValidator', () {
    final validator = AirlineActionValidator();

    test('validates aircraft seat bounds and cabin locations', () {
      expect(validator.isValidSeat('14A'), isTrue);
      expect(validator.isValidSeat('22f'), isTrue);
      expect(validator.isValidSeat('32F'), isTrue);
      expect(validator.isValidSeat('0A'), isFalse);
      expect(validator.isValidSeat('33A'), isFalse);
      expect(validator.isValidSeat('14G'), isFalse);

      expect(validator.isValidCabinLocation('GALLEY_FWD'), isTrue);
      expect(validator.isValidCabinLocation('LAV_2L'), isTrue);
      expect(validator.isValidCabinLocation('DOOR_1R'), isTrue);
      expect(validator.isValidCabinLocation('CARGO_99'), isFalse);
    });

    test('flags adjust_stock quantity > 20 with warning and rejects delta 0',
        () {
      final ok = validator.call(
        tool: AirlineToolNames.adjustStock,
        args: const <String, Object?>{
          'item_name': 'SKU_WATER_500ML',
          'delta': 20,
        },
        rawTranscript: 'Add 20 waters',
      );
      expect(ok, isA<ActionValidationAllowed>());
      expect((ok as ActionValidationAllowed).warnings, isEmpty);

      final warned = validator.call(
        tool: AirlineToolNames.adjustStock,
        args: const <String, Object?>{
          'item_name': 'SKU_WATER_500ML',
          'delta': 21,
        },
        rawTranscript: 'Add 21 waters',
      );
      expect(warned, isA<ActionValidationAllowed>());
      expect((warned as ActionValidationAllowed).warnings, isNotEmpty);

      final warnedNeg = validator.call(
        tool: AirlineToolNames.adjustStock,
        args: const <String, Object?>{
          'item_name': 'SKU_WATER_500ML',
          'delta': -25,
        },
        rawTranscript: 'Remove 25 waters',
      );
      expect(warnedNeg, isA<ActionValidationAllowed>());
      expect((warnedNeg as ActionValidationAllowed).warnings, isNotEmpty);

      final zero = validator.call(
        tool: AirlineToolNames.adjustStock,
        args: const <String, Object?>{
          'item_name': 'SKU_WATER_500ML',
          'delta': 0,
        },
        rawTranscript: 'Zero waters',
      );
      expect(zero, isA<ActionValidationRejected>());
    });

    test('validates multi-seat create_order and warns on quantity > 20', () {
      final invalidSeat = validator.call(
        tool: AirlineToolNames.createOrder,
        args: const <String, Object?>{
          'orders': <Map<String, Object?>>[
            <String, Object?>{
              'seat': '99A',
              'items': <Map<String, Object?>>[
                <String, Object?>{
                  'item_name': 'SKU_BLACK_TEA',
                  'quantity': 1,
                },
              ],
            },
          ],
        },
        rawTranscript: 'One tea for 99A',
      );
      expect(invalidSeat, isA<ActionValidationRejected>());

      final highQty = validator.call(
        tool: AirlineToolNames.createOrder,
        args: const <String, Object?>{
          'orders': <Map<String, Object?>>[
            <String, Object?>{
              'seat': '14A',
              'items': <Map<String, Object?>>[
                <String, Object?>{
                  'item_name': 'SKU_BLACK_TEA',
                  'quantity': 24,
                },
              ],
            },
          ],
        },
        rawTranscript: '24 teas for 14A',
      );
      expect(highQty, isA<ActionValidationAllowed>());
      expect((highQty as ActionValidationAllowed).warnings, isNotEmpty);

      final combinedHighQty = validator.call(
        tool: AirlineToolNames.createOrder,
        args: const <String, Object?>{
          'orders': <Map<String, Object?>>[
            <String, Object?>{
              'seat': '14A',
              'items': <Map<String, Object?>>[
                <String, Object?>{
                  'item_name': 'SKU_BLACK_TEA',
                  'quantity': 12,
                },
              ],
            },
            <String, Object?>{
              'seat': '14B',
              'items': <Map<String, Object?>>[
                <String, Object?>{
                  'item_name': 'SKU_FILTER_COFFEE',
                  'quantity': 10,
                },
              ],
            },
          ],
        },
        rawTranscript: '12 teas for 14A and 10 coffees for 14B',
      );
      expect(combinedHighQty, isA<ActionValidationAllowed>());
      expect((combinedHighQty as ActionValidationAllowed).warnings, isNotEmpty);
    });

    test('validates fill_form_field cabin location', () {
      final valid = validator.call(
        tool: AirlineToolNames.fillFormField,
        args: const <String, Object?>{
          'location': AirlineCabinLocations.lav2L,
          'field': 'issue',
          'value': 'Soap empty',
        },
        rawTranscript: 'LAV_2L soap empty',
      );
      expect(valid, isA<ActionValidationAllowed>());

      final invalid = validator.call(
        tool: AirlineToolNames.fillFormField,
        args: const <String, Object?>{
          'location': 'INVALID_ZONE',
          'field': 'issue',
          'value': 'Leak',
        },
        rawTranscript: 'Leak in invalid zone',
      );
      expect(invalid, isA<ActionValidationRejected>());
    });
  });

  group('ManifestPiiRedactor', () {
    test('redacts Turkish-inflected manifest names, PNRs, email, and phone',
        () {
      final redactor = ManifestPiiRedactor(
        passengerNames: const <String>['Ahmet Yılmaz', 'Ayşe Demir'],
        knownPnrs: const <String>['ZXCVBN'],
      );

      final redacted = redactor.redact(
        "Ahmet Yılmaz\u2019a 14A'da PNR AB12CD ve TK7X9Q, "
        'a.yilmaz@example.com, +90 532 123 45 67, Zxcvbn',
      );
      expect(redacted, isNot(contains('Ahmet Yılmaz')));
      expect(redacted, isNot(contains('AB12CD')));
      expect(redacted, isNot(contains('TK7X9Q')));
      expect(redacted, isNot(contains('Zxcvbn')));
      expect(redacted, isNot(contains('a.yilmaz@example.com')));
      expect(redacted, contains(ManifestPiiRedactor.passengerPlaceholder));
      expect(redacted, contains(ManifestPiiRedactor.pnrPlaceholder));
      expect(redacted, contains(ManifestPiiRedactor.emailPlaceholder));
      expect(redacted, contains(ManifestPiiRedactor.phonePlaceholder));
      expect(redacted, contains('14A'));
    });

    test('preserves cabin locations, seats, and catering words', () {
      final redactor = ManifestPiiRedactor(
        passengerNames: const <String>['Ahmet Yılmaz'],
      );

      const input = 'coffee cookie orange GALLEY_FWD LAV_2L DOOR_1R seat 22F';
      expect(redactor.redact(input), equals(input));
    });
  });

  group('AirlineDemoSession end-to-end pipeline', () {
    test('bypasses LLM on Tier-1 navigation and handles Tier-2 draft/reject',
        () async {
      final session = createAirlineDemoSession();
      addTearDown(session.dispose);

      final events = <VoiceEvent>[];
      final sub = session.controller.sdk.events.listen((VoiceEvent event) {
        if (event is! VoiceStateChanged) {
          events.add(event);
        }
      });
      addTearDown(sub.cancel);

      await session.controller.initialize();

      // 1. Tier-1 navigation bypasses LLM.
      final navScenario = defaultDemoScenarios
          .firstWhere((DemoSampleUtterance s) => s.id == 'nav_seat');
      session.setSelectedScenario(navScenario);
      session.controller.sdk.setActiveContext(
          const ScreenContext(screenId: AirlineScreenIds.home));
      await session.controller.sdk.feedPcm(Int16List(16000));
      await pumpEventQueue();
      expect(session.llmEngine.generateCalls, equals(0));
      expect(events.last, isA<VoiceActionDraft>());
      expect((events.last as VoiceActionDraft).tool, equals('navigate'));

      // 2. High-quantity adjust_stock produces warning flag.
      final highQtyScenario = defaultDemoScenarios
          .firstWhere((DemoSampleUtterance s) => s.id == 'stock_high_qty');
      session.setSelectedScenario(highQtyScenario);
      session.controller.sdk.setActiveContext(
        const ScreenContext(screenId: AirlineScreenIds.inventory),
      );
      await session.controller.sdk.feedPcm(Int16List(16000));
      await pumpEventQueue();
      expect(session.llmEngine.generateCalls, equals(1));
      final draft = events.last as VoiceActionDraft;
      expect(draft.tool, equals(AirlineToolNames.adjustStock));
      expect(draft.args['item_name'], equals('SKU_WATER_500ML'));
      expect(draft.warnings, isNotEmpty);

      // 3. PII transcript is redacted before storing telemetry delta.
      await session.controller.sdk.recordConfirmedDelta(
        module: AirlineScreenIds.order,
        rawTranscript: "Ahmet Yılmaz'a 14A'da PNR AB12CD için bir çay ver",
        predictedAction: const <String, Object?>{'tool': 'create_order'},
        actualAction: const <String, Object?>{'tool': 'create_order'},
        deltaType: 'ACCEPTED',
      );
      final stored = session.telemetryStore.deltas.single;
      expect(stored.redactedTranscript, isNot(contains('Ahmet Yılmaz')));
      expect(stored.redactedTranscript, isNot(contains('AB12CD')));
      expect(stored.redactedTranscript, contains('[PASSENGER]'));
      expect(stored.redactedTranscript, contains('[PNR]'));
    });
  });

  group('Domain boundary verification', () {
    test('SDK packages contain zero airline domain logic or identifiers', () {
      const forbiddenTokens = <String>[
        'GALLEY_FWD',
        'LAV_2L',
        'DOOR_1R',
        'adjust_stock',
        'create_order',
        'ManifestPiiRedactor',
        'AirlineActionValidator',
        'SKU_WATER_500ML',
      ];

      final sdkDirs = <Directory>[
        Directory('../../packages/voice_assistant_core/lib'),
        Directory('../../packages/voice_assistant_flutter/lib'),
      ];

      for (final dir in sdkDirs) {
        expect(dir.existsSync(), isTrue, reason: 'Expected ${dir.path}');
        final dartFiles = dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'));
        for (final file in dartFiles) {
          // Strip comment lines so illustrative doc examples don't trigger
          // false positives; executable SDK code must stay domain-agnostic.
          final codeOnly = file
              .readAsLinesSync()
              .where((String line) => !line.trimLeft().startsWith('//'))
              .join('\n');
          for (final token in forbiddenTokens) {
            expect(
              codeOnly.contains(token),
              isFalse,
              reason: 'Found airline domain token "$token" in ${file.path}',
            );
          }
        }
      }
    });
  });
}
