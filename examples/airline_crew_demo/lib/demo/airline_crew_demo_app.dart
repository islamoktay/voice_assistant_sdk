import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

import '../domain/airline_action_registry.dart';
import 'demo_voice_engines.dart';
import 'voice_engine_bootstrap.dart';

/// Record of an action explicitly confirmed by crew in Glance-and-Tap review.
@immutable
class CommittedCrewAction {
  /// Creates a [CommittedCrewAction].
  const CommittedCrewAction({
    required this.tool,
    required this.args,
    required this.confirmedAt,
  });

  /// Confirmed tool identifier.
  final String tool;

  /// Confirmed (possibly edited) argument payload.
  final Map<String, Object?> args;

  /// Timestamp of explicit user confirmation.
  final DateTime confirmedAt;
}

/// Airline crew reference Flutter application demonstrating headless SDK
/// orchestration, HITL confirmation widgets, and domain isolation.
class AirlineCrewDemoApp extends StatefulWidget {
  /// Creates an [AirlineCrewDemoApp].
  const AirlineCrewDemoApp({
    this.session,
    this.initialEngineProfile,
    this.nativeModelConfig,
    this.sessionBootstrap,
    super.key,
  });

  /// Optional injected session for tests; created automatically when omitted.
  final AirlineDemoSession? session;

  /// Optional initial engine profile override (defaults to
  /// [resolveDefaultVoiceEngineProfile]).
  final VoiceEngineProfile? initialEngineProfile;

  /// Optional filesystem model paths used when activating
  /// [VoiceEngineProfile.nativeOnDevice].
  final NativeModelConfig? nativeModelConfig;

  /// Optional custom bootstrapper used in tests to inject native drivers or
  /// simulate engine initialization behavior.
  final AirlineSessionBootstrap? sessionBootstrap;

  @override
  State<AirlineCrewDemoApp> createState() => _AirlineCrewDemoAppState();
}

class _AirlineCrewDemoAppState extends State<AirlineCrewDemoApp> {
  late AirlineVoiceSession _session;
  late bool _ownsSession;
  late VoiceEngineProfile _requestedProfile;
  late NativeModelConfig _nativeModelConfig;
  StreamSubscription<VoiceEvent>? _eventSubscription;
  int _bootstrapGeneration = 0;

  String _activeScreenId = AirlineScreenIds.home;
  VoiceActionDraft? _pendingDraft;
  VoiceLowConfidence? _pendingLowConfidence;
  VoiceRejected? _pendingRejected;
  final List<CommittedCrewAction> _committedActions = <CommittedCrewAction>[];
  String _statusNote = 'Initializing offline voice session...';

  @override
  void initState() {
    super.initState();
    _nativeModelConfig =
        widget.nativeModelConfig ?? NativeModelConfig.fromEnvironment();
    _requestedProfile =
        widget.initialEngineProfile ?? resolveDefaultVoiceEngineProfile();

    if (widget.session != null) {
      _ownsSession = false;
      _session = AirlineVoiceSession.fromDemo(
        widget.session!,
        nativeModelConfig: _nativeModelConfig,
      );
      _requestedProfile = _session.requestedProfile;
    } else {
      _ownsSession = true;
      _session = _createSession(_requestedProfile);
    }

    _eventSubscription =
        _session.controller.sdk.events.listen(_handleVoiceEvent);
    unawaited(_bootstrap(_session, _bootstrapGeneration));
  }

  AirlineVoiceSession _createSession(VoiceEngineProfile profile) {
    final bootstrap = widget.sessionBootstrap ?? bootstrapAirlineVoiceSession;
    return bootstrap(
      profile: profile,
      nativeConfig: _nativeModelConfig,
    );
  }

  Future<void> _bootstrap(
    AirlineVoiceSession targetSession,
    int generation,
  ) async {
    try {
      await targetSession.controller.initialize();
      targetSession.controller.sdk.setActiveContext(
        ScreenContext(screenId: _activeScreenId),
      );
      if (!mounted || generation != _bootstrapGeneration) {
        return;
      }
      setState(() {
        _statusNote = _readyStatusFor(targetSession);
      });
    } catch (error) {
      if (!mounted || generation != _bootstrapGeneration) {
        return;
      }
      if (targetSession.activeProfile == VoiceEngineProfile.nativeOnDevice) {
        await _fallbackToDemoAfterInitFailure(
          failedSession: targetSession,
          generation: generation,
          error: error,
        );
        return;
      }
      setState(() {
        _statusNote = 'Initialization failed: $error';
      });
    }
  }

  Future<void> _fallbackToDemoAfterInitFailure({
    required AirlineVoiceSession failedSession,
    required int generation,
    required Object error,
  }) async {
    final oldSubscription = _eventSubscription;
    _eventSubscription = null;
    if (oldSubscription != null) {
      unawaited(oldSubscription.cancel());
    }
    if (_ownsSession) {
      failedSession.dispose();
    }

    final message = 'Native engine initialization failed ($error). '
        'Falling back to offline demo engines.';
    final fallbackSession = AirlineVoiceSession.fromDemo(
      createAirlineDemoSession(scenarios: failedSession.scenarios),
      requestedProfile: VoiceEngineProfile.nativeOnDevice,
      nativeModelConfig: _nativeModelConfig,
      fallbackMessage: message,
    );

    if (!mounted || generation != _bootstrapGeneration) {
      fallbackSession.dispose();
      return;
    }

    _ownsSession = true;
    _session = fallbackSession;
    _eventSubscription =
        fallbackSession.controller.sdk.events.listen(_handleVoiceEvent);

    await fallbackSession.controller.initialize();
    fallbackSession.controller.sdk.setActiveContext(
      ScreenContext(screenId: _activeScreenId),
    );
    if (!mounted || generation != _bootstrapGeneration) {
      return;
    }
    setState(() {
      _statusNote = _readyStatusFor(fallbackSession);
    });
  }

  String _readyStatusFor(AirlineVoiceSession session) {
    if (session.isUsingFallback) {
      return 'Fallback active (offline demo engines)';
    }
    return session.activeProfile == VoiceEngineProfile.nativeOnDevice
        ? 'Ready (native on-device engines)'
        : 'Ready (offline demo engines)';
  }

  void _switchProfile(VoiceEngineProfile profile) {
    if (profile == _requestedProfile) {
      return;
    }

    final generation = ++_bootstrapGeneration;
    final previousSession = _session;
    final ownedPrevious = _ownsSession;
    final oldSubscription = _eventSubscription;
    _eventSubscription = null;
    if (oldSubscription != null) {
      unawaited(oldSubscription.cancel());
    }
    if (ownedPrevious) {
      previousSession.dispose();
    }

    final nextSession = _createSession(profile);
    if (!mounted || generation != _bootstrapGeneration) {
      nextSession.dispose();
      return;
    }

    setState(() {
      _requestedProfile = profile;
      _ownsSession = true;
      _session = nextSession;
      _pendingDraft = null;
      _pendingLowConfidence = null;
      _pendingRejected = null;
      _statusNote = profile == VoiceEngineProfile.nativeOnDevice
          ? 'Initializing native on-device engines...'
          : 'Initializing offline demo engines...';
    });

    _eventSubscription =
        nextSession.controller.sdk.events.listen(_handleVoiceEvent);
    unawaited(_bootstrap(nextSession, generation));
  }

  @override
  void dispose() {
    _bootstrapGeneration++;
    unawaited(_eventSubscription?.cancel());
    if (_ownsSession) {
      _session.dispose();
    }
    super.dispose();
  }

  void _selectScreen(String screenId) {
    setState(() {
      _activeScreenId = screenId;
      _pendingDraft = null;
      _pendingLowConfidence = null;
      _pendingRejected = null;
    });
    _session.controller.sdk.setActiveContext(ScreenContext(screenId: screenId));
  }

  void _handleVoiceEvent(VoiceEvent event) {
    if (!mounted) {
      return;
    }
    switch (event) {
      case VoiceActionDraft():
        setState(() {
          _pendingDraft = event;
          _pendingLowConfidence = null;
          _pendingRejected = null;
          _statusNote = 'Draft ready for review (${event.tool})';
        });
      case VoiceLowConfidence():
        setState(() {
          _pendingDraft = null;
          _pendingLowConfidence = event;
          _pendingRejected = null;
          _statusNote = 'Disambiguation needed for ${event.field}';
        });
      case VoiceRejected():
        setState(() {
          _pendingDraft = null;
          _pendingLowConfidence = null;
          _pendingRejected = event;
          _statusNote = 'Rejected (${event.reason.name})';
        });
      case VoiceStateChanged():
        break;
    }
  }

  Future<void> _runScenario(DemoSampleUtterance scenario) async {
    final selectScenario = _session.setSelectedScenario;
    if (selectScenario == null) {
      setState(() {
        _statusNote = 'Simulated scenarios require demo engines; '
            'use Push-to-Talk in native mode.';
      });
      return;
    }
    if (_session.controller.sdk.state == VoiceSessionState.uninitialized) {
      await _session.controller.initialize();
    }
    selectScenario(scenario);
    if (_activeScreenId != scenario.screenId) {
      _selectScreen(scenario.screenId);
    }
    await _session.controller.sdk.feedPcm(Int16List(16000));
  }

  Future<void> _confirmDraft(
    VoiceActionDraft draft,
    Map<String, Object?> editedArgs,
  ) async {
    final wasEdited = editedArgs.toString() != draft.args.toString();
    await _session.controller.sdk.recordConfirmedDelta(
      module: _activeScreenId,
      rawTranscript: draft.rawTranscript,
      predictedAction: <String, Object?>{
        'tool': draft.tool,
        'args': draft.args,
      },
      actualAction: <String, Object?>{
        'tool': draft.tool,
        'args': editedArgs,
      },
      deltaType: wasEdited ? 'VALUE_CORRECTION' : 'ACCEPTED',
    );
    if (!mounted) {
      return;
    }
    _session.controller.clearLastEvent();
    setState(() {
      _committedActions.insert(
        0,
        CommittedCrewAction(
          tool: draft.tool,
          args: Map<String, Object?>.unmodifiable(editedArgs),
          confirmedAt: DateTime.now().toUtc(),
        ),
      );
      _pendingDraft = null;
      _statusNote = 'Confirmed ${draft.tool} (delta redacted & saved)';
    });
  }

  void _cancelDraft() {
    _session.controller.clearLastEvent();
    setState(() {
      _pendingDraft = null;
      _statusNote = 'Draft cancelled';
    });
  }

  void _selectCandidate(
    VoiceLowConfidence event,
    EntityCandidate candidate,
  ) {
    final updatedArgs = _applyFieldPath(
      event.partialArgs,
      event.field,
      candidate.id,
    );
    final validation = _session.validator.call(
      tool: event.tool,
      args: updatedArgs,
      rawTranscript: event.rawTranscript,
      context: ScreenContext(screenId: _activeScreenId),
    );

    if (validation is ActionValidationRejected) {
      setState(() {
        _pendingLowConfidence = null;
        _pendingRejected = VoiceRejected(
          reason: validation.reason,
          rawTranscript: event.rawTranscript,
          message: validation.message,
        );
      });
      return;
    }

    final warnings = validation is ActionValidationAllowed
        ? validation.warnings
        : const <String>[];
    setState(() {
      _pendingLowConfidence = null;
      _pendingDraft = VoiceActionDraft(
        tool: event.tool,
        args: updatedArgs,
        rawTranscript: event.rawTranscript,
        latency: Duration.zero,
        warnings: warnings,
      );
      _statusNote = 'Resolved ${event.field} to ${candidate.displayLabel}';
    });
  }

  static Map<String, Object?> _applyFieldPath(
    Map<String, Object?> source,
    String path,
    Object? value,
  ) {
    final copy = _deepCopyMap(source);
    final segments = path.split('.');
    Object? cursor = copy;

    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final isLast = i == segments.length - 1;
      final bracketMatch = RegExp(r'^([^\[]+)\[(\d+)\]$').firstMatch(segment);

      if (bracketMatch != null) {
        final key = bracketMatch.group(1)!;
        final index = int.parse(bracketMatch.group(2)!);
        if (cursor is Map<String, Object?>) {
          final list = cursor[key];
          if (list is List<Object?> && index >= 0 && index < list.length) {
            if (isLast) {
              list[index] = value;
            } else {
              cursor = list[index];
            }
          }
        }
      } else if (cursor is Map<String, Object?>) {
        if (isLast) {
          cursor[segment] = value;
        } else {
          cursor = cursor[segment];
        }
      }
    }
    return copy;
  }

  static Map<String, Object?> _deepCopyMap(Map<String, Object?> source) {
    final out = <String, Object?>{};
    for (final entry in source.entries) {
      out[entry.key] = _deepCopyValue(entry.value);
    }
    return out;
  }

  static Object? _deepCopyValue(Object? value) {
    if (value is Map<Object?, Object?>) {
      final out = <String, Object?>{};
      for (final entry in value.entries) {
        out['${entry.key}'] = _deepCopyValue(entry.value);
      }
      return out;
    }
    if (value is List<Object?>) {
      return value.map(_deepCopyValue).toList(growable: true);
    }
    return value;
  }

  Set<String> _warningFieldsFor(VoiceActionDraft draft) {
    if (draft.warnings.isEmpty) {
      return const <String>{};
    }
    return switch (draft.tool) {
      AirlineToolNames.adjustStock => const <String>{'delta'},
      AirlineToolNames.createOrder => const <String>{'orders'},
      _ => const <String>{},
    };
  }

  @override
  Widget build(BuildContext context) {
    final deltas = _session.telemetryStore.deltas;
    return MaterialApp(
      title: 'Airline Crew Voice Demo',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF005B96)),
        useMaterial3: true,
      ),
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Airline Crew Voice Demo'),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  'Engine Profile',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    ChoiceChip(
                      key: const ValueKey<String>('engine_profile_demo'),
                      label: const Text('Demo (Fake)'),
                      selected: _requestedProfile == VoiceEngineProfile.demo,
                      onSelected: (_) =>
                          _switchProfile(VoiceEngineProfile.demo),
                    ),
                    ChoiceChip(
                      key: const ValueKey<String>('engine_profile_native'),
                      label: const Text('Native (On-Device)'),
                      selected: _requestedProfile ==
                          VoiceEngineProfile.nativeOnDevice,
                      onSelected: (_) =>
                          _switchProfile(VoiceEngineProfile.nativeOnDevice),
                    ),
                  ],
                ),
                if (_session.fallbackMessage != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Card(
                    key: const ValueKey<String>('native_fallback_banner'),
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    child: ListTile(
                      dense: true,
                      leading: Icon(
                        Icons.warning_amber_rounded,
                        color:
                            Theme.of(context).colorScheme.onTertiaryContainer,
                      ),
                      title: Text(
                        _session.fallbackMessage!,
                        style: TextStyle(
                          color:
                              Theme.of(context).colorScheme.onTertiaryContainer,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  'Active Screen',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final screenId in AirlineScreenIds.all)
                      ChoiceChip(
                        key: ValueKey<String>('screen_chip_$screenId'),
                        label: Text(screenId),
                        selected: _activeScreenId == screenId,
                        onSelected: (_) => _selectScreen(screenId),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  _statusNote,
                  key: const ValueKey<String>('demo_status_text'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                Center(
                  child: PushToTalkButton(controller: _session.controller),
                ),
                const SizedBox(height: 16),
                Text(
                  'Simulate Offline Utterance',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final scenario in _session.scenarios)
                      ActionChip(
                        key: ValueKey<String>('scenario_chip_${scenario.id}'),
                        label: Text(scenario.label),
                        onPressed: _session.setSelectedScenario == null
                            ? null
                            : () => unawaited(_runScenario(scenario)),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_pendingDraft != null)
                  GlanceAndTapDraftSheet(
                    draft: _pendingDraft!,
                    title: 'Confirm ${_pendingDraft!.tool}',
                    warningFields: _warningFieldsFor(_pendingDraft!),
                    onConfirm: (Map<String, Object?> args) {
                      unawaited(_confirmDraft(_pendingDraft!, args));
                    },
                    onCancel: _cancelDraft,
                  ),
                if (_pendingLowConfidence != null)
                  LowConfidenceQuickPickChips.fromEvent(
                    event: _pendingLowConfidence!,
                    onSelected: (EntityCandidate candidate) =>
                        _selectCandidate(_pendingLowConfidence!, candidate),
                  ),
                if (_pendingRejected != null)
                  VoiceRejectedRetryBar.fromEvent(
                    event: _pendingRejected!,
                    onRetry: () {
                      final getSelected = _session.selectedScenario;
                      if (getSelected != null) {
                        unawaited(_runScenario(getSelected()));
                      } else {
                        setState(() {
                          _pendingRejected = null;
                          _statusNote = 'Press and hold Push-to-Talk to retry';
                        });
                      }
                    },
                    onQuickEdit: () {
                      setState(() {
                        _pendingRejected = null;
                        _statusNote = 'Manual quick-edit opened';
                      });
                    },
                  ),
                if (_committedActions.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 16),
                  Text(
                    'Committed Actions (${_committedActions.length})',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  for (final action in _committedActions.take(5))
                    Card(
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.check_circle_outline),
                        title: Text(action.tool),
                        subtitle: Text(action.args.toString()),
                      ),
                    ),
                ],
                if (deltas.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 16),
                  Text(
                    'Redacted Telemetry Deltas (${deltas.length})',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  for (final delta in deltas.reversed.take(5))
                    Card(
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.shield_outlined),
                        title: Text('${delta.module} • ${delta.deltaType}'),
                        subtitle: Text(delta.redactedTranscript),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
