import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_assistant_flutter/voice_assistant_flutter.dart';

Widget _wrap(Widget child, {ThemeData? theme}) {
  return MaterialApp(
    theme: theme,
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

void main() {
  group('GlanceAndTapDraftSheet', () {
    testWidgets('displays tool, transcript, warnings, and never auto-commits',
        (tester) async {
      var confirmCalls = 0;
      var cancelCalls = 0;
      const draft = VoiceActionDraft(
        tool: 'adjust_stock',
        args: <String, Object?>{
          'item': 'Water',
          'quantity': 25,
          'urgent': false,
        },
        rawTranscript: 'Add twenty five water urgent false',
        latency: Duration(milliseconds: 420),
        warnings: <String>['High quantity (> 20) requires review'],
      );

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: draft,
            fieldLabels: const <String, String>{
              'item': 'Item',
              'quantity': 'Quantity',
              'urgent': 'Urgent',
            },
            warningFields: const <String>{'quantity'},
            onConfirm: (_) => confirmCalls++,
            onCancel: () => cancelCalls++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('adjust_stock'), findsOneWidget);
      expect(
        find.text('"Add twenty five water urgent false"'),
        findsOneWidget,
      );
      expect(
        find.text('• High quantity (> 20) requires review'),
        findsOneWidget,
      );
      expect(find.text('Please double-check this value'), findsOneWidget);
      expect(find.text('Confirm'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(confirmCalls, equals(0));
      expect(cancelCalls, equals(0));
    });

    testWidgets('submits edited args with preserved types on explicit Confirm',
        (tester) async {
      Map<String, Object?>? confirmedArgs;
      const draft = VoiceActionDraft(
        tool: 'update_item',
        args: <String, Object?>{
          'label': 'Tea',
          'count': 3,
          'ratio': 1.5,
          'enabled': false,
        },
        rawTranscript: 'Update tea count 3',
        latency: Duration(milliseconds: 200),
      );

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: draft,
            onConfirm: (args) => confirmedArgs = args,
            onCancel: () {},
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('draft_field_label')),
        'Green Tea',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('draft_field_count')),
        '7',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('draft_field_ratio')),
        '2.25',
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('draft_field_enabled')),
      );
      await tester.pump();

      expect(confirmedArgs, isNull);

      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pump();

      expect(
        confirmedArgs,
        equals(<String, Object?>{
          'label': 'Green Tea',
          'count': 7,
          'ratio': 2.25,
          'enabled': true,
        }),
      );
    });

    testWidgets('blocks Confirm on invalid integer input and calls Cancel',
        (tester) async {
      var confirmCalls = 0;
      var cancelCalls = 0;
      const draft = VoiceActionDraft(
        tool: 'update_count',
        args: <String, Object?>{'count': 5},
        rawTranscript: 'Set count 5',
        latency: Duration(milliseconds: 100),
      );

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: draft,
            onConfirm: (_) => confirmCalls++,
            onCancel: () => cancelCalls++,
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('draft_field_count')),
        'not-a-number',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pump();

      expect(find.text('Enter a valid whole number'), findsOneWidget);
      expect(confirmCalls, equals(0));

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await tester.pump();

      expect(cancelCalls, equals(1));
    });

    testWidgets('handles empty args and exposes accessibility semantics',
        (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        Map<String, Object?>? confirmedArgs;
        const draft = VoiceActionDraft(
          tool: 'refresh_view',
          args: <String, Object?>{},
          rawTranscript: 'Refresh',
          latency: Duration(milliseconds: 90),
        );

        await tester.pumpWidget(
          _wrap(
            GlanceAndTapDraftSheet(
              draft: draft,
              onConfirm: (args) => confirmedArgs = args,
              onCancel: () {},
            ),
            theme: ThemeData.dark(),
          ),
        );

        expect(find.text('No editable parameters'), findsOneWidget);
        expect(find.bySemanticsLabel('Confirm'), findsOneWidget);
        expect(find.bySemanticsLabel('Cancel'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
        await tester.pump();
        expect(confirmedArgs, isEmpty);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('resets fields when a new draft instance is provided',
        (tester) async {
      const firstDraft = VoiceActionDraft(
        tool: 'set_note',
        args: <String, Object?>{'note': 'First'},
        rawTranscript: 'First',
        latency: Duration(milliseconds: 100),
      );
      const secondDraft = VoiceActionDraft(
        tool: 'set_note',
        args: <String, Object?>{'note': 'Second'},
        rawTranscript: 'Second',
        latency: Duration(milliseconds: 120),
      );

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: firstDraft,
            onConfirm: (_) {},
            onCancel: () {},
          ),
        ),
      );
      expect(find.text('First'), findsOneWidget);

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: secondDraft,
            onConfirm: (_) {},
            onCancel: () {},
          ),
        ),
      );
      expect(find.text('Second'), findsOneWidget);
      expect(find.text('First'), findsNothing);
    });

    testWidgets(
        'supports custom fieldBuilder updating nested List/Map args on onConfirm',
        (tester) async {
      Map<String, Object?>? confirmedArgs;
      const draft = VoiceActionDraft(
        tool: 'batch_update',
        args: <String, Object?>{
          'note': 'Initial',
          'items': <Object?>[
            <String, Object?>{'id': 'A1', 'qty': 1},
          ],
          'meta': <String, Object?>{'priority': 'normal'},
        },
        rawTranscript: 'Update A1 to 3 high priority',
        latency: Duration(milliseconds: 180),
      );

      Widget? builder(
        BuildContext context,
        String fieldKey,
        Object? value,
        ValueChanged<Object?> onChanged,
      ) {
        if (fieldKey == 'items') {
          final list = value! as List<Object?>;
          return ElevatedButton(
            key: const ValueKey<String>('custom_items_editor'),
            onPressed: () {
              final next = <Object?>[
                ...list,
                <String, Object?>{'id': 'B2', 'qty': 3},
              ];
              onChanged(next);
            },
            child: Text('Items: ${list.length}'),
          );
        }
        if (fieldKey == 'meta') {
          final map = value! as Map<String, Object?>;
          return ElevatedButton(
            key: const ValueKey<String>('custom_meta_editor'),
            onPressed: () {
              onChanged(<String, Object?>{
                ...map,
                'priority': 'high',
                'tags': <String>['reviewed'],
              });
            },
            child: Text('Priority: ${map['priority']}'),
          );
        }
        return null;
      }

      expect(builder, isA<DraftFieldBuilder>());

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: draft,
            fieldBuilder: builder,
            onConfirm: (args) => confirmedArgs = args,
            onCancel: () {},
          ),
        ),
      );

      // Default editor is still used for keys where fieldBuilder returns null.
      expect(
        find.byKey(const ValueKey<String>('draft_field_note')),
        findsOneWidget,
      );
      expect(find.text('Items: 1'), findsOneWidget);
      expect(find.text('Priority: normal'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey<String>('draft_field_note')),
        'Edited note',
      );
      await tester
          .tap(find.byKey(const ValueKey<String>('custom_items_editor')));
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey<String>('custom_meta_editor')));
      await tester.pump();

      expect(find.text('Items: 2'), findsOneWidget);
      expect(find.text('Priority: high'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pump();

      expect(
        confirmedArgs,
        equals(<String, Object?>{
          'note': 'Edited note',
          'items': <Object?>[
            <String, Object?>{'id': 'A1', 'qty': 1},
            <String, Object?>{'id': 'B2', 'qty': 3},
          ],
          'meta': <String, Object?>{
            'priority': 'high',
            'tags': <String>['reviewed'],
          },
        }),
      );
    });

    testWidgets(
        'custom fieldBuilder emits explicit null when cleared via onChanged',
        (tester) async {
      Map<String, Object?>? confirmedArgs;
      const draft = VoiceActionDraft(
        tool: 'set_location',
        args: <String, Object?>{'zone': 'North'},
        rawTranscript: 'Clear zone',
        latency: Duration(milliseconds: 110),
      );

      await tester.pumpWidget(
        _wrap(
          GlanceAndTapDraftSheet(
            draft: draft,
            fieldBuilder: (context, fieldKey, value, onChanged) {
              if (fieldKey == 'zone') {
                return TextButton(
                  key: const ValueKey<String>('clear_zone'),
                  onPressed: () => onChanged(null),
                  child: Text('Zone: ${value ?? 'none'}'),
                );
              }
              return null;
            },
            onConfirm: (args) => confirmedArgs = args,
            onCancel: () {},
          ),
        ),
      );

      expect(find.text('Zone: North'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('clear_zone')));
      await tester.pump();
      expect(find.text('Zone: none'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pump();

      expect(confirmedArgs, equals(<String, Object?>{'zone': null}));
    });
  });

  group('LowConfidenceQuickPickChips', () {
    testWidgets('renders at most top 3 chips and invokes onSelected',
        (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        EntityCandidate? selected;
        const candidates = <EntityCandidate>[
          EntityCandidate(
            id: 'ITEM_A',
            displayLabel: 'Sparkling Water',
            confidence: 0.72,
          ),
          EntityCandidate(
            id: 'ITEM_B',
            displayLabel: 'Still Water',
            confidence: 0.65,
          ),
          EntityCandidate(
            id: 'ITEM_C',
            displayLabel: 'Mineral Water',
            confidence: 0.54,
          ),
          EntityCandidate(
            id: 'ITEM_D',
            displayLabel: 'Tonic Water',
            confidence: 0.31,
          ),
        ];

        await tester.pumpWidget(
          _wrap(
            LowConfidenceQuickPickChips.fromEvent(
              event: const VoiceLowConfidence(
                tool: 'adjust_stock',
                field: 'item_name',
                partialArgs: <String, Object?>{'quantity': 2},
                candidates: candidates,
                rawTranscript: 'Two water',
              ),
              fieldLabel: 'Item name',
              onSelected: (candidate) => selected = candidate,
            ),
          ),
        );

        expect(find.text('Item name'), findsOneWidget);
        expect(find.text('"Two water"'), findsOneWidget);
        expect(find.text('Sparkling Water (72%)'), findsOneWidget);
        expect(find.text('Still Water (65%)'), findsOneWidget);
        expect(find.text('Mineral Water (54%)'), findsOneWidget);
        expect(find.text('Tonic Water (31%)'), findsNothing);

        expect(
          find.bySemanticsLabel('Still Water, 65 percent confidence'),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('quick_pick_chip_ITEM_B')),
        );
        await tester.pump();

        expect(selected?.id, equals('ITEM_B'));
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('shows empty state when no candidates exist', (tester) async {
      await tester.pumpWidget(
        _wrap(
          LowConfidenceQuickPickChips(
            field: 'category',
            candidates: const <EntityCandidate>[],
            onSelected: (_) {},
          ),
          theme: ThemeData.dark(),
        ),
      );

      expect(find.text('category'), findsOneWidget);
      expect(find.text('No suggestions available'), findsOneWidget);
    });
  });

  group('VoiceRejectedRetryBar', () {
    testWidgets('displays transcript and triggers Retry and Quick Edit',
        (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var retryCalls = 0;
        var quickEditCalls = 0;

        await tester.pumpWidget(
          _wrap(
            VoiceRejectedRetryBar.fromEvent(
              event: const VoiceRejected(
                reason: VoiceRejectionReason.outOfDomain,
                rawTranscript: 'Play some music',
              ),
              onRetry: () => retryCalls++,
              onQuickEdit: () => quickEditCalls++,
            ),
          ),
        );

        expect(find.text('Command not available on this view'), findsOneWidget);
        expect(find.text('"Play some music"'), findsOneWidget);
        expect(find.bySemanticsLabel('Retry'), findsOneWidget);
        expect(find.bySemanticsLabel('Quick Edit'), findsOneWidget);

        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(retryCalls, equals(1));

        await tester.tap(find.text('Quick Edit'));
        await tester.pump();
        expect(quickEditCalls, equals(1));
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('shows placeholder for empty transcript and custom message',
        (tester) async {
      await tester.pumpWidget(
        _wrap(
          VoiceRejectedRetryBar(
            rawTranscript: '   ',
            reason: VoiceRejectionReason.audioInterrupted,
            message: 'Microphone focus lost',
            onRetry: () {},
            onQuickEdit: () {},
          ),
        ),
      );

      expect(find.text('Microphone focus lost'), findsOneWidget);
      expect(find.text('No speech recognized'), findsOneWidget);
      expect(find.byIcon(Icons.mic_off_outlined), findsOneWidget);
    });
  });
}
