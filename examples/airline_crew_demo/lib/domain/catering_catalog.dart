import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Field name used for catering SKU resolution across airline actions.
const String cateringItemField = 'item_name';

/// Representative bilingual (TR/EN) catering SKU catalog scoped strictly to
/// `examples/airline_crew_demo`.
const List<CatalogEntry> defaultCateringCatalog = <CatalogEntry>[
  CatalogEntry(
    id: 'SKU_WATER_500ML',
    displayLabel: 'Küçük Su (500 ml)',
    field: cateringItemField,
    aliases: <String>[
      'water',
      'su',
      'küçük su',
      'small water',
      'still water',
      'bottled water',
    ],
  ),
  CatalogEntry(
    id: 'SKU_SPARKLING_WATER',
    displayLabel: 'Maden Suyu (Sparkling Water)',
    field: cateringItemField,
    aliases: <String>[
      'sparkling water',
      'maden suyu',
      'soda',
      'soda water',
      'mineral water',
    ],
  ),
  CatalogEntry(
    id: 'SKU_TURKISH_COFFEE',
    displayLabel: 'Türk Kahvesi (Turkish Coffee)',
    field: cateringItemField,
    aliases: <String>[
      'türk kahvesi',
      'turkish coffee',
    ],
  ),
  CatalogEntry(
    id: 'SKU_FILTER_COFFEE',
    displayLabel: 'Kahve (Coffee)',
    field: cateringItemField,
    aliases: <String>[
      'kahve',
      'coffee',
      'black coffee',
      'filtre kahve',
      'filter coffee',
    ],
  ),
  CatalogEntry(
    id: 'SKU_BLACK_TEA',
    displayLabel: 'Çay (Black Tea)',
    field: cateringItemField,
    aliases: <String>[
      'çay',
      'tea',
      'black tea',
      'siyah çay',
    ],
  ),
  CatalogEntry(
    id: 'SKU_ORANGE_JUICE',
    displayLabel: 'Portakal Suyu (Orange Juice)',
    field: cateringItemField,
    aliases: <String>[
      'portakal suyu',
      'orange juice',
      'oj',
    ],
  ),
  CatalogEntry(
    id: 'SKU_COLA_330ML',
    displayLabel: 'Kola (Cola)',
    field: cateringItemField,
    aliases: <String>[
      'kola',
      'cola',
      'coke',
    ],
  ),
  CatalogEntry(
    id: 'SKU_AYRAN_200ML',
    displayLabel: 'Ayran',
    field: cateringItemField,
    aliases: <String>[
      'ayran',
      'yogurt drink',
    ],
  ),
  CatalogEntry(
    id: 'SKU_TOAST_CHEESE',
    displayLabel: 'Tost (Cheese Toast)',
    field: cateringItemField,
    aliases: <String>[
      'tost',
      'toast',
      'kaşarlı tost',
      'cheese toast',
      'sandviç',
      'sandwich',
    ],
  ),
  CatalogEntry(
    id: 'SKU_COOKIE_CHOC',
    displayLabel: 'Kurabiye (Cookie)',
    field: cateringItemField,
    aliases: <String>[
      'kurabiye',
      'cookie',
      'bisküvi',
      'biscuit',
    ],
  ),
  CatalogEntry(
    id: 'SKU_BLANKET_STD',
    displayLabel: 'Battaniye (Blanket)',
    field: cateringItemField,
    aliases: <String>[
      'battaniye',
      'blanket',
    ],
  ),
  CatalogEntry(
    id: 'SKU_PILLOW_STD',
    displayLabel: 'Yastık (Pillow)',
    field: cateringItemField,
    aliases: <String>[
      'yastık',
      'pillow',
    ],
  ),
  CatalogEntry(
    id: 'SKU_HEADPHONES_STD',
    displayLabel: 'Kulaklık (Headphones)',
    field: cateringItemField,
    aliases: <String>[
      'kulaklık',
      'headphones',
      'headset',
    ],
  ),
  CatalogEntry(
    id: 'SKU_WET_WIPE',
    displayLabel: 'Islak Mendil (Wet Wipe)',
    field: cateringItemField,
    aliases: <String>[
      'ıslak mendil',
      'wet wipe',
      'wipe',
      'napkin',
    ],
  ),
];

/// Creates a [FuzzyCatalogEntityResolver] pre-wired with
/// [TurkishSuffixStemmer] for airline catering SKU matching.
FuzzyCatalogEntityResolver createCateringEntityResolver({
  List<CatalogEntry> entries = defaultCateringCatalog,
  double highConfidenceThreshold =
      FuzzyCatalogEntityResolver.defaultHighConfidenceThreshold,
  int topK = FuzzyCatalogEntityResolver.defaultTopK,
}) {
  return FuzzyCatalogEntityResolver(
    entries: entries,
    normalizers: const <TextNormalizer>[
      TurkishSuffixStemmer(),
    ],
    highConfidenceThreshold: highConfidenceThreshold,
    topK: topK,
  );
}

/// Returns the human-readable label for a catalog SKU identifier, or [id] when
/// not found in [entries].
String cateringLabelForId(
  String id, {
  List<CatalogEntry> entries = defaultCateringCatalog,
}) {
  for (final entry in entries) {
    if (entry.id == id) {
      return entry.displayLabel;
    }
  }
  return id;
}
