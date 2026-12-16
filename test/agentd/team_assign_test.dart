// Team messages to the user, project memory and the agents directory on the
// wire (agentd plan team-agents-assign, stories A to C): board
// `team_messages`, team_message_assign / _dismiss, team_projects /
// _project_set / _project_forget and team_agents, with their exact args.

import 'package:agentd_app/src/agentd/agentd.dart';
import 'package:agentd_app/src/core/contracts.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_daemon.dart';

void main() {
  late FakeDaemon d;
  late AgentdClient c;

  setUp(() {
    d = FakeDaemon(serverChunk: 7);
    c = AgentdClient(d.dial, timeout: const Duration(seconds: 2));
  });

  test('board: team_messages map to HostBoard.teamMessages; absent = none', () async {
    d.answer('board', {
      ...boardJson(),
      'team_messages': [
        {
          'id': 41,
          'team': 'acme',
          'from': 'team:acme/ana/claude@db',
          'from_user': 'ana',
          'from_session': 'claude@db',
          'subject': 'Migración',
          'body': '¿Puede tu agente revisar la migración 12?',
          'created_at': '2026-12-16T10:00:00Z',
        },
        {'id': 42, 'team': 'acme', 'from': 'team:acme/beto', 'from_user': 'beto', 'body': 'Hola'},
      ],
    });
    final b = toHostBoard(await c.board(), hostId: 'h');
    final m = b.teamMessages.first;
    expect((m.hostId, m.id, m.team, m.from, m.fromUser, m.fromSession, m.subject, m.sender), ('h', 41, 'acme', 'team:acme/ana/claude@db', 'ana', 'claude@db', 'Migración', 'ana/claude@db'));
    expect(m.createdAt, DateTime.utc(2026, 12, 16, 10));
    expect((b.teamMessages[1].sender, b.teamMessages[1].subject), ('beto', ''));
    // The backlog copy keeps them.
    expect(b.withBacklog(const []).teamMessages.length, 2);

    d.answer('board', boardJson());
    expect(toHostBoard(await c.board(), hostId: 'h').teamMessages, isEmpty);
  });

  test('team_message_assign: name and channels only when given', () async {
    d.answer('team_message_assign', {'id': 41, 'session': 'claude@api', 'joined': true, 'channels': ['backend'], 'warning': 'notice not typed yet'});
    final r = await c.teamMessageAssign(41, name: 'claude@api', channels: ['backend']);
    expect(d.lastArgs('team_message_assign'), {'id': 41, 'name': 'claude@api', 'channels': ['backend']});
    expect((r.session, r.joined, r.warning), ('claude@api', true, 'notice not typed yet'));
    expect(r.channels, ['backend']);

    d.answer('team_message_assign', {'id': 41, 'session': 'claude@api', 'joined': false, 'channels': ['backend']});
    final r2 = await c.teamMessageAssign(41, name: 'claude@api');
    expect(d.lastArgs('team_message_assign'), {'id': 41, 'name': 'claude@api'});
    expect((r2.joined, r2.warning), (false, null));
  });

  test('team_message_dismiss', () async {
    d.answer('team_message_dismiss', {'id': 41});
    await c.teamMessageDismiss(41);
    expect(d.lastArgs('team_message_dismiss'), {'id': 41});
  });

  test('team_projects, team_project_set and team_project_forget', () async {
    d.answer('team_projects', {
      'projects': [
        {
          'dir': '/home/jose/src/api',
          'team': 'acme',
          'group': 'backend',
          'channels': ['backend'],
          'caps': ['post', 'board', 'direct'],
          'remember': true,
          'last_session': 'claude@api',
          'updated_at': '2026-12-16T09:00:00Z',
        },
        {'dir': '/srv/web', 'team': 'acme', 'channels': <String>[], 'caps': <String>[], 'remember': false, 'last_session': 'codex@web'},
      ],
    });
    final l = await c.teamProjects(team: 'acme');
    expect(d.lastArgs('team_projects'), {'team': 'acme'});
    expect((l.first.dir, l.first.group, l.first.remember, l.first.lastSession), ('/home/jose/src/api', 'backend', true, 'claude@api'));
    expect(l.first.channels, ['backend']);
    expect(l.first.caps, ['post', 'board', 'direct']);
    expect(l.first.updatedAt, DateTime.utc(2026, 12, 16, 9));
    expect((l[1].group, l[1].remember), ('', false));
    await c.teamProjects();
    expect(d.lastArgs('team_projects'), isEmpty);

    d.answer('team_project_set', {'dir': '/srv/web', 'team': 'acme', 'remember': true});
    await c.teamProjectSet('/srv/web', remember: true);
    expect(d.lastArgs('team_project_set'), {'dir': '/srv/web', 'remember': true});

    d.answer('team_project_forget', {'dir': '/srv/web'});
    await c.teamProjectForget('/srv/web');
    expect(d.lastArgs('team_project_forget'), {'dir': '/srv/web'});
  });

  test('team_agents: entries with status, self and defaults', () async {
    d.answer('team_agents', {
      'team': 'acme',
      'agents': [
        {
          'user': 'ana',
          'display': 'Ana',
          'session': 'claude@db',
          'address': 'team:acme/ana/claude@db',
          'channels': ['backend'],
          'caps': ['post', 'direct'],
          'group': 'backend',
          'status': 'working',
          'attention': true,
          'self': false,
          'can_direct': true,
        },
        {'user': 'jose', 'session': 'claude@api', 'address': 'team:acme/jose/claude@api', 'channels': <String>[], 'caps': <String>[], 'self': true},
      ],
    });
    final l = await c.teamAgents(team: 'acme');
    expect(d.lastArgs('team_agents'), {'team': 'acme'});
    final a = l.first;
    expect((a.user, a.display, a.session, a.address, a.group, a.status, a.attention, a.self), ('ana', 'Ana', 'claude@db', 'team:acme/ana/claude@db', 'backend', AgentStatus.working, true, false));
    expect(a.channels, ['backend']);
    expect(a.caps, ['post', 'direct']);
    expect((l[1].status, l[1].self, l[1].group), (AgentStatus.unknown, true, ''));
  });
}
