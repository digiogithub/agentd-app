// Live check of lease escalation (agentd B1-B3: hub LeaseInfo requested_at /
// escalated / escalated_at, team.lease reasons, owner answers with
// team_lease_respond {name}) against a real agentd and agentd-hub. Skipped
// unless AGENTD_TEST_DIR names a THROWAWAY daemon dir (never the user's
// daemon) with d.sock, that redeemed a fresh hub's bootstrap invite as user
// jose and runs two `bash --norc -i` sessions named bash@live and
// bash2@live; AGENTD_TEST_CLI is the agentd binary:
//
//   AGENTD_TEST_DIR=$T AGENTD_TEST_CLI=$B/agentd flutter test test/agentd/live_team_lease_test.dart
//
// Run it once per fresh hub. The push itself (team_lease) needs FCM and is
// not checked here.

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
  for (var i = 0; i < 150; i++) {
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
  const holder = 'bash@live';
  const waiter = 'bash2@live';

  test('lease escalation: request, refuse, escalated, owner eta and release', () async {
    AgentdDial dial() => () async => _SocketChannel(await Socket.connect(InternetAddress('$dir/d.sock', type: InternetAddressType.unix), 0));
    final key = tm.SoftwareDeviceKey();
    final repo = AgentdTeamRepository(clients: AgentdClients(StubHosts([onlineHost('h', testCaps())], const {}), dial: (_, _) => dial()), key: key);
    final c = AgentdClient(dial());

    expect(await repo.createGenesis('h', team, deviceName: 'jose-phone'), 1);
    await waitFor(() => repo.status('h'), (l) => l.single.state == TeamLinkState.online, what: 'online');

    // Roster v2: staging-db stewarded by jose.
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

    for (final s in [holder, waiter]) {
      await repo.join('h', TeamJoin(session: s, team: team, channels: const ['general'], caps: const ['post', 'board', 'resources']));
    }

    final events = <TeamEvent>[];
    final sub = repo.events('h').listen(events.add);
    addTearDown(sub.cancel);

    // The holder takes the lease; the waiter asks for it (queued, no wait):
    // the hub asks the holder to make room.
    await c.prompt(holder, '$cli lease acquire staging-db --purpose "live lease" --duration 30m', force: true);
    final held = await waitFor(() => repo.leases('h', team), (l) => l.any((x) => x.holder?.session == holder), what: 'held');
    final lease = held.single.lease;
    await c.prompt(waiter, '$cli lease acquire staging-db --purpose "need it"', force: true);
    final asked = await waitFor(() => repo.leases('h', team), (l) => l.single.requestedBy != null, what: 'requested_by');
    expect((asked.single.requestedBy?.session, asked.single.requestedAt != null, asked.single.answer, asked.single.escalation), (waiter, true, TeamLeaseAnswer.none, ''));

    // The holder refuses: escalated to the owner and stewards (jose).
    await c.prompt(holder, '$cli lease respond $lease refuse', force: true);
    final refused = await waitFor(() => repo.leases('h', team), (l) => l.single.escalation.isNotEmpty, what: 'escalated');
    expect((refused.single.escalation, refused.single.escalatedAt != null, refused.single.answer), ('refused', true, TeamLeaseAnswer.refuse));
    await waitFor(() async => events, (e) => e.any((x) => x.isLeaseEscalation && x.lease == lease && x.reason == 'refused'), what: 'team.lease escalation event');

    // The owner answers for its session from the app: eta clears the escalation.
    await repo.respondLease('h', team, refused.single, TeamLeaseAnswer.eta, etaMinutes: 30);
    final eta = await waitFor(() => repo.leases('h', team), (l) => l.single.answer == TeamLeaseAnswer.eta, what: 'eta');
    expect((eta.single.escalation, eta.single.eta != null), ('', true));

    // The holder session got a team notice with its owner's answer.
    final inbox = await c.inbox(as: holder, all: true);
    final notices = [for (final x in inbox.messages) if (x.kind == 'team_notice') toMailMessage(x)];
    expect(notices.any((n) => n.body.contains('answered by owner')), isTrue, reason: 'owner answer notice');
    expect(notices.every((n) => n.kind == MailKind.teamNotice), isTrue);

    // Then release: the waiter gets the lease.
    await repo.respondLease('h', team, eta.single, TeamLeaseAnswer.release);
    final moved = await waitFor(() => repo.leases('h', team), (l) => l.any((x) => x.holder?.session == waiter), what: 'granted to the waiter');
    expect(moved.single.requestedBy, isNull);

    // Owner answers only for its own local sessions.
    await expectLater(
      repo.respondLease('h', team, TeamLease(resource: 'staging-db', lease: moved.single.lease, holder: const TeamLeaseHolder(user: 'jose', session: 'nope@live')), TeamLeaseAnswer.refuse),
      throwsA(isA<TeamException>()),
    );
  }, skip: dir == null ? 'AGENTD_TEST_DIR not set' : false, timeout: const Timeout(Duration(minutes: 3)));
}
