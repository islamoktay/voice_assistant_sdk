import 'package:flutter/material.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'voice_assistant_strings.dart';

/// Compact feedback bar displayed when an utterance is rejected or aborted.
///
/// Shows the raw transcript (or a fallback message when empty), a one-tap
/// **Retry** button, and a **Quick Edit** fallback callback.
class VoiceRejectedRetryBar extends StatelessWidget {
  /// Creates a rejected-utterance retry bar.
  const VoiceRejectedRetryBar({
    required this.rawTranscript,
    required this.onRetry,
    this.onQuickEdit,
    this.reason,
    this.message,
    this.retryLabel,
    this.quickEditLabel,
    this.emptyTranscriptPlaceholder,
    this.strings = const VoiceAssistantStrings.english(),
    super.key,
  });

  /// Creates a [VoiceRejectedRetryBar] directly from a [VoiceRejected] event.
  factory VoiceRejectedRetryBar.fromEvent({
    required VoiceRejected event,
    required VoidCallback onRetry,
    VoidCallback? onQuickEdit,
    String? retryLabel,
    String? quickEditLabel,
    String? emptyTranscriptPlaceholder,
    VoiceAssistantStrings strings = const VoiceAssistantStrings.english(),
    Key? key,
  }) {
    return VoiceRejectedRetryBar(
      key: key,
      rawTranscript: event.rawTranscript,
      reason: event.reason,
      message: event.message,
      onRetry: onRetry,
      onQuickEdit: onQuickEdit,
      retryLabel: retryLabel,
      quickEditLabel: quickEditLabel,
      emptyTranscriptPlaceholder: emptyTranscriptPlaceholder,
      strings: strings,
    );
  }

  /// Raw STT transcript (may be empty if capture aborted early).
  final String rawTranscript;

  /// Optional categorized rejection reason used for default heading text.
  final VoiceRejectionReason? reason;

  /// Optional custom status message overriding the default [reason] heading.
  final String? message;

  /// Callback invoked when the user taps the retry button.
  final VoidCallback onRetry;

  /// Optional callback invoked when the user chooses the quick-edit fallback.
  /// When `null`, the quick-edit button is omitted.
  final VoidCallback? onQuickEdit;

  /// Optional override label for the retry action button.
  final String? retryLabel;

  /// Optional override label for the quick-edit fallback button.
  final String? quickEditLabel;

  /// Optional override text shown when [rawTranscript] is empty.
  final String? emptyTranscriptPlaceholder;

  /// Localized copy and accessibility hints for this bar.
  final VoiceAssistantStrings strings;

  String _headingText() {
    if (message != null && message!.trim().isNotEmpty) {
      return message!.trim();
    }
    return strings.rejectionHeading(reason);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasTranscript = rawTranscript.trim().isNotEmpty;
    final displayTranscript = hasTranscript
        ? '"$rawTranscript"'
        : (emptyTranscriptPlaceholder ?? strings.emptyTranscriptPlaceholder);
    final heading = _headingText();

    return Semantics(
      container: true,
      liveRegion: true,
      label: '$heading. $displayTranscript',
      child: Material(
        color: colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    (reason == VoiceRejectionReason.audioInterrupted ||
                            reason == VoiceRejectionReason.permissionDenied)
                        ? Icons.mic_off_outlined
                        : Icons.error_outline_rounded,
                    color: colorScheme.onErrorContainer,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          heading,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colorScheme.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          displayTranscript,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onErrorContainer,
                            fontStyle: hasTranscript
                                ? FontStyle.italic
                                : FontStyle.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: <Widget>[
                  if (onQuickEdit != null)
                    Semantics(
                      hint: strings.quickEditHint,
                      child: OutlinedButton.icon(
                        onPressed: onQuickEdit,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: Text(quickEditLabel ?? strings.quickEditLabel),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colorScheme.onErrorContainer,
                          side: BorderSide(color: colorScheme.onErrorContainer),
                          minimumSize: const Size(48, 48),
                        ),
                      ),
                    ),
                  Semantics(
                    hint: strings.retryHint,
                    child: FilledButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: Text(retryLabel ?? strings.retryLabel),
                      style: FilledButton.styleFrom(
                        backgroundColor: colorScheme.onErrorContainer,
                        foregroundColor: colorScheme.errorContainer,
                        minimumSize: const Size(48, 48),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
