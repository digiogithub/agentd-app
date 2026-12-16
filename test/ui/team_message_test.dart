// Team messages to the user (board `team_messages`): the Panel card with
// Asignar / Descartar, the assign sheet (joined sessions first, channels for
// one that joins, remembered project channels by default), the Equipo >
// Miembros sections "Agentes del equipo" and "Proyectos recordados", and
// the team_direct push.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/panel_model.dart';
import 'package:agentd_app/src/ui/screens/panel_screen.dart';
import 'package:agentd_app/src/ui/screens/team_message_card.dart';
import 'package:agentd_app/src/ui/screens/team_screen.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _panel = Scaffold(body: PanelScreen());

final _message = TeamMessage(
  hostId: 'estudio',
  id: 41,
  team: 'acme',
  from: 'team:acme/ana/claude@db',
  fromUser: 'ana',
  fromSession: 'claude@db',
  subject: 'Migración 12',
  body: '¿Puede tu agente revisar la migración 12 antes del despliegue?',
  createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
);

/// estudio's board with only [_message] (its questions would come first).
Fakes _withMessage() => Fakes()..board.set(HostBoard(hostId: 'estudio', teamMessages: [_message]));

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

const _joined = AgentSession(
  hostId: 'estudio',
  source: SessionSource.agentd,
  name: 'claude@api',
  status: AgentStatus.idle,
  cwd: '/home/jose/src/api',
  team: TeamJoin(session: 'claude@api', team: 'acme', channels: ['backend'], caps: ['post', 'direct']),
);

void main() {
  setUp(setUpUiTests);

  group('model', () {
    test('team messages wait after the questions, before the menus', () {
      final p = buildPanel(
        boards: [
          HostBoard(
            hostId: 'h',
            sessions: const [BoardSession(hostId: 'h', name: 'a', questions: [AgentQuestion(id: 1, body: '?')])],
            teamMessages: [TeamMessage(hostId: 'h', id: 9, team: 'acme', fromUser: 'ana')],
          ),
          HostBoard(hostId: 'other', available: false, teamMessages: [TeamMessage(hostId: 'other', id: 10, team: 'acme')]),
        ],
        sessions: const [
          AgentSession(hostId: 'h', source: SessionSource.agentd, name: 'b', pending: PendingInteraction(kind: PendingKind.question, question: 'q')),
        ],
      );
      expect(p.waiting.map((w) => '${w.runtimeType}:${w.name}'), ['QuestionWaiting:a', 'TeamMessageWaiting:ana', 'MenuWaiting:b']);
      expect(buildPanel(boards: [HostBoard(hostId: 'h', teamMessages: [_message])], sessions: const [], hostId: 'x').waiting, isEmpty);
    });

    test('assign candidates: running agentd sessions of the host, joined first', () {
      final l = teamAssignCandidates(
        [
          const AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: 'zeta'),
          _joined,
          const AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: 'alfa'),
          const AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: 'gone', status: AgentStatus.exited),
          const AgentSession(hostId: 'estudio', source: SessionSource.zellij, name: 'main'),
          const AgentSession(hostId: 'vps', source: SessionSource.agentd, name: 'far'),
        ],
        hostId: 'estudio',
        team: 'acme',
      );
      expect(l.map((s) => s.name), ['claude@api', 'alfa', 'zeta']);
    });

    test('default channels: the remembered project, else the first readable one', () {
      const s = AgentSession(hostId: 'h', source: SessionSource.agentd, name: 'x', cwd: '/src/web');
      const projects = [TeamProject(dir: '/src/web', team: 'acme', channels: ['releases', 'web'])];
      expect(teamAssignDefaultChannels(s, team: 'acme', projects: projects, readable: const ['backend']), ['releases', 'web']);
      expect(teamAssignDefaultChannels(s, team: 'lab', projects: projects, readable: const ['backend']), ['backend']);
      expect(teamAssignDefaultChannels(s, team: 'acme', projects: null, readable: const []), isEmpty);
      expect(teamChannelReadable(const TeamChannel(name: 'a', members: ['*']), 'jose'), isTrue);
      expect(teamChannelReadable(const TeamChannel(name: 'a', members: ['ana']), 'jose'), isFalse);
      expect(teamChannelReadable(const TeamChannel(name: 'a'), 'jose'), isTrue);
    });
  });

  group('Panel card', () {
    testWidgets('shows the sender, the team and the body as another person\'s text', (tester) async {
      await pumpUi(tester, _panel, fakes: _withMessage(), height: 1600);
      await settle(tester);
      final card = find.byKey(const ValueKey('panel-team-message-estudio-41'));
      expect(card, findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('ana/claude@db', findRichText: true)), findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('Mensaje de equipo')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Equipo acme · texto de ana, no de tus agentes')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Migración 12')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text(_message.body)), findsOneWidget);
    });

    testWidgets('Descartar marks it read and the card goes', (tester) async {
      final f = await pumpUi(tester, _panel, fakes: _withMessage(), height: 1600);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('team-message-dismiss')));
      expect(f.board.calls.map((c) => '${c.method}:${c.session}'), ['dismissTeamMessage:41']);
      expect(find.text('Mensaje descartado'), findsOneWidget);
      expect(find.byKey(const ValueKey('panel-team-message-estudio-41')), findsNothing);
    });

    testWidgets('a refused dismiss keeps the card and says why', (tester) async {
      final f = _withMessage();
      f.board.teamMessageError = const TeamException(TeamFailure.notFound);
      await pumpUi(tester, _panel, fakes: f, height: 1600);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('team-message-dismiss')));
      expect(find.text('Ya no existe: quizá se resolvió desde otro dispositivo'), findsOneWidget);
      expect(find.byKey(const ValueKey('panel-team-message-estudio-41')), findsOneWidget);
    });

    testWidgets('assign to a session already in the team: no channels', (tester) async {
      final f = _withMessage();
      f.sessions.put(_joined);
      await pumpUi(tester, _panel, fakes: f, height: 1600);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('team-message-assign')));
      expect(find.text('Asignar a'), findsOneWidget);
      // Joined sessions first, marked.
      final tiles = find.byWidgetPredicate((w) => w is SelectTile && (w.key as ValueKey<String>?)?.value.startsWith('team-assign-session-') == true);
      expect((tester.widget(tiles.first).key! as ValueKey<String>).value, 'team-assign-session-claude@api');
      expect(find.descendant(of: find.byKey(const ValueKey('team-assign-session-claude@api')), matching: find.text('en el equipo')), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('team-assign-session-claude@api')));
      expect(find.textContaining('se une en estos canales'), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('team-assign-confirm')));
      final call = f.board.calls.single;
      expect((call.method, call.session, call.arg), ('assignTeamMessage', '41', ('claude@api', null)));
      expect(find.text('Asignado a claude@api'), findsOneWidget);
      expect(find.byKey(const ValueKey('panel-team-message-estudio-41')), findsNothing);
    });

    testWidgets('assign to a session not in the team: remembered channels by default, at least one', (tester) async {
      final f = _withMessage();
      f.team.projectList = const [TeamProject(dir: '~/src/webapp', team: 'acme', channels: ['releases'])];
      await pumpUi(tester, _panel, fakes: f, height: 1600);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('team-message-assign')));
      await _tap(tester, find.byKey(const ValueKey('team-assign-session-claude@webapp')));
      expect(find.text('claude@webapp no está en el equipo: se une en estos canales'), findsOneWidget);
      bool checked(String c) => tester.widget<Checkbox>(find.descendant(of: find.byKey(ValueKey('team-assign-channel-$c')), matching: find.byType(Checkbox))).value!;
      expect((checked('backend'), checked('releases')), (false, true));

      await _tap(tester, find.byKey(const ValueKey('team-assign-channel-releases')));
      expect(find.text('Elige al menos un canal.'), findsOneWidget);
      expect(tester.widget<AppButton>(find.byKey(const ValueKey('team-assign-confirm'))).onPressed, isNull);

      await _tap(tester, find.byKey(const ValueKey('team-assign-channel-backend')));
      f.board.teamAssignWarning = 'notice not typed yet';
      await _tap(tester, find.byKey(const ValueKey('team-assign-confirm')));
      final call = f.board.calls.single;
      expect(call.session, '41');
      final (session, channels) = call.arg! as (String, List<String>?);
      expect(session, 'claude@webapp');
      expect(channels, ['backend']);
      expect(find.text('Asignado a claude@webapp, unido al equipo en #backend. Aviso: notice not typed yet'), findsOneWidget);
    });

    testWidgets('without remembered channels the first readable channel is offered', (tester) async {
      final f = _withMessage();
      f.team.projectList = null;
      await pumpUi(tester, _panel, fakes: f, height: 1600);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('team-message-assign')));
      await _tap(tester, find.byKey(const ValueKey('team-assign-session-claude@webapp')));
      bool checked(String c) => tester.widget<Checkbox>(find.descendant(of: find.byKey(ValueKey('team-assign-channel-$c')), matching: find.byType(Checkbox))).value!;
      expect((checked('backend'), checked('releases')), (true, false));
    });
  });

  group('Equipo > Miembros', () {
    const screen = TeamScreen(hostId: 'estudio', team: 'acme', initialTab: TeamTab.miembros);

    testWidgets('agents of the team and remembered projects', (tester) async {
      await pumpUi(tester, screen, height: 3600);
      await settle(tester);
      expect(find.text('AGENTES DEL EQUIPO · 3'), findsOneWidget);
      final ana = find.byKey(const ValueKey('team-agent-ana-claude@db'));
      expect(find.descendant(of: ana, matching: find.text('Ana (@ana) · grupo backend · #backend')), findsOneWidget);
      expect(find.text('PROYECTOS RECORDADOS · 2'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('team-project-/home/jose/src/api')), matching: find.text('grupo backend · #backend · último: claude@api')), findsOneWidget);
    });

    testWidgets('Recordar and Olvidar', (tester) async {
      final f = await pumpUi(tester, screen, height: 3600);
      await settle(tester);
      await _tap(tester, find.descendant(of: find.byKey(const ValueKey('team-project-remember-/home/jose/src/web')), matching: find.byType(AppSwitch)));
      expect([for (final c in f.team.calls) if (c.method == 'setProjectRemember') c.arg], ['/home/jose/src/web:true']);
      await _tap(tester, find.byKey(const ValueKey('team-project-forget-/home/jose/src/api')));
      expect(find.text('¿Olvidar /home/jose/src/api?'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('team-dialog-confirm')));
      expect([for (final c in f.team.calls) if (c.method == 'forgetProject') c.arg], ['/home/jose/src/api']);
      expect(find.text('Proyecto olvidado'), findsOneWidget);
      expect(find.byKey(const ValueKey('team-project-/home/jose/src/api')), findsNothing);
      expect(find.text('PROYECTOS RECORDADOS · 1'), findsOneWidget);
    });

    testWidgets('a daemon without the ops: no sections', (tester) async {
      final f = Fakes();
      f.team.projectList = null;
      f.team.agentList = null;
      await pumpUi(tester, screen, fakes: f, height: 3600);
      await settle(tester);
      expect(find.textContaining('AGENTES DEL EQUIPO'), findsNothing);
      expect(find.textContaining('PROYECTOS RECORDADOS'), findsNothing);
    });
  });

  group('push team_direct', () {
    test('FCM data: a team reason with the message id', () {
      final p = PushOpen.fromData({'v': '1', 'host': 'estudio', 'host_ref': 'h1', 'reason': 'team_direct', 'team': 'acme', 'message_id': '41', 'link': 'agentd://x'})!;
      expect((p.hostId, p.reason, p.team, p.messageId, p.isTeam, p.session), ('h1', 'team_direct', 'acme', 41, true, ''));
      expect(PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'reason': 'team_direct'}), isNull, reason: 'a team push names its team');
    });

    test('the key of a native notification carries the push', () {
      final p = PushOpen.fromOpenKey('agentd-push:?host_ref=h1&reason=team_direct&team=acme&message_id=41')!;
      expect((p.hostId, p.reason, p.team, p.messageId), ('h1', 'team_direct', 'acme', 41));
      final a = PushOpen.fromOpenKey('agentd-push:?host_ref=h%2F1&reason=team_ask&team=acme&ask=a17')!;
      expect((a.hostId, a.ask), ('h/1', 'a17'));
      expect(PushOpen.fromOpenKey('h1/agentd/claude@api'), isNull);
    });
  });
}
