import 'package:flutter/foundation.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

/// Immutable UI copy, validation errors, and accessibility hints used across
/// `voice_assistant_flutter` widgets.
///
/// Use [VoiceAssistantStrings.english] (default) or
/// [VoiceAssistantStrings.turkish], or supply a custom instance for other
/// locales.
@immutable
class VoiceAssistantStrings {
  /// Creates a custom [VoiceAssistantStrings] bundle.
  const VoiceAssistantStrings({
    required this.pttSemanticLabel,
    required this.pttHintListening,
    required this.pttHintProcessing,
    required this.pttHintReady,
    required this.pttHintUnavailable,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.warningTitle,
    required this.noEditableParameters,
    required this.doubleCheckValue,
    required this.needsReviewHint,
    required this.invalidIntegerError,
    required this.invalidNumberError,
    required this.invalidJsonError,
    required this.discardDraftHint,
    required this.commitActionHint,
    required this.quickPickPrompt,
    required this.quickPickEmpty,
    required this.quickPickTapHint,
    required this.retryLabel,
    required this.quickEditLabel,
    required this.emptyTranscriptPlaceholder,
    required this.rejectedOutOfDomain,
    required this.rejectedAmbiguous,
    required this.rejectedUnrecognized,
    required this.rejectedAudioInterrupted,
    required this.rejectedUtteranceTooShort,
    this.rejectedPermissionDenied = 'Microphone permission is required',
    required this.rejectedFallback,
    required this.quickEditHint,
    required this.retryHint,
    this.draftSemanticLabelPrefix = 'Voice action draft confirmation for',
    this.predictedActionSemanticPrefix = 'Predicted action',
    this.transcriptSemanticPrefix = 'Transcript',
    this.invalidJsonListError = 'Enter a valid JSON array',
    this.invalidJsonObjectError = 'Enter a valid JSON object',
    this.disambiguationSemanticPrefix = 'Disambiguation needed for',
    this.confidenceSemanticFormat = '{label}, {percent} percent confidence',
  });

  /// Default English copy.
  const VoiceAssistantStrings.english()
      : pttSemanticLabel = 'Hold to speak',
        pttHintListening = 'Listening',
        pttHintProcessing = 'Processing',
        pttHintReady = 'Press and hold to talk',
        pttHintUnavailable = 'Unavailable',
        confirmLabel = 'Confirm',
        cancelLabel = 'Cancel',
        warningTitle = 'Please review',
        noEditableParameters = 'No editable parameters',
        doubleCheckValue = 'Please double-check this value',
        needsReviewHint = 'Needs review',
        invalidIntegerError = 'Enter a valid whole number',
        invalidNumberError = 'Enter a valid number',
        invalidJsonError = 'Enter valid JSON',
        discardDraftHint = 'Discard this draft action',
        commitActionHint = 'Commit the reviewed action',
        quickPickPrompt = 'Select the intended match',
        quickPickEmpty = 'No suggestions available',
        quickPickTapHint = 'Double tap to select',
        retryLabel = 'Retry',
        quickEditLabel = 'Quick Edit',
        emptyTranscriptPlaceholder = 'No speech recognized',
        rejectedOutOfDomain = 'Command not available on this view',
        rejectedAmbiguous = 'Command was ambiguous',
        rejectedUnrecognized = 'Could not understand speech',
        rejectedAudioInterrupted = 'Recording was interrupted',
        rejectedUtteranceTooShort = 'Recording was too short',
        rejectedPermissionDenied = 'Microphone permission is required',
        rejectedFallback = 'Voice command not recognized',
        quickEditHint = 'Edit this command manually',
        retryHint = 'Record voice command again',
        draftSemanticLabelPrefix = 'Voice action draft confirmation for',
        predictedActionSemanticPrefix = 'Predicted action',
        transcriptSemanticPrefix = 'Transcript',
        invalidJsonListError = 'Enter a valid JSON array',
        invalidJsonObjectError = 'Enter a valid JSON object',
        disambiguationSemanticPrefix = 'Disambiguation needed for',
        confidenceSemanticFormat = '{label}, {percent} percent confidence';

  /// Built-in Turkish copy.
  const VoiceAssistantStrings.turkish()
      : pttSemanticLabel = 'Konuşmak için basılı tutun',
        pttHintListening = 'Dinleniyor',
        pttHintProcessing = 'İşleniyor',
        pttHintReady = 'Konuşmak için basıp tutun',
        pttHintUnavailable = 'Kullanılamıyor',
        confirmLabel = 'Onayla',
        cancelLabel = 'İptal',
        warningTitle = 'Lütfen kontrol edin',
        noEditableParameters = 'Düzenlenebilir parametre yok',
        doubleCheckValue = 'Lütfen bu değeri tekrar kontrol edin',
        needsReviewHint = 'Kontrol gerekli',
        invalidIntegerError = 'Geçerli bir tam sayı girin',
        invalidNumberError = 'Geçerli bir sayı girin',
        invalidJsonError = 'Geçerli JSON girin',
        discardDraftHint = 'Bu taslağı iptal et',
        commitActionHint = 'İncelenen işlemi onayla',
        quickPickPrompt = 'Doğru eşleşmeyi seçin',
        quickPickEmpty = 'Öneri bulunamadı',
        quickPickTapHint = 'Seçmek için çift dokunun',
        retryLabel = 'Tekrar Dene',
        quickEditLabel = 'Hızlı Düzenle',
        emptyTranscriptPlaceholder = 'Konuşma algılanamadı',
        rejectedOutOfDomain = 'Bu komut mevcut ekranda kullanılamıyor',
        rejectedAmbiguous = 'Komut belirsizdi',
        rejectedUnrecognized = 'Konuşma anlaşılamadı',
        rejectedAudioInterrupted = 'Kayıt kesintiye uğradı',
        rejectedUtteranceTooShort = 'Kayıt çok kısaydı',
        rejectedPermissionDenied = 'Mikrofon izni gerekli',
        rejectedFallback = 'Sesli komut algılanamadı',
        quickEditHint = 'Komutu elle düzenle',
        retryHint = 'Sesli komutu yeniden kaydet',
        draftSemanticLabelPrefix = 'Sesli işlem taslağı onayı:',
        predictedActionSemanticPrefix = 'Öngörülen işlem',
        transcriptSemanticPrefix = 'Metin',
        invalidJsonListError = 'Geçerli bir JSON dizisi girin',
        invalidJsonObjectError = 'Geçerli bir JSON nesnesi girin',
        disambiguationSemanticPrefix = 'Seçim gerekli:',
        confidenceSemanticFormat = '{label}, yüzde {percent} güven';

  /// Default semantic label for `PushToTalkButton`.
  final String pttSemanticLabel;

  /// Semantic hint when listening.
  final String pttHintListening;

  /// Semantic hint when processing.
  final String pttHintProcessing;

  /// Semantic hint when ready.
  final String pttHintReady;

  /// Semantic hint when unavailable.
  final String pttHintUnavailable;

  /// Confirm button label on `GlanceAndTapDraftSheet`.
  final String confirmLabel;

  /// Cancel button label on `GlanceAndTapDraftSheet`.
  final String cancelLabel;

  /// Warning banner heading on `GlanceAndTapDraftSheet`.
  final String warningTitle;

  /// Placeholder when draft has zero parameters.
  final String noEditableParameters;

  /// Helper text shown under warning-highlighted draft fields.
  final String doubleCheckValue;

  /// Semantic hint for warning-highlighted fields.
  final String needsReviewHint;

  /// Validation error for invalid integer input.
  final String invalidIntegerError;

  /// Validation error for invalid decimal number input.
  final String invalidNumberError;

  /// Validation error for invalid JSON object/array input.
  final String invalidJsonError;

  /// Semantic hint on the cancel button.
  final String discardDraftHint;

  /// Semantic hint on the confirm button.
  final String commitActionHint;

  /// Prompt above `LowConfidenceQuickPickChips`.
  final String quickPickPrompt;

  /// Placeholder when quick-pick candidates list is empty.
  final String quickPickEmpty;

  /// Semantic hint on each quick-pick chip.
  final String quickPickTapHint;

  /// Retry button label on `VoiceRejectedRetryBar`.
  final String retryLabel;

  /// Quick-edit button label on `VoiceRejectedRetryBar`.
  final String quickEditLabel;

  /// Placeholder text when transcript is empty.
  final String emptyTranscriptPlaceholder;

  /// Default heading for [VoiceRejectionReason.outOfDomain].
  final String rejectedOutOfDomain;

  /// Default heading for [VoiceRejectionReason.ambiguous].
  final String rejectedAmbiguous;

  /// Default heading for [VoiceRejectionReason.unrecognized].
  final String rejectedUnrecognized;

  /// Default heading for [VoiceRejectionReason.audioInterrupted].
  final String rejectedAudioInterrupted;

  /// Default heading for [VoiceRejectionReason.utteranceTooShort].
  final String rejectedUtteranceTooShort;

  /// Default heading for [VoiceRejectionReason.permissionDenied].
  final String rejectedPermissionDenied;

  /// Default heading when rejection reason is `null`.
  final String rejectedFallback;

  /// Semantic hint for quick-edit button.
  final String quickEditHint;

  /// Semantic hint for retry button.
  final String retryHint;

  /// Semantic label prefix for `GlanceAndTapDraftSheet`.
  final String draftSemanticLabelPrefix;

  /// Semantic label prefix for the draft sheet heading.
  final String predictedActionSemanticPrefix;

  /// Semantic label prefix for the transcript snippet.
  final String transcriptSemanticPrefix;

  /// Validation error when a list field does not decode to a JSON array.
  final String invalidJsonListError;

  /// Validation error when a map field does not decode to a JSON object.
  final String invalidJsonObjectError;

  /// Semantic label prefix for `LowConfidenceQuickPickChips`.
  final String disambiguationSemanticPrefix;

  /// Semantic label template for confidence chips (`{label}`, `{percent}`).
  final String confidenceSemanticFormat;

  /// Formats the semantic label for a quick-pick confidence chip.
  String formatConfidenceSemantic(String label, int percent) =>
      confidenceSemanticFormat
          .replaceAll('{label}', label)
          .replaceAll('{percent}', '$percent');

  /// Returns a copy of this bundle with selected fields overridden.
  VoiceAssistantStrings copyWith({
    String? pttSemanticLabel,
    String? pttHintListening,
    String? pttHintProcessing,
    String? pttHintReady,
    String? pttHintUnavailable,
    String? confirmLabel,
    String? cancelLabel,
    String? warningTitle,
    String? noEditableParameters,
    String? doubleCheckValue,
    String? needsReviewHint,
    String? invalidIntegerError,
    String? invalidNumberError,
    String? invalidJsonError,
    String? discardDraftHint,
    String? commitActionHint,
    String? quickPickPrompt,
    String? quickPickEmpty,
    String? quickPickTapHint,
    String? retryLabel,
    String? quickEditLabel,
    String? emptyTranscriptPlaceholder,
    String? rejectedOutOfDomain,
    String? rejectedAmbiguous,
    String? rejectedUnrecognized,
    String? rejectedAudioInterrupted,
    String? rejectedUtteranceTooShort,
    String? rejectedPermissionDenied,
    String? rejectedFallback,
    String? quickEditHint,
    String? retryHint,
    String? draftSemanticLabelPrefix,
    String? predictedActionSemanticPrefix,
    String? transcriptSemanticPrefix,
    String? invalidJsonListError,
    String? invalidJsonObjectError,
    String? disambiguationSemanticPrefix,
    String? confidenceSemanticFormat,
  }) =>
      VoiceAssistantStrings(
        pttSemanticLabel: pttSemanticLabel ?? this.pttSemanticLabel,
        pttHintListening: pttHintListening ?? this.pttHintListening,
        pttHintProcessing: pttHintProcessing ?? this.pttHintProcessing,
        pttHintReady: pttHintReady ?? this.pttHintReady,
        pttHintUnavailable: pttHintUnavailable ?? this.pttHintUnavailable,
        confirmLabel: confirmLabel ?? this.confirmLabel,
        cancelLabel: cancelLabel ?? this.cancelLabel,
        warningTitle: warningTitle ?? this.warningTitle,
        noEditableParameters: noEditableParameters ?? this.noEditableParameters,
        doubleCheckValue: doubleCheckValue ?? this.doubleCheckValue,
        needsReviewHint: needsReviewHint ?? this.needsReviewHint,
        invalidIntegerError: invalidIntegerError ?? this.invalidIntegerError,
        invalidNumberError: invalidNumberError ?? this.invalidNumberError,
        invalidJsonError: invalidJsonError ?? this.invalidJsonError,
        discardDraftHint: discardDraftHint ?? this.discardDraftHint,
        commitActionHint: commitActionHint ?? this.commitActionHint,
        quickPickPrompt: quickPickPrompt ?? this.quickPickPrompt,
        quickPickEmpty: quickPickEmpty ?? this.quickPickEmpty,
        quickPickTapHint: quickPickTapHint ?? this.quickPickTapHint,
        retryLabel: retryLabel ?? this.retryLabel,
        quickEditLabel: quickEditLabel ?? this.quickEditLabel,
        emptyTranscriptPlaceholder:
            emptyTranscriptPlaceholder ?? this.emptyTranscriptPlaceholder,
        rejectedOutOfDomain: rejectedOutOfDomain ?? this.rejectedOutOfDomain,
        rejectedAmbiguous: rejectedAmbiguous ?? this.rejectedAmbiguous,
        rejectedUnrecognized: rejectedUnrecognized ?? this.rejectedUnrecognized,
        rejectedAudioInterrupted:
            rejectedAudioInterrupted ?? this.rejectedAudioInterrupted,
        rejectedUtteranceTooShort:
            rejectedUtteranceTooShort ?? this.rejectedUtteranceTooShort,
        rejectedPermissionDenied:
            rejectedPermissionDenied ?? this.rejectedPermissionDenied,
        rejectedFallback: rejectedFallback ?? this.rejectedFallback,
        quickEditHint: quickEditHint ?? this.quickEditHint,
        retryHint: retryHint ?? this.retryHint,
        draftSemanticLabelPrefix:
            draftSemanticLabelPrefix ?? this.draftSemanticLabelPrefix,
        predictedActionSemanticPrefix:
            predictedActionSemanticPrefix ?? this.predictedActionSemanticPrefix,
        transcriptSemanticPrefix:
            transcriptSemanticPrefix ?? this.transcriptSemanticPrefix,
        invalidJsonListError: invalidJsonListError ?? this.invalidJsonListError,
        invalidJsonObjectError:
            invalidJsonObjectError ?? this.invalidJsonObjectError,
        disambiguationSemanticPrefix:
            disambiguationSemanticPrefix ?? this.disambiguationSemanticPrefix,
        confidenceSemanticFormat:
            confidenceSemanticFormat ?? this.confidenceSemanticFormat,
      );

  /// Resolves the localized default heading for [reason].
  String rejectionHeading(VoiceRejectionReason? reason) => switch (reason) {
        VoiceRejectionReason.outOfDomain => rejectedOutOfDomain,
        VoiceRejectionReason.ambiguous => rejectedAmbiguous,
        VoiceRejectionReason.unrecognized => rejectedUnrecognized,
        VoiceRejectionReason.audioInterrupted => rejectedAudioInterrupted,
        VoiceRejectionReason.utteranceTooShort => rejectedUtteranceTooShort,
        VoiceRejectionReason.permissionDenied => rejectedPermissionDenied,
        null => rejectedFallback,
      };
}
