// TeamRepository over agentd: the team_* ops of each host's daemon (design
// team-channels.md §16.1). Approvals, roster updates and force releases are
// signed here with this app's device key (lib/src/team); the daemon and the
// hub only carry the signatures. Before signing, what the user saw is checked
// against what gets signed (the ask's qhash, the reviewer's signature).
// Never logs texts, signatures or keys.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../agentd/agentd.dart';
import '../core/contracts.dart';
import '../relay/team_invite.dart';
import '../relay/wire.dart' show InviteFormatError;
import '../team/team.dart' as tm;
import 'agentd_clients.dart';

class AgentdTeamRepository implements TeamRepository {
  AgentdTeamRepository({required this._clients, required this._key, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final AgentdClients _clients;
  final tm.DeviceKeyPort _key;
  final DateTime Function() _now;

  Future<T> _run<T>(String hostId, Future<T> Function(AgentdClient c) op) async {
    final c = await _clients.forHost(hostId);
    if (c == null) throw const TeamException(TeamFailure.unavailable, 'no reachable agentd');
    try {
      return await op(c);
    } on TeamException {
      rethrow;
    } on AgentdError catch (e) {
      throw TeamException(switch (e.code) {
        AgentdErrorCode.forbidden => TeamFailure.forbidden,
        AgentdErrorCode.notFound => TeamFailure.notFound,
        AgentdErrorCode.invalid => TeamFailure.invalid,
        AgentdErrorCode.exists || AgentdErrorCode.conflict => TeamFailure.conflict,
        AgentdErrorCode.busy => TeamFailure.busy,
        _ => TeamFailure.unavailable,
      }, e.message);
    } on tm.DeviceKeyException catch (e) {
      throw TeamException(TeamFailure.deviceKey, e.code);
    } on tm.TeamException catch (e) {
      // Format, signature or roster errors of what we were about to sign or
      // of what the daemon gave us: nothing was signed or sent.
      throw TeamException(TeamFailure.verification, e.toString());
    } catch (e) {
      throw TeamException(TeamFailure.unavailable, '${e.runtimeType}');
    }
  }

  @override
  Future<List<TeamStatus>> status(String hostId) async {
    try {
      final list = await _run(hostId, (c) => c.teamStatus());
      return [for (final t in list) t.toContract()];
    } on TeamException catch (e) {
      // A daemon without team channels: no team, not an error.
      if (e.failure == TeamFailure.invalid) return const [];
      rethrow;
    }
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
    try {
      return await _run(hostId, (c) => c.teamJoinLink(invite.link, user: user.isEmpty ? null : user, display: display.isEmpty ? null : display));
    } on TeamException catch (e) {
      // The daemon's text may quote the link, which holds the one-time code.
      throw TeamException(e.failure);
    }
  }

  @override
  Future<bool> canUnlink(String hostId) => _run(hostId, (c) async => (await c.info()).has(teamUnlinkFeature));

  @override
  Future<TeamUnlinkResult> unlink(String hostId, String team, {bool force = false}) => _run(hostId, (c) => c.teamUnlink(team, force: force));

  @override
  Stream<TeamEvent> events(String hostId) async* {
    final c = await _clients.forHost(hostId);
    if (c == null) return;
    yield* _teamEvents(c, hostId);
  }

  /// The `team.*` events of [c]. A daemon refuses a whole subscription that
  /// names a kind it does not know (`unknown kind "team.group"`: agentd 0.15
  /// and 0.16 have no groups, and 0.17.0/0.17.1 forgot to accept it), so a
  /// refused kind is dropped and the subscription opened again with the rest.
  /// Other errors are ignored (the subscription reconnects by itself).
  static Stream<TeamEvent> _teamEvents(AgentdClient c, String hostId) {
    final kinds = [...teamEventKinds];
    StreamSubscription<AgentdEvent>? sub;
    late final StreamController<TeamEvent> out;
    void open() {
      sub = c
          .subscribe(kinds: kinds)
          .events
          .listen(
            (e) {
              if (e.kind.startsWith('team.')) out.add(_teamEvent(hostId, e));
            },
            onError: (Object err) {
              final k = err is AgentdError && err.code == AgentdErrorCode.invalid ? unknownEventKind(err.message) : null;
              if (k == null || !kinds.remove(k)) return;
              sub?.cancel();
              if (kinds.isEmpty) {
                out.close();
              } else {
                open();
              }
            },
          );
    }

    out = StreamController<TeamEvent>(onListen: open, onCancel: () => sub?.cancel());
    return out.stream;
  }

  static TeamEvent _teamEvent(String hostId, AgentdEvent e) {
    final d = e.data;
    final team = d is Map && d['team'] is String ? d['team'] as String : '';
    final ask = d is Map && d['ask'] is String ? d['ask'] as String : null;
    String s(String k) => d is Map && d[k] is String ? d[k] as String : '';
    return TeamEvent(hostId: hostId, kind: e.kind.substring(5), team: team, ask: ask, lease: s('lease'), resource: s('resource'), state: s('state'), reason: s('reason'));
  }

  @override
  Future<DeviceKeyStatus> deviceKey() async {
    try {
      final k = await _key.ensure();
      return DeviceKeyStatus(kid: k.kid, hw: k.hw, level: k.level);
    } on tm.DeviceKeyException catch (e) {
      throw TeamException(TeamFailure.deviceKey, e.code);
    }
  }

  /// The team's roster head, checked: body bytes match the statement and the
  /// statement is signed by an admin device of that body. (The app sees only
  /// the head; the daemon verified the chain from the genesis.)
  Future<tm.VerifiedRoster> _verifiedRoster(AgentdClient c, String team) async {
    final m = await c.teamMembers(team);
    final signed = tm.SignedStatement<tm.RosterStatement>.fromJson(m.statement.toJson(), tm.RosterStatement.fromJson);
    final r = tm.checkRosterBody(signed, tm.b64urlDecode(m.body));
    signed.verify((kid) {
      for (final mem in r.body.members) {
        for (final d in mem.devices) {
          if (d.kid == kid && d.admin && mem.role == 'admin') return tm.b64urlDecode(d.pub);
        }
      }
      throw tm.TeamUnknownKidException(kid);
    });
    return r;
  }

  /// SPKI of [kid] when it is a device of [user] in [roster].
  Uint8List _devicePub(tm.RosterBody roster, String user, String kid) {
    for (final m in roster.members) {
      if (m.user != user) continue;
      for (final d in m.devices) {
        if (d.kid == kid) return tm.b64urlDecode(d.pub);
      }
    }
    throw tm.TeamUnknownKidException(kid);
  }

  @override
  Future<TeamRoster> roster(String hostId, String team) async {
    final own = (await _key.current())?.kid;
    final r = await _run(hostId, (c) => _verifiedRoster(c, team));
    final b = r.body;
    return TeamRoster(
      team: b.team,
      version: b.version,
      name: b.name,
      members: [
        for (final m in b.members)
          TeamMember(
            user: m.user,
            display: m.display,
            role: teamRole(m.role),
            areas: m.areas,
            hosts: [for (final h in m.hosts) h.label.isEmpty ? h.key : h.label],
            expires: m.expires.isEmpty ? null : DateTime.tryParse(m.expires),
            devices: [for (final d in m.devices) TeamDevice(kid: d.kid, name: d.name, hw: d.hw, level: d.level.isEmpty ? (d.hw ? 'tee' : 'software') : d.level, admin: d.admin, isThisDevice: d.kid == own)],
          ),
      ],
      channels: [for (final ch in b.channels) TeamChannel(name: ch.name, members: ch.members, post: ch.post, frozen: ch.frozen)],
      resources: [for (final x in b.resources) TeamResource(id: x.id, kind: x.kind, mode: x.mode, maxLease: x.maxLease, stewards: x.stewards)],
      askOutbound: b.policy.askOutbound.isEmpty ? 'direct' : b.policy.askOutbound,
      approvalsRequireHw: b.policy.approvalsRequireHw,
    );
  }

  @override
  Future<bool> registerDevice(String hostId, String team, {required String name}) async {
    final k = await _ensureKey();
    final (_, state) = await _run(hostId, (c) => c.teamDeviceAdd(team, pub: k.pub, name: name, hw: k.hw, level: k.level));
    return state == 'active';
  }

  Future<tm.DeviceKeyInfo> _ensureKey() async {
    try {
      return await _key.ensure();
    } on tm.DeviceKeyException catch (e) {
      throw TeamException(TeamFailure.deviceKey, e.code);
    }
  }

  @override
  Future<int> createGenesis(String hostId, String team, {String name = '', String display = '', required String deviceName}) async {
    final k = await _ensureKey();
    return _run(hostId, (c) async {
      final s = (await c.teamStatus(team: team)).where((t) => t.team == team).firstOrNull;
      if (s == null) throw const TeamException(TeamFailure.notFound, 'not linked to that team');
      if (s.rosterVersion != 0) throw const TeamException(TeamFailure.invalid, 'the team already has a roster');
      if (s.hostKey.isEmpty) throw const TeamException(TeamFailure.unavailable, 'this agentd does not report its team host key (too old)');
      final body = <String, Object?>{
        'team': team,
        'version': 1,
        'name': name.isEmpty ? team : name,
        'members': [
          {
            'user': s.user,
            'display': display.isEmpty ? s.user : display,
            'role': 'admin',
            'hosts': [
              {'key': s.hostKey, 'label': s.hostLabel},
            ],
            'devices': [
              {'kid': k.kid, 'pub': k.pub, 'name': deviceName, 'hw': k.hw, 'level': k.level, 'admin': true},
            ],
            'areas': <String>[],
          },
        ],
        'channels': [
          {
            'name': 'general',
            'members': ['*'],
            'post': ['*'],
          },
        ],
      };
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(body)));
      tm.RosterBody.parse(bytes);
      final st = tm.RosterStatement(team: team, version: 1, prev: tm.genesisPrev, body: tm.sha256Hex(bytes), issuedAt: _nowTeam());
      final signed = await tm.signStatement(_key, st);
      // Check it the way every daemon will (genesis signed by an admin device
      // listed in itself) before it leaves the app.
      tm.verifyRosterGenesis(signed, bytes);
      return c.teamRosterPropose(team, statement: signed.toJson(), body: tm.b64urlEncode(bytes));
    });
  }

  @override
  Future<TeamPending> pending(String hostId, String team) async {
    final p = await _run(hostId, (c) => c.teamPending(team));
    return TeamPending(members: p.members, devices: p.devices);
  }

  /// This host's user in [team].
  Future<String> _user(AgentdClient c, String team) async {
    final list = await c.teamStatus(team: team);
    final s = list.where((t) => t.team == team).firstOrNull;
    if (s == null || s.user.isEmpty) throw const TeamException(TeamFailure.notFound, 'not linked to that team');
    return s.user;
  }

  String _nowTeam() => tm.formatTeamTime(_now());

  /// Signs and proposes roster N+1: [edit] changes the members of version N
  /// (a copy of its JSON) for the new version. Refused unless this app's key
  /// is an admin device of version N; the result is parsed with the daemon's
  /// rules before signing.
  Future<int> _proposeNext(String hostId, String team, void Function(List<Map<String, Object?>> members, int version) edit) async {
    final k = await _ensureKey();
    return _run(hostId, (c) async {
      final head = await _verifiedRoster(c, team);
      // Roster N+1 must be signed by an admin device of version N.
      final mine = head.body.members.expand((m) => [for (final d in m.devices) (m, d)]).where((x) => x.$2.kid == k.kid).firstOrNull;
      if (mine == null || !mine.$2.admin || mine.$1.role != 'admin') {
        throw const TeamException(TeamFailure.forbidden, 'this device is not an admin device of the team');
      }
      final body = jsonDecode(utf8.decode(head.raw)) as Map<String, Object?>;
      final version = head.version + 1;
      body['version'] = version;
      final list = [for (final m in (body['members'] as List? ?? const [])) Map<String, Object?>.of((m as Map).cast<String, Object?>())];
      edit(list, version);
      body['members'] = list;
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(body)));
      // Parse what we are about to sign with the same rules as the daemon.
      tm.RosterBody.parse(bytes);
      final st = tm.RosterStatement(team: team, version: version, prev: head.hash, body: tm.sha256Hex(bytes), issuedAt: _nowTeam());
      final signed = await tm.signStatement(_key, st);
      return c.teamRosterPropose(team, statement: signed.toJson(), body: tm.b64urlEncode(bytes));
    });
  }

  @override
  Future<int> admit(String hostId, String team, {List<TeamAdmission> members = const [], List<PendingTeamDevice> devices = const [], Set<String> adminDevices = const {}}) async {
    if (members.isEmpty && devices.isEmpty) throw const TeamException(TeamFailure.invalid, 'nothing to admit');
    return _proposeNext(hostId, team, (list, version) {
      for (final a in members) {
        if (list.any((m) => m['user'] == a.member.user)) throw TeamException(TeamFailure.invalid, 'user ${a.member.user} is already a member');
        list.add({
          'user': a.member.user,
          'display': a.member.display.isEmpty ? a.member.user : a.member.display,
          'role': a.role.name,
          'hosts': [
            {'key': a.member.hostKey, 'label': a.member.hostLabel},
          ],
          'devices': <Object?>[],
          'areas': a.areas,
          // The version that (re)added them: group statements they signed
          // before an earlier removal cannot be replayed (design §18.2).
          'since': version,
        });
      }
      for (final d in devices) {
        // The kid is derived from the key, never taken on trust.
        if (tm.kidFromSpki(tm.b64urlDecode(d.pub)) != d.kid) throw const TeamException(TeamFailure.verification, 'a pending device kid does not match its key');
        final m = list.where((m) => m['user'] == d.user).firstOrNull;
        if (m == null) throw TeamException(TeamFailure.invalid, 'device of unknown user ${d.user}');
        final ds = [...(m['devices'] as List? ?? const [])];
        if (ds.any((x) => x is Map && x['kid'] == d.kid)) continue;
        // Only an admin member's device may sign rosters.
        final admin = adminDevices.contains(d.kid);
        if (admin && m['role'] != 'admin') throw TeamException(TeamFailure.invalid, 'user ${d.user} is not an admin: their devices cannot sign the roster');
        ds.add({'kid': d.kid, 'pub': d.pub, 'name': d.name, 'hw': d.hw, 'level': d.level, 'admin': admin});
        m['devices'] = ds;
      }
    });
  }

  @override
  Future<int> setDeviceAdmin(String hostId, String team, {required String user, required String kid, required bool admin}) =>
      _proposeNext(hostId, team, (list, _) {
        final m = list.where((m) => m['user'] == user).firstOrNull;
        if (m == null) throw TeamException(TeamFailure.invalid, 'unknown user $user');
        if (admin && m['role'] != 'admin') throw TeamException(TeamFailure.invalid, 'user $user is not an admin: their devices cannot sign the roster');
        final ds = [for (final d in (m['devices'] as List? ?? const [])) Map<String, Object?>.of((d as Map).cast<String, Object?>())];
        final d = ds.where((d) => d['kid'] == kid).firstOrNull;
        if (d == null) throw TeamException(TeamFailure.invalid, 'device $kid of $user is not in the roster');
        if (d['admin'] == admin) throw TeamException(TeamFailure.invalid, admin ? 'the device already signs the roster' : 'the device does not sign the roster');
        d['admin'] = admin;
        m['devices'] = ds;
        // Someone must still be able to sign the next roster.
        final left = list.where((m) => m['role'] == 'admin').expand((m) => (m['devices'] as List? ?? const [])).where((d) => d is Map && d['admin'] == true);
        if (left.isEmpty) throw const TeamException(TeamFailure.invalid, 'the team would have no admin device left');
      });

  @override
  Future<List<TeamAsk>> asks(String hostId, String team, TeamAskRole role, {List<TeamAskState>? states}) async {
    final list = await _run(hostId, (c) => c.teamAsks(team, role: role.name, states: states == null ? null : [for (final s in states) teamAskStateWire(s)]));
    return [for (final a in list) a.toContract()];
  }

  /// The qhash of [ask] as shown to the user; refuses when the daemon's
  /// differs (what would be signed is not what was shown).
  String _checkedQhash(TeamAsk ask) {
    final q = tm.askQhash(team: ask.team, ask: ask.ask, from: ask.from, to: ask.to, question: ask.question, options: ask.options, task: ask.task, created: ask.created);
    if (q != ask.qhash) throw const TeamException(TeamFailure.verification, 'the ask does not match its hash');
    return q;
  }

  @override
  Future<void> answer(String hostId, TeamAsk ask, ReviewDecision decision, String text) async {
    await _ensureKey();
    await _run(hostId, (c) async {
      final qhash = _checkedQhash(ask);
      final user = await _user(c, ask.team);
      if (!ask.reviewers.contains(user)) throw const TeamException(TeamFailure.forbidden, 'not a reviewer of this ask');
      final at = _nowTeam();
      if (!tm.parseTeamTime(ask.expires).isAfter(tm.parseTeamTime(at))) throw const TeamException(TeamFailure.invalid, 'the ask expired');
      final st = tm.ReviewStatement(team: ask.team, ask: ask.ask, qhash: qhash, reviewer: user, decision: decision.name, text: tm.textHash(text), at: at, expires: ask.expires);
      final signed = await tm.signStatement(_key, st);
      await c.teamAskAnswer(ask.team, ask: ask.ask, review: signed.toJson(), text: text);
    });
  }

  @override
  Future<void> confirm(String hostId, TeamAsk ask, {required bool approve, String instruction = ''}) async {
    await _ensureKey();
    await _run(hostId, (c) async {
      final qhash = _checkedQhash(ask);
      if (ask.state == TeamAskState.pendingOwnerPre) {
        // owner_first: the owner approves the bare question before any
        // reviewer sees it (confirm with review "-").
        final user = await _user(c, ask.team);
        if (user != ask.fromUser) throw const TeamException(TeamFailure.forbidden, 'only the owner of the asking agent approves');
        final st = tm.ConfirmStatement(team: ask.team, ask: ask.ask, qhash: qhash, owner: user, review: '-', decision: approve ? 'confirm' : 'reject', text: tm.textHash(instruction), at: _nowTeam());
        final signed = await tm.signStatement(_key, st);
        await c.teamAskConfirm(ask.team, ask: ask.ask, confirm: signed.toJson(), text: instruction);
        return;
      }
      final r = ask.review;
      if (r == null) throw const TeamException(TeamFailure.invalid, 'the ask has no review to confirm');
      if (!ask.reviewers.contains(r.reviewer)) throw const TeamException(TeamFailure.verification, 'the review is not from a reviewer of the ask');
      if (tm.textHash(r.text) != r.textHash) throw const TeamException(TeamFailure.verification, 'the review text does not match its hash');
      final review = tm.ReviewStatement(team: ask.team, ask: ask.ask, qhash: qhash, reviewer: r.reviewer, decision: r.decision.name, text: r.textHash, at: r.at, expires: r.expires);
      final head = await _verifiedRoster(c, ask.team);
      tm.verifyStatement(review, kid: r.kid, sig: r.sig, resolve: (kid) => _devicePub(head.body, r.reviewer, kid));
      final user = await _user(c, ask.team);
      if (user != ask.fromUser) throw const TeamException(TeamFailure.forbidden, 'only the owner of the asking agent confirms');
      final st = tm.ConfirmStatement(
        team: ask.team,
        ask: ask.ask,
        qhash: qhash,
        owner: user,
        review: review.sha256Hex(),
        decision: approve ? 'confirm' : 'reject',
        text: tm.textHash(instruction),
        at: _nowTeam(),
      );
      final signed = await tm.signStatement(_key, st);
      await c.teamAskConfirm(ask.team, ask: ask.ask, confirm: signed.toJson(), text: instruction);
    });
  }

  @override
  Future<String> forward(String hostId, TeamAsk ask, String to) => _run(hostId, (c) => c.teamAskForward(ask.team, ask: ask.ask, to: to));

  /// The daemon merges channels on join: channels the session had and [join]
  /// drops are left first, so the result is exactly [join]'s channels.
  @override
  Future<TeamJoin> join(String hostId, TeamJoin join) async {
    final r = await _run(hostId, (c) async {
      AgentdTeamJoin? now;
      try {
        now = await c.teamSessionJoin(join.session);
      } on AgentdError {
        now = null;
      }
      // `group` only when a group is involved: daemons without groups reject
      // unknown fields. A new group replaces the old one (and its channels);
      // an omitted one keeps it, so "no group" leaves it first.
      final was = now?.group ?? '';
      if (was.isNotEmpty && join.group.isEmpty) await c.teamLeave(name: join.session, team: join.team, group: was);
      final group = join.group.isNotEmpty ? join.group : null;
      final res = await c.teamJoin(name: join.session, team: join.team, group: group, channels: join.channels, caps: join.caps, delivery: join.delivery, outbound: join.outbound);
      // team_join adds channels: drop the ones no longer wanted.
      final drop = [
        for (final ch in res.channels)
          if (!join.channels.contains(ch)) ch,
      ];
      if (drop.isEmpty) return res;
      await c.teamLeave(name: join.session, team: join.team, channels: drop);
      return AgentdTeamJoin(name: res.name, team: res.team, group: res.group, channels: [for (final ch in res.channels) if (!drop.contains(ch)) ch], caps: res.caps, delivery: res.delivery, outbound: res.outbound);
    });
    return r.toContract();
  }

  @override
  Future<void> leave(String hostId, {required String session, required String team, List<String>? channels}) =>
      _run(hostId, (c) => c.teamLeave(name: session, team: team, channels: channels));

  @override
  Future<TeamBoard> board(String hostId, String team, {TeamBoardScope scope = TeamBoardScope.groups, String group = ''}) async => teamBoardFromJson(
    team,
    await _run(hostId, (c) => c.teamBoard(team, scope: scope == TeamBoardScope.team ? 'team' : null, group: group.isEmpty ? null : group)),
  );

  @override
  Future<TeamGroups> groups(String hostId, String team) async => (await _run(hostId, (c) => c.teamGroups(team))).groups;

  /// Reads `team_groups`, builds the next statement of this host's user's
  /// chain with [build], signs it with the device key and sends it. A
  /// `conflict` because the chain moved (another statement of this user
  /// landed first) is retried once with a fresh read and a new signature;
  /// the old statement is never resent (design §18.10).
  Future<TeamGroupResult> _groupStatement(String hostId, String team, tm.GroupStatement Function(TeamGroups g, int seq, String prev, String at) build) async {
    await _ensureKey();
    return _run(hostId, (c) async {
      for (var attempt = 0; ; attempt++) {
        final r = await c.teamGroups(team);
        if (r.groups.user.isEmpty) throw const TeamException(TeamFailure.notFound, 'not linked to that team');
        final st = build(r.groups, r.nextSeq, r.nextPrev, _nowTeam());
        final signed = await tm.signStatement(_key, st);
        try {
          return await c.teamGroupStatement(team, statement: signed.toJson());
        } on AgentdError catch (e) {
          if (attempt > 0 || e.code != AgentdErrorCode.conflict) rethrow;
          final again = await c.teamGroups(team);
          if (again.nextSeq == r.nextSeq && again.nextPrev == r.nextPrev) rethrow;
        }
      }
    });
  }

  static const _wireJoin = {TeamGroupJoinMode.open: tm.GroupJoin.open, TeamGroupJoinMode.approval: tm.GroupJoin.approval, TeamGroupJoinMode.closed: tm.GroupJoin.closed};

  @override
  Future<TeamGroupResult> createGroup(String hostId, String team, String name, {String display = '', TeamGroupJoinMode join = TeamGroupJoinMode.open}) => _groupStatement(
    hostId,
    team,
    (g, seq, prev, at) => tm.GroupStatement.create(team: team, user: g.user, seq: seq, prev: prev, roster: g.rosterVersion, group: name, display: display, join: _wireJoin[join]!, at: at),
  );

  @override
  Future<TeamGroupResult> joinGroup(String hostId, String team, String group) => _groupStatement(
    hostId,
    team,
    (g, seq, prev, at) => tm.GroupStatement.join(team: team, user: g.user, seq: seq, prev: prev, roster: g.rosterVersion, group: group, at: at),
  );

  @override
  Future<TeamGroupResult> leaveGroup(String hostId, String team, String group) => _groupStatement(
    hostId,
    team,
    (g, seq, prev, at) => tm.GroupStatement.leave(team: team, user: g.user, seq: seq, prev: prev, roster: g.rosterVersion, group: group, at: at),
  );

  @override
  Future<TeamGroupResult> decideGroupRequest(String hostId, String team, String group, TeamGroupRequest request, {required bool approve}) => _groupStatement(hostId, team, (g, seq, prev, at) {
    // Approve only what is still open as shown: the request hash comes from
    // the current read, not from a stale screen.
    final open = g.group(group)?.pending.where((p) => p.user == request.user && p.request == request.request).firstOrNull;
    if (open == null) throw const TeamException(TeamFailure.conflict, 'that request is no longer open');
    return tm.GroupStatement.approve(
      team: team,
      user: g.user,
      seq: seq,
      prev: prev,
      roster: g.rosterVersion,
      group: group,
      member: request.user,
      request: request.request,
      decision: approve ? tm.GroupDecision.approve : tm.GroupDecision.deny,
      at: at,
    );
  });

  @override
  Future<List<TeamOutboxItem>> outbox(String hostId, {String? team}) => _run(hostId, (c) => c.teamOutbox(team: team));

  @override
  Future<void> reviewOutbox(String hostId, int id, {required bool approve}) => _run(hostId, (c) => c.teamOutboxReview(id, action: approve ? 'approve' : 'drop'));

  @override
  Future<List<TeamLease>> leases(String hostId, String team) => _run(hostId, (c) => c.teamLeases(team));

  @override
  Future<void> forceRelease(String hostId, String team, TeamLease lease) async {
    await _ensureKey();
    await _run(hostId, (c) async {
      final user = await _user(c, team);
      final st = tm.ForceReleaseStatement(team: team, resource: lease.resource, lease: lease.lease, by: user, at: _nowTeam());
      final signed = await tm.signStatement(_key, st);
      await c.teamLeaseForce(team, statement: signed.toJson());
    });
  }

  @override
  Future<void> respondLease(String hostId, String team, TeamLease lease, TeamLeaseAnswer answer, {int? etaMinutes}) async {
    final holder = lease.holder;
    if (holder == null || holder.session.isEmpty) throw const TeamException(TeamFailure.invalid, 'the lease has no holder session');
    final word = switch (answer) {
      TeamLeaseAnswer.release => 'release',
      TeamLeaseAnswer.eta => 'eta',
      TeamLeaseAnswer.refuse => 'refuse',
      TeamLeaseAnswer.none => throw const TeamException(TeamFailure.invalid, 'no answer'),
    };
    if (answer == TeamLeaseAnswer.eta && (etaMinutes == null || etaMinutes < 1 || etaMinutes > 1440)) {
      throw const TeamException(TeamFailure.invalid, 'eta_minutes must be 1..1440');
    }
    await _run(hostId, (c) => c.teamLeaseRespond(team, lease: lease.lease, name: holder.session, answer: word, etaMinutes: answer == TeamLeaseAnswer.eta ? etaMinutes : null));
  }

  @override
  Future<TeamStatus> setPaused(String hostId, String team, {required bool paused}) async =>
      (await _run(hostId, (c) => c.teamSetPaused(team, paused: paused))).toContract();

  /// Runs an op a daemon may not have: null when it does not know it (older
  /// than the feature) or refuses this device.
  Future<T?> _optional<T>(String hostId, Future<T> Function(AgentdClient c) op) async {
    try {
      return await _run(hostId, op);
    } on TeamException catch (e) {
      if (e.failure == TeamFailure.forbidden || (e.failure == TeamFailure.invalid && e.message.contains('unknown op'))) return null;
      rethrow;
    }
  }

  @override
  Future<List<TeamProject>?> projects(String hostId, {String? team}) => _optional(hostId, (c) => c.teamProjects(team: team));

  @override
  Future<void> setProjectRemember(String hostId, String dir, {required bool remember}) => _run(hostId, (c) => c.teamProjectSet(dir, remember: remember));

  @override
  Future<void> forgetProject(String hostId, String dir) => _run(hostId, (c) => c.teamProjectForget(dir));

  @override
  Future<List<TeamAgent>?> agents(String hostId, String team) => _optional(hostId, (c) => c.teamAgents(team: team));
}
