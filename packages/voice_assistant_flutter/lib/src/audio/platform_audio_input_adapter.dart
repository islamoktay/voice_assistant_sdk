import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Audio input hardware routes ordered by deterministic cabin priority.
enum AudioInputRoute {
  /// Bluetooth LE Audio (LC3) wireless earbuds or headset (highest priority).
  bluetoothLeHeadset,

  /// Bluetooth Classic HFP/SCO headset or wireless earbuds.
  bluetoothHeadset,

  /// Wired 3.5 mm or USB-C headset microphone.
  wiredHeadset,

  /// Device built-in microphone (graceful fallback).
  builtInMic,
}

/// Convenience helpers for [AudioInputRoute].
extension AudioInputRouteX on AudioInputRoute {
  /// Whether this route corresponds to wireless Bluetooth headphones/headset.
  bool get isWireless =>
      this == AudioInputRoute.bluetoothLeHeadset ||
      this == AudioInputRoute.bluetoothHeadset;
}

/// Reason reported by an [AudioInputBackend] when capture is interrupted.
enum AudioInterruptionReason {
  /// Permanent OS audio-focus loss (e.g., incoming call or another app).
  audioFocusLoss,

  /// Transient OS audio-focus loss (e.g., system alert or announcement).
  audioFocusLossTransient,

  /// Active capture device disconnected without seamless handoff.
  hardwareDisconnect,

  /// Unspecified platform or driver error interrupting recording.
  systemError,
}

/// Asynchronous interruption signal emitted by an [AudioInputBackend].
@immutable
final class AudioInterruptionEvent {
  /// Creates an [AudioInterruptionEvent].
  const AudioInterruptionEvent({
    required this.reason,
    this.message,
  });

  /// Categorized cause of the capture interruption.
  final AudioInterruptionReason reason;

  /// Optional platform diagnostic message.
  final String? message;
}

/// Diagnostic summary produced when peak-clipping/saturation is detected.
@immutable
final class AudioClippingReport {
  /// Creates an [AudioClippingReport].
  const AudioClippingReport({
    required this.totalSamples,
    required this.clippedSampleCount,
    required this.peakAbsoluteSample,
    required this.clippingRatio,
    required this.appliedGain,
    required this.wasAttenuated,
  });

  /// Total number of PCM samples inspected.
  final int totalSamples;

  /// Number of samples whose absolute value met or exceeded the clip threshold.
  final int clippedSampleCount;

  /// Largest absolute PCM sample magnitude observed (`0..32768`).
  final int peakAbsoluteSample;

  /// Fraction of samples flagged as clipped (`0.0..1.0`).
  final double clippingRatio;

  /// Linear gain multiplier applied to keep peaks within limiter headroom.
  final double appliedGain;

  /// Whether samples were attenuated by peak-clipping protection.
  final bool wasAttenuated;
}

/// Immutable capture parameters and cabin acoustic guardrails.
@immutable
class AudioCaptureConfig {
  /// Creates an [AudioCaptureConfig].
  ///
  /// Enforces 16 kHz mono 16-bit PCM capture suitable for offline STT/VAD.
  /// Production deployments should keep [maxUtteranceDuration] in the 12–15 s
  /// cabin range and [minUtteranceDuration] at `300 ms`.
  AudioCaptureConfig({
    this.sampleRateHz = requiredSampleRateHz,
    this.channels = requiredChannels,
    this.bitsPerSample = requiredBitsPerSample,
    this.maxUtteranceDuration = const Duration(seconds: 15),
    this.minUtteranceDuration = const Duration(milliseconds: 300),
    this.enableAgc = true,
    this.agcTargetLevelDbfs = -12.0,
    this.agcMaxGainDb = 12.0,
    this.agcLimiterThreshold = 0.95,
    this.enableClippingProtection = true,
    this.clippingSampleThreshold = 32000,
    this.clippingRatioWarningThreshold = 0.01,
    this.preferredRouteOrder = defaultRoutePriority,
    this.enableHapticFeedback = true,
  })  : assert(
          sampleRateHz == requiredSampleRateHz,
          'sampleRateHz must be 16000 Hz',
        ),
        assert(channels == requiredChannels, 'channels must be 1 (mono)'),
        assert(
          bitsPerSample == requiredBitsPerSample,
          'bitsPerSample must be 16-bit PCM',
        ),
        assert(
          maxUtteranceDuration > Duration.zero,
          'maxUtteranceDuration must be positive',
        ),
        assert(
          !minUtteranceDuration.isNegative,
          'minUtteranceDuration must be non-negative',
        ),
        assert(
          minUtteranceDuration < maxUtteranceDuration,
          'minUtteranceDuration must be strictly less than maxUtteranceDuration',
        ),
        assert(
          agcLimiterThreshold > 0 && agcLimiterThreshold <= 1.0,
          'agcLimiterThreshold must be in (0.0, 1.0]',
        ),
        assert(
          agcMaxGainDb >= 0,
          'agcMaxGainDb must be non-negative',
        ),
        assert(
          clippingSampleThreshold > 0 && clippingSampleThreshold <= 32767,
          'clippingSampleThreshold must be in [1, 32767]',
        ),
        assert(
          clippingRatioWarningThreshold >= 0 &&
              clippingRatioWarningThreshold <= 1.0,
          'clippingRatioWarningThreshold must be in [0.0, 1.0]',
        );

  const AudioCaptureConfig._unchecked({
    required this.sampleRateHz,
    required this.channels,
    required this.bitsPerSample,
    required this.maxUtteranceDuration,
    required this.minUtteranceDuration,
    required this.enableAgc,
    required this.agcTargetLevelDbfs,
    required this.agcMaxGainDb,
    required this.agcLimiterThreshold,
    required this.enableClippingProtection,
    required this.clippingSampleThreshold,
    required this.clippingRatioWarningThreshold,
    required this.preferredRouteOrder,
    required this.enableHapticFeedback,
  });

  /// Required capture sample rate (16 kHz).
  static const int requiredSampleRateHz = 16000;

  /// Required channel count (mono).
  static const int requiredChannels = 1;

  /// Required PCM bit depth (16-bit signed linear).
  static const int requiredBitsPerSample = 16;

  /// Default deterministic input routing priority.
  static const List<AudioInputRoute> defaultRoutePriority = <AudioInputRoute>[
    AudioInputRoute.bluetoothLeHeadset,
    AudioInputRoute.bluetoothHeadset,
    AudioInputRoute.wiredHeadset,
    AudioInputRoute.builtInMic,
  ];

  /// Compile-time constant default configuration for cabin PTT capture.
  static const AudioCaptureConfig defaults = AudioCaptureConfig._unchecked(
    sampleRateHz: requiredSampleRateHz,
    channels: requiredChannels,
    bitsPerSample: requiredBitsPerSample,
    maxUtteranceDuration: Duration(seconds: 15),
    minUtteranceDuration: Duration(milliseconds: 300),
    enableAgc: true,
    agcTargetLevelDbfs: -12.0,
    agcMaxGainDb: 12.0,
    agcLimiterThreshold: 0.95,
    enableClippingProtection: true,
    clippingSampleThreshold: 32000,
    clippingRatioWarningThreshold: 0.01,
    preferredRouteOrder: defaultRoutePriority,
    enableHapticFeedback: true,
  );

  /// PCM sample rate in Hz (always `16000`).
  final int sampleRateHz;

  /// Number of audio channels (always `1`, mono).
  final int channels;

  /// Bit depth per signed PCM sample (always `16`).
  final int bitsPerSample;

  /// Hard upper bound for a single PTT utterance before haptic auto-stop.
  final Duration maxUtteranceDuration;

  /// Minimum hold duration below which taps are discarded as accidental.
  final Duration minUtteranceDuration;

  /// Whether platform automatic gain control (AGC) should be enabled.
  final bool enableAgc;

  /// Desired AGC target RMS level in dBFS (negative headroom for noisy cabins).
  final double agcTargetLevelDbfs;

  /// Maximum gain boost allowed by AGC in dB.
  final double agcMaxGainDb;

  /// Peak limiter ceiling relative to full-scale 16-bit PCM (`32767`).
  final double agcLimiterThreshold;

  /// Whether captured PCM buffers exceeding [agcLimiterThreshold] are
  /// attenuated down to limiter headroom before returning.
  final bool enableClippingProtection;

  /// Absolute sample value threshold considered clipped/saturated.
  final int clippingSampleThreshold;

  /// Minimum clipped-sample ratio that triggers clipping warning callbacks.
  final double clippingRatioWarningThreshold;

  /// Priority order used to pick the active input route from available devices.
  final List<AudioInputRoute> preferredRouteOrder;

  /// Whether haptic feedback is triggered on max-duration auto-stop.
  final bool enableHapticFeedback;
}

/// Injectable platform audio backend consumed by [PlatformAudioInputAdapter].
abstract interface class AudioInputBackend {
  /// Begins capturing PCM audio with the validated [config] and [route].
  Future<void> startRecording({
    required AudioCaptureConfig config,
    required AudioInputRoute route,
  });

  /// Stops capturing and returns the recorded 16-bit mono PCM buffer.
  Future<Int16List> stopRecording();

  /// Aborts any active recording and discards buffered audio.
  Future<void> abortRecording();

  /// Queries currently connected audio input routes.
  Future<List<AudioInputRoute>> getAvailableRoutes();

  /// Requests switching capture to [route].
  Future<void> selectInputRoute(AudioInputRoute route);

  /// Optional broadcast stream of updated available input routes.
  Stream<List<AudioInputRoute>>? get routeChanges;

  /// Optional broadcast stream of OS audio-focus or hardware interruptions.
  Stream<AudioInterruptionEvent>? get interruptions;

  /// Releases underlying platform audio session and hardware resources.
  Future<void> dispose();
}

/// Callback invoked when the active audio input route changes.
typedef AudioRouteChangedCallback = void Function(
  AudioInputRoute previousRoute,
  AudioInputRoute newRoute,
);

/// Callback invoked when peak clipping/saturation is detected in PCM audio.
typedef AudioClippingCallback = void Function(AudioClippingReport report);

/// Callback invoked when an accidental short PTT tap is discarded.
typedef AudioTapDiscardedCallback = void Function(Duration duration);

/// Callback invoked when max utterance duration triggers automatic stop.
typedef AudioAutoStopCallback = void Function(Int16List samples);

/// Callback invoked when an OS audio-focus or hardware interruption arrives.
typedef AudioInterruptionCallback = void Function(AudioInterruptionEvent event);

/// Callback invoked to play haptic feedback upon max-duration auto-stop.
typedef HapticAutoStopCallback = Future<void> Function();

/// Managed Flutter [AudioInputAdapter] enforcing cabin PTT guardrails:
/// - 16 kHz mono 16-bit PCM configuration.
/// - Configurable `maxUtteranceDuration` (12–15 s default) with haptic auto-stop.
/// - `< 300 ms` accidental-tap discard.
/// - Deterministic Bluetooth > wired headset > built-in mic routing with
///   graceful disconnect fallback.
/// - OS audio-focus interruption abort handling.
/// - AGC configuration and peak-clipping protection.
class PlatformAudioInputAdapter implements AudioInputAdapter {
  /// Creates a [PlatformAudioInputAdapter] backed by [backend].
  PlatformAudioInputAdapter({
    required this.backend,
    this.config = AudioCaptureConfig.defaults,
    this.beforeCaptureStart,
    this.onRouteChanged,
    this.onClippingDetected,
    this.onTapDiscarded,
    this.onAutoStop,
    this.onInterruption,
    this.logger,
    HapticAutoStopCallback? onHapticAutoStop,
    DateTime Function()? clock,
  })  : _onHapticAutoStop = onHapticAutoStop ?? HapticFeedback.mediumImpact,
        _clock = clock ?? DateTime.now {
    final routes = backend.routeChanges;
    if (routes != null) {
      _routeSubscription = routes.listen(_handleRouteChanges);
    }
    final interrupts = backend.interruptions;
    if (interrupts != null) {
      _interruptionSubscription = interrupts.listen(_handleInterruption);
    }
  }

  /// Injectable platform recording backend.
  final AudioInputBackend backend;

  /// Active capture and cabin guardrail configuration.
  final AudioCaptureConfig config;

  /// Optional async hook awaited strictly before [AudioInputBackend.startRecording]
  /// (for example, `wakeTrigger.releaseForPtt`) so hands-free wake-word
  /// capture releases the microphone cleanly before PTT acquires it.
  final Future<void> Function()? beforeCaptureStart;

  /// Optional listener notified when input routing changes.
  final AudioRouteChangedCallback? onRouteChanged;

  /// Optional listener notified when clipping/saturation is detected.
  final AudioClippingCallback? onClippingDetected;

  /// Optional listener notified when a tap shorter than
  /// [AudioCaptureConfig.minUtteranceDuration] is discarded.
  final AudioTapDiscardedCallback? onTapDiscarded;

  /// Optional listener notified when max-duration auto-stop completes.
  final AudioAutoStopCallback? onAutoStop;

  /// Optional listener notified when OS audio-focus interrupts capture.
  final AudioInterruptionCallback? onInterruption;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  final HapticAutoStopCallback _onHapticAutoStop;
  final DateTime Function() _clock;

  final StreamController<AudioCaptureEvent> _captureEventsController =
      StreamController<AudioCaptureEvent>.broadcast();

  StreamSubscription<List<AudioInputRoute>>? _routeSubscription;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  Timer? _maxDurationTimer;
  Future<void>? _pendingStartFuture;
  DateTime? _captureStartedAt;
  AudioInputRoute _currentRoute = AudioInputRoute.builtInMic;
  int _sessionGeneration = 0;
  bool _isStarting = false;
  bool _isCapturing = false;
  bool _isStopping = false;
  bool _stopRequestedWhileStarting = false;
  bool _abortRequested = false;
  bool _disposed = false;
  Future<void> _routeUpdateTail = Future<void>.value();

  /// Currently selected input route.
  AudioInputRoute get currentRoute => _currentRoute;

  /// Whether a capture session is currently starting or actively recording.
  bool get isCapturing => _isCapturing || _isStarting;

  @override
  Stream<AudioCaptureEvent>? get captureEvents =>
      _captureEventsController.stream;

  /// Selects the highest-priority route present in [availableRoutes], falling
  /// back to [AudioInputRoute.builtInMic] when none match.
  static AudioInputRoute selectPreferredRoute(
    Iterable<AudioInputRoute> availableRoutes, {
    List<AudioInputRoute> priorityOrder =
        AudioCaptureConfig.defaultRoutePriority,
  }) {
    final available = availableRoutes.toSet();
    for (final candidate in priorityOrder) {
      if (available.contains(candidate)) {
        return candidate;
      }
    }
    return AudioInputRoute.builtInMic;
  }

  @override
  Future<void> startCapture() {
    if (_disposed || _isStarting || _isCapturing || _isStopping) {
      return Future<void>.value();
    }

    _isStarting = true;
    _stopRequestedWhileStarting = false;
    _abortRequested = false;
    final generation = ++_sessionGeneration;

    final startFuture = _startCaptureInternal(generation);
    _pendingStartFuture = startFuture;
    return startFuture;
  }

  Future<void> _startCaptureInternal(int generation) async {
    var recordingStarted = false;
    try {
      final selectedRoute = await _resolveAndSelectBestRoute();
      if (_isCancelled(generation)) {
        return;
      }

      final preHook = beforeCaptureStart;
      if (preHook != null) {
        await preHook();
        if (_isCancelled(generation)) {
          return;
        }
      }

      await backend.startRecording(config: config, route: selectedRoute);
      recordingStarted = true;

      if (_isCancelled(generation)) {
        await _safeAbortBackend();
        return;
      }

      _captureStartedAt = _clock();
      _isCapturing = true;
      _maxDurationTimer = Timer(
        config.maxUtteranceDuration,
        () => unawaited(_handleMaxDuration(generation)),
      );
    } catch (_) {
      if (recordingStarted) {
        await _safeAbortBackend();
      }
      _clearSessionFlags(generation);
      rethrow;
    } finally {
      if (generation == _sessionGeneration) {
        _isStarting = false;
        _pendingStartFuture = null;
      }
    }
  }

  @override
  Future<Int16List> stopCapture() async {
    if (_disposed) {
      return Int16List(0);
    }

    if (_isStarting) {
      _stopRequestedWhileStarting = true;
      final pending = _pendingStartFuture;
      if (pending != null) {
        try {
          await pending;
        } catch (_) {
          return Int16List(0);
        }
      }
      final wasAborted = _abortRequested;
      final generation = _sessionGeneration;
      _clearSessionFlags(generation);
      if (!wasAborted) {
        onTapDiscarded?.call(Duration.zero);
      }
      return Int16List(0);
    }

    if (!_isCapturing || _isStopping) {
      return Int16List(0);
    }

    return _finishCapture(
      expectedGeneration: _sessionGeneration,
      enforceMinDuration: true,
    );
  }

  @override
  Future<void> abortCapture() async {
    if (_disposed) {
      return;
    }

    _cancelMaxDurationTimer();

    if (_isStarting) {
      _abortRequested = true;
      final pending = _pendingStartFuture;
      if (pending != null) {
        try {
          await pending;
        } catch (_) {
          // Best-effort abort while start was in flight.
        }
      }
      _clearSessionFlags(_sessionGeneration);
      return;
    }

    if (!_isCapturing) {
      return;
    }

    _isCapturing = false;
    _captureStartedAt = null;
    _sessionGeneration++;
    await _safeAbortBackend();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _abortRequested = true;
    _cancelMaxDurationTimer();

    await _routeSubscription?.cancel();
    _routeSubscription = null;
    await _interruptionSubscription?.cancel();
    _interruptionSubscription = null;

    if (_isStarting && _pendingStartFuture != null) {
      try {
        await _pendingStartFuture;
      } catch (_) {
        // Ignore errors while tearing down.
      }
    }

    if (_isCapturing) {
      _isCapturing = false;
      _captureStartedAt = null;
      await _safeAbortBackend();
    }

    await _captureEventsController.close();
    await backend.dispose();
  }

  Future<Int16List> _finishCapture({
    required int expectedGeneration,
    required bool enforceMinDuration,
  }) async {
    if (_isStopping ||
        !_isCapturing ||
        expectedGeneration != _sessionGeneration) {
      return Int16List(0);
    }

    _isStopping = true;
    _isCapturing = false;
    _cancelMaxDurationTimer();
    final startedAt = _captureStartedAt;
    _captureStartedAt = null;

    try {
      final elapsed =
          startedAt != null ? _clock().difference(startedAt) : Duration.zero;
      final normalizedElapsed = elapsed.isNegative ? Duration.zero : elapsed;

      if (enforceMinDuration &&
          normalizedElapsed < config.minUtteranceDuration) {
        await _safeAbortBackend();
        onTapDiscarded?.call(normalizedElapsed);
        return Int16List(0);
      }

      final rawSamples = await backend.stopRecording();
      if (_disposed || expectedGeneration != _sessionGeneration) {
        return Int16List(0);
      }
      return _applyClippingProtection(rawSamples);
    } finally {
      _isStopping = false;
    }
  }

  Future<void> _handleMaxDuration(int generation) async {
    if (_disposed ||
        !_isCapturing ||
        _isStopping ||
        generation != _sessionGeneration) {
      return;
    }

    // Claim the stopping transition synchronously BEFORE awaiting haptics so
    // a concurrent user release cannot finish the session and cause a second
    // empty AudioCaptureMaxDuration event.
    _isStopping = true;
    _isCapturing = false;
    _cancelMaxDurationTimer();
    _captureStartedAt = null;

    if (config.enableHapticFeedback) {
      await _safeHapticFeedback();
    }

    final Int16List samples;
    try {
      if (_disposed || generation != _sessionGeneration) {
        await _safeAbortBackend();
        return;
      }
      final rawSamples = await backend.stopRecording();
      if (_disposed || generation != _sessionGeneration) {
        return;
      }
      samples = _applyClippingProtection(rawSamples);
    } finally {
      _isStopping = false;
    }

    if (_disposed || generation != _sessionGeneration) {
      return;
    }

    onAutoStop?.call(samples);
    _emitEvent(AudioCaptureMaxDuration(samples: samples));
  }

  void _handleInterruption(AudioInterruptionEvent event) {
    if (_disposed || (!_isStarting && !_isCapturing)) {
      return;
    }

    emitVoiceLog(
      logger,
      level: VoiceLogLevel.warning,
      component: 'PlatformAudioInputAdapter',
      message: 'Audio capture interrupted by OS',
      fields: <String, Object?>{
        'reason': event.reason.name,
        if (event.message != null) 'detail': event.message,
      },
    );
    onInterruption?.call(event);
    final message =
        event.message ?? 'Capture interrupted (${event.reason.name}).';
    unawaited(abortCapture());
    _emitEvent(AudioCaptureInterrupted(message: message));
  }

  void _handleRouteChanges(List<AudioInputRoute> availableRoutes) {
    if (_disposed) {
      return;
    }

    final snapshot = List<AudioInputRoute>.unmodifiable(availableRoutes);
    _routeUpdateTail = _routeUpdateTail
        .then((_) => _applyRouteUpdate(snapshot))
        .catchError((Object _, StackTrace __) {});
  }

  Future<void> _applyRouteUpdate(List<AudioInputRoute> availableRoutes) async {
    final ordered = _orderedAvailableRoutes(availableRoutes);
    for (final candidate in ordered) {
      if (candidate == _currentRoute) {
        return;
      }
      try {
        await backend.selectInputRoute(candidate);
        _setCurrentRoute(candidate);
        return;
      } catch (_) {
        // Gracefully fall back to the next-highest available route.
      }
    }
    _setCurrentRoute(AudioInputRoute.builtInMic);
  }

  Future<AudioInputRoute> _resolveAndSelectBestRoute() async {
    List<AudioInputRoute> available;
    try {
      available = await backend.getAvailableRoutes();
    } catch (_) {
      available = const <AudioInputRoute>[AudioInputRoute.builtInMic];
    }

    final ordered = _orderedAvailableRoutes(available);
    for (final candidate in ordered) {
      try {
        await backend.selectInputRoute(candidate);
        _setCurrentRoute(candidate);
        return candidate;
      } catch (_) {
        // Gracefully fall back to the next-highest available route.
      }
    }

    _setCurrentRoute(AudioInputRoute.builtInMic);
    return AudioInputRoute.builtInMic;
  }

  List<AudioInputRoute> _orderedAvailableRoutes(
    List<AudioInputRoute> availableRoutes,
  ) {
    final available = availableRoutes.toSet();
    final ordered = <AudioInputRoute>[];
    for (final candidate in config.preferredRouteOrder) {
      if (available.contains(candidate) && !ordered.contains(candidate)) {
        ordered.add(candidate);
      }
    }
    if (!ordered.contains(AudioInputRoute.builtInMic)) {
      ordered.add(AudioInputRoute.builtInMic);
    }
    return ordered;
  }

  void _setCurrentRoute(AudioInputRoute next) {
    if (_currentRoute == next) {
      return;
    }
    final previous = _currentRoute;
    _currentRoute = next;
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'PlatformAudioInputAdapter',
      message: 'Audio input route changed',
      fields: <String, Object?>{
        'previous': previous.name,
        'next': next.name,
      },
    );
    onRouteChanged?.call(previous, next);
  }

  Int16List _applyClippingProtection(Int16List samples) {
    if (samples.isEmpty) {
      return samples;
    }

    var peakAbs = 0;
    var clippedCount = 0;
    final clipThreshold = config.clippingSampleThreshold;

    for (var i = 0; i < samples.length; i++) {
      final absSample = samples[i].abs();
      if (absSample > peakAbs) {
        peakAbs = absSample;
      }
      if (absSample >= clipThreshold) {
        clippedCount++;
      }
    }

    final clippingRatio = clippedCount / samples.length;
    final limiterCeiling = (32767 * config.agcLimiterThreshold).round();
    final shouldAttenuate =
        config.enableClippingProtection && peakAbs > limiterCeiling;

    Int16List output = samples;
    var appliedGain = 1.0;

    if (shouldAttenuate) {
      appliedGain = limiterCeiling / peakAbs;
      output = Int16List(samples.length);
      for (var i = 0; i < samples.length; i++) {
        final scaled = (samples[i] * appliedGain).round();
        output[i] = math.max(-limiterCeiling, math.min(limiterCeiling, scaled));
      }
    }

    final shouldReport = clippedCount > 0 &&
        (clippingRatio >= config.clippingRatioWarningThreshold ||
            shouldAttenuate);
    if (shouldReport) {
      onClippingDetected?.call(
        AudioClippingReport(
          totalSamples: samples.length,
          clippedSampleCount: clippedCount,
          peakAbsoluteSample: peakAbs,
          clippingRatio: clippingRatio,
          appliedGain: appliedGain,
          wasAttenuated: shouldAttenuate,
        ),
      );
    }

    return output;
  }

  bool _isCancelled(int generation) =>
      _disposed ||
      _abortRequested ||
      _stopRequestedWhileStarting ||
      generation != _sessionGeneration;

  void _clearSessionFlags(int generation) {
    if (generation == _sessionGeneration) {
      _isStarting = false;
      _isCapturing = false;
      _captureStartedAt = null;
      _stopRequestedWhileStarting = false;
      _abortRequested = false;
      _pendingStartFuture = null;
    }
    _cancelMaxDurationTimer();
  }

  void _cancelMaxDurationTimer() {
    _maxDurationTimer?.cancel();
    _maxDurationTimer = null;
  }

  Future<void> _safeAbortBackend() async {
    try {
      await backend.abortRecording();
    } catch (_) {
      // Best-effort abort to prevent dangling hardware lock.
    }
  }

  Future<void> _safeHapticFeedback() async {
    try {
      await _onHapticAutoStop();
    } catch (_) {
      // Platform haptic failure must not block auto-stop audio delivery.
    }
  }

  void _emitEvent(AudioCaptureEvent event) {
    if (!_captureEventsController.isClosed) {
      _captureEventsController.add(event);
    }
  }
}
