// Watch subscriptions of the sample hosts, in memory (demo mode, tests):
// `estudio` runs the service, `vps-hetzner` has it stopped, the others do not
// serve it.

import 'dart:async';

import '../../core/contracts.dart';
import 'fake_repositories.dart' show FakeCall;

class FakeWatchRepository implements WatchRepository {
  FakeWatchRepository({DateTime? now, Map<String, HostWatch>? hosts}) : _now = now ?? DateTime.now() {
    this.hosts = hosts ?? {'estudio': _seed(_now), 'vps-hetzner': const HostWatch(service: WatchService.stopped)};
  }

  final DateTime _now;
  late final Map<String, HostWatch> hosts;
  final _changes = StreamController<String>.broadcast();
  int _next = 3;
  int loads = 0;

  /// Recorded calls: `session` is the host, `arg` what it was called with.
  final List<FakeCall> calls = [];

  /// When set, every call but [load] fails with it.
  WatchException? error;
  WatchException? loadError;
  WatchTest testResult = const WatchTest(seen: 42, matched: 2, samples: ['ERROR payment: timeout after 30 s', 'ERROR db: too many connections']);

  static HostWatch _seed(DateTime now) => HostWatch(
    service: WatchService.running,
    sources: [
      const WatchSource(name: 'agentd', type: 'agentd', running: true),
      WatchSource(name: 'errores-web', type: 'exec', proposedBy: 'claude@webapp', hash: 'h1', running: true, lastRun: now.subtract(const Duration(seconds: 20)), events: 42, subs: 1),
      WatchSource(name: 'correo-soporte', type: 'ext', proposedBy: 'claude@docs', hash: 'h2', running: true, down: true, lastError: 'imap: login: authentication failed', lastRun: now.subtract(const Duration(minutes: 3)), subs: 1),
      const WatchSource(name: 'cola-trabajos', type: 'exec', state: WatchSourceState.pending, proposedBy: 'claude@docs', hash: 'h3'),
    ],
    subs: [
      WatchSubscription(id: 'w1', session: 'claude@webapp', source: 'errores-web', match: 'ERROR|panic', expiresAt: now.add(const Duration(days: 6)), matched: 7, unread: 2, oldestUnread: now.subtract(const Duration(minutes: 9))),
      WatchSubscription(id: 'w2', session: 'claude@docs', source: 'correo-soporte', paused: true, reason: 'by human:demo', expiresAt: now.add(const Duration(days: 2))),
    ],
  );

  void _set(String hostId, {List<WatchSource>? sources, List<WatchSubscription>? subs}) {
    final w = hosts[hostId]!;
    hosts[hostId] = HostWatch(service: w.service, sources: sources ?? w.sources, subs: subs ?? w.subs);
    _changes.add(hostId);
  }

  /// Another client (or the agent) changed the host's sources.
  void setSource(String hostId, WatchSource s) => _set(hostId, sources: [for (final x in hosts[hostId]!.sources) x.name == s.name ? s : x]);

  HostWatch _call(String method, String hostId, Object? arg) {
    calls.add(FakeCall(method, hostId, arg: arg));
    if (error != null) throw error!;
    final w = hosts[hostId];
    if (w == null) throw const WatchException(WatchFailure.unavailable);
    if (w.service != WatchService.running) throw const WatchException(WatchFailure.stopped);
    return w;
  }

  @override
  Future<HostWatch> load(String hostId) async {
    loads++;
    if (loadError != null) throw loadError!;
    return hosts[hostId] ?? const HostWatch(service: WatchService.unsupported);
  }

  @override
  Stream<void> changes(String hostId) => _changes.stream.where((h) => h == hostId);

  WatchSource _find(HostWatch w, String name) =>
      w.sources.where((s) => s.name == name).firstOrNull ?? (throw const WatchException(WatchFailure.notFound));

  @override
  Future<WatchSource> source(String hostId, String name) async {
    final s = _find(_call('source', hostId, name), name);
    return WatchSource(
      name: s.name,
      type: s.type,
      state: s.state,
      updatePending: s.updatePending,
      proposedBy: s.proposedBy,
      hash: s.hash,
      running: s.running,
      down: s.down,
      lastError: s.lastError,
      lastRun: s.lastRun,
      events: s.events,
      subs: s.subs,
      questionId: s.questionId,
      review: s.review.isNotEmpty || s.builtin
          ? s.review
          : '${s.proposedBy} quiere crear la fuente «${s.name}». Se ejecutará sin supervisión, con tus permisos, aunque el agente se cierre.\n\n'
                'Comando: ./scripts/${s.name}.sh --json\nDirectorio: /home/demo/src/webapp\nFrecuencia: cada 30s\n\n'
                'Huella: ${s.hash}. Si cambia algo, se volverá a preguntar.',
    );
  }

  @override
  Future<void> decide(String hostId, String name, {required String hash, required bool approve}) async {
    final s = _find(_call(approve ? 'approve' : 'reject', hostId, (name, hash)), name);
    if (!s.needsDecision || s.hash != hash) throw const WatchException(WatchFailure.conflict);
    final ok = approve || s.state == WatchSourceState.approved;
    setSource(
      hostId,
      WatchSource(name: s.name, type: s.type, state: ok ? WatchSourceState.approved : WatchSourceState.rejected, proposedBy: s.proposedBy, hash: s.hash, running: ok, subs: s.subs),
    );
  }

  @override
  Future<void> removeSource(String hostId, String name) async {
    final w = _call('removeSource', hostId, name);
    _set(hostId, sources: [for (final s in w.sources) if (s.name != name) s], subs: [for (final s in w.subs) if (s.source != name) s]);
  }

  @override
  Future<void> subscribe(String hostId, {required String source, required String session, String match = '', bool once = false}) async {
    final w = _call('subscribe', hostId, (source, session, match, once));
    _set(hostId, subs: [...w.subs, WatchSubscription(id: 'w${_next++}', session: session, source: source, match: match, once: once, expiresAt: _now.add(const Duration(days: 7)))]);
  }

  void _change(String method, String hostId, String id, WatchSubscription? Function(WatchSubscription s) f) {
    final w = _call(method, hostId, id);
    if (!w.subs.any((s) => s.id == id)) throw const WatchException(WatchFailure.notFound);
    _set(hostId, subs: [for (final s in w.subs) ?(s.id == id ? f(s) : s)]);
  }

  static WatchSubscription _copy(WatchSubscription s, {bool? paused, DateTime? expiresAt}) => WatchSubscription(
    id: s.id,
    session: s.session,
    source: s.source,
    match: s.match,
    exclude: s.exclude,
    where: s.where,
    once: s.once,
    paused: paused ?? s.paused,
    reason: paused == null ? s.reason : (paused ? 'by human:demo' : ''),
    expiresAt: expiresAt ?? s.expiresAt,
    matched: s.matched,
    unread: s.unread,
    oldestUnread: s.oldestUnread,
  );

  @override
  Future<void> pause(String hostId, String id) async => _change('pause', hostId, id, (s) => _copy(s, paused: true));

  @override
  Future<void> resume(String hostId, String id) async => _change('resume', hostId, id, (s) => _copy(s, paused: false));

  @override
  Future<void> renew(String hostId, String id) async => _change('renew', hostId, id, (s) => _copy(s, expiresAt: _now.add(const Duration(days: 7))));

  @override
  Future<void> cancel(String hostId, String id) async => _change('cancel', hostId, id, (_) => null);

  @override
  Future<WatchTest> test(String hostId, {required String source, String match = ''}) async {
    _call('test', hostId, (source, match));
    return testResult;
  }
}
