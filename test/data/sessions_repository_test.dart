import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:agentd_app/src/agentd/agentd.dart' show AgentdClient;
import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
import 'package:agentd_app/src/mux/mux.dart';
import 'package:flutter_test/flutter_test.dart';

import '../agentd/fake_daemon.dart';
import 'fakes.dart';

// Bus seqs must be above the snapshot's (5): older ones are deduplicated.
var _seq = 100;
Map<String, Object?> ev(String kind, {int? seq, String? session, Object? data}) => {
  'seq': seq ?? ++_seq,
  'epoch': 'ep1',
  'time': '2026-11-15T10:00:00Z',
  'kind': kind,
  'session': ?session,
  'data': ?data,
};

class _Mux implements MuxAdapter {
  _Mux(this.source, this.sessions);
  @override
  final SessionSource source;
  List<AgentSession> sessions;
  int lists = 0;
  final List<String> attached = [];
  final List<({String session, String cwd, List<String> command})> launched = [];
  final List<String> killed = [];

  @override
  Future<List<AgentSession>> list({bool withPanes = true}) async {
    lists++;
    return sessions;
  }

  @override
  Future<PtySession> attach(String name, {int cols = 80, int rows = 24}) async {
    attached.add(name);
    return TestPty();
  }

  @override
  Future<AgentSession> launch({required String session, required String cwd, required List<String> command, String? harness}) async {
    launched.add((session: session, cwd: cwd, command: command));
    return AgentSession(hostId: 'h', source: source, name: session, harness: harness);
  }

  @override
  Future<void> kill(String name) async => killed.add(name);
}

void main() {
  late FakeDaemon d;
  late DataShell shell;
  late StubHosts hosts;
  late AgentdClients clients;
  late LiveSessionsRepository repo;
  late FakeConn? bus;
  late _Mux zellij;
  late Map<String, Object?> view;
  final subs = <StreamSubscription<Object?>>[];

  var chatInterval = Duration.zero;

  LiveSessionsRepository make({HostCapabilities? caps}) {
    hosts = StubHosts([onlineHost('h', caps ?? testCaps())], {'h': shell});
    clients = AgentdClients(hosts);
    return LiveSessionsRepository(
      hosts: hosts,
      clients: clients,
      mux: (sh, h) => [if (h.capabilities?.has('zellij') ?? false) zellij],
      muxPoll: const Duration(milliseconds: 40),
      refreshDebounce: const Duration(milliseconds: 5),
      promptRetry: const Duration(milliseconds: 5),
      chatInterval: chatInterval,
    );
  }

  setUp(() {
    d = FakeDaemon();
    shell = DataShell(daemon: d);
    bus = null;
    view = viewJson();
    zellij = _Mux(SessionSource.zellij, [const AgentSession(hostId: 'h', source: SessionSource.zellij, name: 'main', detail: '2 panes')]);
    d.on('subscribe', (c) {
      bus = c;
      c.ok({
        'epoch': 'ep1',
        'seq': 5,
        'sessions': [sessionInfoJson(status: 'waiting', attention: true), sessionInfoJson(name: 'codex@api', status: 'working', preview: 'Running')],
      });
    });
    d.on('view', (c) {
      // Like the daemon: unchanged revision + epoch = not_modified.
      if (c.args['since_revision'] == view['revision'] && c.args['epoch'] == view['epoch']) {
        return c.ok({'not_modified': true, 'name': view['name'], 'epoch': view['epoch'], 'revision': view['revision']});
      }
      c.ok(view);
    });
    d.answer('view_ack', {'revision': 9});
    chatInterval = Duration.zero;
    repo = make();
  });

  tearDown(() async {
    for (final s in subs) {
      await s.cancel();
    }
    subs.clear();
    await repo.dispose();
    await clients.dispose();
  });

  AgentSession? byName(List<AgentSession> l, String n) => l.where((s) => s.name == n).firstOrNull;

  // Polls the latest list until [cond].
  Future<List<AgentSession>> until(bool Function(List<AgentSession>) cond) async {
    List<AgentSession> last = const [];
    final sub = repo.watch().listen((l) => last = l);
    subs.add(sub);
    await eventually(() => cond(last));
    return last;
  }

  test('subscription snapshot lists sessions; waiting ones get their classified question', () async {
    final l = await until((l) => byName(l, 'claude@webapp')?.pending != null);
    final s = byName(l, 'claude@webapp')!;
    expect(s.status, AgentStatus.waiting);
    expect(s.attention, isTrue);
    expect(s.pending!.kind, PendingKind.permission);
    expect(s.pending!.question, 'Do you want to proceed?');
    expect(s.pending!.options.map((o) => (o.id, o.kind)), [('o1', OptionKind.numbered), ('o2', OptionKind.numbered)]);
    expect(s.pending!.revision, 9);
    expect(s.pending!.epoch, 'ep1');
    expect(byName(l, 'codex@api')!.status, AgentStatus.working);
    expect(byName(l, 'codex@api')!.pending, isNull);
    expect(shell.sockets.first, '/run/user/1000/agentd/agentd.sock');
    // The inbox view is short (no full transcript for a card).
    expect(d.lastArgs('view')['lines_limit'], 40);
  });

  test('session.account sets, keeps and clears the account', () async {
    var l = await until((l) => byName(l, 'codex@api') != null);
    expect(byName(l, 'codex@api')!.account, isNull); // an older daemon sends none
    bus!.line(ev('session.account', session: 'codex@api', data: {'account': {'id': 'work', 'label': 'Trabajo', 'color': '#112233', 'source': 'env'}}));
    l = await until((l) => byName(l, 'codex@api')?.account != null);
    const work = AgentAccount(id: 'work', label: 'Trabajo', color: '#112233', source: 'env');
    expect(byName(l, 'codex@api')!.account, work);

    bus!.line(ev('status.changed', session: 'codex@api', data: {'from': 'working', 'status': 'idle', 'revision': 3, 'turn': 4}));
    l = await until((l) => byName(l, 'codex@api')?.status == AgentStatus.idle);
    expect(byName(l, 'codex@api')!.account, work);

    bus!.line(ev('session.account', session: 'codex@api', data: {'account': null}));
    await until((l) => byName(l, 'codex@api')?.account == null);

    bus!.line(ev('session.created', session: 'pando@pips', data: {...sessionInfoJson(name: 'pando@pips'), 'account': {'id': 'home', 'source': 'dir'}}));
    l = await until((l) => byName(l, 'pando@pips') != null);
    expect(byName(l, 'pando@pips')!.account, const AgentAccount(id: 'home', source: 'dir'));
  });

  test('bus events update the list', () async {
    await until((l) => byName(l, 'codex@api') != null);
    bus!.line(ev('status.changed', session: 'codex@api', data: {'from': 'working', 'status': 'idle', 'attention': true, 'revision': 3, 'turn': 4}));
    var l = await until((l) => byName(l, 'codex@api')?.status == AgentStatus.idle);
    expect(byName(l, 'codex@api')!.attention, isTrue);
    expect(byName(l, 'codex@api')!.turn, 4);

    bus!.line(ev('turn.completed', session: 'codex@api', data: {'turn': 4, 'outcome': 'completed', 'message': 'All green'}));
    l = await until((l) => byName(l, 'codex@api')?.preview == 'All green');

    bus!.line(ev('session.created', session: 'pando@pips', data: sessionInfoJson(name: 'pando@pips', status: null, state: 'starting')));
    l = await until((l) => byName(l, 'pando@pips') != null);
    expect(byName(l, 'pando@pips')!.status, AgentStatus.starting);

    bus!.line(ev('session.removed', session: 'pando@pips'));
    await until((l) => byName(l, 'pando@pips') == null);
  });

  test('view feed: emits, acks attention, refreshes conditionally on view.changed', () async {
    final l = await until((l) => byName(l, 'claude@webapp') != null);
    final views = <SessionView>[];
    subs.add(repo.view(byName(l, 'claude@webapp')!).listen(views.add));
    await eventually(() => views.isNotEmpty);
    final v = views.last;
    expect(v.revision, 9);
    expect(v.items.map((i) => i.role), [ChatRole.user, ChatRole.agent, ChatRole.tool, ChatRole.system]);
    expect(v.items[2].meta, '3 errors found');
    expect(v.session.pending!.kind, PendingKind.permission);
    await eventually(() => d.requests.any((r) => r['op'] == 'view_ack'));

    view = viewJson(status: 'working', revision: 10)
      ..remove('dialog')
      ..['options'] = [];
    bus!.line(ev('view.changed', session: 'claude@webapp', data: {'revision': 10}));
    await eventually(() => views.last.revision == 10);
    expect(d.lastArgs('view')['since_revision'], 9);
    expect(d.lastArgs('view')['epoch'], 'ep1');
    expect(views.last.session.pending, isNull);
    expect(views.last.session.status, AgentStatus.working);
    // The list follows the open view.
    await until((l) => byName(l, 'claude@webapp')?.status == AgentStatus.working);
  });

  test('view feed: a daemon with op chat gives the chat entries; a failure keeps them', () async {
    d.answer('info', {'host': 'h', 'version': '0.14.0', 'pid': 1, 'epoch': 'ep1', 'features': ['upload', 'chat']});
    d.answer('chat', {
      'name': 'claude@webapp',
      'source': 'transcript',
      'format': 'claude',
      'status': 'working',
      'epoch': 'ep1',
      'revision': 9,
      'items': [
        {'id': 'u1', 'kind': 'user', 'text': 'corre los tests'},
        {'id': 'r1', 'kind': 'reasoning', 'text': 'pienso'},
        {'id': 't1', 'kind': 'tool', 'title': 'Bash(go test ./...)', 'tool': 'Bash', 'text': 'ok pkg/a', 'running': true},
      ],
    });
    final l = await until((l) => byName(l, 'claude@webapp') != null);
    final views = <SessionView>[];
    subs.add(repo.view(byName(l, 'claude@webapp')!).listen(views.add));
    await eventually(() => views.isNotEmpty);
    expect(views.last.items.map((i) => i.role), [ChatRole.user, ChatRole.reasoning, ChatRole.tool]);
    expect(views.last.items.map((i) => i.id), ['u1', 'r1', 't1']);
    expect(views.last.items[2].running, isTrue);
    expect(d.lastArgs('chat'), {'name': 'claude@webapp', 'limit': 120});
    // The pending question still comes from the view.
    expect(views.last.session.pending!.kind, PendingKind.permission);

    d.on('chat', (c) => c.fail('boom', code: 'internal'));
    view = viewJson(revision: 10);
    bus!.line(ev('view.changed', session: 'claude@webapp', data: {'revision': 10}));
    await eventually(() => views.last.revision == 10);
    expect(views.last.items.map((i) => i.id), ['u1', 'r1', 't1']);
  });

  test('view feed: op chat at most once per chatInterval, the last change still arrives', () async {
    chatInterval = const Duration(milliseconds: 1500);
    repo.dispose();
    repo = make();
    d.answer('info', {'host': 'h', 'version': '0.14.0', 'pid': 1, 'epoch': 'ep1', 'features': ['chat']});
    var n = 0;
    d.on('chat', (c) => c.ok({'name': 'claude@webapp', 'source': 'transcript', 'status': 'working', 'epoch': 'ep1', 'revision': 9, 'items': [{'id': 'a${++n}', 'kind': 'agent', 'text': 'paso $n'}]}));
    final l = await until((l) => byName(l, 'claude@webapp') != null);
    final views = <SessionView>[];
    subs.add(repo.view(byName(l, 'claude@webapp')!).listen(views.add));
    await eventually(() => views.isNotEmpty);
    expect(views.last.items.single.text, 'paso 1');
    view = viewJson(revision: 10);
    bus!.line(ev('view.changed', session: 'claude@webapp', data: {'revision': 10}));
    await eventually(() => views.last.revision == 10);
    expect(d.requests.where((r) => r['op'] == 'chat'), hasLength(1));
    expect(views.last.items.single.text, 'paso 1');
    // After the interval the entries are fetched once more, the view unchanged.
    await eventually(() => views.last.items.single.text == 'paso 2');
    expect(d.requests.where((r) => r['op'] == 'chat'), hasLength(2));
  });

  test('view feed: agentd 0.14.1 chat is conditional, incremental and capped', () async {
    d.answer('info', {'host': 'h', 'version': '0.14.1', 'pid': 1, 'epoch': 'ep1', 'features': ['chat']});
    final args = <Map<String, Object?>>[];
    d.on('chat', (c) {
      args.add(Map.of(c.args));
      Map<String, Object?> r(List<Object?> items, {String digest = 'd', bool partial = false, bool nm = false}) =>
          {'name': 'claude@webapp', 'source': 'transcript', 'status': 'working', 'epoch': 'ep1', 'revision': 9, 'digest': digest, 'partial': partial, 'not_modified': nm, 'items': items};
      if (c.args['id'] == 't1') return c.ok(r([{'id': 't1', 'kind': 'tool', 'title': 'Bash(ls)', 'text': 'todo el texto'}]));
      switch (args.length) {
        case 1:
          return c.ok(r([{'id': 'u1', 'kind': 'user', 'text': 'hola'}, {'id': 't1', 'kind': 'tool', 'title': 'Bash(ls)', 'text': '…cola', 'truncated': true, 'running': true}], digest: 'd1'));
        case 2:
          return c.ok(r([{'id': 't1', 'kind': 'tool', 'title': 'Bash(ls)', 'text': '…cola', 'ok': true}, {'id': 'a1', 'kind': 'agent', 'text': 'listo'}], digest: 'd2', partial: true));
        default:
          return c.ok(r([], digest: 'd2', nm: true));
      }
    });
    final l = await until((l) => byName(l, 'claude@webapp') != null);
    final s = byName(l, 'claude@webapp')!;
    final views = <SessionView>[];
    subs.add(repo.view(s).listen(views.add));
    await eventually(() => views.isNotEmpty);
    expect(args.first, {'name': 'claude@webapp', 'limit': 120, 'output_max': 2048});
    expect(views.last.items[1].truncated, isTrue);

    view = viewJson(revision: 10);
    bus!.line(ev('view.changed', session: 'claude@webapp', data: {'revision': 10}));
    await eventually(() => views.last.items.length == 3);
    expect(args[1], {'name': 'claude@webapp', 'limit': 120, 'since_digest': 'd1', 'after': 'u1', 'output_max': 2048});
    expect(views.last.items.map((i) => i.id), ['u1', 't1', 'a1']);

    view = viewJson(revision: 11);
    bus!.line(ev('view.changed', session: 'claude@webapp', data: {'revision': 11}));
    await eventually(() => views.last.revision == 11);
    expect(args[2]['since_digest'], 'd2');
    expect(args[2]['after'], 'a1');
    expect(views.last.items.map((i) => i.id), ['u1', 't1', 'a1']);

    expect((await repo.fullChatItem(s, 't1'))!.text, 'ls\ntodo el texto');
  });

  test('view feed: a 0.14.1 daemon that refuses the new args gets plain requests', () async {
    d.answer('info', {'host': 'h', 'version': '0.14.1', 'pid': 1, 'epoch': 'ep1', 'features': ['chat']});
    d.on('chat', (c) => c.args.containsKey('output_max')
        ? c.fail('invalid chat args: json: unknown field "output_max"', code: 'invalid')
        : c.ok({'name': 'claude@webapp', 'source': 'screen', 'status': 'idle', 'epoch': 'ep1', 'revision': 9, 'items': [{'kind': 'agent', 'text': 'hola'}]}));
    final l = await until((l) => byName(l, 'claude@webapp') != null);
    final views = <SessionView>[];
    subs.add(repo.view(byName(l, 'claude@webapp')!).listen(views.add));
    await eventually(() => views.isNotEmpty && views.last.items.length == 1 && views.last.items.single.text == 'hola');
    expect(d.lastArgs('chat'), {'name': 'claude@webapp', 'limit': 120});
  });

  test('view feed: without the chat feature the view lines are grouped here', () async {
    final l = await until((l) => byName(l, 'claude@webapp') != null);
    final views = <SessionView>[];
    subs.add(repo.view(byName(l, 'claude@webapp')!).listen(views.add));
    await eventually(() => views.isNotEmpty);
    expect(views.last.items.map((i) => i.role), [ChatRole.user, ChatRole.agent, ChatRole.tool, ChatRole.system]);
    expect(d.requests.where((r) => r['op'] == 'chat'), isEmpty);
  });

  test('choose sends the option with revision and epoch; a conflict refreshes the view', () async {
    final l = await until((l) => byName(l, 'claude@webapp')?.pending != null);
    final s = byName(l, 'claude@webapp')!;
    final views = <SessionView>[];
    subs.add(repo.view(s).listen(views.add));
    await eventually(() => views.isNotEmpty);

    d.answer('act', {'revision': 10, 'status': 'working', 'result': 'selected'});
    await repo.choose(s, s.pending!.options.first, revision: 9, epoch: 'ep1');
    final a = d.lastArgs('act');
    expect(a['action'], 'choose');
    expect(a['option_id'], 'o1');
    expect(a['label'], 'Yes');
    expect((a['revision'], a['epoch']), (9, 'ep1'));
    expect(a['client'], 'agentd-app');

    final fresh = view = viewJson(revision: 12);
    d.on('act', (c) => c.fail('menu changed', code: 'conflict', data: {'revision': 12, 'view': fresh}));
    await expectLater(repo.choose(s, s.pending!.options.first, revision: 9, epoch: 'ep1'), throwsA(anything));
    await eventually(() => views.last.revision == 12);
    final viewsBefore = views.length;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(views.length, viewsBefore, reason: 'the refresh after the conflict is not_modified');
  });

  test('prompt, keys and interrupt are act calls; mux sessions refuse them', () async {
    final l = await until((l) => byName(l, 'codex@api') != null && byName(l, 'main') == null);
    d.answer('act', {'revision': 1, 'status': 'working', 'result': 'submitted', 'submitted': true});
    final s = byName(l, 'codex@api')!;
    await repo.prompt(s, 'add tests');
    expect(d.lastArgs('act'), containsPair('text', 'add tests'));
    // A working agent takes the message mid-turn (force), an idle one is asked normally.
    await repo.prompt(AgentSession(hostId: s.hostId, source: s.source, name: s.name, status: AgentStatus.working), 'and docs');
    expect(d.lastArgs('act'), containsPair('force', true));
    await repo.prompt(AgentSession(hostId: s.hostId, source: s.source, name: s.name, status: AgentStatus.idle), 'ok');
    expect(d.lastArgs('act').containsKey('force'), isFalse);
    await repo.keys(s, ['esc']);
    expect(d.lastArgs('act')['keys'], ['esc']);
    await repo.interrupt(s);
    expect(d.lastArgs('act')['action'], 'interrupt');
    const mux = AgentSession(hostId: 'h', source: SessionSource.tmux, name: 'x');
    await expectLater(repo.keys(mux, ['enter']), throwsA(isA<UnsupportedError>()));
  });

  test('agentd terminal attaches passively with history', () async {
    final l = await until((l) => byName(l, 'codex@api') != null);
    d.on('attach', (c) => c.ok());
    final pty = await repo.terminal(byName(l, 'codex@api')!, cols: 50, rows: 20);
    final a = d.lastArgs('attach');
    expect((a['name'], a['cols'], a['rows'], a['passive'], a['history']), ('codex@api', 50, 20, true, 2000));
    await pty.close();
  });

  test('launch on agentd resolves aliases and paths, and sends the first prompt when ready', () async {
    await until((l) => l.isNotEmpty);
    d.answer('info', {
      'host': 'h',
      'version': '0.7.0',
      'pid': 1,
      'epoch': 'ep1',
      'aliases': [
        {'name': 'webapp', 'dir': '/home/u/src/webapp', 'source': 'file'},
      ],
    });
    d.on('run', (c) => c.ok(sessionInfoJson(name: '${c.args['harness']}@webapp', status: null, state: 'starting')));
    var acts = 0;
    d.on('act', (c) {
      acts++;
      if (acts == 1) return c.fail('session is starting', code: 'not_ready');
      c.ok({'revision': 1, 'status': 'working', 'result': 'submitted', 'submitted': true});
    });

    expect(await repo.projects('h'), ['webapp']);
    final s = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: 'codex', firstPrompt: 'Arregla el login');
    expect(s.name, 'codex@webapp');
    expect(s.status, AgentStatus.starting);
    final run = d.lastArgs('run');
    expect((run['target'], run['harness'], run['cwd']), ('webapp', 'codex', '/home/u'));
    await eventually(() => acts == 2);
    expect(d.lastArgs('act'), containsPair('text', 'Arregla el login'));

    await repo.launch(hostId: 'h', where: SessionSource.agentd, project: '~/src/other', harness: 'claude');
    expect(d.lastArgs('run')['target'], '/home/u/src/other');
  });

  test('terminal only on agentd runs the login shell with the shell harness', () async {
    await until((l) => l.isNotEmpty);
    d.answer('info', {'host': 'h', 'version': '0.7.0', 'pid': 1, 'epoch': 'ep1', 'profiles': [{'name': 'default', 'builtin': true}]});
    d.on('run', (c) => c.ok(sessionInfoJson(name: 'shell@webapp', status: null, state: 'starting')));
    final s = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: '/home/u/src/webapp', harness: kShellHarness);
    expect(s.name, 'shell@webapp');
    final run = d.lastArgs('run');
    expect((run['target'], run['harness'], run['profile']), ('/home/u/src/webapp', 'shell', 'default'));
    expect(run['cmd'], ['sh', '-c', r'exec "${SHELL:-sh}" -l']);

    // A daemon with a `shell` profile uses it.
    d.answer('info', {'host': 'h', 'version': '0.7.0', 'pid': 1, 'epoch': 'ep1', 'profiles': [{'name': 'shell'}]});
    await repo.launch(hostId: 'h', where: SessionSource.agentd, project: '/home/u/src/webapp', harness: kShellHarness);
    expect(d.lastArgs('run')['profile'], 'shell');

    // shell@webapp taken: the next free numbered name.
    d.on('run', (c) {
      final name = c.args['name'] as String? ?? '';
      if (name.isEmpty || name == 'shell@webapp-2') return c.fail('session exists', code: 'exists');
      c.ok(sessionInfoJson(name: name, status: null, state: 'starting'));
    });
    final s3 = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: '/home/u/src/webapp', harness: kShellHarness);
    expect(s3.name, 'shell@webapp-3');
  });

  group('relay host', () {
    setUp(() {
      hosts.set([
        HostStatus(
          const HostConfig(
            id: 'h',
            name: 'h',
            host: 'relay.example',
            user: '',
            transport: HostTransport.relay,
            relay: RelayHostInfo(relayUrl: 'wss://relay.example', route: 'x', hostKey: 'k', deviceId: 'd', scope: RelayScope.operate, kind: 'owner'),
          ),
          state: HostState.online,
          capabilities: testCaps(),
        ),
      ]);
      hosts.relayDial = (_) => d.dial();
    });

    test('Solo terminal is run {harness: shell} without cmd when the daemon has run_shell', () async {
      await until((l) => l.isNotEmpty);
      d.answer('info', {'host': 'h', 'version': '0.13.0', 'pid': 1, 'epoch': 'ep1', 'features': ['run_shell'], 'aliases': [{'name': 'webapp', 'dir': '/home/u/src/webapp', 'source': 'file'}]});
      d.on('run', (c) {
        final name = c.args['name'] as String? ?? '';
        if (name.isEmpty) return c.fail('session exists', code: 'exists');
        c.ok(sessionInfoJson(name: name, status: null, state: 'starting'));
      });
      final s = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: kShellHarness);
      expect(s.name, 'shell@webapp-2');
      final run = d.lastArgs('run');
      expect(run, {'name': 'shell@webapp-2', 'target': 'webapp', 'harness': 'shell'});
    });

    test('Solo terminal is refused on a daemon without run_shell', () async {
      await until((l) => l.isNotEmpty);
      d.answer('info', {'host': 'h', 'version': '0.12.0', 'pid': 1, 'epoch': 'ep1'});
      await expectLater(repo.launch(hostId: 'h', where: SessionSource.agentd, project: '/srv/webapp', harness: kShellHarness), throwsUnsupportedError);
      expect(d.requests.where((r) => r['op'] == 'run'), isEmpty);
    });

    test('launchSupport reads harness_bins and run_shell', () async {
      d.answer('info', {
        'host': 'h',
        'version': '0.13.0',
        'pid': 1,
        'epoch': 'ep1',
        'features': ['harness_bins', 'run_shell'],
        'harness_bins': [
          {'name': 'claude', 'available': true},
          {'name': 'codex', 'available': false},
        ],
      });
      final l = await repo.launchSupport('h');
      expect(l.runShell, isTrue);
      expect(l.harnessBins, {'claude': true, 'codex': false});
      expect(l.available('pando'), isNull);
    });
  });

  test('launchSupport on an older daemon reports nothing', () async {
    d.answer('info', {'host': 'h', 'version': '0.12.0', 'pid': 1, 'epoch': 'ep1', 'features': ['upload']});
    final l = await repo.launchSupport('h');
    expect(l.runShell, isFalse);
    expect(l.harnessBins, isNull);
  });

  group('ACP launch mode', () {
    Map<String, Object?> info(List<String> features) => {
      'host': 'h',
      'version': '0.23.0',
      'pid': 1,
      'epoch': 'ep1',
      'features': features,
      'aliases': [
        {'name': 'webapp', 'dir': '/home/u/src/webapp', 'source': 'file'},
      ],
      'harness_bins': [
        {'name': 'claude', 'available': true, 'acp_available': true},
        {'name': 'codex', 'available': true},
      ],
    };

    test('launchSupport reads feature acp and acp_available', () async {
      d.answer('info', info(['harness_bins', 'acp']));
      final l = await repo.launchSupport('h');
      expect(l.acp, isTrue);
      expect(l.acpBins, {'claude': true, 'codex': false});
      expect(l.acpUnavailable('claude'), isNull);
      expect(l.acpUnavailable('codex'), contains('codex'));
    });

    test('without feature acp, acp_available is ignored and ACP is unavailable', () async {
      d.answer('info', info(['harness_bins']));
      final l = await repo.launchSupport('h');
      expect(l.acp, isFalse);
      expect(l.acpBins, isNull);
      expect(l.acpUnavailable('claude'), isNotNull);
    });

    test('a daemon with feature acp gets the mode on every agent run, never on a shell', () async {
      await until((l) => l.isNotEmpty);
      d.answer('info', info(['harness_bins', 'acp']));
      d.on('run', (c) {
        final acp = c.args['mode'] == 'acp';
        c.ok({
          ...sessionInfoJson(name: '${c.args['harness']}@webapp', status: null, state: 'starting'),
          if (acp) 'mode': 'acp',
          if (acp) 'acp': {'agent': {'name': 'claude-agent-acp', 'version': '0.5.0'}, 'session_id': 's1'},
        });
      });

      final s = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: 'claude', mode: LaunchMode.acp);
      expect(d.lastArgs('run'), containsPair('mode', 'acp'));
      expect(s.acp, isTrue);

      final t = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: 'codex');
      expect(d.lastArgs('run'), containsPair('mode', 'terminal'));
      expect(t.acp, isFalse);

      d.on('run', (c) => c.ok(sessionInfoJson(name: 'shell@webapp', status: null, state: 'starting')));
      await repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: kShellHarness);
      expect(d.lastArgs('run').containsKey('mode'), isFalse);
    });

    test('an older daemon gets no mode, and an ACP launch is refused before run', () async {
      await until((l) => l.isNotEmpty);
      d.answer('info', info(['harness_bins']));
      d.on('run', (c) => c.ok(sessionInfoJson(name: 'claude@webapp', status: null, state: 'starting')));
      await repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: 'claude');
      expect(d.lastArgs('run').containsKey('mode'), isFalse);
      final runs = d.requests.where((r) => r['op'] == 'run').length;
      await expectLater(repo.launch(hostId: 'h', where: SessionSource.agentd, project: 'webapp', harness: 'claude', mode: LaunchMode.acp), throwsUnsupportedError);
      expect(d.requests.where((r) => r['op'] == 'run').length, runs);
    });

    test('an ACP session in the subscribe snapshot is marked acp', () async {
      d.on('subscribe', (c) {
        bus = c;
        c.ok({
          'epoch': 'ep1',
          'seq': 5,
          'sessions': [
            {...sessionInfoJson(name: 'claude@acp'), 'mode': 'acp', 'acp': {'session_id': 's9'}},
            sessionInfoJson(name: 'codex@api'),
          ],
        });
      });
      final l = await until((l) => byName(l, 'claude@acp') != null);
      expect(byName(l, 'claude@acp')!.acp, isTrue);
      expect(byName(l, 'codex@api')!.acp, isFalse);
    });
  });

  test('terminate a running agentd session: KILL, wait until exited, rm', () async {
    final l = await until((l) => byName(l, 'codex@api') != null);
    var lsCalls = 0;
    d.on('kill', (c) => c.ok(null));
    d.on('ls', (c) {
      lsCalls++;
      c.ok({'sessions': [sessionInfoJson(name: 'codex@api', status: null, state: lsCalls < 3 ? 'running' : 'exited')]});
    });
    d.on('rm', (c) => c.ok(null));
    await repo.terminate(byName(l, 'codex@api')!);
    expect(d.lastArgs('kill'), {'name': 'codex@api', 'signal': 'KILL'});
    expect(lsCalls, 3);
    final ops = d.requests.map((r) => r['op']).where((o) => o == 'kill' || o == 'ls' || o == 'rm').toList();
    expect(ops, ['kill', 'ls', 'ls', 'ls', 'rm']);
    expect(d.lastArgs('rm')['name'], 'codex@api');
    await until((l) => byName(l, 'codex@api') == null);
  });

  test('terminate an exited agentd session only removes it; a session that never exits fails', () async {
    var l = await until((l) => byName(l, 'codex@api') != null);
    bus!.line(ev('session.exited', session: 'codex@api', data: {'exit_code': 0}));
    l = await until((l) => byName(l, 'codex@api')?.status == AgentStatus.exited);
    d.on('rm', (c) => c.ok(null));
    await repo.terminate(byName(l, 'codex@api')!);
    expect(d.requests.where((r) => r['op'] == 'kill'), isEmpty);
    expect(d.lastArgs('rm')['name'], 'codex@api');

    d.on('kill', (c) => c.ok(null));
    d.on('ls', (c) => c.ok({'sessions': [sessionInfoJson(name: 'claude@webapp', status: 'idle')]}));
    await expectLater(repo.terminate(byName(l, 'claude@webapp')!), throwsA(isA<StateError>()));
    expect(d.requests.where((r) => r['op'] == 'rm' && (r['args'] as Map)['name'] == 'claude@webapp'), isEmpty);
  });

  test('terminate a zellij session goes through the adapter', () async {
    await repo.dispose();
    repo = make(caps: testCaps(zellij: true));
    final l = await until((l) => byName(l, 'main') != null);
    await repo.terminate(byName(l, 'main')!);
    expect(zellij.killed, ['main']);
  });

  test('listDir runs the script over the host shell and parses it', () async {
    await until((l) => l.isNotEmpty);
    var fail = false;
    shell.onRun('@@agentd-ls', (_, _) => fail ? const ExecResult(4, '', '') : const ExecResult(0, '@@agentd-ls\u0000/home/u\u0000/home/u\u0000b\u00001\u0000A\u00000\u0000', ''));
    final r = await repo.listDir('h', '', hidden: true);
    expect(r.path, '/home/u');
    expect(r.entries.map((e) => (e.name, e.enterable)), [('A', false), ('b', true)]);
    expect(shell.commands.last, contains('h=1'));
    fail = true;
    await expectLater(repo.listDir('h', '/root'), throwsA(isA<ListDirException>().having((e) => e.failure, 'failure', ListDirFailure.noPermission)));
  });

  test('projects are empty without agentd', () async {
    await repo.dispose();
    repo = make(caps: testCaps(agentd: false));
    expect(await repo.projects('h'), isEmpty);
  });

  test('zellij sessions are polled while watched', () async {
    await repo.dispose();
    repo = make(caps: testCaps(zellij: true));
    final l = await until((l) => byName(l, 'main') != null);
    expect(byName(l, 'main')!.source, SessionSource.zellij);
    await eventually(() => zellij.lists >= 2);
    for (final s in subs) {
      await s.cancel();
    }
    subs.clear();
    final n = zellij.lists;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(zellij.lists, lessThanOrEqualTo(n + 1));

    final pty = await repo.terminal(byName(l, 'main')!);
    expect(zellij.attached, ['main']);
    await pty.close();

    final launched = await repo.launch(hostId: 'h', where: SessionSource.zellij, project: 'webapp', harness: 'bash');
    expect(launched.name, 'webapp');
    expect(zellij.launched.single.cwd, '~/webapp');
    expect(zellij.launched.single.command, isEmpty); // terminal only: the mux's default shell
  });

  test(
    'an SSH shell is listed while open and replays its output to a new view',
    () async {
      final s = await repo.launch(
        hostId: 'h',
        where: SessionSource.shell,
        project: '~/src/api',
        harness: 'bash',
      );
      expect(
        (s.source, s.name, s.project),
        (SessionSource.shell, 'ssh-api', 'api'),
      );
      final pty = shell.ptys.single;
      expect(
        pty.command,
        r'cd "$HOME"/src/api 2>/dev/null || cd; exec "${SHELL:-sh}" -l',
      );
      var l = await until((l) => byName(l, 'ssh-api') != null);

      pty.emit('user@h:~/src/api\$ ');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final view = await repo.terminal(
        byName(l, 'ssh-api')!,
        cols: 60,
        rows: 20,
      );
      final got = StringBuffer();
      subs.add(view.stream.listen((b) => got.write(utf8.decode(b))));
      await eventually(() => got.toString().contains(r'~/src/api$'));
      view.add(utf8.encode('ls\r'));
      expect(pty.written, ['ls\r']);
      expect(pty.size, (60, 20));
      await view.close(); // detach: the shell keeps running
      l = await until((l) => byName(l, 'ssh-api') != null);

      // A second shell in the same project gets its own name.
      final s2 = await repo.launch(
        hostId: 'h',
        where: SessionSource.shell,
        project: '~/src/api',
        harness: 'bash',
      );
      expect(s2.name, 'ssh-api-2');

      pty.exit();
      await until(
        (l) => byName(l, 'ssh-api') == null && byName(l, 'ssh-api-2') != null,
      );
    },
  );

  group('uploadImage', () {
    LiveSessionsRepository withClock() => LiveSessionsRepository(
      hosts: hosts,
      clients: clients,
      now: () => DateTime(2026, 11, 16, 9, 5, 7),
    );
    const session = AgentSession(
      hostId: 'h',
      source: SessionSource.agentd,
      name: 'claude@web/app',
    );
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);
    final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);

    test('writes 0600 into the per-session cache dir and returns the absolute path', () async {
      shell.on(r'XDG_CACHE_HOME', const ExecResult(0, '/home/u/.cache', ''));
      final r = withClock();
      final bytes = png;
      final p1 = await r.uploadImage(session, bytes, extension: 'PNG');
      // A picked screenshot.png re-encoded as JPEG: the bytes decide.
      final p2 = await r.uploadImage(session, jpeg, extension: 'png');
      expect(
        p1,
        '/home/u/.cache/agentd-app/uploads/claude_web_app/20261116-090507-1.png',
      );
      expect(
        p2,
        '/home/u/.cache/agentd-app/uploads/claude_web_app/20261116-090507-2.jpg',
      );
      expect(shell.writes[p1]!.mode, 384); // 0600
      expect(shell.writes[p1]!.data, bytes);
      // Directory created once, private (0700), base resolved once.
      final mk = shell.commands.where((c) => c.contains('mkdir -p')).toList();
      expect(mk, hasLength(1));
      expect(mk.single, contains('umask 077'));
      expect(mk.single, contains('chmod 700'));
      expect(
        shell.commands.where((c) => c.contains('XDG_CACHE_HOME')),
        hasLength(1),
      );
    });

    test(
      'falls back to \$HOME/.cache when the cache dir cannot be read',
      () async {
        final r = withClock();
        final p = await r.uploadImage(session, png, extension: 'png');
        expect(p, startsWith('/home/u/.cache/agentd-app/uploads/'));
      },
    );

    test('session names are sanitized and a bad extension is refused', () {
      expect(uploadDirName('codex@api'), 'codex_api');
      expect(uploadDirName('..'), 'session');
      expect(uploadDirName('a b/../c'), 'a_b_.._c');
      expect(
        uploadFileName(DateTime(2026, 1, 2, 3, 4, 5), 3, 'png'),
        '20260102-030405-3.png',
      );
      expect(
        withClock().uploadImage(session, Uint8List(1), extension: '../x'),
        throwsArgumentError,
      );
    });

    test('a daemon with op upload takes the file itself (relay too)', () async {
      d.answer('info', {'host': 'h', 'version': '0.12.0', 'pid': 1, 'epoch': 'ep1', 'features': ['upload']});
      d.answer('upload', {'path': '/home/u/.local/state/agentd/uploads/claude@web/app/20261116-090507-1.png', 'size': 3});
      final r = withClock();
      expect(await r.canUploadImages(session), isTrue);
      final p = await r.uploadImage(session, png, extension: 'PNG');
      expect(p, '/home/u/.local/state/agentd/uploads/claude@web/app/20261116-090507-1.png');
      expect(d.lastArgs('upload'), {'name': 'claude@web/app', 'ext': 'png', 'data': base64Encode(png)});
      await r.uploadImage(session, jpeg, extension: 'png');
      expect(d.lastArgs('upload')['ext'], 'jpg');
      expect(shell.writes, isEmpty, reason: 'nothing over the shell');
      expect(
        r.uploadImage(session, Uint8List(AgentdClient.maxUploadBytes + 1)..setAll(0, png), extension: 'png'),
        throwsStateError,
      );
    });

    test('a failing write surfaces the error', () async {
      shell.failWrites = true;
      expect(
        withClock().uploadImage(session, png, extension: 'png'),
        throwsStateError,
      );
    });

    test('HEIC and non-images are refused with a reason, nothing is sent', () async {
      shell.on(r'XDG_CACHE_HOME', const ExecResult(0, '/home/u/.cache', ''));
      final heic = Uint8List.fromList([0, 0, 0, 24, ...'ftypheic'.codeUnits, 0, 0, 0, 0]);
      await expectLater(
        withClock().uploadImage(session, heic, extension: 'png'),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('HEIC'))),
      );
      await expectLater(
        withClock().uploadImage(session, Uint8List.fromList([1, 2, 3]), extension: 'png'),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('formato de imagen no admitido'))),
      );
      expect(shell.writes, isEmpty);
    });

    test('the extension comes from the signature', () {
      expect(imageExtensionOf(png), 'png');
      expect(imageExtensionOf(jpeg), 'jpg');
      expect(imageExtensionOf('GIF89a...'.codeUnits), 'gif');
      expect(imageExtensionOf('GIF87a...'.codeUnits), 'gif');
      expect(imageExtensionOf([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBPVP8 '.codeUnits]), 'webp');
      expect(imageExtensionOf([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits]), isNull);
      expect(imageExtensionOf(const [0x89, 0x50]), isNull);
      expect(imageExtensionOf(const []), isNull);
      expect(unsupportedImageReason(png), isNull);
    });
  });
}
