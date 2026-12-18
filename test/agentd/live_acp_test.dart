// Live check of ACP sessions (agentd 0.23, feature acp; plan acp-sessions,
// AGED-US-0085) against a real THROWAWAY daemon (never the user's daemon)
// whose profile (AGENTD_TEST_HARNESS, default claude) starts agentd's fakeacp test agent (never a real
// agent) as its acp_cmd, with this FAKEACP_SCRIPT in the daemon's env:
//
//   say GOT: {prompt}
//   tool t1 echo hi
//   permission t1
//   say after permission
//   sleep 20s
//   say late
//
// The app launches it in ACP mode over a relay-style host (no shell),
// sees it marked acp, prompts it, answers the permission request with an
// option button (act choose), interrupts the turn and terminates it.
// Skipped unless AGENTD_TEST_DIR names the daemon dir (socket d.sock) and
// AGENTD_TEST_PROJECT an absolute directory for the session:
//
//   AGENTD_TEST_DIR=$T/d AGENTD_TEST_PROJECT=$T/proj \
//     flutter test test/agentd/live_acp_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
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
  final env = Platform.environment;
  final dir = env['AGENTD_TEST_DIR'];
  final project = env['AGENTD_TEST_PROJECT'];
  // The profile whose acp_cmd is fakeacp.
  final harness = env['AGENTD_TEST_HARNESS'] ?? 'claude';

  test('ACP session: launch, chat, permission, interrupt, terminate', () async {
    Future<ByteChannel> dial(String _) async => _SocketChannel(await Socket.connect(InternetAddress('$dir/d.sock', type: InternetAddressType.unix), 0));
    final hosts = StubHosts([
      HostStatus(
        const HostConfig(
          id: 'h',
          name: 'h',
          host: 'relay.example',
          user: '',
          transport: HostTransport.relay,
          relay: RelayHostInfo(relayUrl: 'wss://relay.example', route: 'x', hostKey: 'k', deviceId: 'd', scope: RelayScope.admin, kind: 'owner'),
        ),
        state: HostState.online,
        capabilities: testCaps(),
      ),
    ], const {});
    hosts.relayDial = dial;
    final repo = LiveSessionsRepository(hosts: hosts, clients: AgentdClients(hosts), chatInterval: Duration.zero);
    final sessions = <AgentSession>[];
    final sub = repo.watch().listen((l) => sessions
      ..clear()
      ..addAll(l));
    addTearDown(sub.cancel);

    Future<T> waitFor<T>(T? Function() read, {String what = 'condition', int seconds = 30}) async {
      for (var i = 0; i < seconds * 5; i++) {
        final v = read();
        if (v != null) return v;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      fail('timed out waiting for $what');
    }

    // 1. The daemon offers ACP and `fake` has an ACP command.
    final support = await repo.launchSupport('h');
    expect(support.acp, isTrue);
    expect(support.acpUnavailable(harness), isNull);

    // 2. Launch in ACP mode: the session is listed as acp.
    final s = await repo.launch(hostId: 'h', where: SessionSource.agentd, project: project!, harness: harness, mode: LaunchMode.acp);
    expect(s.acp, isTrue);
    await waitFor(() => sessions.where((x) => x.name == s.name && x.acp).firstOrNull, what: 'acp session listed');

    // 3. The chat: prompt it, the agent's reply arrives.
    SessionView? view;
    final vs = repo.view(s).listen((v) => view = v);
    addTearDown(vs.cancel);
    await waitFor(() => view?.session.status == AgentStatus.idle ? view : null, what: 'idle after start');
    await repo.prompt(s, 'hola ACP');
    String text() => [for (final i in view?.items ?? const <ChatItem>[]) i.text].join('\n');
    await waitFor(() => text().contains('GOT: hola ACP') ? true : null, what: 'agent reply');

    // 4. The permission request is an option: choose allow.
    final pending = await waitFor(() => view?.session.pending, what: 'permission request');
    final allow = pending.options.firstWhere((o) => o.label.toLowerCase().contains('allow'), orElse: () => pending.options.first);
    await repo.choose(s, allow, revision: pending.revision!, epoch: pending.epoch!);
    await waitFor(() => text().contains('after permission') ? true : null, what: 'turn goes on after the answer');

    // 5. Detener (act interrupt) ends the sleeping turn: 'late' never comes.
    await waitFor(() => view?.session.status == AgentStatus.working ? true : null, what: 'working in sleep');
    await repo.interrupt(s);
    await waitFor(() => view?.session.status == AgentStatus.idle ? true : null, what: 'idle after interrupt');
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(text(), isNot(contains('late')));

    // 6. No terminal: the daemon refuses attach.
    await expectLater(repo.terminal(s), throwsA(anything));

    // 7. Terminate.
    await repo.terminate(s);
    await waitFor(() => sessions.any((x) => x.name == s.name) ? null : true, what: 'session gone');
  }, skip: dir == null || project == null ? 'needs AGENTD_TEST_DIR and AGENTD_TEST_PROJECT (a throwaway daemon with feature acp)' : false, timeout: const Timeout(Duration(minutes: 3)));
}
