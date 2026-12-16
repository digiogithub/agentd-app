// Team channels on in-memory sample data: one team "acme" on every sample
// host, with asks to review and to confirm, pending members, a board, an
// outbox and leases. Records every call; no signing (the real repository
// signs with the device key, see `data/team_repository.dart`).

import 'dart:async';

import '../../core/contracts.dart';
import '../../relay/team_invite.dart';
import '../../relay/wire.dart' show InviteFormatError;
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
  late List<TeamGroup> _groups;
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
      devices: [
        PendingTeamDevice(user: 'beto', kid: 'kbeto00000000002', pub: 'fake', name: 'iPad de Beto', hw: true, level: 'se', requestedAt: _now.subtract(const Duration(minutes: 8))),
        PendingTeamDevice(user: me, kid: 'kjosedesktop0001', pub: 'fake', name: 'Desktop de José', level: 'software', requestedAt: _now.subtract(const Duration(minutes: 2))),
      ],
    );
    _outbox = [
      TeamOutboxItem(id: 41, session: 'claude@agentd', to: 'team:acme/#backend', subject: 'migración', body: 'He terminado la migración de la tabla orders; ¿alguien tiene una sesión abierta contra staging-db?', createdAt: _now.subtract(const Duration(minutes: 3))),
    ];
    _groups = [
      const TeamGroup(name: 'backend', display: 'Backend', fromRoster: true, pinned: ['ana', me], owners: ['ana'], members: ['ana', me], channels: ['backend', 'backend-ci']),
      TeamGroup(
        name: 'ops',
        display: 'Operaciones',
        join: TeamGroupJoinMode.approval,
        owners: const [me],
        members: const [me],
        pending: [TeamGroupRequest(user: 'beto', request: 'f69b056116b3e7eb477ade023571aaa28fb7c81f07fb11de82d8e943a0103d01', at: _ts(const Duration(minutes: 7)), lseq: 3)],
        channels: const ['ops'],
      ),
      const TeamGroup(name: 'sec', display: 'Seguridad', join: TeamGroupJoinMode.closed, fromRoster: true, pinned: ['ana'], members: ['ana'], channels: ['sec']),
      const TeamGroup(name: 'web', display: 'Web', owners: ['beto'], members: ['beto'], channels: ['web']),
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
        requestedBy: const TeamLeaseHolder(user: me, session: 'claude@agentd'),
        answer: TeamLeaseAnswer.eta,
        eta: _now.add(const Duration(minutes: 20)),
      ),
      TeamLease(
        resource: 'ci-runner',
        lease: 'l12',
        holder: const TeamLeaseHolder(user: me, session: 'claude@agentd'),
        mode: 'exclusive',
        token: 7,
        purpose: 'suite completa',
        expires: _now.add(const Duration(minutes: 40)),
        queue: const [TeamLeaseHolder(user: 'beto', session: 'codex@web')],
        requestedBy: const TeamLeaseHolder(user: 'beto', session: 'codex@web'),
        requestedAt: _now.subtract(const Duration(minutes: 12)),
        escalation: 'unanswered',
        escalatedAt: _now.subtract(const Duration(minutes: 2)),
      ),
    ];
  }

  Future<void> _check() async {
    await Future<void>.value(); // async, without a timer (tests end with none pending)
    if (error != null) throw error!;
    if (!linked) throw const TeamException(TeamFailure.notFound, 'no team');
  }

  /// A `team.lease` event as the daemon publishes it (tests).
  void emitLease(String hostId, {required String lease, required String state, String reason = '', String resource = ''}) =>
      _events.add(TeamEvent(hostId: hostId, kind: 'lease', team: team, lease: lease, resource: resource, state: state, reason: reason));

  void _emit(String hostId, String kind, {String? ask}) => _events.add(TeamEvent(hostId: hostId, kind: kind, team: team, ask: ask));

  @override
  Future<List<TeamStatus>> status(String hostId) async {
    await Future<void>.value(); // async, without a timer (tests end with none pending)
    if (error != null) throw error!;
    final more = [
      for (final t in extra[hostId] ?? const <TeamStatus>[])
        if (!_gone.contains((hostId, t.team))) t,
    ];
    if (!linked || _gone.contains((hostId, team))) return more;
    if (needsGenesis) return [const TeamStatus(team: team, user: me, state: TeamLinkState.pending, hostKey: 'HOSTKEY', hostLabel: 'portatil'), ...more];
    return [
      TeamStatus(relayUrl: 'https://relay.example', hubRoute: 'abcdefghijklmnopqrstuvwx27', team: team, user: me, role: admin ? TeamRole.admin : TeamRole.member, state: TeamLinkState.online, rosterVersion: _roster.version, members: _roster.members.length, since: _now.subtract(const Duration(hours: 2))),
      ...more,
    ];
  }

  /// More teams of a host (by host id), listed after the sample one.
  final Map<String, List<TeamStatus>> extra = {};
  final Set<(String, String)> _gone = {};

  /// The daemons offer `team_unlink`.
  bool unlinkSupported = true;

  /// [joinLink] fails with it.
  Object? joinError;

  /// The host is the only one of an admin: [unlink] needs force.
  bool onlyAdminHost = false;

  /// The host left [team] from somewhere else (tests).
  void emitUnlinked(String hostId, String team) {
    _gone.add((hostId, team));
    _events.add(TeamEvent(hostId: hostId, kind: 'status', team: team, state: 'unlinked'));
  }

  @override
  TeamInvite parseInvite(String text) {
    try {
      return parseTeamInvite(text);
    } on InviteFormatError catch (e) {
      throw TeamException(TeamFailure.invalid, e.message);
    }
  }

  @override
  Future<String> joinLink(String hostId, TeamInvite invite, {String user = '', String display = ''}) async {
    calls.add(FakeCall('joinLink', hostId, arg: '${invite.team}:$user:$display'));
    await Future<void>.value();
    if (joinError != null) throw joinError!;
    final u = user.isEmpty ? me : user;
    _gone.remove((hostId, invite.team));
    extra[hostId] = [
      ...?extra[hostId],
      TeamStatus(team: invite.team, user: u, state: TeamLinkState.pending, relayUrl: invite.relayUrl, hubRoute: invite.hubRoute),
    ];
    _events.add(TeamEvent(hostId: hostId, kind: 'status', team: invite.team, state: 'pending'));
    return u;
  }

  @override
  Future<bool> canUnlink(String hostId) async => unlinkSupported;

  @override
  Future<TeamUnlinkResult> unlink(String hostId, String team, {bool force = false}) async {
    calls.add(FakeCall('unlink', hostId, arg: '$team:$force'));
    await Future<void>.value();
    if (error != null) throw error!;
    if (onlyAdminHost && !force) throw TeamException(TeamFailure.conflict, 'team_unlink: this host is the only admin host of team $team');
    emitUnlinked(hostId, team);
    return TeamUnlinkResult(team: team, sessions: const ['claude@webapp'], droppedMessages: 2, cancelledAsks: 1, inRoster: true);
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
  Future<int> admit(String hostId, String team, {List<TeamAdmission> members = const [], List<PendingTeamDevice> devices = const [], Set<String> adminDevices = const {}}) async {
    calls.add(FakeCall('admit', hostId, arg: [for (final m in members) '${m.member.user}:${m.role.name}', for (final d in devices) adminDevices.contains(d.kid) ? '${d.kid}:admin' : d.kid]));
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
            devices: [...m.devices, for (final d in devices) if (d.user == m.user) TeamDevice(kid: d.kid, name: d.name, hw: d.hw, level: d.level, admin: adminDevices.contains(d.kid))],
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
  Future<int> setDeviceAdmin(String hostId, String team, {required String user, required String kid, required bool admin}) async {
    calls.add(FakeCall('setDeviceAdmin', hostId, arg: '$user/$kid:$admin'));
    await _check();
    if (signError != null) throw signError!;
    if (!this.admin) throw const TeamException(TeamFailure.forbidden, 'admin only');
    final m = _roster.member(user);
    if (m == null || !m.devices.any((d) => d.kid == kid)) throw const TeamException(TeamFailure.invalid, 'device not in the roster');
    if (admin && m.role != TeamRole.admin) throw const TeamException(TeamFailure.invalid, 'not an admin member');
    final left = _roster.members.where((x) => x.role == TeamRole.admin).expand((x) => x.devices).where((d) => d.admin && !(d.kid == kid && !admin));
    if (left.isEmpty) throw const TeamException(TeamFailure.invalid, 'the team would have no admin device left');
    _roster = TeamRoster(
      team: _roster.team,
      version: _roster.version + 1,
      name: _roster.name,
      members: [
        for (final x in _roster.members)
          TeamMember(
            user: x.user,
            display: x.display,
            role: x.role,
            areas: x.areas,
            hosts: x.hosts,
            devices: [for (final d in x.devices) d.kid == kid && x.user == user ? TeamDevice(kid: d.kid, name: d.name, hw: d.hw, level: d.level, admin: admin, isThisDevice: d.isThisDevice) : d],
          ),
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
    calls.add(FakeCall('join', hostId, arg: '${join.session}:${join.channels.join(',')}:${join.caps.join(',')}:${join.delivery}:${join.outbound}${join.group.isEmpty ? '' : ':${join.group}'}'));
    await _check();
    if (join.group.isNotEmpty) {
      final g = _groups.where((g) => g.name == join.group).firstOrNull;
      if (g == null) throw const TeamException(TeamFailure.notFound, 'no such group');
      if (!g.members.contains(me)) throw const TeamException(TeamFailure.forbidden, 'not a member of that group');
    }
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
        _joins[key] = TeamJoin(session: j.session, team: j.team, group: j.group, channels: left, caps: j.caps, delivery: j.delivery, outbound: j.outbound);
      }
    }
  }

  @override
  Future<TeamBoard> board(String hostId, String team, {TeamBoardScope scope = TeamBoardScope.groups, String group = ''}) async {
    calls.add(FakeCall('board', hostId, arg: '${scope.name}:$group'));
    await _check();
    if (scope == TeamBoardScope.team && !admin) throw const TeamException(TeamFailure.forbidden, 'admins only');
    final mine = [for (final g in _groups) if (g.members.contains(me)) g.name];
    if (group.isNotEmpty && !mine.contains(group) && !admin) throw const TeamException(TeamFailure.forbidden, 'not in that group');
    bool visible(TeamBoardSession s) => switch ((scope, group)) {
      (TeamBoardScope.team, _) => true,
      (_, final g) when g.isNotEmpty => s.group == g,
      _ => s.group.isEmpty || mine.contains(s.group),
    };
    final members = [
      for (final m in _boardMembers())
        if (m.user == me && group.isEmpty) m else TeamBoardMember(user: m.user, display: m.display, sessions: [for (final s in m.sessions) if (visible(s)) s]),
    ].where((m) => m.sessions.isNotEmpty).toList();
    return TeamBoard(
      team: team,
      scope: scope,
      group: group,
      groups: mine,
      digest: 'd${_asks.length}${_leases.length}',
      members: members,
      asks: [
        for (final a in _asks)
          TeamBoardAsk(ask: a.ask, from: a.from, to: a.to, state: a.state, age: _now.difference(a.createdAt ?? _now)),
      ],
      leases: _leases,
    );
  }

  List<TeamBoardMember> _boardMembers() => [
        TeamBoardMember(
          user: me,
          display: 'José',
          sessions: [
            TeamBoardSession(
              name: 'claude@agentd',
              group: 'backend',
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
              group: 'backend',
              status: AgentStatus.waiting,
              attention: true,
              turn: 31,
              tasks: [AgentTask(id: 't1', title: 'Pool de pgbouncer', status: TaskStatus.blocked, note: 'waiting for @jose'), AgentTask(id: 't2', title: 'Tests de carga', status: TaskStatus.pending)],
            ),
          ],
        ),
        const TeamBoardMember(
          user: 'beto',
          display: 'Beto',
          sessions: [TeamBoardSession(name: 'codex@web', group: 'web', status: AgentStatus.idle, turn: 3), TeamBoardSession(name: 'claude@docs', status: AgentStatus.idle, turn: 1)],
        ),
      ];

  @override
  Future<TeamGroups> groups(String hostId, String team) async {
    await _check();
    return TeamGroups(
      team: team,
      user: me,
      rosterVersion: _roster.version,
      canCreate: true,
      groups: List.of(_groups),
      mine: [for (final g in _groups) if (g.members.contains(me)) g.name],
      requested: [for (final g in _groups) if (g.pending.any((p) => p.user == me)) g.name],
    );
  }

  TeamGroup _group(String name) => _groups.where((g) => g.name == name).firstOrNull ?? (throw const TeamException(TeamFailure.notFound, 'no such group'));

  void _put(TeamGroup g) => _groups = [for (final x in _groups) if (x.name != g.name) x, g]..sort((a, b) => a.name.compareTo(b.name));

  TeamGroup _copy(TeamGroup g, {List<String>? owners, List<String>? members, List<TeamGroupRequest>? pending}) => TeamGroup(
    name: g.name,
    display: g.display,
    join: g.join,
    fromRoster: g.fromRoster,
    pinned: g.pinned,
    owners: owners ?? g.owners,
    members: members ?? g.members,
    pending: pending ?? g.pending,
    channels: g.channels,
  );

  Future<void> _signed(String op, String hostId, String arg) async {
    calls.add(FakeCall(op, hostId, arg: arg));
    await _check();
    if (signError != null) throw signError!;
  }

  @override
  Future<TeamGroupResult> createGroup(String hostId, String team, String name, {String display = '', TeamGroupJoinMode join = TeamGroupJoinMode.open}) async {
    await _signed('createGroup', hostId, '$name:$display:${join.name}');
    if (_groups.any((g) => g.name == name) || _roster.channels.any((c) => c.name == name)) throw const TeamException(TeamFailure.conflict, 'name taken');
    _put(TeamGroup(name: name, display: display, join: join, owners: const [me], members: const [me], channels: [name]));
    _emit(hostId, 'group');
    return TeamGroupResult.created;
  }

  @override
  Future<TeamGroupResult> joinGroup(String hostId, String team, String group) async {
    await _signed('joinGroup', hostId, group);
    final g = _group(group);
    if (g.members.contains(me) || g.pending.any((p) => p.user == me)) throw const TeamException(TeamFailure.conflict, 'already a member');
    if (g.join == TeamGroupJoinMode.closed) throw const TeamException(TeamFailure.forbidden, 'closed group');
    if (g.join == TeamGroupJoinMode.approval) {
      _put(_copy(g, pending: [...g.pending, TeamGroupRequest(user: me, request: 'fake${++_seq}', at: _ts(Duration.zero))]));
      _emit(hostId, 'group');
      return TeamGroupResult.pending;
    }
    _put(_copy(g, members: [...g.members, me]));
    _emit(hostId, 'group');
    return TeamGroupResult.member;
  }

  @override
  Future<TeamGroupResult> leaveGroup(String hostId, String team, String group) async {
    await _signed('leaveGroup', hostId, group);
    final g = _group(group);
    if (g.pending.any((p) => p.user == me)) {
      _put(_copy(g, pending: [for (final p in g.pending) if (p.user != me) p]));
      _emit(hostId, 'group');
      return TeamGroupResult.withdrawn;
    }
    if (!g.members.contains(me)) throw const TeamException(TeamFailure.conflict, 'not a member');
    if (g.pinned.contains(me)) throw const TeamException(TeamFailure.conflict, 'pinned by the roster');
    final members = [for (final m in g.members) if (m != me) m];
    _emit(hostId, 'group');
    if (members.isEmpty) {
      _groups = [for (final x in _groups) if (x.name != group) x];
      return TeamGroupResult.dissolved;
    }
    _put(_copy(g, members: members, owners: [for (final o in g.owners) if (o != me) o]));
    return TeamGroupResult.left;
  }

  @override
  Future<TeamGroupResult> decideGroupRequest(String hostId, String team, String group, TeamGroupRequest request, {required bool approve}) async {
    await _signed('decideGroupRequest', hostId, '$group:${request.user}:${approve ? 'approve' : 'deny'}');
    final g = _group(group);
    if (!admin && !g.owners.contains(me)) throw const TeamException(TeamFailure.forbidden, 'not an owner');
    if (!g.pending.any((p) => p.request == request.request)) throw const TeamException(TeamFailure.conflict, 'no open request');
    final pending = [for (final p in g.pending) if (p.request != request.request) p];
    _put(_copy(g, pending: pending, members: approve ? [...g.members, request.user] : null));
    _emit(hostId, 'group');
    return approve ? TeamGroupResult.approved : TeamGroupResult.denied;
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

  @override
  Future<void> respondLease(String hostId, String team, TeamLease lease, TeamLeaseAnswer answer, {int? etaMinutes}) async {
    calls.add(FakeCall('respondLease', hostId, arg: '${lease.lease}:${answer.name}${etaMinutes == null ? '' : ':$etaMinutes'}'));
    await _check();
    if (!_leases.any((l) => l.lease == lease.lease)) throw const TeamException(TeamFailure.notFound, 'no such lease');
    _leases = [
      for (final l in _leases)
        if (l.lease != lease.lease)
          l
        else if (answer == TeamLeaseAnswer.release)
          ...[]
        else
          TeamLease(
            resource: l.resource,
            lease: l.lease,
            holder: l.holder,
            mode: l.mode,
            token: l.token,
            purpose: l.purpose,
            expires: l.expires,
            queue: l.queue,
            requestedBy: l.requestedBy,
            answer: answer,
            eta: answer == TeamLeaseAnswer.eta ? _now.add(Duration(minutes: etaMinutes ?? 0)) : null,
            requestedAt: l.requestedAt,
          ),
    ];
    _emit(hostId, 'lease');
  }

  /// Remembered projects (null: a daemon without project memory).
  List<TeamProject>? projectList = [
    const TeamProject(dir: '/home/jose/src/api', team: team, group: 'backend', channels: ['backend'], caps: ['post', 'board', 'direct'], remember: true, lastSession: 'claude@api'),
    const TeamProject(dir: '/home/jose/src/web', team: team, channels: ['releases'], caps: ['post', 'board'], lastSession: 'codex@web'),
  ];

  /// The team's agents (null: a daemon without the directory).
  List<TeamAgent>? agentList = const [
    TeamAgent(user: 'ana', display: 'Ana', session: 'claude@db', address: 'team:acme/ana/claude@db', channels: ['backend'], caps: ['post', 'board', 'direct'], group: 'backend', status: AgentStatus.working),
    TeamAgent(user: 'beto', display: 'Beto', session: 'codex@ui', address: 'team:acme/beto/codex@ui', channels: ['releases'], caps: ['post'], status: AgentStatus.idle),
    TeamAgent(user: me, display: 'José', session: 'claude@api', address: 'team:acme/jose/claude@api', channels: ['backend'], caps: ['post', 'board', 'direct'], group: 'backend', status: AgentStatus.waiting, attention: true),
  ];

  @override
  Future<List<TeamProject>?> projects(String hostId, {String? team}) async {
    calls.add(FakeCall('projects', hostId, arg: team));
    await _check();
    final l = projectList;
    return l == null ? null : [for (final p in l) if (team == null || p.team == team) p];
  }

  @override
  Future<void> setProjectRemember(String hostId, String dir, {required bool remember}) async {
    calls.add(FakeCall('setProjectRemember', hostId, arg: '$dir:$remember'));
    await _check();
    final l = projectList ?? const <TeamProject>[];
    if (!l.any((p) => p.dir == dir)) throw const TeamException(TeamFailure.notFound, 'no such project');
    projectList = [
      for (final p in l)
        p.dir != dir ? p : TeamProject(dir: p.dir, team: p.team, group: p.group, channels: p.channels, caps: p.caps, remember: remember, lastSession: p.lastSession, updatedAt: DateTime.now()),
    ];
  }

  @override
  Future<void> forgetProject(String hostId, String dir) async {
    calls.add(FakeCall('forgetProject', hostId, arg: dir));
    await _check();
    projectList = [for (final p in projectList ?? const <TeamProject>[]) if (p.dir != dir) p];
  }

  @override
  Future<List<TeamAgent>?> agents(String hostId, String team) async {
    calls.add(FakeCall('agents', hostId, arg: team));
    await _check();
    return agentList;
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
