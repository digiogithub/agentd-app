// Team channels wire (design team-channels.md §16.1): the team_* ops, their
// exact args, tolerant result parsing and SessionInfo.team.

import 'package:agentd_app/src/agentd/agentd.dart';
import 'package:agentd_app/src/core/contracts.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_daemon.dart';

Map<String, Object?> reviewWire() => {
  'team': 'acme',
  'ask': 'a17',
  'qhash': 'q' * 64,
  'reviewer': 'beto',
  'decision': 'approve',
  'text': 't' * 64,
  'at': '2026-12-02T10:05:00Z',
  'expires': '2026-12-03T10:00:00Z',
  'kid': 'kbeto',
  'sig': 'SIG',
};

void main() {
  late FakeDaemon d;
  late AgentdClient c;

  setUp(() {
    d = FakeDaemon(serverChunk: 7);
    c = AgentdClient(d.dial, timeout: const Duration(seconds: 2));
  });

  test('team_status: every field, team omitted when null', () async {
    d.answer('team_status', {
      'teams': [
        {'team': 'acme', 'user': 'ana', 'role': 'admin', 'state': 'online', 'roster_version': 7, 'hub_route': 'r1', 'members': 3, 'since': '2026-12-02T09:00:00Z'},
        {'team': 'lab', 'user': 'ana', 'role': 'observer', 'state': 'offline', 'last_error': 'dial: refused'},
      ],
    });
    final list = await c.teamStatus();
    expect(d.lastArgs('team_status'), isEmpty);
    final a = list.first.toContract();
    expect((a.team, a.user, a.role, a.state, a.rosterVersion, a.members, a.isAdmin), ('acme', 'ana', TeamRole.admin, TeamLinkState.online, 7, 3, true));
    expect(a.since, DateTime.utc(2026, 12, 2, 9));
    final b = list[1].toContract();
    expect((b.role, b.state, b.lastError), (TeamRole.observer, TeamLinkState.offline, 'dial: refused'));
    await c.teamStatus(team: 'acme');
    expect(d.lastArgs('team_status'), {'team': 'acme'});
  });

  test('team_members: signed head and the body string untouched', () async {
    d.answer('team_members', {
      'version': 2,
      'statement': {'team': 'acme', 'version': 2, 'prev': 'p' * 64, 'body': 'b' * 64, 'issued_at': '2026-12-02T10:00:00Z', 'kid': 'kana', 'sig': 'SIG'},
      'body': 'eyJ0ZWFtIjoiYWNtZSJ9',
    });
    final m = await c.teamMembers('acme');
    expect(d.lastArgs('team_members'), {'team': 'acme'});
    expect((m.version, m.body, m.statement.kid, m.statement.sig), (2, 'eyJ0ZWFtIjoiYWNtZSJ9', 'kana', 'SIG'));
    expect(m.statement.fields.keys, ['team', 'version', 'prev', 'body', 'issued_at']);
    expect(m.statement.toJson()['kid'], 'kana');
  });

  test('team_pending and team_device_add', () async {
    d.answer('team_pending', {
      'members': [
        {'user': 'carla', 'display': 'Carla', 'role': 'observer', 'host_key': 'HK', 'host_label': 'carla-mac', 'requested_at': '2026-12-02T09:30:00Z'},
      ],
      'devices': [
        {'user': 'beto', 'kid': 'kb2', 'pub': 'PUB', 'name': 'iPad', 'hw': true, 'level': 'se', 'requested_at': '2026-12-02T09:40:00Z'},
        {'user': 'dani', 'kid': 'kd1', 'pub': 'PUB2'},
      ],
    });
    final p = await c.teamPending('acme');
    expect((p.members.single.user, p.members.single.hostLabel, p.members.single.requestedAt, p.members.single.requestedRole), ('carla', 'carla-mac', DateTime.utc(2026, 12, 2, 9, 30), TeamRole.observer));
    expect((p.devices.first.kid, p.devices.first.hw, p.devices.first.level), ('kb2', true, 'se'));
    expect((p.devices[1].hw, p.devices[1].level), (false, 'software'));

    d.answer('team_device_add', {'kid': 'kme', 'state': 'pending'});
    final r = await c.teamDeviceAdd('acme', pub: 'SPKI', name: 'Pixel', hw: true, level: 'strongbox');
    expect(r, ('kme', 'pending'));
    expect(d.lastArgs('team_device_add'), {'team': 'acme', 'pub': 'SPKI', 'name': 'Pixel', 'hw': true, 'level': 'strongbox'});
  });

  test('team_roster_propose sends the statement and the base64url body', () async {
    d.answer('team_roster_propose', {'version': 8});
    final st = {'team': 'acme', 'version': 8, 'kid': 'k', 'sig': 's'};
    expect(await c.teamRosterPropose('acme', statement: st, body: 'Qk9EWQ'), 8);
    expect(d.lastArgs('team_roster_propose'), {'team': 'acme', 'statement': st, 'body': 'Qk9EWQ'});
  });

  test('team_asks: §16.1 shape (from object, nested signed objects)', () async {
    d.answer('team_asks', {
      'asks': [
        {
          'ask': 'a17',
          'team': 'acme',
          'from': {'user': 'ana', 'session': 'claude@api'},
          'to': 'area:db',
          'reviewers': ['beto'],
          'question': 'May I?\nIt locks.',
          'options': ['yes', 'no'],
          'task': 't3',
          'created': '2026-12-02T10:00:00Z',
          'expires': '2026-12-03T10:00:00Z',
          'state': 'pending_owner',
          'qhash': 'q' * 64,
          'review': {
            'statement': {...reviewWire()}..remove('kid')..remove('sig'),
            'kid': 'kbeto',
            'sig': 'SIG',
            'text': 'ok after 20:00',
          },
        },
      ],
    });
    final list = await c.teamAsks('acme', role: 'owner', states: ['pending_owner']);
    expect(d.lastArgs('team_asks'), {
      'team': 'acme',
      'role': 'owner',
      'states': ['pending_owner'],
    });
    final a = list.single.toContract();
    expect((a.ask, a.fromUser, a.fromSession, a.from, a.to, a.state, a.task), ('a17', 'ana', 'claude@api', 'ana/claude@api', 'area:db', TeamAskState.pendingOwner, 't3'));
    expect(a.options, ['yes', 'no']);
    expect(a.createdAt, DateTime.utc(2026, 12, 2, 10));
    final r = a.review!;
    expect((r.reviewer, r.decision, r.text, r.textHash, r.at, r.expires, r.kid, r.sig), ('beto', ReviewDecision.approve, 'ok after 20:00', 't' * 64, '2026-12-02T10:05:00Z', '2026-12-03T10:00:00Z', 'kbeto', 'SIG'));
    expect(list.single.review!.fields['text'], 't' * 64, reason: 'the statement field is the hash; the plain text rides beside it');
  });

  test('team_asks: hub shape (from string, flat signed objects, sibling texts)', () async {
    d.answer('team_asks', {
      'asks': [
        {
          'ask': 'a18',
          'team': 'acme',
          'from': 'ana/claude@api',
          'to': '@beto',
          'question': 'Q',
          'created': '2026-12-02T10:00:00Z',
          'state': 'confirmed',
          'qhash': 'q' * 64,
          'review': reviewWire(),
          'review_text': 'fine',
          'confirm': {'team': 'acme', 'ask': 'a18', 'owner': 'ana', 'decision': 'confirm', 'kid': 'kana', 'sig': 'S2'},
          'confirm_text': 'go ahead',
        },
      ],
    });
    final a = (await c.teamAsks('acme', role: 'agent')).single.toContract();
    expect((a.fromUser, a.fromSession), ('ana', 'claude@api'));
    expect((a.review!.text, a.review!.textHash), ('fine', 't' * 64));
    expect((a.confirm!.owner, a.confirm!.confirmed, a.confirm!.text), ('ana', true, 'go ahead'));
    expect(a.state, TeamAskState.confirmed);
  });

  test('ask answer / confirm / forward args', () async {
    d.answer('team_ask_answer', {'state': 'pending_owner'});
    d.answer('team_ask_confirm', {'state': 'confirmed'});
    d.answer('team_ask_forward', {'ask': 'a19'});
    expect(await c.teamAskAnswer('acme', ask: 'a17', review: reviewWire(), text: 'ok'), 'pending_owner');
    expect(d.lastArgs('team_ask_answer'), {'team': 'acme', 'ask': 'a17', 'review': reviewWire(), 'text': 'ok'});
    expect(await c.teamAskConfirm('acme', ask: 'a17', confirm: {'k': 1}), 'confirmed');
    expect(d.lastArgs('team_ask_confirm'), {
      'team': 'acme',
      'ask': 'a17',
      'confirm': {'k': 1},
    });
    await c.teamAskConfirm('acme', ask: 'a17', confirm: {'k': 1}, text: 'do it at night');
    expect(d.lastArgs('team_ask_confirm')['text'], 'do it at night');
    expect(await c.teamAskForward('acme', ask: 'a17', to: '@carla'), 'a19');
    expect(d.lastArgs('team_ask_forward'), {'team': 'acme', 'ask': 'a17', 'to': '@carla'});
  });

  test('team_join / team_leave', () async {
    d.answer('team_join', {
      'name': 'claude@api',
      'team': 'acme',
      'channels': ['backend'],
      'caps': ['post', 'ask'],
      'delivery': 'digest',
      'outbound': 'review',
    });
    d.answer('team_leave', null);
    final j = await c.teamJoin(name: 'claude@api', team: 'acme', channels: ['backend'], caps: ['post', 'ask'], delivery: 'digest', outbound: 'review');
    expect(d.lastArgs('team_join'), {
      'name': 'claude@api',
      'team': 'acme',
      'channels': ['backend'],
      'caps': ['post', 'ask'],
      'delivery': 'digest',
      'outbound': 'review',
    });
    final tj = j.toContract();
    expect((tj.session, tj.team, tj.delivery, tj.outbound), ('claude@api', 'acme', 'digest', 'review'));
    await c.teamJoin(name: 's', team: 'acme', channels: const [], caps: const []);
    expect(d.lastArgs('team_join'), {'name': 's', 'team': 'acme', 'channels': <String>[], 'caps': <String>[]});
    await c.teamLeave(name: 's', team: 'acme');
    expect(d.lastArgs('team_leave'), {'name': 's', 'team': 'acme'});
    await c.teamLeave(name: 's', team: 'acme', channels: ['backend']);
    expect(d.lastArgs('team_leave')['channels'], ['backend']);
  });

  test('team_board maps members, asks and leases', () async {
    d.answer('team_board', {
      'digest': 'dg',
      'members': [
        {
          'user': 'ana',
          'display': 'Ana',
          'sessions': [
            {
              'name': 'claude@api',
              'status': 'working',
              'attention': true,
              'turn': 4,
              'tasks': [
                {'id': 't1', 'title': 'Pool', 'status': 'blocked', 'note': 'waiting for @beto'},
              ],
              'counts': {'blocked': 1},
            },
          ],
        },
      ],
      'asks': [
        {'ask': 'a17', 'from': 'ana/claude@api', 'to': 'area:db', 'state': 'pending_reviewer', 'age': 90},
      ],
      'leases': [
        {
          'resource': 'staging-db',
          'holder': {'user': 'ana', 'session': 'claude@api'},
          'queue': [
            {'user': 'beto', 'session': 'codex@web'},
          ],
          'expires': '2026-12-02T11:00:00Z',
        },
      ],
    });
    final b = teamBoardFromJson('acme', await c.teamBoard('acme', sinceDigest: 'old'));
    expect(d.lastArgs('team_board'), {'team': 'acme', 'since_digest': 'old'});
    final s = b.members.single.sessions.single;
    expect((s.name, s.status, s.attention, s.turn, s.tasks.single.status, s.tasks.single.note), ('claude@api', AgentStatus.working, true, 4, TaskStatus.blocked, 'waiting for @beto'));
    expect((b.asks.single.state, b.asks.single.age), (TeamAskState.pendingReviewer, const Duration(seconds: 90)));
    final l = b.leases.single;
    expect((l.holder.toString(), l.queue.single.toString(), l.expires), ('ana/claude@api', 'beto/codex@web', DateTime.utc(2026, 12, 2, 11)));
  });

  test('team_outbox / review and team_leases / force', () async {
    d.answer('team_outbox', {
      'items': [
        {'id': 41, 'name': 'claude@api', 'to': 'team:acme/#backend', 'subject': 's', 'body': 'b', 'created_at': '2026-12-02T10:00:00Z'},
      ],
    });
    d.answer('team_outbox_review', null);
    final items = await c.teamOutbox();
    expect(d.lastArgs('team_outbox'), isEmpty);
    expect((items.single.id, items.single.session, items.single.to, items.single.createdAt), (41, 'claude@api', 'team:acme/#backend', DateTime.utc(2026, 12, 2, 10)));
    await c.teamOutboxReview(41, action: 'drop');
    expect(d.lastArgs('team_outbox_review'), {'id': 41, 'action': 'drop'});

    d.answer('team_leases', {
      'leases': [
        {'resource': 'staging-db', 'lease': 'l9', 'holder': {'user': 'ana', 'session': 'claude@api'}, 'mode': 'exclusive', 'token': 42, 'purpose': 'migration', 'expires': '2026-12-02T11:00:00Z'},
      ],
      'queues': [
        {'resource': 'staging-db', 'holder': {'user': 'beto', 'session': 'codex@web'}},
      ],
    });
    d.answer('team_lease_force', null);
    final leases = await c.teamLeases('acme');
    final l = leases.single;
    expect((l.lease, l.token, l.mode, l.purpose, l.queue.single.user), ('l9', 42, 'exclusive', 'migration', 'beto'));
    expect((l.requestedBy, l.answer, l.eta, l.escalation), (null, TeamLeaseAnswer.none, null, ''));

    // A request to give the lease up and the holder's answer (LeaseInfo
    // requested_by / answer / eta) survive the queue merge.
    d.answer('team_leases', {
      'leases': [
        {
          'resource': 'staging-db',
          'lease': 'l9',
          'holder': {'user': 'ana', 'session': 'claude@api'},
          'requested_by': {'user': 'beto', 'session': 'codex@web'},
          'answer': 'eta',
          'eta': '2026-12-02T11:30:00Z',
        },
      ],
      'queues': [
        {'resource': 'staging-db', 'holder': {'user': 'beto', 'session': 'codex@web'}},
      ],
    });
    final r = (await c.teamLeases('acme')).single;
    expect((r.requestedBy?.user, r.requestedBy?.session, r.answer, r.eta, r.queue.single.session), ('beto', 'codex@web', TeamLeaseAnswer.eta, DateTime.utc(2026, 12, 2, 11, 30), 'codex@web'));
    expect(teamLeaseFromJson({'resource': 'x', 'answer': 'refuse', 'escalated': 'refused'}).answer, TeamLeaseAnswer.refuse);
    expect(teamLeaseFromJson({'resource': 'x', 'answer': 'release'}).answer, TeamLeaseAnswer.release);
    await c.teamLeaseForce('acme', statement: {'lease': 'l9', 'kid': 'k', 'sig': 's'});
    expect(d.lastArgs('team_lease_force'), {
      'team': 'acme',
      'statement': {'lease': 'l9', 'kid': 'k', 'sig': 's'},
    });
  });

  test('SessionInfo.team becomes AgentSession.team', () {
    final info = AgentdSessionInfo.fromJson({
      'name': 'claude@api',
      'state': 'running',
      'team': {
        'team': 'acme',
        'channels': ['backend'],
        'caps': ['post', 'board'],
      },
    });
    final s = toAgentSession(info, hostId: 'h');
    expect((s.team!.session, s.team!.team, s.team!.delivery, s.team!.outbound), ('claude@api', 'acme', 'mentions', 'auto'));
    expect(s.team!.channels, ['backend']);
    expect(s.team!.caps, ['post', 'board']);
    expect(toAgentSession(AgentdSessionInfo.fromJson({'name': 'x'}), hostId: 'h').team, isNull);
    expect(withStatus(s, status: AgentStatus.idle).team?.team, 'acme');
  });

  test('team_pause / team_resume answer the status entry', () async {
    d.answer('team_pause', {'team': 'acme', 'user': 'ana', 'role': 'admin', 'state': 'paused'});
    d.answer('team_resume', {'team': 'acme', 'user': 'ana', 'role': 'admin', 'state': 'connecting'});
    expect((await c.teamSetPaused('acme', paused: true)).toContract().state, TeamLinkState.paused);
    expect(d.lastArgs('team_pause'), {'team': 'acme'});
    expect((await c.teamSetPaused('acme', paused: false)).toContract().state, TeamLinkState.connecting);
    expect(d.lastArgs('team_resume'), {'team': 'acme'});
  });

  test('ask states round-trip, verify_failed included', () {
    for (final st in TeamAskState.values) {
      if (st == TeamAskState.unknown) continue;
      expect(teamAskState(teamAskStateWire(st)), st);
    }
    expect(teamAskState('verify_failed'), TeamAskState.verifyFailed);
    expect(teamAskState('something new'), TeamAskState.unknown);
  });

  test('a daemon without team channels answers invalid', () async {
    expect(c.teamStatus(), throwsA(isA<AgentdError>().having((e) => e.code, 'code', AgentdErrorCode.invalid)));
  });

  test('team_groups: groups, self and the chain position', () async {
    d.answer('team_groups', {
      'team': 'acme',
      'roster_version': 3,
      'lseq': 8,
      'groups_create': 'members',
      'can_create': true,
      'groups': [
        {
          'name': 'web',
          'display': 'Web',
          'join': 'open',
          'source': 'ledger',
          'owners': ['beto'],
          'members': ['beto', 'cris'],
          'pending': <Object?>[],
          'channels': ['web'],
        },
        {
          'name': 'ops',
          'join': 'approval',
          'source': 'roster',
          'pinned': ['cris'],
          'owners': ['cris'],
          'members': ['cris'],
          'pending': [
            {'user': 'dora', 'request': 'r' * 64, 'at': '2026-12-03T10:06:00Z', 'lseq': 6},
          ],
          'channels': ['ops'],
        },
      ],
      'self': {'user': 'cris', 'groups': ['ops', 'web'], 'pending': <Object?>[], 'next_seq': 3, 'next_prev': 'p' * 64},
    });
    final r = await c.teamGroups('acme');
    expect(d.lastArgs('team_groups'), {'team': 'acme'});
    final g = r.groups;
    expect((g.team, g.user, g.rosterVersion, g.canCreate, g.adminsOnlyCreate), ('acme', 'cris', 3, true, false));
    expect([for (final x in g.groups) x.name], ['ops', 'web'], reason: 'sorted by name');
    final ops = g.group('ops')!;
    expect((ops.join, ops.fromRoster, ops.label), (TeamGroupJoinMode.approval, true, 'ops'));
    expect(ops.pinned, ['cris']);
    expect(g.group('web')!.pinned, isEmpty);
    expect((ops.pending.single.user, ops.pending.single.request, ops.pending.single.lseq), ('dora', 'r' * 64, 6));
    expect(g.group('web')!.members, ['beto', 'cris']);
    expect(g.mine, ['ops', 'web']);
    expect((r.nextSeq, r.nextPrev), (3, 'p' * 64));
    expect(g.canApprove(ops, isAdmin: false), isTrue);
    expect(g.canApprove(g.group('web')!, isAdmin: false), isFalse);
    expect(g.canApprove(g.group('web')!, isAdmin: true), isTrue);
  });

  test('team_groups: a first statement has prev "-"', () async {
    d.answer('team_groups', {
      'team': 'acme',
      'roster_version': 1,
      'groups': <Object?>[],
      'self': {'user': 'ana', 'groups': <Object?>[], 'pending': <Object?>[], 'next_seq': 1, 'next_prev': '-'},
    });
    final r = await c.teamGroups('acme');
    expect((r.nextSeq, r.nextPrev), (1, '-'));
    expect(r.groups.groups, isEmpty);
  });

  test('team_group_statement sends the flat statement and maps the state', () async {
    d.answer('team_group_statement', {'team': 'acme', 'lseq': 9, 'type': 'group_join', 'group': 'ops', 'user': 'beto', 'state': 'pending'});
    final st = {'type': 'group_join', 'team': 'acme', 'user': 'beto', 'seq': 2, 'prev': 'p' * 64, 'roster': 3, 'group': 'ops', 'at': '2026-12-03T10:03:00Z', 'kid': 'kb', 'sig': 'S'};
    expect(await c.teamGroupStatement('acme', statement: st), TeamGroupResult.pending);
    expect(d.lastArgs('team_group_statement'), {'team': 'acme', 'statement': st});
    for (final s in ['created', 'member', 'pending', 'left', 'withdrawn', 'dissolved', 'approved', 'denied']) {
      expect(teamGroupResult(s).name, s);
    }
    expect(teamGroupResult('new'), TeamGroupResult.unknown);
  });

  test('team_group_ledger pages', () async {
    d.answer('team_group_ledger', {
      'team': 'acme',
      'entries': [
        {'lseq': 5, 'type': 'group_leave'},
      ],
      'head': 9,
      'more': true,
    });
    final r = await c.teamGroupLedger('acme', afterLseq: 4);
    expect(d.lastArgs('team_group_ledger'), {'team': 'acme', 'after_lseq': 4});
    expect((r.entries.single['lseq'], r.head, r.more), (5, 9, true));
    await c.teamGroupLedger('acme');
    expect(d.lastArgs('team_group_ledger'), {'team': 'acme'});
  });

  test('team_join sends group only when given; results and SessionInfo carry it', () async {
    d.on('team_join', (x) => x.ok({'name': 's', 'team': 'acme', 'group': x.args['group'] ?? '', 'channels': x.args['channels'], 'caps': x.args['caps']}));
    final j = await c.teamJoin(name: 's', team: 'acme', group: 'ops', channels: ['ops'], caps: ['post']);
    expect(d.lastArgs('team_join')['group'], 'ops');
    expect(j.toContract().group, 'ops');
    await c.teamJoin(name: 's', team: 'acme', channels: ['general'], caps: ['post']);
    expect(d.lastArgs('team_join').containsKey('group'), isFalse);
    final info = AgentdSessionInfo.fromJson({
      'name': 'claude@api',
      'team': {'team': 'acme', 'group': 'web', 'channels': ['web'], 'caps': ['post']},
    });
    expect(toAgentSession(info, hostId: 'h').team!.group, 'web');
  });

  test('team_board: scope, group filter and row groups', () async {
    d.answer('team_board', {
      'team': 'acme',
      'scope': 'team',
      'groups': ['ops', 'web'],
      'members': [
        {
          'user': 'cris',
          'sessions': [
            {'name': 'claude@x', 'status': 'working', 'group': 'web'},
          ],
        },
      ],
      'asks': <Object?>[],
      'leases': <Object?>[],
      'digest': 'd',
    });
    final b = teamBoardFromJson('acme', await c.teamBoard('acme', scope: 'team', group: 'web'));
    expect(d.lastArgs('team_board'), {'team': 'acme', 'scope': 'team', 'group': 'web'});
    expect((b.scope, b.members.single.sessions.single.group), (TeamBoardScope.team, 'web'));
    expect(b.groups, ['ops', 'web']);
    final plain = teamBoardFromJson('acme', {'members': <Object?>[]});
    expect((plain.scope, plain.group), (TeamBoardScope.groups, ''));
    expect(plain.groups, isEmpty);
  });

  test('push team_group_request carries ids only', () {
    final o = PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'reason': 'team_group_request', 'team': 'acme', 'group': 'ops', 'user': 'beto'})!;
    expect((o.isTeam, o.team, o.group, o.user, o.session, o.ask), (true, 'acme', 'ops', 'beto', '', null));
    expect(PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'reason': 'team_group_request'}), isNull, reason: 'a team push needs the team');
  });

  test('push team_lease carries the lease, resource and cause', () {
    final o = PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'reason': 'team_lease', 'team': 'acme', 'resource': 'ci-runner', 'lease': 'l12', 'cause': 'refused', 'user': 'jose', 'by': 'beto'})!;
    expect((o.isTeam, o.team, o.lease, o.resource, o.cause, o.user, o.session), (true, 'acme', 'l12', 'ci-runner', 'refused', 'jose', ''));
  });

  test('team_lease_respond by the owner names the holder session', () async {
    d.answer('team_lease_respond', null);
    await c.teamLeaseRespond('acme', lease: 'l12', name: 'claude@agentd', answer: 'eta', etaMinutes: 30);
    expect(d.lastArgs('team_lease_respond'), {'team': 'acme', 'lease': 'l12', 'name': 'claude@agentd', 'answer': 'eta', 'eta_minutes': 30});
    await c.teamLeaseRespond('acme', lease: 'l12', name: 'claude@agentd', answer: 'refuse');
    expect(d.lastArgs('team_lease_respond'), {'team': 'acme', 'lease': 'l12', 'name': 'claude@agentd', 'answer': 'refuse'});
    final l = teamLeaseFromJson({'resource': 'x', 'requested_at': '2026-12-04T09:00:00Z', 'escalated': 'unanswered', 'escalated_at': '2026-12-04T09:10:00Z'});
    expect((l.requestedAt, l.escalation, l.escalatedAt), (DateTime.utc(2026, 12, 4, 9), 'unanswered', DateTime.utc(2026, 12, 4, 9, 10)));
  });
}
