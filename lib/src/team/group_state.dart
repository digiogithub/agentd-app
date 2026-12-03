// Team groups (design team-channels.md §18): the effective membership folded
// from the roster head and the member-signed group ledger, the ACL of group
// channels and the acceptance check of a new statement. Mirrors agentd
// internal/team/groupstate.go and groupwire.go.

import 'errors.dart';
import 'roster.dart';
import 'statements.dart';

/// Group sources ([GroupInfo.source]).
abstract final class GroupSource {
  static const roster = 'roster';
  static const ledger = 'ledger';
}

/// States an accepted group statement produces (hub `group` event, results of
/// `team_group_statement`).
abstract final class GroupResultState {
  /// group_create: the group exists, the signer owns it.
  static const created = 'created';

  /// group_join of an open group.
  static const member = 'member';

  /// group_join of an approval group: request open.
  static const pending = 'pending';

  /// group_leave of a member.
  static const left = 'left';

  /// group_leave of a pending request.
  static const withdrawn = 'withdrawn';

  /// group_leave emptied a ledger group: it is gone.
  static const dissolved = 'dissolved';

  /// group_approve approve: the requester is a member.
  static const approved = 'approved';

  /// group_approve deny: the request is dropped.
  static const denied = 'denied';
}

// JSON readers with Go zero-value semantics.
String _str(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return '';
  if (v is String) return v;
  throw TeamFormatException('$k is not a string');
}

int _uint(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return 0;
  if (v is int && v >= 0) return v;
  throw TeamFormatException('$k is not an unsigned integer');
}

List<String> _strs(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return const [];
  if (v is! List) throw TeamFormatException('$k is not a list');
  return [
    for (final x in v)
      if (x is String) x else throw TeamFormatException('$k has a non-string item'),
  ];
}

List<Map<String, Object?>> _objs(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return const [];
  if (v is! List) throw TeamFormatException('$k is not a list');
  return [
    for (final x in v)
      if (x is Map<String, Object?>) x else throw TeamFormatException('$k has a non-object item'),
  ];
}

/// An open join request of an approval group.
class GroupRequest {
  const GroupRequest({required this.user, required this.request, required this.at, this.lseq = 0});

  factory GroupRequest.fromJson(Map<String, Object?> j) =>
      GroupRequest(user: _str(j, 'user'), request: _str(j, 'request'), at: _str(j, 'at'), lseq: _uint(j, 'lseq'));

  final String user;

  /// Hex SHA-256 of the requester's group_join statement (an approval's
  /// `request`).
  final String request;
  final String at;

  /// Ledger position of the join (0 = not known).
  final int lseq;

  Map<String, Object?> toJson() => {'user': user, 'request': request, 'at': at, if (lseq != 0) 'lseq': lseq};

  @override
  bool operator ==(Object other) => other is GroupRequest && other.user == user && other.request == request && other.at == at && other.lseq == lseq;

  @override
  int get hashCode => Object.hash(user, request, at, lseq);
}

/// One group of the effective state (Go `GroupInfo`). [members] include the
/// owners; users are sorted by name, [pending] by lseq.
class GroupInfo {
  const GroupInfo({
    required this.name,
    this.display = '',
    required this.join,
    required this.source,
    this.owners = const [],
    this.members = const [],
    this.pending = const [],
    this.channels = const [],
  });

  factory GroupInfo.fromJson(Map<String, Object?> j) => GroupInfo(
    name: _str(j, 'name'),
    display: _str(j, 'display'),
    join: _str(j, 'join'),
    source: _str(j, 'source'),
    owners: _strs(j, 'owners'),
    members: _strs(j, 'members'),
    pending: [for (final p in _objs(j, 'pending')) GroupRequest.fromJson(p)],
    channels: _strs(j, 'channels'),
  );

  final String name;
  final String display;

  /// open | approval | closed (the effective mode).
  final String join;

  /// roster | ledger ([GroupSource]).
  final String source;
  final List<String> owners;
  final List<String> members;
  final List<GroupRequest> pending;

  /// The implicit channel plus the roster channels of the group.
  final List<String> channels;

  Map<String, Object?> toJson() => {
    'name': name,
    if (display.isNotEmpty) 'display': display,
    'join': join,
    'source': source,
    'owners': owners,
    'members': members,
    'pending': [for (final p in pending) p.toJson()],
    'channels': channels,
  };
}

/// The caller's part of the group state (Go `GroupsSelf`): its memberships,
/// open requests and the seq/prev its next statement must carry.
class GroupsSelf {
  const GroupsSelf({required this.user, this.groups = const [], this.pending = const [], required this.nextSeq, required this.nextPrev});

  factory GroupsSelf.fromJson(Map<String, Object?> j) => GroupsSelf(
    user: _str(j, 'user'),
    groups: _strs(j, 'groups'),
    pending: _strs(j, 'pending'),
    nextSeq: _uint(j, 'next_seq'),
    nextPrev: _str(j, 'next_prev'),
  );

  final String user;
  final List<String> groups;
  final List<String> pending;
  final int nextSeq;
  final String nextPrev;

  Map<String, Object?> toJson() => {'user': user, 'groups': groups, 'pending': pending, 'next_seq': nextSeq, 'next_prev': nextPrev};
}

/// The groups answer (hub `groups`, daemon `team_groups`; [team] only in the
/// daemon's). The statement builders fill user, seq, prev and roster from it,
/// as the app flow of design §18.10 says; on `conflict` re-read and build a
/// new statement.
class GroupsResult {
  const GroupsResult({
    this.team = '',
    required this.rosterVersion,
    required this.lseq,
    required this.groupsCreate,
    required this.canCreate,
    this.groups = const [],
    required this.self,
  });

  factory GroupsResult.fromJson(Map<String, Object?> j) {
    final self = j['self'];
    if (self != null && self is! Map<String, Object?>) throw const TeamFormatException('self is not an object');
    final canCreate = j['can_create'];
    if (canCreate != null && canCreate is! bool) throw const TeamFormatException('can_create is not a bool');
    return GroupsResult(
      team: _str(j, 'team'),
      rosterVersion: _uint(j, 'roster_version'),
      lseq: _uint(j, 'lseq'),
      groupsCreate: _str(j, 'groups_create'),
      canCreate: canCreate == true,
      groups: [for (final g in _objs(j, 'groups')) GroupInfo.fromJson(g)],
      self: GroupsSelf.fromJson((self as Map<String, Object?>?) ?? const {}),
    );
  }

  final String team;
  final int rosterVersion;
  final int lseq;

  /// The effective policy: members | admins.
  final String groupsCreate;

  /// Whether the caller may create a group.
  final bool canCreate;
  final List<GroupInfo> groups;
  final GroupsSelf self;

  GroupInfo? group(String name) {
    for (final g in groups) {
      if (g.name == name) return g;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    if (team.isNotEmpty) 'team': team,
    'roster_version': rosterVersion,
    'lseq': lseq,
    'groups_create': groupsCreate,
    'can_create': canCreate,
    'groups': [for (final g in groups) g.toJson()],
    'self': self.toJson(),
  };

  /// A group_create for the caller's next chain position.
  GroupStatement createStatement(String group, {String display = '', String join = GroupJoin.open, required String team, required String at}) =>
      GroupStatement.create(
        team: team,
        user: self.user,
        seq: self.nextSeq,
        prev: self.nextPrev,
        roster: rosterVersion,
        group: group,
        display: display,
        join: join,
        at: at,
      );

  /// A group_join for the caller's next chain position.
  GroupStatement joinStatement(String group, {required String team, required String at}) =>
      GroupStatement.join(team: team, user: self.user, seq: self.nextSeq, prev: self.nextPrev, roster: rosterVersion, group: group, at: at);

  /// A group_leave (also withdraws an open request).
  GroupStatement leaveStatement(String group, {required String team, required String at}) =>
      GroupStatement.leave(team: team, user: self.user, seq: self.nextSeq, prev: self.nextPrev, roster: rosterVersion, group: group, at: at);

  /// A group_approve of [request] ([GroupDecision.approve] or deny).
  GroupStatement approveStatement(String group, GroupRequest request, {required String decision, required String team, required String at}) =>
      GroupStatement.approve(
        team: team,
        user: self.user,
        seq: self.nextSeq,
        prev: self.nextPrev,
        roster: rosterVersion,
        group: group,
        member: request.user,
        request: request.request,
        decision: decision,
        at: at,
      );
}

/// The last statement of one user's chain (seq 0, hash "" when none).
class ChainHead {
  const ChainHead(this.seq, this.hash);

  static const none = ChainHead(0, '');

  final int seq;
  final String hash;

  /// The seq and prev the user's next statement must carry.
  (int, String) get next => seq == 0 ? (1, genesisPrev) : (seq + 1, hash);
}

/// A chain integrity failure found while folding: the user's entries from
/// [lseq] on are ignored.
class LedgerProblem {
  const LedgerProblem(this.lseq, this.user, this.message);

  final int lseq;
  final String user;
  final String message;

  @override
  String toString() => 'LedgerProblem(lseq $lseq, $user): $message';
}

/// The error code of a group refusal: invalid | conflict | not_found |
/// forbidden, or null when [e] is not a team error.
String? groupErrorCode(Object e) => switch (e) {
  GroupException() => e.code,
  TeamFormatException() => 'invalid',
  TeamSignatureException() || TeamUnknownKidException() || TeamKeyException() => 'forbidden',
  _ => null,
};

class _Group {
  _Group({required this.display, required this.join, required this.source, required this.owners, required this.members, required this.pinned});

  final String display;
  final String join;
  final String source;

  /// Roster owners (roster groups) or the creator (ledger groups).
  final Set<String> owners;

  /// Owners included.
  final Set<String> members;

  /// Roster-declared owners and members: never leave through the ledger.
  final Set<String> pinned;
  final List<GroupRequest> pending = [];

  bool hasRequest(String u) => pending.any((r) => r.user == u);
}

GroupException _denied(String m) => GroupException(GroupErrorKind.forbidden, m);
GroupException _conflict(String m) => GroupException(GroupErrorKind.conflict, m);
GroupException _notFound(String g) => GroupException(GroupErrorKind.notFound, 'no such group $g');
GroupException _limit(String m) => GroupException(GroupErrorKind.invalid, 'group limit reached: $m');

List<String> _sorted(Iterable<String> it) => it.toList()..sort();

/// The effective group membership: the roster head folded with the group
/// ledger (design §18.5). Build it with [GroupState.fold]; keep it current
/// with [append] for new entries and refold after every roster version.
class GroupState {
  GroupState._(this.roster) {
    for (final g in roster.groups) {
      _groups[g.name] = _Group(
        display: g.display,
        join: g.effectiveJoin,
        source: GroupSource.roster,
        owners: {...g.owners},
        members: {...g.owners, ...g.members},
        pinned: {...g.owners, ...g.members},
      );
    }
  }

  /// Folds [entries] (ascending lseq) against the roster head [roster]. Chain
  /// integrity failures truncate that user's chain ([problems]); entries with
  /// no effect in the state at their position are skipped silently.
  factory GroupState.fold(RosterBody roster, [Iterable<LedgerEntry> entries = const []]) {
    final s = GroupState._(roster);
    final list = entries.toList();
    final broken = <String>{};
    final lastSigned = <String, int>{};
    final keep = List.filled(list.length, false);
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      if (e.lseq <= s._lseq) {
        s._problems.add(LedgerProblem(e.lseq, e.statement.user, 'lseq ${e.lseq} out of order'));
        continue;
      }
      s._lseq = e.lseq;
      final u = e.statement.user;
      final m = roster.memberByUser(u);
      if (m == null || broken.contains(u)) continue; // a removed user's chain is ignored (and purged by the hub)
      final bool signed;
      try {
        signed = s._checkChain(e.signed, m, strict: false);
      } on TeamException catch (err) {
        broken.add(u);
        s._problems.add(LedgerProblem(e.lseq, u, err.message));
        continue;
      }
      s._heads[u] = ChainHead(e.statement.seq, e.statement.sha256Hex());
      keep[i] = true;
      if (signed) lastSigned[u] = i;
    }
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      final last = lastSigned[e.statement.user];
      // Trailing entries no current device endorses have no effect.
      if (!keep[i] || last == null || i > last) continue;
      try {
        s._apply(e.statement, e.lseq, commit: true);
      } on GroupException {
        // No effect at this position: skipped.
      }
    }
    return s;
  }

  /// The roster body the state was folded against.
  final RosterBody roster;
  final _groups = <String, _Group>{};
  final _heads = <String, ChainHead>{};
  final _problems = <LedgerProblem>[];
  int _lseq = 0;

  /// Ledger position of the last entry folded (0 = none).
  int get lseq => _lseq;

  /// The chain integrity failures found by [GroupState.fold].
  List<LedgerProblem> get problems => List.unmodifiable(_problems);

  /// The user's chain head ([ChainHead.next] gives the next seq/prev).
  ChainHead head(String user) => _heads[user] ?? ChainHead.none;

  /// Checks one statement against the signer's chain head: team, canonical
  /// form, seq/prev, the member's since and the signature. A kid not in the
  /// head is accepted only when not [strict]; returns whether a head device
  /// verified it.
  bool _checkChain(SignedGroupStatement signed, TeamMember m, {required bool strict}) {
    final st = signed.statement;
    if (st.team != roster.team) throw GroupException(GroupErrorKind.invalid, 'team "${st.team}"');
    try {
      st.bytes();
    } on TeamFormatException catch (e) {
      throw GroupException(GroupErrorKind.invalid, e.message);
    }
    final (seq, prev) = head(st.user).next;
    if (st.seq != seq || st.prev != prev) {
      throw GroupException(GroupErrorKind.stale, 'seq ${st.seq} is not the next in the chain of ${st.user} (expected $seq)');
    }
    if (st.roster < m.since) {
      throw GroupException(GroupErrorKind.forbidden, 'roster ${st.roster} is before the member\'s since ${m.since}');
    }
    final dev = roster.deviceByKid(signed.kid);
    if (dev != null) {
      if (dev.$1.user != st.user) throw GroupException(GroupErrorKind.forbidden, 'key ${signed.kid} belongs to ${dev.$1.user}');
      try {
        signed.verify(roster.resolver());
      } on TeamException catch (e) {
        throw GroupException(GroupErrorKind.forbidden, e.message);
      }
      return true;
    }
    if (strict) throw GroupException(GroupErrorKind.forbidden, '${signed.kid} is not a device of ${st.user}');
    return false;
  }

  /// Validates a new statement for acceptance (Go `GroupState.Check`): the
  /// signer is a member of the roster head, seq/prev are its chain head, the
  /// kid is a device of the signer and the signature verifies, `at` is fresh
  /// (skipped when [now] is null) and the statement has an effect in the
  /// current state. Returns the state it would produce
  /// ([GroupResultState]); changes nothing. Throws [GroupException] (see
  /// [GroupException.code]).
  String check(SignedGroupStatement signed, {DateTime? now}) {
    final st = signed.statement;
    final m = roster.memberByUser(st.user);
    if (m == null) throw _denied('${st.user} is not a member of the team');
    _checkChain(signed, m, strict: true);
    if (now != null) {
      try {
        st.checkFresh(now);
      } on TeamFormatException catch (e) {
        throw GroupException(GroupErrorKind.invalid, e.message);
      }
    }
    return _apply(st, 0, commit: false);
  }

  /// Checks [e] (as [check], with [now]) and applies it: the incremental form
  /// of [GroupState.fold] for a newly accepted entry; e.lseq must grow.
  /// Returns the state it produced; on error nothing changes.
  String append(LedgerEntry e, {DateTime? now}) {
    if (e.lseq <= _lseq) throw GroupException(GroupErrorKind.forbidden, 'lseq ${e.lseq} after $_lseq');
    check(e.signed, now: now);
    final state = _apply(e.statement, e.lseq, commit: true);
    _heads[e.statement.user] = ChainHead(e.statement.seq, e.statement.sha256Hex());
    _lseq = e.lseq;
    return state;
  }

  int _userGroups(String u) => _groups.values.where((g) => g.members.contains(u) || g.hasRequest(u)).length;

  /// A statement's effect in the current state (design §18.5 "Effects");
  /// with [commit] it is made. Chain and signature are checked by the caller.
  String _apply(GroupStatement st, int lseq, {required bool commit}) {
    final m = roster.memberByUser(st.user);
    if (m == null) throw _denied('${st.user} is not a member of the team');
    final g = _groups[st.group];
    switch (st.type) {
      case GroupStatementType.create:
        if (m.role != TeamRole.admin && m.role != TeamRole.member) throw _denied('a ${m.role} cannot create groups');
        if (roster.policy.effectiveGroupsCreate == GroupsCreate.admins && m.role != TeamRole.admin) {
          throw _denied('only admins create groups in this team');
        }
        if (g != null) throw _conflict('group ${st.group} exists');
        if (roster.channelByName(st.group) != null) throw _conflict('${st.group} is a channel name');
        if (_groups.length >= GroupLimits.maxGroups) throw _limit('${GroupLimits.maxGroups} groups');
        if (_userGroups(st.user) >= GroupLimits.maxGroupsPerUser) throw _limit('${GroupLimits.maxGroupsPerUser} groups per user');
        if (commit) {
          _groups[st.group] = _Group(display: st.display, join: st.join, source: GroupSource.ledger, owners: {st.user}, members: {st.user}, pinned: {});
        }
        return GroupResultState.created;

      case GroupStatementType.join:
        if (g == null) throw _notFound(st.group);
        if (m.role == TeamRole.guest) throw _denied('guests join groups only through the roster');
        if (g.members.contains(st.user)) throw _conflict('${st.user} is already a member of ${st.group}');
        if (g.hasRequest(st.user)) throw _conflict('${st.user} already asked to join ${st.group}');
        if (g.join == GroupJoin.closed) throw _denied('group ${st.group} is closed');
        if (_userGroups(st.user) >= GroupLimits.maxGroupsPerUser) throw _limit('${GroupLimits.maxGroupsPerUser} groups per user');
        if (g.join == GroupJoin.approval) {
          if (commit) g.pending.add(GroupRequest(user: st.user, request: st.sha256Hex(), at: st.at, lseq: lseq));
          return GroupResultState.pending;
        }
        if (commit) g.members.add(st.user);
        return GroupResultState.member;

      case GroupStatementType.leave:
        if (g == null) throw _notFound(st.group);
        final i = g.pending.indexWhere((r) => r.user == st.user);
        if (i >= 0) {
          if (commit) g.pending.removeAt(i);
          return GroupResultState.withdrawn;
        }
        if (!g.members.contains(st.user)) throw _conflict('${st.user} is not a member of ${st.group}');
        if (g.pinned.contains(st.user)) throw _conflict("an admin set ${st.user}'s membership of ${st.group} in the roster");
        final state = g.source == GroupSource.ledger && g.members.length == 1 ? GroupResultState.dissolved : GroupResultState.left;
        if (commit) {
          g.members.remove(st.user);
          g.owners.remove(st.user);
          if (state == GroupResultState.dissolved) _groups.remove(st.group);
        }
        return state;

      case GroupStatementType.approve:
        if (g == null) throw _notFound(st.group);
        if (!g.owners.contains(st.user) && m.role != TeamRole.admin) {
          throw _denied('${st.user} is not an owner of ${st.group} nor a team admin');
        }
        final i = g.pending.indexWhere((r) => r.user == st.member && r.request == st.request);
        if (i < 0) throw _conflict('no open request of ${st.member} for ${st.group} with that hash');
        if (commit) {
          g.pending.removeAt(i);
          if (st.decision == GroupDecision.approve) g.members.add(st.member);
        }
        return st.decision == GroupDecision.approve ? GroupResultState.approved : GroupResultState.denied;
    }
    throw GroupException(GroupErrorKind.invalid, 'group statement type "${st.type}"');
  }

  GroupInfo _info(String name, _Group g) {
    // List.sort is not stable: sort by (lseq, position).
    final indexed = [for (var i = 0; i < g.pending.length; i++) (i, g.pending[i])]
      ..sort((a, b) => a.$2.lseq != b.$2.lseq ? a.$2.lseq.compareTo(b.$2.lseq) : a.$1.compareTo(b.$1));
    final pending = [for (final x in indexed) x.$2];
    return GroupInfo(
      name: name,
      display: g.display,
      join: g.join,
      source: g.source,
      owners: _sorted(g.owners),
      members: _sorted(g.members),
      pending: pending,
      channels: groupChannels(name),
    );
  }

  /// Every group, sorted by name.
  List<GroupInfo> groups() => [for (final n in _sorted(_groups.keys)) _info(n, _groups[n]!)];

  /// One group, or null.
  GroupInfo? group(String name) {
    final g = _groups[name];
    return g == null ? null : _info(name, g);
  }

  /// Whether [user] is an effective member of [group].
  bool isMember(String user, String group) => _groups[group]?.members.contains(user) ?? false;

  /// Whether [user] is an effective owner of [group] (roster owners of a
  /// roster group, the creator of a ledger group while a member).
  bool isOwner(String user, String group) => _groups[group]?.owners.contains(user) ?? false;

  /// The groups [user] is a member of, sorted.
  List<String> groupsOf(String user) => _sorted([
    for (final e in _groups.entries)
      if (e.value.members.contains(user)) e.key,
  ]);

  /// The groups [user] asked to join (requests still open), sorted.
  List<String> pendingOf(String user) => _sorted([
    for (final e in _groups.entries)
      if (e.value.hasRequest(user)) e.key,
  ]);

  /// The users who receive a group's join requests (push
  /// `team_group_request`): its owners, or every team admin when it has none.
  /// Any team admin may sign group_approve either way.
  List<String> approvers(String group) {
    final g = _groups[group];
    if (g == null) return const [];
    if (g.owners.isNotEmpty) return _sorted(g.owners);
    return _sorted([
      for (final m in roster.members)
        if (m.isAdmin) m.user,
    ]);
  }

  /// Whether [user] may create a group (role and policy only).
  bool canCreate(String user) {
    final m = roster.memberByUser(user);
    if (m == null || m.role != TeamRole.admin && m.role != TeamRole.member) return false;
    return roster.policy.effectiveGroupsCreate == GroupsCreate.members || m.role == TeamRole.admin;
  }

  /// A roster channel, or the implicit channel of a group with that name
  /// (every group member reads and posts; design §18.6).
  TeamChannel? channelByName(String name) {
    final c = roster.channelByName(name);
    if (c != null) return c;
    if (_groups.containsKey(name)) return TeamChannel(name: name, group: name);
    return null;
  }

  /// The group of a channel ("" = team-wide or unknown).
  String channelGroup(String name) => channelByName(name)?.group ?? '';

  /// A group's channels: its implicit channel plus the roster channels with
  /// that group, sorted (empty when the group does not exist).
  List<String> groupChannels(String group) {
    if (!_groups.containsKey(group)) return const [];
    return _sorted({
      group,
      for (final c in roster.channels)
        if (c.group == group) c.name,
    });
  }

  /// Whether [user] may read (join) [channel]: a team member, the channel
  /// exists, its lists allow it and, for a group channel, [user] is an
  /// effective member of the group.
  bool canRead(String user, String channel) {
    if (roster.memberByUser(user) == null) return false;
    final c = channelByName(channel);
    if (c == null || c.group.isNotEmpty && !isMember(user, c.group)) return false;
    return c.canRead(user);
  }

  /// Whether [user] may post to [channel] now: [canRead]'s group rule plus
  /// the roster's (role may act, not frozen, post list).
  bool canPost(String user, String channel) {
    final m = roster.memberByUser(user);
    if (m == null || !m.canAct) return false;
    final c = channelByName(channel);
    if (c == null || c.frozen || c.group.isNotEmpty && !isMember(user, c.group)) return false;
    return c.canPost(user);
  }

  /// [user]'s part of the state: groups, open requests, next seq/prev.
  GroupsSelf selfOf(String user) {
    final (seq, prev) = head(user).next;
    return GroupsSelf(user: user, groups: groupsOf(user), pending: pendingOf(user), nextSeq: seq, nextPrev: prev);
  }

  /// The groups answer for [user] (what `team_groups` returns from the
  /// daemon's own fold).
  GroupsResult result(String user) => GroupsResult(
    team: roster.team,
    rosterVersion: roster.version,
    lseq: _lseq,
    groupsCreate: roster.policy.effectiveGroupsCreate,
    canCreate: canCreate(user),
    groups: groups(),
    self: selfOf(user),
  );
}
