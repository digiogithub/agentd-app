// Live check of M3 (session join toggle, team board, outbox review, lease
// force release) against a real agentd and agentd-hub. Skipped unless
// AGENTD_TEST_DIR names a THROWAWAY daemon dir (never the user's daemon) with
// d.sock, state/ and cfg/agentd/config.toml, that redeemed a fresh hub's
// bootstrap invite as user jose and runs a `bash --norc -i` session named
// bash@live; AGENTD_TEST_CLI is the agentd binary:
//
//   AGENTD_TEST_DIR=$T AGENTD_TEST_CLI=$B/agentd flutter test test/agentd/live_team_m3_test.dart
//
// Run it once per fresh hub.

import 'dart:convert';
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
  final dir = env['AGENTD_TEST_DIR'];
  final cli = env['AGENTD_TEST_CLI'] ?? 'agentd';
  const team = 'acme';
  const session = 'bash@live';

  test('M3: join, board, outbox review, lease force release', () async {
    AgentdDial dial() => () async => _SocketChannel(await Socket.connect(InternetAddress('$dir/d.sock', type: InternetAddressType.unix), 0));
    final key = tm.SoftwareDeviceKey();
    final repo = AgentdTeamRepository(clients: AgentdClients(StubHosts([onlineHost('h', testCaps())], const {}), dial: (_, _) => dial()), key: key);
    final c = AgentdClient(dial());

    expect(await repo.createGenesis('h', team, deviceName: 'jose-phone'), 1);
    await waitFor(() => repo.status('h'), (l) => l.single.state == TeamLinkState.online, what: 'online');

    // Roster v2 declares a resource stewarded by jose (no app UI edits
    // resources yet: built and signed here with the same device key).
    final m = await c.teamMembers(team);
    final head = tm.checkRosterBody(tm.SignedStatement<tm.RosterStatement>.fromJson(m.statement.toJson(), tm.RosterStatement.fromJson), tm.b64urlDecode(m.body));
    final body = jsonDecode(utf8.decode(head.raw)) as Map<String, Object?>;
    body['version'] = 2;
    body['resources'] = [
      {'id': 'staging-db', 'kind': 'database', 'mode': 'exclusive', 'max_lease': '1h', 'stewards': ['jose']},
    ];
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(body)));
    final st = tm.RosterStatement(team: team, version: 2, prev: head.hash, body: tm.sha256Hex(bytes), issuedAt: tm.formatTeamTime(DateTime.now()));
    expect(await c.teamRosterPropose(team, statement: (await tm.signStatement(key, st)).toJson(), body: tm.b64urlEncode(bytes)), 2);
    await waitFor(() => repo.roster('h', team), (r) => r.resources.isNotEmpty, what: 'roster v2');

    // Join toggle: channels, caps, outbound review.
    final j = await repo.join('h', const TeamJoin(session: session, team: team, channels: ['general'], caps: ['post', 'board', 'resources'], outbound: 'review'));
    expect(j.caps, containsAll(['post', 'board', 'resources']));
    final sessions = await c.ls();
    expect(sessions.firstWhere((s) => s.name == session).team?.team, team, reason: 'SessionInfo.team');

    // The agent takes the lease; the app sees it on team_leases and the board.
    await c.prompt(session, '$cli lease acquire staging-db --purpose "live m3" --duration 10m', force: true);
    final leases = await waitFor(() => repo.leases('h', team), (l) => l.isNotEmpty, what: 'lease');
    final l = leases.single;
    expect((l.resource, l.holder?.user, l.holder?.session, l.purpose, l.token > 0), ('staging-db', 'jose', session, 'live m3', true));
    final board = await waitFor(() => repo.board('h', team), (b) => b.leases.any((x) => x.holder != null) && b.members.any((m) => m.sessions.any((s) => s.name == session)), what: 'board');
    expect(board.leases.single.resource, 'staging-db');

    // Force release, signed by the app (jose is a steward and the admin).
    await repo.forceRelease('h', team, l);
    await waitFor(() => repo.leases('h', team), (x) => x.every((y) => y.lease != l.lease), what: 'released');
    final after = await repo.board('h', team);
    expect(after.leases.single.holder, isNull, reason: 'a free resource row');

    // Outbox review: the agent's message waits; approving sends it.
    await c.prompt(session, '$cli send team:$team/#general "m3 outbox"', force: true);
    final items = await waitFor(() => repo.outbox('h', team: team), (x) => x.isNotEmpty, what: 'outbox');
    await repo.reviewOutbox('h', items.single.id, approve: true);
    expect(await repo.outbox('h', team: team), isEmpty);

    // Join toggle off.
    await repo.leave('h', session: session, team: team);
    final ls = await c.ls();
    expect(ls.firstWhere((s) => s.name == session).team, isNull);
  }, skip: dir == null ? 'AGENTD_TEST_DIR not set' : false, timeout: const Timeout(Duration(minutes: 2)));
}
