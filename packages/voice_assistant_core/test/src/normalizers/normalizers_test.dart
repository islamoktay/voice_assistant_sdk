import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class _TrimCollapseNormalizer implements TextNormalizer {
  const _TrimCollapseNormalizer();

  @override
  String normalize(String input) =>
      input.replaceAll(RegExp(r'\s+'), ' ').trim();
}

void main() {
  group('TurkishSuffixStemmer', () {
    const stemmer = TurkishSuffixStemmer();

    test('strips apostrophe-delimited Turkish suffixes while preserving case',
        () {
      expect(stemmer.normalize("14A'ya"), equals('14A'));
      expect(stemmer.normalize("14A'ye"), equals('14A'));
      expect(stemmer.normalize("14A'a"), equals('14A'));
      expect(stemmer.normalize("14A'e"), equals('14A'));
      expect(stemmer.normalize("14A'da"), equals('14A'));
      expect(stemmer.normalize("14A'de"), equals('14A'));
      expect(stemmer.normalize("22F'ta"), equals('22F'));
      expect(stemmer.normalize("22F'te"), equals('22F'));
      expect(stemmer.normalize("14A'dan"), equals('14A'));
      expect(stemmer.normalize("14A'den"), equals('14A'));
      expect(stemmer.normalize("18C'tan"), equals('18C'));
      expect(stemmer.normalize("18C'ten"), equals('18C'));
      expect(stemmer.normalize("Kahve'yi"), equals("Kahve'yi"));
      expect(stemmer.normalize("İstanbul'ı"), equals('İstanbul'));
      expect(stemmer.normalize("Kahve'i"), equals('Kahve'));
      expect(stemmer.normalize("Limon'u"), equals('Limon'));
      expect(stemmer.normalize("Süt'ü"), equals('Süt'));
      expect(stemmer.normalize("1A'ya"), equals('1A'));
      expect(stemmer.normalize("GALLEY_FWD'ye"), equals('GALLEY_FWD'));
      expect(stemmer.normalize("Coca-Cola'dan"), equals('Coca-Cola'));
    });

    test('strips hyphen-delimited and bare attached inflectional suffixes', () {
      expect(stemmer.normalize('kahve-ler'), equals('kahve'));
      expect(stemmer.normalize('masa-lar'), equals('masa'));
      expect(stemmer.normalize('kahve-ya'), equals('kahve'));
      expect(stemmer.normalize('kahve-ye'), equals('kahve'));
      expect(stemmer.normalize('masa-dan'), equals('masa'));
      expect(stemmer.normalize('masa-den'), equals('masa'));
      expect(stemmer.normalize('masa-da'), equals('masa'));
      expect(stemmer.normalize('masa-de'), equals('masa'));
      expect(stemmer.normalize('14A-ya'), equals('14A'));

      expect(stemmer.normalize('kahveler'), equals('kahve'));
      expect(stemmer.normalize('masalar'), equals('masa'));
      expect(stemmer.normalize('bardaklar'), equals('bardak'));
      expect(stemmer.normalize('sandviçler'), equals('sandviç'));
      expect(stemmer.normalize('kahveye'), equals('kahve'));
      expect(stemmer.normalize('masaya'), equals('masa'));
      expect(stemmer.normalize('masada'), equals('masa'));
      expect(stemmer.normalize('masadan'), equals('masa'));
      expect(stemmer.normalize('kahvelerden'), equals('kahve'));
      expect(stemmer.normalize('bardaklardan'), equals('bardak'));
      expect(stemmer.normalize('KAHVELER'), equals('KAHVE'));
    });

    test('does not over-stem short tokens or colliding bare loanwords', () {
      expect(stemmer.normalize('oda'), equals('oda'));
      expect(stemmer.normalize('ada'), equals('ada'));
      expect(stemmer.normalize('moda'), equals('moda'));
      expect(stemmer.normalize('dede'), equals('dede'));
      expect(stemmer.normalize('dolar'), equals('dolar'));
      expect(stemmer.normalize('de'), equals('de'));
      expect(stemmer.normalize('da'), equals('da'));
      expect(stemmer.normalize('su'), equals('su'));
      expect(stemmer.normalize("a'ya"), equals("a'ya"));

      // Bare -ta/-te/-tan/-ten are intentionally preserved to avoid corruption.
      expect(stemmer.normalize('salata'), equals('salata'));
      expect(stemmer.normalize('çikolata'), equals('çikolata'));
      expect(stemmer.normalize('peçete'), equals('peçete'));
      expect(stemmer.normalize('gazete'), equals('gazete'));
      expect(stemmer.normalize('kaptan'), equals('kaptan'));
    });

    test('normalizes Turkish Unicode NFD diacritics and apostrophe variants',
        () {
      // NFD "I\u0307stanbul\u2019dan" -> NFC "İstanbul'dan" -> "İstanbul"
      expect(stemmer.normalize('I\u0307stanbul\u2019dan'), equals('İstanbul'));
      expect(stemmer.normalize('14A\u2019ya'), equals('14A'));
      expect(stemmer.normalize('14A\u2018ye'), equals('14A'));
      expect(stemmer.normalize('14A\u02BCda'), equals('14A'));
      expect(stemmer.normalize('14A`den'), equals('14A'));
      // NFD "kahve-s\u0327eker" style composing and multi-word input
      expect(
        stemmer.normalize('  14A\u2019ya,   kahveler!  '),
        equals('14A kahve'),
      );
      expect(stemmer.normalize('   '), isEmpty);
    });

    test('respects custom minStemLength', () {
      const strictStemmer = TurkishSuffixStemmer(minStemLength: 4);
      expect(strictStemmer.normalize('çaylar'), equals('çaylar'));
      expect(strictStemmer.normalize('masalar'), equals('masa'));
    });
  });

  group('FuzzyCatalogEntityResolver', () {
    const sampleCatalog = <CatalogEntry>[
      CatalogEntry(
        id: 'SKU_WATER_500ML',
        displayLabel: 'Still Water 500ml',
        aliases: <String>['su', 'water', 'maden suyu'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'SKU_TURKISH_COFFEE',
        displayLabel: 'Türk Kahvesi',
        aliases: <String>['kahve', 'coffee', 'turkish coffee'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'SKU_ICED_COFFEE',
        displayLabel: 'Iced Coffee',
        aliases: <String>['soğuk kahve', 'iced latte'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'SKU_ORANGE_JUICE',
        displayLabel: 'Portakal Suyu',
        aliases: <String>['orange juice', 'oj'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'SKU_ORANGE_SODA',
        displayLabel: 'Portakal Gazozu',
        aliases: <String>['orange soda'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'SKU_ILIK_SU',
        displayLabel: 'Ilık Su',
        aliases: <String>['warm water'],
        field: 'item_name',
      ),
      CatalogEntry(
        id: 'SKU_SEAT_14A',
        displayLabel: 'Seat 14A',
        aliases: <String>['14A'],
        field: 'seat_code',
      ),
    ];

    late FuzzyCatalogEntityResolver resolver;

    setUp(() {
      resolver = FuzzyCatalogEntityResolver(
        entries: sampleCatalog,
        normalizers: const <TextNormalizer>[
          _TrimCollapseNormalizer(),
          TurkishSuffixStemmer(),
        ],
      );
    });

    test(
        'resolves exact and stemmed Turkish/English synonyms with high confidence',
        () async {
      final coffeePlural = await resolver.resolve(
        field: 'item_name',
        rawValue: 'kahveler',
      );
      expect(coffeePlural.isHighConfidence, isTrue);
      expect(coffeePlural.resolvedId, equals('SKU_TURKISH_COFFEE'));
      expect(coffeePlural.confidence, equals(1.0));

      final coffeeEnglish = await resolver.resolve(
        field: 'item_name',
        rawValue: 'Turkish Coffee',
      );
      expect(coffeeEnglish.isHighConfidence, isTrue);
      expect(coffeeEnglish.resolvedId, equals('SKU_TURKISH_COFFEE'));
      expect(coffeeEnglish.confidence, equals(1.0));

      final seatStemmed = await resolver.resolve(
        field: 'seat_code',
        rawValue: '14A’ya',
      );
      expect(seatStemmed.isHighConfidence, isTrue);
      expect(seatStemmed.resolvedId, equals('SKU_SEAT_14A'));
      expect(seatStemmed.confidence, equals(1.0));
    });

    test('filters catalog entries by field scope', () async {
      final mismatched = await resolver.resolve(
        field: 'item_name',
        rawValue: '14A',
      );
      expect(mismatched.candidates.any((c) => c.id == 'SKU_SEAT_14A'), isFalse);

      final matched = await resolver.resolve(
        field: 'seat_code',
        rawValue: '14A',
      );
      expect(matched.resolvedId, equals('SKU_SEAT_14A'));
    });

    test('handles Turkish İ/I/ı/i case-folding and NFD diacritics', () async {
      final icedUpper = await resolver.resolve(
        field: 'item_name',
        rawValue: 'ICED COFFEE',
      );
      expect(icedUpper.isHighConfidence, isTrue);
      expect(icedUpper.resolvedId, equals('SKU_ICED_COFFEE'));
      expect(icedUpper.confidence, equals(1.0));

      final ilikLower = await resolver.resolve(
        field: 'item_name',
        rawValue: 'ılık su',
      );
      expect(ilikLower.isHighConfidence, isTrue);
      expect(ilikLower.resolvedId, equals('SKU_ILIK_SU'));
      expect(ilikLower.confidence, equals(1.0));

      final nfdLabel = await resolver.resolve(
        field: 'item_name',
        rawValue: 'Tu\u0308rk Kahvesi',
      );
      expect(nfdLabel.isHighConfidence, isTrue);
      expect(nfdLabel.resolvedId, equals('SKU_TURKISH_COFFEE'));
      expect(nfdLabel.confidence, equals(1.0));
    });

    test(
        'returns low-confidence ordered top-3 candidates for ambiguous queries',
        () async {
      final result = await resolver.resolve(
        field: 'item_name',
        rawValue: 'portakal',
      );

      expect(result.isHighConfidence, isFalse);
      expect(result.confidence, lessThan(0.8));
      expect(result.candidates.length, equals(3));
      expect(result.candidates[0].id, equals('SKU_ORANGE_SODA'));
      expect(result.candidates[1].id, equals('SKU_ORANGE_JUICE'));
      expect(
        result.candidates[0].confidence,
        greaterThanOrEqualTo(result.candidates[1].confidence),
      );
      expect(
        result.candidates[1].confidence,
        greaterThanOrEqualTo(result.candidates[2].confidence),
      );
    });

    test('supports high-confidence fuzzy typo matching', () async {
      final typo = await resolver.resolve(
        field: 'item_name',
        rawValue: 'turk kahvesi',
      );

      expect(typo.isHighConfidence, isTrue);
      expect(typo.resolvedId, equals('SKU_TURKISH_COFFEE'));
      expect(typo.confidence, greaterThanOrEqualTo(0.8));
      expect(typo.confidence, lessThan(1.0));
    });

    test('returns empty result for blank input or empty catalog', () async {
      final blank = await resolver.resolve(field: 'item_name', rawValue: '   ');
      expect(blank.resolvedId, isNull);
      expect(blank.confidence, equals(0.0));
      expect(blank.candidates, isEmpty);
      expect(blank.isHighConfidence, isFalse);

      final emptyResolver = FuzzyCatalogEntityResolver();
      final emptyResult = await emptyResolver.resolve(
        field: 'item_name',
        rawValue: 'kahve',
      );
      expect(emptyResult.resolvedId, isNull);
      expect(emptyResult.candidates, isEmpty);
    });

    test('supports live updateCatalog refresh for Fast Loop', () async {
      final before = await resolver.resolve(
        field: 'item_name',
        rawValue: 'matcha latte',
      );
      expect(before.isHighConfidence, isFalse);

      resolver.updateCatalog(const <CatalogEntry>[
        CatalogEntry(
          id: 'SKU_MATCHA_LATTE',
          displayLabel: 'Matcha Latte',
          aliases: <String>['yeşil çay latte', 'matcha'],
          field: 'item_name',
        ),
      ]);

      expect(resolver.catalogSize, equals(1));
      final after = await resolver.resolve(
        field: 'item_name',
        rawValue: 'matcha latte',
      );
      expect(after.isHighConfidence, isTrue);
      expect(after.resolvedId, equals('SKU_MATCHA_LATTE'));
      expect(after.confidence, equals(1.0));

      final removed = await resolver.resolve(
        field: 'item_name',
        rawValue: 'kahve',
      );
      expect(
        removed.candidates.any((c) => c.id == 'SKU_TURKISH_COFFEE'),
        isFalse,
      );
    });

    test('resolves a 500-SKU catalog well under the 50 ms latency budget',
        () async {
      final largeCatalog = List<CatalogEntry>.generate(
        500,
        (int i) => CatalogEntry(
          id: 'SKU_${i.toString().padLeft(4, '0')}',
          displayLabel: 'Catalog Beverage Item $i',
          aliases: <String>[
            'içecek $i',
            'urun-$i',
            if (i == 317) 'soğuk filtre kahve',
          ],
          field: 'item_name',
        ),
        growable: false,
      );

      final largeResolver = FuzzyCatalogEntityResolver(
        entries: largeCatalog,
        normalizers: const <TextNormalizer>[TurkishSuffixStemmer()],
      );

      // Warm up JIT once before measuring.
      await largeResolver.resolve(
        field: 'item_name',
        rawValue: 'soguk filtre kahveler',
      );

      final stopwatch = Stopwatch()..start();
      final result = await largeResolver.resolve(
        field: 'item_name',
        rawValue: 'soguk filtre kahveler',
      );
      stopwatch.stop();

      expect(result.isHighConfidence, isTrue);
      expect(result.resolvedId, equals('SKU_0317'));
      expect(stopwatch.elapsedMilliseconds, lessThan(50));
    });
  });
}
