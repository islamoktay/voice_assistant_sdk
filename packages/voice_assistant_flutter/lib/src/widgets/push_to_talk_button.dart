import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../voice_assistant_controller.dart';
import 'voice_assistant_strings.dart';

/// Accessible press-and-hold push-to-talk button bound to a
/// [VoiceAssistantController].
///
/// Tracks the active pointer ID directly via [Listener] so finger drift on
/// touchscreens never cancels an in-progress PTT hold.
class PushToTalkButton extends StatefulWidget {
  /// Creates a push-to-talk button.
  const PushToTalkButton({
    required this.controller,
    this.size = 72,
    this.semanticLabel,
    this.strings = const VoiceAssistantStrings.english(),
    super.key,
  });

  /// Controller driving PTT capture and listening state.
  final VoiceAssistantController controller;

  /// Circular button diameter in logical pixels.
  final double size;

  /// Optional accessibility label override (defaults to
  /// [VoiceAssistantStrings.pttSemanticLabel]).
  final String? semanticLabel;

  /// Localized copy and accessibility hints for this widget.
  final VoiceAssistantStrings strings;

  @override
  State<PushToTalkButton> createState() => _PushToTalkButtonState();
}

class _PushToTalkButtonState extends State<PushToTalkButton> {
  int? _activePointerId;
  bool _keyboardHeld = false;

  @override
  void didUpdateWidget(covariant PushToTalkButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      if (_activePointerId != null || _keyboardHeld) {
        _activePointerId = null;
        _keyboardHeld = false;
        final oldController = oldWidget.controller;
        unawaited(
          Future<void>.sync(oldController.stopPtt).catchError(
            (Object error, StackTrace stackTrace) {
              oldController.onError?.call(error, stackTrace);
            },
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    if (_activePointerId != null || _keyboardHeld) {
      _activePointerId = null;
      _keyboardHeld = false;
      final controller = widget.controller;
      unawaited(
        Future<void>.sync(controller.stopPtt).catchError(
          (Object error, StackTrace stackTrace) {
            controller.onError?.call(error, stackTrace);
          },
        ),
      );
    }
    super.dispose();
  }

  void _handleSemanticToggle() {
    final controller = widget.controller;
    if (controller.isListening) {
      unawaited(
        Future<void>.sync(controller.stopPtt).catchError(
          (Object error, StackTrace stackTrace) {
            controller.onError?.call(error, stackTrace);
          },
        ),
      );
    } else if (controller.canStartPtt) {
      unawaited(
        Future<void>.sync(controller.startPtt).catchError(
          (Object error, StackTrace stackTrace) {
            controller.onError?.call(error, stackTrace);
          },
        ),
      );
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.space && key != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    final controller = widget.controller;
    if (event is KeyDownEvent) {
      if (_keyboardHeld || !controller.canStartPtt) {
        return KeyEventResult.handled;
      }
      _keyboardHeld = true;
      unawaited(
        Future<void>.sync(controller.startPtt).catchError(
          (Object error, StackTrace stackTrace) {
            _keyboardHeld = false;
            controller.onError?.call(error, stackTrace);
          },
        ),
      );
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent && _keyboardHeld) {
      _keyboardHeld = false;
      unawaited(
        Future<void>.sync(controller.stopPtt).catchError(
          (Object error, StackTrace stackTrace) {
            controller.onError?.call(error, stackTrace);
          },
        ),
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handlePointerDown(PointerDownEvent event) {
    final controller = widget.controller;
    if (_activePointerId != null || !controller.canStartPtt) {
      return;
    }
    final pointerId = event.pointer;
    _activePointerId = pointerId;
    unawaited(
      Future<void>.sync(controller.startPtt).catchError(
        (Object error, StackTrace stackTrace) {
          if (_activePointerId == pointerId) {
            _activePointerId = null;
          }
          controller.onError?.call(error, stackTrace);
        },
      ),
    );
  }

  void _handlePointerRelease(int pointerId) {
    if (_activePointerId != pointerId) {
      return;
    }
    _activePointerId = null;
    final controller = widget.controller;
    unawaited(
      Future<void>.sync(controller.stopPtt).catchError(
        (Object error, StackTrace stackTrace) {
          controller.onError?.call(error, stackTrace);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        final listening = controller.isListening;
        final processing = controller.isProcessing;
        final enabled = controller.canStartPtt || listening;

        final Color backgroundColor;
        final Color foregroundColor;
        if (listening) {
          backgroundColor = colorScheme.error;
          foregroundColor = colorScheme.onError;
        } else if (controller.canStartPtt) {
          backgroundColor = colorScheme.primary;
          foregroundColor = colorScheme.onPrimary;
        } else {
          backgroundColor = colorScheme.surfaceContainerHighest;
          foregroundColor = colorScheme.onSurfaceVariant;
        }

        final String hint;
        if (listening) {
          hint = widget.strings.pttHintListening;
        } else if (processing) {
          hint = widget.strings.pttHintProcessing;
        } else if (controller.canStartPtt) {
          hint = widget.strings.pttHintReady;
        } else {
          hint = widget.strings.pttHintUnavailable;
        }

        final Widget child;
        if (processing) {
          child = SizedBox(
            width: widget.size * 0.4,
            height: widget.size * 0.4,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: foregroundColor,
            ),
          );
        } else {
          child = Icon(
            listening ? Icons.mic : Icons.mic_none,
            color: foregroundColor,
            size: widget.size * 0.45,
          );
        }

        return Focus(
          onKeyEvent: _handleKeyEvent,
          child: Semantics(
            button: true,
            enabled: enabled,
            label: widget.semanticLabel ?? widget.strings.pttSemanticLabel,
            hint: hint,
            onTap: enabled ? _handleSemanticToggle : null,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _handlePointerDown,
              onPointerUp: (event) => _handlePointerRelease(event.pointer),
              onPointerCancel: (event) => _handlePointerRelease(event.pointer),
              child: Container(
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: backgroundColor,
                ),
                alignment: Alignment.center,
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}
