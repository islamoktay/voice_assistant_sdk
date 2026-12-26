import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'audio/pcm_resampler.dart';
import 'config/voice_runtime_config.dart';
import 'contracts/action_registry.dart';
import 'contracts/audio_input_adapter.dart';
import 'contracts/entity_resolver.dart';
import 'contracts/model_provider.dart';
import 'contracts/pii_redactor.dart';
import 'contracts/telemetry_store.dart';
import 'engines/cancellable_engine.dart';
import 'engines/llm_engine.dart';
import 'engines/prompt_template_formatter.dart';
import 'engines/stt_engine.dart';
import 'engines/vad_engine.dart';
import 'events/voice_event.dart';
import 'grammar/schema_gbnf_compiler.dart';
import 'logging/voice_logger.dart';
import 'normalizers/fuzzy_catalog_entity_resolver.dart';
import 'routing/tier1_intent_router.dart';
import 'updates/rollback_watchdog.dart';

/// Outcome returned by a host [ActionValidator] before emitting a draft.
@immutable
sealed class ActionValidationResult {
  /// Creates an [ActionValidationResult].
  const ActionValidationResult();

  /// Permits the draft, optionally attaching non-fatal [warnings].
  const factory ActionValidationResult.allow({List<String> warnings}) =
      ActionValidationAllowed;

  /// Rejects the draft with [reason] and an optional diagnostic [message].
  const factory ActionValidationResult.reject({
    VoiceRejectionReason reason,
    String? message,
  }) = ActionValidationRejected;
}

/// Validation outcome permitting a draft, optionally with [warnings].
@immutable
final class ActionValidationAllowed extends ActionValidationResult {
  /// Creates an [ActionValidationAllowed] result.
  const ActionValidationAllowed({this.warnings = const <String>[]});

  /// Non-fatal warnings surfaced on the emitted [VoiceActionDraft].
  final List<String> warnings;
}

/// Validation outcome rejecting a draft prior to emission.
@immutable
final class ActionValidationRejected extends ActionValidationResult {
  /// Creates an [ActionValidationRejected] result.
  const ActionValidationRejected({
    this.reason = VoiceRejectionReason.outOfDomain,
    this.message,
  });

  /// Categorized rejection reason emitted in [VoiceRejected].
  final VoiceRejectionReason reason;

  /// Optional diagnostic detail emitted in [VoiceRejected].
  final String? message;
}

/// Host callback invoked before emitting [VoiceActionDraft] to enforce
/// domain-specific rules without coupling domain logic into the SDK.
typedef ActionValidator = FutureOr<ActionValidationResult> Function({
  required String tool,
  required Map<String, Object?> args,
  required String rawTranscript,
  ScreenContext? context,
});

/// Validates local model artifacts before loading native inference runtimes.
typedef ModelFileValidator = FutureOr<void> Function(ModelBundlePaths paths);

/// Headless orchestrator for the offline-first 3-stage voice pipeline:
/// 1. Optional VAD silence trimming + offline STT transcription.
/// 2. Tier-1 deterministic intent routing (`Tier1IntentRouter`).
/// 3. Tier-2 constrained LLM decoding (`SchemaGbnfCompiler` +
///    `PromptTemplateFormatter` + `LlmEngine`) with strict JSON/schema
///    validation, entity resolution, and host action validation.
class VoiceAssistantSdk {
  /// Creates a configured [VoiceAssistantSdk] instance.
  VoiceAssistantSdk({
    required this.modelProvider,
    required this.actionRegistry,
    this.entityResolver,
    this.piiRedactor = const NoOpPiiRedactor(),
    this.telemetryStore = const NoOpTelemetryStore(),
    this.audioInputAdapter,
    this.config = VoiceRuntimeConfig.defaults,
    this.vadEngine,
    this.sttEngine,
    this.llmEngine,
    this.schemaGbnfCompiler = const SchemaGbnfCompiler(),
    this.promptTemplateFormatter = const PromptTemplateFormatter(),
    this.tier1IntentRouter = const Tier1IntentRouter(),
    this.actionValidator,
    this.modelFileValidator,
    this.validateModelFiles = true,
    this.rollbackWatchdog,
    this.logger,
    bool killSwitchEnabled = false,
  }) : _killSwitchEnabled = killSwitchEnabled {
    final captureEvents = audioInputAdapter?.captureEvents;
    if (captureEvents != null) {
      _audioEventsSubscription = captureEvents.listen(_handleAudioCaptureEvent);
    }
  }

  static const String _globalScreenId = '__global__';
  static final math.Random _secureRandom = math.Random.secure();
  static int _nextDeltaSequence = 0;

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

  /// Optional voice activity detection engine used to trim silence before STT.
  final VadEngine? vadEngine;

  /// Optional offline speech-to-text engine.
  final SttEngine? sttEngine;

  /// Optional offline LLM engine for Tier-2 constrained JSON tool calling.
  final LlmEngine? llmEngine;

  /// Compiler producing GBNF grammars and Schema-in-Prompt text per screen.
  final SchemaGbnfCompiler schemaGbnfCompiler;

  /// Prompt formatter enforcing Qwen3 ChatML and thinking-mode disabling.
  final PromptTemplateFormatter promptTemplateFormatter;

  /// Deterministic Tier-1 fast-path matcher evaluated before invoking [llmEngine].
  final Tier1IntentRouter tier1IntentRouter;

  /// Optional host validator invoked prior to emitting [VoiceActionDraft].
  final ActionValidator? actionValidator;

  /// Optional custom model file validator replacing the default filesystem
  /// existence and non-zero size check in [initialize].
  final ModelFileValidator? modelFileValidator;

  /// Whether [initialize] runs model file validation before loading engines.
  ///
  /// Set to `false` in unit tests using fake engines and virtual paths.
  final bool validateModelFiles;

  /// Optional watchdog monitoring load failures, rolling Voice Edit Rate, and
  /// the remote kill-switch flag. Lifecycle is owned by the caller.
  final RollbackWatchdog? rollbackWatchdog;

  /// Optional structured diagnostic logger for pipeline and lifecycle events.
  final VoiceLogger? logger;

  final StreamController<VoiceEvent> _eventController =
      StreamController<VoiceEvent>.broadcast();

  final Map<String, _CachedScreenGrammar> _grammarCache =
      <String, _CachedScreenGrammar>{};

  StreamSubscription<AudioCaptureEvent>? _audioEventsSubscription;
  Timer? _idleUnloadTimer;
  VoiceSessionState _state = VoiceSessionState.uninitialized;
  ScreenContext? _activeContext;
  ModelBundlePaths? _resolvedModels;
  bool _killSwitchEnabled;
  int _activeRequestId = 0;
  int? _currentProcessingRequestId;

  /// Broadcast stream of lifecycle, draft, low-confidence, and rejection events.
  Stream<VoiceEvent> get events => _eventController.stream;

  /// Current session lifecycle state.
  VoiceSessionState get state => _state;

  /// Currently active screen context, if set via [setActiveContext].
  ScreenContext? get activeContext => _activeContext;

  /// Resolved model bundle paths available after [initialize].
  ModelBundlePaths? get resolvedModels => _resolvedModels;

  /// Whether voice capture and inference are currently disabled by the remote
  /// kill-switch flag (either on this SDK instance or on [rollbackWatchdog]).
  bool get killSwitchEnabled =>
      _killSwitchEnabled || (rollbackWatchdog?.killSwitchEnabled ?? false);

  /// Updates the remote kill-switch flag, disabling voice mutations gracefully
  /// without throwing when active.
  ///
  /// When [rollbackWatchdog] is attached, updates its flag as well so both
  /// views stay synchronized.
  void setKillSwitch(bool enabled) {
    _killSwitchEnabled = enabled;
    rollbackWatchdog?.setKillSwitch(enabled);
  }

  /// Resolves and validates local model paths and loads configured VAD/STT
  /// engines. The LLM engine is loaded lazily on first Tier-2 inference.
  Future<void> initialize() async {
    _ensureNotDisposed();
    if (_state == VoiceSessionState.ready) {
      return;
    }

    var loadFailureRecorded = false;
    try {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.info,
        component: 'VoiceAssistantSdk',
        message: 'Initializing SDK',
        fields: <String, Object?>{
          'validateModelFiles': validateModelFiles,
          'hasVad': vadEngine != null,
          'hasStt': sttEngine != null,
          'hasLlm': llmEngine != null,
          'cpuThreads': config.cpuThreads,
          'maxContextTokens': config.maxContextTokens,
          'maxOutputTokens': config.maxOutputTokens,
        },
      );

      final resolved = await modelProvider.resolvePaths();
      if (_state == VoiceSessionState.disposed) {
        return;
      }

      if (validateModelFiles) {
        final validator = modelFileValidator ?? _defaultValidateModelFiles;
        await validator(resolved);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
      }

      _resolvedModels = resolved;

      await rollbackWatchdog?.beginLoadAttempt();
      try {
        await _loadVadAndStt(resolved);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
      } catch (error) {
        if (_state == VoiceSessionState.disposed) {
          rethrow;
        }
        loadFailureRecorded = true;
        final rollback =
            await rollbackWatchdog?.recordLoadFailure(cause: error);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
        if (rollback == null || !rollback.reverted) {
          rethrow;
        }
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'VoiceAssistantSdk',
          message: 'Retrying SDK initialization after rollback revert',
        );
        final refreshed = await modelProvider.resolvePaths();
        if (_state == VoiceSessionState.disposed) {
          return;
        }
        if (validateModelFiles) {
          final validator = modelFileValidator ?? _defaultValidateModelFiles;
          await validator(refreshed);
          if (_state == VoiceSessionState.disposed) {
            return;
          }
        }
        _resolvedModels = refreshed;
        loadFailureRecorded = false;
        await rollbackWatchdog?.beginLoadAttempt();
        await _loadVadAndStt(refreshed);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
      } finally {
        if (_state != VoiceSessionState.disposed) {
          await rollbackWatchdog?.completeLoadAttempt();
        }
      }

      await purgeExpiredTelemetry();
      if (_state == VoiceSessionState.disposed) {
        return;
      }

      _setState(VoiceSessionState.ready);
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.info,
        component: 'VoiceAssistantSdk',
        message: 'SDK ready',
      );
    } catch (error, stackTrace) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.error,
        component: 'VoiceAssistantSdk',
        message: 'SDK initialization failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (_state != VoiceSessionState.disposed) {
        if (!loadFailureRecorded) {
          await rollbackWatchdog?.recordLoadFailure(cause: error);
        }
        if (_state != VoiceSessionState.disposed) {
          _setState(VoiceSessionState.error);
        }
      }
      rethrow;
    }
  }

  Future<void> _loadVadAndStt(ModelBundlePaths resolved) async {
    final vad = vadEngine;
    final vadPath = resolved.vadModelPath;
    if (vad != null && vadPath != null) {
      await vad.load(vadPath);
      if (_state == VoiceSessionState.disposed) {
        return;
      }
    }

    final stt = sttEngine;
    if (stt != null) {
      await stt.load(resolved.sttModelPath, config: config);
    }
  }

  /// Unloads active LLM weights, re-resolves [modelProvider], re-validates
  /// local artifacts, and reloads VAD/STT engines cleanly (for example, after
  /// an [OtaModelUpdater] swap or [RollbackWatchdog] revert).
  Future<void> reloadModels() async {
    _ensureNotDisposed();
    if (_state == VoiceSessionState.listening ||
        _state == VoiceSessionState.processing) {
      throw StateError(
        'Cannot reloadModels() while SDK is $_state.',
      );
    }

    _cancelIdleUnloadTimer();
    _grammarCache.clear();

    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'VoiceAssistantSdk',
      message: 'Reloading models from ModelProvider',
    );

    final llm = llmEngine;
    if (llm != null && llm.isLoaded) {
      await llm.unload();
    }

    var loadFailureRecorded = false;
    try {
      final resolved = await modelProvider.resolvePaths();
      if (_state == VoiceSessionState.disposed) {
        return;
      }

      if (validateModelFiles) {
        final validator = modelFileValidator ?? _defaultValidateModelFiles;
        await validator(resolved);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
      }

      _resolvedModels = resolved;

      await rollbackWatchdog?.beginLoadAttempt();
      try {
        await _loadVadAndStt(resolved);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
      } catch (error) {
        if (_state == VoiceSessionState.disposed) {
          rethrow;
        }
        loadFailureRecorded = true;
        final rollback =
            await rollbackWatchdog?.recordLoadFailure(cause: error);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
        if (rollback == null || !rollback.reverted) {
          rethrow;
        }
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'VoiceAssistantSdk',
          message: 'Retrying model reload after rollback revert',
        );
        final refreshed = await modelProvider.resolvePaths();
        if (_state == VoiceSessionState.disposed) {
          return;
        }
        if (validateModelFiles) {
          final validator = modelFileValidator ?? _defaultValidateModelFiles;
          await validator(refreshed);
          if (_state == VoiceSessionState.disposed) {
            return;
          }
        }
        _resolvedModels = refreshed;
        loadFailureRecorded = false;
        await rollbackWatchdog?.beginLoadAttempt();
        await _loadVadAndStt(refreshed);
        if (_state == VoiceSessionState.disposed) {
          return;
        }
      } finally {
        if (_state != VoiceSessionState.disposed) {
          await rollbackWatchdog?.completeLoadAttempt();
        }
      }

      _setState(VoiceSessionState.ready);
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.info,
        component: 'VoiceAssistantSdk',
        message: 'Models reloaded successfully',
      );
    } catch (error, stackTrace) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.error,
        component: 'VoiceAssistantSdk',
        message: 'Model reload failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (_state != VoiceSessionState.disposed) {
        if (!loadFailureRecorded) {
          await rollbackWatchdog?.recordLoadFailure(cause: error);
        }
        if (_state != VoiceSessionState.disposed) {
          _setState(VoiceSessionState.error);
        }
      }
      rethrow;
    }
  }

  /// Runs a best-effort purge of expired telemetry deltas in [telemetryStore].
  Future<void> purgeExpiredTelemetry() async {
    try {
      await telemetryStore.purgeExpired();
    } catch (error, stackTrace) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.warning,
        component: 'VoiceAssistantSdk',
        message: 'Failed to purge expired telemetry deltas',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Updates the active screen context used to scope SIP and GBNF grammars.
  ///
  /// Any in-flight inference started under the previous screen context is
  /// marked stale, cooperatively cancelled on [CancellableEngine]s, and its
  /// output is dropped.
  void setActiveContext(ScreenContext context) {
    _ensureNotDisposed();
    _activeContext = context;
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.debug,
      component: 'VoiceAssistantSdk',
      message: 'Active screen context updated',
      fields: <String, Object?>{'screenId': context.screenId},
    );
    if (_state == VoiceSessionState.processing) {
      _activeRequestId++;
      _cancelActiveEngines();
    }
  }

  /// Aborts an active PTT listening session (for example, when the host app
  /// moves to the background) and emits [VoiceRejected] with
  /// [VoiceRejectionReason.audioInterrupted].
  Future<void> abortListening({String? message}) async {
    if (_state != VoiceSessionState.listening) {
      return;
    }
    await _abortListening(
      reason: VoiceRejectionReason.audioInterrupted,
      message: message ?? 'Capture aborted.',
    );
  }

  /// Begins push-to-talk capture using [audioInputAdapter] when configured.
  ///
  /// Also resets the idle LLM unload watchdog and triggers asynchronous
  /// [LlmEngine.preWarm] when the LLM weights are already loaded.
  Future<void> startPtt() async {
    _ensureReady();
    if (killSwitchEnabled) {
      _emitKillSwitchRejected();
      return;
    }
    _setState(VoiceSessionState.listening);
    _resetIdleUnloadTimer();

    final llm = llmEngine;
    if (llm != null && llm.isLoaded) {
      unawaited(llm.preWarm().catchError((Object _, StackTrace __) {}));
    }

    try {
      await audioInputAdapter?.startCapture();
    } catch (_) {
      if (_state == VoiceSessionState.listening) {
        _setState(VoiceSessionState.ready);
      }
      rethrow;
    }
  }

  /// Ends push-to-talk capture and submits recorded audio into the pipeline.
  ///
  /// Returns cleanly without error when not currently listening.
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
    if (_state != VoiceSessionState.listening) {
      return;
    }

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
    if (_state == VoiceSessionState.processing) {
      throw StateError(
        'VoiceAssistantSdk is already processing an utterance.',
      );
    }
    if (sampleRateHz <= 0) {
      throw ArgumentError.value(sampleRateHz, 'sampleRateHz', 'Must be > 0');
    }
    if (killSwitchEnabled) {
      if (_state == VoiceSessionState.listening) {
        _setState(VoiceSessionState.ready);
      }
      _emitKillSwitchRejected();
      return;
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

    final requestId = ++_activeRequestId;
    final requestContext = _activeContext;
    final stopwatch = Stopwatch()..start();
    _currentProcessingRequestId = requestId;
    _setState(VoiceSessionState.processing);

    emitVoiceLog(
      logger,
      level: VoiceLogLevel.debug,
      component: 'VoiceAssistantSdk',
      message: 'Processing PCM utterance',
      fields: <String, Object?>{
        'requestId': requestId,
        'sampleCount': samples.length,
        'sampleRateHz': sampleRateHz,
        'durationMs': durationMs,
        'screenId': requestContext?.screenId ?? _globalScreenId,
      },
    );

    final normalizedSamples = sampleRateHz == PcmResampler.targetSampleRateHz
        ? samples
        : PcmResampler.resample(
            samples,
            fromSampleRateHz: sampleRateHz,
            toSampleRateHz: PcmResampler.targetSampleRateHz,
          );

    final pipelineFuture = _runPipeline(
      samples: normalizedSamples,
      sampleRateHz: PcmResampler.targetSampleRateHz,
      requestId: requestId,
      requestContext: requestContext,
      stopwatch: stopwatch,
    );
    // Swallow errors on the uncancelled inner future if timeout wins the race.
    unawaited(pipelineFuture.catchError((Object _, StackTrace __) {}));

    try {
      await pipelineFuture.timeout(config.inferenceTimeout);
    } on TimeoutException {
      if (_state != VoiceSessionState.disposed &&
          _currentProcessingRequestId == requestId) {
        _activeRequestId++;
        _cancelActiveEngines();
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'VoiceAssistantSdk',
          message: 'Inference timed out',
          fields: <String, Object?>{
            'requestId': requestId,
            'timeoutMs': config.inferenceTimeout.inMilliseconds,
          },
        );
        _setState(VoiceSessionState.ready);
        _emit(
          VoiceRejected(
            reason: VoiceRejectionReason.unrecognized,
            rawTranscript: '',
            message: 'Voice inference timed out after '
                '${config.inferenceTimeout.inMilliseconds}ms.',
          ),
        );
      }
    } finally {
      if (_currentProcessingRequestId == requestId) {
        _currentProcessingRequestId = null;
        if (_state == VoiceSessionState.processing) {
          _setState(VoiceSessionState.ready);
        }
      }
    }
  }

  /// Triggers asynchronous [LlmEngine.preWarm] when weights are already loaded.
  ///
  /// Safe to call from wake-word triggers as a latency hint; errors are
  /// swallowed so pre-warming never disrupts capture.
  Future<void> preWarmLlm() async {
    if (_state == VoiceSessionState.disposed) {
      return;
    }
    final llm = llmEngine;
    if (llm != null && llm.isLoaded) {
      try {
        await llm.preWarm();
      } catch (_) {
        // Pre-warming is a best-effort latency hint only.
      }
    }
  }

  /// Processes an already-transcribed command (for example, trailing speech
  /// captured in a one-shot wake-word utterance such as
  /// `"Hey App, open inventory"`) through Stage 2 (Tier-1 routing) and Stage 3
  /// (constrained Tier-2 LLM + entity resolution + host validation).
  Future<void> processTranscript(String transcript) async {
    _ensureNotDisposed();
    if (_state == VoiceSessionState.uninitialized) {
      throw StateError('Call initialize() before calling processTranscript().');
    }
    if (_state == VoiceSessionState.processing) {
      throw StateError(
        'VoiceAssistantSdk is already processing an utterance.',
      );
    }
    if (killSwitchEnabled) {
      if (_state == VoiceSessionState.listening) {
        _setState(VoiceSessionState.ready);
      }
      _emitKillSwitchRejected();
      return;
    }

    final trimmed = transcript.trim();
    if (trimmed.isEmpty) {
      _setState(VoiceSessionState.ready);
      _emit(
        const VoiceRejected(
          reason: VoiceRejectionReason.unrecognized,
          rawTranscript: '',
          message: 'Transcript is empty.',
        ),
      );
      return;
    }

    final requestId = ++_activeRequestId;
    final requestContext = _activeContext;
    final stopwatch = Stopwatch()..start();
    _currentProcessingRequestId = requestId;
    _resetIdleUnloadTimer();
    _setState(VoiceSessionState.processing);

    final pipelineFuture = _runTranscriptPipeline(
      rawTranscript: trimmed,
      requestId: requestId,
      requestContext: requestContext,
      stopwatch: stopwatch,
    );
    unawaited(pipelineFuture.catchError((Object _, StackTrace __) {}));

    try {
      await pipelineFuture.timeout(config.inferenceTimeout);
    } on TimeoutException {
      if (_state != VoiceSessionState.disposed &&
          _currentProcessingRequestId == requestId) {
        _activeRequestId++;
        _cancelActiveEngines();
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'VoiceAssistantSdk',
          message: 'Transcript inference timed out',
          fields: <String, Object?>{
            'requestId': requestId,
            'timeoutMs': config.inferenceTimeout.inMilliseconds,
          },
        );
        _setState(VoiceSessionState.ready);
        _emit(
          VoiceRejected(
            reason: VoiceRejectionReason.unrecognized,
            rawTranscript: trimmed,
            message: 'Voice inference timed out after '
                '${config.inferenceTimeout.inMilliseconds}ms.',
          ),
        );
      }
    } finally {
      if (_currentProcessingRequestId == requestId) {
        _currentProcessingRequestId = null;
        if (_state == VoiceSessionState.processing) {
          _setState(VoiceSessionState.ready);
        }
      }
    }
  }

  /// Applies a user-selected [EntityCandidate] for a prior [VoiceLowConfidence]
  /// event, resolves any remaining unresolved `entityFields` in order, runs the
  /// host [actionValidator], and emits the next [VoiceLowConfidence],
  /// [VoiceRejected], or final [VoiceActionDraft].
  Future<void> resolveLowConfidence(
    VoiceLowConfidence event,
    EntityCandidate selected,
  ) async {
    _ensureNotDisposed();
    if (_state == VoiceSessionState.uninitialized) {
      throw StateError(
        'Call initialize() before calling resolveLowConfidence().',
      );
    }
    if (_state == VoiceSessionState.processing) {
      throw StateError(
        'VoiceAssistantSdk is already processing an utterance.',
      );
    }
    if (killSwitchEnabled) {
      _emitKillSwitchRejected();
      return;
    }

    final requestId = ++_activeRequestId;
    final requestContext = _activeContext;
    final stopwatch = Stopwatch()..start();
    _currentProcessingRequestId = requestId;
    _setState(VoiceSessionState.processing);

    bool isStale() =>
        _state == VoiceSessionState.disposed || requestId != _activeRequestId;

    try {
      final screenId = requestContext?.screenId ?? _globalScreenId;
      final actions = actionRegistry.actionsForScreen(screenId);
      ActionSchema? schema;
      for (final action in actions) {
        if (action.name == event.tool) {
          schema = action;
          break;
        }
      }

      if (schema == null) {
        _rejectIfCurrent(
          requestId,
          reason: VoiceRejectionReason.outOfDomain,
          rawTranscript: event.rawTranscript,
          message: 'Tool "${event.tool}" is not available on active screen.',
        );
        return;
      }

      final updatedArgs = _deepCopyMap(event.partialArgs);
      final applied = _applyValueAtPath(updatedArgs, event.field, selected.id);
      if (!applied) {
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.warning,
          component: 'VoiceAssistantSdk',
          message: 'Failed to apply selected entity candidate path',
          fields: <String, Object?>{
            'tool': event.tool,
            'field': event.field,
            'candidateId': selected.id,
          },
        );
      }

      await _finalizeCandidateAction(
        requestId: requestId,
        schema: schema,
        args: updatedArgs,
        rawTranscript: event.rawTranscript,
        requestContext: requestContext,
        stopwatch: stopwatch,
        isStale: isStale,
        resumeAfterConcretePath: event.field,
      );
    } finally {
      if (_currentProcessingRequestId == requestId) {
        _currentProcessingRequestId = null;
        if (_state == VoiceSessionState.processing) {
          _setState(VoiceSessionState.ready);
        }
      }
    }
  }

  /// Immediately unloads LLM weights when the session is idle to relieve
  /// memory pressure (e.g., 4 GB iPad Jetsam protection).
  Future<void> handleMemoryPressure() async {
    if (_state == VoiceSessionState.disposed ||
        _state == VoiceSessionState.processing ||
        _state == VoiceSessionState.listening) {
      return;
    }
    _cancelIdleUnloadTimer();
    final llm = llmEngine;
    if (llm != null && llm.isLoaded) {
      await llm.unload();
    }
  }

  /// Refreshes the active catalog for Fast-Loop entity normalization without
  /// model retraining or SDK re-initialization.
  ///
  /// When [entityResolver] is a [FuzzyCatalogEntityResolver], its pre-normalized
  /// index is replaced atomically via [FuzzyCatalogEntityResolver.updateCatalog]
  /// and this method returns `true`. Returns `false` when no
  /// [FuzzyCatalogEntityResolver] is configured.
  ///
  /// Hosts implementing a custom [EntityResolver] should update their resolver
  /// directly when syncing new catalog snapshots (e.g., after ground sync).
  bool refreshCatalog(List<CatalogEntry> entries) {
    _ensureNotDisposed();
    final resolver = entityResolver;
    if (resolver is FuzzyCatalogEntityResolver) {
      resolver.updateCatalog(entries);
      return true;
    }
    return false;
  }

  /// Redacts [rawTranscript] using [piiRedactor] before writing a confirmed
  /// [CorrectionDelta] to [telemetryStore].
  ///
  /// Generates a unique [CorrectionDelta.id] when [id] is omitted.
  Future<void> recordConfirmedDelta({
    required String module,
    required String rawTranscript,
    required Map<String, Object?> predictedAction,
    required Map<String, Object?> actualAction,
    required String deltaType,
    String? id,
    DateTime? recordedAt,
  }) async {
    _ensureNotDisposed();
    final timestamp = (recordedAt ?? DateTime.now()).toUtc();
    final deltaId =
        (id != null && id.isNotEmpty) ? id : _generateDeltaId(timestamp);
    final redacted = piiRedactor.redact(rawTranscript);
    final delta = CorrectionDelta(
      id: deltaId,
      module: module,
      redactedTranscript: redacted,
      predictedAction: _redactAndFreezeMap(predictedAction),
      actualAction: _redactAndFreezeMap(actualAction),
      deltaType: deltaType,
      recordedAt: timestamp,
    );
    await telemetryStore.recordDelta(delta);

    final watchdog = rollbackWatchdog;
    if (watchdog != null) {
      final rollback = await watchdog.recordDeltaType(
        deltaType,
        recordedAt: timestamp,
      );
      if (rollback != null && rollback.reverted) {
        final llm = llmEngine;
        if (llm != null &&
            llm.isLoaded &&
            _state != VoiceSessionState.processing &&
            _state != VoiceSessionState.disposed) {
          await llm.unload();
        }
      }
    }
  }

  static String _generateDeltaId(DateTime timestampUtc) {
    final seq = _nextDeltaSequence++;
    final nonce =
        _secureRandom.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return 'delta_${timestampUtc.microsecondsSinceEpoch}_${seq}_$nonce';
  }

  /// Releases audio and inference resources and closes the event stream.
  Future<void> dispose() async {
    if (_state == VoiceSessionState.disposed) {
      return;
    }

    _activeRequestId++;
    _cancelActiveEngines();
    _cancelIdleUnloadTimer();
    _grammarCache.clear();
    await _audioEventsSubscription?.cancel();
    _audioEventsSubscription = null;

    _setState(VoiceSessionState.disposed);
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'VoiceAssistantSdk',
      message: 'Disposing SDK',
    );

    await audioInputAdapter?.dispose();
    await vadEngine?.dispose();
    await sttEngine?.dispose();
    await llmEngine?.dispose();
    await _eventController.close();
  }

  void _cancelActiveEngines() {
    final vad = vadEngine;
    if (vad is CancellableEngine) {
      try {
        (vad as CancellableEngine).cancelActiveOperation();
      } catch (_) {}
    }
    final stt = sttEngine;
    if (stt is CancellableEngine) {
      try {
        (stt as CancellableEngine).cancelActiveOperation();
      } catch (_) {}
    }
    final llm = llmEngine;
    if (llm is CancellableEngine) {
      try {
        (llm as CancellableEngine).cancelActiveOperation();
      } catch (_) {}
    }
  }

  Future<void> _runPipeline({
    required Int16List samples,
    required int sampleRateHz,
    required int requestId,
    required ScreenContext? requestContext,
    required Stopwatch stopwatch,
  }) async {
    bool isStale() =>
        _state == VoiceSessionState.disposed || requestId != _activeRequestId;

    final stt = sttEngine;
    if (stt == null) {
      _rejectIfCurrent(
        requestId,
        reason: VoiceRejectionReason.unrecognized,
        rawTranscript: '',
        message: 'No STT engine configured.',
      );
      return;
    }

    var speechSamples = samples;
    Duration? vadDuration;
    final vad = vadEngine;
    if (vad != null) {
      final vadSw = Stopwatch()..start();
      try {
        speechSamples = await vad.trimSilence(
          samples,
          sampleRateHz: sampleRateHz,
        );
      } catch (error, stackTrace) {
        if (isStale()) {
          return;
        }
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.error,
          component: 'VoiceAssistantSdk',
          message: 'VAD trimSilence failed',
          fields: <String, Object?>{'requestId': requestId},
          error: error,
          stackTrace: stackTrace,
        );
        _rejectIfCurrent(
          requestId,
          reason: VoiceRejectionReason.unrecognized,
          rawTranscript: '',
          message: 'Voice activity detection failed: $error',
        );
        return;
      }
      vadSw.stop();
      vadDuration = vadSw.elapsed;
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.debug,
        component: 'VoiceAssistantSdk',
        message: 'VAD trimSilence complete',
        fields: <String, Object?>{
          'requestId': requestId,
          'inputSamples': samples.length,
          'outputSamples': speechSamples.length,
          'vadMs': vadDuration.inMilliseconds,
        },
      );
      if (isStale()) {
        return;
      }
      if (speechSamples.isEmpty) {
        _rejectIfCurrent(
          requestId,
          reason: VoiceRejectionReason.unrecognized,
          rawTranscript: '',
          message: 'No speech detected after VAD silence trimming.',
        );
        return;
      }
    }

    final sttSw = Stopwatch()..start();
    final SttTranscription transcription;
    try {
      transcription = await stt.transcribe(
        speechSamples,
        sampleRateHz: sampleRateHz,
        forcedLanguage: config.forcedLanguage,
      );
    } catch (error, stackTrace) {
      if (isStale()) {
        return;
      }
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.error,
        component: 'VoiceAssistantSdk',
        message: 'STT transcription failed',
        fields: <String, Object?>{'requestId': requestId},
        error: error,
        stackTrace: stackTrace,
      );
      _rejectIfCurrent(
        requestId,
        reason: VoiceRejectionReason.unrecognized,
        rawTranscript: '',
        message: 'Speech transcription failed: $error',
      );
      return;
    }
    sttSw.stop();
    final sttDuration = sttSw.elapsed;
    if (isStale()) {
      return;
    }

    final rawTranscript = transcription.text.trim();
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'VoiceAssistantSdk',
      message: 'STT transcription complete',
      fields: <String, Object?>{
        'requestId': requestId,
        'language': transcription.language ?? 'unknown',
        'transcriptChars': rawTranscript.length,
        'sttMs': sttDuration.inMilliseconds,
      },
    );
    if (rawTranscript.isEmpty) {
      _rejectIfCurrent(
        requestId,
        reason: VoiceRejectionReason.unrecognized,
        rawTranscript: '',
        message: 'STT returned an empty transcript.',
      );
      return;
    }

    await _runTranscriptPipeline(
      rawTranscript: rawTranscript,
      requestId: requestId,
      requestContext: requestContext,
      stopwatch: stopwatch,
      vadDuration: vadDuration,
      sttDuration: sttDuration,
    );
  }

  Future<void> _runTranscriptPipeline({
    required String rawTranscript,
    required int requestId,
    required ScreenContext? requestContext,
    required Stopwatch stopwatch,
    Duration? vadDuration,
    Duration? sttDuration,
  }) async {
    bool isStale() =>
        _state == VoiceSessionState.disposed || requestId != _activeRequestId;

    final screenId = requestContext?.screenId ?? _globalScreenId;
    final actions = actionRegistry.actionsForScreen(screenId);
    final actionsByName = <String, ActionSchema>{
      for (final action in actions) action.name: action,
    };

    final tier1Sw = Stopwatch()..start();
    final tier1Match = tier1IntentRouter.match(rawTranscript, actions);
    tier1Sw.stop();
    final tier1Duration = tier1Sw.elapsed;

    if (tier1Match != null) {
      final matchedSchema = actionsByName[tier1Match.tool];
      if (matchedSchema != null) {
        final coercedArgs = _deepCopyMap(tier1Match.args);
        final coercionError = _coerceAndValidateTier1Args(
          coercedArgs,
          matchedSchema.parametersSchema,
          path: '${matchedSchema.name}.args',
        );
        if (coercionError == null) {
          emitVoiceLog(
            logger,
            level: VoiceLogLevel.info,
            component: 'VoiceAssistantSdk',
            message: 'Tier-1 fast-path match',
            fields: <String, Object?>{
              'requestId': requestId,
              'tool': matchedSchema.name,
              'score': tier1Match.score,
              'tier1Ms': tier1Duration.inMilliseconds,
            },
          );
          await _finalizeCandidateAction(
            requestId: requestId,
            schema: matchedSchema,
            args: coercedArgs,
            rawTranscript: rawTranscript,
            requestContext: requestContext,
            stopwatch: stopwatch,
            isStale: isStale,
            vadDuration: vadDuration,
            sttDuration: sttDuration,
            tier1Duration: tier1Duration,
          );
          return;
        }
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.debug,
          component: 'VoiceAssistantSdk',
          message: 'Tier-1 match failed type coercion; falling back to LLM',
          fields: <String, Object?>{
            'requestId': requestId,
            'tool': matchedSchema.name,
            'reason': coercionError,
          },
        );
      }
    }

    final llm = llmEngine;
    if (llm == null) {
      _rejectIfCurrent(
        requestId,
        reason: VoiceRejectionReason.unrecognized,
        rawTranscript: rawTranscript,
        message: 'No LLM engine configured for Tier-2 inference.',
      );
      return;
    }

    final llmSw = Stopwatch()..start();
    if (!llm.isLoaded) {
      final models = _resolvedModels;
      if (models == null) {
        _rejectIfCurrent(
          requestId,
          reason: VoiceRejectionReason.unrecognized,
          rawTranscript: rawTranscript,
          message: 'Model bundle paths are not resolved.',
        );
        return;
      }
      await rollbackWatchdog?.beginLoadAttempt();
      try {
        await llm.load(models, config);
        if (!isStale()) {
          await rollbackWatchdog?.completeLoadAttempt();
        }
      } catch (error) {
        final rollback =
            await rollbackWatchdog?.recordLoadFailure(cause: error);
        if (isStale()) {
          return;
        }
        if (rollback == null || !rollback.reverted) {
          rethrow;
        }
        final refreshedModels = await modelProvider.resolvePaths();
        if (isStale()) {
          return;
        }
        if (validateModelFiles) {
          final validator = modelFileValidator ?? _defaultValidateModelFiles;
          await validator(refreshedModels);
          if (isStale()) {
            return;
          }
        }
        _resolvedModels = refreshedModels;
        await rollbackWatchdog?.beginLoadAttempt();
        await llm.load(refreshedModels, config);
        if (!isStale()) {
          await rollbackWatchdog?.completeLoadAttempt();
        }
      }
      if (isStale()) {
        return;
      }
    }
    _resetIdleUnloadTimer();

    final compiledGrammar = _compileOrGetCachedGrammar(screenId, actions);
    final prompt = promptTemplateFormatter.format(
      systemPromptSchema: compiledGrammar.systemPromptSchema,
      transcript: rawTranscript,
      screenId: requestContext?.screenId,
      contextParams: requestContext?.contextParams ?? const <String, Object?>{},
      disableThinkingMode: config.disableThinkingMode,
    );

    final LlmGenerationResult generation;
    try {
      generation = await llm.generate(
        LlmGenerationRequest(
          prompt: prompt,
          grammarGbnf: compiledGrammar.gbnf,
          maxTokens: config.maxOutputTokens,
        ),
      );
    } catch (error, stackTrace) {
      if (isStale()) {
        return;
      }
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.error,
        component: 'VoiceAssistantSdk',
        message: 'LLM generation failed',
        fields: <String, Object?>{'requestId': requestId},
        error: error,
        stackTrace: stackTrace,
      );
      _rejectIfCurrent(
        requestId,
        reason: VoiceRejectionReason.unrecognized,
        rawTranscript: rawTranscript,
        message: 'Language model inference failed: $error',
      );
      return;
    }
    llmSw.stop();
    final llmDuration = llmSw.elapsed;
    if (isStale()) {
      return;
    }
    _resetIdleUnloadTimer();

    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'VoiceAssistantSdk',
      message: 'Tier-2 LLM generation complete',
      fields: <String, Object?>{
        'requestId': requestId,
        'tokens': generation.tokensGenerated,
        'llmMs': llmDuration.inMilliseconds,
      },
    );

    final parsed = _parseAndValidateLlmOutput(
      rawOutput: generation.text,
      compiledGrammar: compiledGrammar,
      actionsByName: actionsByName,
    );
    if (parsed.rejectionReason != null) {
      _rejectIfCurrent(
        requestId,
        reason: parsed.rejectionReason!,
        rawTranscript: rawTranscript,
        message: parsed.rejectionMessage,
      );
      return;
    }

    await _finalizeCandidateAction(
      requestId: requestId,
      schema: parsed.schema!,
      args: parsed.args!,
      rawTranscript: rawTranscript,
      requestContext: requestContext,
      stopwatch: stopwatch,
      isStale: isStale,
      vadDuration: vadDuration,
      sttDuration: sttDuration,
      tier1Duration: tier1Duration,
      llmDuration: llmDuration,
    );
  }

  CompiledScreenGrammar _compileOrGetCachedGrammar(
    String screenId,
    List<ActionSchema> actions,
  ) {
    final fingerprint = _computeActionFingerprint(actions);
    final cached = _grammarCache[screenId];
    if (cached != null && cached.fingerprint == fingerprint) {
      emitVoiceLog(
        logger,
        level: VoiceLogLevel.debug,
        component: 'VoiceAssistantSdk',
        message: 'GBNF grammar cache hit',
        fields: <String, Object?>{'screenId': screenId},
      );
      return cached.grammar;
    }

    final compiled = schemaGbnfCompiler.compile(screenId, actions);
    _grammarCache[screenId] = _CachedScreenGrammar(
      fingerprint: fingerprint,
      grammar: compiled,
    );
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.debug,
      component: 'VoiceAssistantSdk',
      message: 'GBNF grammar compiled and cached',
      fields: <String, Object?>{
        'screenId': screenId,
        'tools': compiled.allowedToolNames.length,
        'gbnfChars': compiled.gbnf.length,
      },
    );
    return compiled;
  }

  static String _computeActionFingerprint(List<ActionSchema> actions) {
    final payload = <Map<String, Object?>>[
      for (final action in actions)
        <String, Object?>{
          'name': action.name,
          'description': action.description,
          'schema': action.parametersSchema,
        },
    ];
    return jsonEncode(payload);
  }

  Future<void> _finalizeCandidateAction({
    required int requestId,
    required ActionSchema schema,
    required Map<String, Object?> args,
    required String rawTranscript,
    required ScreenContext? requestContext,
    required Stopwatch stopwatch,
    required bool Function() isStale,
    Duration? vadDuration,
    Duration? sttDuration,
    Duration? tier1Duration,
    Duration? llmDuration,
    String? resumeAfterConcretePath,
  }) async {
    Duration? entityDuration;
    final resolver = entityResolver;
    if (resolver != null && schema.entityFields.isNotEmpty) {
      final entitySw = Stopwatch()..start();
      final resumeState = resumeAfterConcretePath == null
          ? null
          : _ResumeCursor(targetPath: resumeAfterConcretePath);
      final lowConfidenceEvent = await _resolveEntityFields(
        resolver: resolver,
        schema: schema,
        args: args,
        rawTranscript: rawTranscript,
        isStale: isStale,
        resumeCursor: resumeState,
      );
      entitySw.stop();
      entityDuration = entitySw.elapsed;
      if (isStale()) {
        return;
      }
      if (lowConfidenceEvent != null) {
        emitVoiceLog(
          logger,
          level: VoiceLogLevel.info,
          component: 'VoiceAssistantSdk',
          message: 'Entity disambiguation required',
          fields: <String, Object?>{
            'requestId': requestId,
            'tool': schema.name,
            'field': lowConfidenceEvent.field,
            'candidates': lowConfidenceEvent.candidates.length,
            'entityMs': entityDuration.inMilliseconds,
          },
        );
        _emitAfterReady(requestId, lowConfidenceEvent);
        return;
      }
    }

    Duration? validationDuration;
    var warnings = const <String>[];
    final validator = actionValidator;
    if (validator != null) {
      final valSw = Stopwatch()..start();
      final validation = await validator(
        tool: schema.name,
        args: _deepFreezeMap(args),
        rawTranscript: rawTranscript,
        context: requestContext,
      );
      valSw.stop();
      validationDuration = valSw.elapsed;
      if (isStale()) {
        return;
      }
      switch (validation) {
        case ActionValidationRejected(:final reason, :final message):
          _rejectIfCurrent(
            requestId,
            reason: reason,
            rawTranscript: rawTranscript,
            message: message,
          );
          return;
        case ActionValidationAllowed(warnings: final allowedWarnings):
          warnings = List<String>.unmodifiable(allowedWarnings);
      }
    }

    final total = stopwatch.elapsed;
    final timings = VoiceStageTimings(
      vad: vadDuration,
      stt: sttDuration,
      tier1: tier1Duration,
      llm: llmDuration,
      entityResolution: entityDuration,
      validation: validationDuration,
      total: total,
    );

    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'VoiceAssistantSdk',
      message: 'Draft emitted',
      fields: <String, Object?>{
        'requestId': requestId,
        'tool': schema.name,
        'warnings': warnings.length,
        ...timings.toMillisecondsMap(),
      },
    );

    _emitAfterReady(
      requestId,
      VoiceActionDraft(
        tool: schema.name,
        args: _deepFreezeMap(args),
        rawTranscript: rawTranscript,
        latency: total,
        warnings: warnings,
        stageTimings: timings,
      ),
    );
  }

  Future<VoiceLowConfidence?> _resolveEntityFields({
    required EntityResolver resolver,
    required ActionSchema schema,
    required Map<String, Object?> args,
    required String rawTranscript,
    required bool Function() isStale,
    _ResumeCursor? resumeCursor,
  }) async {
    for (final fieldPath in schema.entityFields) {
      final segments = fieldPath
          .split('.')
          .where((segment) => segment.isNotEmpty)
          .toList(growable: false);
      if (segments.isEmpty) {
        continue;
      }

      final event = await _resolveAtPath(
        resolver: resolver,
        schema: schema,
        rootArgs: args,
        container: args,
        segments: segments,
        segmentIndex: 0,
        concretePath: '',
        rawTranscript: rawTranscript,
        isStale: isStale,
        resumeCursor: resumeCursor,
      );
      if (isStale()) {
        return null;
      }
      if (event != null) {
        return event;
      }
    }
    return null;
  }

  Future<VoiceLowConfidence?> _resolveAtPath({
    required EntityResolver resolver,
    required ActionSchema schema,
    required Map<String, Object?> rootArgs,
    required Map<String, Object?> container,
    required List<String> segments,
    required int segmentIndex,
    required String concretePath,
    required String rawTranscript,
    required bool Function() isStale,
    _ResumeCursor? resumeCursor,
  }) async {
    final rawSegment = segments[segmentIndex];
    final isArray = rawSegment.endsWith('[]');
    final key =
        isArray ? rawSegment.substring(0, rawSegment.length - 2) : rawSegment;
    final isLeaf = segmentIndex == segments.length - 1;
    final nextPrefix = concretePath.isEmpty ? key : '$concretePath.$key';

    final currentValue = container[key];
    if (isArray) {
      if (currentValue is! List<Object?>) {
        return null;
      }
      for (var i = 0; i < currentValue.length; i++) {
        final item = currentValue[i];
        final itemPath = '$nextPrefix[$i]';
        if (isLeaf) {
          if (item is! String) {
            continue;
          }
          if (resumeCursor != null && !resumeCursor.passedTarget) {
            if (itemPath == resumeCursor.targetPath) {
              resumeCursor.passedTarget = true;
            }
            continue;
          }
          final resolution = await resolver.resolve(
            field: key,
            rawValue: item,
          );
          if (isStale()) {
            return null;
          }
          if (!resolution.isHighConfidence) {
            return VoiceLowConfidence(
              tool: schema.name,
              field: itemPath,
              partialArgs: _deepFreezeMap(rootArgs),
              candidates: List<EntityCandidate>.unmodifiable(
                resolution.candidates,
              ),
              rawTranscript: rawTranscript,
            );
          }
          currentValue[i] = resolution.resolvedId;
        } else if (item is Map<String, Object?>) {
          final event = await _resolveAtPath(
            resolver: resolver,
            schema: schema,
            rootArgs: rootArgs,
            container: item,
            segments: segments,
            segmentIndex: segmentIndex + 1,
            concretePath: itemPath,
            rawTranscript: rawTranscript,
            isStale: isStale,
            resumeCursor: resumeCursor,
          );
          if (isStale()) {
            return null;
          }
          if (event != null) {
            return event;
          }
        }
      }
      return null;
    }

    if (isLeaf) {
      if (currentValue is! String) {
        return null;
      }
      if (resumeCursor != null && !resumeCursor.passedTarget) {
        if (nextPrefix == resumeCursor.targetPath) {
          resumeCursor.passedTarget = true;
        }
        return null;
      }
      final resolution = await resolver.resolve(
        field: key,
        rawValue: currentValue,
      );
      if (isStale()) {
        return null;
      }
      if (!resolution.isHighConfidence) {
        return VoiceLowConfidence(
          tool: schema.name,
          field: nextPrefix,
          partialArgs: _deepFreezeMap(rootArgs),
          candidates: List<EntityCandidate>.unmodifiable(resolution.candidates),
          rawTranscript: rawTranscript,
        );
      }
      container[key] = resolution.resolvedId;
      return null;
    }

    if (currentValue is Map<String, Object?>) {
      return _resolveAtPath(
        resolver: resolver,
        schema: schema,
        rootArgs: rootArgs,
        container: currentValue,
        segments: segments,
        segmentIndex: segmentIndex + 1,
        concretePath: nextPrefix,
        rawTranscript: rawTranscript,
        isStale: isStale,
        resumeCursor: resumeCursor,
      );
    }
    return null;
  }

  static bool _applyValueAtPath(
    Map<String, Object?> root,
    String concretePath,
    Object? newValue,
  ) {
    final segments = concretePath
        .split('.')
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      return false;
    }

    final arraySegPattern = RegExp(r'^([^[]+)\[(\d+)\]$');
    Object? cursor = root;
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      final isLast = i == segments.length - 1;
      final match = arraySegPattern.firstMatch(seg);
      if (match != null) {
        if (cursor is! Map<String, Object?>) {
          return false;
        }
        final list = cursor[match.group(1)!];
        final index = int.parse(match.group(2)!);
        if (list is! List<Object?> || index < 0 || index >= list.length) {
          return false;
        }
        if (isLast) {
          list[index] = newValue;
          return true;
        }
        cursor = list[index];
      } else {
        if (cursor is! Map<String, Object?>) {
          return false;
        }
        if (isLast) {
          cursor[seg] = newValue;
          return true;
        }
        cursor = cursor[seg];
      }
    }
    return false;
  }

  /// Coerces and validates only the keys **present** in Tier-1 [args] against
  /// [schema] numeric/boolean types without rejecting omitted `required` keys
  /// or localized string enum/pattern captures (e.g., `"stok"` vs `"inventory"`).
  String? _coerceAndValidateTier1Args(
    Map<String, Object?> args,
    Map<String, Object?> schema, {
    required String path,
  }) {
    final rawProps = schema['properties'];
    if (rawProps is! Map<Object?, Object?>) {
      return null;
    }
    for (final key in args.keys.toList(growable: false)) {
      final propSchema = rawProps[key];
      if (propSchema is! Map<String, Object?>) {
        continue;
      }
      final val = args[key];
      final type = propSchema['type'];
      final fieldPath = '$path.$key';

      if (type == 'integer') {
        if (val is String) {
          final parsed = int.tryParse(val.trim());
          if (parsed == null) {
            return 'Could not coerce "$val" to integer at "$fieldPath".';
          }
          args[key] = parsed;
        }
        final error = _validateInteger(args[key], propSchema, fieldPath);
        if (error != null) {
          return error;
        }
      } else if (type == 'number') {
        if (val is String) {
          final parsed = double.tryParse(val.trim());
          if (parsed == null || !parsed.isFinite) {
            return 'Could not coerce "$val" to number at "$fieldPath".';
          }
          args[key] = parsed;
        }
        final error = _validateNumber(args[key], propSchema, fieldPath);
        if (error != null) {
          return error;
        }
      } else if (type == 'boolean') {
        if (val is String) {
          final lower = val.trim().toLowerCase();
          if (lower == 'true') {
            args[key] = true;
          } else if (lower == 'false') {
            args[key] = false;
          } else {
            return 'Could not coerce "$val" to boolean at "$fieldPath".';
          }
        } else if (val is! bool) {
          return 'Expected boolean at "$fieldPath", got ${val.runtimeType}.';
        }
      } else if (type == 'object' && val is Map<String, Object?>) {
        final error = _coerceAndValidateTier1Args(
          val,
          propSchema,
          path: fieldPath,
        );
        if (error != null) {
          return error;
        }
      }
    }
    return null;
  }

  _ParsedLlmOutput _parseAndValidateLlmOutput({
    required String rawOutput,
    required CompiledScreenGrammar compiledGrammar,
    required Map<String, ActionSchema> actionsByName,
  }) {
    final trimmed = rawOutput.trim();
    if (trimmed.isEmpty) {
      return const _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        'LLM returned empty output.',
      );
    }

    if (trimmed.contains('<think>') || trimmed.contains('</think>')) {
      return const _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        'LLM output contained unexpected thinking tags.',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      return _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        'Malformed LLM JSON output: ${error.message}',
      );
    }

    if (decoded is! Map<Object?, Object?>) {
      return const _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        'LLM output must be a JSON object.',
      );
    }

    final rawTool = decoded['tool'];
    if (rawTool is! String || rawTool.trim().isEmpty) {
      return const _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        'LLM JSON output must contain a non-empty string "tool" field.',
      );
    }

    final rawArgs = decoded['args'];
    if (rawArgs is! Map<Object?, Object?>) {
      return const _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        'LLM JSON output must contain an object "args" field.',
      );
    }

    if (rawTool == SchemaGbnfCompiler.rejectActionName) {
      return const _ParsedLlmOutput.rejected(
        VoiceRejectionReason.outOfDomain,
        'Action rejected by model as out of domain or unclear.',
      );
    }

    final schema = actionsByName[rawTool];
    if (schema == null || !compiledGrammar.allowedToolNames.contains(rawTool)) {
      return _ParsedLlmOutput.rejected(
        VoiceRejectionReason.outOfDomain,
        'Unknown tool "$rawTool" for active screen.',
      );
    }

    final typedArgs = _deepCopyDynamicMap(rawArgs);
    final schemaError = _validateNodeAgainstSchema(
      value: typedArgs,
      schema: schema.parametersSchema,
      path: '$rawTool.args',
    );
    if (schemaError != null) {
      return _ParsedLlmOutput.rejected(
        VoiceRejectionReason.unrecognized,
        schemaError,
      );
    }

    return _ParsedLlmOutput.valid(schema: schema, args: typedArgs);
  }

  String? _validateNodeAgainstSchema({
    required Object? value,
    required Map<String, Object?> schema,
    required String path,
  }) {
    final type = schema['type'];
    return switch (type) {
      'object' => _validateObject(value, schema, path),
      'array' => _validateArray(value, schema, path),
      'string' => _validateString(value, schema, path),
      'integer' => _validateInteger(value, schema, path),
      'number' => _validateNumber(value, schema, path),
      'boolean' => value is bool
          ? null
          : 'Expected boolean at "$path", got ${value.runtimeType}.',
      _ => null,
    };
  }

  String? _validateObject(
    Object? value,
    Map<String, Object?> schema,
    String path,
  ) {
    if (value is! Map<String, Object?>) {
      return 'Expected object at "$path", got ${value.runtimeType}.';
    }

    final rawRequired = schema['required'];
    if (rawRequired is List<Object?>) {
      for (final item in rawRequired) {
        if (item is String && !value.containsKey(item)) {
          return 'Missing required field "$path.$item".';
        }
      }
    }

    final rawProps = schema['properties'];
    final props = rawProps is Map<Object?, Object?> ? rawProps : null;
    final disallowAdditional = schema['additionalProperties'] == false;

    for (final entry in value.entries) {
      final key = entry.key;
      final propSchema = props?[key];
      if (propSchema is Map<String, Object?>) {
        final error = _validateNodeAgainstSchema(
          value: entry.value,
          schema: propSchema,
          path: '$path.$key',
        );
        if (error != null) {
          return error;
        }
      } else if (disallowAdditional) {
        return 'Unexpected field "$path.$key".';
      }
    }

    return null;
  }

  String? _validateArray(
    Object? value,
    Map<String, Object?> schema,
    String path,
  ) {
    if (value is! List<Object?>) {
      return 'Expected array at "$path", got ${value.runtimeType}.';
    }

    final minItems = schema['minItems'];
    if (minItems is int && value.length < minItems) {
      return 'Array at "$path" must have at least $minItems item(s), '
          'got ${value.length}.';
    }

    final maxItems = schema['maxItems'];
    if (maxItems is int && value.length > maxItems) {
      return 'Array at "$path" must have at most $maxItems item(s), '
          'got ${value.length}.';
    }

    final itemSchema = schema['items'];
    if (itemSchema is Map<String, Object?>) {
      for (var i = 0; i < value.length; i++) {
        final error = _validateNodeAgainstSchema(
          value: value[i],
          schema: itemSchema,
          path: '$path[$i]',
        );
        if (error != null) {
          return error;
        }
      }
    }

    return null;
  }

  String? _validateString(
    Object? value,
    Map<String, Object?> schema,
    String path,
  ) {
    if (value is! String) {
      return 'Expected string at "$path", got ${value.runtimeType}.';
    }

    final rawEnum = schema['enum'];
    if (rawEnum is List<Object?> && !rawEnum.contains(value)) {
      return 'Value "$value" at "$path" is not in allowed enum values.';
    }

    final rawPattern = schema['pattern'];
    if (rawPattern is String && !RegExp(rawPattern).hasMatch(value)) {
      return 'Value "$value" at "$path" does not match pattern /$rawPattern/.';
    }

    final minLength = schema['minLength'];
    if (minLength is int && value.runes.length < minLength) {
      return 'String at "$path" must have length >= $minLength, '
          'got ${value.runes.length}.';
    }

    final maxLength = schema['maxLength'];
    if (maxLength is int && value.runes.length > maxLength) {
      return 'String at "$path" must have length <= $maxLength, '
          'got ${value.runes.length}.';
    }

    return null;
  }

  String? _validateInteger(
    Object? value,
    Map<String, Object?> schema,
    String path,
  ) {
    if (value is! int) {
      return 'Expected integer at "$path", got ${value.runtimeType}.';
    }

    final minimum = schema['minimum'];
    if (minimum is int && value < minimum) {
      return 'Value $value at "$path" must be >= $minimum.';
    }

    final maximum = schema['maximum'];
    if (maximum is int && value > maximum) {
      return 'Value $value at "$path" must be <= $maximum.';
    }

    return null;
  }

  String? _validateNumber(
    Object? value,
    Map<String, Object?> schema,
    String path,
  ) {
    if (value is! num || !value.isFinite) {
      return 'Expected finite number at "$path", got ${value.runtimeType}.';
    }

    final minimum = schema['minimum'];
    if (minimum is num && value < minimum) {
      return 'Value $value at "$path" must be >= $minimum.';
    }

    final maximum = schema['maximum'];
    if (maximum is num && value > maximum) {
      return 'Value $value at "$path" must be <= $maximum.';
    }

    return null;
  }

  void _handleAudioCaptureEvent(AudioCaptureEvent event) {
    if (_state != VoiceSessionState.listening) {
      return;
    }

    switch (event) {
      case AudioCaptureInterrupted(:final message):
        unawaited(
          _abortListening(
            reason: VoiceRejectionReason.audioInterrupted,
            message: message ?? 'Capture aborted due to audio interruption.',
          ),
        );
      case AudioCaptureMaxDuration(:final samples):
        if (samples != null) {
          unawaited(feedPcm(samples).catchError((Object _, StackTrace __) {}));
        } else {
          unawaited(stopPtt().catchError((Object _, StackTrace __) {}));
        }
    }
  }

  Future<void> _abortListening({
    required VoiceRejectionReason reason,
    required String message,
  }) async {
    try {
      await audioInputAdapter?.abortCapture();
    } catch (_) {
      // Best-effort abort; still release SDK state back to ready.
    }
    if (_state == VoiceSessionState.disposed) {
      return;
    }
    _setState(VoiceSessionState.ready);
    _emit(
      VoiceRejected(
        reason: reason,
        rawTranscript: '',
        message: message,
      ),
    );
  }

  void _resetIdleUnloadTimer() {
    _cancelIdleUnloadTimer();
    final llm = llmEngine;
    if (llm == null || _state == VoiceSessionState.disposed) {
      return;
    }
    _idleUnloadTimer = Timer(config.idleUnloadAfter, () {
      _idleUnloadTimer = null;
      if (_state == VoiceSessionState.disposed ||
          _state == VoiceSessionState.processing ||
          _state == VoiceSessionState.listening) {
        return;
      }
      if (llm.isLoaded) {
        unawaited(llm.unload().catchError((Object _, StackTrace __) {}));
      }
    });
  }

  void _cancelIdleUnloadTimer() {
    _idleUnloadTimer?.cancel();
    _idleUnloadTimer = null;
  }

  void _rejectIfCurrent(
    int requestId, {
    required VoiceRejectionReason reason,
    required String rawTranscript,
    String? message,
  }) {
    emitVoiceLog(
      logger,
      level: VoiceLogLevel.info,
      component: 'VoiceAssistantSdk',
      message: 'Utterance rejected',
      fields: <String, Object?>{
        'requestId': requestId,
        'reason': reason.name,
        'transcriptChars': rawTranscript.length,
        if (message != null) 'detail': message,
      },
    );
    _emitAfterReady(
      requestId,
      VoiceRejected(
        reason: reason,
        rawTranscript: rawTranscript,
        message: message,
      ),
    );
  }

  void _emitAfterReady(int requestId, VoiceEvent event) {
    if (_state == VoiceSessionState.disposed || requestId != _activeRequestId) {
      return;
    }
    if (_currentProcessingRequestId == requestId) {
      _currentProcessingRequestId = null;
    }
    _setState(VoiceSessionState.ready);
    _emit(event);
  }

  void _setState(VoiceSessionState next) {
    if (_state == next) {
      return;
    }
    _state = next;
    _emit(VoiceStateChanged(state: next));
  }

  void _emitKillSwitchRejected() {
    _emit(
      const VoiceRejected(
        reason: VoiceRejectionReason.outOfDomain,
        rawTranscript: '',
        message: 'Voice assistant is temporarily disabled by kill-switch.',
      ),
    );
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

  static Future<void> _defaultValidateModelFiles(ModelBundlePaths paths) async {
    await _ensureNonEmptyFile(paths.sttModelPath, 'STT');
    await _ensureNonEmptyFile(paths.llmModelPath, 'LLM');
    final vadPath = paths.vadModelPath;
    if (vadPath != null) {
      await _ensureNonEmptyFile(vadPath, 'VAD');
    }
    final loraPath = paths.loraAdapterPath;
    if (loraPath != null) {
      await _ensureNonEmptyFile(loraPath, 'LoRA');
    }
  }

  static Future<void> _ensureNonEmptyFile(String path, String label) async {
    final file = File(path);
    if (!await file.exists()) {
      throw FileSystemException('$label model file does not exist.', path);
    }
    final length = await file.length();
    if (length <= 0) {
      throw FileSystemException('$label model file is empty (0 bytes).', path);
    }
  }

  static Map<String, Object?> _deepCopyMap(Map<String, Object?> source) =>
      _deepCopyDynamicMap(source);

  static Map<String, Object?> _deepCopyDynamicMap(
    Map<Object?, Object?> source,
  ) {
    final copy = <String, Object?>{};
    for (final entry in source.entries) {
      copy['${entry.key}'] = _deepCopyValue(entry.value);
    }
    return copy;
  }

  static Object? _deepCopyValue(Object? value) {
    if (value is Map<Object?, Object?>) {
      return _deepCopyDynamicMap(value);
    }
    if (value is List<Object?>) {
      return value.map(_deepCopyValue).toList(growable: true);
    }
    return value;
  }

  Map<String, Object?> _redactAndFreezeMap(Map<Object?, Object?> source) {
    final frozen = <String, Object?>{};
    for (final entry in source.entries) {
      frozen['${entry.key}'] = _redactAndFreezeValue(entry.value);
    }
    return Map<String, Object?>.unmodifiable(frozen);
  }

  Object? _redactAndFreezeValue(Object? value) {
    if (value is String) {
      return piiRedactor.redact(value);
    }
    if (value is Map<Object?, Object?>) {
      return _redactAndFreezeMap(value);
    }
    if (value is List<Object?>) {
      return List<Object?>.unmodifiable(value.map(_redactAndFreezeValue));
    }
    return value;
  }

  static Map<String, Object?> _deepFreezeMap(Map<Object?, Object?> source) {
    final frozen = <String, Object?>{};
    for (final entry in source.entries) {
      frozen['${entry.key}'] = _deepFreezeValue(entry.value);
    }
    return Map<String, Object?>.unmodifiable(frozen);
  }

  static Object? _deepFreezeValue(Object? value) {
    if (value is Map<Object?, Object?>) {
      return _deepFreezeMap(value);
    }
    if (value is List<Object?>) {
      return List<Object?>.unmodifiable(value.map(_deepFreezeValue));
    }
    return value;
  }
}

final class _ParsedLlmOutput {
  const _ParsedLlmOutput.valid({
    required ActionSchema this.schema,
    required Map<String, Object?> this.args,
  })  : rejectionReason = null,
        rejectionMessage = null;

  const _ParsedLlmOutput.rejected(
    VoiceRejectionReason this.rejectionReason,
    this.rejectionMessage,
  )   : schema = null,
        args = null;

  final ActionSchema? schema;
  final Map<String, Object?>? args;
  final VoiceRejectionReason? rejectionReason;
  final String? rejectionMessage;
}

final class _CachedScreenGrammar {
  const _CachedScreenGrammar({
    required this.fingerprint,
    required this.grammar,
  });

  final String fingerprint;
  final CompiledScreenGrammar grammar;
}

final class _ResumeCursor {
  _ResumeCursor({required this.targetPath});

  final String targetPath;
  bool passedTarget = false;
}
