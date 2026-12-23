import 'dart:async';

import 'package:agentd_app/src/agentd/agentd.dart' show AgentdTransportError;
import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
import 'package:flutter_test/flutter_test.dart';

import '../agentd/fake_daemon.dart';
import 'fakes.dart';

// Typed approvals (agentd docs/design/api/approvals.md) through the board
// repository: pending approvals on the board, the envelope by op approvals,
// the answer by op approval_answer, refresh on approval.changed.
void main() {
  late FakeDaemon d;
  late StubHosts hosts;
  late AgentdClients clients;
  late LiveBoardRepository repo;
  late Map<String, Object?> board;
  FakeConn? bus;
  var seq = 100;
  final subs = <StreamSubscription<Object?>>[];
  const envelope = '{"v":2,"request":"e30","broker":"kabc","sig":"AA"}';

  void event(String kind, {String? session, Object? data}) =>
      bus!.line({'seq': ++seq, 'epoch': 'ep1', 'time': '2026-12-22T10:00:00Z', 'kind': kind, 'session': ?session, 'data': ?data});

  Map<String, Object?> approvalJson({String state = 'pending', bool withEnvelope = false}) => {
    'id': '0123456789abcdef01234567',
    'requester': 'claude@webapp',
    'session': 'claude@webapp',
    'state': state,
    if (withEnvelope) 'envelope': envelope,
    'created_at': '2026-12-22T10:00:00Z',
    'expires_at': '2026-12-22T10:05:00Z',
  };

  setUp(() {
    d = FakeDaemon();
    bus = null;
    board = {...boardJson(), 'approvals': [approvalJson()]};
    hosts = StubHosts([onlineHost('h', testCaps())], {'h': DataShell(daemon: d)});
    clients = AgentdClients(hosts);
    repo = LiveBoardRepository(hosts: hosts, clients: clients, refreshDebounce: const Duration(milliseconds: 10), retry: const Duration(milliseconds: 40));
    d.on('board', (c) => c.ok(board));
    d.on('info', (c) => c.ok({'version': '0.24.0', 'features': ['approval']}));
    d.on('subscribe', (c) {
      bus = c;
      c.ok({'epoch': 'ep1', 'seq': 5, 'sessions': <Object?>[]});
    });
  });

  tearDown(() async {
    for (final s in subs) {
      await s.cancel();
    }
    subs.clear();
    await repo.dispose();
    await clients.dispose();
  });

  List<HostBoard> watch() {
    final out = <HostBoard>[];
    subs.add(repo.watch('h').listen(out.add));
    return out;
  }

  test('pending approvals are on the board; the subscription adds the approval kind', () async {
    final out = watch();
    await eventually(() => out.isNotEmpty && bus != null);
    final a = out.single.approvals.single;
    expect((a.hostId, a.id, a.requester, a.session), ('h', '0123456789abcdef01234567', 'claude@webapp', 'claude@webapp'));
    expect(a.expiresAt, DateTime.utc(2026, 12, 22, 10, 5));
    expect(d.lastArgs('subscribe')['kinds'], contains('approval'));
  });

  test('a daemon without the feature is not asked for approval events', () async {
    d.on('info', (c) => c.ok({'version': '0.23.0', 'features': <String>[]}));
    final out = watch();
    await eventually(() => out.isNotEmpty && bus != null);
    expect(d.lastArgs('subscribe')['kinds'], isNot(contains('approval')));
  });

  test('approval.changed refreshes the board', () async {
    final out = watch();
    await eventually(() => out.isNotEmpty && bus != null);
    board = {...boardJson(digest: 'b2')};
    event('approval.changed', session: 'claude@webapp', data: {'id': '0123456789abcdef01234567', 'requester': 'claude@webapp', 'state': 'answered'});
    await eventually(() => out.length == 2);
    expect(out.last.approvals, isEmpty);
  });

  test('the envelope comes byte for byte from op approvals', () async {
    d.on('approvals', (c) => c.ok({'approvals': [approvalJson(withEnvelope: true)], 'digest': 'a1'}));
    expect(await repo.approvalEnvelope('h', '0123456789abcdef01234567'), envelope);
    expect(d.lastArgs('approvals'), isEmpty, reason: 'default states = pending');
    await expectLater(
      repo.approvalEnvelope('h', 'other'),
      throwsA(isA<ApprovalException>().having((e) => e.failure, 'failure', ApprovalFailure.closed)),
    );
  });

  test('answer sends the response as is; refused answers map to failures', () async {
    d.on('approval_answer', (c) => c.ok(approvalJson(state: 'answered')));
    const response = '{"v":2,"id":"0123456789abcdef01234567","decision":"deny"}';
    await repo.answerApproval('h', '0123456789abcdef01234567', response);
    expect(d.lastArgs('approval_answer'), {'id': '0123456789abcdef01234567', 'response': response});

    Future<void> refused(String code, ApprovalFailure f, [String message = 'no']) async {
      d.on('approval_answer', (c) => c.fail(message, code: code));
      await expectLater(repo.answerApproval('h', 'x', response), throwsA(isA<ApprovalException>().having((e) => e.failure, 'failure', f)));
    }

    await refused('conflict', ApprovalFailure.closed);
    await refused('not_found', ApprovalFailure.closed);
    await refused('forbidden', ApprovalFailure.forbidden);
    await refused('invalid', ApprovalFailure.invalid);
    await refused('invalid', ApprovalFailure.unavailable, 'unknown op "approval_answer"');
  });

  group('resume and relay reconnect', () {
    // A long retry: only the wake can bring the board back in time.
    setUp(() => repo = LiveBoardRepository(hosts: hosts, clients: clients, refreshDebounce: const Duration(milliseconds: 10), retry: const Duration(minutes: 5)));

    // Drops the event connection while dials fail, as with the app in the
    // background, until the subscription sits in a 2 s backoff.
    Future<void> offline() async {
      d.dialError = const AgentdTransportError('relay down');
      final dials = d.dials;
      await bus!.close();
      await eventually(() => d.dials >= dials + 2);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    test('an approval that came while away shows at once, not after the backoff', () async {
      board = {...boardJson(), 'approvals': <Object?>[]};
      final out = watch();
      await eventually(() => out.isNotEmpty && bus != null);
      expect(out.last.approvals, isEmpty);
      await offline();
      board = {...boardJson(digest: 'b2'), 'approvals': [approvalJson()]};
      d.dialError = null;
      final subscribes = d.requests.where((r) => r['op'] == 'subscribe').length;
      final watch0 = Stopwatch()..start();
      await repo.refreshAll();
      // The board streams deliver asynchronously.
      await eventually(() => out.last.approvals.isNotEmpty, timeout: const Duration(milliseconds: 300));
      expect(out.last.approvals.single.id, '0123456789abcdef01234567');
      await eventually(() => d.requests.where((r) => r['op'] == 'subscribe').length > subscribes, timeout: const Duration(milliseconds: 900));
      expect(watch0.elapsed, lessThan(const Duration(seconds: 1)));
    });

    test('an approval answered or expired while away goes away', () async {
      final out = watch();
      await eventually(() => out.isNotEmpty && bus != null);
      expect(out.last.approvals, hasLength(1));
      await offline();
      board = {...boardJson(digest: 'b2'), 'approvals': <Object?>[]};
      d.dialError = null;
      await repo.refreshAll();
      await eventually(() => out.last.approvals.isEmpty, timeout: const Duration(milliseconds: 300));
    });

    test('a host that comes back online is asked at once', () async {
      board = {...boardJson(), 'approvals': <Object?>[]};
      final out = watch();
      await eventually(() => out.isNotEmpty && bus != null);
      hosts.set([HostStatus(onlineHost('h', testCaps()).config)]);
      await eventually(() => !out.last.available);
      board = {...boardJson(digest: 'b2'), 'approvals': [approvalJson()]};
      hosts.set([onlineHost('h', testCaps())]);
      await eventually(() => out.last.approvals.isNotEmpty, timeout: const Duration(milliseconds: 900));
    });
  });
}
