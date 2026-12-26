import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'voice_assistant_strings.dart';

/// Optional builder allowing hosts to supply a custom editor widget for a
/// specific draft argument key.
///
/// Return `null` to fall back to the default editor for [fieldKey]. Call
/// [onChanged] with the updated argument value so [GlanceAndTapDraftSheet.onConfirm]
/// emits the latest value.
typedef DraftFieldBuilder = Widget? Function(
  BuildContext context,
  String fieldKey,
  Object? value,
  ValueChanged<Object?> onChanged,
);

/// Human-in-the-loop confirmation sheet for a [VoiceActionDraft].
///
/// Displays the predicted [VoiceActionDraft.tool], editable key-value fields
/// for [VoiceActionDraft.args], optional warning banners and highlighted
/// warning fields, and explicit **Confirm** / **Cancel** buttons. This widget
/// never auto-commits mutations.
class GlanceAndTapDraftSheet extends StatefulWidget {
  /// Creates a Glance-and-Tap draft confirmation sheet.
  const GlanceAndTapDraftSheet({
    required this.draft,
    required this.onConfirm,
    required this.onCancel,
    this.title,
    this.confirmLabel,
    this.cancelLabel,
    this.warningTitle,
    this.fieldLabels = const <String, String>{},
    this.warningFields = const <String>{},
    this.readOnlyFields = const <String>{},
    this.fieldBuilder,
    this.strings = const VoiceAssistantStrings.english(),
    super.key,
  });

  /// Draft action emitted by the voice pipeline.
  final VoiceActionDraft draft;

  /// Invoked only when the user explicitly taps the confirm button, passing a
  /// new map containing the edited argument values.
  final ValueChanged<Map<String, Object?>> onConfirm;

  /// Invoked when the user cancels or dismisses the draft.
  final VoidCallback onCancel;

  /// Optional custom header title. Defaults to [VoiceActionDraft.tool].
  final String? title;

  /// Optional override label for the primary confirmation button.
  final String? confirmLabel;

  /// Optional override label for the secondary cancel button.
  final String? cancelLabel;

  /// Optional override heading displayed above [VoiceActionDraft.warnings].
  final String? warningTitle;

  /// Localized copy and validation messages for this sheet.
  final VoiceAssistantStrings strings;

  /// Optional map from argument key to human-readable field label.
  final Map<String, String> fieldLabels;

  /// Optional set of argument keys highlighted with warning styling (for
  /// example, an unusually high quantity).
  final Set<String> warningFields;

  /// Optional set of argument keys rendered as non-editable.
  final Set<String> readOnlyFields;

  /// Optional builder for overriding the editor widget of individual fields.
  ///
  /// Returning `null` falls back to the default editor for that key.
  final DraftFieldBuilder? fieldBuilder;

  @override
  State<GlanceAndTapDraftSheet> createState() => _GlanceAndTapDraftSheetState();
}

class _GlanceAndTapDraftSheetState extends State<GlanceAndTapDraftSheet> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  final Map<String, bool> _boolValues = <String, bool>{};
  final Map<String, Object?> _originalValues = <String, Object?>{};
  final Map<String, String> _initialSerializedValues = <String, String>{};
  final Map<String, Object?> _customValues = <String, Object?>{};
  final Set<String> _customRenderedFields = <String>{};

  @override
  void initState() {
    super.initState();
    _syncFieldsFromDraft(widget.draft);
  }

  bool _draftContentEquals(VoiceActionDraft a, VoiceActionDraft b) {
    if (identical(a, b)) {
      return true;
    }
    if (a.tool != b.tool || a.rawTranscript != b.rawTranscript) {
      return false;
    }
    return jsonEncode(a.args) == jsonEncode(b.args);
  }

  @override
  void didUpdateWidget(covariant GlanceAndTapDraftSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_draftContentEquals(oldWidget.draft, widget.draft)) {
      _disposeControllers();
      _syncFieldsFromDraft(widget.draft);
    }
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  void _disposeControllers() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _controllers.clear();
    _boolValues.clear();
    _originalValues.clear();
    _initialSerializedValues.clear();
    _customValues.clear();
    _customRenderedFields.clear();
  }

  void _syncFieldsFromDraft(VoiceActionDraft draft) {
    for (final entry in draft.args.entries) {
      final key = entry.key;
      final value = entry.value;
      _originalValues[key] = value;

      if (value is bool) {
        _boolValues[key] = value;
      } else {
        final formatted = _formatValue(value);
        _initialSerializedValues[key] = formatted;
        _controllers[key] = TextEditingController(text: formatted);
      }
    }
  }

  String _formatValue(Object? value) {
    if (value == null) {
      return '';
    }
    if (value is String) {
      return value;
    }
    if (value is num) {
      return value.toString();
    }
    return jsonEncode(value);
  }

  Object? _parseValue(String key) {
    final original = _originalValues[key];
    if (original is bool) {
      return _boolValues[key] ?? original;
    }
    final text = _controllers[key]?.text ?? '';
    final trimmed = text.trim();

    if (original is int) {
      return int.tryParse(trimmed) ?? original;
    }
    if (original is double) {
      return double.tryParse(trimmed) ?? original;
    }
    if (original == null) {
      return trimmed.isEmpty ? null : trimmed;
    }
    if (original is List<Object?> || original is Map<String, Object?>) {
      if (text == _initialSerializedValues[key]) {
        return original;
      }
      try {
        return jsonDecode(text);
      } on FormatException {
        return trimmed;
      }
    }
    return trimmed;
  }

  String? _validateField(String key, String? value) {
    final original = _originalValues[key];
    final trimmed = (value ?? '').trim();

    if (original is int) {
      if (int.tryParse(trimmed) == null) {
        return widget.strings.invalidIntegerError;
      }
    } else if (original is double) {
      if (double.tryParse(trimmed) == null) {
        return widget.strings.invalidNumberError;
      }
    } else if (original is List<Object?>) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! List<Object?>) {
          return widget.strings.invalidJsonListError;
        }
      } on FormatException {
        return widget.strings.invalidJsonError;
      }
    } else if (original is Map<String, Object?>) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map<Object?, Object?>) {
          return widget.strings.invalidJsonObjectError;
        }
      } on FormatException {
        return widget.strings.invalidJsonError;
      }
    }
    return null;
  }

  TextInputType? _keyboardTypeFor(Object? value) {
    if (value is int) {
      return const TextInputType.numberWithOptions(signed: true);
    }
    if (value is double) {
      return const TextInputType.numberWithOptions(
        signed: true,
        decimal: true,
      );
    }
    return null;
  }

  void _handleConfirm() {
    final formState = _formKey.currentState;
    if (formState != null && !formState.validate()) {
      return;
    }
    final editedArgs = <String, Object?>{};
    for (final key in widget.draft.args.keys) {
      if (_customRenderedFields.contains(key)) {
        editedArgs[key] = _customValues.containsKey(key)
            ? _customValues[key]
            : _originalValues[key];
      } else {
        editedArgs[key] = _parseValue(key);
      }
    }
    widget.onConfirm(editedArgs);
  }

  String _labelFor(String key) => widget.fieldLabels[key] ?? key;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final warningBg =
        isDark ? const Color(0xFF3E2A00) : const Color(0xFFFFF4E5);
    final warningBorder =
        isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706);
    final warningFg =
        isDark ? const Color(0xFFFFE0B2) : const Color(0xFF663C00);

    final draft = widget.draft;
    final headingText = widget.title ?? draft.tool;
    final keys = draft.args.keys.toList(growable: false);
    _customRenderedFields.clear();

    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Semantics(
      container: true,
      label: '${widget.strings.draftSemanticLabelPrefix} ${draft.tool}',
      child: Material(
        color: colorScheme.surface,
        elevation: 2,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome_outlined,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Semantics(
                          header: true,
                          label:
                              '${widget.strings.predictedActionSemanticPrefix}: $headingText',
                          child: Text(
                            headingText,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      if (widget.title != null && widget.title != draft.tool)
                        Chip(
                          label: Text(draft.tool),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  if (draft.rawTranscript.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Semantics(
                      label:
                          '${widget.strings.transcriptSemanticPrefix}: ${draft.rawTranscript}',
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '"${draft.rawTranscript}"',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (draft.warnings.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      container: true,
                      label:
                          '${widget.warningTitle ?? widget.strings.warningTitle}: '
                          '${draft.warnings.join('. ')}',
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: warningBg,
                          border: Border.all(color: warningBorder),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Icon(
                              Icons.warning_amber_rounded,
                              color: warningBorder,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    widget.warningTitle ??
                                        widget.strings.warningTitle,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: warningFg,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  for (final warning in draft.warnings)
                                    Text(
                                      '• $warning',
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: warningFg,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: keys.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(
                                widget.strings.noEditableParameters,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                for (final key in keys)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: _buildField(
                                      context: context,
                                      fieldKey: key,
                                      warningBg: warningBg,
                                      warningBorder: warningBorder,
                                      warningFg: warningFg,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Semantics(
                          hint: widget.strings.discardDraftHint,
                          child: OutlinedButton(
                            onPressed: widget.onCancel,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                            ),
                            child: Text(
                              widget.cancelLabel ?? widget.strings.cancelLabel,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Semantics(
                          hint: widget.strings.commitActionHint,
                          child: FilledButton(
                            onPressed: _handleConfirm,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                            ),
                            child: Text(
                              widget.confirmLabel ??
                                  widget.strings.confirmLabel,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildField({
    required BuildContext context,
    required String fieldKey,
    required Color warningBg,
    required Color warningBorder,
    required Color warningFg,
  }) {
    final theme = Theme.of(context);
    final label = _labelFor(fieldKey);
    final original = _originalValues[fieldKey];
    final currentValue = _customValues.containsKey(fieldKey)
        ? _customValues[fieldKey]
        : original;
    final customWidget = widget.fieldBuilder?.call(
      context,
      fieldKey,
      currentValue,
      (updated) {
        setState(() {
          _customValues[fieldKey] = updated;
        });
      },
    );
    if (customWidget != null) {
      _customRenderedFields.add(fieldKey);
      return customWidget;
    }

    final isWarning = widget.warningFields.contains(fieldKey);
    final isReadOnly = widget.readOnlyFields.contains(fieldKey);

    if (original is bool) {
      final value = _boolValues[fieldKey] ?? original;
      return Semantics(
        hint: isWarning ? widget.strings.needsReviewHint : null,
        child: Container(
          decoration: isWarning
              ? BoxDecoration(
                  color: warningBg,
                  border: Border.all(color: warningBorder),
                  borderRadius: BorderRadius.circular(8),
                )
              : null,
          child: SwitchListTile(
            key: ValueKey<String>('draft_field_$fieldKey'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            title: Text(
              label,
              style: isWarning ? TextStyle(color: warningFg) : null,
            ),
            secondary: isWarning
                ? Icon(Icons.warning_amber_rounded, color: warningBorder)
                : null,
            value: value,
            onChanged: isReadOnly
                ? null
                : (updated) {
                    setState(() {
                      _boolValues[fieldKey] = updated;
                    });
                  },
          ),
        ),
      );
    }

    final controller = _controllers[fieldKey];
    final borderSide = BorderSide(
      color: isWarning ? warningBorder : theme.colorScheme.outline,
      width: isWarning ? 1.5 : 1.0,
    );

    return Semantics(
      hint: isWarning ? widget.strings.needsReviewHint : null,
      child: TextFormField(
        key: ValueKey<String>('draft_field_$fieldKey'),
        controller: controller,
        readOnly: isReadOnly,
        keyboardType: _keyboardTypeFor(original),
        validator: (value) => _validateField(fieldKey, value),
        decoration: InputDecoration(
          labelText: label,
          filled: isWarning,
          fillColor: isWarning ? warningBg : null,
          suffixIcon: isWarning
              ? Icon(
                  Icons.warning_amber_rounded,
                  color: warningBorder,
                  semanticLabel: widget.strings.needsReviewHint,
                )
              : null,
          helperText: isWarning ? widget.strings.doubleCheckValue : null,
          helperStyle: isWarning ? TextStyle(color: warningFg) : null,
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: borderSide,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(
              color: isWarning ? warningBorder : theme.colorScheme.primary,
              width: 2,
            ),
          ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }
}
