// Fixture of the team core tests, mirroring agentd internal/team
// helpers_test.go: ana (admin, admin device), beto (member), eve (outsider).

import 'dart:convert';
import 'dart:typed_data';

import 'package:agentd_app/src/team/team.dart';

final h64 = 'ab' * 32;

/// A stable key from a label (scalar = SHA-256 of it), like the Go tests.
SoftwareDeviceKey testKey(String label) => SoftwareDeviceKey(privateScalar: sha256(utf8.encode('agentd-team test key $label')));

Future<TeamDevice> deviceOf(SoftwareDeviceKey k, String name, {bool admin = false}) async {
  final info = (await k.current())!;
  return TeamDevice(kid: info.kid, pub: info.pub, name: name, hw: true, level: KeyLevel.tee, admin: admin);
}

String hostKey(int seed) => b64urlEncode(List.filled(32, seed));

class Fixture {
  final ana = testKey('ana-desktop');
  final beto = testKey('beto-phone');
  final eve = testKey('eve');

  Future<RosterBody> body(int version, {bool withBeto = false, String name = 'Acme backend'}) async => RosterBody(
    team: 'acme',
    version: version,
    name: name,
    members: [
      TeamMember(
        user: 'ana',
        display: 'Ana',
        role: TeamRole.admin,
        hosts: [TeamHost(key: hostKey(1), label: 'ana-laptop')],
        devices: [await deviceOf(ana, 'desktop', admin: true)],
        areas: const ['infra/*'],
      ),
      if (withBeto)
        TeamMember(
          user: 'beto',
          role: TeamRole.member,
          hosts: [TeamHost(key: hostKey(2), label: 'beto-pc')],
          devices: [await deviceOf(beto, 'pixel')],
          areas: const ['db'],
        ),
    ],
    channels: const [
      TeamChannel(name: 'backend', members: ['*'], post: ['*']),
    ],
    resources: const [
      TeamResource(id: 'staging-db', kind: 'database', mode: 'exclusive', maxLease: '2h', stewards: ['ana']),
    ],
    policy: const TeamPolicy(askOutbound: AskOutbound.direct, askTtl: '24h', retention: '30d', maxMsgBytes: 16384),
  );
}

Uint8List rawOf(RosterBody b) => utf8.encode(jsonEncode(b.toJson()));

Future<SignedStatement<RosterStatement>> signedRoster(SoftwareDeviceKey k, Uint8List raw, int version, String prev) => signStatement(
  k,
  RosterStatement(team: 'acme', version: version, prev: prev, body: sha256Hex(raw), issuedAt: '2026-12-02T10:00:00Z'),
);
