import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import '../audio/platform_audio_input_adapter.dart';
import '../voice_assistant_controller.dart';

/// Injectable continuous mono 16-bit PCM frame stream consumed by
/// [WakeWordTrigger] for hands-free `"Hey [App]"` listening.
abstract interface class WakeWordAudioStreamSource {
  /// Starts streaming mono 16-bit PCM frames at [sampleRateHz].
  Stream<Int16List> startFrameStream({int sampleRateHz = 16000});

  /// Stops streaming audio frames and releases the active mic capture.
  Future<void> stopFrameStream();

  /// Releases underlying audio resources permanently.
  Future<void> dispose();
}

/// Optional extension of [WakeWordAudioStreamSource] supporting wireless
/// Bluetooth headphone routing (BLE Audio / Classic HFP), live hot-swap, and
/// variable hardware sample rates (e.g., 8 kHz HFP CVSD, 24/48 kHz earbuds).
abstract interface class RoutableWakeWordAudioStreamSource
    implements WakeWordAudioStreamSource {
  /// Queries currently connected audio input routes.
  Future<List<AudioInputRoute>> getAvailableRoutes();

  /// Requests switching continuous capture to [route].
  Future<void> selectInputRoute(AudioInputRoute route);

  /// Optional broadcast stream of updated available input routes.
  Stream<List<AudioInputRoute>>? get routeChanges;

  /// Actual sample rate currently delivered by [startFrameStream] (for example,
  /// `8000` on Bluetooth HFP CVSD, `16000` on mSBC, or `48000` on BLE Audio).
  int get currentSampleRateHz;
}

/// Lifecycle state of [WakeWordTrigger].
enum WakeWordTriggerState {
  /// Not started or stopped by the caller.
  stopped,

  /// Actively scanning incoming audio frames for a configured wake phrase.
  listeningForWakeWord,

  /// Wake phrase spotted; capturing the follow-up command until trailing
  /// silence or [WakeWordConfig.maxCommandDuration].
  capturingCommand,

  /// Temporarily suspended because PTT/processing is active or paused manually.
  paused,
}

/// Opt-in hands-free `"Hey [App]"` wake-word trigger coexisting cleanly with
/// manual [PushToTalkButton] / [VoiceAssistantController] usage.
///
/// Guarantees:
/// - **Human-in-the-loop safety:** Dispatches detected commands through
///   [VoiceAssistantSdk.processTranscript] (one-shot) or
///   [VoiceAssistantSdk.feedPcm] (two-step), which always emit
///   `VoiceActionDraft`, `VoiceLowConfidence`, or `VoiceRejected` — never
///   auto-committing mutations.
/// - **PTT priority:** Automatically pauses whenever manual PTT starts or the
///   SDK enters `processing`, and resumes once back in `ready`.
/// - **Serialized frame pump:** Incoming PCM frames are processed sequentially
///   so native STT/VAD drivers are never invoked concurrently.
class WakeWordTrigger extends ChangeNotifier {
  /// Creates a [WakeWordTrigger].
  WakeWordTrigger({
    required this.controller,
    required this.engine,
    required this.config,
    required this.audioSource,
    this.processTrailingTranscriptImmediately = true,
    this.minTrailingWordsForImmediateDispatch = 2,
    this.releaseMicOnPtt = true,
    this.maxQueuedFrames = defaultMaxQueuedFrames,
    this.preferredRouteOrder = AudioCaptureConfig.defaultRoutePriority,
    this.onRouteChanged,
    this.onWakeWordDetected,
    this.onError,
    this.logger,
    Future<void> Function()? onHapticTrigger,
    this.enableHapticFeedback = true,
  })  : _onHapticTrigger = onHapticTrigger ?? HapticFeedback.selectionClick,
        assert(
          minTrailingWordsForImmediateDispatch > 0,
          'minTrailingWordsForImmediateDispatch must be positive',
        ),
        assert(maxQueuedFrames > 0, 'maxQueuedFrames must be positive') {
    controller.addListener(_onControllerChanged);
  }

  /// Default cap on queued wake-word audio frames before dropping oldest.
  static const int defaultMaxQueuedFrames = 32;

  /// Controller bridged to the host's [VoiceAssistantSdk].
  final VoiceAssistantController controller;

  /// Pluggable wake-word engine (`SttWakeWordEngine` or a custom KWS engine).
  final WakeWordEngine engine;

  /// Wake-word phrases, sensitivity, energy threshold, and capture timeouts.
  final WakeWordConfig config;

  /// Streaming PCM audio source feeding frames while active.
  final WakeWordAudioStreamSource audioSource;

  /// When `true` and [WakeWordDetection.trailingTranscript] contains at least
  /// [minTrailingWordsForImmediateDispatch] words, dispatches the transcript
  /// directly via [VoiceAssistantSdk.processTranscript].
  final bool processTrailingTranscriptImmediately;

  /// Minimum word count in a one-shot trailing transcript to skip waiting for
  /// follow-up audio capture.
  final int minTrailingWordsForImmediateDispatch;

  /// When `true` (default), releases the wake-word microphone stream whenever
  /// manual PTT begins and restarts it cleanly once the SDK returns to
  /// `ready`, preventing dual-mic hardware contention on Android/iOS.
  final bool releaseMicOnPtt;

  /// Maximum number of buffered PCM frames awaiting inference before the oldest
  /// frame is dropped to prevent unbounded memory growth under thermal load.
  final int maxQueuedFrames;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  /// Optional callback invoked each time a wake phrase is detected.
  final ValueChanged<WakeWordDetection>? onWakeWordDetected;

  /// Priority order used when [audioSource] implements
  /// [RoutableWakeWordAudioStreamSource].
  final List<AudioInputRoute> preferredRouteOrder;

  /// Optional callback invoked when the active input route changes (for
  /// example, wireless earbuds connecting or disconnecting mid-session).
  final AudioRouteChangedCallback? onRouteChanged;

  /// Optional error callback for stream or inference failures.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// Whether haptic feedback plays upon wake-word detection.
  final bool enableHapticFeedback;

  final Future<void> Function() _onHapticTrigger;
  final StreamController<WakeWordDetection> _detectionsController =
      StreamController<WakeWordDetection>.broadcast();
  final Queue<Int16List> _frameQueue = Queue<Int16List>();

  StreamSubscription<Int16List>? _frameSub;
  StreamSubscription<List<AudioInputRoute>>? _routeSub;
  WakeWordTriggerState _state = WakeWordTriggerState.stopped;
  WakeWordDetection? _lastDetection;
  AudioInputRoute _currentRoute = AudioInputRoute.builtInMic;
  bool _running = false;
  bool _isStarting = false;
  bool _manuallyPaused = false;
  bool _micReleasedForPtt = false;
  Future<void>? _releaseInFlight;
  int _micEpoch = 0;
  bool _pumping = false;
  bool _disposed = false;

  // Two-step capture accumulators (measured in samples).
  final List<int> _captureBuffer = <int>[];
  bool _captureSawSpeech = false;
  int _captureTotalSamples = 0;
  int _captureTrailingSilenceSamples = 0;

  /// Current trigger state.
  WakeWordTriggerState get state => _state;

  /// Whether [start] has been called and [stop] / [dispose] has not.
  bool get isRunning => _running && !_disposed;

  /// Most recent wake-word detection emitted by this trigger, if any.
  WakeWordDetection? get lastDetection => _lastDetection;

  /// Currently selected input route (always [AudioInputRoute.builtInMic] when
  /// [audioSource] is not a [RoutableWakeWordAudioStreamSource]).
  AudioInputRoute get currentRoute => _currentRoute;

  int get _activeSampleRateHz {
    final source = audioSource;
    if (source is RoutableWakeWordAudioStreamSource &&
        source.currentSampleRateHz > 0) {
      return source.currentSampleRateHz;
    }
    return config.sampleRateHz;
  }

  /// Broadcast stream of wake-word detections.
  Stream<WakeWordDetection> get detections => _detectionsController.stream;

  /// Loads [engine] (if needed) and starts listening for wake phrases.
  Future<void> start() async {
    if (_disposed || _running || _isStarting) {
      return;
    }
    _isStarting = true;
    final startEpoch = ++_micEpoch;
    try {
      if (!engine.isLoaded) {
        await engine.load(config);
      }
      if (_disposed || startEpoch != _micEpoch) {
        return;
      }

      _running = true;
      _manuallyPaused = false;
      _micReleasedForPtt = false;
      _resetCaptureBuffer();

      final source = audioSource;
      if (source is RoutableWakeWordAudioStreamSource) {
        await _resolveAndSelectBestRoute(source);
        if (_disposed || !_running || startEpoch != _micEpoch) {
          return;
        }
        final routeStream = source.routeChanges;
        if (routeStream != null) {
          _routeSub = routeStream.listen(
            (List<AudioInputRoute> routes) =>
                unawaited(_applyRouteUpdate(source, routes)),
            onError: _reportError,
          );
        }
      }

      final stream = audioSource.startFrameStream(
        sampleRateHz: config.sampleRateHz,
      );
      _frameSub = stream.listen(
        _enqueueFrame,
        onError: _reportError,
      );

      if (controller.state == VoiceSessionState.ready) {
        _setState(WakeWordTriggerState.listeningForWakeWord);
      } else {
        _setState(WakeWordTriggerState.paused);
      }
    } finally {
      _isStarting = false;
    }
  }

  /// Stops wake-word listening and stops the underlying audio stream.
  Future<void> stop() async {
    _micEpoch++;
    if (!_running && !_isStarting) {
      return;
    }
    _running = false;
    _manuallyPaused = false;
    _micReleasedForPtt = false;
    _releaseInFlight = null;
    _frameQueue.clear();
    _resetCaptureBuffer();
    engine.reset();

    final sub = _frameSub;
    _frameSub = null;
    await sub?.cancel();
    final routeSub = _routeSub;
    _routeSub = null;
    await routeSub?.cancel();
    await audioSource.stopFrameStream();

    if (!_disposed) {
      _setState(WakeWordTriggerState.stopped);
    }
  }

  /// Temporarily suspends wake-word scanning without closing the audio stream.
  void pause() {
    if (_disposed || !_running) {
      return;
    }
    _manuallyPaused = true;
    _frameQueue.clear();
    _resetCaptureBuffer();
    engine.reset();
    _setState(WakeWordTriggerState.paused);
  }

  /// Idempotently pauses wake-word scanning and awaits microphone stream
  /// release before manual PTT opens the recorder.
  ///
  /// Pass `wakeTrigger.releaseForPtt` as
  /// `PlatformAudioInputAdapter.beforeCaptureStart` to guarantee serialized
  /// microphone handoff with zero contention.
  Future<void> releaseForPtt() {
    if (_disposed || !_running) {
      return Future<void>.value();
    }
    final inFlight = _releaseInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    if (_micReleasedForPtt) {
      return Future<void>.value();
    }

    _micReleasedForPtt = true;
    final epoch = ++_micEpoch;
    _frameQueue.clear();
    _resetCaptureBuffer();
    engine.reset();
    _setState(WakeWordTriggerState.paused);

    final sub = _frameSub;
    _frameSub = null;
    final releaseFuture = _performRelease(epoch, sub);
    _releaseInFlight = releaseFuture;
    return releaseFuture;
  }

  Future<void> _performRelease(
    int epoch,
    StreamSubscription<Int16List>? sub,
  ) async {
    try {
      await sub?.cancel();
      if (_disposed || epoch != _micEpoch) {
        return;
      }
      await audioSource.stopFrameStream();
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.debug,
        component: 'WakeWordTrigger',
        message: 'Released wake-word mic stream before PTT capture',
      );
    } finally {
      if (epoch == _micEpoch) {
        _releaseInFlight = null;
      }
    }
  }

  /// Resumes wake-word scanning after a prior [pause].
  void resume() {
    if (_disposed || !_running) {
      return;
    }
    _manuallyPaused = false;
    if (controller.state == VoiceSessionState.ready) {
      engine.reset();
      _reacquireFrameStreamIfReleased();
      _setState(WakeWordTriggerState.listeningForWakeWord);
    }
  }

  void _reacquireFrameStreamIfReleased() {
    if (!_micReleasedForPtt || _disposed || !_running) {
      return;
    }
    _micReleasedForPtt = false;
    _releaseInFlight = null;
    _micEpoch++;
    final stream = audioSource.startFrameStream(
      sampleRateHz: config.sampleRateHz,
    );
    _frameSub = stream.listen(
      _enqueueFrame,
      onError: _reportError,
    );
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.debug,
      component: 'WakeWordTrigger',
      message: 'Reacquired wake-word mic stream after PTT',
    );
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _running = false;
    _frameQueue.clear();
    _resetCaptureBuffer();
    controller.removeListener(_onControllerChanged);
    unawaited(_frameSub?.cancel());
    _frameSub = null;
    unawaited(_routeSub?.cancel());
    _routeSub = null;
    unawaited(
        audioSource.stopFrameStream().catchError((Object _, StackTrace __) {}));
    unawaited(_detectionsController.close());
    super.dispose();
  }

  void _onControllerChanged() {
    if (_disposed || !_running || _manuallyPaused) {
      return;
    }

    final sdkState = controller.state;
    if (sdkState == VoiceSessionState.listening ||
        sdkState == VoiceSessionState.processing) {
      if (_state != WakeWordTriggerState.paused) {
        _frameQueue.clear();
        _resetCaptureBuffer();
        engine.reset();
        _setState(WakeWordTriggerState.paused);
      }
      if (releaseMicOnPtt &&
          sdkState == VoiceSessionState.listening &&
          !_micReleasedForPtt) {
        unawaited(
          releaseForPtt().catchError((Object _, StackTrace __) {}),
        );
      }
      return;
    }

    if (sdkState == VoiceSessionState.ready &&
        _state == WakeWordTriggerState.paused) {
      engine.reset();
      _reacquireFrameStreamIfReleased();
      _setState(WakeWordTriggerState.listeningForWakeWord);
    }
  }

  void _enqueueFrame(Int16List frame) {
    if (_disposed || !_running || frame.isEmpty) {
      return;
    }
    if (_state == WakeWordTriggerState.paused ||
        _state == WakeWordTriggerState.stopped) {
      return;
    }
    if (_frameQueue.length >= maxQueuedFrames) {
      _frameQueue.removeFirst();
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.warning,
        component: 'WakeWordTrigger',
        message: 'Dropped oldest queued wake-word audio frame',
        fields: <String, Object?>{'maxQueuedFrames': maxQueuedFrames},
      );
    }
    _frameQueue.addLast(frame);
    if (!_pumping) {
      unawaited(_pumpQueue());
    }
  }

  Future<void> _pumpQueue() async {
    _pumping = true;
    try {
      while (_frameQueue.isNotEmpty && _running && !_disposed) {
        final frame = _frameQueue.removeFirst();
        if (_state == WakeWordTriggerState.listeningForWakeWord) {
          await _handleWakeFrame(frame);
        } else if (_state == WakeWordTriggerState.capturingCommand) {
          await _handleCaptureFrame(frame);
        }
      }
    } catch (error, stackTrace) {
      _reportError(error, stackTrace);
    } finally {
      _pumping = false;
    }
  }

  Future<void> _handleWakeFrame(Int16List frame) async {
    final detection = await engine.processFrame(
      frame,
      sampleRateHz: _activeSampleRateHz,
    );
    if (detection == null || _disposed || !_running) {
      return;
    }
    if (_state != WakeWordTriggerState.listeningForWakeWord) {
      return;
    }

    _lastDetection = detection;
    if (enableHapticFeedback) {
      unawaited(
        _onHapticTrigger().catchError((Object _, StackTrace __) {}),
      );
    }
    onWakeWordDetected?.call(detection);
    if (!_detectionsController.isClosed) {
      _detectionsController.add(detection);
    }
    unawaited(controller.sdk.preWarmLlm());

    final trailing = detection.trailingTranscript?.trim();
    final trailingWords = (trailing == null || trailing.isEmpty)
        ? 0
        : trailing.split(RegExp(r'\s+')).length;

    if (processTrailingTranscriptImmediately &&
        trailing != null &&
        trailingWords >= minTrailingWordsForImmediateDispatch) {
      _frameQueue.clear();
      _setState(WakeWordTriggerState.paused);
      try {
        await controller.sdk.processTranscript(trailing);
      } catch (error, stackTrace) {
        _reportError(error, stackTrace);
        if (!_disposed &&
            _running &&
            !_manuallyPaused &&
            controller.state == VoiceSessionState.ready) {
          _setState(WakeWordTriggerState.listeningForWakeWord);
        }
      }
      return;
    }

    _resetCaptureBuffer();
    _setState(WakeWordTriggerState.capturingCommand);
  }

  Future<void> _handleCaptureFrame(Int16List frame) async {
    final rms = SttWakeWordEngine.computePcm16Rms(frame);
    final isSpeech = rms >= config.speechEnergyThreshold;

    _captureBuffer.addAll(frame);
    _captureTotalSamples += frame.length;
    if (isSpeech) {
      _captureSawSpeech = true;
      _captureTrailingSilenceSamples = 0;
    } else if (_captureSawSpeech) {
      _captureTrailingSilenceSamples += frame.length;
    }

    final activeRate = _activeSampleRateHz;
    final silenceStopSamples =
        (activeRate * config.silenceStopTimeout.inMilliseconds) ~/ 1000;
    final maxCommandSamples =
        (activeRate * config.maxCommandDuration.inMilliseconds) ~/ 1000;
    final noSpeechSamples =
        (activeRate * config.noSpeechTimeout.inMilliseconds) ~/ 1000;

    if (!_captureSawSpeech && _captureTotalSamples >= noSpeechSamples) {
      _resetCaptureBuffer();
      engine.reset();
      _setState(WakeWordTriggerState.listeningForWakeWord);
      return;
    }

    final shouldDispatch = (_captureSawSpeech &&
            _captureTrailingSilenceSamples >= silenceStopSamples) ||
        _captureTotalSamples >= maxCommandSamples;

    if (!shouldDispatch) {
      return;
    }

    final utterance = Int16List.fromList(_captureBuffer);
    _resetCaptureBuffer();
    _frameQueue.clear();
    if (controller.state != VoiceSessionState.ready) {
      _setState(WakeWordTriggerState.paused);
      return;
    }
    _setState(WakeWordTriggerState.paused);

    try {
      await controller.sdk.feedPcm(
        utterance,
        sampleRateHz: activeRate,
      );
    } catch (error, stackTrace) {
      _reportError(error, stackTrace);
      if (!_disposed &&
          _running &&
          !_manuallyPaused &&
          controller.state == VoiceSessionState.ready) {
        _setState(WakeWordTriggerState.listeningForWakeWord);
      }
    }
  }

  void _resetCaptureBuffer() {
    _captureBuffer.clear();
    _captureSawSpeech = false;
    _captureTotalSamples = 0;
    _captureTrailingSilenceSamples = 0;
  }

  void _setState(WakeWordTriggerState next) {
    if (_state == next || _disposed) {
      return;
    }
    _state = next;
    notifyListeners();
  }

  void _reportError(Object error, StackTrace stackTrace) {
    onError?.call(error, stackTrace);
  }

  Future<void> _resolveAndSelectBestRoute(
    RoutableWakeWordAudioStreamSource source,
  ) async {
    List<AudioInputRoute> available;
    try {
      available = await source.getAvailableRoutes();
    } catch (_) {
      available = const <AudioInputRoute>[AudioInputRoute.builtInMic];
    }
    await _selectFirstWorkingRoute(source, available);
  }

  Future<void> _applyRouteUpdate(
    RoutableWakeWordAudioStreamSource source,
    List<AudioInputRoute> availableRoutes,
  ) async {
    if (_disposed || !_running) {
      return;
    }
    await _selectFirstWorkingRoute(source, availableRoutes);
  }

  Future<void> _selectFirstWorkingRoute(
    RoutableWakeWordAudioStreamSource source,
    List<AudioInputRoute> availableRoutes,
  ) async {
    final available = availableRoutes.toSet();
    final ordered = <AudioInputRoute>[];
    for (final candidate in preferredRouteOrder) {
      if (available.contains(candidate) && !ordered.contains(candidate)) {
        ordered.add(candidate);
      }
    }
    if (!ordered.contains(AudioInputRoute.builtInMic)) {
      ordered.add(AudioInputRoute.builtInMic);
    }

    for (final candidate in ordered) {
      if (candidate == _currentRoute) {
        return;
      }
      try {
        await source.selectInputRoute(candidate);
        _setCurrentRoute(candidate);
        return;
      } catch (_) {
        // Fall back to next-highest available route (e.g., BLE -> SCO -> mic).
      }
    }
    _setCurrentRoute(AudioInputRoute.builtInMic);
  }

  void _setCurrentRoute(AudioInputRoute next) {
    if (_currentRoute == next || _disposed) {
      return;
    }
    final previous = _currentRoute;
    _currentRoute = next;
    onRouteChanged?.call(previous, next);
    notifyListeners();
  }
}
