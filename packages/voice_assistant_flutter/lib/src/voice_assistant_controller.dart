import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Lightweight [ChangeNotifier] bridging [VoiceAssistantSdk] to Flutter widgets
/// without imposing BLoC, Riverpod, or another external state library.
///
/// Also observes [WidgetsBindingObserver.didHaveMemoryPressure] (forwarding OS
/// low-memory signals to [VoiceAssistantSdk.handleMemoryPressure]) and
/// [WidgetsBindingObserver.didChangeAppLifecycleState] (aborting active PTT
/// capture when the app moves into the background).
class VoiceAssistantController extends ChangeNotifier
    with WidgetsBindingObserver {
  /// Creates a controller wrapping [sdk].
  ///
  /// When [observeMemoryPressure] is `true` (default), registers with
  /// [WidgetsBinding.instance] to unload idle LLM weights under memory
  /// pressure.
  ///
  /// When [abortCaptureOnBackground] is `true` (defaults to matching
  /// [observeMemoryPressure]), aborts active PTT listening whenever the app
  /// enters `paused`, `inactive`, or `detached`.
  VoiceAssistantController({
    required this.sdk,
    this.ownsSdk = false,
    this.observeMemoryPressure = true,
    bool? abortCaptureOnBackground,
    this.onError,
    this.logger,
  })  : abortCaptureOnBackground =
            abortCaptureOnBackground ?? observeMemoryPressure,
        _state = sdk.state {
    _subscription = sdk.events.listen(_handleEvent);
    if (_shouldObserveBinding) {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  /// Underlying headless SDK instance.
  final VoiceAssistantSdk sdk;

  /// Whether [dispose] should also dispose [sdk].
  final bool ownsSdk;

  /// Whether OS memory pressure callbacks are forwarded to [sdk].
  final bool observeMemoryPressure;

  /// Whether active PTT capture is aborted automatically when the app moves to
  /// the background.
  final bool abortCaptureOnBackground;

  /// Optional error handler for asynchronous failures triggered through this
  /// controller or bound widgets (for example, `startPtt`/`stopPtt` errors).
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// Optional structured diagnostic logger.
  final VoiceLogger? logger;

  bool get _shouldObserveBinding =>
      observeMemoryPressure || abortCaptureOnBackground;

  StreamSubscription<VoiceEvent>? _subscription;
  VoiceSessionState _state;
  VoiceEvent? _lastEvent;
  bool _disposed = false;

  /// Current session state mirrored from [sdk].
  VoiceSessionState get state => _state;

  /// Most recent non-state event emitted by [sdk], if any.
  VoiceEvent? get lastEvent => _lastEvent;

  /// Whether the SDK is currently capturing push-to-talk audio.
  bool get isListening => _state == VoiceSessionState.listening;

  /// Whether the SDK is currently processing a captured utterance.
  bool get isProcessing => _state == VoiceSessionState.processing;

  /// Whether a new push-to-talk hold can safely start right now.
  bool get canStartPtt => _state == VoiceSessionState.ready;

  /// Clears [lastEvent] and notifies listeners if it was non-null.
  void clearLastEvent() {
    if (_disposed || _lastEvent == null) {
      return;
    }
    _lastEvent = null;
    notifyListeners();
  }

  /// Initializes the underlying SDK.
  Future<void> initialize() => sdk.initialize();

  /// Starts push-to-talk capture.
  Future<void> startPtt() => sdk.startPtt();

  /// Stops push-to-talk capture.
  Future<void> stopPtt() => sdk.stopPtt();

  void _handleEvent(VoiceEvent event) {
    if (_disposed) {
      return;
    }
    if (event is VoiceStateChanged) {
      _state = event.state;
    } else {
      _lastEvent = event;
    }
    notifyListeners();
  }

  @override
  void didHaveMemoryPressure() {
    if (_disposed || !observeMemoryPressure) {
      return;
    }
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.warning,
      component: 'VoiceAssistantController',
      message: 'OS memory pressure received; unloading idle LLM weights',
    );
    unawaited(
      sdk.handleMemoryPressure().catchError((Object _, StackTrace __) {}),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed ||
        !abortCaptureOnBackground ||
        (!isListening && sdk.state != VoiceSessionState.listening)) {
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.info,
        component: 'VoiceAssistantController',
        message: 'App backgrounded while listening; aborting PTT capture',
        fields: <String, Object?>{'lifecycleState': state.name},
      );
      unawaited(
        sdk
            .abortListening(
              message: 'Capture aborted because app moved to background.',
            )
            .catchError((Object _, StackTrace __) {}),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_shouldObserveBinding) {
      WidgetsBinding.instance.removeObserver(this);
    }
    unawaited(_subscription?.cancel());
    if (ownsSdk) {
      unawaited(sdk.dispose());
    }
    super.dispose();
  }
}
