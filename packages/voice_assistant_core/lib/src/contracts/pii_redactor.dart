/// Redacts personally identifiable information from transcripts before logging.
abstract interface class PiiRedactor {
  /// Returns a redacted copy of [transcript] safe for encrypted delta storage.
  String redact(String transcript);
}

/// Default pass-through [PiiRedactor] for hosts that supply custom redaction
/// later or operate on non-sensitive test data.
class NoOpPiiRedactor implements PiiRedactor {
  /// Creates a no-op PII redactor.
  const NoOpPiiRedactor();

  @override
  String redact(String transcript) => transcript;
}
