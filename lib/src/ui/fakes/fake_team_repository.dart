// Team channels on in-memory sample data: one team "acme" on every sample
// host, with asks to review and to confirm, pending members, a board, an
// outbox and leases. Records every call; no signing (the real repository
// signs with the device key, see `data/team_repository.dart`).

import 'dart:async';

import '../../core/contracts.dart';
import 'fake_repositories.dart' show FakeCall;

class FakeTeamRepository implements TeamRepository {
  FakeTeamRepository({DateTime? now, this.admin = true, this.linked = true}) : _now = now ?? DateTime.now() {
    _seed();
  }

  final DateTime _now;

  /// This user is an admin of the team (pending members are shown).
  bool admin;

  /// The hosts are linked to a team (false: no team at all).
  bool linked;

  final List<FakeCall> calls = [];
  final _events = StreamController<TeamEvent>.broadcast();

  /// When set, every call fails with it.
  Object? error;

  /// When set, signing calls (answer, confirm, admit, forceRelease) fail with it.
  Object? signError;

  /// Kid of this app's device key; set another one to show a device that
  /// is not in the roster yet ("Registrar este dispositivo").
  String thisKid = 'kfakethisdevice01';

  static const team = 'acme';
  static const me = 'jose';

  late List<TeamAsk> _asks;
  late TeamPending _pending;
  late List<TeamOutboxItem> _outbox;
  late List<TeamLease> _leases;
  late TeamRoster _roster;
  final Map<String, TeamJoin> _joins = {};
  int _seq = 100;

  String _ts(Duration ago) => _now.subtract(ago).toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+Z$'), 'Z');
  String _future(Duration d) => _now.add(d).toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+Z$'), 'Z');

  void _seed() {
    _roster = TeamRoster(
      team: team,
      version: 7,
      name: 'Acme backend',
      members: [
        const TeamMember(
          user: me,
          display: 'José',
          role: TeamRole.admin,
          areas: ['infra/*'],
          devices: [TeamDevice(kid: 'kfakethisdevice01', name: 'Este móvil', hw: true, level: 'strongbox', admin: true, isThisDevice: true)],
          hosts: ['portatil'],
        ),
        const TeamMember(user: 'ana', display: 'Ana', role: TeamRole.member, areas: ['db', 'api/*'], devices: [TeamDevice(kid: 'kana000000000001', name: 'iPhone de Ana', hw: true, level: 'se')], hosts: ['ana-laptop']),
        const TeamMember(user: 'beto', display: 'Beto', role: TeamRole.member, areas: ['frontend/*'], devices: [TeamDevice(kid: 'kbeto00000000001', name: 'Pixel', hw: true, level: 'tee')], hosts: ['beto-pc']),
      ],
      channels: const [TeamChannel(name: 'backend', members: ['*'], post: ['*']), TeamChannel(name: 'releases', members: ['*'], post: ['jose'])],
      resources: const [TeamResource(id: 'staging-db', kind: 'database', mode: 'exclusive', maxLease: '2h', stewards: ['ana']), TeamResource(id: 'deploy-prod', kind: 'pipeline', mode: 'exclusive', maxLease: '30m', stewards: ['jose'])],
    );
    _asks = [
      TeamAsk(
        team: team,
        ask: 'a17',
        fromUser: 'ana',
        fromSession: 'claude@api',
        to: 'area:infra',
        reviewers: const [me],
        question: '¿Puedo subir el límite de conexiones de pgbouncer de 100 a 200 en staging?\nEl pico de ayer saturó el pool.',
        options: const ['sí', 'no'],
        task: 't3',
        created: _ts(const Duration(minutes: 12)),
        expires: _future(const Duration(hours: 23)),
        state: TeamAskState.pendingReviewer,
        qhash: '9bf14be79456053b42fake00000000000000000000000000000000000000000a17',
      ),
      TeamAsk(
        team: team,
        ask: 'a18',
        fromUser: me,
        fromSession: 'claude@agentd',
        to: 'area:db',
        reviewers: const ['ana'],
        question: '¿Puedo añadir un índice en users(email)? Bloquea ~2 s.',
        created: _ts(const Duration(hours: 1)),
        expires: _future(const Duration(hours: 22)),
        state: TeamAskState.pendingOwner,
        qhash: '0000fake00000000000000000000000000000000000000000000000000000a18',
        review: TeamAskReview(
          reviewer: 'ana',
          decision: ReviewDecision.approve,
          text: 'Sí, pero fuera de horario: después de las 20:00.',
          textHash: 'fake',
          at: _ts(const Duration(minutes: 5)),
          expires: _future(const Duration(hours: 22)),
          kid: 'kana000000000001',
          sig: 'fake',
        ),
      ),
      TeamAsk(
        team: team,
        ask: 'a19',
        fromUser: me,
        fromSession: 'claude@agentd',
        to: '@beto',
        reviewers: const ['beto'],
        question: '¿Puedo cambiar el color primario del panel de admin?',
        created: _ts(const Duration(minutes: 2)),
        expires: _future(const Duration(hours: 23)),
        state: TeamAskState.pendingOwnerPre,
        qhash: '0000fake00000000000000000000000000000000000000000000000000000a19',
      ),
    ];
    _pending = TeamPending(
      members: [PendingTeamMember(user: 'carla', display: 'Carla', hostKey: 'X25519fakekey', hostLabel: 'carla-mac', requestedAt: _now.subtract(const Duration(minutes: 30)))],
      devices: [PendingTeamDevice(user: 'beto', kid: 'kbeto00000000002', pub: 'fake', name: 'iPad de Beto', hw: true, level: 'se', requestedAt: _now.subtract(const Duration(minutes: 8)))],
    );
    _outbox = [
      TeamOutboxItem(id: 41, session: 'claude@agentd', to: 'team:acme/#backend', subject: 'migración', body: 'He terminado la migración de la tabla orders; ¿alguien tiene una sesión abierta contra staging-db?', createdAt: _now.subtract(const Duration(minutes: 3))),
    ];
    _leases = [
      TeamLease(
        resource: 'staging-db',
        lease: 'l9',
        holder: const TeamLeaseHolder(user: 'ana', session: 'claude@api'),
        mode: 'exclusive',
        token: 42,
        purpose: 'migración de índices',
        expires: _now.add(const Duration(minutes: 50)),
        queue: const [TeamLeaseHolder(user: me, session: 'claude@agentd')],
      ),
    ];
  }

  Future<void> _check() async {
    await Future<void>.value(); // async, without a timer (tests end with none pending)
    if (error != null) throw error!;
    if (!linked) throw const TeamException(TeamFailure.notFound, 'no team');
  }

  void _emit(String hostId, String kind, {String? ask}) => _events.add(TeamEvent(hostId: hostId, kind: kind, team: team, ask: ask));

  @override
  Future<List<TeamStatus>> status(String hostId) async {
    await Future<void>.value(); // async, without a timer (tests end with none pending)
    if (error != null) throw error!;
    if (!linked) return const [];
    if (needsGenesis) return const [TeamStatus(team: team, user: me, state: TeamLinkState.pending, hostKey: 'HOSTKEY', hostLabel: 'portatil')];
    return [
      TeamStatus(team: team, user: me, role: admin ? TeamRole.admin : TeamRole.member, state: TeamLinkState.online, rosterVersion: _roster.version, members: _roster.members.length, since: _now.subtract(const Duration(hours: 2))),
    ];
  }

  @override
  Stream<TeamEvent> events(String hostId) => _events.stream.where((e) => e.hostId == hostId);

  @override
  Future<DeviceKeyStatus> deviceKey() async => DeviceKeyStatus(kid: thisKid, hw: true, level: 'strongbox');

  @override
  Future<TeamRoster> roster(String hostId, String team) async {
    await _check();
    return _roster;
  }

  @override
  Future<bool> registerDevice(String hostId, String team, {required String name}) async {
    calls.add(FakeCall('registerDevice', hostId, arg: name));
    await _check();
    // Pending until an admin signs a roster with it.
    return false;
  }

  @override
  Future<TeamPending> pending(String hostId, String team) async {
    await _check();
    if (!admin) throw const TeamException(TeamFailure.forbidden, 'admin only');
    return _pending;
  }

  @override
  Future<int> admit(String hostId, String team, {List<TeamAdmission> members = const [], List<PendingTeamDevice> devices = const []}) async {
    calls.add(FakeCall('admit', hostId, arg: [for (final m in members) '${m.member.user}:${m.role.name}', for (final d in devices) d.kid]));
    await _check();
    if (signError != null) throw signError!;
    if (!admin) throw const TeamException(TeamFailure.forbidden, 'admin only');
    final users = {for (final m in members) m.member.user};
    final kids = {for (final d in devices) d.kid};
    _pending = TeamPending(
      members: [for (final m in _pending.members) if (!users.contains(m.user)) m],
      devices: [for (final d in _pending.devices) if (!kids.contains(d.kid)) d],
    );
    _roster = TeamRoster(
      team: _roster.team,
      version: _roster.version + 1,
      name: _roster.name,
      members: [
        for (final m in _roster.members)
          TeamMember(
            user: m.user,
            display: m.display,
            role: m.role,
            areas: m.areas,
            hosts: m.hosts,
            devices: [...m.devices, for (final d in devices) if (d.user == m.user) TeamDevice(kid: d.kid, name: d.name, hw: d.hw, level: d.level)],
          ),
        for (final a in members) TeamMember(user: a.member.user, display: a.member.display, role: a.role, areas: a.areas, hosts: [a.member.hostLabel]),
      ],
      channels: _roster.channels,
      resources: _roster.resources,
    );
    _emit(hostId, 'roster');
    return _roster.version;
  }

  @override
  Future<List<TeamAsk>> asks(String hostId, String team, TeamAskRole role, {List<TeamAskState>? states}) async {
    await _check();
    bool mine(TeamAsk a) => switch (role) {
      TeamAskRole.reviewer => a.reviewers.contains(me),
      TeamAskRole.owner || TeamAskRole.agent => a.fromUser == me,
    };
    return [for (final a in _asks) if (mine(a) && (states == null || states.contains(a.state))) a];
  }

  TeamAsk _with(TeamAsk a, {required TeamAskState state, TeamAskReview? review, TeamAskConfirm? confirm}) => TeamAsk(
    team: a.team,
    ask: a.ask,
    fromUser: a.fromUser,
    fromSession: a.fromSession,
    to: a.to,
    reviewers: a.reviewers,
    question: a.question,
    options: a.options,
    task: a.task,
    created: a.created,
    expires: a.expires,
    state: state,
    qhash: a.qhash,
    review: review ?? a.review,
    confirm: confirm ?? a.confirm,
  );

  TeamAsk _find(TeamAsk ask) {
    final a = _asks.where((x) => x.ask == ask.ask).firstOrNull;
    if (a == null) throw const TeamException(TeamFailure.notFound, 'no such ask');
    return a;
  }

  @override
  Future<void> answer(String hostId, TeamAsk ask, ReviewDecision decision, String text) async {
    calls.add(FakeCall('answer', hostId, arg: '${ask.ask}:${decision.name}:$text'));
    await _check();
    if (signError != null) throw signError!;
    final a = _find(ask);
    if (a.state != TeamAskState.pendingReviewer) throw const TeamException(TeamFailure.invalid, 'ask is not waiting for a review');
    _asks = [
      for (final x in _asks)
        x.ask != a.ask
            ? x
            : _with(
                x,
                state: TeamAskState.pendingOwner,
                review: TeamAskReview(reviewer: me, decision: decision, text: text, textHash: 'fake', at: _ts(Duration.zero), expires: x.expires, kid: 'kfakethisdevice01', sig: 'fake'),
              ),
    ];
    _emit(hostId, 'ask', ask: a.ask);
  }

  @override
  Future<void> confirm(String hostId, TeamAsk ask, {required bool approve, String instruction = ''}) async {
    calls.add(FakeCall('confirm', hostId, arg: '${ask.ask}:${approve ? 'confirm' : 'reject'}:$instruction'));
    await _check();
    if (signError != null) throw signError!;
    final a = _find(ask);
    final pre = a.state == TeamAskState.pendingOwnerPre;
    if (a.state != TeamAskState.pendingOwner && !pre) throw const TeamException(TeamFailure.invalid, 'ask is not waiting for the owner');
    // Owner pre-approval (ask_outbound = owner_first): approved, the ask
    // goes to its reviewers; rejected, it closes.
    final next = approve ? (pre ? TeamAskState.pendingReviewer : TeamAskState.confirmed) : TeamAskState.rejected;
    _asks = [
      for (final x in _asks)
        x.ask != a.ask ? x : _with(x, state: next, confirm: pre ? null : TeamAskConfirm(owner: me, confirmed: approve, text: instruction)),
    ];
    _emit(hostId, 'ask', ask: a.ask);
  }

  @override
  Future<String> forward(String hostId, TeamAsk ask, String to) async {
    calls.add(FakeCall('forward', hostId, arg: '${ask.ask}:$to'));
    await _check();
    final a = _find(ask);
    final id = 'a${++_seq}';
    _asks = [
      for (final x in _asks) x.ask != a.ask ? x : _with(x, state: TeamAskState.cancelled),
      TeamAsk(
        team: a.team,
        ask: id,
        fromUser: a.fromUser,
        fromSession: a.fromSession,
        to: to,
        reviewers: [to.startsWith('@') ? to.substring(1) : 'beto'],
        question: a.question,
        options: a.options,
        task: a.task,
        created: _ts(Duration.zero),
        expires: _future(const Duration(hours: 24)),
        state: TeamAskState.pendingReviewer,
        qhash: 'fake$id',
      ),
    ];
    _emit(hostId, 'ask', ask: id);
    return id;
  }

  /// Memberships set through [join] (key: host/session).
  TeamJoin? joinOf(String hostId, String session) => _joins['$hostId/$session'];

  @override
  Future<TeamJoin> join(String hostId, TeamJoin join) async {
    calls.add(FakeCall('join', hostId, arg: '${join.session}:${join.channels.join(',')}:${join.caps.join(',')}:${join.delivery}:${join.outbound}'));
    await _check();
    _joins['$hostId/${join.session}'] = join;
    return join;
  }

  @override
  Future<void> leave(String hostId, {required String session, required String team, List<String>? channels}) async {
    calls.add(FakeCall('leave', hostId, arg: '$session:${channels?.join(',') ?? '*'}'));
    await _check();
    final key = '$hostId/$session';
    final j = _joins[key];
    if (j == null) return;
    if (channels == null) {
      _joins.remove(key);
    } else {
      final left = [for (final c in j.channels) if (!channels.contains(c)) c];
      if (left.isEmpty) {
        _joins.remove(key);
      } else {
        _joins[key] = TeamJoin(session: j.session, team: j.team, channels: left, caps: j.caps, delivery: j.delivery, outbound: j.outbound);
      }
    }
  }

  @override
  Future<TeamBoard> board(String hostId, String team) async {
    await _check();
    return TeamBoard(
      team: team,
      digest: 'd${_asks.length}${_leases.length}',
      members: [
        TeamBoardMember(
          user: me,
          display: 'José',
          sessions: [
            TeamBoardSession(
              name: 'claude@agentd',
              status: AgentStatus.working,
              turn: 14,
              tasks: [
                AgentTask(id: 't1', title: 'Esquema SQLite del hub', status: TaskStatus.done),
                AgentTask(id: 't2', title: 'Handlers de asks', status: TaskStatus.inProgress),
                AgentTask(id: 't3', title: 'Índice users(email)', status: TaskStatus.blocked, note: 'waiting for @ana'),
              ],
            ),
          ],
        ),
        TeamBoardMember(
          user: 'ana',
          display: 'Ana',
          sessions: [
            TeamBoardSession(
              name: 'claude@api',
              status: AgentStatus.waiting,
              attention: true,
              turn: 31,
              tasks: [AgentTask(id: 't1', title: 'Pool de pgbouncer', status: TaskStatus.blocked, note: 'waiting for @jose'), AgentTask(id: 't2', title: 'Tests de carga', status: TaskStatus.pending)],
            ),
          ],
        ),
        const TeamBoardMember(user: 'beto', display: 'Beto', sessions: [TeamBoardSession(name: 'codex@web', status: AgentStatus.idle, turn: 3)]),
      ],
      asks: [
        for (final a in _asks)
          TeamBoardAsk(ask: a.ask, from: a.from, to: a.to, state: a.state, age: _now.difference(a.createdAt ?? _now)),
      ],
      leases: _leases,
    );
  }

  @override
  Future<List<TeamOutboxItem>> outbox(String hostId, {String? team}) async {
    await _check();
    return List.of(_outbox);
  }

  @override
  Future<void> reviewOutbox(String hostId, int id, {required bool approve}) async {
    calls.add(FakeCall('reviewOutbox', hostId, arg: '$id:${approve ? 'approve' : 'drop'}'));
    await _check();
    if (!_outbox.any((x) => x.id == id)) throw const TeamException(TeamFailure.notFound, 'no such item');
    _outbox.removeWhere((x) => x.id == id);
    _emit(hostId, 'outbox');
  }

  @override
  Future<List<TeamLease>> leases(String hostId, String team) async {
    await _check();
    return List.of(_leases);
  }

  @override
  Future<void> forceRelease(String hostId, String team, TeamLease lease) async {
    calls.add(FakeCall('forceRelease', hostId, arg: '${lease.resource}:${lease.lease}'));
    await _check();
    if (signError != null) throw signError!;
    if (!_leases.any((l) => l.lease == lease.lease)) throw const TeamException(TeamFailure.notFound, 'no such lease');
    _leases = [for (final l in _leases) if (l.lease != lease.lease) l];
    _emit(hostId, 'lease');
  }

  /// Paused through [setPaused].
  bool paused = false;

  @override
  Future<TeamStatus> setPaused(String hostId, String team, {required bool paused}) async {
    calls.add(FakeCall('setPaused', hostId, arg: paused));
    await _check();
    this.paused = paused;
    _emit(hostId, 'status');
    return TeamStatus(team: team, user: me, role: admin ? TeamRole.admin : TeamRole.member, state: paused ? TeamLinkState.paused : TeamLinkState.online, rosterVersion: _roster.version, members: _roster.members.length);
  }

  @override
  Future<int> createGenesis(String hostId, String team, {String name = '', String display = '', required String deviceName}) async {
    calls.add(FakeCall('createGenesis', hostId, arg: '$team:$name:$display:$deviceName'));
    await _check();
    if (signError != null) throw signError!;
    needsGenesis = false;
    _emit(hostId, 'roster');
    return 1;
  }

  /// The team waits for its genesis roster (status pending, version 0).
  bool needsGenesis = false;
}
