// WatchRepository over agentd: op watch on the host's daemon, which forwards
// it to the agentd-watch service, and the watch.changed event.

import 'dart:async';

import '../agentd/agentd.dart';
import '../core/contracts.dart';
import 'agentd_clients.dart';

class AgentdWatchRepository implements WatchRepository {
  AgentdWatchRepository({required this._hosts, required this._clients});

  final HostsRepository _hosts;
  final AgentdClients _clients;

  /// Clients whose daemon said it serves op watch (a refusal is not kept: the
  /// daemon may be upgraded behind the same client).
  final Set<AgentdClient> _served = {};

  Future<AgentdClient> _client(String hostId) async =>
      await _clients.forHost(hostId) ?? (throw const WatchException(WatchFailure.unavailable, 'no reachable agentd'));

  Future<T> _run<T>(String hostId, Future<T> Function(AgentdClient c) op) async {
    final c = await _client(hostId);
    try {
      return await op(c);
    } on AgentdError catch (e) {
      throw WatchException(switch (e.code) {
        AgentdErrorCode.forbidden => WatchFailure.forbidden,
        AgentdErrorCode.notFound => WatchFailure.notFound,
        AgentdErrorCode.conflict => WatchFailure.conflict,
        AgentdErrorCode.invalid => WatchFailure.invalid,
        AgentdErrorCode.busy => WatchFailure.busy,
        AgentdErrorCode.notReady => WatchFailure.stopped,
        _ => WatchFailure.unavailable,
      }, e.message);
    } on WatchException {
      rethrow;
    } catch (e) {
      throw WatchException(WatchFailure.unavailable, '${e.runtimeType}');
    }
  }

  @override
  Future<HostWatch> load(String hostId) async {
    final config = (await _hosts.watch().first).where((h) => h.config.id == hostId).firstOrNull?.config;
    const none = HostWatch(service: WatchService.unsupported);
    if (config != null && !config.canWatch) return none;
    try {
      return await _run(hostId, (c) async {
        if (!_served.contains(c)) {
          if (!(await c.info()).has(watchFeature)) return none;
          _served.add(c);
        }
        final [sources, subs] = await Future.wait([c.watch('sources'), c.watch('ls')]);
        return HostWatch(
          service: WatchService.running,
          sources: [for (final s in sources.sources) _source(s)],
          subs: [for (final s in subs.subs) _sub(s)],
        );
      });
    } on WatchException catch (e) {
      switch (e.failure) {
        // A daemon that has the op but not this contract.
        case WatchFailure.forbidden || WatchFailure.invalid:
          return none;
        case WatchFailure.stopped:
          return const HostWatch(service: WatchService.stopped);
        default:
          rethrow;
      }
    }
  }

  @override
  Stream<void> changes(String hostId) async* {
    final c = await _clients.forHost(hostId);
    if (c == null) return;
    // A daemon that refuses the kind ends the stream with an error: the
    // screen refreshes by itself while it is open.
    yield* c
        .subscribe(kinds: const ['watch'])
        .events
        .handleError((Object _) {})
        .where((e) => e is WatchChangedEvent || e is ResyncEvent || (e is SubscribedEvent && e.reconnect));
  }

  @override
  Future<WatchSource> source(String hostId, String name) => _run(hostId, (c) async {
    final s = (await c.watch('source_show', source: name)).sources.firstOrNull;
    if (s == null) throw const WatchException(WatchFailure.notFound);
    return _source(s);
  });

  @override
  Future<void> decide(String hostId, String name, {required String hash, required bool approve}) async {
    // The daemon takes no hash from a person on SSH as "whatever waits now".
    if (hash.isEmpty) throw const WatchException(WatchFailure.invalid, 'no hash');
    await _run(hostId, (c) => c.watch(approve ? 'source_approve' : 'source_reject', source: name, hash: hash));
  }

  @override
  Future<void> removeSource(String hostId, String name) => _run(hostId, (c) => c.watch('source_rm', source: name));

  @override
  Future<void> subscribe(String hostId, {required String source, required String session, String match = '', bool once = false}) =>
      _run(hostId, (c) => c.watch('add', source: source, session: session, match: match, once: once));

  @override
  Future<void> pause(String hostId, String id) => _run(hostId, (c) => c.watch('pause', id: id));

  @override
  Future<void> resume(String hostId, String id) => _run(hostId, (c) => c.watch('resume', id: id));

  @override
  Future<void> renew(String hostId, String id) => _run(hostId, (c) => c.watch('renew', id: id));

  @override
  Future<void> cancel(String hostId, String id) => _run(hostId, (c) => c.watch('rm', id: id));

  @override
  Future<WatchTest> test(String hostId, {required String source, String match = ''}) => _run(hostId, (c) async {
    final r = await c.watch('test', source: source, match: match);
    return WatchTest(seen: r.seen, matched: r.matched, samples: r.samples);
  });

  static WatchSource _source(AgentdWatchSource s) => WatchSource(
    name: s.name,
    type: s.type,
    state: switch (s.state) {
      'approved' => WatchSourceState.approved,
      'pending' => WatchSourceState.pending,
      _ => WatchSourceState.rejected,
    },
    updatePending: s.updatePending,
    proposedBy: s.proposedBy,
    hash: s.hash,
    running: s.running,
    down: s.down,
    lastError: s.lastError,
    lastRun: s.lastRun,
    events: s.events,
    subs: s.subs,
    review: s.review,
    questionId: s.questionId,
  );

  static WatchSubscription _sub(AgentdWatchSub s) => WatchSubscription(
    id: s.id,
    session: s.session,
    source: s.source,
    match: s.match,
    exclude: s.exclude,
    where: s.where,
    once: s.once,
    paused: s.state == 'paused',
    reason: s.reason,
    expiresAt: s.expiresAt,
    matched: s.matched,
    unread: s.unread,
    oldestUnread: s.oldestUnread,
  );
}
