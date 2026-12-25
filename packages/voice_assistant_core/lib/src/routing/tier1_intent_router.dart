import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../contracts/action_registry.dart';

/// Result produced when [Tier1IntentRouter.match] handles a transcript on the
/// deterministic fast path without invoking an LLM.
@immutable
class Tier1RouteMatch {
  /// Creates a [Tier1RouteMatch].
  ///
  /// [score] must be in `[0.0, 1.0]`, where `1.0` indicates an exact regex or
  /// literal phrase match.
  Tier1RouteMatch({
    required this.tool,
    Map<String, Object?> args = const <String, Object?>{},
    required this.score,
    required this.matchedPattern,
  })  : assert(score >= 0.0 && score <= 1.0, 'score must be in [0.0, 1.0]'),
        args = Map<String, Object?>.unmodifiable(args);

  /// Matched [ActionSchema.name].
  final String tool;

  /// Extracted argument map populated from named regex capture groups.
  final Map<String, Object?> args;

  /// Match confidence score in `[0.0, 1.0]`.
  final double score;

  /// Original pattern string from [ActionSchema.fastPathPatterns] that matched.
  final String matchedPattern;

  @override
  String toString() =>
      'Tier1RouteMatch(tool: $tool, args: $args, score: $score, '
      'matchedPattern: $matchedPattern)';
}

/// Deterministic Tier-1 intent router that bypasses LLM inference for
/// high-confidence commands declared in [ActionSchema.fastPathPatterns].
///
/// Evaluation runs in two stages:
/// 1. Exact case-insensitive normalized matching (regex patterns with named
///    capture groups into [Tier1RouteMatch.args], or exact literal phrases).
/// 2. Normalized Levenshtein fuzzy matching across literal phrases meeting
///    [fuzzyThreshold].
///
/// Normalization handles Turkish and English text cleanly: NFD combining
/// diacritics are composed to NFC, apostrophe variants are unified to `'`,
/// surrounding/sentence punctuation and repeated whitespace are stripped, and
/// Turkish `İ`/`I`/`ı`/`i` case-folding is respected with an English `I -> i`
/// fallback when ASCII `I` is present.
class Tier1IntentRouter {
  /// Creates a [Tier1IntentRouter].
  const Tier1IntentRouter({
    this.fuzzyThreshold = defaultFuzzyThreshold,
  }) : assert(
          fuzzyThreshold >= 0.0 && fuzzyThreshold <= 1.0,
          'fuzzyThreshold must be between 0.0 and 1.0',
        );

  /// Default minimum normalized Levenshtein similarity for literal phrases.
  static const double defaultFuzzyThreshold = 0.85;

  /// Minimum normalized Levenshtein similarity required for a fuzzy match.
  final double fuzzyThreshold;

  static final RegExp _regexMetaPattern = RegExp(r'[\^$()\[\]{}*+?|\\.]');
  static final RegExp _apostropheVariants =
      RegExp('[\u2018\u2019\u02BC\u00B4`]');
  static final RegExp _disallowedPunctuation = RegExp(
    r"[^\p{L}\p{M}\p{N}\s'_-]",
    unicode: true,
  );
  static final RegExp _whitespaceRun = RegExp(r'\s+');
  static final RegExp _edgeTrimChars = RegExp(r"^[\s'-]+|[\s'-]+$");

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

  /// Matches [transcript] against each action's [ActionSchema.fastPathPatterns].
  ///
  /// Returns a [Tier1RouteMatch] on match, or `null` when the transcript should
  /// fall through to Tier-2 LLM inference.
  Tier1RouteMatch? match(String transcript, List<ActionSchema> actions) {
    final casedNorm = _normalizeText(transcript);
    if (casedNorm.isEmpty) {
      return null;
    }

    final transcriptTr = _lowerCase(casedNorm, turkishI: true);
    final hasAsciiCapitalI = casedNorm.contains('I');
    final transcriptEn = hasAsciiCapitalI
        ? _lowerCase(casedNorm, turkishI: false)
        : transcriptTr;

    Tier1RouteMatch? bestFuzzyMatch;

    for (final action in actions) {
      for (final rawPattern in action.fastPathPatterns) {
        if (rawPattern.trim().isEmpty) {
          continue;
        }

        if (_isLiteralPattern(rawPattern)) {
          final patternCased = _normalizeText(rawPattern);
          if (patternCased.isEmpty) {
            continue;
          }

          final patternTr = _lowerCase(patternCased, turkishI: true);
          final checkEnglish = hasAsciiCapitalI || patternCased.contains('I');
          final patternEn = checkEnglish
              ? _lowerCase(patternCased, turkishI: false)
              : patternTr;

          if (transcriptTr == patternTr ||
              (checkEnglish && transcriptEn == patternEn)) {
            return Tier1RouteMatch(
              tool: action.name,
              score: 1.0,
              matchedPattern: rawPattern,
            );
          }

          var similarity = _normalizedLevenshtein(transcriptTr, patternTr);
          if (checkEnglish) {
            final enSimilarity =
                _normalizedLevenshtein(transcriptEn, patternEn);
            if (enSimilarity > similarity) {
              similarity = enSimilarity;
            }
          }

          if (similarity >= fuzzyThreshold &&
              (bestFuzzyMatch == null || similarity > bestFuzzyMatch.score)) {
            bestFuzzyMatch = Tier1RouteMatch(
              tool: action.name,
              score: similarity,
              matchedPattern: rawPattern,
            );
          }
        } else {
          final regexMatch = _matchRegexPattern(
            rawPattern: rawPattern,
            casedNorm: casedNorm,
            transcriptTr: transcriptTr,
            transcriptEn: transcriptEn,
            transcriptHasAsciiCapitalI: hasAsciiCapitalI,
          );
          if (regexMatch != null) {
            return Tier1RouteMatch(
              tool: action.name,
              args: _extractNamedGroups(regexMatch),
              score: 1.0,
              matchedPattern: rawPattern,
            );
          }
        }
      }
    }

    return bestFuzzyMatch;
  }

  static bool _isLiteralPattern(String pattern) =>
      !_regexMetaPattern.hasMatch(pattern);

  static RegExpMatch? _matchRegexPattern({
    required String rawPattern,
    required String casedNorm,
    required String transcriptTr,
    required String transcriptEn,
    required bool transcriptHasAsciiCapitalI,
  }) {
    final basePattern = _normalizeApostrophesAndNfc(rawPattern.trim());

    // First try matching against the case-preserving normalized transcript so
    // captured values (e.g., seat codes like "22F") retain original casing.
    final casedRegex = RegExp(basePattern, caseSensitive: false, unicode: true);
    final directMatch = casedRegex.firstMatch(casedNorm);
    if (directMatch != null) {
      return directMatch;
    }

    // Fall back to Turkish-safe lowercasing for İ/I/ı/i differences that Dart's
    // locale-independent RegExp case folding does not equate.
    final trPattern = _normalizeRegexPattern(basePattern, turkishI: true);
    final trRegex = RegExp(trPattern, caseSensitive: false, unicode: true);
    final trMatch = trRegex.firstMatch(transcriptTr);
    if (trMatch != null) {
      return trMatch;
    }

    // When ASCII 'I' appears in either input, also try English I -> i folding.
    if (transcriptHasAsciiCapitalI || basePattern.contains('I')) {
      final enPattern = _normalizeRegexPattern(basePattern, turkishI: false);
      final enRegex = RegExp(enPattern, caseSensitive: false, unicode: true);
      final enMatch = enRegex.firstMatch(transcriptEn);
      if (enMatch != null) {
        return enMatch;
      }
    }

    return null;
  }

  static Map<String, Object?> _extractNamedGroups(RegExpMatch match) {
    final args = <String, Object?>{};
    for (final name in match.groupNames) {
      final value = match.namedGroup(name);
      if (value != null) {
        args[name] = value;
      }
    }
    return args;
  }

  static String _normalizeApostrophesAndNfc(String input) {
    var result = input.replaceAll(_apostropheVariants, "'");
    for (final entry in _nfcReplacements.entries) {
      if (result.contains(entry.key)) {
        result = result.replaceAll(entry.key, entry.value);
      }
    }
    return result;
  }

  static String _normalizeText(String input) {
    final composed = _normalizeApostrophesAndNfc(input);
    final withoutPunctuation = composed.replaceAll(_disallowedPunctuation, ' ');
    final collapsed = withoutPunctuation.replaceAll(_whitespaceRun, ' ');
    return collapsed.replaceAll(_edgeTrimChars, '');
  }

  static String _lowerCase(String input, {required bool turkishI}) {
    final buffer = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == 'İ') {
        buffer.write('i');
      } else if (ch == 'I') {
        buffer.write(turkishI ? 'ı' : 'i');
      } else {
        buffer.write(ch);
      }
    }
    var lowered = buffer.toString().toLowerCase();
    // Guard against any combining dot above introduced by locale-independent
    // lowercasing (e.g., if an uncomposed sequence slipped through).
    if (lowered.contains('i\u0307')) {
      lowered = lowered.replaceAll('i\u0307', 'i');
    }
    return lowered;
  }

  /// Applies Turkish/English `İ`/`I` folding only to literal segments outside
  /// escape sequences, named capture group names, and character classes so
  /// constructs like `\D`, `\p{L}`, `(?<groupId>...)`, and `[G-I]` stay intact.
  static String _normalizeRegexPattern(
    String pattern, {
    required bool turkishI,
  }) {
    final buffer = StringBuffer();
    var inCharClass = false;
    var i = 0;

    while (i < pattern.length) {
      final ch = pattern[i];

      if (ch == r'\' && i + 1 < pattern.length) {
        final next = pattern[i + 1];
        if ((next == 'p' || next == 'P' || next == 'u') &&
            i + 2 < pattern.length &&
            pattern[i + 2] == '{') {
          final closeIdx = pattern.indexOf('}', i + 3);
          if (closeIdx != -1) {
            buffer.write(pattern.substring(i, closeIdx + 1));
            i = closeIdx + 1;
            continue;
          }
        }
        buffer
          ..write(ch)
          ..write(next);
        i += 2;
        continue;
      }

      if (!inCharClass &&
          ch == '(' &&
          i + 2 < pattern.length &&
          pattern[i + 1] == '?' &&
          pattern[i + 2] == '<') {
        final closeIdx = pattern.indexOf('>', i + 3);
        if (closeIdx != -1) {
          buffer.write(pattern.substring(i, closeIdx + 1));
          i = closeIdx + 1;
          continue;
        }
      }

      if (!inCharClass && ch == '[') {
        inCharClass = true;
        buffer.write(ch);
        i += 1;
        continue;
      }

      if (inCharClass && ch == ']') {
        inCharClass = false;
        buffer.write(ch);
        i += 1;
        continue;
      }

      if (ch == 'İ') {
        buffer.write('i');
      } else if (!inCharClass && ch == 'I') {
        buffer.write(turkishI ? 'ı' : 'i');
      } else {
        buffer.write(ch);
      }
      i += 1;
    }

    return buffer.toString();
  }

  static double _normalizedLevenshtein(String a, String b) {
    if (a == b) {
      return 1.0;
    }
    final aRunes = a.runes.toList(growable: false);
    final bRunes = b.runes.toList(growable: false);
    final m = aRunes.length;
    final n = bRunes.length;
    if (m == 0 || n == 0) {
      return 0.0;
    }

    final distance = _levenshteinDistance(aRunes, bRunes);
    return 1.0 - (distance / math.max(m, n));
  }

  static int _levenshteinDistance(List<int> a, List<int> b) {
    // Keep the shorter list along the columns for O(min(m, n)) memory.
    final rows = a.length >= b.length ? a : b;
    final cols = a.length >= b.length ? b : a;

    var prev = List<int>.generate(cols.length + 1, (int j) => j);
    var curr = List<int>.filled(cols.length + 1, 0);

    for (var i = 1; i <= rows.length; i++) {
      curr[0] = i;
      final rowChar = rows[i - 1];
      for (var j = 1; j <= cols.length; j++) {
        final cost = rowChar == cols[j - 1] ? 0 : 1;
        final deletion = prev[j] + 1;
        final insertion = curr[j - 1] + 1;
        final substitution = prev[j - 1] + cost;
        curr[j] = math.min(math.min(deletion, insertion), substitution);
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    return prev[cols.length];
  }
}
