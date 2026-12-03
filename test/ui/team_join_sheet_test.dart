// Session > Más acciones > Equipo: join a session to a team (group,
// channels, caps, delivery, outbound), change it and leave.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/fakes/sample_data.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:agentd_app/src/ui/screens/team_join_sheet.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

AgentSession _session(String name) => sampleSessions(DateTime.now()).firstWhere((s) => s.name == name);

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

final _switch = find.descendant(of: find.byKey(const ValueKey('team-join-switch')), matching: find.byType(AppSwitch));

Future<void> _openSheet(WidgetTester tester) async {
  await _tap(tester, find.bySemanticsLabel('Más acciones'));
  await _tap(tester, find.byKey(const ValueKey('session-team')));
}

/// Opens the sheet from a button, so it can pop back with its result.
class _Opener extends StatefulWidget {
  const _Opener({required this.session, this.current});
  final AgentSession session;
  final TeamJoin? current;
  @override
  State<_Opener> createState() => _OpenerState();
}

class _OpenerState extends State<_Opener> {
  TeamJoinResult? result;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () async {
          final r = await showTeamJoinSheet(context, session: widget.session, teams: const ['acme'], current: widget.current);
          setState(() => result = r);
        },
        child: const Text('abrir'),
      ),
    ),
  );
}

void main() {
  setUp(setUpUiTests);

  testWidgets('joins with channels and the default caps, then changes and leaves', (tester) async {
    final f = await pumpUi(tester, SessionScreen(session: _session('claude@webapp')), height: 1400);
    await settle(tester);
    await _openSheet(tester);
    expect(find.text('Unida al equipo acme'), findsOneWidget);
    expect(find.byKey(const ValueKey('team-channel-releases')), findsNothing, reason: 'not joined: the form is hidden');

    await _tap(tester, _switch);
    // No group: team-wide channels only (backend is the backend group's).
    expect(find.byKey(const ValueKey('team-channel-releases')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-channel-backend')), findsNothing);
    // No channel yet: cannot join.
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect(f.team.calls.where((c) => c.method == 'join'), isEmpty);

    await _tap(tester, find.byKey(const ValueKey('team-channel-releases')));
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect([for (final c in f.team.calls) if (c.method == 'join') c.arg], ['claude@webapp:releases:post,board:mentions:auto']);
    expect(find.text('Sesión unida a acme'), findsOneWidget);
    expect(f.team.joinOf('estudio', 'claude@webapp')?.channels, ['releases']);

    // Reopened: the saved membership; widen caps, all messages, review.
    await _openSheet(tester);
    expect(find.text('Guardar'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('team-cap-ask')));
    await _tap(tester, find.descendant(of: find.byKey(const ValueKey('team-delivery')), matching: find.text('Todo')));
    await _tap(tester, find.descendant(of: find.byKey(const ValueKey('team-outbound')), matching: find.text('Tras tu revisión')));
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect(f.team.calls.where((c) => c.method == 'join').last.arg, 'claude@webapp:releases:post,ask,board:all:review');

    // Leave the team.
    await _openSheet(tester);
    await _tap(tester, _switch);
    expect(find.text('Salir del equipo'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect([for (final c in f.team.calls) if (c.method == 'leave') c.arg], ['claude@webapp:*']);
    expect(f.team.joinOf('estudio', 'claude@webapp'), isNull);
  });

  testWidgets('shows the current membership of the session', (tester) async {
    const current = TeamJoin(session: 'claude@webapp', team: 'acme', channels: ['releases'], caps: ['read', 'post', 'resources'], delivery: 'digest', outbound: 'review');
    await pumpUi(tester, _Opener(session: _session('claude@webapp'), current: current), height: 1400);
    await _tap(tester, find.text('abrir'));
    bool checked(String key) => isSemantics(isChecked: true).matches(tester.getSemantics(find.byKey(ValueKey(key))), {});
    expect(checked('team-channel-releases'), isTrue);
    expect(find.byKey(const ValueKey('team-channel-backend')), findsNothing);
    expect(isSemantics(isSelected: true).matches(tester.getSemantics(find.byKey(const ValueKey('team-group-none'))), {}), isTrue);
    expect(checked('team-cap-resources'), isTrue);
    expect(checked('team-cap-board'), isFalse);
    expect(find.text('Un resumen periódico, solo cuando hay algo.'), findsOneWidget);
  });

  testWidgets('a join that fails keeps the sheet open with a toast', (tester) async {
    final f = Fakes();
    await pumpUi(tester, _Opener(session: _session('claude@webapp')), fakes: f, height: 1400);
    await _tap(tester, find.text('abrir'));
    f.team.error = const TeamException(TeamFailure.forbidden);
    await _tap(tester, _switch);
    await _tap(tester, find.byKey(const ValueKey('team-channel-releases')));
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect(find.text('Este dispositivo no tiene permiso para hacer eso en el equipo'), findsOneWidget);
    expect(find.byKey(const ValueKey('team-join-save')), findsOneWidget);
  });

  testWidgets('a group: its channels join the list, switching drops them, the join carries it', (tester) async {
    final f = await pumpUi(tester, _Opener(session: _session('claude@webapp')), height: 1400);
    await _tap(tester, find.text('abrir'));
    await _tap(tester, _switch);
    // My groups only (jose: backend, ops), plus "Sin grupo" picked.
    expect(find.byKey(const ValueKey('team-group-none')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-group-backend')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-group-ops')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-group-web')), findsNothing);

    await _tap(tester, find.byKey(const ValueKey('team-group-backend')));
    expect(find.byKey(const ValueKey('team-channel-backend')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-channel-backend-ci')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-channel-ops')), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('team-channel-backend')));
    await _tap(tester, find.byKey(const ValueKey('team-channel-backend-ci')));
    await _tap(tester, find.byKey(const ValueKey('team-channel-releases')));

    // Another group: backend's channels leave the list and the selection.
    await _tap(tester, find.byKey(const ValueKey('team-group-ops')));
    expect(find.byKey(const ValueKey('team-channel-backend')), findsNothing);
    expect(find.byKey(const ValueKey('team-channel-ops')), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('team-channel-ops')));
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect([for (final c in f.team.calls) if (c.method == 'join') c.arg], ['claude@webapp:ops,releases:post,board:mentions:auto:ops']);
    expect(f.team.joinOf('estudio', 'claude@webapp')?.group, 'ops');
  });

  testWidgets('reopened with a group: that group picked and its channels shown', (tester) async {
    const current = TeamJoin(session: 'claude@webapp', team: 'acme', group: 'backend', channels: ['backend-ci'], caps: ['read', 'post']);
    final f = await pumpUi(tester, _Opener(session: _session('claude@webapp'), current: current), height: 1400);
    await _tap(tester, find.text('abrir'));
    bool checked(String key) => isSemantics(isChecked: true).matches(tester.getSemantics(find.byKey(ValueKey(key))), {});
    expect(isSemantics(isSelected: true).matches(tester.getSemantics(find.byKey(const ValueKey('team-group-backend'))), {}), isTrue);
    expect(checked('team-channel-backend-ci'), isTrue);
    expect(checked('team-channel-backend'), isFalse);
    // Back to no group: the group channels go, nothing is left: cannot save.
    await _tap(tester, find.byKey(const ValueKey('team-group-none')));
    expect(find.byKey(const ValueKey('team-channel-backend-ci')), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect(f.team.calls.where((c) => c.method == 'join'), isEmpty);
    await _tap(tester, find.byKey(const ValueKey('team-channel-releases')));
    await _tap(tester, find.byKey(const ValueKey('team-join-save')));
    expect([for (final c in f.team.calls) if (c.method == 'join') c.arg], ['claude@webapp:releases:post:mentions:auto']);
  });

  testWidgets('no Equipo action on a host without a team', (tester) async {
    final f = Fakes();
    f.team.linked = false;
    await pumpUi(tester, SessionScreen(session: _session('claude@webapp')), fakes: f);
    await settle(tester);
    await _tap(tester, find.bySemanticsLabel('Más acciones'));
    expect(find.byKey(const ValueKey('session-team')), findsNothing);
    expect(find.text('Texto del chat'), findsOneWidget);
  });
}
