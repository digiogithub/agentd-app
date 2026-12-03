import 'dart:convert';
import 'dart:typed_data';

import 'package:agentd_app/src/team/team.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Matcher throwsRoster(RosterErrorKind kind) => throwsA(isA<RosterException>().having((e) => e.kind, 'kind', kind));

void main() {
  late Fixture f;
  setUp(() => f = Fixture());

  test('genesis', () async {
    final raw = rawOf(await f.body(1));
    final st = await signedRoster(f.ana, raw, 1, genesisPrev);
    final g = st.statement.sha256Hex();
    final r = verifyRosterGenesis(st, raw, expectedGenesisHash: g);
    expect(r.hash, g);
    expect(r.body.team, 'acme');
    expect(r.raw, raw);
    // Without an expected hash (the admin creating the team) it still verifies.
    verifyRosterGenesis(st, raw);
    expect(() => verifyRosterGenesis(st, raw, expectedGenesisHash: h64), throwsRoster(RosterErrorKind.genesis));
    expect(() => verifyRosterGenesis(st, Uint8List.fromList([0x20, ...raw]), expectedGenesisHash: g), throwsRoster(RosterErrorKind.bodyMismatch));
    // Signed by beto, who is not in the genesis roster.
    final foreign = await signedRoster(f.beto, raw, 1, genesisPrev);
    expect(() => verifyRosterGenesis(foreign, raw), throwsRoster(RosterErrorKind.notAdmin));
    // Version 2 is not a genesis.
    final raw2 = rawOf(await f.body(2));
    final v2 = await signedRoster(f.ana, raw2, 2, g);
    expect(() => verifyRosterGenesis(v2, raw2), throwsRoster(RosterErrorKind.genesis));
  });

  test('chain updates and refusals', () async {
    final graw = rawOf(await f.body(1));
    final gst = await signedRoster(f.ana, graw, 1, genesisPrev);
    final g = gst.statement.sha256Hex();
    final c = RosterChain.genesis(gst, graw, g);
    expect(c.genesisHash, g);
    expect(c.head.hash, g);

    final raw2 = rawOf(await f.body(2, withBeto: true));
    final st2 = await signedRoster(f.ana, raw2, 2, g);
    expect(() => c.accept(st2, Uint8List.fromList([...raw2, 0x20])), throwsRoster(RosterErrorKind.bodyMismatch));
    final tampered = SignedStatement(
      RosterStatement(team: 'acme', version: 2, prev: g, body: sha256Hex(raw2), issuedAt: '2026-12-02T11:00:00Z'),
      kid: st2.kid,
      sig: st2.sig,
    );
    expect(() => c.accept(tampered, raw2), throwsA(isA<TeamSignatureException>()));
    // The signer is admin only in the new version (beto is not even there in v1).
    final byBeto = await signedRoster(f.beto, raw2, 2, g);
    expect(() => c.accept(byBeto, raw2), throwsRoster(RosterErrorKind.notAdmin));
    final wrongPrev = await signedRoster(f.ana, raw2, 2, h64);
    expect(() => c.accept(wrongPrev, raw2), throwsRoster(RosterErrorKind.fork));
    final raw3gap = rawOf(await f.body(3, withBeto: true));
    final gap = await signedRoster(f.ana, raw3gap, 3, g);
    expect(() => c.accept(gap, raw3gap), throwsRoster(RosterErrorKind.gap));
    // Body version differs from the statement's.
    final rawV1 = rawOf(await f.body(1, withBeto: true));
    final st2v1 = await signedRoster(f.ana, rawV1, 2, g);
    expect(() => c.accept(st2v1, rawV1), throwsRoster(RosterErrorKind.bodyMismatch));
    expect(c.head.version, 1);

    c.accept(st2, raw2);
    final h2 = c.head.hash;
    expect(c.head.body.members, hasLength(2));
    expect(() => c.accept(st2, raw2), throwsRoster(RosterErrorKind.equal));
    expect(() => c.accept(gst, graw), throwsRoster(RosterErrorKind.older));
    // Another version 2: a fork at the head.
    final rawF = rawOf(await f.body(2, withBeto: true, name: 'Other'));
    final fork = await signedRoster(f.ana, rawF, 2, g);
    expect(() => c.accept(fork, rawF), throwsRoster(RosterErrorKind.fork));
    // Version 3 signed by beto (member, non-admin device) is refused.
    final raw3 = rawOf(await f.body(3, withBeto: true));
    final v3beto = await signedRoster(f.beto, raw3, 3, h2);
    expect(() => c.accept(v3beto, raw3), throwsRoster(RosterErrorKind.notAdmin));
    final st3 = await signedRoster(f.ana, raw3, 3, h2);
    // verifyRosterUpdate is the same check without the chain object.
    final next = verifyRosterUpdate(c.head, st3, raw3);
    expect(next.version, 3);
    c.accept(st3, raw3);
    expect(c.head.hash, next.hash);

    // Restore from a persisted head.
    final r = RosterChain.restore(g, c.head.statement, c.head.raw);
    expect(r.head.hash, c.head.hash);
    expect(() => RosterChain.restore(g, c.head.statement, raw2), throwsRoster(RosterErrorKind.bodyMismatch));
    RosterChain.restore(g, gst, graw);
  });

  test('body validation', () async {
    final base = (await f.body(1, withBeto: true)).toJson();
    RosterBody.parse(utf8.encode(jsonEncode(base)));
    Map<String, Object?> copy() => jsonDecode(jsonEncode(base)) as Map<String, Object?>;
    List<Map<String, Object?>> members(Map<String, Object?> b) => (b['members'] as List).cast<Map<String, Object?>>();
    Map<String, Object?> dev(Map<String, Object?> b, int i) => (members(b)[i]['devices'] as List).cast<Map<String, Object?>>()[0];
    final anaDev = Map<String, Object?>.of(dev(base, 0));
    final bad = <String, void Function(Map<String, Object?>)>{
      'team': (b) => b['team'] = 'A',
      'version': (b) => b['version'] = 0,
      'version float': (b) => b['version'] = 1.5,
      'no members': (b) => b['members'] = null,
      'user': (b) => members(b)[1]['user'] = 'Beto',
      'dup user': (b) => members(b)[1]['user'] = 'ana',
      'role': (b) => members(b)[1]['role'] = 'owner',
      'display newline': (b) => members(b)[1]['display'] = 'a\nb',
      'display long': (b) => members(b)[1]['display'] = 'ñ' * 65,
      'expires': (b) => members(b)[1]['expires'] = 'tomorrow',
      'host key': (b) => (members(b)[1]['hosts'] as List)[0]['key'] = 'AAAA',
      'dup host': (b) => (members(b)[1]['hosts'] as List)[0]['key'] = hostKey(1),
      'kid mismatch': (b) => dev(b, 1)['kid'] = anaDev['kid'],
      'dup kid': (b) => (members(b)[1]['devices'] as List)[0] = {...anaDev, 'admin': false},
      'bad der': (b) => dev(b, 1)['pub'] = b64urlEncode(utf8.encode('junk')),
      'level': (b) => dev(b, 1)['level'] = 'tpm',
      'hw type': (b) => dev(b, 1)['hw'] = 'true',
      'no admin device': (b) => dev(b, 0)['admin'] = false,
      'admin dev of member': (b) => dev(b, 1)['admin'] = true,
      'area': (b) => members(b)[1]['areas'] = ['db/'],
      'area glob': (b) => members(b)[1]['areas'] = ['[db'],
      'area space': (b) => members(b)[1]['areas'] = ['d b'],
      'channel': (b) => (b['channels'] as List)[0]['name'] = '#x',
      'dup channel': (b) => (b['channels'] as List).add((b['channels'] as List)[0]),
      'channel ref': (b) => (b['channels'] as List)[0]['post'] = ['zoe'],
      'resource mode': (b) => (b['resources'] as List)[0]['mode'] = 'shared:0',
      'mode leading0': (b) => (b['resources'] as List)[0]['mode'] = 'shared:03',
      'mode too many': (b) => (b['resources'] as List)[0]['mode'] = 'shared:1001',
      'max lease': (b) => (b['resources'] as List)[0]['max_lease'] = '0s',
      'steward': (b) => (b['resources'] as List)[0]['stewards'] = ['zoe'],
      'steward star': (b) => (b['resources'] as List)[0]['stewards'] = ['*'],
      'dup resource': (b) => (b['resources'] as List).add((b['resources'] as List)[0]),
      'ask outbound': (b) => (b['policy'] as Map)['ask_outbound'] = 'always',
      'ask ttl': (b) => (b['policy'] as Map)['ask_ttl'] = 'soon',
      'retention': (b) => (b['policy'] as Map)['retention'] = '-1h',
      'max msg': (b) => (b['policy'] as Map)['max_msg_bytes'] = -1,
      'policy type': (b) => b['policy'] = [],
    };
    for (final e in bad.entries) {
      final b = copy();
      e.value(b);
      expect(() => RosterBody.parse(utf8.encode(jsonEncode(b))), throwsRoster(RosterErrorKind.badRoster), reason: e.key);
    }
    expect(() => RosterBody.parse(utf8.encode('{"team":"acme"} {}')), throwsRoster(RosterErrorKind.badRoster));
    expect(() => RosterBody.parse(utf8.encode('[]')), throwsRoster(RosterErrorKind.badRoster));
    expect(() => RosterBody.parse(Uint8List(RosterLimits.maxRosterBytes + 1)), throwsRoster(RosterErrorKind.badRoster));
    final ok = copy();
    (ok['resources'] as List)[0]['mode'] = 'shared:3';
    ok['future_field'] = {'x': 1}; // unknown fields are ignored
    RosterBody.parse(utf8.encode(jsonEncode(ok)));
  });

  test('device fields hw and level round trip', () async {
    final raw = rawOf(await f.body(1, withBeto: true));
    final b = RosterBody.parse(raw);
    final (m, d) = b.deviceByKid((await f.beto.current())!.kid)!;
    expect(m.user, 'beto');
    expect(d.name, 'pixel');
    expect(d.hw, isTrue);
    expect(d.level, KeyLevel.tee);
    expect(d.admin, isFalse);
    expect(b.memberByHostKey(hostKey(2))?.user, 'beto');
    expect(b.memberByHostKey(hostKey(9)), isNull);
    expect(b.memberByUser('ana')!.isAdmin, isTrue);
  });

  test('area matching', () {
    for (final (p, a, ok) in [
      ('db', 'db', true),
      ('db', 'db/x', true),
      ('db', 'dbx', false),
      ('infra/*', 'infra/x', true),
      ('infra/*', 'infra/x/y', true),
      ('infra/*', 'infra', false),
      ('*', 'anything', true),
      ('web-?', 'web-1', true),
      ('web-?', 'web-12', false),
      ('web-[0-9]', 'web-7', true),
      ('web-[^0-9]', 'web-7', false),
      ('[db', 'db', false),
    ]) {
      expect(areaMatches(p, a), ok, reason: '$p ~ $a');
    }
    expect(validAreaPattern('infra/*'), isTrue);
    expect(validAreaPattern('db/'), isFalse);
    expect(validAreaPattern('[db'), isFalse);
    expect(validAreaPattern('a\\'), isFalse);
    expect(validArea('infra/k8s'), isTrue);
    expect(validArea('Infra'), isFalse);
  });

  test('reviewers, expiry and policy defaults', () async {
    final base = await f.body(1, withBeto: true);
    final b = RosterBody(
      team: base.team,
      version: 1,
      members: [
        ...base.members,
        TeamMember(user: 'obs', role: TeamRole.observer, devices: [await deviceOf(f.eve, 'x')], areas: const ['db']),
        const TeamMember(user: 'nodev', role: TeamRole.member, areas: ['*']),
      ],
    );
    expect(b.reviewersForArea('db'), ['beto']);
    expect(b.reviewersForArea('db/users'), ['beto']);
    expect(b.reviewersForArea('db', excludeUser: 'beto'), isEmpty);
    expect(b.reviewersForArea('infra/k8s'), ['ana']);
    expect(b.reviewersForArea('infra'), isEmpty);
    expect(b.memberByUser('obs')!.canAct, isFalse);
    const m = TeamMember(user: 'x', role: TeamRole.member, expires: '2026-12-02T10:00:00Z');
    final now = DateTime.utc(2026, 12, 2, 10);
    expect(m.expired(now), isTrue);
    expect(m.expired(now.subtract(const Duration(seconds: 1))), isFalse);
    expect(const TeamMember(user: 'x', role: TeamRole.member).expired(now), isFalse);
    const p = TeamPolicy();
    expect(p.effectiveAskOutbound, AskOutbound.direct);
    expect(p.effectiveAskTtl, RosterLimits.defaultAskTtl);
    expect(p.effectiveRetention, RosterLimits.defaultRetention);
    expect(p.effectiveMaxMsgBytes, RosterLimits.maxMsgBytes);
  });
}
