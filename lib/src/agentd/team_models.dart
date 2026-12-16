// Team channels on the daemon socket (design `team-channels.md` §16.1): wire
// mirrors of the `team_*` op results and the ops themselves, as an extension
// of [AgentdClient]. Field names are the daemon's; args sent are exactly its
// names (it rejects unknown fields). Parsers are tolerant: absent fields get
// neutral defaults, and the shapes still in flux accept both forms.

import '../core/contracts.dart';
import 'client.dart';
import 'mapping.dart' show mapStatus, toAgentTask;
import 'models.dart';

String _s(Object? v) => v is String ? v : '';
int _i(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
bool _b(Object? v) => v == true;
List<Object?> _l(Object? v) => v is List ? v : const [];
List<String> _sl(Object? v) => [for (final x in _l(v)) if (x is String) x];
Json _m(Object? v) => jsonMap(v);
DateTime? _t(Object? v) => v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

TeamRole teamRole(String s) => switch (s) {
  'admin' => TeamRole.admin,
  'observer' => TeamRole.observer,
  'guest' => TeamRole.guest,
  _ => TeamRole.member,
};

TeamLinkState teamLinkState(String s) => switch (s) {
  'online' => TeamLinkState.online,
  'offline' => TeamLinkState.offline,
  'connecting' => TeamLinkState.connecting,
  'paused' => TeamLinkState.paused,
  'pending' => TeamLinkState.pending,
  _ => TeamLinkState.unknown,
};

TeamAskState teamAskState(String s) => switch (s) {
  'pending_owner_pre' => TeamAskState.pendingOwnerPre,
  'pending_reviewer' => TeamAskState.pendingReviewer,
  'pending_owner' => TeamAskState.pendingOwner,
  'confirmed' => TeamAskState.confirmed,
  'rejected' => TeamAskState.rejected,
  'expired' => TeamAskState.expired,
  'verify_failed' => TeamAskState.verifyFailed,
  'cancelled' => TeamAskState.cancelled,
  _ => TeamAskState.unknown,
};

String teamAskStateWire(TeamAskState s) => switch (s) {
  TeamAskState.pendingOwnerPre => 'pending_owner_pre',
  TeamAskState.pendingReviewer => 'pending_reviewer',
  TeamAskState.pendingOwner => 'pending_owner',
  TeamAskState.confirmed => 'confirmed',
  TeamAskState.rejected => 'rejected',
  TeamAskState.expired => 'expired',
  TeamAskState.verifyFailed => 'verify_failed',
  TeamAskState.cancelled => 'cancelled',
  TeamAskState.unknown => 'unknown',
};

/// One entry of `team_status`.
class AgentdTeamStatus {
  const AgentdTeamStatus({required this.team, this.user = '', this.role = '', this.state = '', this.rosterVersion = 0, this.hubRoute = '', this.members = 0, this.since, this.lastError, this.hostKey = '', this.hostLabel = '', this.relayUrl = ''});
  factory AgentdTeamStatus.fromJson(Json j) => AgentdTeamStatus(
    team: _s(j['team']),
    user: _s(j['user']),
    role: _s(j['role']),
    state: _s(j['state']),
    rosterVersion: _i(j['roster_version']),
    hubRoute: _s(j['hub_route']),
    members: _i(j['members']),
    since: _t(j['since']),
    lastError: jsonStrOrNull(j['last_error']),
    hostKey: _s(j['host_key']),
    hostLabel: _s(j['host_label']),
    relayUrl: _s(j['relay_url']),
  );
  final String team;
  final String user;
  final String role;

  /// online | offline | connecting | paused | pending
  final String state;
  final int rosterVersion;
  final String hubRoute;
  final int members;
  final DateTime? since;
  final String? lastError;
  final String hostKey;
  final String hostLabel;

  /// The relay the team's hub is reached through ('' on older daemons).
  final String relayUrl;

  TeamStatus toContract() => TeamStatus(
    team: team,
    user: user,
    role: teamRole(role),
    state: teamLinkState(state),
    rosterVersion: rosterVersion,
    members: members,
    since: since,
    lastError: lastError,
    hostKey: hostKey,
    hostLabel: hostLabel,
    relayUrl: relayUrl,
    hubRoute: hubRoute,
  );
}

/// A signed statement as on the wire: the statement fields plus `kid` and
/// `sig`. [fields] keeps every field except those two.
class AgentdSigned {
  const AgentdSigned({required this.fields, required this.kid, required this.sig});

  /// Accepts the flat wire object (`{fields..., kid, sig}`) and the nested
  /// form (`{statement: {fields...}, kid, sig}`).
  factory AgentdSigned.fromJson(Json j) {
    final nested = j['statement'];
    final f = nested is Map ? Map<String, Object?>.of(_m(nested)) : Map<String, Object?>.of(j);
    final kid = _s(j['kid']).isNotEmpty ? _s(j['kid']) : _s(f['kid']);
    final sig = _s(j['sig']).isNotEmpty ? _s(j['sig']) : _s(f['sig']);
    f
      ..remove('kid')
      ..remove('sig');
    return AgentdSigned(fields: f, kid: kid, sig: sig);
  }
  final Json fields;
  final String kid;
  final String sig;

  Json toJson() => {...fields, 'kid': kid, 'sig': sig};
}

/// `team_members`: the accepted roster head and its body.
class AgentdTeamMembers {
  const AgentdTeamMembers({required this.version, required this.statement, required this.body});
  factory AgentdTeamMembers.fromJson(Json j) => AgentdTeamMembers(
    version: _i(j['version']),
    statement: AgentdSigned.fromJson(_m(j['statement'])),
    body: _s(j['body']),
  );
  final int version;
  final AgentdSigned statement;

  /// The roster body: base64url (no padding) of its exact bytes.
  final String body;
}

class AgentdTeamPending {
  const AgentdTeamPending({this.members = const [], this.devices = const []});
  factory AgentdTeamPending.fromJson(Json j) => AgentdTeamPending(
    members: [
      for (final x in _l(j['members']))
        PendingTeamMember(
          user: _s(_m(x)['user']),
          display: _s(_m(x)['display']),
          hostKey: _s(_m(x)['host_key']),
          hostLabel: _s(_m(x)['host_label']),
          requestedAt: _t(_m(x)['requested_at']),
          requestedRole: _s(_m(x)['role']).isEmpty ? null : teamRole(_s(_m(x)['role'])),
        ),
    ],
    devices: [
      for (final x in _l(j['devices']))
        PendingTeamDevice(
          user: _s(_m(x)['user']),
          kid: _s(_m(x)['kid']),
          pub: _s(_m(x)['pub']),
          name: _s(_m(x)['name']),
          hw: _b(_m(x)['hw']),
          level: _s(_m(x)['level']).isEmpty ? 'software' : _s(_m(x)['level']),
          requestedAt: _t(_m(x)['requested_at']),
        ),
    ],
  );
  final List<PendingTeamMember> members;
  final List<PendingTeamDevice> devices;
}

/// One entry of `team_asks`.
class AgentdTeamAsk {
  const AgentdTeamAsk({
    required this.team,
    required this.ask,
    required this.fromUser,
    required this.fromSession,
    required this.to,
    required this.question,
    required this.created,
    this.reviewers = const [],
    this.options = const [],
    this.task = '',
    this.expires = '',
    this.state = '',
    this.qhash = '',
    this.owner = '',
    this.review,
    this.reviewText = '',
    this.confirm,
    this.confirmText = '',
  });

  /// `from` is `{user, session}` (§16.1) or the statement string
  /// `user/session` (hub `AskInfo`); review / confirm texts ride inside the
  /// signed object (`text`) or beside it (`review_text`, `confirm_text`).
  factory AgentdTeamAsk.fromJson(Json j) {
    var fromUser = '';
    var fromSession = '';
    final from = j['from'];
    if (from is Map) {
      fromUser = _s(from['user']);
      fromSession = _s(from['session']);
    } else if (from is String) {
      final i = from.indexOf('/');
      fromUser = i < 0 ? from : from.substring(0, i);
      fromSession = i < 0 ? '' : from.substring(i + 1);
    }
    final review = j['review'] is Map ? _m(j['review']) : null;
    final confirm = j['confirm'] is Map ? _m(j['confirm']) : null;
    return AgentdTeamAsk(
      team: _s(j['team']),
      ask: _s(j['ask']),
      fromUser: fromUser,
      fromSession: fromSession,
      to: _s(j['to']),
      reviewers: _sl(j['reviewers']),
      question: _s(j['question']),
      options: _sl(j['options']),
      task: _s(j['task']),
      created: _s(j['created']),
      expires: _s(j['expires']),
      state: _s(j['state']),
      qhash: _s(j['qhash']),
      owner: _s(j['owner']),
      review: review == null ? null : AgentdSigned.fromJson(review),
      reviewText: review != null && review['text'] is String && review['statement'] is Map ? _s(review['text']) : _s(j['review_text']),
      confirm: confirm == null ? null : AgentdSigned.fromJson(confirm),
      confirmText: confirm != null && confirm['text'] is String && confirm['statement'] is Map ? _s(confirm['text']) : _s(j['confirm_text']),
    );
  }

  final String team;
  final String ask;
  final String fromUser;
  final String fromSession;
  final String to;
  final List<String> reviewers;
  final String question;
  final List<String> options;
  final String task;
  final String created;
  final String expires;
  final String state;
  final String qhash;
  final String owner;
  final AgentdSigned? review;
  final String reviewText;
  final AgentdSigned? confirm;
  final String confirmText;

  TeamAsk toContract() {
    final r = review;
    final c = confirm;
    return TeamAsk(
      team: team,
      ask: ask,
      fromUser: fromUser,
      fromSession: fromSession,
      to: to,
      reviewers: reviewers,
      question: question,
      options: options,
      task: task,
      created: created,
      expires: expires,
      state: teamAskState(state),
      qhash: qhash,
      review: r == null
          ? null
          : TeamAskReview(
              reviewer: _s(r.fields['reviewer']),
              decision: switch (_s(r.fields['decision'])) {
                'approve' => ReviewDecision.approve,
                'reject' => ReviewDecision.reject,
                _ => ReviewDecision.changes,
              },
              text: reviewText,
              textHash: _s(r.fields['text']),
              at: _s(r.fields['at']),
              expires: _s(r.fields['expires']),
              kid: r.kid,
              sig: r.sig,
            ),
      confirm: c == null ? null : TeamAskConfirm(owner: _s(c.fields['owner']), confirmed: _s(c.fields['decision']) == 'confirm', text: confirmText),
    );
  }
}

TeamProject teamProjectFromJson(Json j) => TeamProject(
  dir: _s(j['dir']),
  team: _s(j['team']),
  group: _s(j['group']),
  channels: _sl(j['channels']),
  caps: _sl(j['caps']),
  remember: _b(j['remember']),
  lastSession: _s(j['last_session']),
  updatedAt: _t(j['updated_at']),
);

TeamAgent teamAgentFromJson(Json j) => TeamAgent(
  user: _s(j['user']),
  session: _s(j['session']),
  display: _s(j['display']),
  address: _s(j['address']),
  channels: _sl(j['channels']),
  caps: _sl(j['caps']),
  group: _s(j['group']),
  status: mapStatus(_s(j['status'])),
  attention: _b(j['attention']),
  self: _b(j['self']),
);

/// A session's team membership (`team_join` result, `SessionInfo.team`).
class AgentdTeamJoin {
  const AgentdTeamJoin({required this.name, required this.team, this.group = '', this.channels = const [], this.caps = const [], this.delivery = '', this.outbound = ''});
  factory AgentdTeamJoin.fromJson(Json j, {String name = ''}) => AgentdTeamJoin(
    name: _s(j['name']).isEmpty ? name : _s(j['name']),
    team: _s(j['team']),
    group: _s(j['group']),
    channels: _sl(j['channels']),
    caps: _sl(j['caps']),
    delivery: _s(j['delivery']),
    outbound: _s(j['outbound']),
  );

  /// `SessionInfo.team`: an object, or a list of them (the first is used).
  static AgentdTeamJoin? fromSessionInfo(Object? v, String name) {
    if (v is List && v.isNotEmpty) v = v.first;
    if (v is! Map) return null;
    final j = AgentdTeamJoin.fromJson(_m(v), name: name);
    return j.team.isEmpty ? null : j;
  }

  final String name;
  final String team;

  /// The session's group ('' = none).
  final String group;
  final List<String> channels;
  final List<String> caps;
  final String delivery;
  final String outbound;

  TeamJoin toContract() => TeamJoin(
    session: name,
    team: team,
    group: group,
    channels: channels,
    caps: caps,
    delivery: delivery.isEmpty ? 'mentions' : delivery,
    outbound: outbound.isEmpty ? 'auto' : outbound,
  );
}

AgentStatus _boardStatus(String s) => switch (s) {
  'working' => AgentStatus.working,
  'waiting' => AgentStatus.waiting,
  'idle' => AgentStatus.idle,
  'starting' => AgentStatus.starting,
  'exited' => AgentStatus.exited,
  _ => AgentStatus.unknown,
};

TeamLeaseHolder? _holder(Object? v) => v is Map ? TeamLeaseHolder(user: _s(v['user']), session: _s(v['session'])) : null;

TeamLease teamLeaseFromJson(Json j) => TeamLease(
  resource: _s(j['resource']),
  lease: _s(j['lease']),
  holder: _holder(j['holder']),
  mode: _s(j['mode']),
  token: _i(j['token']),
  purpose: _s(j['purpose']),
  expires: _t(j['expires']),
  queue: [for (final q in _l(j['queue'])) ?_holder(q)],
  requestedBy: _holder(j['requested_by']),
  answer: switch (_s(j['answer'])) {
    'release' => TeamLeaseAnswer.release,
    'eta' => TeamLeaseAnswer.eta,
    'refuse' => TeamLeaseAnswer.refuse,
    _ => TeamLeaseAnswer.none,
  },
  eta: _t(j['eta']),
  escalation: _s(j['escalated']),
  requestedAt: _t(j['requested_at']),
  escalatedAt: _t(j['escalated_at']),
);

/// `team_board` (hub board, §13).
TeamBoard teamBoardFromJson(String team, Json j) => TeamBoard(
  team: team,
  digest: _s(j['digest']),
  scope: _s(j['scope']) == 'team' ? TeamBoardScope.team : TeamBoardScope.groups,
  group: _s(j['group']),
  groups: _sl(j['groups']),
  members: [
    for (final m in _l(j['members']))
      TeamBoardMember(
        user: _s(_m(m)['user']),
        display: _s(_m(m)['display']),
        sessions: [
          for (final s in _l(_m(m)['sessions']))
            TeamBoardSession(
              name: _s(_m(s)['name']),
              group: _s(_m(s)['group']),
              status: _boardStatus(_s(_m(s)['status'])),
              attention: _b(_m(s)['attention']),
              turn: _i(_m(s)['turn']),
              tasks: [for (final t in _l(_m(s)['tasks'])) toAgentTask(AgentdTask.fromJson(_m(t)))],
            ),
        ],
      ),
  ],
  asks: [
    for (final a in _l(j['asks']))
      TeamBoardAsk(
        ask: _s(_m(a)['ask']),
        from: _s(_m(a)['from']),
        to: _s(_m(a)['to']),
        state: teamAskState(_s(_m(a)['state'])),
        age: Duration(seconds: _i(_m(a)['age'])),
      ),
  ],
  leases: [for (final l in _l(j['leases'])) teamLeaseFromJson(_m(l))],
);

TeamGroupJoinMode teamGroupJoinMode(String s) => switch (s) {
  'approval' => TeamGroupJoinMode.approval,
  'closed' => TeamGroupJoinMode.closed,
  _ => TeamGroupJoinMode.open,
};

TeamGroupResult teamGroupResult(String s) => switch (s) {
  'created' => TeamGroupResult.created,
  'member' => TeamGroupResult.member,
  'pending' => TeamGroupResult.pending,
  'left' => TeamGroupResult.left,
  'withdrawn' => TeamGroupResult.withdrawn,
  'dissolved' => TeamGroupResult.dissolved,
  'approved' => TeamGroupResult.approved,
  'denied' => TeamGroupResult.denied,
  _ => TeamGroupResult.unknown,
};

TeamGroup teamGroupFromJson(Json j) => TeamGroup(
  name: _s(j['name']),
  display: _s(j['display']),
  join: teamGroupJoinMode(_s(j['join'])),
  fromRoster: _s(j['source']) == 'roster',
  pinned: _sl(j['pinned']),
  owners: _sl(j['owners']),
  members: _sl(j['members']),
  pending: [
    for (final p in _l(j['pending']))
      TeamGroupRequest(user: _s(_m(p)['user']), request: _s(_m(p)['request']), at: _s(_m(p)['at']), lseq: _i(_m(p)['lseq'])),
  ],
  channels: _sl(j['channels']),
);

/// `team_groups` result (the chain position: [teamGroupsSelfChain]).
TeamGroups teamGroupsFromJson(Json j) {
  final self = _m(j['self']);
  return TeamGroups(
    team: _s(j['team']),
    user: _s(self['user']),
    rosterVersion: _i(j['roster_version']),
    canCreate: _b(j['can_create']),
    adminsOnlyCreate: _s(j['groups_create']) == 'admins',
    groups: [for (final g in _l(j['groups'])) teamGroupFromJson(_m(g))]..sort((a, b) => a.name.compareTo(b.name)),
    mine: _sl(self['groups']),
    requested: _sl(self['pending']),
  );
}

/// The next `seq` / `prev` this host's user signs with (`team_groups.self`).
({int seq, String prev}) teamGroupsSelfChain(Json j) {
  final self = _m(j['self']);
  final prev = _s(self['next_prev']);
  return (seq: _i(self['next_seq']), prev: prev.isEmpty ? '-' : prev);
}

TeamOutboxItem teamOutboxItemFromJson(Json j) => TeamOutboxItem(
  id: _i(j['id']),
  session: _s(j['name']),
  to: _s(j['to']),
  subject: _s(j['subject']),
  body: _s(j['body']),
  createdAt: _t(j['created_at']),
);

/// Bus event kinds of team channels (humans only).
/// The kind a daemon refused in `subscribe: unknown kind "X"`, null when
/// [message] is another error.
String? unknownEventKind(String message) => RegExp(r'unknown kind "([^"]+)"').firstMatch(message)?.group(1);

/// `info.features` entry of daemons that serve `team_unlink`.
const teamUnlinkFeature = 'team_unlink';

const teamEventKinds = ['team.status', 'team.roster', 'team.pending', 'team.ask', 'team.outbox', 'team.board', 'team.lease', 'team.loop', 'team.group'];

/// The `team_*` ops (humans; relay owner devices with scope >= operate;
/// admin-only ops also need the team role admin).
extension AgentdTeamOps on AgentdClient {
  Future<Json> _team(String op, Map<String, Object?> args) async => jsonMap(await call(op, args));

  Future<List<AgentdTeamStatus>> teamStatus({String? team}) async {
    final r = await _team('team_status', {'team': ?team});
    return [for (final t in _l(r['teams'])) AgentdTeamStatus.fromJson(_m(t))];
  }

  /// The daemon pairs with the hub (30 s) or says goodbye to it (10 s) before
  /// it answers.
  static const _hubDeadline = Duration(seconds: 45);

  /// `team_join_link`: redeems an invite [link] (a secret); answers the user.
  Future<String> teamJoinLink(String link, {String? user, String? display}) async =>
      _s(jsonMap(await call('team_join_link', {'link': link, 'user': ?user, 'display': ?display}, _hubDeadline))['user']);

  /// `team_unlink` (`info.features` [teamUnlinkFeature]).
  Future<TeamUnlinkResult> teamUnlink(String team, {bool force = false}) async {
    final r = jsonMap(await call('team_unlink', {'team': team, if (force) 'force': true}, _hubDeadline));
    return TeamUnlinkResult(
      team: _s(r['team']),
      sessions: _sl(r['sessions']),
      droppedMessages: _i(r['dropped_messages']),
      cancelledAsks: _i(r['cancelled_asks']),
      inRoster: _b(r['in_roster']),
    );
  }

  Future<AgentdTeamMembers> teamMembers(String team) async => AgentdTeamMembers.fromJson(await _team('team_members', {'team': team}));

  Future<AgentdTeamPending> teamPending(String team) async => AgentdTeamPending.fromJson(await _team('team_pending', {'team': team}));

  /// Proposes roster [statement] (signed) with [body] (base64url of the
  /// exact body bytes); answers the accepted version.
  Future<int> teamRosterPropose(String team, {required Json statement, required String body}) async =>
      _i((await _team('team_roster_propose', {'team': team, 'statement': statement, 'body': body}))['version']);

  /// Registers a device key ([pub]: SPKI DER base64url); answers its kid and
  /// state (pending | active).
  Future<(String kid, String state)> teamDeviceAdd(String team, {required String pub, required String name, required bool hw, required String level}) async {
    final r = await _team('team_device_add', {'team': team, 'pub': pub, 'name': name, 'hw': hw, 'level': level});
    return (_s(r['kid']), _s(r['state']));
  }

  /// [group]: the one group the session joins (null keeps the current one,
  /// '' leaves it: team-wide channels only).
  Future<AgentdTeamJoin> teamJoin({required String name, required String team, String? group, required List<String> channels, required List<String> caps, String? delivery, String? outbound}) async =>
      AgentdTeamJoin.fromJson(
        await _team('team_join', {'name': name, 'team': team, 'group': ?group, 'channels': channels, 'caps': caps, 'delivery': ?delivery, 'outbound': ?outbound}),
        name: name,
      );

  /// `team_roster {name?}`: with [name], the session's membership (channels,
  /// caps...) beside the team members; null when the session is not joined.
  Future<AgentdTeamJoin?> teamSessionJoin(String name) async {
    final r = await _team('team_roster', {'name': name});
    final j = AgentdTeamJoin.fromJson(r, name: name);
    return j.team.isEmpty || j.channels.isEmpty ? null : j;
  }

  /// Leaves [channels], or only the session's current [group] (its
  /// channels; team-wide ones stay), or the whole team when both are null.
  Future<void> teamLeave({required String name, required String team, List<String>? channels, String? group}) =>
      call('team_leave', {'name': name, 'team': team, 'channels': ?channels, 'group': ?group});

  Future<List<AgentdTeamAsk>> teamAsks(String team, {required String role, List<String>? states}) async {
    final r = await _team('team_asks', {'team': team, 'role': role, 'states': ?states});
    return [for (final a in _l(r['asks'])) AgentdTeamAsk.fromJson(_m(a))];
  }

  Future<String> teamAskAnswer(String team, {required String ask, required Json review, required String text}) async =>
      _s((await _team('team_ask_answer', {'team': team, 'ask': ask, 'review': review, 'text': text}))['state']);

  Future<String> teamAskConfirm(String team, {required String ask, required Json confirm, String? text}) async =>
      _s((await _team('team_ask_confirm', {'team': team, 'ask': ask, 'confirm': confirm, if (text != null && text.isNotEmpty) 'text': text}))['state']);

  Future<String> teamAskForward(String team, {required String ask, required String to}) async =>
      _s((await _team('team_ask_forward', {'team': team, 'ask': ask, 'to': to}))['ask']);

  /// [scope] `groups` (default) | `team` (admins); [group] filters one group.
  Future<Json> teamBoard(String team, {String? sinceDigest, String? scope, String? group}) =>
      _team('team_board', {'team': team, 'since_digest': ?sinceDigest, 'scope': ?scope, 'group': ?group});

  /// `team_groups`: the daemon's fold of the roster groups and the ledger,
  /// and the chain position ([nextSeq], [nextPrev]) of this host's user's
  /// next signed group statement.
  Future<({TeamGroups groups, int nextSeq, String nextPrev})> teamGroups(String team) async {
    final j = await _team('team_groups', {'team': team});
    final c = teamGroupsSelfChain(j);
    return (groups: teamGroupsFromJson(j), nextSeq: c.seq, nextPrev: c.prev);
  }

  /// Sends an app-signed group statement (the flat wire object); answers
  /// the state it produced.
  Future<TeamGroupResult> teamGroupStatement(String team, {required Json statement}) async =>
      teamGroupResult(_s((await _team('team_group_statement', {'team': team, 'statement': statement}))['state']));

  /// `team_group_ledger`: raw entries after [afterLseq] (pages of 1000).
  Future<({List<Json> entries, int head, bool more})> teamGroupLedger(String team, {int afterLseq = 0}) async {
    final r = await _team('team_group_ledger', {'team': team, if (afterLseq > 0) 'after_lseq': afterLseq});
    return (entries: [for (final e in _l(r['entries'])) _m(e)], head: _i(r['head']), more: _b(r['more']));
  }

  Future<List<TeamOutboxItem>> teamOutbox({String? team}) async {
    final r = await _team('team_outbox', {'team': ?team});
    return [for (final x in _l(r['items'])) teamOutboxItemFromJson(_m(x))];
  }

  Future<void> teamOutboxReview(int id, {required String action}) => call('team_outbox_review', {'id': id, 'action': action});

  /// `team_leases`: granted leases, then the queues (merged by resource).
  Future<List<TeamLease>> teamLeases(String team) async {
    final r = await _team('team_leases', {'team': team});
    final leases = [for (final l in _l(r['leases'])) teamLeaseFromJson(_m(l))];
    final queues = <String, List<TeamLeaseHolder>>{};
    // Position 1 = next.
    final raw = [for (final q in _l(r['queues'])) _m(q)]..sort((a, b) => _i(a['position']).compareTo(_i(b['position'])));
    for (final m in raw) {
      final h = _holder(m['holder']);
      final list = queues.putIfAbsent(_s(m['resource']), () => []);
      if (h != null) list.add(h);
      for (final x in _l(m['queue'])) {
        final hx = _holder(x);
        if (hx != null) list.add(hx);
      }
    }
    return [
      for (final l in leases)
        queues[l.resource] == null || l.queue.isNotEmpty
            ? l
            : l.withQueue(queues[l.resource]!),
    ];
  }

  /// `team_pause` / `team_resume`: answers the team's status entry.
  Future<AgentdTeamStatus> teamSetPaused(String team, {required bool paused}) async =>
      AgentdTeamStatus.fromJson(await _team(paused ? 'team_pause' : 'team_resume', {'team': team}));

  Future<void> teamLeaseForce(String team, {required Json statement}) => call('team_lease_force', {'team': team, 'statement': statement});

  /// `team_message_assign`: hands a team message to the running session
  /// [name] (joining it to the team on [channels] when it is not).
  Future<TeamMessageAssignment> teamMessageAssign(int id, {required String name, List<String>? channels}) async {
    final r = await _team('team_message_assign', {'id': id, 'name': name, 'channels': ?channels});
    final w = _s(r['warning']);
    return TeamMessageAssignment(session: _s(r['session']).isEmpty ? name : _s(r['session']), joined: _b(r['joined']), channels: _sl(r['channels']), warning: w.isEmpty ? null : w);
  }

  /// `team_message_dismiss`: marks a team message read.
  Future<void> teamMessageDismiss(int id) => call('team_message_dismiss', {'id': id});

  /// `team_projects`: the remembered project directories.
  Future<List<TeamProject>> teamProjects({String? team}) async {
    final r = await _team('team_projects', {'team': ?team});
    return [for (final p in _l(r['projects'])) teamProjectFromJson(_m(p))];
  }

  Future<void> teamProjectSet(String dir, {required bool remember}) => call('team_project_set', {'dir': dir, 'remember': remember});

  Future<void> teamProjectForget(String dir) => call('team_project_forget', {'dir': dir});

  /// `team_agents`: the agents joined to the team (the caller's default
  /// team when [team] is null).
  Future<List<TeamAgent>> teamAgents({String? team}) async {
    final r = await _team('team_agents', {'team': ?team});
    return [for (final a in _l(r['agents'])) teamAgentFromJson(_m(a))];
  }

  /// `team_lease_respond` by the owner for its local holder session [name]:
  /// [answer] release | eta (with [etaMinutes]) | refuse.
  Future<void> teamLeaseRespond(String team, {required String lease, required String name, required String answer, int? etaMinutes}) =>
      call('team_lease_respond', {'team': team, 'lease': lease, 'name': name, 'answer': answer, 'eta_minutes': ?etaMinutes});
}
