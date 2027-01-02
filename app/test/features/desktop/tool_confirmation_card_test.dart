// Widget tests for the Phase 3 confirmation card (Aurora Glass
// desktop design): the card shows the tool + full parameters, the
// 60-second countdown ticks down, approve/deny reach the callbacks,
// and expiry locks the card and reports itself — expiry IS a denial
// (decision D3), so nothing may run from an expired card.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liveflow/core/daemon/daemon_client.dart';
import 'package:liveflow/features/desktop/tool_confirmation_card.dart';

void main() {
  ToolConfirmation confirmation(DateTime created) => ToolConfirmation(
        id: 'conf-1',
        tool: 'window_focus',
        riskLevel: 'side_effect_confirm',
        params: const {'title': 'Editor'},
        createdAt: created,
        expiresAt: created.add(const Duration(seconds: 60)),
        status: 'pending',
      );

  testWidgets('card shows tool, params and countdown; buttons call back',
      (tester) async {
    var now = DateTime.parse('2027-01-02T10:00:00.000Z');
    var approved = 0;
    var denied = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolConfirmationCard(
            confirmation: confirmation(now),
            description: 'Bringt ein Fenster in den Vordergrund.',
            nowOverride: () => now,
            onApprove: () async => approved++,
            onDeny: () async => denied++,
          ),
        ),
      ),
    );
    expect(find.text('window_focus'), findsOneWidget);
    expect(find.text('BESTÄTIGUNG NÖTIG'), findsOneWidget);
    expect(find.textContaining('"title": "Editor"'), findsOneWidget);
    expect(find.textContaining('Noch 60 Sekunden'), findsOneWidget);

    now = now.add(const Duration(seconds: 30));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Noch 30 Sekunden'), findsOneWidget);

    await tester.tap(find.text('Ausführen'));
    await tester.pump();
    expect(approved, 1);

    await tester.tap(find.text('Abbrechen'));
    await tester.pump();
    expect(denied, 1);
  });

  testWidgets('an expired card locks its buttons and reports expiry',
      (tester) async {
    var now = DateTime.parse('2027-01-02T10:00:00.000Z');
    var expiredCalls = 0;
    var approved = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolConfirmationCard(
            confirmation: confirmation(now),
            nowOverride: () => now,
            onApprove: () async => approved++,
            onDeny: () async {},
            onExpired: () => expiredCalls++,
          ),
        ),
      ),
    );
    now = now.add(const Duration(seconds: 61));
    await tester.pump(const Duration(milliseconds: 300));
    expect(expiredCalls, 1);
    expect(find.textContaining('Zeit abgelaufen'), findsOneWidget);

    await tester.tap(find.text('Ausführen'));
    await tester.pump();
    expect(approved, 0); // the button is disabled — nothing can run
  });

  testWidgets('a busy card locks both buttons', (tester) async {
    final now = DateTime.parse('2027-01-02T10:00:00.000Z');
    var approved = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ToolConfirmationCard(
            confirmation: confirmation(now),
            busy: true,
            nowOverride: () => now,
            onApprove: () async => approved++,
            onDeny: () async {},
          ),
        ),
      ),
    );
    await tester.tap(find.text('Ausführen'));
    await tester.pump();
    expect(approved, 0);
  });
}
