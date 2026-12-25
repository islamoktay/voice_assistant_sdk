import 'dart:async';
import 'dart:typed_data';

import 'config/voice_runtime_config.dart';
import 'contracts/action_registry.dart';
import 'contracts/audio_input_adapter.dart';
import 'contracts/entity_resolver.dart';
import 'contracts/model_provider.dart';
import 'contracts/pii_redactor.dart';
import 'contracts/telemetry_store.dart';
import 'events/voice_event.dart';

/// Headless orchestrator for the offline-first voice assistant pipeline.
///
/// Native STT (`sherpa_onnx` / `whisper.cpp`) and LLM (`llama.cpp`) FFI
/// drivers will be wired into this class following Phase 1 hardware gating.
class VoiceAssistantSdk {
  /// Creates a configured [VoiceAssistantSdk] instance.
  VoiceAssistantSdk({
    required this.modelProvider,
    required this.actionRegistry,
    this.entityResolver,
    this.piiRedactor = const NoOpPiiRedactor(),
    this.telemetryStore = const NoOpTelemetryStore(),
    this.audioInputAdapter,
    this.config = const VoiceRuntimeConfig(),
  });

  /// Resolves local filesystem paths for STT, LLM, VAD, and optional LoRA weights.
  final ModelProvider modelProvider;

  /// Registry providing screen-scoped and global action schemas.
  final ActionRegistry actionRegistry;

  /// Optional entity resolver for catalog normalization (e.g., SKU matching).
  final EntityResolver? entityResolver;

  /// Redactor invoked before persisting transcripts to [telemetryStore].
  final PiiRedactor piiRedactor;

  /// Encrypted offline store for user correction deltas.
  final TelemetryStore telemetryStore;

  /// Optional managed microphone capture adapter used by [startPtt]/[stopPtt].
  final AudioInputAdapter? audioInputAdapter;

  /// Runtime performance and guardrail configuration.
  final VoiceRuntimeConfig config;

  final StreamController<VoiceEvent> _eventController =
      StreamController<VoiceEvent>.broadcast();

  VoiceSessionState _state = VoiceSessionState.uninitialized;
  ScreenContext? _activeContext;
  ModelBundlePaths? _resolvedModels;

  /// Broadcast stream of lifecycle, draft, low-confidence, and rejection events.
  Stream<VoiceEvent> get events => _eventController.stream;

  /// Current session lifecycle state.
  VoiceSessionState get state => _state;

  /// Currently active screen context, if set via [setActiveContext].
  ScreenContext? get activeContext => _activeContext;

  /// Resolved model bundle paths available after [initialize].
  ModelBundlePaths? get resolvedModels => _resolvedModels;

  /// Resolves local model paths and prepares the background inference runtime.
  Future<void> initialize() async {
    _ensureNotDisposed();
    if (_state == VoiceSessionState.ready) {
      return;
    }

    try {
      _resolvedModels = await modelProvider.resolvePaths();
      // TODO(phase-1): Spawn background Dart Isolate, load stock STT runtime
      // (whisper.cpp vs sherpa_onnx per Exynos 1380 benchmark), and configure
      // lazy mmap handle for llama.cpp with ARM big.LITTLE thread pinning.
      _setState(VoiceSessionState.ready);
    } catch (error) {
      _setState(VoiceSessionState.error);
      rethrow;
    }
  }

  /// Updates the active screen context used to scope SIP and GBNF grammars.
  void setActiveContext(ScreenContext context) {
    _ensureNotDisposed();
    _activeContext = context;
    // TODO(phase-2): Compile Schema-in-Prompt + compact whitespace-free GBNF
    // for actionRegistry.actionsForScreen(context.screenId).
  }

  /// Begins push-to-talk capture using [audioInputAdapter] when configured.
  Future<void> startPtt() async {
    _ensureReady();
    _setState(VoiceSessionState.listening);
    // TODO(phase-3): Trigger asynchronous madvise(MADV_WILLNEED) pre-warming
    // and enforce config.maxUtteranceDuration auto-stop guardrail.
    await audioInputAdapter?.startCapture();
  }

  /// Ends push-to-talk capture and submits recorded audio into the pipeline.
  Future<void> stopPtt() async {
    _ensureNotDisposed();
    if (_state != VoiceSessionState.listening) {
      return;
    }

    final adapter = audioInputAdapter;
    if (adapter == null) {
      _setState(VoiceSessionState.ready);
      return;
    }

    final samples = await adapter.stopCapture();
    await feedPcm(samples);
  }

  /// Processes a raw mono 16-bit PCM buffer directly without managed mic capture.
  Future<void> feedPcm(
    Int16List samples, {
    int sampleRateHz = 16000,
  }) async {
    _ensureNotDisposed();
    if (_state == VoiceSessionState.uninitialized) {
      throw StateError('Call initialize() before calling feedPcm().');
    }
    if (sampleRateHz <= 0) {
      throw ArgumentError.value(sampleRateHz, 'sampleRateHz', 'Must be > 0');
    }

    final durationMs = (samples.length * 1000) ~/ sampleRateHz;
    if (Duration(milliseconds: durationMs) < config.minUtteranceDuration) {
      _setState(VoiceSessionState.ready);
      _emit(
        VoiceRejected(
          reason: VoiceRejectionReason.utteranceTooShort,
          rawTranscript: '',
          message: 'Utterance duration (${durationMs}ms) is below '
              '${config.minUtteranceDuration.inMilliseconds}ms threshold.',
        ),
      );
      return;
    }

    _setState(VoiceSessionState.processing);
    // TODO(phase-1): Run Silero VAD + STT transcription, Tier-1 regex/fuzzy
    // fast path, and Stage-3 llama.cpp constrained decode (with
    // config.disableThinkingMode enforced), followed by entityResolver lookup.
    _setState(VoiceSessionState.ready);
    _emit(
      const VoiceRejected(
        reason: VoiceRejectionReason.unrecognized,
        rawTranscript: '',
        message:
            'Native STT/LLM inference engines are not wired yet (Phase 1).',
      ),
    );
  }

  /// Releases audio resources and closes the event stream permanently.
  Future<void> dispose() async {
    if (_state == VoiceSessionState.disposed) {
      return;
    }
    await audioInputAdapter?.dispose();
    _setState(VoiceSessionState.disposed);
    await _eventController.close();
  }

  void _setState(VoiceSessionState next) {
    if (_state == next) {
      return;
    }
    _state = next;
    _emit(VoiceStateChanged(state: next));
  }

  void _emit(VoiceEvent event) {
    if (!_eventController.isClosed) {
      _eventController.add(event);
    }
  }

  void _ensureNotDisposed() {
    if (_state == VoiceSessionState.disposed) {
      throw StateError('VoiceAssistantSdk has been disposed.');
    }
  }

  void _ensureReady() {
    _ensureNotDisposed();
    if (_state != VoiceSessionState.ready) {
      throw StateError(
        'VoiceAssistantSdk must be in ready state (current: $_state).',
      );
    }
  }
}
