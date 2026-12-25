import 'dart:async';

import 'package:flutter/material.dart';

import '../voice_assistant_controller.dart';

/// Accessible press-and-hold push-to-talk button bound to a
/// [VoiceAssistantController].
class PushToTalkButton extends StatelessWidget {
  /// Creates a push-to-talk button.
  const PushToTalkButton({
    required this.controller,
    this.size = 72,
    this.semanticLabel = 'Hold to speak',
    super.key,
  });

  /// Controller driving PTT capture and listening state.
  final VoiceAssistantController controller;

  /// Circular button diameter in logical pixels.
  final double size;

  /// Accessibility label announced by screen readers.
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final listening = controller.isListening;
        final backgroundColor =
            listening ? theme.colorScheme.error : theme.colorScheme.primary;
        final foregroundColor =
            listening ? theme.colorScheme.onError : theme.colorScheme.onPrimary;

        return Semantics(
          button: true,
          label: semanticLabel,
          hint: listening ? 'Listening' : 'Press and hold to talk',
          child: GestureDetector(
            onTapDown: (_) => unawaited(controller.startPtt()),
            onTapUp: (_) => unawaited(controller.stopPtt()),
            onTapCancel: () => unawaited(controller.stopPtt()),
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: backgroundColor,
              ),
              alignment: Alignment.center,
              child: Icon(
                listening ? Icons.mic : Icons.mic_none,
                color: foregroundColor,
                size: size * 0.45,
              ),
            ),
          ),
        );
      },
    );
  }
}
