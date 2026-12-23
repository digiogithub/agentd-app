import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/fakes/sample_data.dart';
import 'package:agentd_app/src/ui/format.dart';
import 'package:agentd_app/src/ui/screens/agents_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

String _title(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('review-title'))).data!;
String _subtitle(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('review-subtitle'))).data!;

Future<void> _openReview(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('review-banner')));
  await settle(tester, frames: 12);
}

void main() {
  setUp(setUpUiTests);

  test('reviewQueue: waiting first, then newest; no working, terminal or exited sessions', () {
    final now = DateTime.now();
    final all = [
      ...sampleSessions(now),
      AgentSession(hostId: 'h', source: SessionSource.agentd, name: 'old@x', status: AgentStatus.exited, attention: true, updatedAt: now),
      AgentSession(hostId: 'h', source: SessionSource.agentd, name: 'fresh@x', status: AgentStatus.idle, attention: true, updatedAt: now),
      AgentSession(hostId: 'h', source: SessionSource.zellij, name: 'z', status: AgentStatus.idle, attention: true, updatedAt: now),
    ];
    expect(reviewQueue(all).map((s) => s.name), ['claude@webapp', 'codex@api', 'fresh@x', 'claude@docs']);
  });

  testWidgets('banner counts the agents with news and opens the cards', (tester) async {
    await pumpUi(tester, const Scaffold(body: AgentsScreen()));
    expect(find.text('Revisar novedades · 3'), findsOneWidget);
    expect(find.text('claude@webapp, codex@api y 1 más'), findsOneWidget);

    await _openReview(tester);
    expect(_title(tester), 'claude@webapp');
    expect(_subtitle(tester), startsWith('1 de 3 · estudio · ~/src/webapp'));
  });

  testWidgets('swipe and Siguiente move through the agents and mark them read', (tester) async {
    final f = await pumpUi(tester, const Scaffold(body: AgentsScreen()));
    await _openReview(tester);

    // The first card opened its view: the daemon flag is acknowledged.
    expect(f.sessions.byKey('estudio/agentd/claude@docs')!.attention, isTrue);

    await tester.fling(find.byKey(const ValueKey('review-pages')), const Offset(-300, 0), 1000);
    await settle(tester, frames: 12);
    expect(_title(tester), 'codex@api');
    expect(_subtitle(tester), startsWith('2 de 3'));
    // Its question is on the card, ready to answer.
    expect(find.text('Migrar ahora con una migración reversible'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('review-next')));
    await settle(tester, frames: 12);
    expect(_title(tester), 'claude@docs');
    expect(f.sessions.byKey('estudio/agentd/claude@docs')!.attention, isFalse);
    expect(f.sessions.byKey('vps-hetzner/agentd/codex@api')!.attention, isFalse);

    await tester.tap(find.byKey(const ValueKey('review-next')));
    await settle(tester, frames: 12);
    expect(_title(tester), 'Todo revisado');
    expect(find.text('Has revisado 3 agentes'), findsOneWidget);
    expect(find.byKey(const ValueKey('review-next')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('review-back')));
    await settle(tester, frames: 12);
    expect(find.text('Agentes'), findsOneWidget);
    // Read: only the two waiting for an answer are left.
    expect(find.text('Revisar novedades · 2'), findsOneWidget);
  });

  testWidgets('an agent with news during the review is queued at the end', (tester) async {
    final f = await pumpUi(tester, const Scaffold(body: AgentsScreen()));
    await _openReview(tester);
    f.sessions.put(
      AgentSession(
        hostId: 'estudio',
        source: SessionSource.agentd,
        name: 'pando@agentd',
        harness: 'pando',
        project: 'agentd',
        status: AgentStatus.idle,
        attention: true,
        cwd: '~/src/agentd',
        updatedAt: DateTime.now(),
      ),
    );
    await settle(tester);
    expect(_subtitle(tester), startsWith('1 de 4'));
  });

  testWidgets('Abrir sesión opens the full session screen', (tester) async {
    await pumpUi(tester, const Scaffold(body: AgentsScreen()));
    await _openReview(tester);
    await tester.tap(find.byKey(const ValueKey('review-open')));
    await settle(tester, frames: 12);
    expect(find.text('Terminal'), findsOneWidget);
  });
}
