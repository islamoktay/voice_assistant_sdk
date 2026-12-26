import 'package:flutter/material.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'voice_assistant_strings.dart';

/// Amber-highlighted disambiguation widget displaying top entity candidates as
/// quick-pick chips.
///
/// Typically shown when the voice pipeline emits [VoiceLowConfidence].
class LowConfidenceQuickPickChips extends StatelessWidget {
  /// Creates a low-confidence quick-pick chips widget.
  const LowConfidenceQuickPickChips({
    required this.field,
    required this.candidates,
    required this.onSelected,
    this.maxCandidates = 3,
    this.fieldLabel,
    this.prompt,
    this.rawTranscript,
    this.showConfidence = true,
    this.selectedId,
    this.strings = const VoiceAssistantStrings.english(),
    super.key,
  }) : assert(maxCandidates > 0, 'maxCandidates must be positive');

  /// Creates a [LowConfidenceQuickPickChips] directly from a
  /// [VoiceLowConfidence] event.
  factory LowConfidenceQuickPickChips.fromEvent({
    required VoiceLowConfidence event,
    required ValueChanged<EntityCandidate> onSelected,
    int maxCandidates = 3,
    String? fieldLabel,
    String? prompt,
    bool showConfidence = true,
    String? selectedId,
    VoiceAssistantStrings strings = const VoiceAssistantStrings.english(),
    Key? key,
  }) {
    return LowConfidenceQuickPickChips(
      key: key,
      field: event.field,
      candidates: event.candidates,
      onSelected: onSelected,
      maxCandidates: maxCandidates,
      fieldLabel: fieldLabel,
      prompt: prompt,
      rawTranscript: event.rawTranscript,
      showConfidence: showConfidence,
      selectedId: selectedId,
      strings: strings,
    );
  }

  /// Argument field key requiring user disambiguation.
  final String field;

  /// Ranked entity candidates (at most [maxCandidates] are displayed).
  final List<EntityCandidate> candidates;

  /// Callback invoked when the user taps a candidate chip.
  final ValueChanged<EntityCandidate> onSelected;

  /// Maximum number of candidate chips displayed (defaults to 3).
  final int maxCandidates;

  /// Optional human-readable label overriding [field].
  final String? fieldLabel;

  /// Optional override instruction shown above the candidate chips.
  final String? prompt;

  /// Optional raw STT transcript for context.
  final String? rawTranscript;

  /// Whether to append the rounded confidence percentage to each chip label.
  final bool showConfidence;

  /// Optional catalog identifier of a currently highlighted candidate.
  final String? selectedId;

  /// Localized copy and accessibility hints for this widget.
  final VoiceAssistantStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final amberBackground =
        isDark ? const Color(0xFF3E2A00) : const Color(0xFFFFF4E5);
    final amberBorder =
        isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706);
    final amberForeground =
        isDark ? const Color(0xFFFFE0B2) : const Color(0xFF663C00);
    final chipBackground =
        isDark ? const Color(0xFF4D3500) : const Color(0xFFFFE8C2);

    final displayField = fieldLabel ?? field;
    final resolvedPrompt = prompt ?? strings.quickPickPrompt;
    final visibleCandidates =
        candidates.take(maxCandidates).toList(growable: false);

    return Semantics(
      container: true,
      liveRegion: true,
      label:
          '${strings.disambiguationSemanticPrefix} $displayField. $resolvedPrompt',
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: amberBackground,
          border: Border.all(color: amberBorder, width: 1.5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.help_outline_rounded,
                  color: amberBorder,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      displayField,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: amberForeground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              resolvedPrompt,
              style: theme.textTheme.bodySmall?.copyWith(
                color: amberForeground,
              ),
            ),
            if (rawTranscript != null &&
                rawTranscript!.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                '"${rawTranscript!}"',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: amberForeground,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (visibleCandidates.isEmpty)
              Text(
                strings.quickPickEmpty,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: amberForeground,
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final candidate in visibleCandidates)
                    _buildChip(
                      context: context,
                      candidate: candidate,
                      amberBorder: amberBorder,
                      amberForeground: amberForeground,
                      chipBackground: chipBackground,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildChip({
    required BuildContext context,
    required EntityCandidate candidate,
    required Color amberBorder,
    required Color amberForeground,
    required Color chipBackground,
  }) {
    final percent = (candidate.confidence.clamp(0.0, 1.0) * 100).round();
    final isSelected = selectedId != null && selectedId == candidate.id;
    final labelText = showConfidence
        ? '${candidate.displayLabel} ($percent%)'
        : candidate.displayLabel;
    final semanticLabel = showConfidence
        ? strings.formatConfidenceSemantic(candidate.displayLabel, percent)
        : candidate.displayLabel;

    return Semantics(
      button: true,
      selected: isSelected,
      label: semanticLabel,
      hint: strings.quickPickTapHint,
      onTap: () => onSelected(candidate),
      child: ExcludeSemantics(
        child: ActionChip(
          key: ValueKey<String>('quick_pick_chip_${candidate.id}'),
          label: Text(
            labelText,
            style: TextStyle(
              color: amberForeground,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
          avatar: isSelected
              ? Icon(Icons.check, size: 18, color: amberForeground)
              : null,
          backgroundColor: chipBackground,
          side: BorderSide(
            color: amberBorder,
            width: isSelected ? 2 : 1,
          ),
          materialTapTargetSize: MaterialTapTargetSize.padded,
          onPressed: () => onSelected(candidate),
        ),
      ),
    );
  }
}
