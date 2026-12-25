import 'package:airline_crew_demo/demo/airline_crew_demo_app.dart';
import 'package:airline_crew_demo/demo/demo_voice_engines.dart';
import 'package:airline_crew_demo/domain/airline_action_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

void main() {
  testWidgets(
      'high-quantity stock draft shows warning, requires explicit Confirm, '
      'and records telemetry delta', (WidgetTester tester) async {
    final session = createAirlineDemoSession();
    addTearDown(session.dispose);

    await tester.pumpWidget(AirlineCrewDemoApp(session: session));
    await tester.pumpAndSettle();

    expect(find.byType(PushToTalkButton), findsOneWidget);

    final highQtyChip =
        find.byKey(const ValueKey<String>('scenario_chip_stock_high_qty'));
    await tester.ensureVisible(highQtyChip);
    await tester.pumpAndSettle();
    await tester.tap(highQtyChip);
    await tester.pumpAndSettle();

    expect(find.byType(GlanceAndTapDraftSheet), findsOneWidget);
    expect(find.textContaining('exceeds 20'), findsOneWidget);
    // Must not auto-commit prior to explicit Confirm tap.
    expect(find.textContaining('Committed Actions'), findsNothing);
    expect(session.telemetryStore.deltas, isEmpty);

    final confirmButton = find.text('Confirm');
    await tester.ensureVisible(confirmButton);
    await tester.pumpAndSettle();
    await tester.tap(confirmButton);
    await tester.pumpAndSettle();

    expect(find.byType(GlanceAndTapDraftSheet), findsNothing);
    expect(find.text('Committed Actions (1)'), findsOneWidget);
    expect(session.telemetryStore.deltas, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await session.controller.sdk.handleMemoryPressure();
  });

  testWidgets(
      'ambiguous SKU renders LowConfidenceQuickPickChips and promotes tap '
      'to GlanceAndTapDraftSheet', (WidgetTester tester) async {
    final session = createAirlineDemoSession(skuHighConfidenceThreshold: 0.99);
    addTearDown(session.dispose);

    await tester.pumpWidget(AirlineCrewDemoApp(session: session));
    await tester.pumpAndSettle();

    final ambiguousChip =
        find.byKey(const ValueKey<String>('scenario_chip_order_ambiguous_sku'));
    await tester.ensureVisible(ambiguousChip);
    await tester.pumpAndSettle();
    await tester.tap(ambiguousChip);
    await tester.pumpAndSettle();

    expect(find.byType(LowConfidenceQuickPickChips), findsOneWidget);
    final chips = find.byType(ActionChip);
    expect(chips, findsWidgets);

    // Tap the first quick-pick chip inside LowConfidenceQuickPickChips.
    final quickPickChip = find.descendant(
      of: find.byType(LowConfidenceQuickPickChips),
      matching: find.byType(ActionChip),
    );
    await tester.ensureVisible(quickPickChip.first);
    await tester.pumpAndSettle();
    await tester.tap(quickPickChip.first);
    await tester.pumpAndSettle();

    expect(find.byType(LowConfidenceQuickPickChips), findsNothing);
    expect(find.byType(GlanceAndTapDraftSheet), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await session.controller.sdk.handleMemoryPressure();
  });

  testWidgets('out-of-domain utterance renders VoiceRejectedRetryBar',
      (WidgetTester tester) async {
    final session = createAirlineDemoSession();
    addTearDown(session.dispose);

    await tester.pumpWidget(AirlineCrewDemoApp(session: session));
    await tester.pumpAndSettle();

    final outOfDomainChip =
        find.byKey(const ValueKey<String>('scenario_chip_out_of_domain'));
    await tester.ensureVisible(outOfDomainChip);
    await tester.pumpAndSettle();
    await tester.tap(outOfDomainChip);
    await tester.pumpAndSettle();

    expect(find.byType(VoiceRejectedRetryBar), findsOneWidget);
    expect(find.textContaining("Yarın İstanbul'da hava nasıl olacak?"),
        findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Quick Edit'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await session.controller.sdk.handleMemoryPressure();
  });

  testWidgets('screen chips update active context on SDK',
      (WidgetTester tester) async {
    final session = createAirlineDemoSession();
    addTearDown(session.dispose);

    await tester.pumpWidget(AirlineCrewDemoApp(session: session));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('screen_chip_cabin_log')),
    );
    await tester.pumpAndSettle();

    expect(
      session.controller.sdk.activeContext?.screenId,
      equals(AirlineScreenIds.cabinLog),
    );
  });
}
