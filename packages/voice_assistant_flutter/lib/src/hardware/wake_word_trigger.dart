import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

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
    this.onWakeWordDetected,
    this.onError,
    Future<void> Function()? onHapticTrigger,
    this.enableHapticFeedback = true,
  })  : _onHapticTrigger = onHapticTrigger ?? HapticFeedback.selectionClick,
        assert(
          minTrailingWordsForImmediateDispatch > 0,
          'minTrailingWordsForImmediateDispatch must be positive',
        ) {
    controller.addListener(_onControllerChanged);
  }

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

  /// Optional callback invoked each time a wake phrase is detected.
  final ValueChanged<WakeWordDetection>? onWakeWordDetected;

  /// Optional error callback for stream or inference failures.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// Whether haptic feedback plays upon wake-word detection.
  final bool enableHapticFeedback;

  final Future<void> Function() _onHapticTrigger;
  final StreamController<WakeWordDetection> _detectionsController =
      StreamController<WakeWordDetection>.broadcast();
  final Queue<Int16List> _frameQueue = Queue<Int16List>();

  StreamSubscription<Int16List>? _frameSub;
  WakeWordTriggerState _state = WakeWordTriggerState.stopped;
  WakeWordDetection? _lastDetection;
  bool _running = false;
  bool _manuallyPaused = false;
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

  /// Broadcast stream of wake-word detections.
  Stream<WakeWordDetection> get detections => _detectionsController.stream;

  /// Loads [engine] (if needed) and starts listening for wake phrases.
  Future<void> start() async {
    if (_disposed || _running) {
      return;
    }
    if (!engine.isLoaded) {
      await engine.load(config);
    }
    if (_disposed) {
      return;
    }

    _running = true;
    _manuallyPaused = false;
    _resetCaptureBuffer();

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
  }

  /// Stops wake-word listening and stops the underlying audio stream.
  Future<void> stop() async {
    if (!_running) {
      return;
    }
    _running = false;
    _manuallyPaused = false;
    _frameQueue.clear();
    _resetCaptureBuffer();
    engine.reset();

    final sub = _frameSub;
    _frameSub = null;
    await sub?.cancel();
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

  /// Resumes wake-word scanning after a prior [pause].
  void resume() {
    if (_disposed || !_running) {
      return;
    }
    _manuallyPaused = false;
    if (controller.state == VoiceSessionState.ready) {
      engine.reset();
      _setState(WakeWordTriggerState.listeningForWakeWord);
    }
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
      return;
    }

    if (sdkState == VoiceSessionState.ready &&
        _state == WakeWordTriggerState.paused) {
      engine.reset();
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
      sampleRateHz: config.sampleRateHz,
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

    final silenceStopSamples =
        (config.sampleRateHz * config.silenceStopTimeout.inMilliseconds) ~/
            1000;
    final maxCommandSamples =
        (config.sampleRateHz * config.maxCommandDuration.inMilliseconds) ~/
            1000;
    final noSpeechSamples =
        (config.sampleRateHz * config.noSpeechTimeout.inMilliseconds) ~/ 1000;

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
    _setState(WakeWordTriggerState.paused);

    try {
      await controller.sdk.feedPcm(
        utterance,
        sampleRateHz: config.sampleRateHz,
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
}
