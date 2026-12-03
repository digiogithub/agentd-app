// Live check of team groups (AGED-US-0075, design §18) against real agentd
// daemons and a real agentd-hub: two members with app device keys create,
// request, approve, join, leave and dissolve groups with signed statements, a
// session joins a group and leaves it, the board filters by group, and the
// raw ledger folds in Dart to what the daemon reports. Skipped unless
// AGENTD_TEST_DIR (owner daemon, bootstrap invite redeemed as jose, a
// `bash --norc -i` session bash@live) and AGENTD_TEST_DIR2 (a second daemon
// not linked yet) name THROWAWAY daemon dirs (never the user's daemon):
//
//   AGENTD_TEST_DIR=$T AGENTD_TEST_DIR2=$T/d2 AGENTD_TEST_CLI=$B/agentd \
//     flutter test test/agentd/live_team_groups_test.dart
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
  for (var i = 0; i < 100; i++) {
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
  const session = 'bash@live';

  Map<String, String> cliEnv(String dir) => {
    for (final e in env.entries)
      if (!e.key.startsWith('AGENTD')) e.key: e.value,
    'AGENTD_SOCKET': '$dir/d.sock',
    'AGENTD_STATE_DIR': '$dir/state',
    'AGENTD_CONFIG': '$dir/cfg/agentd/config.toml',
    'XDG_CONFIG_HOME': '$dir/cfg',
  };

  test('groups: create, request, approve, session group, board scope, leave, ledger fold', () async {
    AgentdDial dialer(String dir) => () async => _SocketChannel(await Socket.connect(InternetAddress('$dir/d.sock', type: InternetAddressType.unix), 0));
    AgentdTeamRepository repoFor(String dir, tm.DeviceKeyPort key) {
      final hosts = StubHosts([onlineHost('h', testCaps())], const {});
      return AgentdTeamRepository(clients: AgentdClients(hosts, dial: (_, _) => dialer(dir)), key: key);
    }

    final jose = repoFor(dir1!, tm.SoftwareDeviceKey());
    final beto = repoFor(dir2!, tm.SoftwareDeviceKey());
    final c1 = AgentdClient(dialer(dir1));
    Future<TeamGroups> groupsOf(AgentdTeamRepository r) => r.groups('h', team);

    // Team with two members, each with an app device key.
    expect(await jose.createGenesis('h', team, name: 'Live', deviceName: 'jose-phone'), 1);
    await waitFor(() => jose.status('h'), (l) => l.single.state == TeamLinkState.online, what: 'jose online');
    final inv = (await c1.call('team_invite', {'team': team, 'role': 'member', 'ttl': '10m'}) as Map)['link'] as String;
    final join = await Process.run(cli, ['team', 'join', inv, '--user', 'beto', '--display', 'Beto'], environment: cliEnv(dir2), includeParentEnvironment: false);
    expect(join.exitCode, 0, reason: '${join.stderr}');
    expect(await beto.registerDevice('h', team, name: 'beto-phone'), isFalse);
    final pending = await waitFor(() => jose.pending('h', team), (p) => p.members.isNotEmpty && p.devices.isNotEmpty, what: 'pending beto');
    expect(await jose.admit('h', team, members: [TeamAdmission(pending.members.single)], devices: pending.devices), 2);
    await waitFor(() => beto.status('h'), (l) => l.isNotEmpty && l.single.state == TeamLinkState.online, what: 'beto online');
    await waitFor(() => groupsOf(beto), (g) => g.rosterVersion == 2, what: 'beto ledger loaded');
    await waitFor(() => groupsOf(jose), (g) => g.rosterVersion == 2, what: 'jose ledger loaded');

    // jose creates an approval group; beto asks; jose approves.
    expect(await jose.createGroup('h', team, 'ops', display: 'Ops', join: TeamGroupJoinMode.approval), TeamGroupResult.created);
    final created = await waitFor(() => groupsOf(beto), (g) => g.group('ops') != null, what: 'ops at beto');
    final ops0 = created.group('ops')!;
    expect((ops0.fromRoster, ops0.join, ops0.label), (false, TeamGroupJoinMode.approval, 'Ops'));
    expect(ops0.owners, ['jose']);
    expect(ops0.pinned, isEmpty);
    expect(ops0.channels, contains('ops'));
    expect(await beto.joinGroup('h', team, 'ops'), TeamGroupResult.pending);
    final req = (await waitFor(() => groupsOf(jose), (g) => g.group('ops')!.pending.isNotEmpty, what: 'request at jose')).group('ops')!.pending.single;
    expect(req.user, 'beto');
    expect(await jose.decideGroupRequest('h', team, 'ops', req, approve: true), TeamGroupResult.approved);
    await waitFor(() => groupsOf(beto), (g) => g.mine.contains('ops'), what: 'beto in ops');

    // An open group: beto joins, leaves; jose leaves last and it dissolves.
    expect(await jose.createGroup('h', team, 'web'), TeamGroupResult.created);
    await waitFor(() => groupsOf(beto), (g) => g.group('web') != null, what: 'web at beto');
    expect(await beto.joinGroup('h', team, 'web'), TeamGroupResult.member);
    expect(await beto.leaveGroup('h', team, 'web'), TeamGroupResult.left);
    await waitFor(() => groupsOf(jose), (g) => g.group('web')!.members.length == 1, what: 'beto left web');
    expect(await jose.leaveGroup('h', team, 'web'), TeamGroupResult.dissolved);
    // Refusals come back with their codes and sign nothing more.
    await expectLater(jose.joinGroup('h', team, 'ops'), throwsA(isA<TeamException>().having((e) => e.failure, 'f', TeamFailure.conflict)));
    await expectLater(beto.joinGroup('h', team, 'nope'), throwsA(isA<TeamException>().having((e) => e.failure, 'f', TeamFailure.notFound)));

    // The session joins group ops; the board shows it under ops.
    final j = await jose.join('h', const TeamJoin(session: session, team: team, group: 'ops', channels: ['general', 'ops'], caps: ['post', 'board']));
    expect(j.group, 'ops');
    expect((await c1.ls()).firstWhere((s) => s.name == session).team?.group, 'ops');
    final board = await waitFor(() => jose.board('h', team, group: 'ops'), (b) => b.members.any((m) => m.sessions.any((s) => s.name == session)), what: 'board ops');
    expect(board.members.expand((m) => m.sessions).firstWhere((s) => s.name == session).group, 'ops');
    expect(board.groups, contains('ops'));
    expect((await jose.board('h', team, scope: TeamBoardScope.team)).scope, TeamBoardScope.team);
    await expectLater(beto.board('h', team, scope: TeamBoardScope.team), throwsA(isA<TeamException>().having((e) => e.failure, 'f', TeamFailure.forbidden)));
    final betoBoard = await waitFor(() => beto.board('h', team), (b) => b.members.any((m) => m.sessions.any((s) => s.name == session)), what: 'beto sees ops row');
    expect(betoBoard.groups, ['ops']);

    // "No group": the session leaves ops and keeps #general.
    final j2 = await jose.join('h', const TeamJoin(session: session, team: team, channels: ['general'], caps: ['post', 'board']));
    expect(j2.group, '');
    final info = (await c1.ls()).firstWhere((s) => s.name == session).team!;
    expect(info.group, '');
    expect(info.channels, ['general']);

    // The raw ledger folds in Dart to what the daemon reports.
    final m = await c1.teamMembers(team);
    final head = tm.checkRosterBody(tm.SignedStatement<tm.RosterStatement>.fromJson(m.statement.toJson(), tm.RosterStatement.fromJson), tm.b64urlDecode(m.body));
    final ledger = await c1.teamGroupLedger(team);
    final gs = tm.GroupState.fold(head.body, [for (final e in ledger.entries) tm.LedgerEntry.fromJson(e)]);
    expect(gs.problems, isEmpty);
    final daemon = await groupsOf(jose);
    expect([for (final g in gs.groups()) g.name], [for (final g in daemon.groups) g.name]);
    expect(gs.group('ops')!.members, unorderedEquals(daemon.group('ops')!.members));
    expect(gs.result('jose').self.nextSeq, ledger.entries.where((e) => e['user'] == 'jose').length + 1);
  }, skip: dir1 == null || dir2 == null ? 'AGENTD_TEST_DIR / AGENTD_TEST_DIR2 not set' : false, timeout: const Timeout(Duration(minutes: 3)));
}
