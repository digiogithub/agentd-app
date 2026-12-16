// Team messages through LiveBoardRepository (assign, dismiss, errors as
// TeamException, the board read again) and the optional team ops of
// AgentdTeamRepository (projects, agents): null with a daemon that does not
// know them.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
import 'package:agentd_app/src/team/team.dart' as tm;
import 'package:flutter_test/flutter_test.dart';

import '../agentd/fake_daemon.dart';
import 'fakes.dart';

void main() {
  late FakeDaemon d;
  late AgentdClients clients;

  Matcher failure(TeamFailure f) => throwsA(isA<TeamException>().having((e) => e.failure, 'failure', f));

  setUp(() {
    d = FakeDaemon();
    final hosts = StubHosts([onlineHost('h', testCaps())], {'h': DataShell(daemon: d)});
    clients = AgentdClients(hosts);
  });

  tearDown(() => clients.dispose());

  group('board repository', () {
    late LiveBoardRepository repo;

    setUp(() {
      repo = LiveBoardRepository(hosts: StubHosts([onlineHost('h', testCaps())], {'h': DataShell(daemon: d)}), clients: clients);
    });

    tearDown(() => repo.dispose());

    test('assign sends the session and the channels; the answer maps', () async {
      d.answer('team_message_assign', {'id': 41, 'session': 'codex@web', 'joined': true, 'channels': ['backend', 'releases']});
      final r = await repo.assignTeamMessage('h', 41, session: 'codex@web', channels: ['backend', 'releases']);
      expect(d.lastArgs('team_message_assign'), {'id': 41, 'name': 'codex@web', 'channels': ['backend', 'releases']});
      expect((r.session, r.joined, r.warning), ('codex@web', true, null));
      expect(r.channels, ['backend', 'releases']);
    });

    test('refusals become TeamException', () async {
      d.on('team_message_assign', (c) => c.fail('channels required', code: 'invalid'));
      await expectLater(repo.assignTeamMessage('h', 41, session: 'codex@web'), failure(TeamFailure.invalid));
      d.on('team_message_assign', (c) => c.fail('joined to another team', code: 'conflict'));
      await expectLater(repo.assignTeamMessage('h', 41, session: 'codex@web'), failure(TeamFailure.conflict));
      d.on('team_message_dismiss', (c) => c.fail('no such message', code: 'not_found'));
      await expectLater(repo.dismissTeamMessage('h', 41), failure(TeamFailure.notFound));
      await expectLater(repo.dismissTeamMessage('nope', 41), failure(TeamFailure.unavailable));
    });

    test('dismiss', () async {
      d.answer('team_message_dismiss', {'id': 41});
      await repo.dismissTeamMessage('h', 41);
      expect(d.lastArgs('team_message_dismiss'), {'id': 41});
    });
  });

  group('team repository', () {
    late AgentdTeamRepository repo;

    setUp(() {
      repo = AgentdTeamRepository(clients: clients, key: tm.SoftwareDeviceKey());
    });

    test('projects and agents: null with a daemon without them or a refused device', () async {
      expect(await repo.projects('h', team: 'acme'), isNull);
      expect(await repo.agents('h', 'acme'), isNull);
      d.on('team_projects', (c) => c.fail('relay device scope', code: 'forbidden'));
      expect(await repo.projects('h'), isNull);
      d.on('team_agents', (c) => c.fail('link down', code: 'not_ready'));
      await expectLater(repo.agents('h', 'acme'), failure(TeamFailure.unavailable));
    });

    test('projects, remember and forget', () async {
      d.answer('team_projects', {
        'projects': [
          {'dir': '/src/api', 'team': 'acme', 'channels': ['backend'], 'caps': ['post'], 'remember': false, 'last_session': 'claude@api'},
        ],
      });
      final l = await repo.projects('h', team: 'acme');
      expect(l!.single.dir, '/src/api');
      expect(d.lastArgs('team_projects'), {'team': 'acme'});
      d.answer('team_project_set', {'dir': '/src/api', 'remember': true});
      await repo.setProjectRemember('h', '/src/api', remember: true);
      expect(d.lastArgs('team_project_set'), {'dir': '/src/api', 'remember': true});
      d.answer('team_project_forget', {'dir': '/src/api'});
      await repo.forgetProject('h', '/src/api');
      expect(d.lastArgs('team_project_forget'), {'dir': '/src/api'});
      d.on('team_project_forget', (c) => c.fail('no such project', code: 'not_found'));
      await expectLater(repo.forgetProject('h', '/src/api'), failure(TeamFailure.notFound));
    });

    test('agents', () async {
      d.answer('team_agents', {
        'team': 'acme',
        'agents': [
          {'user': 'ana', 'session': 'claude@db', 'address': 'team:acme/ana/claude@db', 'channels': ['backend'], 'caps': <String>[], 'status': 'idle'},
        ],
      });
      final l = await repo.agents('h', 'acme');
      expect((l!.single.user, l.single.session, l.single.status), ('ana', 'claude@db', AgentStatus.idle));
      expect(d.lastArgs('team_agents'), {'team': 'acme'});
    });
  });
}
