// Live check of the team channels F1 surface against a real agentd linked to
// a real agentd-hub. Skipped unless AGENTD_TEST_SOCKET names the unix socket
// of a THROWAWAY daemon (its own AGENTD_SOCKET, AGENTD_STATE_DIR and config,
// never the user's daemon) that redeemed a hub's bootstrap invite:
//
//   agentd-relay -listen 127.0.0.1:18443 -insecure-http -open &
//   agentd-hub init --state $T/hub --team acme --relay http://127.0.0.1:18443
//   agentd-hub serve --state $T/hub &
//   AGENTD_SOCKET=$T/d.sock AGENTD_STATE_DIR=$T/state AGENTD_CONFIG=$T/cfg.toml agentd daemon &
//   AGENTD_SOCKET=... agentd team join '<bootstrap link>'
//   AGENTD_SOCKET=... agentd run $T --name sh@live -- sh     # optional: join + outbox review
//   AGENTD_TEST_SOCKET=$T/d.sock AGENTD_TEST_TEAM=acme AGENTD_TEST_SESSION=sh@live flutter test test/agentd/live_team_test.dart
//
// It creates the team (genesis signed by a software device key), then reads
// it back and makes an invite. Run it once per fresh hub.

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

void main() {
  final socket = Platform.environment['AGENTD_TEST_SOCKET'];
  final team = Platform.environment['AGENTD_TEST_TEAM'] ?? 'acme';
  final session = Platform.environment['AGENTD_TEST_SESSION'];
  // The agentd CLI as the session's shell runs it (AGENTD_TEST_CLI when it is
  // not in that shell's PATH).
  final cli = Platform.environment['AGENTD_TEST_CLI'] ?? 'agentd';

  test('team F1: status, device, genesis, members, invite, pending', () async {
    Future<ByteChannel> dial() async => _SocketChannel(await Socket.connect(InternetAddress(socket!, type: InternetAddressType.unix), 0));
    final hosts = StubHosts([onlineHost('live', testCaps())], const {});
    final clients = AgentdClients(hosts, dial: (_, _) => dial);
    final key = tm.SoftwareDeviceKey();
    final repo = AgentdTeamRepository(clients: clients, key: key);
    final c = AgentdClient(dial);

    var st = (await repo.status('live')).singleWhere((s) => s.team == team);
    if (st.needsGenesis) {
      final active = await repo.registerDevice('live', team, name: 'live-test');
      expect(active, isFalse);
      final v = await repo.createGenesis('live', team, name: 'Live test', deviceName: 'live-test');
      expect(v, 1);
      for (var i = 0; i < 50 && st.state != TeamLinkState.online; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        st = (await repo.status('live')).singleWhere((s) => s.team == team);
      }
      expect((st.state, st.role, st.rosterVersion), (TeamLinkState.online, TeamRole.admin, 1));
      final r = await repo.roster('live', team);
      expect((r.version, r.name, r.member(st.user)!.devices.single.isThisDevice), (1, 'Live test', true));
    }
    final inv = await c.call('team_invite', {'team': team, 'role': 'member', 'ttl': '10m'});
    expect((inv as Map)['link'], startsWith('agentd://team?'));
    final p = await repo.pending('live', team);
    expect(p.members, isEmpty);
    final paused = await repo.setPaused('live', team, paused: true);
    expect(paused.state, TeamLinkState.paused);
    final resumed = await repo.setPaused('live', team, paused: false);
    expect(resumed.state, isNot(TeamLinkState.paused));
    for (var i = 0; i < 50 && st.state != TeamLinkState.online; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      st = (await repo.status('live')).singleWhere((s) => s.team == team);
    }

    if (session == null) return;
    // Join with outbound review, post from the session, drop it in review.
    final j = await repo.join('live', TeamJoin(session: session, team: team, channels: const ['general'], caps: const ['post', 'board'], delivery: 'mentions', outbound: 'review'));
    expect((j.team, j.outbound), (team, 'review'));
    expect(j.channels, ['general']);
    await c.prompt(session, '$cli send team:$team/#general "live outbox check"', force: true);
    var items = <TeamOutboxItem>[];
    for (var i = 0; i < 50 && items.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      items = await repo.outbox('live', team: team);
    }
    expect(items, isNotEmpty, reason: 'the message waits for review');
    expect((items.first.session, items.first.to, items.first.body), (session, 'team:$team/#general', 'live outbox check'));
    await repo.reviewOutbox('live', items.first.id, approve: false);
    expect(await repo.outbox('live', team: team), isEmpty);
    await expectLater(repo.reviewOutbox('live', items.first.id, approve: false), throwsA(isA<TeamException>()));
    await repo.leave('live', session: session, team: team);
  }, skip: socket == null ? 'AGENTD_TEST_SOCKET not set' : false);
}
