/// Opt-in mixin/interface implemented by [VadEngine], [SttEngine], or
/// [LlmEngine] instances that support cooperative cancellation of an active
/// in-flight inference call.
///
/// Kept as a separate interface so existing engine implementations remain
/// source-compatible without mandatory overrides.
abstract interface class CancellableEngine {
  /// Signals cooperative cancellation for any currently executing operation.
  ///
  /// Implementations should be safe to invoke repeatedly and when idle.
  void cancelActiveOperation();
}
