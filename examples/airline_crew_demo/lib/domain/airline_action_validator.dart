import 'package:voice_assistant_core/voice_assistant_core.dart';

import 'airline_action_registry.dart';

/// Host-side validator enforcing aircraft seat layouts, cabin location codes,
/// and high-quantity safety warnings (`> 20` units).
///
/// Kept strictly inside `examples/airline_crew_demo` so the SDK packages remain
/// completely domain-agnostic.
class AirlineActionValidator {
  /// Creates an [AirlineActionValidator] for a narrow-body aircraft layout.
  AirlineActionValidator({
    this.minRow = 1,
    this.maxRow = 32,
    Set<String>? allowedSeatLetters,
    Set<String>? allowedCabinLocations,
    this.highQuantityWarningThreshold = defaultHighQuantityWarningThreshold,
  })  : assert(minRow >= 1 && maxRow >= minRow, 'Invalid aircraft row range'),
        assert(
          highQuantityWarningThreshold > 0,
          'highQuantityWarningThreshold must be positive',
        ),
        allowedSeatLetters = Set<String>.unmodifiable(
          (allowedSeatLetters ?? const <String>{'A', 'B', 'C', 'D', 'E', 'F'})
              .map((String letter) => letter.toUpperCase()),
        ),
        allowedCabinLocations = Set<String>.unmodifiable(
          (allowedCabinLocations ?? AirlineCabinLocations.all.toSet())
              .map((String location) => location.toUpperCase()),
        );

  /// Default quantity threshold above which a Glance-and-Tap warning is shown.
  static const int defaultHighQuantityWarningThreshold = 20;

  static final RegExp _seatFormat = RegExp(r'^([1-9][0-9]*)([A-Za-z])$');

  /// Minimum valid row number on the aircraft.
  final int minRow;

  /// Maximum valid row number on the aircraft.
  final int maxRow;

  /// Valid seat letters per row (uppercase).
  final Set<String> allowedSeatLetters;

  /// Valid cabin location codes (uppercase).
  final Set<String> allowedCabinLocations;

  /// Quantities strictly greater than this threshold emit a review warning.
  final int highQuantityWarningThreshold;

  /// Returns `true` when [seat] refers to a valid seat on this aircraft.
  bool isValidSeat(String seat) {
    final normalized = seat.trim().toUpperCase();
    final match = _seatFormat.firstMatch(normalized);
    if (match == null) {
      return false;
    }
    final row = int.tryParse(match.group(1)!);
    final letter = match.group(2)!;
    if (row == null || row < minRow || row > maxRow) {
      return false;
    }
    return allowedSeatLetters.contains(letter);
  }

  /// Returns `true` when [location] is a recognized cabin location code.
  bool isValidCabinLocation(String location) =>
      allowedCabinLocations.contains(location.trim().toUpperCase());

  /// Validates an airline draft action prior to Glance-and-Tap confirmation.
  ActionValidationResult call({
    required String tool,
    required Map<String, Object?> args,
    required String rawTranscript,
    ScreenContext? context,
  }) {
    return switch (tool) {
      AirlineToolNames.navigate => _validateNavigate(args),
      AirlineToolNames.adjustStock => _validateAdjustStock(args),
      AirlineToolNames.createOrder => _validateCreateOrder(args),
      AirlineToolNames.fillFormField => _validateFillFormField(args),
      _ => const ActionValidationResult.allow(),
    };
  }

  ActionValidationResult _validateNavigate(Map<String, Object?> args) {
    final rawSeat = args['seat'];
    if (rawSeat is String && rawSeat.trim().isNotEmpty) {
      if (!isValidSeat(rawSeat)) {
        return ActionValidationResult.reject(
          reason: VoiceRejectionReason.outOfDomain,
          message: 'Seat "${rawSeat.toUpperCase()}" does not exist on this '
              'aircraft ($minRow–$maxRow '
              '${allowedSeatLetters.join('/')}).',
        );
      }
    }
    return const ActionValidationResult.allow();
  }

  ActionValidationResult _validateAdjustStock(Map<String, Object?> args) {
    final rawDelta = args['delta'];
    if (rawDelta is! int || rawDelta == 0) {
      return const ActionValidationResult.reject(
        reason: VoiceRejectionReason.ambiguous,
        message: 'Stock adjustment delta must be a non-zero whole number.',
      );
    }

    final warnings = <String>[];
    if (rawDelta.abs() > highQuantityWarningThreshold) {
      warnings.add(
        'High quantity adjustment (${rawDelta > 0 ? '+' : ''}$rawDelta) '
        'exceeds $highQuantityWarningThreshold units — please double-check.',
      );
    }
    return ActionValidationResult.allow(warnings: warnings);
  }

  ActionValidationResult _validateCreateOrder(Map<String, Object?> args) {
    final rawOrders = args['orders'];
    if (rawOrders is! List<Object?> || rawOrders.isEmpty) {
      return const ActionValidationResult.reject(
        reason: VoiceRejectionReason.ambiguous,
        message: 'Order must contain at least one seat assignment.',
      );
    }

    final warnings = <String>[];
    var totalQuantity = 0;

    for (var i = 0; i < rawOrders.length; i++) {
      final orderEntry = rawOrders[i];
      if (orderEntry is! Map<Object?, Object?>) {
        return ActionValidationResult.reject(
          reason: VoiceRejectionReason.ambiguous,
          message: 'Malformed order entry at index $i.',
        );
      }

      final rawSeat = orderEntry['seat'];
      if (rawSeat is! String || !isValidSeat(rawSeat)) {
        return ActionValidationResult.reject(
          reason: VoiceRejectionReason.outOfDomain,
          message: 'Invalid seat "$rawSeat" on this aircraft '
              '($minRow–$maxRow ${allowedSeatLetters.join('/')}).',
        );
      }

      final seatDisplay = rawSeat.trim().toUpperCase();
      final rawItems = orderEntry['items'];
      if (rawItems is! List<Object?> || rawItems.isEmpty) {
        return ActionValidationResult.reject(
          reason: VoiceRejectionReason.ambiguous,
          message: 'Seat $seatDisplay order has no items.',
        );
      }

      for (final rawItem in rawItems) {
        if (rawItem is! Map<Object?, Object?>) {
          return ActionValidationResult.reject(
            reason: VoiceRejectionReason.ambiguous,
            message: 'Malformed item entry for seat $seatDisplay.',
          );
        }
        final quantity = rawItem['quantity'];
        if (quantity is! int || quantity < 1) {
          return ActionValidationResult.reject(
            reason: VoiceRejectionReason.ambiguous,
            message: 'Item quantity for seat $seatDisplay must be >= 1.',
          );
        }
        totalQuantity += quantity;
        if (quantity > highQuantityWarningThreshold) {
          final itemName = rawItem['item_name'] ?? 'item';
          warnings.add(
            'High quantity ($quantity× $itemName) for seat $seatDisplay '
            'exceeds $highQuantityWarningThreshold — please double-check.',
          );
        }
      }
    }

    if (totalQuantity > highQuantityWarningThreshold && warnings.isEmpty) {
      warnings.add(
        'Total order quantity ($totalQuantity units) exceeds '
        '$highQuantityWarningThreshold — please double-check.',
      );
    }

    return ActionValidationResult.allow(warnings: warnings);
  }

  ActionValidationResult _validateFillFormField(Map<String, Object?> args) {
    final rawLocation = args['location'];
    if (rawLocation is! String || !isValidCabinLocation(rawLocation)) {
      return ActionValidationResult.reject(
        reason: VoiceRejectionReason.outOfDomain,
        message: 'Unknown cabin location "$rawLocation".',
      );
    }

    final rawField = args['field'];
    final rawValue = args['value'];
    if (rawField is! String ||
        rawField.trim().isEmpty ||
        rawValue is! String ||
        rawValue.trim().isEmpty) {
      return const ActionValidationResult.reject(
        reason: VoiceRejectionReason.ambiguous,
        message: 'Cabin log field and value must not be empty.',
      );
    }

    return const ActionValidationResult.allow();
  }
}
