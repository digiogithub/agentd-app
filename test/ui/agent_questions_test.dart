// The questions of one agent: the badge in its chat header (mailbox
// questions + team asks waiting for the user as owner, hidden at zero) and
// the screen it opens, answering with the Panel's sheet and the Equipo
// owner card; relay scopes without operate only read.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/fakes/sample_data.dart';
import 'package:agentd_app/src/ui/screens/agent_questions_screen.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

AgentSession _session(String name) =>
    sampleSessions(DateTime.now()).where((s) => s.name == name).firstOrNull ?? AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: name, status: AgentStatus.waiting);

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

void main() {
  setUp(setUpUiTests);

  testWidgets('the chat badge counts the mailbox questions of that agent and opens its screen', (tester) async {
    final f = await pumpUi(tester, SessionScreen(session: _session('pando@agentd')), height: 1400);
    await settle(tester);
    final badge = find.byKey(const ValueKey('agent-questions-badge'));
    expect(badge, findsOneWidget);
    expect(find.descendant(of: badge, matching: find.text('1')), findsOneWidget);
    expect(find.bySemanticsLabel('1 pregunta pendiente'), findsOneWidget);

    await _tap(tester, badge);
    expect(find.byType(AgentQuestionsScreen), findsOneWidget);
    expect(find.text('Preguntas de pando@agentd'), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-question-310')), findsOneWidget);

    // Same sheet as the Panel; answering the last one leaves the screen empty.
    await _tap(tester, find.byKey(const ValueKey('agent-question-answer-310')));
    await _tap(tester, find.text('Cambio aparte'));
    expect((f.board.calls.single.session, f.board.calls.single.arg), ('310', 'Cambio aparte'));
    expect(find.byKey(const ValueKey('agent-questions-empty')), findsOneWidget);
    expect(find.byType(AgentQuestionsScreen), findsOneWidget);

    // Back to the chat: no badge at zero.
    await _tap(tester, find.byKey(const ValueKey('agent-questions-chat')));
    await settle(tester, frames: 12); // the route's exit transition
    expect(find.byType(AgentQuestionsScreen), findsNothing);
    expect(find.byType(SessionScreen), findsOneWidget);
    expect(badge, findsNothing);
  });

  testWidgets('no badge for an agent without questions', (tester) async {
    await pumpUi(tester, SessionScreen(session: _session('codex@api')), height: 1400);
    await settle(tester);
    expect(find.byKey(const ValueKey('agent-questions-badge')), findsNothing);
  });

  testWidgets('team asks of that session waiting for me as owner: confirm from the screen', (tester) async {
    final f = await pumpUi(tester, SessionScreen(session: _session('claude@agentd')), height: 1800);
    await settle(tester);
    final badge = find.byKey(const ValueKey('agent-questions-badge'));
    // a18 (pending_owner) and a19 (pending_owner_pre); a17 is ana's, to review.
    expect(find.descendant(of: badge, matching: find.text('2')), findsOneWidget);
    await _tap(tester, badge);
    expect(find.byKey(const ValueKey('ask-owner-a18')), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-owner-a19')), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-review-a17')), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('ask-instruction-a18')), 'Hazlo en staging primero');
    await _tap(tester, find.byKey(const ValueKey('ask-confirm-a18')));
    expect(find.text('¿Confirmar la respuesta?'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('team-dialog-confirm')));
    expect([for (final c in f.team.calls) if (c.method == 'confirm') '${c.arg}'], ['a18:confirm:Hazlo en staging primero']);
    expect(find.byKey(const ValueKey('ask-owner-a18')), findsNothing);
    expect(find.byKey(const ValueKey('ask-owner-a19')), findsOneWidget);
  });

  testWidgets('a relay device without operate only reads', (tester) async {
    final f = Fakes();
    await f.hosts.save(
      const HostConfig(
        id: 'estudio',
        name: 'estudio',
        host: 'relay.example',
        port: 0,
        user: '',
        transport: HostTransport.relay,
        relay: RelayHostInfo(relayUrl: 'https://relay.example', route: 'r', hostKey: 'k', deviceId: 'd', scope: RelayScope.view, kind: 'owner'),
      ),
    );
    await pumpUi(tester, SessionScreen(session: _session('claude@agentd')), fakes: f, height: 1800);
    await settle(tester);
    await _tap(tester, find.byKey(const ValueKey('agent-questions-badge')));
    expect(find.byKey(const ValueKey('ask-owner-a18')), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-confirm-a18')), findsNothing);
  });
}
