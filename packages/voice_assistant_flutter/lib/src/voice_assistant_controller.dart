import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Lightweight [ChangeNotifier] bridging [VoiceAssistantSdk] to Flutter widgets
/// without imposing BLoC, Riverpod, or another external state library.
class VoiceAssistantController extends ChangeNotifier {
  /// Creates a controller wrapping [sdk].
  VoiceAssistantController({
    required this.sdk,
    this.ownsSdk = false,
  }) : _state = sdk.state {
    _subscription = sdk.events.listen(_handleEvent);
  }

  /// Underlying headless SDK instance.
  final VoiceAssistantSdk sdk;

  /// Whether [dispose] should also dispose [sdk].
  final bool ownsSdk;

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
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    if (ownsSdk) {
      unawaited(sdk.dispose());
    }
    super.dispose();
  }
}
