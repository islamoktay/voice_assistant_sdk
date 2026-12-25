import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Lightweight [ChangeNotifier] bridging [VoiceAssistantSdk] to Flutter widgets
/// without imposing BLoC, Riverpod, or another external state library.
///
/// Also observes [WidgetsBindingObserver.didHaveMemoryPressure] and forwards
/// OS low-memory signals to [VoiceAssistantSdk.handleMemoryPressure].
class VoiceAssistantController extends ChangeNotifier
    with WidgetsBindingObserver {
  /// Creates a controller wrapping [sdk].
  ///
  /// When [observeMemoryPressure] is `true` (default), registers with
  /// [WidgetsBinding.instance] to unload idle LLM weights under memory
  /// pressure.
  VoiceAssistantController({
    required this.sdk,
    this.ownsSdk = false,
    this.observeMemoryPressure = true,
  }) : _state = sdk.state {
    _subscription = sdk.events.listen(_handleEvent);
    if (observeMemoryPressure) {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  /// Underlying headless SDK instance.
  final VoiceAssistantSdk sdk;

  /// Whether [dispose] should also dispose [sdk].
  final bool ownsSdk;

  /// Whether OS memory pressure callbacks are forwarded to [sdk].
  final bool observeMemoryPressure;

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
    if (_disposed) {
      return;
    }
    unawaited(
        sdk.handleMemoryPressure().catchError((Object _, StackTrace __) {}));
  }

  @override
  void dispose() {
    _disposed = true;
    if (observeMemoryPressure) {
      WidgetsBinding.instance.removeObserver(this);
    }
    unawaited(_subscription?.cancel());
    if (ownsSdk) {
      unawaited(sdk.dispose());
    }
    super.dispose();
  }
}
