import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

import '../domain/airline_action_registry.dart';
import 'demo_voice_engines.dart';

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
    super.key,
  });

  /// Optional injected session for tests; created automatically when omitted.
  final AirlineDemoSession? session;

  @override
  State<AirlineCrewDemoApp> createState() => _AirlineCrewDemoAppState();
}

class _AirlineCrewDemoAppState extends State<AirlineCrewDemoApp> {
  late final AirlineDemoSession _session;
  late final bool _ownsSession;
  StreamSubscription<VoiceEvent>? _eventSubscription;

  String _activeScreenId = AirlineScreenIds.home;
  VoiceActionDraft? _pendingDraft;
  VoiceLowConfidence? _pendingLowConfidence;
  VoiceRejected? _pendingRejected;
  final List<CommittedCrewAction> _committedActions = <CommittedCrewAction>[];
  String _statusNote = 'Initializing offline voice session...';

  @override
  void initState() {
    super.initState();
    _ownsSession = widget.session == null;
    _session = widget.session ?? createAirlineDemoSession();

    _eventSubscription =
        _session.controller.sdk.events.listen(_handleVoiceEvent);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    await _session.controller.initialize();
    _session.controller.sdk.setActiveContext(
      ScreenContext(screenId: _activeScreenId),
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _statusNote = 'Ready (offline demo engines)';
    });
  }

  @override
  void dispose() {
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
    if (_session.controller.sdk.state == VoiceSessionState.uninitialized) {
      await _session.controller.initialize();
    }
    _session.setSelectedScenario(scenario);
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
                        onPressed: () => unawaited(_runScenario(scenario)),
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
                    onRetry: () =>
                        unawaited(_runScenario(_session.selectedScenario())),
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
