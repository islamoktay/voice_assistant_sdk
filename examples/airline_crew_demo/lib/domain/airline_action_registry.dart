import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Screen identifiers used by the airline crew reference app.
abstract final class AirlineScreenIds {
  /// Home overview screen.
  static const String home = 'home';

  /// Galley inventory adjustment screen.
  static const String inventory = 'inventory';

  /// Multi-seat passenger catering order screen.
  static const String order = 'order';

  /// Cabin maintenance & safety log form screen.
  static const String cabinLog = 'cabin_log';

  /// Ordered list of all demo screens.
  static const List<String> all = <String>[
    home,
    inventory,
    order,
    cabinLog,
  ];
}

/// Canonical cabin location identifiers for `fill_form_field`.
abstract final class AirlineCabinLocations {
  static const String galleyFwd = 'GALLEY_FWD';
  static const String galleyAft = 'GALLEY_AFT';
  static const String lav1L = 'LAV_1L';
  static const String lav2L = 'LAV_2L';
  static const String lav2R = 'LAV_2R';
  static const String door1L = 'DOOR_1L';
  static const String door1R = 'DOOR_1R';
  static const String door2L = 'DOOR_2L';
  static const String door2R = 'DOOR_2R';
  static const String cabinFwd = 'CABIN_FWD';
  static const String cabinAft = 'CABIN_AFT';

  /// All valid cabin locations allowed on the reference narrow-body cabin.
  static const List<String> all = <String>[
    galleyFwd,
    galleyAft,
    lav1L,
    lav2L,
    lav2R,
    door1L,
    door1R,
    door2L,
    door2R,
    cabinFwd,
    cabinAft,
  ];
}

/// Canonical tool names registered for the airline crew reference app.
abstract final class AirlineToolNames {
  static const String navigate = 'navigate';
  static const String adjustStock = 'adjust_stock';
  static const String createOrder = 'create_order';
  static const String fillFormField = 'fill_form_field';
  static const String rejectAction = 'reject_action';
}

/// Builds the airline-specific [ActionRegistry] kept strictly inside the
/// example host app.
ActionRegistry createAirlineActionRegistry() {
  final registry = InMemoryActionRegistry();

  registry.registerGlobalActions(const <ActionSchema>[
    ActionSchema(
      name: AirlineToolNames.navigate,
      description: 'Navigate to an app screen or jump to a passenger seat.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'target': <String, Object?>{
            'type': 'string',
            'enum': <String>[
              'home',
              'inventory',
              'order',
              'cabin_log',
              'seat_map',
            ],
          },
          'seat': <String, Object?>{
            'type': 'string',
            'pattern': r'^[1-9][0-9]?[A-F]$',
          },
        },
        'required': <String>['target'],
      },
      fastPathPatterns: <String>[
        r'^(?:open |go to )?(?<target>inventory|stock)$',
        r'^(?:open |go to )?(?<target>order|orders)$',
        r'^(?:open |go to )?(?<target>cabin log|cabin_log)$',
        r'^(?:open |go to )?(?<target>home)$',
        r'^go to seat (?<seat>[1-9][0-9]?[a-f])$',
        r'^(?<seat>[1-9][0-9]?[a-f]) koltuğuna git$',
        r'^(?<target>stok) ekranını aç$',
        r'^(?<target>sipariş) ekranını aç$',
        r'^(?<target>kabin kaydı)nı aç$',
        'open inventory',
        'stok ekranını aç',
        'open orders',
        'sipariş ekranını aç',
        'open cabin log',
        'kabin kaydını aç',
      ],
    ),
    ActionSchema(
      name: AirlineToolNames.rejectAction,
      description: 'Reject an out-of-domain or ambiguous crew request.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
    ),
  ]);

  registry.registerScreenActions(
    AirlineScreenIds.inventory,
    const <ActionSchema>[
      ActionSchema(
        name: AirlineToolNames.adjustStock,
        description:
            'Adjust galley catering stock quantity (negative to deduct, '
            'positive to restock).',
        parametersSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'item_name': <String, Object?>{'type': 'string'},
            'delta': <String, Object?>{'type': 'integer'},
            'reason': <String, Object?>{
              'type': 'string',
              'enum': <String>[
                'restock',
                'served',
                'damaged',
                'count_correction',
              ],
            },
          },
          'required': <String>['item_name', 'delta'],
        },
        entityFields: <String>['item_name'],
      ),
    ],
  );

  registry.registerScreenActions(
    AirlineScreenIds.order,
    const <ActionSchema>[
      ActionSchema(
        name: AirlineToolNames.createOrder,
        description:
            'Create a catering order for one or more passenger seats with '
            'itemized quantities.',
        parametersSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'orders': <String, Object?>{
              'type': 'array',
              'minItems': 1,
              'maxItems': 6,
              'items': <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'seat': <String, Object?>{
                    'type': 'string',
                    'pattern': r'^[1-9][0-9]?[A-F]$',
                  },
                  'items': <String, Object?>{
                    'type': 'array',
                    'minItems': 1,
                    'maxItems': 8,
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
          },
          'required': <String>['orders'],
        },
        entityFields: <String>['orders[].items[].item_name'],
      ),
    ],
  );

  registry.registerScreenActions(
    AirlineScreenIds.cabinLog,
    const <ActionSchema>[
      ActionSchema(
        name: AirlineToolNames.fillFormField,
        description:
            'Populate a cabin maintenance or safety log field for a cabin '
            'location such as GALLEY_FWD, LAV_2L, or DOOR_1R.',
        parametersSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'location': <String, Object?>{
              'type': 'string',
              'enum': AirlineCabinLocations.all,
            },
            'field': <String, Object?>{'type': 'string'},
            'value': <String, Object?>{'type': 'string'},
            'severity': <String, Object?>{
              'type': 'string',
              'enum': <String>['low', 'medium', 'high', 'critical'],
            },
          },
          'required': <String>['location', 'field', 'value'],
        },
      ),
    ],
  );

  return registry;
}
