// Live check of the cross ask (M2) against real agentd daemons and a real
// agentd-hub: two members, two app device keys, a question from an agent,
// the reviewer's signed answer, the owner's signed confirmation and the
// verified injection. Skipped unless AGENTD_TEST_DIR (owner daemon) and
// AGENTD_TEST_DIR2 (second daemon) name THROWAWAY daemon dirs (never the
// user's daemon), each holding d.sock, state/ and cfg/agentd/config.toml:
//
//   dir 1: daemon that redeemed the hub's bootstrap invite (user jose) with a
//          running `bash --norc -i` session named bash@live
//   dir 2: a second daemon, not linked to any team yet
//   AGENTD_TEST_CLI: the agentd binary
//
//   AGENTD_TEST_DIR=$T AGENTD_TEST_DIR2=$T/d2 AGENTD_TEST_CLI=$B/agentd \
//     flutter test test/agentd/live_team_ask_test.dart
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

  test('cross ask: reviewer answers, owner confirms, agent gets the verified answer', () async {
    AgentdDial dialer(String dir) => () async => _SocketChannel(await Socket.connect(InternetAddress('$dir/d.sock', type: InternetAddressType.unix), 0));
    AgentdTeamRepository repoFor(String dir, tm.DeviceKeyPort key) {
      final hosts = StubHosts([onlineHost('h', testCaps())], const {});
      return AgentdTeamRepository(clients: AgentdClients(hosts, dial: (_, _) => dialer(dir)), key: key);
    }

    final joseKey = tm.SoftwareDeviceKey();
    final betoKey = tm.SoftwareDeviceKey();
    final jose = repoFor(dir1!, joseKey);
    final beto = repoFor(dir2!, betoKey);
    final c1 = AgentdClient(dialer(dir1));

    // 1. jose creates the team from the app.
    expect(await jose.createGenesis('h', team, name: 'Live', deviceName: 'jose-phone'), 1);
    await waitFor(() => jose.status('h'), (l) => l.single.state == TeamLinkState.online, what: 'jose online');

    // 2. beto's daemon redeems a member invite; beto's app registers its key.
    final inv = (await c1.call('team_invite', {'team': team, 'role': 'member', 'ttl': '10m'}) as Map)['link'] as String;
    final join = await Process.run(cli, ['team', 'join', inv, '--user', 'beto', '--display', 'Beto'], environment: cliEnv(dir2), includeParentEnvironment: false);
    expect(join.exitCode, 0, reason: '${join.stderr}');
    expect(await beto.registerDevice('h', team, name: 'beto-phone'), isFalse);

    // 3. jose's app admits beto (area db) and his device: roster v2.
    final pending = await waitFor(() => jose.pending('h', team), (p) => p.members.isNotEmpty && p.devices.isNotEmpty, what: 'pending beto');
    expect(pending.members.single.user, 'beto');
    expect(await jose.admit('h', team, members: [TeamAdmission(pending.members.single, areas: const ['db'])], devices: pending.devices), 2);
    await waitFor(() => beto.status('h'), (l) => l.isNotEmpty && l.single.state == TeamLinkState.online, what: 'beto online');
    final roster = await beto.roster('h', team);
    expect(roster.member('beto')!.devices.single.isThisDevice, isTrue);

    // 4. jose joins his agent with cap ask; the agent asks area db.
    await jose.join('h', const TeamJoin(session: session, team: team, channels: ['general'], caps: ['post', 'ask']));
    await c1.prompt(session, '$cli ask --team --to area:db --option yes --option no "May I add an index on users(email)?"', force: true);

    // 5. beto reviews in his app.
    final toReview = await waitFor(() => beto.asks('h', team, TeamAskRole.reviewer), (l) => l.any((a) => a.state == TeamAskState.pendingReviewer), what: 'ask for beto');
    final ask = toReview.firstWhere((a) => a.state == TeamAskState.pendingReviewer);
    expect((ask.fromUser, ask.fromSession, ask.to, ask.question), ('jose', session, 'area:db', 'May I add an index on users(email)?'));
    expect(ask.options, ['yes', 'no']);
    await beto.answer('h', ask, ReviewDecision.approve, 'Yes, after 20:00');

    // The team board lists the open ask.
    final board = await jose.board('h', team);
    expect(board.asks.where((a) => a.ask == ask.ask).map((a) => a.state), [TeamAskState.pendingOwner]);

    // 6. jose confirms in his app (checks beto's signature first).
    final toConfirm = await waitFor(() => jose.asks('h', team, TeamAskRole.owner), (l) => l.any((a) => a.ask == ask.ask && a.state == TeamAskState.pendingOwner), what: 'ask for jose');
    final mine = toConfirm.firstWhere((a) => a.ask == ask.ask);
    expect((mine.review!.reviewer, mine.review!.decision, mine.review!.text), ('beto', ReviewDecision.approve, 'Yes, after 20:00'));
    await jose.confirm('h', mine, approve: true, instruction: 'Run it tonight');

    // 7. The agent gets the verified answer typed in.
    await waitFor(() => jose.asks('h', team, TeamAskRole.owner), (l) => l.any((a) => a.ask == ask.ask && a.state == TeamAskState.confirmed), what: 'confirmed');
    final screen = await waitFor(() async {
      final v = await c1.view(session, linesLimit: 200);
      return [for (final l in v.lines) l.text].join("\n");
    }, (s) => s.contains('Run it tonight'), what: 'injection');
    expect(screen, contains('beto'));
  }, skip: dir1 == null || dir2 == null ? 'AGENTD_TEST_DIR / AGENTD_TEST_DIR2 not set' : false, timeout: const Timeout(Duration(minutes: 2)));
}
