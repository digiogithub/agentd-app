// The team roster (design team-channels.md §6): body parsing and validation,
// area globs and the admin-signed chain. Mirrors agentd
// internal/team/roster.go.

import 'dart:convert';
import 'dart:typed_data';

import 'codec.dart';
import 'errors.dart';
import 'keys.dart';
import 'statements.dart';

/// Member roles.
abstract final class TeamRole {
  static const admin = 'admin';
  static const member = 'member';
  static const observer = 'observer';
  static const guest = 'guest';
}

/// Device key storage levels (informative, as reported by the app).
abstract final class KeyLevel {
  static const strongbox = 'strongbox';
  static const tee = 'tee';
  static const se = 'se';
  static const software = 'software';
}

/// Policy `groups_create` values (design §18.2).
abstract final class GroupsCreate {
  /// Default: admins and members create groups.
  static const members = 'members';
  static const admins = 'admins';
}

/// Policy `ask_outbound` values.
abstract final class AskOutbound {
  static const direct = 'direct';
  static const ownerFirst = 'owner_first';
}

/// Roster limits (Go constants).
abstract final class RosterLimits {
  static const maxRosterBytes = 1 << 20;
  static const maxMembers = 256;
  static const maxDevices = 16;
  static const maxHosts = 16;
  static const maxChannels = 256;
  static const maxResources = 256;
  static const maxAreas = 64;
  static const maxSharedHolders = 1000;
  static const maxPolicyMsg = 1 << 20;

  /// Default policy max_msg_bytes.
  static const maxMsgBytes = 16384;
  static const defaultAskTtl = Duration(hours: 24);
  static const defaultRetention = Duration(days: 30);
}

RosterException _bad(String msg) => RosterException(RosterErrorKind.badRoster, msg);

// JSON readers with Go zero-value semantics (missing or null = zero value; a
// value of another JSON type fails like encoding/json does).
Map<String, Object?> _obj(Object? v, String what) {
  if (v == null) return const {};
  if (v is Map<String, Object?>) return v;
  throw _bad('$what is not an object');
}

String _str(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return '';
  if (v is String) return v;
  throw _bad('$k is not a string');
}

bool _bool(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return false;
  if (v is bool) return v;
  throw _bad('$k is not a bool');
}

int _int(Map<String, Object?> j, String k, {bool unsigned = false}) {
  final v = j[k];
  if (v == null) return 0;
  if (v is int && (!unsigned || v >= 0)) return v;
  throw _bad('$k is not an integer');
}

List<Object?> _list(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return const [];
  if (v is List<Object?>) return v;
  throw _bad('$k is not a list');
}

List<String> _strs(Map<String, Object?> j, String k) => [
  for (final x in _list(j, k))
    if (x == null) '' else if (x is String) x else throw _bad('$k has a non-string item'),
];

/// A member daemon: its X25519 relay host key (base64url) and a label.
class TeamHost {
  const TeamHost({required this.key, this.label = ''});

  factory TeamHost.fromJson(Map<String, Object?> j) => TeamHost(key: _str(j, 'key'), label: _str(j, 'label'));

  final String key;
  final String label;

  Map<String, Object?> toJson() => {'key': key, if (label.isNotEmpty) 'label': label};
}

/// An app's ES256 device key.
class TeamDevice {
  const TeamDevice({required this.kid, required this.pub, this.name = '', this.hw = false, this.level = '', this.admin = false});

  factory TeamDevice.fromJson(Map<String, Object?> j) => TeamDevice(
    kid: _str(j, 'kid'),
    pub: _str(j, 'pub'),
    name: _str(j, 'name'),
    hw: _bool(j, 'hw'),
    level: _str(j, 'level'),
    admin: _bool(j, 'admin'),
  );

  final String kid;

  /// base64url of the SPKI DER.
  final String pub;
  final String name;
  final bool hw;

  /// Informative: strongbox | tee | se | software (or empty).
  final String level;
  final bool admin;

  Map<String, Object?> toJson() => {
    'kid': kid,
    'pub': pub,
    if (name.isNotEmpty) 'name': name,
    'hw': hw,
    if (level.isNotEmpty) 'level': level,
    'admin': admin,
  };
}

/// One person of the team.
class TeamMember {
  const TeamMember({
    required this.user,
    this.display = '',
    required this.role,
    this.expires = '',
    this.hosts = const [],
    this.devices = const [],
    this.areas = const [],
    this.since = 0,
  });

  factory TeamMember.fromJson(Map<String, Object?> j) => TeamMember(
    user: _str(j, 'user'),
    display: _str(j, 'display'),
    role: _str(j, 'role'),
    expires: _str(j, 'expires'),
    hosts: [for (final h in _list(j, 'hosts')) TeamHost.fromJson(_obj(h, 'host'))],
    devices: [for (final d in _list(j, 'devices')) TeamDevice.fromJson(_obj(d, 'device'))],
    areas: _strs(j, 'areas'),
    since: _int(j, 'since', unsigned: true),
  );

  final String user;
  final String display;
  final String role;

  /// Statement time or "".
  final String expires;
  final List<TeamHost> hosts;
  final List<TeamDevice> devices;
  final List<String> areas;

  /// The roster version that (re)added the member (0 = unset): group ledger
  /// statements of this user with a lower roster version are invalid (design
  /// §18.2). Apps set it to N+1 on every member they add in version N+1.
  final int since;

  bool get isAdmin => role == TeamRole.admin;

  /// Whether the role may post, ask and hold leases (observers only read).
  bool get canAct => role != TeamRole.observer;

  /// Whether the expiry is set and not after [now].
  bool expired(DateTime now) {
    if (expires.isEmpty) return false;
    try {
      return !now.isBefore(parseTeamTime(expires));
    } on TeamFormatException {
      return true;
    }
  }

  Map<String, Object?> toJson() => {
    'user': user,
    if (display.isNotEmpty) 'display': display,
    'role': role,
    if (expires.isNotEmpty) 'expires': expires,
    if (hosts.isNotEmpty) 'hosts': [for (final h in hosts) h.toJson()],
    if (devices.isNotEmpty) 'devices': [for (final d in devices) d.toJson()],
    if (areas.isNotEmpty) 'areas': areas,
    if (since != 0) 'since': since,
  };
}

/// A team channel; member lists hold users or "*".
class TeamChannel {
  const TeamChannel({
    required this.name,
    this.members = const [],
    this.post = const [],
    this.observers = const [],
    this.frozen = false,
    this.group = '',
  });

  factory TeamChannel.fromJson(Map<String, Object?> j) => TeamChannel(
    name: _str(j, 'name'),
    members: _strs(j, 'members'),
    post: _strs(j, 'post'),
    observers: _strs(j, 'observers'),
    frozen: _bool(j, 'frozen'),
    group: _str(j, 'group'),
  );

  final String name;
  final List<String> members;
  final List<String> post;
  final List<String> observers;
  final bool frozen;

  /// The group of a group channel (design §18.6): only effective members of
  /// that group read or post, the lists above apply among them. Empty = a
  /// team-wide channel.
  final String group;

  static bool _listHas(List<String> list, String user) => list.any((u) => u == '*' || u == user);

  /// Whether [user] is a (posting-capable) member: an empty list is everyone.
  bool isMember(String user) => members.isEmpty || _listHas(members, user);

  /// Whether [user] may join the channel (member or observer).
  bool canRead(String user) => isMember(user) || _listHas(observers, user);

  /// Whether [user] may post, ignoring the role and [frozen] (see
  /// [RosterBody.canPost]).
  bool canPost(String user) => isMember(user) && (post.isEmpty || _listHas(post, user));

  Map<String, Object?> toJson() => {
    'name': name,
    if (members.isNotEmpty) 'members': members,
    if (post.isNotEmpty) 'post': post,
    if (observers.isNotEmpty) 'observers': observers,
    if (frozen) 'frozen': frozen,
    if (group.isNotEmpty) 'group': group,
  };
}

/// A roster-declared group (design §18.2). Owners and members are the
/// admin-managed baseline (pinned: they cannot leave through the ledger);
/// owners are members too.
class TeamGroup {
  const TeamGroup({required this.name, this.display = '', this.owners = const [], this.members = const [], this.join = ''});

  factory TeamGroup.fromJson(Map<String, Object?> j) => TeamGroup(
    name: _str(j, 'name'),
    display: _str(j, 'display'),
    owners: _strs(j, 'owners'),
    members: _strs(j, 'members'),
    join: _str(j, 'join'),
  );

  final String name;
  final String display;
  final List<String> owners;
  final List<String> members;

  /// open | approval | closed; empty = open.
  final String join;

  String get effectiveJoin => join.isEmpty ? GroupJoin.open : join;

  Map<String, Object?> toJson() => {
    'name': name,
    if (display.isNotEmpty) 'display': display,
    if (owners.isNotEmpty) 'owners': owners,
    if (members.isNotEmpty) 'members': members,
    if (join.isNotEmpty) 'join': join,
  };
}

/// A shared resource agents lease.
class TeamResource {
  const TeamResource({
    required this.id,
    this.kind = '',
    required this.mode,
    required this.maxLease,
    this.stewards = const [],
    this.requiresApproval = false,
  });

  factory TeamResource.fromJson(Map<String, Object?> j) => TeamResource(
    id: _str(j, 'id'),
    kind: _str(j, 'kind'),
    mode: _str(j, 'mode'),
    maxLease: _str(j, 'max_lease'),
    stewards: _strs(j, 'stewards'),
    requiresApproval: _bool(j, 'requires_approval'),
  );

  final String id;
  final String kind;

  /// exclusive | `shared:<n>` | rw
  final String mode;
  final String maxLease;
  final List<String> stewards;
  final bool requiresApproval;

  Map<String, Object?> toJson() => {
    'id': id,
    if (kind.isNotEmpty) 'kind': kind,
    'mode': mode,
    'max_lease': maxLease,
    if (stewards.isNotEmpty) 'stewards': stewards,
    if (requiresApproval) 'requires_approval': requiresApproval,
  };
}

/// The team policy; empty fields take the defaults (`effective*`).
class TeamPolicy {
  const TeamPolicy({
    this.askOutbound = '',
    this.askTtl = '',
    this.approvalsRequireHw = false,
    this.retention = '',
    this.maxMsgBytes = 0,
    this.groupsCreate = '',
  });

  factory TeamPolicy.fromJson(Map<String, Object?> j) => TeamPolicy(
    askOutbound: _str(j, 'ask_outbound'),
    askTtl: _str(j, 'ask_ttl'),
    approvalsRequireHw: _bool(j, 'approvals_require_hw'),
    retention: _str(j, 'retention'),
    maxMsgBytes: _int(j, 'max_msg_bytes'),
    groupsCreate: _str(j, 'groups_create'),
  );

  final String askOutbound;
  final String askTtl;
  final bool approvalsRequireHw;
  final String retention;
  final int maxMsgBytes;

  /// Who may create groups through the ledger: members (default) | admins.
  final String groupsCreate;

  String get effectiveGroupsCreate => groupsCreate.isEmpty ? GroupsCreate.members : groupsCreate;
  String get effectiveAskOutbound => askOutbound.isEmpty ? AskOutbound.direct : askOutbound;
  Duration get effectiveAskTtl => _positive(askTtl) ?? RosterLimits.defaultAskTtl;
  Duration get effectiveRetention => _positive(retention) ?? RosterLimits.defaultRetention;
  int get effectiveMaxMsgBytes => maxMsgBytes > 0 ? maxMsgBytes : RosterLimits.maxMsgBytes;

  static Duration? _positive(String s) {
    try {
      final d = parseTeamDurationNanos(s);
      return d > 0 ? Duration(microseconds: d ~/ 1000) : null;
    } on FormatException {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    if (askOutbound.isNotEmpty) 'ask_outbound': askOutbound,
    if (askTtl.isNotEmpty) 'ask_ttl': askTtl,
    if (approvalsRequireHw) 'approvals_require_hw': approvalsRequireHw,
    if (retention.isNotEmpty) 'retention': retention,
    if (maxMsgBytes != 0) 'max_msg_bytes': maxMsgBytes,
    if (groupsCreate.isNotEmpty) 'groups_create': groupsCreate,
  };
}

/// The parsed roster body (design §6).
class RosterBody {
  const RosterBody({
    required this.team,
    required this.version,
    this.name = '',
    required this.members,
    this.channels = const [],
    this.resources = const [],
    this.groups = const [],
    this.policy = const TeamPolicy(),
  });

  factory RosterBody.fromJson(Map<String, Object?> j) => RosterBody(
    team: _str(j, 'team'),
    version: _int(j, 'version', unsigned: true),
    name: _str(j, 'name'),
    members: [for (final m in _list(j, 'members')) TeamMember.fromJson(_obj(m, 'member'))],
    channels: [for (final c in _list(j, 'channels')) TeamChannel.fromJson(_obj(c, 'channel'))],
    resources: [for (final r in _list(j, 'resources')) TeamResource.fromJson(_obj(r, 'resource'))],
    groups: [for (final g in _list(j, 'groups')) TeamGroup.fromJson(_obj(g, 'group'))],
    policy: TeamPolicy.fromJson(_obj(j['policy'], 'policy')),
  );

  /// Parses and validates roster body bytes (Go `ParseRosterBody`). Unknown
  /// fields are ignored; trailing data is refused. Throws [RosterException]
  /// with [RosterErrorKind.badRoster].
  static RosterBody parse(Uint8List bytes) {
    if (bytes.length > RosterLimits.maxRosterBytes) throw _bad('body larger than ${RosterLimits.maxRosterBytes} bytes');
    final Object? j;
    try {
      j = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    } on FormatException catch (e) {
      throw _bad('body: ${e.message}');
    }
    if (j is! Map<String, Object?>) throw _bad('body is not an object');
    final b = RosterBody.fromJson(j);
    b.validate();
    return b;
  }

  final String team;
  final int version;
  final String name;
  final List<TeamMember> members;
  final List<TeamChannel> channels;
  final List<TeamResource> resources;

  /// Roster-declared groups (design §18.2).
  final List<TeamGroup> groups;
  final TeamPolicy policy;

  /// The body as a JSON map with the Go field order and omitempty rules
  /// (groups, members' since, channels' group and policy groups_create
  /// included when set).
  Map<String, Object?> toJson() => {
    'team': team,
    'version': version,
    if (name.isNotEmpty) 'name': name,
    'members': [for (final m in members) m.toJson()],
    if (channels.isNotEmpty) 'channels': [for (final c in channels) c.toJson()],
    if (resources.isNotEmpty) 'resources': [for (final r in resources) r.toJson()],
    if (groups.isNotEmpty) 'groups': [for (final g in groups) g.toJson()],
    'policy': policy.toJson(),
  };

  /// Checks names, uniqueness, keys, references and durations (Go
  /// `RosterBody.Validate`). Throws [RosterException] (badRoster).
  void validate() {
    if (!validTeamName(team)) throw _bad('team "$team"');
    if (version < 1) throw _bad('version must be >= 1');
    if (members.isEmpty || members.length > RosterLimits.maxMembers) {
      throw _bad('${members.length} members (1..${RosterLimits.maxMembers})');
    }
    final users = <String>{};
    final kids = <String>{};
    final hostKeys = <String>{};
    var admins = 0;
    final ctl = RegExp('[\u0000\n\r]');
    for (final m in members) {
      if (!validTeamUser(m.user)) throw _bad('user "${m.user}"');
      if (!users.add(m.user)) throw _bad('duplicate user "${m.user}"');
      if (![TeamRole.admin, TeamRole.member, TeamRole.observer, TeamRole.guest].contains(m.role)) {
        throw _bad('user ${m.user}: role "${m.role}"');
      }
      if (ctl.hasMatch(m.display) || utf8.encode(m.display).length > 128) throw _bad('user ${m.user}: display name');
      if (m.expires.isNotEmpty) {
        try {
          parseTeamTime(m.expires);
        } on TeamFormatException catch (e) {
          throw _bad('user ${m.user}: expires: ${e.message}');
        }
      }
      if (m.hosts.length > RosterLimits.maxHosts || m.devices.length > RosterLimits.maxDevices || m.areas.length > RosterLimits.maxAreas) {
        throw _bad('user ${m.user}: too many hosts, devices or areas');
      }
      for (final h in m.hosts) {
        Uint8List? k;
        try {
          k = b64urlDecode(h.key);
        } on FormatException {
          k = null;
        }
        if (k == null || k.length != 32) throw _bad('user ${m.user}: host key "${h.key}" is not a B64 X25519 key');
        if (!hostKeys.add(h.key)) throw _bad('duplicate host key "${h.key}"');
      }
      for (final d in m.devices) {
        final Uint8List spki;
        try {
          spki = b64urlDecode(d.pub);
        } on FormatException {
          throw _bad('user ${m.user}: device ${d.kid}: pub is not B64');
        }
        try {
          parseP256Spki(spki);
        } on TeamKeyException catch (e) {
          throw _bad('user ${m.user}: device ${d.kid}: ${e.message}');
        }
        if (kidFromSpki(spki) != d.kid) throw _bad('user ${m.user}: device kid "${d.kid}" does not match its key');
        if (!['', KeyLevel.strongbox, KeyLevel.tee, KeyLevel.se, KeyLevel.software].contains(d.level)) {
          throw _bad('user ${m.user}: device ${d.kid}: level "${d.level}"');
        }
        if (!kids.add(d.kid)) throw _bad('duplicate device "${d.kid}"');
        if (d.admin) {
          if (m.role != TeamRole.admin) throw _bad('user ${m.user}: admin device of a ${m.role}');
          admins++;
        }
      }
      for (final a in m.areas) {
        if (!validAreaPattern(a)) throw _bad('user ${m.user}: area "$a"');
      }
      if (m.since > version) throw _bad('user ${m.user}: since ${m.since} is after version $version');
    }
    if (admins == 0) throw _bad('no admin device');
    void refs(String what, List<String> list) {
      for (final u in list) {
        if (u != '*' && !users.contains(u)) throw _bad('$what: unknown user "$u"');
      }
    }

    if (channels.length > RosterLimits.maxChannels || resources.length > RosterLimits.maxResources) {
      throw _bad('too many channels or resources');
    }
    if (groups.length > GroupLimits.maxGroups) throw _bad('${groups.length} groups (at most ${GroupLimits.maxGroups})');
    final groupNames = <String>{};
    for (final g in groups) {
      if (!validTeamName(g.name)) throw _bad('group "${g.name}"');
      if (!groupNames.add(g.name)) throw _bad('duplicate group "${g.name}"');
      if (!validGroupDisplay(g.display)) throw _bad('group ${g.name}: display name');
      if (g.join.isNotEmpty && !validJoinMode(g.join)) throw _bad('group ${g.name}: join "${g.join}"');
      for (final (what, list) in [('owners', g.owners), ('members', g.members)]) {
        final seen = <String>{};
        for (final u in list) {
          if (!users.contains(u)) throw _bad('group ${g.name} $what: unknown user "$u"');
          if (!seen.add(u)) throw _bad('group ${g.name} $what: duplicate user "$u"');
        }
      }
    }
    final chans = <String>{};
    for (final c in channels) {
      if (!validTeamName(c.name)) throw _bad('channel "${c.name}"');
      if (!chans.add(c.name)) throw _bad('duplicate channel "${c.name}"');
      if (c.group.isNotEmpty && !validTeamName(c.group)) throw _bad('channel ${c.name}: group "${c.group}"');
      if (groupNames.contains(c.name) && c.group != c.name) {
        throw _bad("channel ${c.name} has a group's name but is not that group's channel");
      }
      for (final l in [c.members, c.post, c.observers]) {
        refs('channel ${c.name}', l);
      }
    }
    final res = <String>{};
    for (final r in resources) {
      if (!validTeamName(r.id)) throw _bad('resource "${r.id}"');
      if (!res.add(r.id)) throw _bad('duplicate resource "${r.id}"');
      if (ctl.hasMatch(r.kind) || utf8.encode(r.kind).length > 64) throw _bad('resource ${r.id}: kind');
      if (!validLeaseMode(r.mode)) throw _bad('resource ${r.id}: mode "${r.mode}"');
      if (!_positiveDuration(r.maxLease)) throw _bad('resource ${r.id}: max_lease "${r.maxLease}"');
      for (final s in r.stewards) {
        if (!users.contains(s)) throw _bad('resource ${r.id}: unknown steward "$s"');
      }
    }
    final p = policy;
    if (!['', AskOutbound.direct, AskOutbound.ownerFirst].contains(p.askOutbound)) {
      throw _bad('policy ask_outbound "${p.askOutbound}"');
    }
    for (final (k, v) in [('ask_ttl', p.askTtl), ('retention', p.retention)]) {
      if (v.isNotEmpty && !_positiveDuration(v)) throw _bad('policy $k "$v"');
    }
    if (p.maxMsgBytes < 0 || p.maxMsgBytes > RosterLimits.maxPolicyMsg) throw _bad('policy max_msg_bytes ${p.maxMsgBytes}');
    if (!['', GroupsCreate.members, GroupsCreate.admins].contains(p.groupsCreate)) {
      throw _bad('policy groups_create "${p.groupsCreate}"');
    }
  }

  /// The roster channel with that name.
  TeamChannel? channelByName(String name) {
    for (final c in channels) {
      if (c.name == name) return c;
    }
    return null;
  }

  /// The roster-declared group with that name.
  TeamGroup? groupByName(String name) {
    for (final g in groups) {
      if (g.name == name) return g;
    }
    return null;
  }

  /// Whether [user] may post to the roster channel [channel] now (Go
  /// `RosterBody.CanPost`): the channel exists and is not frozen, the member
  /// may act and the channel's lists allow it. Group channels need
  /// [GroupState.canPost] as well.
  bool canPost(String user, String channel) {
    final m = memberByUser(user);
    if (m == null || !m.canAct) return false;
    final c = channelByName(channel);
    return c != null && !c.frozen && c.canPost(user);
  }

  /// The member with that user name.
  TeamMember? memberByUser(String user) {
    for (final m in members) {
      if (m.user == user) return m;
    }
    return null;
  }

  /// The member owning a daemon host key (base64url X25519).
  TeamMember? memberByHostKey(String key) {
    for (final m in members) {
      if (m.hosts.any((h) => h.key == key)) return m;
    }
    return null;
  }

  /// The device with that key id and its member.
  (TeamMember, TeamDevice)? deviceByKid(String kid) {
    for (final m in members) {
      for (final d in m.devices) {
        if (d.kid == kid) return (m, d);
      }
    }
    return null;
  }

  /// Resolves key ids to the SPKI DER of this roster's devices.
  PubResolver resolver() => (kid) {
    final md = deviceByKid(kid);
    if (md == null) throw TeamUnknownKidException('unknown key id "$kid"');
    return b64urlDecode(md.$2.pub);
  };

  /// Resolves only admin devices (roster signers); others throw
  /// [RosterException] with [RosterErrorKind.notAdmin].
  PubResolver adminResolver() => (kid) {
    final md = deviceByKid(kid);
    if (md == null || !md.$2.admin || md.$1.role != TeamRole.admin) {
      throw RosterException(RosterErrorKind.notAdmin, 'roster not signed by an admin device: $kid');
    }
    return b64urlDecode(md.$2.pub);
  };

  /// Users who may review an ask about [area]: role admin, member or guest, at
  /// least one device and an area pattern covering it; [excludeUser] (the
  /// asking agent's owner) is left out.
  List<String> reviewersForArea(String area, {String excludeUser = ''}) => [
    for (final m in members)
      if (m.user != excludeUser && m.role != TeamRole.observer && m.devices.isNotEmpty && m.areas.any((p) => areaMatches(p, area))) m.user,
  ];
}

bool _positiveDuration(String s) {
  try {
    return parseTeamDurationNanos(s) > 0;
  } on FormatException {
    return false;
  }
}

/// Whether [s] is a resource mode: exclusive, rw or `shared:<n>` (1..1000, no
/// leading zeros or sign).
bool validLeaseMode(String s) {
  if (s == 'exclusive' || s == 'rw') return true;
  if (!s.startsWith('shared:')) return false;
  final n = s.substring(7);
  if (!RegExp(r'^[1-9][0-9]{0,3}$').hasMatch(n)) return false;
  return int.parse(n) <= RosterLimits.maxSharedHolders;
}

final _areaSegRE = RegExp(r'^[a-z0-9._-]{1,64}$');

/// Whether [s] is an area path: segments of `[a-z0-9._-]` separated by "/",
/// at most 255 bytes.
bool validArea(String s) {
  if (s.isEmpty || s.length > 255) return false;
  return s.split('/').every(_areaSegRE.hasMatch);
}

/// Whether [s] is an area glob: non-empty "/"-separated segments, each a valid
/// Go `path.Match` pattern with no spaces or controls.
bool validAreaPattern(String s) {
  if (s.isEmpty || utf8.encode(s).length > 255) return false;
  for (final seg in s.split('/')) {
    if (seg.isEmpty || seg.runes.any((r) => r <= 0x20 || r == 0x7f)) return false;
    try {
      goPathMatch(seg, '');
    } on FormatException {
      return false;
    }
  }
  return true;
}

/// Whether an area pattern covers an area: each pattern segment must match
/// the area's segment at the same position (Go `path.Match`) and the area may
/// be deeper ("db" covers "db" and "db/x"; "infra/*" covers "infra/x" and
/// "infra/x/y", not "infra").
bool areaMatches(String pattern, String area) {
  final ps = pattern.split('/');
  final as = area.split('/');
  if (as.length < ps.length) return false;
  for (var i = 0; i < ps.length; i++) {
    try {
      if (!goPathMatch(ps[i], as[i])) return false;
    } on FormatException {
      return false;
    }
  }
  return true;
}

/// Port of Go `path.Match` over UTF-8 bytes; a malformed pattern throws
/// [FormatException] (Go `ErrBadPattern`).
bool goPathMatch(String pattern, String name) => _match(utf8.encode(pattern), utf8.encode(name));

const _slash = 0x2f;

bool _match(List<int> pattern, List<int> name) {
  outer:
  while (pattern.isNotEmpty) {
    final (star, chunk, rest) = _scanChunk(pattern);
    pattern = rest;
    if (star && chunk.isEmpty) return !name.contains(_slash);
    final (t, ok) = _matchChunk(chunk, name);
    if (ok && (t.isEmpty || pattern.isNotEmpty)) {
      name = t;
      continue;
    }
    if (star) {
      for (var i = 0; i < name.length && name[i] != _slash; i++) {
        final (t2, ok2) = _matchChunk(chunk, name.sublist(i + 1));
        if (ok2) {
          if (pattern.isEmpty && t2.isNotEmpty) continue;
          name = t2;
          continue outer;
        }
      }
    }
    // Before returning false, check that the remainder of the pattern is
    // syntactically valid.
    while (pattern.isNotEmpty) {
      final (_, c, r) = _scanChunk(pattern);
      pattern = r;
      _matchChunk(c, const []);
    }
    return false;
  }
  return name.isEmpty;
}

(bool, List<int>, List<int>) _scanChunk(List<int> pattern) {
  var star = false;
  while (pattern.isNotEmpty && pattern[0] == 0x2a) {
    pattern = pattern.sublist(1);
    star = true;
  }
  var inrange = false;
  for (var i = 0; i < pattern.length; i++) {
    switch (pattern[i]) {
      case 0x5c: // backslash
        if (i + 1 < pattern.length) i++;
      case 0x5b: // [
        inrange = true;
      case 0x5d: // ]
        inrange = false;
      case 0x2a: // *
        if (!inrange) return (star, pattern.sublist(0, i), pattern.sublist(i));
    }
  }
  return (star, pattern, const []);
}

/// Decodes one UTF-8 rune: (rune, size); (0xfffd, 1) when invalid, like Go.
(int, int) _decodeRune(List<int> s) {
  if (s.isEmpty) return (0xfffd, 0);
  final b0 = s[0];
  if (b0 < 0x80) return (b0, 1);
  int need;
  int r;
  if (b0 & 0xe0 == 0xc0) {
    need = 1;
    r = b0 & 0x1f;
  } else if (b0 & 0xf0 == 0xe0) {
    need = 2;
    r = b0 & 0x0f;
  } else if (b0 & 0xf8 == 0xf0) {
    need = 3;
    r = b0 & 0x07;
  } else {
    return (0xfffd, 1);
  }
  if (s.length <= need) return (0xfffd, 1);
  for (var i = 1; i <= need; i++) {
    if (s[i] & 0xc0 != 0x80) return (0xfffd, 1);
    r = (r << 6) | (s[i] & 0x3f);
  }
  const mins = [0, 0x80, 0x800, 0x10000];
  if (r < mins[need] || r > 0x10ffff || (r >= 0xd800 && r <= 0xdfff)) return (0xfffd, 1);
  return (r, need + 1);
}

/// Go `matchChunk`: (rest, ok); a malformed chunk throws [FormatException].
(List<int>, bool) _matchChunk(List<int> chunk, List<int> s) {
  var failed = false;
  while (chunk.isNotEmpty) {
    failed = failed || s.isEmpty;
    switch (chunk[0]) {
      case 0x5b: // [
        var r = 0;
        if (!failed) {
          final (rr, n) = _decodeRune(s);
          r = rr;
          s = s.sublist(n);
        }
        chunk = chunk.sublist(1);
        var negated = false;
        if (chunk.isNotEmpty && chunk[0] == 0x5e) {
          negated = true;
          chunk = chunk.sublist(1);
        }
        var match = false;
        var nrange = 0;
        while (true) {
          if (chunk.isNotEmpty && chunk[0] == 0x5d && nrange > 0) {
            chunk = chunk.sublist(1);
            break;
          }
          final (lo, c1) = _getEsc(chunk);
          chunk = c1;
          var hi = lo;
          if (chunk[0] == 0x2d) {
            final (h, c2) = _getEsc(chunk.sublist(1));
            hi = h;
            chunk = c2;
          }
          match = match || lo <= r && r <= hi;
          nrange++;
        }
        failed = failed || match == negated;
      case 0x3f: // ?
        if (!failed) {
          failed = s[0] == _slash;
          final (_, n) = _decodeRune(s);
          s = s.sublist(n);
        }
        chunk = chunk.sublist(1);
      case 0x5c: // backslash
        chunk = chunk.sublist(1);
        if (chunk.isEmpty) throw const FormatException('syntax error in pattern');
        if (!failed) {
          failed = chunk[0] != s[0];
          s = s.sublist(1);
        }
        chunk = chunk.sublist(1);
      default:
        if (!failed) {
          failed = chunk[0] != s[0];
          s = s.sublist(1);
        }
        chunk = chunk.sublist(1);
    }
  }
  if (failed) return (const [], false);
  return (s, true);
}

(int, List<int>) _getEsc(List<int> chunk) {
  const bad = FormatException('syntax error in pattern');
  if (chunk.isEmpty || chunk[0] == 0x2d || chunk[0] == 0x5d) throw bad;
  if (chunk[0] == 0x5c) {
    chunk = chunk.sublist(1);
    if (chunk.isEmpty) throw bad;
  }
  final (r, n) = _decodeRune(chunk);
  if (r == 0xfffd && n == 1) throw bad;
  final rest = chunk.sublist(n);
  if (rest.isEmpty) throw bad;
  return (r, rest);
}

/// One verified roster version: the signed statement, the body bytes exactly
/// as received (what the statement's body hash covers) and the parsed body.
class VerifiedRoster {
  const VerifiedRoster(this.statement, this.raw, this.body);

  final SignedStatement<RosterStatement> statement;
  final Uint8List raw;
  final RosterBody body;

  int get version => statement.statement.version;

  /// Hex SHA-256 of the roster statement (the next version's prev; for
  /// version 1 the team's genesis hash).
  String get hash => statement.statement.sha256Hex();
}

/// A roster update on the wire: `{statement: {fields, kid, sig}, body}` with
/// body = base64url of the exact body bytes (Go `RosterUpdate`, and the
/// `team_members` / `team_roster_propose` daemon ops).
class RosterUpdate {
  const RosterUpdate(this.statement, this.body);

  /// Throws [TeamFormatException] when the shape or the base64url is bad.
  factory RosterUpdate.fromJson(Map<String, Object?> j) {
    final st = j['statement'];
    final body = j['body'];
    if (st is! Map<String, Object?> || body is! String) throw const TeamFormatException('roster update shape');
    try {
      return RosterUpdate(SignedStatement.fromJson(st, RosterStatement.fromJson), b64urlDecode(body));
    } on FormatException catch (e) {
      throw TeamFormatException('roster body: ${e.message}');
    }
  }

  final SignedStatement<RosterStatement> statement;
  final Uint8List body;

  Map<String, Object?> toJson() => {'statement': statement.toJson(), 'body': b64urlEncode(body)};
}

/// Checks that [body] matches the statement (hash, team, version) and parses
/// it; the signature is not checked (Go `checkRoster`). Use it for a head the
/// app persisted itself.
VerifiedRoster checkRosterBody(SignedStatement<RosterStatement> signed, Uint8List body) {
  final st = signed.statement;
  st.validate();
  if (sha256Hex(body) != st.body) throw const RosterException(RosterErrorKind.bodyMismatch, 'roster body does not match the statement');
  final b = RosterBody.parse(body);
  if (b.team != st.team || b.version != st.version) {
    throw const RosterException(RosterErrorKind.bodyMismatch, 'body team/version differ from the statement');
  }
  return VerifiedRoster(signed, Uint8List.fromList(body), b);
}

/// Verifies roster version 1 (Go `VerifyGenesis`): prev "-", body matches,
/// signed by an admin device listed in the body itself and, when
/// [expectedGenesisHash] is given (the invite's `g=`), its statement hash
/// equals it. Throws a [TeamException].
VerifiedRoster verifyRosterGenesis(SignedStatement<RosterStatement> signed, Uint8List bodyBytes, {String? expectedGenesisHash}) {
  final st = signed.statement;
  if (st.version != 1 || st.prev != genesisPrev) {
    throw RosterException(RosterErrorKind.genesis, 'version ${st.version} prev "${st.prev}"');
  }
  final r = checkRosterBody(signed, bodyBytes);
  if (expectedGenesisHash != null && r.hash != expectedGenesisHash) {
    throw RosterException(RosterErrorKind.genesis, 'hash ${r.hash}');
  }
  signed.verify(r.body.adminResolver());
  return r;
}

/// Verifies [next] against the accepted [head] (Go `Chain.Accept`): version =
/// head + 1, prev = hash of the head statement, body matches, signed by an
/// admin device of the head. Returns the new head; throws a [TeamException]
/// ([RosterException] older / equal / fork / gap / bodyMismatch / notAdmin,
/// [TeamSignatureException], ...).
VerifiedRoster verifyRosterUpdate(VerifiedRoster head, SignedStatement<RosterStatement> next, Uint8List bodyBytes) {
  final headV = head.version;
  final headHash = head.hash;
  final n = next.statement;
  if (n.version < headV) throw RosterException(RosterErrorKind.older, '${n.version} < $headV');
  if (n.version == headV) {
    String? h;
    try {
      h = n.sha256Hex();
    } on TeamFormatException {
      h = null;
    }
    if (h == headHash) throw const RosterException(RosterErrorKind.equal, 'roster version is already the head');
    throw RosterException(RosterErrorKind.fork, 'another version $headV');
  }
  if (n.version > headV + 1) throw RosterException(RosterErrorKind.gap, '${n.version} after $headV');
  if (n.team != head.statement.statement.team) throw RosterException(RosterErrorKind.fork, 'team "${n.team}"');
  if (n.prev != headHash) throw const RosterException(RosterErrorKind.fork, 'prev does not match the head');
  final r = checkRosterBody(next, bodyBytes);
  next.verify(head.body.adminResolver());
  return r;
}

/// An accepted roster chain: the team's genesis hash and the head (Go `Chain`).
class RosterChain {
  RosterChain._(this.genesisHash, this._head);

  /// Starts a chain at a verified genesis ([verifyRosterGenesis]).
  factory RosterChain.genesis(SignedStatement<RosterStatement> signed, Uint8List body, String genesisHash) =>
      RosterChain._(genesisHash, verifyRosterGenesis(signed, body, expectedGenesisHash: genesisHash));

  /// Rebuilds a chain from a head the app persisted itself: the body must
  /// match; the signature is checked only for version 1 (Go `RestoreChain`).
  factory RosterChain.restore(String genesisHash, SignedStatement<RosterStatement> head, Uint8List body) {
    if (head.statement.version == 1) return RosterChain.genesis(head, body, genesisHash);
    if (!validHash(genesisHash)) throw const RosterException(RosterErrorKind.genesis, 'bad genesis hash');
    return RosterChain._(genesisHash, checkRosterBody(head, body));
  }

  final String genesisHash;
  VerifiedRoster _head;

  VerifiedRoster get head => _head;

  /// Verifies [next] and makes it the head; on error the head is unchanged.
  void accept(SignedStatement<RosterStatement> next, Uint8List body) {
    _head = verifyRosterUpdate(_head, next, body);
  }
}
