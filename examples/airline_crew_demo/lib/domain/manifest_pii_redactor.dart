import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Manifest-aware [PiiRedactor] keeping passenger names, booking PNRs, and
/// contact identifiers strictly out of offline correction-delta telemetry.
///
/// Handles Turkish Unicode edge cases (`İ`/`I`/`ı`/`i`, NFC vs. NFD combining
/// diacritics, apostrophe variants `'`, `’`, and attached case suffixes such as
/// `"Ahmet Yılmaz'a"`).
class ManifestPiiRedactor implements PiiRedactor {
  /// Creates a [ManifestPiiRedactor] initialized with flight manifest data.
  ManifestPiiRedactor({
    Iterable<String> passengerNames = const <String>[],
    Iterable<String> knownPnrs = const <String>[],
  })  : _manifestPatterns = _buildNamePatterns(passengerNames),
        _knownPnrPatterns = _buildPnrPatterns(knownPnrs);

  static const String passengerPlaceholder = '[PASSENGER]';
  static const String pnrPlaceholder = '[PNR]';
  static const String emailPlaceholder = '[EMAIL]';
  static const String phonePlaceholder = '[PHONE]';
  static const String idPlaceholder = '[ID]';

  static final RegExp _labeledPnrPattern = RegExp(
    r'\b(pnr|rezervasyon|booking|ref(?:erence)?)\s*[:#-]?\s*([A-Za-z0-9]{6})\b',
    caseSensitive: false,
  );
  // Matches 6-char uppercase alphanumeric tokens containing at least one letter
  // and one digit (avoids false positives on plain words, seat codes like 14A,
  // and cabin locations like GALLEY_FWD / LAV_2L / DOOR_1R).
  static final RegExp _mixedPnrPattern = RegExp(
    r'(?<![A-Za-z0-9_])(?=[A-Z0-9]{6}(?![A-Za-z0-9_]))(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{6}',
  );
  static final RegExp _emailPattern = RegExp(
    r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b',
  );
  static final RegExp _phonePattern = RegExp(
    r'(?<!\w)(?:\+?\d{1,3}[\s.-]?)?(?:\(?\d{3}\)?[\s.-]?)\d{3}[\s.-]?\d{2}[\s.-]?\d{2}(?!\w)',
  );
  static final RegExp _longIdPattern = RegExp(r'\b\d{8,}\b');

  static final RegExp _apostropheVariants =
      RegExp('[\u2018\u2019\u02BC\u00B4`]');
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
  };

  final List<RegExp> _manifestPatterns;
  final List<RegExp> _knownPnrPatterns;

  @override
  String redact(String transcript) {
    var result = _normalizeUnicode(transcript);

    for (final pattern in _manifestPatterns) {
      result = result.replaceAll(pattern, passengerPlaceholder);
    }
    for (final pattern in _knownPnrPatterns) {
      result = result.replaceAll(pattern, pnrPlaceholder);
    }

    result = result.replaceAllMapped(
      _labeledPnrPattern,
      (Match m) => '${m.group(1)} $pnrPlaceholder',
    );
    result = result.replaceAll(_mixedPnrPattern, pnrPlaceholder);
    result = result.replaceAll(_emailPattern, emailPlaceholder);
    result = result.replaceAll(_phonePattern, phonePlaceholder);
    result = result.replaceAll(_longIdPattern, idPlaceholder);
    return result;
  }

  static List<RegExp> _buildNamePatterns(Iterable<String> names) {
    final cleaned = names
        .map((String name) => _normalizeUnicode(name).trim())
        .where((String name) => name.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort((String a, String b) => b.length.compareTo(a.length));

    return cleaned.map((String name) {
      final tokenPattern = name
          .split(RegExp(r'\s+'))
          .map(_escapeTurkishInsensitive)
          .join(r'\s+');
      // Match optional Turkish apostrophe/letter suffix (e.g., "'a", "'ın", "ya")
      // immediately attached to the manifest name.
      return RegExp(
        "(?<![\\p{L}\\p{N}])$tokenPattern(?:'[\\p{L}]+)?(?![\\p{L}\\p{N}])",
        unicode: true,
      );
    }).toList(growable: false);
  }

  static List<RegExp> _buildPnrPatterns(Iterable<String> pnrs) {
    return pnrs
        .map((String pnr) => pnr.trim())
        .where((String pnr) => pnr.isNotEmpty)
        .toSet()
        .map(
          (String pnr) => RegExp(
            '(?<![A-Za-z0-9_])${RegExp.escape(pnr)}(?![A-Za-z0-9_])',
            caseSensitive: false,
          ),
        )
        .toList(growable: false);
  }

  static String _escapeTurkishInsensitive(String token) {
    final buffer = StringBuffer();
    for (final rune in token.runes) {
      final ch = String.fromCharCode(rune);
      switch (ch) {
        case 'i':
        case 'İ':
          buffer.write('[iİI]');
        case 'ı':
        case 'I':
          buffer.write('[ıIi]');
        case 'ğ':
        case 'Ğ':
          buffer.write('[ğĞ]');
        case 'ş':
        case 'Ş':
          buffer.write('[şŞ]');
        case 'ç':
        case 'Ç':
          buffer.write('[çÇ]');
        case 'ö':
        case 'Ö':
          buffer.write('[öÖ]');
        case 'ü':
        case 'Ü':
          buffer.write('[üÜ]');
        default:
          if (RegExp(r'[A-Za-z]').hasMatch(ch)) {
            buffer.write('[${ch.toLowerCase()}${ch.toUpperCase()}]');
          } else {
            buffer.write(RegExp.escape(ch));
          }
      }
    }
    return buffer.toString();
  }

  static String _normalizeUnicode(String input) {
    var result = input.replaceAll(_apostropheVariants, "'");
    for (final entry in _nfcReplacements.entries) {
      if (result.contains(entry.key)) {
        result = result.replaceAll(entry.key, entry.value);
      }
    }
    return result;
  }
}
