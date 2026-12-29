// WatchRepository over the fake daemon: op watch and the watch.changed event.

import 'package:agentd_app/src/agentd/agentd.dart';
import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
import 'package:flutter_test/flutter_test.dart';

import '../agentd/fake_daemon.dart';
import 'fakes.dart';

HostStatus relayHost(String id, {RelayScope scope = RelayScope.operate, String kind = 'owner', List<String> sessions = const []}) => HostStatus(
  HostConfig(
    id: id,
    name: id,
    host: 'r.local',
    user: 'u',
    transport: HostTransport.relay,
    relay: RelayHostInfo(relayUrl: 'https://relay.example', route: 'x', hostKey: 'k', deviceId: 'd', scope: scope, kind: kind, sessions: sessions),
  ),
  state: HostState.online,
  capabilities: testCaps(),
);

void main() {
  late FakeDaemon d;
  late AgentdClients clients;
  late AgentdWatchRepository repo;

  setUp(() {
    d = FakeDaemon();
    final hosts = StubHosts([onlineHost('h', testCaps()), relayHost('guest', kind: 'guest'), relayHost('view', scope: RelayScope.view), relayHost('some', sessions: ['a'])], {'h': DataShell(daemon: d)});
    clients = AgentdClients(hosts);
    repo = AgentdWatchRepository(hosts: hosts, clients: clients);
    d.answer('info', {
      'version': '1.0.0',
      'features': ['watch'],
    });
    d.on('watch', (c) => switch (c.args['action']) {
      'sources' => c.ok({
        'sources': [
          {'name': 'agentd', 'state': 'approved', 'def': {'type': 'agentd'}, 'hash': 'h0', 'running': true, 'events': 3, 'subs': 0},
          {'name': 'web', 'state': 'approved', 'update_pending': true, 'def': {'type': 'http'}, 'hash': 'h1', 'running': true, 'down': true, 'last_error': 'boom', 'last_run': '2026-12-29T10:00:00Z', 'events': 9, 'subs': 1, 'question_id': 77},
          {'name': 'cola', 'state': 'pending', 'proposed_by': 'claude@docs', 'def': {'type': 'exec', 'cmd': ['x']}, 'hash': 'h2', 'running': false, 'last_run': '0001-01-01T00:00:00Z', 'events': 0, 'subs': 0},
        ],
      }),
      'ls' => c.ok({
        'subs': [
          {'id': 'w1', 'session': 'claude@webapp', 'source': 'web', 'match': 'ERR', 'where': {'level': 'err*'}, 'batch_sec': 60, 'max_per_hour': 6, 'state': 'paused', 'reason': 'by human:u', 'expires_at': '2027-01-05T10:00:00Z', 'matched': 4, 'unread_events': 2, 'oldest_unread': '2026-12-29T09:00:00Z'},
        ],
      }),
      'source_show' => c.ok({
        'sources': [
          {'name': 'cola', 'state': 'pending', 'def': {'type': 'exec'}, 'hash': 'h2', 'running': false, 'events': 0, 'subs': 0, 'review': 'Comando: x', 'hook_token': 'secret'},
        ],
      }),
      'test' => c.ok({'seen': 5, 'matched': 1, 'samples': ['ERR x'], 'note': 'n'}),
      _ => c.ok({'note': 'ok'}),
    });
  });

  tearDown(() => clients.dispose());

  test('loads the sources and the subscriptions', () async {
    final w = await repo.load('h');
    expect(w.service, WatchService.running);
    expect(w.sources.map((s) => s.name), ['agentd', 'web', 'cola']);
    expect(w.sources.first.builtin, isTrue);
    expect(w.proposals.map((s) => s.name), ['web', 'cola']);
    final web = w.sources[1];
    expect((web.type, web.down, web.lastError, web.lastRun, web.questionId), ('http', true, 'boom', DateTime.utc(2026, 12, 29, 10), 77));
    expect(w.sources[2].lastRun, isNull);
    final s = w.subs.single;
    expect((s.id, s.session, s.source, s.match, s.paused, s.reason, s.unread), ('w1', 'claude@webapp', 'web', 'ERR', true, 'by human:u', 2));
    expect(s.where, {'level': 'err*'});
    expect(s.expiresAt, DateTime.utc(2027, 1, 5, 10));
  });

  test('each action sends exactly its arguments', () async {
    final p = await repo.source('h', 'cola');
    expect(d.lastArgs('watch'), {'action': 'source_show', 'source': 'cola'});
    expect((p.review, p.hash), ('Comando: x', 'h2'));
    await repo.decide('h', 'cola', hash: 'h2', approve: true);
    expect(d.lastArgs('watch'), {'action': 'source_approve', 'source': 'cola', 'hash': 'h2'});
    await repo.decide('h', 'cola', hash: 'h2', approve: false);
    expect(d.lastArgs('watch'), {'action': 'source_reject', 'source': 'cola', 'hash': 'h2'});
    await repo.removeSource('h', 'cola');
    expect(d.lastArgs('watch'), {'action': 'source_rm', 'source': 'cola'});
    await repo.subscribe('h', source: 'web', session: 'claude@docs', match: 'ERR', once: true);
    expect(d.lastArgs('watch'), {'action': 'add', 'source': 'web', 'session': 'claude@docs', 'match': 'ERR', 'once': true});
    await repo.subscribe('h', source: 'web', session: 'claude@docs');
    expect(d.lastArgs('watch'), {'action': 'add', 'source': 'web', 'session': 'claude@docs'});
    for (final (f, action) in [(repo.pause, 'pause'), (repo.resume, 'resume'), (repo.renew, 'renew'), (repo.cancel, 'rm')]) {
      await f('h', 'w1');
      expect(d.lastArgs('watch'), {'action': action, 'id': 'w1'});
    }
    final t = await repo.test('h', source: 'web', match: 'ERR');
    expect(d.lastArgs('watch'), {'action': 'test', 'source': 'web', 'match': 'ERR'});
    expect((t.seen, t.matched, t.samples.single), (5, 1, 'ERR x'));
  });

  test('a decision without the hash of what was read is never sent', () async {
    await expectLater(repo.decide('h', 'cola', hash: '', approve: true), throwsA(isA<WatchException>()));
    expect(d.requests.where((r) => r['op'] == 'watch'), isEmpty);
  });

  test('hidden where the daemon or the device can not use it', () async {
    for (final id in ['guest', 'view', 'some']) {
      expect((await repo.load(id)).service, WatchService.unsupported, reason: id);
    }
    expect(d.requests, isEmpty);
    d.answer('info', {'version': '0.9.0'});
    expect((await repo.load('h')).service, WatchService.unsupported);
    expect(d.requests.where((r) => r['op'] == 'watch'), isEmpty);
    // Upgraded behind the same client.
    d.answer('info', {
      'features': ['watch'],
    });
    expect((await repo.load('h')).service, WatchService.running);
  });

  test('a daemon that refuses the op hides it; a stopped service does not', () async {
    for (final (code, service) in [('forbidden', WatchService.unsupported), ('invalid', WatchService.unsupported), ('not_ready', WatchService.stopped)]) {
      d.on('watch', (c) => c.fail('refused', code: code));
      expect((await repo.load('h')).service, service, reason: code);
    }
    d.on('watch', (c) => c.fail('refused', code: 'internal'));
    await expectLater(repo.load('h'), throwsA(isA<WatchException>().having((e) => e.failure, 'failure', WatchFailure.unavailable)));
  });

  test('refusals map to the contract', () async {
    for (final (code, failure) in [
      ('conflict', WatchFailure.conflict),
      ('not_found', WatchFailure.notFound),
      ('busy', WatchFailure.busy),
      ('invalid', WatchFailure.invalid),
      ('not_ready', WatchFailure.stopped),
    ]) {
      d.on('watch', (c) => c.fail('refused', code: code));
      await expectLater(repo.decide('h', 'cola', hash: 'h2', approve: true), throwsA(isA<WatchException>().having((e) => e.failure, 'failure', failure)));
    }
    await expectLater(repo.load('nope'), throwsA(isA<WatchException>().having((e) => e.failure, 'failure', WatchFailure.unavailable)));
  });

  test('changes follow watch.changed; a daemon without the kind is quiet', () async {
    d.on('subscribe', (c) {
      c.ok({'seq': 1, 'epoch': 'e', 'sessions': <Object?>[]});
      c.line({'seq': 2, 'epoch': 'e', 'kind': 'watch.changed', 'data': {'linked': true}});
    });
    await repo.changes('h').first;
    expect(d.lastArgs('subscribe')['kinds'], ['watch']);
    d.on('subscribe', (c) => c.fail('unknown kind "watch"', code: 'invalid'));
    expect(await repo.changes('h').isEmpty, isTrue);
    final e = AgentdEvent.parse({'seq': 2, 'kind': 'watch.changed', 'data': {'linked': false}});
    expect(e, isA<WatchChangedEvent>().having((e) => e.linked, 'linked', isFalse));
  });
}
