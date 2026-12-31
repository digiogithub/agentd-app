// The questions icon outside the chat: on the cards of the Agents list
// (opens the Panel with that agent's questions first) and in the review of
// news (opens the full session).

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/app.dart';
import 'package:agentd_app/src/ui/screens/agents_screen.dart';
import 'package:agentd_app/src/ui/screens/panel_screen.dart';
import 'package:agentd_app/src/ui/screens/review_screen.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

BoardSession _asking(String host, String name, List<int> ids) => BoardSession(
  hostId: host,
  name: name,
  status: AgentStatus.idle,
  questions: [for (final id in ids) AgentQuestion(id: id, body: 'Pregunta $id', options: const ['Sí', 'No'], createdAt: DateTime.now())],
);

Finder _icon(String key) => find.byKey(ValueKey('questions-$key'));

void main() {
  setUp(setUpUiTests);

  testWidgets('only agents with open questions show the icon', (tester) async {
    await pumpUi(tester, const Scaffold(body: AgentsScreen()), height: 2000);
    await settle(tester);
    expect(_icon('estudio/agentd/pando@agentd'), findsOneWidget);
    expect(find.bySemanticsLabel('1 pregunta pendiente: responder en el Panel'), findsOneWidget);
    expect(_icon('vps-hetzner/agentd/codex@api'), findsNothing);
    expect(tester.getSize(_icon('estudio/agentd/pando@agentd')).height, greaterThanOrEqualTo(44));
  });

  testWidgets('every kind of card shows it', (tester) async {
    final f = Fakes();
    f.board.set(HostBoard(hostId: 'estudio', sessions: [_asking('estudio', 'claude@webapp', [1]), _asking('estudio', 'claude@docs', [2])]));
    f.board.set(HostBoard(hostId: 'vps-hetzner', sessions: [_asking('vps-hetzner', 'codex@api', [3])]));
    await pumpUi(tester, const Scaffold(body: AgentsScreen()), fakes: f, height: 2000);
    await settle(tester);
    for (final k in ['estudio/agentd/claude@webapp', 'estudio/agentd/claude@docs', 'vps-hetzner/agentd/codex@api']) {
      expect(_icon(k), findsOneWidget, reason: k);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the icon opens the Panel with all the questions of that agent first', (tester) async {
    final f = Fakes();
    f.board.set(
      HostBoard(hostId: 'estudio', sessions: [_asking('estudio', 'claude@webapp', [1, 2]), _asking('estudio', 'claude@docs', [3, 4, 5])]),
    );
    await pumpUi(tester, const AppShell(), fakes: f, height: 2400);
    await settle(tester);
    // The Panel is filtered to another host: the icon shows every host again.
    await tester.tap(find.byKey(const ValueKey('panel-host')));
    await settle(tester, frames: 12);
    await tester.tap(find.text('vps-hetzner').last);
    await settle(tester, frames: 12);
    expect(find.byKey(const ValueKey('panel-question-estudio-3')), findsNothing);

    await tester.tap(find.bySemanticsLabel('Agentes'));
    await settle(tester);
    await tester.tap(_icon('estudio/agentd/claude@docs'));
    await settle(tester);
    expect(find.byType(SessionScreen), findsNothing);
    expect(find.byType(PanelScreen).hitTestable(), findsOneWidget);
    for (final id in [3, 4, 5]) {
      expect(find.byKey(ValueKey('panel-question-estudio-$id')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('panel-question-estudio-1')), findsNothing);

    await tester.tap(find.descendant(of: find.byKey(const ValueKey('panel-question-estudio-3')), matching: find.text('Responder')));
    await settle(tester, frames: 12);
    await tester.tap(find.text('Sí').last);
    await settle(tester, frames: 12);
    expect((f.board.calls.single.session, f.board.calls.single.arg), ('3', 'Sí'));

    // Changing tab forgets the agent: the usual order is back.
    await tester.tap(find.bySemanticsLabel('Agentes'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Panel'));
    await settle(tester);
    expect(find.byKey(const ValueKey('panel-question-estudio-4')).evaluate().length + find.byKey(const ValueKey('panel-question-estudio-1')).evaluate().length, greaterThan(0));
    expect(find.byKey(const ValueKey('panel-question-estudio-5')), findsNothing);
  });

  testWidgets('review: the card of an agent with questions opens its full session', (tester) async {
    final f = Fakes();
    f.board.set(HostBoard(hostId: 'estudio', sessions: [_asking('estudio', 'claude@webapp', [1, 2])]));
    await pumpUi(tester, const Scaffold(body: AgentsScreen()), fakes: f);
    await tester.tap(find.byKey(const ValueKey('review-banner')));
    await settle(tester, frames: 12);
    final strip = find.byKey(const ValueKey('review-questions'));
    expect(find.descendant(of: strip, matching: find.text('2 preguntas pendientes')), findsOneWidget);

    // The next agent has none.
    await tester.tap(find.byKey(const ValueKey('review-next')));
    await settle(tester, frames: 12);
    expect(strip, findsNothing);
    await tester.fling(find.byKey(const ValueKey('review-pages')), const Offset(300, 0), 1000);
    await settle(tester, frames: 12);

    await tester.tap(strip);
    await settle(tester, frames: 12);
    expect(find.byType(SessionScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-questions-badge')), findsOneWidget);
    expect(find.byType(ReviewScreen, skipOffstage: false), findsOneWidget);
  });
}
