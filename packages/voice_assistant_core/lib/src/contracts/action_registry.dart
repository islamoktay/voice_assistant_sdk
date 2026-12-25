import 'package:meta/meta.dart';

/// Describes a tool/action schema exposed to the router and LLM grammar.
@immutable
class ActionSchema {
  /// Creates an action schema definition.
  const ActionSchema({
    required this.name,
    required this.description,
    required this.parametersSchema,
    this.fastPathPatterns = const <String>[],
    this.entityFields = const <String>[],
  });

  /// Canonical action identifier (e.g., `navigate`, `adjust_stock`).
  final String name;

  /// Short description injected into Schema-in-Prompt (SIP) context.
  final String description;

  /// Constrained JSON Schema describing the action's parameter object.
  final Map<String, Object?> parametersSchema;

  /// Optional regex patterns handled by the Tier-1 deterministic fast path.
  final List<String> fastPathPatterns;

  /// Optional dotted/array field paths (e.g., `item_name`,
  /// `items[].item_name`) resolved via [EntityResolver] before confirmation.
  final List<String> entityFields;
}

/// Represents the currently active host application screen context.
@immutable
class ScreenContext {
  /// Creates an active screen context.
  const ScreenContext({
    required this.screenId,
    this.contextParams = const <String, Object?>{},
  });

  /// Identifier matching a screen registered in [ActionRegistry].
  final String screenId;

  /// Optional runtime parameters (e.g., active `form_id`).
  final Map<String, Object?> contextParams;
}

/// Registry mapping host application screens to their allowed action schemas.
abstract interface class ActionRegistry {
  /// Registers actions scoped to a specific [screenId].
  void registerScreenActions(String screenId, List<ActionSchema> actions);

  /// Registers global actions available on every screen.
  void registerGlobalActions(List<ActionSchema> actions);

  /// Returns global actions combined with actions registered for [screenId].
  List<ActionSchema> actionsForScreen(String screenId);
}

/// Default in-memory implementation of [ActionRegistry].
class InMemoryActionRegistry implements ActionRegistry {
  final List<ActionSchema> _globalActions = <ActionSchema>[];
  final Map<String, List<ActionSchema>> _screenActions =
      <String, List<ActionSchema>>{};

  @override
  void registerScreenActions(String screenId, List<ActionSchema> actions) {
    _screenActions[screenId] = List<ActionSchema>.unmodifiable(actions);
  }

  @override
  void registerGlobalActions(List<ActionSchema> actions) {
    _globalActions
      ..clear()
      ..addAll(actions);
  }

  @override
  List<ActionSchema> actionsForScreen(String screenId) {
    final scoped = _screenActions[screenId] ?? const <ActionSchema>[];
    return List<ActionSchema>.unmodifiable(<ActionSchema>[
      ..._globalActions,
      ...scoped,
    ]);
  }
}
