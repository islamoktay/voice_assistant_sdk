import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../contracts/entity_resolver.dart';

/// Host-supplied catalog item indexed by [FuzzyCatalogEntityResolver].
@immutable
class CatalogEntry {
  /// Creates a [CatalogEntry].
  const CatalogEntry({
    required this.id,
    required this.displayLabel,
    this.aliases = const <String>[],
    this.field,
  });

  /// Canonical host catalog identifier (e.g., `SKU_WATER_500ML`).
  final String id;

  /// Human-readable label displayed in quick-pick confirmation UI.
  final String displayLabel;

  /// Additional synonyms, abbreviations, or multilingual names for this entry.
  final List<String> aliases;

  /// Optional action field scope (e.g., `item_name`). When `null`, this entry
  /// is eligible for all fields.
  final String? field;
}

/// Fuzzy catalog resolver combining pluggable [TextNormalizer] preprocessing
/// with normalized Levenshtein distance and token-prefix scoring.
///
/// Surface strings (each entry's [CatalogEntry.displayLabel] and
/// [CatalogEntry.aliases]) are pre-normalized and tokenized when the resolver
/// is constructed or updated via [updateCatalog], keeping per-query resolution
/// well within mobile CPU latency budgets even for hundreds of SKUs.
class FuzzyCatalogEntityResolver implements EntityResolver {
  /// Creates a [FuzzyCatalogEntityResolver].
  FuzzyCatalogEntityResolver({
    List<CatalogEntry> entries = const <CatalogEntry>[],
    List<TextNormalizer> normalizers = const <TextNormalizer>[],
    this.highConfidenceThreshold = defaultHighConfidenceThreshold,
    this.topK = defaultTopK,
  })  : assert(
          highConfidenceThreshold >= 0.0 && highConfidenceThreshold <= 1.0,
          'highConfidenceThreshold must be in [0.0, 1.0]',
        ),
        assert(topK >= 1, 'topK must be at least 1'),
        _normalizers = List<TextNormalizer>.unmodifiable(normalizers) {
    updateCatalog(entries);
  }

  /// Default minimum confidence score required for a direct match.
  static const double defaultHighConfidenceThreshold = 0.8;

  /// Default maximum number of ranked candidates returned by [resolve].
  static const int defaultTopK = 3;

  /// Minimum confidence score required for [EntityResolutionResult.isHighConfidence].
  final double highConfidenceThreshold;

  /// Maximum number of ordered [EntityCandidate] items returned by [resolve].
  final int topK;

  final List<TextNormalizer> _normalizers;
  List<_IndexedCatalogEntry> _indexedEntries = const <_IndexedCatalogEntry>[];

  static final RegExp _apostropheVariants =
      RegExp('[\u2018\u2019\u02BC\u00B4`]');
  static final RegExp _disallowedPunctuation = RegExp(
    r"[^\p{L}\p{M}\p{N}\s'_-]",
    unicode: true,
  );
  static final RegExp _whitespaceRun = RegExp(r'\s+');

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

  /// Replaces the indexed catalog atomically (for Fast Loop live refresh).
  ///
  /// Hosts orchestrating through `VoiceAssistantSdk` can also invoke
  /// `VoiceAssistantSdk.refreshCatalog` to trigger this update after syncing
  /// a new catalog snapshot.
  void updateCatalog(List<CatalogEntry> entries) {
    final indexed = <_IndexedCatalogEntry>[];
    for (final entry in entries) {
      final seen = <String>{};
      final forms = <_NormalizedForm>[];

      void addSurface(String raw) {
        final form = _normalizeForm(raw);
        if (form == null) {
          return;
        }
        final dedupKey = '${form.trText}\u0000${form.enText ?? ''}';
        if (seen.add(dedupKey)) {
          forms.add(form);
        }
      }

      addSurface(entry.displayLabel);
      for (final alias in entry.aliases) {
        addSurface(alias);
      }

      indexed.add(_IndexedCatalogEntry(entry: entry, forms: forms));
    }
    _indexedEntries = List<_IndexedCatalogEntry>.unmodifiable(indexed);
  }

  /// Current number of indexed catalog entries.
  int get catalogSize => _indexedEntries.length;

  @override
  Future<EntityResolutionResult> resolve({
    required String field,
    required String rawValue,
  }) async {
    final queryForm = _normalizeForm(rawValue);
    if (queryForm == null || _indexedEntries.isEmpty) {
      return EntityResolutionResult(
        confidence: 0.0,
        candidates: const <EntityCandidate>[],
        highConfidenceThreshold: highConfidenceThreshold,
      );
    }

    final scored = <_ScoredEntry>[];
    for (final indexed in _indexedEntries) {
      final entryField = indexed.entry.field;
      if (entryField != null && entryField != field) {
        continue;
      }

      var bestScore = 0.0;
      for (final form in indexed.forms) {
        final score = _scoreForms(queryForm, form);
        if (score > bestScore) {
          bestScore = score;
          if (bestScore == 1.0) {
            break;
          }
        }
      }

      if (bestScore > 0.0) {
        scored.add(_ScoredEntry(entry: indexed.entry, score: bestScore));
      }
    }

    if (scored.isEmpty) {
      return EntityResolutionResult(
        confidence: 0.0,
        candidates: const <EntityCandidate>[],
        highConfidenceThreshold: highConfidenceThreshold,
      );
    }

    scored.sort((_ScoredEntry a, _ScoredEntry b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) {
        return scoreCmp;
      }
      final labelCmp = a.entry.displayLabel.compareTo(b.entry.displayLabel);
      if (labelCmp != 0) {
        return labelCmp;
      }
      return a.entry.id.compareTo(b.entry.id);
    });

    final limit = math.min(topK, scored.length);
    final candidates = List<EntityCandidate>.generate(
      limit,
      (int i) => EntityCandidate(
        id: scored[i].entry.id,
        displayLabel: scored[i].entry.displayLabel,
        confidence: scored[i].score,
      ),
      growable: false,
    );

    final best = candidates.first;
    return EntityResolutionResult(
      resolvedId: best.id,
      confidence: best.confidence,
      candidates: List<EntityCandidate>.unmodifiable(candidates),
      highConfidenceThreshold: highConfidenceThreshold,
    );
  }

  _NormalizedForm? _normalizeForm(String raw) {
    var text = _cleanText(raw);
    if (text.isEmpty) {
      return null;
    }

    for (final normalizer in _normalizers) {
      text = _cleanText(normalizer.normalize(text));
      if (text.isEmpty) {
        return null;
      }
    }

    final trText = _lowerCase(text, turkishI: true);
    final hasAsciiCapitalI = text.contains('I');
    final enText = hasAsciiCapitalI ? _lowerCase(text, turkishI: false) : null;

    return _NormalizedForm(
      trText: trText,
      trRunes: trText.runes.toList(growable: false),
      trTokens: trText.split(' '),
      enText: enText,
      enRunes: enText?.runes.toList(growable: false),
      enTokens: enText?.split(' '),
    );
  }

  static double _scoreForms(_NormalizedForm query, _NormalizedForm candidate) {
    var best = _scoreVariant(
      query.trText,
      query.trRunes,
      query.trTokens,
      candidate.trText,
      candidate.trRunes,
      candidate.trTokens,
    );
    if (best == 1.0) {
      return 1.0;
    }

    if (query.enText != null || candidate.enText != null) {
      final qText = query.enText ?? query.trText;
      final qRunes = query.enRunes ?? query.trRunes;
      final qTokens = query.enTokens ?? query.trTokens;
      final cText = candidate.enText ?? candidate.trText;
      final cRunes = candidate.enRunes ?? candidate.trRunes;
      final cTokens = candidate.enTokens ?? candidate.trTokens;

      final enScore = _scoreVariant(
        qText,
        qRunes,
        qTokens,
        cText,
        cRunes,
        cTokens,
      );
      if (enScore > best) {
        best = enScore;
      }
    }

    return best;
  }

  static double _scoreVariant(
    String qText,
    List<int> qRunes,
    List<String> qTokens,
    String cText,
    List<int> cRunes,
    List<String> cTokens,
  ) {
    if (qText == cText) {
      return 1.0;
    }

    final levScore = _normalizedLevenshtein(qRunes, cRunes);
    final tokenScore = _tokenPrefixScore(qTokens, cTokens);
    return math.max(levScore, tokenScore);
  }

  static double _tokenPrefixScore(
    List<String> qTokens,
    List<String> cTokens,
  ) {
    if (qTokens.isEmpty || cTokens.isEmpty) {
      return 0.0;
    }

    final usedCandidate = List<bool>.filled(cTokens.length, false);
    var total = 0.0;

    for (final qt in qTokens) {
      var bestTokenScore = 0.0;
      var bestIdx = -1;

      for (var j = 0; j < cTokens.length; j++) {
        if (usedCandidate[j]) {
          continue;
        }
        final ct = cTokens[j];
        final score = _scoreTokenPair(qt, ct);
        if (score > bestTokenScore) {
          bestTokenScore = score;
          bestIdx = j;
          if (bestTokenScore == 1.0) {
            break;
          }
        }
      }

      if (bestIdx != -1) {
        usedCandidate[bestIdx] = true;
        total += bestTokenScore;
      }
    }

    final avgQueryScore = total / qTokens.length;
    final coverage = math.min(qTokens.length, cTokens.length) /
        math.max(qTokens.length, cTokens.length);
    final combined = avgQueryScore * (0.5 + 0.5 * coverage);
    // Reserve 1.0 exclusively for exact normalized string equality.
    return math.min(0.99, combined);
  }

  static double _scoreTokenPair(String qt, String ct) {
    if (qt == ct) {
      return 1.0;
    }
    if (ct.startsWith(qt)) {
      return 0.55 + 0.45 * (qt.length / ct.length);
    }
    if (qt.startsWith(ct)) {
      return 0.5 + 0.35 * (ct.length / qt.length);
    }
    final lev = _normalizedLevenshtein(
      qt.runes.toList(growable: false),
      ct.runes.toList(growable: false),
    );
    return lev >= 0.6 ? lev : 0.0;
  }

  static double _normalizedLevenshtein(List<int> a, List<int> b) {
    final m = a.length;
    final n = b.length;
    if (m == 0 || n == 0) {
      return 0.0;
    }

    final rows = m >= n ? a : b;
    final cols = m >= n ? b : a;
    final colLen = cols.length;

    var prev = List<int>.generate(colLen + 1, (int j) => j);
    var curr = List<int>.filled(colLen + 1, 0);

    for (var i = 1; i <= rows.length; i++) {
      curr[0] = i;
      final rowChar = rows[i - 1];
      for (var j = 1; j <= colLen; j++) {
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

    return 1.0 - (prev[colLen] / math.max(m, n));
  }

  static String _cleanText(String input) {
    var result = input.replaceAll(_apostropheVariants, "'");
    for (final entry in _nfcReplacements.entries) {
      if (result.contains(entry.key)) {
        result = result.replaceAll(entry.key, entry.value);
      }
    }
    result = result.replaceAll(_disallowedPunctuation, ' ');
    return result.replaceAll(_whitespaceRun, ' ').trim();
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
    if (lowered.contains('i\u0307')) {
      lowered = lowered.replaceAll('i\u0307', 'i');
    }
    return lowered;
  }
}

class _NormalizedForm {
  const _NormalizedForm({
    required this.trText,
    required this.trRunes,
    required this.trTokens,
    required this.enText,
    required this.enRunes,
    required this.enTokens,
  });

  final String trText;
  final List<int> trRunes;
  final List<String> trTokens;
  final String? enText;
  final List<int>? enRunes;
  final List<String>? enTokens;
}

class _IndexedCatalogEntry {
  const _IndexedCatalogEntry({
    required this.entry,
    required this.forms,
  });

  final CatalogEntry entry;
  final List<_NormalizedForm> forms;
}

class _ScoredEntry {
  const _ScoredEntry({
    required this.entry,
    required this.score,
  });

  final CatalogEntry entry;
  final double score;
}
