import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'native_worker_isolate.dart';
import 'stt_native_engine.dart';

// ---------------------------------------------------------------------------
// Configuration & Pure-Dart Cabin Noise Suppression Pre-Filter
// ---------------------------------------------------------------------------

/// Immutable configuration for [SileroVadEngine].
@immutable
class SileroVadConfig {
  /// Creates a [SileroVadConfig].
  SileroVadConfig({
    this.threshold = 0.5,
    this.minSpeechDurationMs = 250,
    this.minSilenceDurationMs = 100,
    this.maxSpeechDurationSec = 15.0,
    this.speechPadMs = 30,
    this.samplesOverlap = 0.1,
    this.cpuThreads = 2,
    this.enableNoiseSuppression = false,
    this.returnSuppressedAudio = false,
    this.inferenceTimeout = const Duration(seconds: 4),
  })  : assert(
            threshold > 0.0 && threshold < 1.0, 'threshold must be in (0, 1)'),
        assert(minSpeechDurationMs >= 0, 'minSpeechDurationMs must be >= 0'),
        assert(minSilenceDurationMs >= 0, 'minSilenceDurationMs must be >= 0'),
        assert(maxSpeechDurationSec > 0.0, 'maxSpeechDurationSec must be > 0'),
        assert(speechPadMs >= 0, 'speechPadMs must be >= 0'),
        assert(cpuThreads > 0, 'cpuThreads must be positive'),
        assert(
          inferenceTimeout > Duration.zero,
          'inferenceTimeout must be positive',
        );

  const SileroVadConfig._unchecked({
    required this.threshold,
    required this.minSpeechDurationMs,
    required this.minSilenceDurationMs,
    required this.maxSpeechDurationSec,
    required this.speechPadMs,
    required this.samplesOverlap,
    required this.cpuThreads,
    required this.enableNoiseSuppression,
    required this.returnSuppressedAudio,
    required this.inferenceTimeout,
  });

  /// Compile-time default Silero VAD configuration.
  static const SileroVadConfig defaults = SileroVadConfig._unchecked(
    threshold: 0.5,
    minSpeechDurationMs: 250,
    minSilenceDurationMs: 100,
    maxSpeechDurationSec: 15.0,
    speechPadMs: 30,
    samplesOverlap: 0.1,
    cpuThreads: 2,
    enableNoiseSuppression: false,
    returnSuppressedAudio: false,
    inferenceTimeout: Duration(seconds: 4),
  );

  /// Speech probability threshold in `(0.0, 1.0)`.
  final double threshold;

  /// Minimum contiguous speech segment duration in milliseconds.
  final int minSpeechDurationMs;

  /// Minimum silence duration required to split speech segments in ms.
  final int minSilenceDurationMs;

  /// Maximum duration of a single speech segment in seconds.
  final double maxSpeechDurationSec;

  /// Padding added around detected speech boundaries (in ms) so leading and
  /// trailing consonants are preserved.
  final int speechPadMs;

  /// Overlap between consecutive VAD chunks in seconds.
  final double samplesOverlap;

  /// CPU thread hint passed to the native VAD runtime.
  final int cpuThreads;

  /// Enables front-end high-pass + adaptive noise-gate pre-filtering before
  /// speech detection for A/B cabin noise testing (75–85 dB(A) environments).
  final bool enableNoiseSuppression;

  /// When `true` and [enableNoiseSuppression] is active, returns the
  /// noise-suppressed PCM slice instead of the original PCM slice.
  ///
  /// Defaults to `false` so STT receives natural unfiltered speech bounded by
  /// the cleaner noise-suppressed VAD timestamps.
  final bool returnSuppressedAudio;

  /// Maximum time allowed for a single VAD pass before cooperative timeout.
  final Duration inferenceTimeout;

  /// Serializes parameters into a sendable map for [NativeWorkerIsolate].
  Map<String, Object?> toOptionsMap() => <String, Object?>{
        'threshold': threshold,
        'minSpeechDurationMs': minSpeechDurationMs,
        'minSilenceDurationMs': minSilenceDurationMs,
        'maxSpeechDurationSec': maxSpeechDurationSec,
        'speechPadMs': speechPadMs,
        'samplesOverlap': samplesOverlap,
        'cpuThreads': cpuThreads,
        'enableNoiseSuppression': enableNoiseSuppression,
        'returnSuppressedAudio': returnSuppressedAudio,
      };
}

/// Pure-Dart front-end cabin noise suppressor for A/B testing Silero VAD in
/// 75–85 dB(A) environments.
///
/// Applies:
/// 1. A first-order high-pass filter (default `130 Hz`) to attenuate low-end
///    airframe/turbine rumble.
/// 2. A smoothed soft RMS noise-gate anchored to the quietest 20th-percentile
///    frame floor so stationary broadband hiss is attenuated without hard
///    clipping clicks.
class CabinNoiseSuppressor {
  /// Creates a [CabinNoiseSuppressor].
  const CabinNoiseSuppressor({
    this.highPassCutoffHz = 130.0,
    this.frameDurationMs = 10,
    this.gateThresholdMultiplier = 1.5,
    this.attenuationGain = 0.25,
    this.maxNoiseFloorRms = 1800.0,
  })  : assert(highPassCutoffHz >= 0.0),
        assert(frameDurationMs > 0),
        assert(gateThresholdMultiplier >= 1.0),
        assert(attenuationGain >= 0.0 && attenuationGain <= 1.0),
        assert(maxNoiseFloorRms >= 0.0);

  /// Cutoff frequency in Hz for the DC-blocking/rumble high-pass filter.
  final double highPassCutoffHz;

  /// Frame duration in milliseconds for adaptive RMS noise-floor estimation.
  final int frameDurationMs;

  /// Multiplier applied to the estimated noise floor for gate activation.
  final double gateThresholdMultiplier;

  /// Soft attenuation gain applied to noise-floor frames in `[0.0, 1.0]`.
  final double attenuationGain;

  /// Upper bound on the estimated RMS noise floor so continuous speech without
  /// silent frames is never mistakenly gated as noise.
  final double maxNoiseFloorRms;

  /// Returns a newly allocated filtered copy of mono 16-bit [pcm].
  Int16List process(
    Int16List pcm, {
    int sampleRateHz = whisperExpectedSampleRateHz,
  }) {
    if (pcm.isEmpty) {
      return Int16List(0);
    }
    if (pcm.length == 1 || sampleRateHz <= 0) {
      return Int16List.fromList(pcm);
    }

    // Step 1: First-order high-pass filter to attenuate <130 Hz cabin rumble.
    final hp = Float64List(pcm.length);
    if (highPassCutoffHz > 0.0) {
      final rc = 1.0 / (2.0 * math.pi * highPassCutoffHz);
      final dt = 1.0 / sampleRateHz;
      final alpha = rc / (rc + dt);
      var prevOut = 0.0;
      var prevIn = pcm[0].toDouble();
      hp[0] = prevIn;
      for (var i = 1; i < pcm.length; i++) {
        final curIn = pcm[i].toDouble();
        final curOut = alpha * (prevOut + curIn - prevIn);
        hp[i] = curOut;
        prevIn = curIn;
        prevOut = curOut;
      }
    } else {
      for (var i = 0; i < pcm.length; i++) {
        hp[i] = pcm[i].toDouble();
      }
    }

    // Step 2: Frame RMS noise floor estimation (20th percentile).
    final frameSize = math.max(1, (sampleRateHz * frameDurationMs) ~/ 1000);
    final frameCount = (hp.length + frameSize - 1) ~/ frameSize;
    final frameRms = Float64List(frameCount);
    for (var f = 0; f < frameCount; f++) {
      final start = f * frameSize;
      final end = math.min(hp.length, start + frameSize);
      var sumSq = 0.0;
      for (var i = start; i < end; i++) {
        sumSq += hp[i] * hp[i];
      }
      frameRms[f] = math.sqrt(sumSq / (end - start));
    }

    final sortedRms = frameRms.toList(growable: false)..sort();
    final floorIndex = math.min(
      sortedRms.length - 1,
      (sortedRms.length * 0.2).floor(),
    );
    final rawNoiseFloor = sortedRms[floorIndex];
    final noiseFloor = math.min(rawNoiseFloor, maxNoiseFloorRms);
    final gateThreshold = noiseFloor * gateThresholdMultiplier;

    // Step 3: Smoothed soft attenuation and Int16 clamping.
    final out = Int16List(pcm.length);
    var smoothedGain = 1.0;
    for (var f = 0; f < frameCount; f++) {
      final start = f * frameSize;
      final end = math.min(hp.length, start + frameSize);
      final targetGain = (gateThreshold > 0.0 && frameRms[f] < gateThreshold)
          ? attenuationGain
          : 1.0;
      smoothedGain = 0.7 * smoothedGain + 0.3 * targetGain;
      for (var i = start; i < end; i++) {
        final scaled = (hp[i] * smoothedGain).round();
        if (scaled > 32767) {
          out[i] = 32767;
        } else if (scaled < -32768) {
          out[i] = -32768;
        } else {
          out[i] = scaled;
        }
      }
    }
    return out;
  }
}

/// Detected speech interval expressed in centiseconds (`10 ms` units, matching
/// stock `whisper.cpp` `whisper_vad_segments_get_segment_t0/t1`).
@immutable
class VadSpeechSegment {
  /// Creates a [VadSpeechSegment] from start/end centiseconds.
  const VadSpeechSegment({
    required this.startCentiseconds,
    required this.endCentiseconds,
  });

  /// Inclusive start timestamp in centiseconds (`10 ms` units).
  final double startCentiseconds;

  /// Exclusive end timestamp in centiseconds (`10 ms` units).
  final double endCentiseconds;
}

/// Extracts and concatenates [segments] from [sourcePcm], clamping indices and
/// merging overlapping intervals.
Int16List sliceVadSegments(
  Int16List sourcePcm,
  List<VadSpeechSegment> segments, {
  required int sampleRateHz,
}) {
  if (sourcePcm.isEmpty || segments.isEmpty || sampleRateHz <= 0) {
    return Int16List(0);
  }

  final ranges = <({int start, int end})>[];
  for (final seg in segments) {
    final start = ((seg.startCentiseconds * sampleRateHz) / 100.0)
        .floor()
        .clamp(0, sourcePcm.length);
    final end = ((seg.endCentiseconds * sampleRateHz) / 100.0)
        .ceil()
        .clamp(0, sourcePcm.length);
    if (end > start) {
      ranges.add((start: start, end: end));
    }
  }
  if (ranges.isEmpty) {
    return Int16List(0);
  }

  ranges.sort((a, b) => a.start.compareTo(b.start));

  final merged = <({int start, int end})>[ranges.first];
  for (var i = 1; i < ranges.length; i++) {
    final current = ranges[i];
    final last = merged.last;
    if (current.start <= last.end) {
      merged[merged.length - 1] = (
        start: last.start,
        end: math.max(last.end, current.end),
      );
    } else {
      merged.add(current);
    }
  }

  var totalSamples = 0;
  for (final range in merged) {
    totalSamples += range.end - range.start;
  }
  final out = Int16List(totalSamples);
  var offset = 0;
  for (final range in merged) {
    final length = range.end - range.start;
    out.setRange(offset, offset + length, sourcePcm, range.start);
    offset += length;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Stock whisper.cpp Silero VAD C API Bindings (unified ggml stack)
// ---------------------------------------------------------------------------

/// Opaque handle to `struct whisper_vad_context`.
final class WhisperVadContext extends Opaque {}

/// Opaque handle to `struct whisper_vad_segments`.
final class WhisperVadSegments extends Opaque {}

/// Mirror of `struct whisper_vad_context_params` in stock `include/whisper.h`.
final class WhisperVadContextParams extends Struct {
  @Int32()
  external int nThreads;

  @Bool()
  external bool useGpu;

  @Int32()
  external int gpuDevice;
}

typedef _WhisperVadDefaultContextParamsNative = WhisperVadContextParams
    Function();
typedef _WhisperVadDefaultContextParamsDart = WhisperVadContextParams
    Function();

typedef _WhisperVadInitFromFileNative = Pointer<WhisperVadContext> Function(
  Pointer<Utf8>,
  WhisperVadContextParams,
);
typedef _WhisperVadInitFromFileDart = Pointer<WhisperVadContext> Function(
  Pointer<Utf8>,
  WhisperVadContextParams,
);

typedef _WhisperVadDefaultParamsNative = WhisperVadParams Function();
typedef _WhisperVadDefaultParamsDart = WhisperVadParams Function();

typedef _WhisperVadSegmentsFromSamplesNative = Pointer<WhisperVadSegments>
    Function(
  Pointer<WhisperVadContext>,
  WhisperVadParams,
  Pointer<Float>,
  Int32,
);
typedef _WhisperVadSegmentsFromSamplesDart = Pointer<WhisperVadSegments>
    Function(
  Pointer<WhisperVadContext>,
  WhisperVadParams,
  Pointer<Float>,
  int,
);

typedef _WhisperVadSegmentsNSegmentsNative = Int32 Function(
  Pointer<WhisperVadSegments>,
);
typedef _WhisperVadSegmentsNSegmentsDart = int Function(
  Pointer<WhisperVadSegments>,
);

typedef _WhisperVadSegmentsGetTNative = Float Function(
  Pointer<WhisperVadSegments>,
  Int32,
);
typedef _WhisperVadSegmentsGetTDart = double Function(
  Pointer<WhisperVadSegments>,
  int,
);

typedef _WhisperVadFreeSegmentsNative = Void Function(
  Pointer<WhisperVadSegments>,
);
typedef _WhisperVadFreeSegmentsDart = void Function(
  Pointer<WhisperVadSegments>,
);

typedef _WhisperVadFreeNative = Void Function(Pointer<WhisperVadContext>);
typedef _WhisperVadFreeDart = void Function(Pointer<WhisperVadContext>);

/// Top-level factory creating a stock `whisper.cpp` Silero [NativeVadDriver]
/// inside the background worker isolate.
NativeVadDriver createWhisperCppVadDriver(String? libraryPath) {
  final lib = WhisperCppLibraryResolver.open(explicitPath: libraryPath);
  WhisperCppLibraryResolver.ensureGgmlBackendsLoaded(
    lib,
    explicitWhisperPath: libraryPath,
  );
  return WhisperCppSileroVadDriver(lib);
}

/// Synchronous `dart:ffi` Silero VAD driver wrapping stock `whisper.cpp`'s
/// `whisper_vad_*` C API on the unified `ggml` stack.
class WhisperCppSileroVadDriver implements NativeVadDriver {
  /// Resolves required `whisper_vad_*` symbols from [library].
  WhisperCppSileroVadDriver(
    DynamicLibrary library, {
    CabinNoiseSuppressor noiseSuppressor = const CabinNoiseSuppressor(),
  }) : _noiseSuppressor = noiseSuppressor {
    try {
      _defaultContextParams = library.lookupFunction<
          _WhisperVadDefaultContextParamsNative,
          _WhisperVadDefaultContextParamsDart>(
        'whisper_vad_default_context_params',
      );
      _initFromFile = library.lookupFunction<_WhisperVadInitFromFileNative,
          _WhisperVadInitFromFileDart>(
        'whisper_vad_init_from_file_with_params',
      );
      _defaultParams = library.lookupFunction<_WhisperVadDefaultParamsNative,
          _WhisperVadDefaultParamsDart>('whisper_vad_default_params');
      _segmentsFromSamples = library.lookupFunction<
          _WhisperVadSegmentsFromSamplesNative,
          _WhisperVadSegmentsFromSamplesDart>(
        'whisper_vad_segments_from_samples',
      );
      _nSegments = library.lookupFunction<_WhisperVadSegmentsNSegmentsNative,
          _WhisperVadSegmentsNSegmentsDart>('whisper_vad_segments_n_segments');
      _getSegmentT0 = library.lookupFunction<_WhisperVadSegmentsGetTNative,
          _WhisperVadSegmentsGetTDart>('whisper_vad_segments_get_segment_t0');
      _getSegmentT1 = library.lookupFunction<_WhisperVadSegmentsGetTNative,
          _WhisperVadSegmentsGetTDart>('whisper_vad_segments_get_segment_t1');
      _freeSegments = library.lookupFunction<_WhisperVadFreeSegmentsNative,
          _WhisperVadFreeSegmentsDart>('whisper_vad_free_segments');
      _free =
          library.lookupFunction<_WhisperVadFreeNative, _WhisperVadFreeDart>(
              'whisper_vad_free');
    } catch (error) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.symbolMissing,
        message: 'Stock whisper.cpp library is missing a required '
            'whisper_vad_* C API symbol.',
        cause: error,
      );
    }
  }

  final CabinNoiseSuppressor _noiseSuppressor;

  late final _WhisperVadDefaultContextParamsDart _defaultContextParams;
  late final _WhisperVadInitFromFileDart _initFromFile;
  late final _WhisperVadDefaultParamsDart _defaultParams;
  late final _WhisperVadSegmentsFromSamplesDart _segmentsFromSamples;
  late final _WhisperVadSegmentsNSegmentsDart _nSegments;
  late final _WhisperVadSegmentsGetTDart _getSegmentT0;
  late final _WhisperVadSegmentsGetTDart _getSegmentT1;
  late final _WhisperVadFreeSegmentsDart _freeSegments;
  late final _WhisperVadFreeDart _free;

  Pointer<WhisperVadContext> _context = nullptr;
  double _threshold = SileroVadConfig.defaults.threshold;
  int _minSpeechDurationMs = SileroVadConfig.defaults.minSpeechDurationMs;
  int _minSilenceDurationMs = SileroVadConfig.defaults.minSilenceDurationMs;
  double _maxSpeechDurationSec = SileroVadConfig.defaults.maxSpeechDurationSec;
  int _speechPadMs = SileroVadConfig.defaults.speechPadMs;
  double _samplesOverlap = SileroVadConfig.defaults.samplesOverlap;
  bool _returnSuppressedAudio = SileroVadConfig.defaults.returnSuppressedAudio;
  bool _disposed = false;

  @override
  bool get isLoaded => _context != nullptr && !_disposed;

  @override
  void load(
    String modelPath, {
    Map<String, Object?> options = const <String, Object?>{},
  }) {
    if (_disposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'WhisperCppSileroVadDriver has already been disposed.',
      );
    }

    unload();

    final file = File(modelPath);
    if (!file.existsSync() || file.lengthSync() <= 0) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: 'Silero VAD model file not found or empty: "$modelPath".',
      );
    }

    _threshold = (options['threshold'] as num?)?.toDouble() ?? _threshold;
    _minSpeechDurationMs =
        (options['minSpeechDurationMs'] as int?) ?? _minSpeechDurationMs;
    _minSilenceDurationMs =
        (options['minSilenceDurationMs'] as int?) ?? _minSilenceDurationMs;
    _maxSpeechDurationSec =
        (options['maxSpeechDurationSec'] as num?)?.toDouble() ??
            _maxSpeechDurationSec;
    _speechPadMs = (options['speechPadMs'] as int?) ?? _speechPadMs;
    _samplesOverlap =
        (options['samplesOverlap'] as num?)?.toDouble() ?? _samplesOverlap;
    _returnSuppressedAudio =
        (options['returnSuppressedAudio'] as bool?) ?? _returnSuppressedAudio;
    final cpuThreads =
        (options['cpuThreads'] as int?) ?? SileroVadConfig.defaults.cpuThreads;

    final pathPtr = modelPath.toNativeUtf8();
    try {
      final ctxParams = _defaultContextParams();
      ctxParams.nThreads = cpuThreads;
      ctxParams.useGpu = false;

      _context = _initFromFile(pathPtr, ctxParams);
      if (_context == nullptr) {
        throw NativeEngineException(
          code: NativeEngineErrorCode.modelLoadFailed,
          message: 'whisper_vad_init_from_file_with_params returned null for '
              '"$modelPath".',
        );
      }
    } finally {
      calloc.free(pathPtr);
    }
  }

  @override
  NativeVadOutput trimSilence(
    Int16List pcm, {
    required int sampleRateHz,
    required bool enableNoiseSuppression,
    required bool Function() isCancelled,
    int abortFlagAddress = 0,
  }) {
    if (!isLoaded) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot trim silence before loading a Silero VAD model.',
      );
    }
    if (sampleRateHz != whisperExpectedSampleRateHz) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.inferenceFailed,
        message: 'Unsupported VAD sample rate $sampleRateHz Hz. '
            'Expected $whisperExpectedSampleRateHz Hz mono 16-bit PCM.',
      );
    }

    final stopwatch = Stopwatch()..start();
    if (pcm.isEmpty) {
      stopwatch.stop();
      return NativeVadOutput(pcm: Int16List(0), duration: stopwatch.elapsed);
    }
    if (isCancelled()) {
      stopwatch.stop();
      return NativeVadOutput(
        pcm: Int16List(0),
        duration: stopwatch.elapsed,
        cancelled: true,
      );
    }

    final detectionPcm = enableNoiseSuppression
        ? _noiseSuppressor.process(pcm, sampleRateHz: sampleRateHz)
        : pcm;

    final floatSamples = convertPcm16ToFloat32(detectionPcm);
    final samplesPtr = calloc<Float>(floatSamples.length);
    Pointer<WhisperVadSegments> segmentsPtr = nullptr;

    try {
      samplesPtr.asTypedList(floatSamples.length).setAll(0, floatSamples);

      final vadParams = _defaultParams();
      vadParams.threshold = _threshold;
      vadParams.minSpeechDurationMs = _minSpeechDurationMs;
      vadParams.minSilenceDurationMs = _minSilenceDurationMs;
      vadParams.maxSpeechDurationS = _maxSpeechDurationSec;
      vadParams.speechPadMs = _speechPadMs;
      vadParams.samplesOverlap = _samplesOverlap;

      segmentsPtr = _segmentsFromSamples(
        _context,
        vadParams,
        samplesPtr,
        floatSamples.length,
      );

      if (isCancelled()) {
        stopwatch.stop();
        return NativeVadOutput(
          pcm: Int16List(0),
          duration: stopwatch.elapsed,
          cancelled: true,
        );
      }

      if (segmentsPtr == nullptr) {
        stopwatch.stop();
        return NativeVadOutput(pcm: Int16List(0), duration: stopwatch.elapsed);
      }

      final count = _nSegments(segmentsPtr);
      final segments = <VadSpeechSegment>[];
      for (var i = 0; i < count; i++) {
        segments.add(
          VadSpeechSegment(
            startCentiseconds: _getSegmentT0(segmentsPtr, i),
            endCentiseconds: _getSegmentT1(segmentsPtr, i),
          ),
        );
      }

      final sourcePcm = (enableNoiseSuppression && _returnSuppressedAudio)
          ? detectionPcm
          : pcm;
      final trimmed = sliceVadSegments(
        sourcePcm,
        segments,
        sampleRateHz: sampleRateHz,
      );

      stopwatch.stop();
      return NativeVadOutput(pcm: trimmed, duration: stopwatch.elapsed);
    } finally {
      if (segmentsPtr != nullptr) {
        _freeSegments(segmentsPtr);
      }
      calloc.free(samplesPtr);
    }
  }

  @override
  void unload() {
    if (_context != nullptr) {
      _free(_context);
      _context = nullptr;
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unload();
  }
}

// ---------------------------------------------------------------------------
// SileroVadEngine (Main Isolate Facade Implementing VadEngine)
// ---------------------------------------------------------------------------

/// Offline [VadEngine] wrapping Silero VAD inside a background
/// [NativeWorkerIsolate], with an optional front-end [CabinNoiseSuppressor]
/// toggle for A/B cabin noise testing.
class SileroVadEngine implements VadEngine, CancellableEngine {
  /// Creates a [SileroVadEngine].
  SileroVadEngine({
    this.libraryPath,
    this.config = SileroVadConfig.defaults,
    NativeVadDriverFactory driverFactory = createWhisperCppVadDriver,
    NativeWorkerIsolate? worker,
    this.validateModelFiles = true,
    Duration? inferenceTimeoutOverride,
    this.logger,
  })  : _driverFactory = driverFactory,
        _externalWorker = worker,
        _ownsWorker = worker == null,
        _inferenceTimeoutOverride = inferenceTimeoutOverride;

  /// Optional explicit path to the stock native library (`libwhisper.*`).
  final String? libraryPath;

  /// VAD thresholds, padding, thread hint, and noise-suppression toggle.
  final SileroVadConfig config;

  /// Whether [load] validates that the model file exists and is non-empty
  /// before dispatching to the worker isolate.
  final bool validateModelFiles;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  final NativeVadDriverFactory _driverFactory;
  final NativeWorkerIsolate? _externalWorker;
  final bool _ownsWorker;
  final Duration? _inferenceTimeoutOverride;

  NativeWorkerIsolate? _worker;
  bool _isLoaded = false;
  bool _isProcessing = false;
  bool _isDisposed = false;

  /// Whether the Silero VAD model is currently loaded.
  bool get isLoaded => _isLoaded && !_isDisposed;

  /// Whether a VAD pass is currently active.
  bool get isProcessing => _isProcessing;

  /// Whether front-end noise suppression is enabled for A/B cabin testing.
  bool get enableNoiseSuppression => config.enableNoiseSuppression;

  @override
  Future<void> load(String modelPath) async {
    _ensureNotDisposed();

    if (validateModelFiles) {
      _validateFileExists(modelPath, label: 'Silero VAD model');
    }

    final worker = await _ensureWorker();
    await worker.loadVad(modelPath, options: config.toOptionsMap());
    if (_isDisposed) {
      if (_ownsWorker) {
        await worker.dispose();
      } else {
        await worker.unloadVad();
      }
      return;
    }

    _isLoaded = true;
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'SileroVadEngine',
      message: 'Silero VAD model loaded',
      fields: <String, Object?>{
        'threshold': config.threshold,
        'enableNoiseSuppression': config.enableNoiseSuppression,
      },
    );
  }

  @override
  Future<Int16List> trimSilence(
    Int16List pcm, {
    int sampleRateHz = whisperExpectedSampleRateHz,
  }) async {
    _ensureNotDisposed();
    final worker = _worker ?? _externalWorker;
    if (!isLoaded || worker == null || worker.isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.notLoaded,
        message: 'Cannot trim silence when Silero VAD engine is not loaded.',
      );
    }
    if (sampleRateHz != whisperExpectedSampleRateHz) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.inferenceFailed,
        message: 'Unsupported VAD sample rate $sampleRateHz Hz. '
            'Expected $whisperExpectedSampleRateHz Hz mono 16-bit PCM.',
      );
    }
    if (_isProcessing) {
      throw StateError(
        'SileroVadEngine.trimSilence called while another VAD pass is active.',
      );
    }
    if (pcm.isEmpty) {
      return Int16List(0);
    }

    final timeout = _inferenceTimeoutOverride ?? config.inferenceTimeout;

    _isProcessing = true;
    try {
      final output = await worker.trimSilence(
        pcm,
        sampleRateHz: sampleRateHz,
        enableNoiseSuppression: config.enableNoiseSuppression,
        timeout: timeout,
      );
      if (output.cancelled) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.cancelled,
          message: 'Native Silero VAD pass was cancelled.',
        );
      }
      return output.pcm;
    } finally {
      _isProcessing = false;
    }
  }

  /// Requests cooperative cancellation of any in-flight [trimSilence] call.
  void cancelActiveTrim() {
    (_worker ?? _externalWorker)?.requestAbort();
  }

  @override
  void cancelActiveOperation() => cancelActiveTrim();

  /// Releases loaded VAD model weights while keeping the engine reloadable.
  Future<void> unload() async {
    _isLoaded = false;
    final worker = _worker ?? _externalWorker;
    if (worker == null || worker.isDisposed) {
      return;
    }
    if (_isProcessing) {
      worker.requestAbort();
    }
    await worker.unloadVad();
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _isLoaded = false;

    final worker = _worker ?? _externalWorker;
    _worker = null;
    if (worker == null || worker.isDisposed) {
      return;
    }

    if (_ownsWorker) {
      await worker.dispose();
    } else {
      if (_isProcessing) {
        worker.requestAbort();
      }
      await worker.unloadVad();
    }
  }

  Future<NativeWorkerIsolate> _ensureWorker() async {
    final external = _externalWorker;
    if (external != null) {
      if (external.isDisposed) {
        throw const NativeEngineException(
          code: NativeEngineErrorCode.disposed,
          message: 'Shared NativeWorkerIsolate has already been disposed.',
        );
      }
      _worker = external;
      return external;
    }

    final existing = _worker;
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final spawned = await NativeWorkerIsolate.spawn(
      vadDriverFactory: _driverFactory,
      vadLibraryPath: libraryPath,
      logger: logger,
    );
    if (_isDisposed) {
      await spawned.dispose();
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'SileroVadEngine was disposed during startup.',
      );
    }
    _worker = spawned;
    return spawned;
  }

  void _ensureNotDisposed() {
    if (_isDisposed) {
      throw const NativeEngineException(
        code: NativeEngineErrorCode.disposed,
        message: 'SileroVadEngine has been disposed.',
      );
    }
  }

  static void _validateFileExists(String path, {required String label}) {
    final file = File(path);
    if (!file.existsSync()) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: '$label file does not exist: "$path".',
      );
    }
    if (file.lengthSync() <= 0) {
      throw NativeEngineException(
        code: NativeEngineErrorCode.modelNotFound,
        message: '$label file is empty: "$path".',
      );
    }
  }
}
