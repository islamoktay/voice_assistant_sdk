import 'dart:math' as math;
import 'dart:typed_data';

import '../audio/pcm_resampler.dart';
import '../contracts/wake_word_engine.dart';
import 'stt_engine.dart';
import 'vad_engine.dart';

/// Built-in offline [WakeWordEngine] that reuses an already-loaded [SttEngine]
/// (and optional [VadEngine]) — zero extra model weights required.
///
/// Maintains a rolling PCM window and skips VAD/STT completely while frame RMS
/// energy stays below [WakeWordConfig.speechEnergyThreshold]. Supports exact
/// and fuzzy Levenshtein wake-phrase matching across Turkish & English Unicode,
/// cooldown suppression, and one-shot `trailingTranscript` extraction.
///
/// Lifecycle note: [dispose] marks this detector disposed without disposing the
/// borrowed [sttEngine] or [vadEngine].
class SttWakeWordEngine implements WakeWordEngine {
  /// Creates an [SttWakeWordEngine].
  SttWakeWordEngine({
    required this.sttEngine,
    this.vadEngine,
    this.forcedLanguage,
    this.rollingWindowDuration = const Duration(milliseconds: 2500),
    this.checkInterval = const Duration(milliseconds: 500),
    DateTime Function()? clock,
  })  : assert(
          rollingWindowDuration > Duration.zero,
          'rollingWindowDuration must be positive',
        ),
        assert(checkInterval > Duration.zero, 'checkInterval must be positive'),
        _clock = clock ?? DateTime.now;

  /// Borrowed offline STT engine used to transcribe speech windows.
  final SttEngine sttEngine;

  /// Optional borrowed VAD engine used to trim silence before transcription.
  final VadEngine? vadEngine;

  /// Optional ISO 639-1 language code forwarded to [SttEngine.transcribe].
  final String? forcedLanguage;

  /// Length of the rolling audio window inspected for wake phrases.
  final Duration rollingWindowDuration;

  /// Minimum new audio accumulated between consecutive STT checks during
  /// active speech.
  final Duration checkInterval;

  final DateTime Function() _clock;

  WakeWordConfig? _config;
  List<_CompiledWakePhrase> _phrases = const <_CompiledWakePhrase>[];
  List<int> _rollingSamples = <int>[];
  int _maxWindowSamples = 0;
  int _checkIntervalSamples = 0;
  int _samplesSinceLastCheck = 0;
  bool _hasActiveSpeech = false;
  DateTime? _lastDetectionTime;
  bool _disposed = false;

  @override
  bool get isLoaded => _config != null && !_disposed;

  @override
  Future<void> load(WakeWordConfig config, {String? modelPath}) async {
    if (_disposed) {
      throw StateError('SttWakeWordEngine has already been disposed.');
    }
    _config = config;
    _phrases = config.wakePhrases
        .map(_CompiledWakePhrase.fromRaw)
        .where((p) => p.turkishTokens.isNotEmpty)
        .toList(growable: false);
    if (_phrases.isEmpty) {
      throw ArgumentError.value(
        config.wakePhrases,
        'config.wakePhrases',
        'At least one wake phrase must contain alphanumeric characters.',
      );
    }
    _maxWindowSamples = math.max(
      1,
      (config.sampleRateHz * rollingWindowDuration.inMilliseconds) ~/ 1000,
    );
    _checkIntervalSamples = math.max(
      1,
      (config.sampleRateHz * checkInterval.inMilliseconds) ~/ 1000,
    );
    reset();
  }

  @override
  Future<WakeWordDetection?> processFrame(
    Int16List pcmFrame, {
    int sampleRateHz = 16000,
  }) async {
    final config = _config;
    if (_disposed || config == null || pcmFrame.isEmpty) {
      return null;
    }

    final now = _clock().toUtc();
    final lastDetection = _lastDetectionTime;
    if (lastDetection != null &&
        now.difference(lastDetection) < config.cooldown) {
      return null;
    }

    final targetRate = config.sampleRateHz;
    final normalizedFrame = sampleRateHz == targetRate
        ? pcmFrame
        : PcmResampler.resample(
            pcmFrame,
            fromSampleRateHz: sampleRateHz,
            toSampleRateHz: targetRate,
          );

    final rms = computePcm16Rms(normalizedFrame);
    final isSpeechFrame = rms >= config.speechEnergyThreshold;

    if (!isSpeechFrame && !_hasActiveSpeech) {
      return null;
    }

    _appendSamples(normalizedFrame);
    _samplesSinceLastCheck += normalizedFrame.length;

    final speechJustEnded = !isSpeechFrame && _hasActiveSpeech;
    if (isSpeechFrame) {
      _hasActiveSpeech = true;
    }

    if (!speechJustEnded && _samplesSinceLastCheck < _checkIntervalSamples) {
      return null;
    }

    _samplesSinceLastCheck = 0;
    final window = Int16List.fromList(_rollingSamples);

    if (speechJustEnded) {
      // Clear pending flag so pure silence following this check won't re-run STT.
      _hasActiveSpeech = false;
    }

    final vad = vadEngine;
    final speechAudio = vad == null
        ? window
        : await vad.trimSilence(window, sampleRateHz: targetRate);
    if (_disposed || speechAudio.isEmpty) {
      return null;
    }

    final transcription = await sttEngine.transcribe(
      speechAudio,
      sampleRateHz: targetRate,
      forcedLanguage: forcedLanguage,
    );
    if (_disposed) {
      return null;
    }

    final match = _matchWakePhrase(
      transcription.text,
      sensitivity: config.sensitivity,
      detectedAt: _clock().toUtc(),
    );
    if (match != null) {
      _lastDetectionTime = match.detectedAt;
      reset();
    }
    return match;
  }

  @override
  void reset() {
    _rollingSamples = <int>[];
    _samplesSinceLastCheck = 0;
    _hasActiveSpeech = false;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    reset();
  }

  void _appendSamples(Int16List frame) {
    _rollingSamples.addAll(frame);
    if (_rollingSamples.length > _maxWindowSamples) {
      final excess = _rollingSamples.length - _maxWindowSamples;
      _rollingSamples.removeRange(0, excess);
    }
  }

  WakeWordDetection? _matchWakePhrase(
    String transcript, {
    required double sensitivity,
    required DateTime detectedAt,
  }) {
    final trimmed = transcript.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final rawTokens = _tokenizeWithSpans(trimmed);
    if (rawTokens.isEmpty) {
      return null;
    }

    final turkishTokens = rawTokens
        .map((t) => _foldTurkish(t.text))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final englishTokens = rawTokens
        .map((t) => _foldEnglish(t.text))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    final threshold = (1.0 - sensitivity * 0.30).clamp(0.65, 0.98);

    WakeWordDetection? best;
    for (final phrase in _phrases) {
      final phraseLen = phrase.turkishTokens.length;
      if (rawTokens.length < phraseLen) {
        continue;
      }

      for (var start = 0; start <= rawTokens.length - phraseLen; start++) {
        final end = start + phraseLen;
        final trCandidate = turkishTokens.sublist(start, end).join(' ');
        final enCandidate = englishTokens.sublist(start, end).join(' ');

        final trScore = trCandidate == phrase.turkishJoined
            ? 1.0
            : _normalizedSimilarity(trCandidate, phrase.turkishJoined);
        final enScore = enCandidate == phrase.englishJoined
            ? 1.0
            : _normalizedSimilarity(enCandidate, phrase.englishJoined);
        final score = math.max(trScore, enScore);

        if (score >= threshold && (best == null || score > best.confidence)) {
          final tailStart = rawTokens[end - 1].end;
          final rawTail = tailStart < trimmed.length
              ? trimmed.substring(tailStart).replaceFirst(
                    RegExp(r'^[\s,.;:!?—–\-]+'),
                    '',
                  )
              : '';
          final trailing = rawTail.trim().isEmpty ? null : rawTail.trim();
          best = WakeWordDetection(
            wakePhrase: phrase.raw,
            confidence: score,
            detectedAt: detectedAt,
            trailingTranscript: trailing,
          );
        }
      }
    }

    return best;
  }

  /// Computes root-mean-square energy of mono signed 16-bit PCM samples.
  static double computePcm16Rms(Int16List samples) {
    if (samples.isEmpty) {
      return 0.0;
    }
    var sumSquares = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i].toDouble();
      sumSquares += s * s;
    }
    return math.sqrt(sumSquares / samples.length);
  }
}

class _TokenSpan {
  const _TokenSpan({required this.text, required this.end});

  final String text;
  final int end;
}

class _CompiledWakePhrase {
  const _CompiledWakePhrase({
    required this.raw,
    required this.turkishTokens,
    required this.turkishJoined,
    required this.englishJoined,
  });

  factory _CompiledWakePhrase.fromRaw(String raw) {
    final spans = _tokenizeWithSpans(raw);
    final trTokens = spans
        .map((s) => _foldTurkish(s.text))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final enTokens = spans
        .map((s) => _foldEnglish(s.text))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    return _CompiledWakePhrase(
      raw: raw,
      turkishTokens: trTokens,
      turkishJoined: trTokens.join(' '),
      englishJoined: enTokens.join(' '),
    );
  }

  final String raw;
  final List<String> turkishTokens;
  final String turkishJoined;
  final String englishJoined;
}

final RegExp _tokenPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);

List<_TokenSpan> _tokenizeWithSpans(String input) {
  final normalized = _normalizeUnicode(input);
  final spans = <_TokenSpan>[];
  for (final match in _tokenPattern.allMatches(normalized)) {
    spans.add(_TokenSpan(text: match.group(0)!, end: match.end));
  }
  return spans;
}

String _normalizeUnicode(String input) {
  // Collapse Turkish NFD combining diacritics into NFC & unify apostrophes.
  return input
      .replaceAll('\u2018', "'")
      .replaceAll('\u2019', "'")
      .replaceAll('\u02BC', "'")
      .replaceAll('\u00B4', "'")
      .replaceAll('`', "'")
      .replaceAll('I\u0307', 'İ')
      .replaceAll('i\u0307', 'i')
      .replaceAll('C\u0327', 'Ç')
      .replaceAll('c\u0327', 'ç')
      .replaceAll('G\u0306', 'Ğ')
      .replaceAll('g\u0306', 'ğ')
      .replaceAll('O\u0308', 'Ö')
      .replaceAll('o\u0308', 'ö')
      .replaceAll('S\u0327', 'Ş')
      .replaceAll('s\u0327', 'ş')
      .replaceAll('U\u0308', 'Ü')
      .replaceAll('u\u0308', 'ü');
}

String _foldTurkish(String token) =>
    token.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();

String _foldEnglish(String token) =>
    token.replaceAll('İ', 'i').replaceAll('I', 'i').toLowerCase();

double _normalizedSimilarity(String a, String b) {
  if (a.isEmpty && b.isEmpty) {
    return 1.0;
  }
  final maxLen = math.max(a.runes.length, b.runes.length);
  if (maxLen == 0) {
    return 1.0;
  }
  final distance = _levenshtein(a.runes.toList(), b.runes.toList());
  return 1.0 - (distance / maxLen);
}

int _levenshtein(List<int> a, List<int> b) {
  if (a.isEmpty) {
    return b.length;
  }
  if (b.isEmpty) {
    return a.length;
  }
  var prev = List<int>.generate(b.length + 1, (int i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 0; i < a.length; i++) {
    curr[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final cost = a[i] == b[j] ? 0 : 1;
      curr[j + 1] = math.min(
        math.min(curr[j] + 1, prev[j + 1] + 1),
        prev[j] + cost,
      );
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}
