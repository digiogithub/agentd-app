// Team groups (design §18): roster additions, group statements, the ledger
// fold and its ACL. Mirrors agentd internal/team/group_test.go.

import 'dart:convert';

import 'package:agentd_app/src/team/team.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const _users = [
  ('ana', TeamRole.admin),
  ('beto', TeamRole.member),
  ('cris', TeamRole.member),
  ('dora', TeamRole.observer),
  ('gus', TeamRole.guest),
];

/// ana admin, beto member, cris member, dora observer, gus guest.
/// backend: open, owners ana, members beto; ops: approval, owners cris;
/// sec: closed, members ana. Channels: general, backend-ci (backend), sec (sec).
class GroupFixture {
  final keys = {for (final (u, _) in _users) u: key(u == 'ana' ? 'ana-desktop' : '$u-phone')};

  Future<RosterBody> body(
    int version, {
    List<TeamGroup>? groups,
    String groupsCreate = '',
    Map<String, int> since = const {},
    Map<String, SoftwareDeviceKey> devices = const {},
    Set<String> drop = const {},
  }) async => RosterBody(
    team: 'acme',
    version: version,
    name: 'Acme',
    members: [
      for (final (i, (u, role)) in _users.indexed)
        if (!drop.contains(u))
          TeamMember(
            user: u,
            role: role,
            hosts: [TeamHost(key: hostKey(i + 1))],
            devices: [await deviceOf(devices[u] ?? keys[u]!, 'dev', admin: role == TeamRole.admin)],
            since: since[u] ?? 0,
          ),
    ],
    channels: const [
      TeamChannel(name: 'general'),
      TeamChannel(name: 'backend-ci', group: 'backend'),
      TeamChannel(name: 'sec', group: 'sec'),
    ],
    groups:
        groups ??
        const [
          TeamGroup(name: 'backend', display: 'Backend', owners: ['ana'], members: ['beto']),
          TeamGroup(name: 'ops', display: 'Ops', owners: ['cris'], join: GroupJoin.approval),
          TeamGroup(name: 'sec', members: ['ana'], join: GroupJoin.closed),
        ],
    policy: TeamPolicy(groupsCreate: groupsCreate),
  );
}

/// Builds signed entries and keeps the incremental state.
class Ledger {
  Ledger(this.f, RosterBody body) : s = GroupState.fold(body);

  final GroupFixture f;
  GroupState s;
  final entries = <LedgerEntry>[];
  DateTime at = DateTime.utc(2026, 12, 3, 10);

  /// Fills team, user, seq, prev, roster and at from the state.
  GroupStatement stmt(String user, GroupStatement st) {
    final (seq, prev) = s.head(user).next;
    at = at.add(const Duration(minutes: 1));
    return modify(st, {'team': 'acme', 'user': user, 'seq': seq, 'prev': prev, 'roster': s.roster.version, 'at': formatTeamTime(at)});
  }

  Future<SignedGroupStatement> sign(String signer, GroupStatement st, {SoftwareDeviceKey? key}) => signStatement(key ?? f.keys[signer]!, st);

  /// Signs [st] as [user] and appends it: the produced state, or the refusal code.
  Future<String> add(String user, GroupStatement st, {SoftwareDeviceKey? key}) async {
    final sst = await sign(user, stmt(user, st), key: key);
    final e = LedgerEntry(s.lseq + 1, sst);
    try {
      final state = s.append(e, now: at);
      entries.add(e);
      return state;
    } on GroupException catch (err) {
      return err.code;
    }
  }

  String request(String group, String user) =>
      s.group(group)?.pending.where((r) => r.user == user).firstOrNull?.request ?? h64;
}

/// [testKey] with deterministic (RFC 6979) signatures, like the Go tests.
SoftwareDeviceKey key(String label) => SoftwareDeviceKey(privateScalar: sha256(utf8.encode('agentd-team test key $label')), deterministic: true);

GroupStatement modify(GroupStatement st, Map<String, Object?> fields) => GroupStatement.fromJson({...st.toJson(), ...fields});

GroupStatement create(String g, [String display = '', String join = GroupJoin.open]) =>
    GroupStatement(type: GroupStatementType.create, team: '', user: '', seq: 0, prev: '', roster: 0, group: g, display: display, join: join, at: '');
GroupStatement join(String g) => GroupStatement(type: GroupStatementType.join, team: '', user: '', seq: 0, prev: '', roster: 0, group: g, at: '');
GroupStatement leave(String g) => GroupStatement(type: GroupStatementType.leave, team: '', user: '', seq: 0, prev: '', roster: 0, group: g, at: '');
GroupStatement approve(String g, String member, String request, String decision) => GroupStatement(
  type: GroupStatementType.approve,
  team: '',
  user: '',
  seq: 0,
  prev: '',
  roster: 0,
  group: g,
  member: member,
  request: request,
  decision: decision,
  at: '',
);

SignedGroupStatement tamper(SignedGroupStatement s, Map<String, Object?> fields) =>
    SignedStatement(modify(s.statement, fields), kid: s.kid, sig: s.sig);

String _code(void Function() f) {
  try {
    f();
  } on GroupException catch (e) {
    return e.code;
  }
  return '';
}

void main() {
  late GroupFixture f;
  setUp(() => f = GroupFixture());

  test('group statement bytes', () {
    const base = GroupStatement.join(team: 'acme', user: 'beto', seq: 2, prev: '', roster: 4, group: 'web', at: '2026-12-03T10:00:00Z');
    final b = modify(base, {'prev': h64});
    expect(
      utf8.decode(GroupStatement.create(team: 'acme', user: 'beto', seq: 1, prev: '-', roster: 4, group: 'web', at: '2026-12-03T10:00:00Z').bytes()),
      'agentd-team/1 group_create\nteam=acme\nuser=beto\nseq=1\nprev=-\nroster=4\ngroup=web\ndisplay=\njoin=open\nat=2026-12-03T10:00:00Z\n',
    );
    expect(
      utf8.decode(modify(b, {'type': 'group_leave'}).bytes()),
      'agentd-team/1 group_leave\nteam=acme\nuser=beto\nseq=2\nprev=$h64\nroster=4\ngroup=web\nat=2026-12-03T10:00:00Z\n',
    );
    expect(
      utf8.decode(modify(b, {'type': 'group_approve', 'member': 'cris', 'request': h64, 'decision': 'deny'}).bytes()),
      'agentd-team/1 group_approve\nteam=acme\nuser=beto\nseq=2\nprev=$h64\nroster=4\ngroup=web\nmember=cris\nrequest=$h64\ndecision=deny\nat=2026-12-03T10:00:00Z\n',
    );
    // Empty display is not written on the wire but is in the bytes.
    expect(GroupStatement.create(team: 'acme', user: 'beto', seq: 1, prev: '-', roster: 4, group: 'web', at: 'x').toJson().containsKey('display'), isFalse);
    for (final (name, fields) in [
      ('bad type', {'type': 'group_kick'}),
      ('seq 0', {'seq': 0}),
      ('genesis prev with seq 2', {'prev': '-'}),
      ('hash prev with seq 1', {'seq': 1}),
      ('roster 0', {'roster': 0}),
      ('bad group', {'group': 'Web'}),
      ('bad user', {'user': 'Beto'}),
      ('display in a join', {'display': 'x'}),
      ('join in a join', {'join': 'open'}),
      ('member in a join', {'member': 'cris'}),
      ('decision in a join', {'decision': 'approve'}),
      ('bad time', {'at': '2026-12-03 10:00'}),
    ]) {
      expect(() => modify(b, fields).bytes(), throwsA(isA<TeamFormatException>()), reason: name);
    }
    final cr = modify(b, {'type': 'group_create', 'join': 'open'});
    cr.bytes();
    expect(() => modify(cr, {'join': ''}).bytes(), throwsA(isA<TeamFormatException>()));
    expect(() => modify(cr, {'join': 'invite'}).bytes(), throwsA(isA<TeamFormatException>()));
    expect(() => modify(cr, {'display': 'a\tb'}).bytes(), throwsA(isA<TeamFormatException>()));
    expect(() => modify(cr, {'display': 'x' * 129}).bytes(), throwsA(isA<TeamFormatException>()));
    modify(cr, {'display': 'x' * 128}).bytes();
    final ap = modify(b, {'type': 'group_approve', 'member': 'cris', 'request': h64, 'decision': 'approve'});
    ap.bytes();
    expect(() => modify(ap, {'decision': 'maybe'}).bytes(), throwsA(isA<TeamFormatException>()));
    expect(() => modify(ap, {'request': 'abc'}).bytes(), throwsA(isA<TeamFormatException>()));
    expect(() => modify(ap, {'join': 'open'}).bytes(), throwsA(isA<TeamFormatException>()));
    expect(modify(b, {'seq': 0}).hash, '');
    expect(b.hash, sha256Hex(b.bytes()));
    expect(() => GroupStatement.fromJson({'seq': -1}), throwsA(isA<TeamFormatException>()));
    expect(() => GroupStatement.fromJson({'roster': '3'}), throwsA(isA<TeamFormatException>()));
  });

  test('freshness window', () {
    const st = GroupStatement.join(team: 'acme', user: 'beto', seq: 1, prev: '-', roster: 3, group: 'web', at: '2026-12-03T10:00:00Z');
    final at = DateTime.utc(2026, 12, 3, 10);
    st.checkFresh(at);
    st.checkFresh(at.add(const Duration(hours: 1)));
    st.checkFresh(at.subtract(const Duration(minutes: 5)));
    expect(() => st.checkFresh(at.add(const Duration(hours: 1, seconds: 1))), throwsA(isA<TeamFormatException>()));
    expect(() => st.checkFresh(at.subtract(const Duration(minutes: 5, seconds: 1))), throwsA(isA<TeamFormatException>()));
  });

  test('roster groups validate', () async {
    final ok = await f.body(3);
    ok.validate();
    Future<void> bad(String name, RosterBody Function(RosterBody) mut) async {
      final b = RosterBody.fromJson(jsonDecode(jsonEncode(mut(await f.body(3)).toJson())) as Map<String, Object?>);
      expect(b.validate, throwsA(isA<RosterException>().having((e) => e.kind, 'kind', RosterErrorKind.badRoster)), reason: name);
    }

    RosterBody withGroups(RosterBody b, List<TeamGroup> g) => RosterBody(
      team: b.team,
      version: b.version,
      name: b.name,
      members: b.members,
      channels: b.channels,
      groups: g,
      policy: b.policy,
    );
    RosterBody withChannels(RosterBody b, List<TeamChannel> c) =>
        RosterBody(team: b.team, version: b.version, name: b.name, members: b.members, channels: c, groups: b.groups, policy: b.policy);
    await bad('duplicate group', (b) => withGroups(b, [...b.groups, const TeamGroup(name: 'ops')]));
    await bad('bad group name', (b) => withGroups(b, [const TeamGroup(name: 'Back end'), ...b.groups.skip(1)]));
    await bad('unknown owner', (b) => withGroups(b, [const TeamGroup(name: 'x', owners: ['zoe'])]));
    await bad('star member', (b) => withGroups(b, [const TeamGroup(name: 'x', members: ['*'])]));
    await bad('duplicate member', (b) => withGroups(b, [const TeamGroup(name: 'x', members: ['beto', 'beto'])]));
    await bad('bad join', (b) => withGroups(b, [const TeamGroup(name: 'x', join: 'invite')]));
    await bad('display control', (b) => withGroups(b, [const TeamGroup(name: 'x', display: 'a\tb')]));
    await bad('channel bad group', (b) => withChannels(b, [const TeamChannel(name: 'c', group: 'Back')]));
    await bad('channel named as group', (b) => withChannels(b, [...b.channels, const TeamChannel(name: 'ops')]));
    await bad('channel of other group', (b) => withChannels(b, [const TeamChannel(name: 'sec', group: 'backend')]));
    expect((await f.body(3, since: {'beto': 4})).validate, throwsA(isA<RosterException>()), reason: 'since after version');
    await bad('too many groups', (b) => withGroups(b, [for (var i = 0; i <= GroupLimits.maxGroups; i++) TeamGroup(name: 'g$i')]));
    final badPolicy = (await f.body(3)).toJson()..['policy'] = {'groups_create': 'anyone'};
    expect(() => RosterBody.fromJson(badPolicy).validate(), throwsA(isA<RosterException>()));

    // Valid variants: since = version, admins-only policy, a group's own channel.
    final v = await f.body(3, since: {'beto': 3}, groupsCreate: GroupsCreate.admins);
    withChannels(v, [...v.channels, const TeamChannel(name: 'ops', group: 'ops')]).validate();
    expect(v.groupByName('backend')!.effectiveJoin, GroupJoin.open);
    expect(const TeamPolicy().effectiveGroupsCreate, GroupsCreate.members);
    // The new fields round trip through toJson and parse.
    final raw = utf8.encode(jsonEncode(v.toJson()));
    final back = RosterBody.parse(raw);
    expect(jsonEncode(back.toJson()), utf8.decode(raw));
    expect(back.members[1].since, 3);
    expect(back.policy.groupsCreate, GroupsCreate.admins);
    expect(back.channels[1].group, 'backend');
    // A body without groups marshals exactly as before groups existed.
    final old = jsonEncode((await Fixture().body(1, withBeto: true)).toJson());
    expect(old.contains('group'), isFalse);
    expect(old.contains('since'), isFalse);
  });

  test('ledger rules', () async {
    final body = await f.body(3);
    final l = Ledger(f, body);
    final steps = <(String, String, GroupStatement Function(), String)>[
      ('member creates', 'beto', () => create('web', 'Web'), 'created'),
      ('name taken by a ledger group', 'cris', () => create('web'), 'conflict'),
      ('name taken by a roster group', 'cris', () => create('backend'), 'conflict'),
      ('name taken by a channel', 'cris', () => create('general'), 'conflict'),
      ('observer cannot create', 'dora', () => create('watch'), 'forbidden'),
      ('guest cannot create', 'gus', () => create('ext'), 'forbidden'),
      ('open join', 'cris', () => join('web'), 'member'),
      ('join twice', 'cris', () => join('web'), 'conflict'),
      ('join unknown', 'cris', () => join('nope'), 'not_found'),
      ('guest cannot join', 'gus', () => join('web'), 'forbidden'),
      ('closed group', 'beto', () => join('sec'), 'forbidden'),
      ('roster member cannot leave', 'beto', () => leave('backend'), 'conflict'),
      ('roster owner cannot leave', 'ana', () => leave('backend'), 'conflict'),
      ('leave without membership', 'dora', () => leave('web'), 'conflict'),
      ('member leaves', 'cris', () => leave('web'), 'left'),
      ('last member dissolves', 'beto', () => leave('web'), 'dissolved'),
      ('dissolved name is free', 'cris', () => create('web', 'Web 2', GroupJoin.approval), 'created'),
      ('approval join', 'beto', () => join('ops'), 'pending'),
      ('request twice', 'beto', () => join('ops'), 'conflict'),
      ('non-owner cannot approve', 'dora', () => approve('ops', 'beto', l.request('ops', 'beto'), GroupDecision.approve), 'forbidden'),
      ('wrong request hash', 'cris', () => approve('ops', 'beto', h64, GroupDecision.approve), 'conflict'),
      ('owner approves', 'cris', () => approve('ops', 'beto', l.request('ops', 'beto'), GroupDecision.approve), 'approved'),
      ('observer asks', 'dora', () => join('ops'), 'pending'),
      ('admin denies', 'ana', () => approve('ops', 'dora', l.request('ops', 'dora'), GroupDecision.deny), 'denied'),
      ('approve a gone request', 'cris', () => approve('ops', 'dora', h64, GroupDecision.approve), 'conflict'),
      ('ask again', 'dora', () => join('web'), 'pending'),
      ('leave withdraws a request', 'dora', () => leave('web'), 'withdrawn'),
    ];
    for (final (name, user, st, want) in steps) {
      expect(await l.add(user, st()), want, reason: name);
    }
    final s = l.s;
    for (final MapEntry(:key, :value) in {
      'backend': ['ana', 'beto'],
      'ops': ['beto', 'cris'],
      'sec': ['ana'],
      'web': ['cris'],
    }.entries) {
      expect(s.group(key)!.members, value, reason: key);
    }
    final web = s.group('web')!;
    expect((web.source, web.join, web.display), (GroupSource.ledger, GroupJoin.approval, 'Web 2'));
    expect(web.owners, ['cris']);
    expect(web.channels, ['web']);
    expect(s.group('backend')!.channels, ['backend', 'backend-ci']);
    expect(s.groupsOf('beto'), ['backend', 'ops']);
    expect(s.pendingOf('beto'), isEmpty);
    expect(s.approvers('ops'), ['cris']);
    expect(s.approvers('sec'), ['ana']);
    expect(s.approvers('nope'), isEmpty);

    // The full fold of the accepted entries is the incremental state.
    final folded = GroupState.fold(body, l.entries);
    expect(folded.problems, isEmpty);
    expect(jsonEncode(folded.result('cris').toJson()), jsonEncode(s.result('cris').toJson()));
    for (final (u, _) in _users) {
      expect((folded.head(u).seq, folded.head(u).hash), (s.head(u).seq, s.head(u).hash));
    }
    // team_groups-like round trip.
    final r = s.result('cris');
    expect(jsonEncode(GroupsResult.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, Object?>).toJson()), jsonEncode(r.toJson()));
    expect((r.team, r.rosterVersion, r.lseq, r.groupsCreate, r.canCreate), ('acme', 3, l.entries.length, 'members', true));
  });

  test('statement builders from the groups answer', () async {
    final l = Ledger(f, await f.body(3));
    await l.add('beto', join('ops'));
    final r = l.s.result('beto');
    final at = formatTeamTime(l.at.add(const Duration(minutes: 1)));
    final leaveSt = r.leaveStatement('ops', team: 'acme', at: at);
    expect((leaveSt.user, leaveSt.seq, leaveSt.prev, leaveSt.roster), ('beto', 2, l.s.head('beto').hash, 3));
    expect(l.s.check(await l.sign('beto', leaveSt)), GroupResultState.withdrawn);
    final cr = l.s.result('cris');
    final req = cr.group('ops')!.pending.single;
    final ap = cr.approveStatement('ops', req, decision: GroupDecision.approve, team: 'acme', at: at);
    expect(l.s.check(await l.sign('cris', ap), now: l.at), GroupResultState.approved);
    expect(l.s.check(await l.sign('cris', cr.createStatement('new', display: 'New', team: 'acme', at: at))), GroupResultState.created);
    expect(l.s.check(await l.sign('cris', cr.joinStatement('backend', team: 'acme', at: at))), GroupResultState.member);
  });

  test('check chain', () async {
    final body = await f.body(3);
    final l = Ledger(f, body);
    expect(await l.add('beto', create('web')), 'created');
    final now = l.at;
    final st = l.stmt('cris', join('web'));
    final good = await l.sign('cris', st);
    final cases = <(String, SignedGroupStatement, DateTime?, String)>[
      ('stale seq', await l.sign('cris', modify(st, {'seq': 2, 'prev': h64})), now, 'conflict'),
      ("another user's key", await l.sign('beto', st), now, 'forbidden'),
      ('signature tampered', tamper(good, {'group': 'ops'}), now, 'forbidden'),
      ('unknown key', await l.sign('cris', st, key: key('stranger')), now, 'forbidden'),
      ('other team', await l.sign('cris', modify(st, {'team': 'other'})), now, 'invalid'),
      ('too old', good, now.add(const Duration(hours: 2)), 'invalid'),
      ('from the future', good, now.subtract(const Duration(minutes: 10)), 'invalid'),
      ('not a member', await l.sign('cris', modify(st, {'user': 'zoe'})), now, 'forbidden'),
      ('malformed', SignedStatement(modify(st, {'group': 'Web'}), kid: good.kid, sig: good.sig), now, 'invalid'),
    ];
    for (final (name, sst, at, code) in cases) {
      expect(_code(() => l.s.check(sst, now: at)), code, reason: name);
    }
    expect(l.s.check(good), GroupResultState.member);
    expect(_code(() => l.s.append(LedgerEntry(l.s.lseq, good), now: now)), 'forbidden');
    // A refused append changes nothing.
    expect(l.s.lseq, 1);
    expect(l.s.head('cris').seq, 0);
    expect(groupErrorCode(const TeamFormatException('x')), 'invalid');
    expect(groupErrorCode(const TeamSignatureException('x')), 'forbidden');
    expect(groupErrorCode(Exception('x')), isNull);
  });

  group('admin overrides', () {
    late Ledger l;
    setUp(() async {
      l = Ledger(f, await f.body(3));
      for (final (u, st) in [('beto', create('web')), ('cris', join('web')), ('dora', join('backend')), ('cris', join('backend'))]) {
        expect(await l.add(u, st), isNot(anyOf('conflict', 'forbidden', 'invalid', 'not_found')));
      }
    });

    test('tightened join mode', () async {
      List<TeamGroup> groups(String join, [List<String> members = const ['beto']]) => [
        TeamGroup(name: 'backend', display: 'Backend', owners: const ['ana'], members: members, join: join),
        const TeamGroup(name: 'ops', display: 'Ops', owners: ['cris'], join: GroupJoin.approval),
        const TeamGroup(name: 'sec', members: ['ana'], join: GroupJoin.closed),
      ];
      var gi = GroupState.fold(await f.body(4, groups: groups(GroupJoin.approval)), l.entries).group('backend')!;
      expect(gi.members, ['ana', 'beto']);
      expect([for (final p in gi.pending) p.user], ['dora', 'cris']);
      gi = GroupState.fold(await f.body(4, groups: groups(GroupJoin.closed)), l.entries).group('backend')!;
      expect(gi.members, ['ana', 'beto']);
      expect(gi.pending, isEmpty);
      gi = GroupState.fold(await f.body(4, groups: groups(GroupJoin.approval, ['beto', 'cris'])), l.entries).group('backend')!;
      expect(gi.members, ['ana', 'beto', 'cris']);
      expect(gi.pending, hasLength(1));
    });

    test('roster definition wins', () async {
      final b = await f.body(4);
      final b2 = await f.body(4, groups: [...b.groups, const TeamGroup(name: 'web', display: 'Web (admin)', owners: ['ana'])]);
      final gi = GroupState.fold(b2, l.entries).group('web')!;
      // beto's create is a no-op; cris's open join still counts.
      expect((gi.source, gi.display), (GroupSource.roster, 'Web (admin)'));
      expect(gi.owners, ['ana']);
      expect(gi.members, ['ana', 'cris']);
    });

    test('admins only create', () async {
      final s = GroupState.fold(await f.body(4, groupsCreate: GroupsCreate.admins), l.entries);
      expect(s.group('web'), isNull);
      expect(s.canCreate('beto'), isFalse);
      expect(s.canCreate('ana'), isTrue);
      expect(s.canCreate('dora'), isFalse);
      expect(s.result('beto').groupsCreate, GroupsCreate.admins);
    });

    test('removed member', () async {
      final b = await f.body(
        4,
        drop: {'cris', 'dora', 'gus'},
        groups: const [
          TeamGroup(name: 'backend', display: 'Backend', owners: ['ana'], members: ['beto']),
          TeamGroup(name: 'ops', display: 'Ops', join: GroupJoin.approval),
          TeamGroup(name: 'sec', members: ['ana'], join: GroupJoin.closed),
        ],
      );
      final s = GroupState.fold(b, l.entries);
      expect(s.group('web')!.members, ['beto']);
      expect(s.head('cris').seq, 0);
      expect(s.problems, isEmpty);
      expect(s.approvers('ops'), ['ana']);
      expect(s.selfOf('cris').nextSeq, 1);
    });

    test('since', () async {
      final s = GroupState.fold(await f.body(4, since: {'cris': 4}), l.entries);
      expect(s.isMember('cris', 'web'), isFalse);
      expect(s.isMember('cris', 'backend'), isFalse);
      expect(s.problems, hasLength(1));
      expect(s.problems.single.user, 'cris');
    });
  });

  test('removed devices and integrity', () async {
    final body = await f.body(3);
    final l = Ledger(f, body);
    expect(await l.add('beto', create('web')), 'created');
    expect(await l.add('cris', join('web')), 'member');
    final newKey = key('cris-new-phone');

    // Version 4 replaces cris's phone: her join, signed by the removed device,
    // has no effect until a statement of the new device endorses it.
    final b4 = await f.body(4, devices: {'cris': newKey});
    final s = GroupState.fold(b4, l.entries);
    expect(s.isMember('cris', 'web'), isFalse);
    expect(s.problems, isEmpty);
    expect(s.head('cris').seq, 1);
    // The strict rule: an entry by the removed device is refused incrementally.
    expect(_code(() => s.check(l.entries[1].signed)), 'conflict'); // already in the chain
    final l2 = Ledger(f, b4)
      ..s = s
      ..at = l.at;
    final e = LedgerEntry(s.lseq + 1, await l2.sign('cris', l2.stmt('cris', join('backend')), key: newKey));
    expect(s.append(e, now: l2.at), 'member');
    final s2 = GroupState.fold(b4, [...l.entries, e]);
    expect(s2.groupsOf('cris'), ['backend', 'ops', 'web']);
    // The old key is refused by check (strict) once it is not in the roster.
    final old = await l2.sign('cris', l2.stmt('cris', join('ops')));
    expect(_code(() => s2.check(old)), 'forbidden');

    // Integrity: a tampered entry truncates that user's chain only.
    final bad = [l.entries[0], LedgerEntry(l.entries[1].lseq, tamper(l.entries[1].signed, {'group': 'ops'}))];
    final s3 = GroupState.fold(body, bad);
    expect(s3.isMember('beto', 'web'), isTrue);
    expect(s3.isMember('cris', 'web'), isFalse);
    expect(s3.problems.single.lseq, 2);
    // Out-of-order positions are refused; a gap in a user's seq truncates.
    final s4 = GroupState.fold(body, [l.entries[1], l.entries[0]]);
    expect(s4.problems, hasLength(1));
    expect(s4.isMember('cris', 'web'), isFalse);
    final gap = LedgerEntry(2, SignedStatement(modify(l.entries[1].statement, {'seq': 2, 'prev': h64}), kid: l.entries[1].signed.kid, sig: ''));
    expect(GroupState.fold(body, [l.entries[0], gap]).problems, hasLength(1));
    // A truncated chain ignores every later entry of that user.
    final more = await l.add('cris', join('backend'));
    expect(more, 'member');
    final s5 = GroupState.fold(body, [l.entries[0], bad[1], l.entries[2]]);
    expect(s5.problems, hasLength(1));
    expect(s5.isMember('cris', 'backend'), isFalse);
  });

  test('group channels', () async {
    final l = Ledger(f, await f.body(3));
    await l.add('beto', create('web'));
    final s = l.s;
    expect(s.channelByName('web')!.group, 'web');
    expect(s.channelByName('general')!.group, '');
    expect(s.channelByName('nope'), isNull);
    expect(s.channelGroup('backend-ci'), 'backend');
    expect(s.channelGroup('backend'), 'backend');
    // Group channels: only effective members.
    expect(s.canRead('beto', 'web'), isTrue);
    expect(s.canRead('cris', 'web'), isFalse);
    expect(s.canRead('beto', 'backend-ci'), isTrue);
    expect(s.canRead('cris', 'backend-ci'), isFalse);
    // Admins have no implicit access.
    expect(s.canRead('ana', 'web'), isFalse);
    expect(s.canRead('ana', 'sec'), isTrue);
    // Team-wide channels keep the §11 rules.
    expect(s.canRead('cris', 'general'), isTrue);
    expect(s.canPost('cris', 'general'), isTrue);
    expect(s.canRead('zoe', 'general'), isFalse);
    // Observers read, never post.
    await l.add('dora', join('backend'));
    expect(s.canRead('dora', 'backend'), isTrue);
    expect(s.canPost('dora', 'backend'), isFalse);
    expect(s.canPost('beto', 'backend'), isTrue);
    expect(s.canPost('beto', 'backend-ci'), isTrue);
    expect(s.canPost('cris', 'backend-ci'), isFalse);
    expect(s.groupChannels('nope'), isEmpty);
  });
}
