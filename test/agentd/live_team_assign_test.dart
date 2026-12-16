// Live check of agentd 0.22 team messages, project memory and the agents
// directory (plan team-agents-assign, stories A to C) against real agentd
// daemons and a real agentd-hub: beto's agent writes to @jose, jose's board
// lists it, the app assigns it to a session that is not in the team (it
// joins on #general), dismisses another, reads the remembered project and
// the team agents. Skipped unless AGENTD_TEST_DIR (owner daemon, bootstrap
// invite redeemed as jose, a `bash --norc -i` session bash@live) and
// AGENTD_TEST_DIR2 (a second daemon not linked yet, a `bash --norc -i`
// session bash@beto) name THROWAWAY daemon dirs (never the user's daemon):
//
//   AGENTD_TEST_DIR=$T/d1 AGENTD_TEST_DIR2=$T/d2 AGENTD_TEST_CLI=$B/agentd \
//     flutter test test/agentd/live_team_assign_test.dart
//
// Run it once per fresh hub.

import 'dart:io';
import 'dart:typed_data';

import 'package:agentd_app/src/agentd/agentd.dart';
import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
import 'package:agentd_app/src/team/team.dart' as tm;
import 'package:flutter_test/flutter_test.dart';

import '../data/fakes.dart';

class _SocketChannel implements ByteChannel {
  _SocketChannel(this._s);
  final Socket _s;

  @override
  Stream<Uint8List> get stream => _s;

  @override
  void add(List<int> data) => _s.add(data);

  @override
  Future<void> close() async {
    await _s.flush().catchError((Object _) {});
    _s.destroy();
  }

  @override
  Future<void> get done => _s.done.catchError((Object _) {});
}

Future<T> waitFor<T>(Future<T> Function() read, bool Function(T) ok, {String what = 'condition'}) async {
  late T v;
  for (var i = 0; i < 150; i++) {
    v = await read();
    if (ok(v)) return v;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  fail('timed out waiting for $what (last: $v)');
}

void main() {
  final env = Platform.environment;
  final dir1 = env['AGENTD_TEST_DIR'];
  final dir2 = env['AGENTD_TEST_DIR2'];
  final cli = env['AGENTD_TEST_CLI'] ?? 'agentd';
  const team = 'acme';

  Map<String, String> cliEnv(String dir) => {
    for (final e in env.entries)
      if (!e.key.startsWith('AGENTD')) e.key: e.value,
    'AGENTD_SOCKET': '$dir/d.sock',
    'AGENTD_STATE_DIR': '$dir/state',
    'AGENTD_CONFIG': '$dir/cfg/agentd/config.toml',
    'XDG_CONFIG_HOME': '$dir/cfg',
  };

  test('team messages: assign to a session that joins, dismiss; projects and agents', () async {
    AgentdDial dialer(String dir) => () async => _SocketChannel(await Socket.connect(InternetAddress('$dir/d.sock', type: InternetAddressType.unix), 0));
    AgentdClients clientsFor(String dir) => AgentdClients(StubHosts([onlineHost('h', testCaps())], const {}), dial: (_, _) => dialer(dir));
    final joseClients = clientsFor(dir1!);
    final jose = AgentdTeamRepository(clients: joseClients, key: tm.SoftwareDeviceKey());
    final beto = AgentdTeamRepository(clients: clientsFor(dir2!), key: tm.SoftwareDeviceKey());
    final board = LiveBoardRepository(hosts: StubHosts([onlineHost('h', testCaps())], const {}), clients: joseClients);
    final c1 = AgentdClient(dialer(dir1));
    final c2 = AgentdClient(dialer(dir2));

    final info = await c1.info();
    expect(info.features, containsAll(['team_assign', 'team_projects', 'team_agents']));

    // 1. jose creates the team; beto joins and is admitted.
    expect(await jose.createGenesis('h', team, name: 'Live', deviceName: 'jose-phone'), 1);
    await waitFor(() => jose.status('h'), (l) => l.single.state == TeamLinkState.online, what: 'jose online');
    final inv = (await c1.call('team_invite', {'team': team, 'role': 'member', 'ttl': '10m'}) as Map)['link'] as String;
    final join = await Process.run(cli, ['team', 'join', inv, '--user', 'beto', '--display', 'Beto'], environment: cliEnv(dir2), includeParentEnvironment: false);
    expect(join.exitCode, 0, reason: '${join.stderr}');
    expect(await beto.registerDevice('h', team, name: 'beto-phone'), isFalse);
    final pending = await waitFor(() => jose.pending('h', team), (p) => p.members.isNotEmpty && p.devices.isNotEmpty, what: 'pending beto');
    expect(await jose.admit('h', team, members: [TeamAdmission(pending.members.single)], devices: pending.devices), 2);
    await waitFor(() => beto.status('h'), (l) => l.isNotEmpty && l.single.state == TeamLinkState.online, what: 'beto online');

    // 2. beto's agent joins with direct and writes to @jose twice.
    // The join briefing is typed into the session first: wait for it, or it
    // mixes with the command line.
    await beto.join('h', const TeamJoin(session: 'bash@beto', team: team, channels: ['general'], caps: ['post', 'direct']));
    Future<String> screen2() async => [for (final l in (await c2.view('bash@beto', linesLimit: 200)).lines) l.text].join('\n');
    await waitFor(screen2, (s) => s.contains('briefing'), what: 'join briefing');
    await Future<void>.delayed(const Duration(seconds: 2));
    Future<HostBoard> board1() async => toHostBoard(await c1.board(), hostId: 'h');
    await c2.prompt('bash@beto', '$cli send --subject Migración team:$team/@jose "¿Revisa tu agente la migración 12?"', force: true);
    await waitFor(board1, (b) => b.teamMessages.isNotEmpty, what: 'first team message');
    await c2.prompt('bash@beto', '$cli send team:$team/@jose "Segundo mensaje"', force: true);

    // 3. jose's board lists both, oldest first, sent by beto's agent.
    final b = await waitFor(board1, (b) => b.teamMessages.length >= 2, what: 'team messages on the board');
    final first = b.teamMessages.first;
    expect((first.team, first.fromUser, first.fromSession, first.subject, first.body), (team, 'beto', 'bash@beto', 'Migración', '¿Revisa tu agente la migración 12?'));
    expect(first.from, 'team:$team/beto/bash@beto');
    expect(b.teamMessages[1].body, 'Segundo mensaje');

    // 4. The agents directory lists beto's agent.
    final agents = await jose.agents('h', team);
    expect(agents!.map((a) => '${a.user}/${a.session}'), contains('beto/bash@beto'));

    // 5. Assign the first to bash@live, not in the team: it joins #general.
    final r = await board.assignTeamMessage('h', first.id, session: 'bash@live', channels: ['general']);
    expect((r.session, r.joined), ('bash@live', true));
    expect(r.channels, ['general']);
    // Assigning it again is refused.
    await expectLater(board.assignTeamMessage('h', first.id, session: 'bash@live'), throwsA(isA<TeamException>()));

    // 6. Dismiss the second; the board is empty of team messages.
    await board.dismissTeamMessage('h', b.teamMessages[1].id);
    await waitFor(() async => toHostBoard(await c1.board(), hostId: 'h'), (b) => b.teamMessages.isEmpty, what: 'board without team messages');

    // 7. The project of bash@live is remembered; remember on, then forget.
    final projects = await waitFor(() async => (await jose.projects('h', team: team))!, (l) => l.isNotEmpty, what: 'remembered project');
    final p = projects.single;
    expect((p.team, p.lastSession, p.remember), (team, 'bash@live', false));
    expect(p.channels, ['general']);
    await jose.setProjectRemember('h', p.dir, remember: true);
    expect((await jose.projects('h', team: team))!.single.remember, isTrue);
    await jose.forgetProject('h', p.dir);
    expect(await jose.projects('h', team: team), isEmpty);

    await board.dispose();
  }, skip: dir1 == null || dir2 == null ? 'AGENTD_TEST_DIR / AGENTD_TEST_DIR2 not set' : false, timeout: const Timeout(Duration(minutes: 3)));
}
