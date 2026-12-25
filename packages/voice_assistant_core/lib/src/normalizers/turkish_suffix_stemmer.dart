import 'dart:math' as math;

import '../contracts/entity_resolver.dart';

/// Pure-Dart Turkish inflectional suffix stemmer implementing [TextNormalizer].
///
/// Strips apostrophe-delimited case/possessive suffixes (`'ya`, `'ye`, `'a`,
/// `'e`, `'da`, `'de`, `'ta`, `'te`, `'dan`, `'den`, `'tan`, `'ten`, `'ı`,
/// `'i`, `'u`, `'ü`), hyphen-delimited suffixes (`-ler`, `-lar`, `-ya`, `-ye`,
/// `-dan`, `-den`, `-da`, `-de`, `-ta`, `-te`), and common bare attached
/// inflectional suffixes (`ler`, `lar`, `dan`, `den`, `ya`, `ye`, `da`, `de`)
/// while preserving original token casing and guarding short stems against
/// over-stemming.
///
/// Normalization handles Turkish Unicode edge cases cleanly: NFD combining
/// diacritics are composed to NFC and apostrophe variants (`'`, `’`, `‘`, `ʼ`,
/// `´`, `` ` ``) are unified to ASCII `'`. Bare `-ta`/`-te` and `-tan`/`-ten`
/// suffixes are intentionally not stripped without an apostrophe or hyphen
/// boundary to avoid corrupting common nouns such as `salata`, `peçete`, or
/// `kaptan`.
class TurkishSuffixStemmer implements TextNormalizer {
  /// Creates a [TurkishSuffixStemmer].
  ///
  /// [minStemLength] guards bare and hyphen-delimited suffix stripping so
  /// stems shorter than this rune length are left untouched (default: `3`).
  /// Short alphanumeric codes (e.g., `1A`) are still permitted when hyphenated
  /// or apostrophe-delimited. Apostrophe-delimited suffixes require a stem
  /// length of at least `min(2, minStemLength)`.
  const TurkishSuffixStemmer({
    this.minStemLength = defaultMinStemLength,
  }) : assert(minStemLength >= 1, 'minStemLength must be at least 1');

  /// Default minimum rune length retained when stripping attached suffixes.
  static const int defaultMinStemLength = 3;

  /// Minimum rune length required for bare and hyphen-delimited stems.
  final int minStemLength;

  static const int _maxAttachedStripPasses = 3;

  static final RegExp _apostropheVariants =
      RegExp('[\u2018\u2019\u02BC\u00B4`]');
  static final RegExp _disallowedPunctuation = RegExp(
    r"[^\p{L}\p{M}\p{N}\s'_-]",
    unicode: true,
  );
  static final RegExp _whitespaceRun = RegExp(r'\s+');
  static final RegExp _alphanumericCode = RegExp(
    r'^(?:[0-9]+[A-Za-z]+|[A-Za-z]+[0-9]+)$',
  );

  static const Map<String, String> _nfcReplacements = <String, String>{
    'I\u0307': 'İ',
    'i\u0307': 'i',
    'G\u0306': 'Ğ',
    'g\u0306': 'ğ',
    'C\u0327': 'Ç',
    'c\u0327': 'ç',
    'S\u0327': 'Ş',
    's\u0327': 'ş',
    'O\u0308': 'Ö',
    'o\u0308': 'ö',
    'U\u0308': 'Ü',
    'u\u0308': 'ü',
    'A\u0302': 'Â',
    'a\u0302': 'â',
    'I\u0302': 'Î',
    'i\u0302': 'î',
    'U\u0302': 'Û',
    'u\u0302': 'û',
  };

  /// Apostrophe-delimited suffixes ordered longest-first.
  static const List<String> _apostropheSuffixes = <String>[
    'dan',
    'den',
    'tan',
    'ten',
    'lar',
    'ler',
    'ya',
    'ye',
    'da',
    'de',
    'ta',
    'te',
    'a',
    'e',
    'ı',
    'i',
    'u',
    'ü',
  ];

  /// Hyphen-delimited suffixes ordered longest-first.
  static const List<String> _hyphenSuffixes = <String>[
    'dan',
    'den',
    'tan',
    'ten',
    'ler',
    'lar',
    'ya',
    'ye',
    'da',
    'de',
    'ta',
    'te',
  ];

  /// Bare attached suffixes ordered longest-first.
  static const List<String> _bareSuffixes = <String>[
    'dan',
    'den',
    'ler',
    'lar',
    'ya',
    'ye',
    'da',
    'de',
  ];

  @override
  String normalize(String input) {
    final cleaned = _cleanText(input);
    if (cleaned.isEmpty) {
      return '';
    }

    final tokens = cleaned.split(' ');
    final stemmed = <String>[];
    for (final token in tokens) {
      if (token.isEmpty) {
        continue;
      }
      stemmed.add(_stemToken(token));
    }
    return stemmed.join(' ');
  }

  String _stemToken(String token) {
    final strippedApostrophe = _stripApostropheSuffix(token);
    if (strippedApostrophe != null) {
      return strippedApostrophe;
    }

    final strippedHyphen = _stripHyphenSuffix(token);
    if (strippedHyphen != null) {
      return strippedHyphen;
    }

    return _stripBareSuffixes(token);
  }

  String? _stripApostropheSuffix(String token) {
    final aposIndex = token.indexOf("'");
    if (aposIndex <= 0 || aposIndex == token.length - 1) {
      return null;
    }

    final stem = token.substring(0, aposIndex);
    final rawSuffix = token.substring(aposIndex + 1);
    final suffixLower = _turkishLowerCase(rawSuffix);

    if (!_apostropheSuffixes.contains(suffixLower)) {
      return null;
    }

    final stemLen = stem.runes.length;
    final minApostropheLen = math.min(2, minStemLength);
    if (stemLen >= minApostropheLen) {
      return stem;
    }
    return null;
  }

  String? _stripHyphenSuffix(String token) {
    final hyphenIndex = token.lastIndexOf('-');
    if (hyphenIndex <= 0 || hyphenIndex == token.length - 1) {
      return null;
    }

    final stem = token.substring(0, hyphenIndex);
    final suffixLower = _turkishLowerCase(token.substring(hyphenIndex + 1));

    if (!_hyphenSuffixes.contains(suffixLower)) {
      return null;
    }

    final stemLen = stem.runes.length;
    if (stemLen >= minStemLength ||
        (stemLen >= 2 && _alphanumericCode.hasMatch(stem))) {
      return stem;
    }
    return null;
  }

  String _stripBareSuffixes(String token) {
    var current = token;
    for (var pass = 0; pass < _maxAttachedStripPasses; pass++) {
      final lower = _turkishLowerCase(current);
      String? next;

      for (final suffix in _bareSuffixes) {
        if (lower.length > suffix.length && lower.endsWith(suffix)) {
          final candidate =
              current.substring(0, current.length - suffix.length);
          if (candidate.runes.length >= minStemLength) {
            next = candidate;
            break;
          }
        }
      }

      if (next == null) {
        break;
      }
      current = next;
    }
    return current;
  }

  static String _cleanText(String input) {
    var result = input.replaceAll(_apostropheVariants, "'");
    for (final entry in _nfcReplacements.entries) {
      if (result.contains(entry.key)) {
        result = result.replaceAll(entry.key, entry.value);
      }
    }
    result = result.replaceAll(_disallowedPunctuation, ' ');
    result = result.replaceAll(_whitespaceRun, ' ').trim();
    return result;
  }

  static String _turkishLowerCase(String input) {
    final buffer = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == 'İ') {
        buffer.write('i');
      } else if (ch == 'I') {
        buffer.write('ı');
      } else {
        buffer.write(ch);
      }
    }
    var lowered = buffer.toString().toLowerCase();
    if (lowered.contains('i\u0307')) {
      lowered = lowered.replaceAll('i\u0307', 'i');
    }
    return lowered;
  }
}
