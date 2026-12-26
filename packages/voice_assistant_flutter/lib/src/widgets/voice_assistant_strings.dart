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
        retryHint = 'Record voice command again';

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
        retryHint = 'Sesli komutu yeniden kaydet';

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
