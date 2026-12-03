// Signed statements of team channels (design team-channels.md §5): canonical
// UTF-8 bytes built from fixed lines, never from JSON re-serialization.
// Mirrors agentd internal/team/statement.go; JSON names are the Go ones.

import 'dart:convert';
import 'dart:typed_data';

import 'codec.dart';
import 'errors.dart';
import 'keys.dart';

/// Starts the first line of every statement, followed by the type.
const String statementPrefix = 'agentd-team/1 ';

/// Statement types.
abstract final class StatementType {
  static const roster = 'roster';
  static const review = 'review';
  static const confirm = 'confirm';
  static const forceRelease = 'force_release';

  /// The qhash input; never signed.
  static const ask = 'ask';
}

/// Review and confirm decisions.
abstract final class Decision {
  static const approve = 'approve';
  static const reject = 'reject';
  static const changes = 'changes';
  static const confirm = 'confirm';
}

/// The prev field of the genesis roster.
const String genesisPrev = '-';

/// The review field of an owner_first pre-approval: the owner confirms the
/// bare question before any reviewer has answered (Go `PreReview`).
const String preReview = '-';

/// A canonical, signable byte string built from fixed lines.
abstract class Statement {
  const Statement();

  /// The statement type (first line).
  String get type;

  /// Validates the fields and returns the canonical bytes; throws
  /// [TeamFormatException].
  Uint8List bytes();

  /// Hex SHA-256 of [bytes] (roster prev, genesis hash, confirm.review, qhash).
  String sha256Hex() => hexEncode(sha256(bytes()));

  /// Throws [TeamFormatException] when a field is invalid.
  void validate() => bytes();

  /// The statement fields with the Go JSON names.
  Map<String, Object?> toJson();
}

/// Hex SHA-256 of options joined by "\n" (no options = SHA-256 of "").
String optionsHash(List<String> options) => textHash(options.join('\n'));

/// Writes "key=value\n" lines and records the first bad value (Go builder).
class _Builder {
  _Builder(String type) {
    _b.write(statementPrefix);
    _b.write(type);
    _b.write('\n');
  }

  final _b = StringBuffer();
  TeamFormatException? _err;

  static final _bad = RegExp('[\n\r\u0000]');

  void field(String key, String value) {
    if (_err == null && _bad.hasMatch(value)) _err = TeamFormatException('$key contains a newline or NUL');
    _b
      ..write(key)
      ..write('=')
      ..write(value)
      ..write('\n');
  }

  void check(bool ok, String msg) {
    if (_err == null && !ok) _err = TeamFormatException(msg);
  }

  DateTime? time(String key, String value) {
    DateTime? t;
    try {
      t = parseTeamTime(value);
    } on TeamFormatException catch (e) {
      _err ??= TeamFormatException('$key: ${e.message}');
    }
    field(key, value);
    return t;
  }

  Uint8List done() {
    if (_err != null) throw _err!;
    return utf8.encode(_b.toString());
  }
}

// JSON readers with Go zero-value semantics: a missing or null field is the
// zero value; a value of another JSON type is a format error.
String _str(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return '';
  if (v is String) return v;
  throw TeamFormatException('$k is not a string');
}

List<String> _strs(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return const [];
  if (v is! List) throw TeamFormatException('$k is not a list');
  return [
    for (final x in v)
      if (x == null) '' else if (x is String) x else throw TeamFormatException('$k has a non-string item'),
  ];
}

int _uint(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v == null) return 0;
  if (v is int && v >= 0) return v;
  throw TeamFormatException('$k is not an unsigned integer');
}

/// The signed head of one roster version.
class RosterStatement extends Statement {
  const RosterStatement({
    required this.team,
    required this.version,
    required this.prev,
    required this.body,
    required this.issuedAt,
  });

  factory RosterStatement.fromJson(Map<String, Object?> j) => RosterStatement(
    team: _str(j, 'team'),
    version: _uint(j, 'version'),
    prev: _str(j, 'prev'),
    body: _str(j, 'body'),
    issuedAt: _str(j, 'issued_at'),
  );

  final String team;
  final int version;

  /// Hex SHA-256 of the previous roster statement, [genesisPrev] for genesis.
  final String prev;

  /// Hex SHA-256 of the roster body bytes as stored.
  final String body;
  final String issuedAt;

  @override
  String get type => StatementType.roster;

  @override
  Uint8List bytes() {
    final w = _Builder(type);
    w.check(validTeamName(team), 'team "$team"');
    w.check(version >= 1, 'version must be >= 1');
    w.check(version == 1 && prev == genesisPrev || version > 1 && validHash(prev), 'prev "$prev" does not fit version $version');
    w.check(validHash(body), 'body hash "$body"');
    w.field('team', team);
    w.field('version', '$version');
    w.field('prev', prev);
    w.field('body', body);
    w.time('issued_at', issuedAt);
    return w.done();
  }

  @override
  Map<String, Object?> toJson() => {'team': team, 'version': version, 'prev': prev, 'body': body, 'issued_at': issuedAt};
}

/// A reviewer's answer to a cross ask.
class ReviewStatement extends Statement {
  const ReviewStatement({
    required this.team,
    required this.ask,
    required this.qhash,
    required this.reviewer,
    required this.decision,
    required this.text,
    required this.at,
    required this.expires,
  });

  factory ReviewStatement.fromJson(Map<String, Object?> j) => ReviewStatement(
    team: _str(j, 'team'),
    ask: _str(j, 'ask'),
    qhash: _str(j, 'qhash'),
    reviewer: _str(j, 'reviewer'),
    decision: _str(j, 'decision'),
    text: _str(j, 'text'),
    at: _str(j, 'at'),
    expires: _str(j, 'expires'),
  );

  final String team;
  final String ask;
  final String qhash;
  final String reviewer;

  /// approve | reject | changes
  final String decision;

  /// [textHash] of the reviewer text.
  final String text;
  final String at;
  final String expires;

  @override
  String get type => StatementType.review;

  @override
  Uint8List bytes() {
    final w = _Builder(type);
    w.check(validTeamName(team), 'team "$team"');
    w.check(ask.isNotEmpty, 'ask id is empty');
    w.check(validHash(qhash), 'qhash "$qhash"');
    w.check(validTeamUser(reviewer), 'reviewer "$reviewer"');
    w.check(decision == Decision.approve || decision == Decision.reject || decision == Decision.changes, 'review decision "$decision"');
    w.check(validHash(text), 'text hash "$text"');
    w.field('team', team);
    w.field('ask', ask);
    w.field('qhash', qhash);
    w.field('reviewer', reviewer);
    w.field('decision', decision);
    w.field('text', text);
    final a = w.time('at', at);
    final e = w.time('expires', expires);
    w.check(a != null && e != null && e.isAfter(a), 'expires is not after at');
    return w.done();
  }

  @override
  Map<String, Object?> toJson() => {
    'team': team,
    'ask': ask,
    'qhash': qhash,
    'reviewer': reviewer,
    'decision': decision,
    'text': text,
    'at': at,
    'expires': expires,
  };
}

/// The owner's decision over a review (or, with ask_outbound = owner_first,
/// over the bare question).
class ConfirmStatement extends Statement {
  const ConfirmStatement({
    required this.team,
    required this.ask,
    required this.qhash,
    required this.owner,
    required this.review,
    required this.decision,
    required this.text,
    required this.at,
  });

  factory ConfirmStatement.fromJson(Map<String, Object?> j) => ConfirmStatement(
    team: _str(j, 'team'),
    ask: _str(j, 'ask'),
    qhash: _str(j, 'qhash'),
    owner: _str(j, 'owner'),
    review: _str(j, 'review'),
    decision: _str(j, 'decision'),
    text: _str(j, 'text'),
    at: _str(j, 'at'),
  );

  final String team;
  final String ask;
  final String qhash;
  final String owner;

  /// Hex SHA-256 of the review statement bytes, or [preReview].
  final String review;

  /// Whether this is an owner_first pre-approval (Go `IsPre`).
  bool get isPre => review == preReview;

  /// confirm | reject
  final String decision;

  /// [textHash] of the owner's instruction ("" hashed when none).
  final String text;
  final String at;

  @override
  String get type => StatementType.confirm;

  @override
  Uint8List bytes() {
    final w = _Builder(type);
    w.check(validTeamName(team), 'team "$team"');
    w.check(ask.isNotEmpty, 'ask id is empty');
    w.check(validHash(qhash), 'qhash "$qhash"');
    w.check(validTeamUser(owner), 'owner "$owner"');
    w.check(validHash(review) || review == preReview, 'review hash "$review"');
    w.check(decision == Decision.confirm || decision == Decision.reject, 'confirm decision "$decision"');
    w.check(validHash(text), 'text hash "$text"');
    w.field('team', team);
    w.field('ask', ask);
    w.field('qhash', qhash);
    w.field('owner', owner);
    w.field('review', review);
    w.field('decision', decision);
    w.field('text', text);
    w.time('at', at);
    return w.done();
  }

  @override
  Map<String, Object?> toJson() => {
    'team': team,
    'ask': ask,
    'qhash': qhash,
    'owner': owner,
    'review': review,
    'decision': decision,
    'text': text,
    'at': at,
  };
}

/// A steward's or admin's forced release of a lease.
class ForceReleaseStatement extends Statement {
  const ForceReleaseStatement({required this.team, required this.resource, required this.lease, required this.by, required this.at});

  factory ForceReleaseStatement.fromJson(Map<String, Object?> j) => ForceReleaseStatement(
    team: _str(j, 'team'),
    resource: _str(j, 'resource'),
    lease: _str(j, 'lease'),
    by: _str(j, 'by'),
    at: _str(j, 'at'),
  );

  final String team;
  final String resource;
  final String lease;
  final String by;
  final String at;

  @override
  String get type => StatementType.forceRelease;

  @override
  Uint8List bytes() {
    final w = _Builder(type);
    w.check(validTeamName(team), 'team "$team"');
    w.check(validTeamName(resource), 'resource "$resource"');
    w.check(lease.isNotEmpty, 'lease id is empty');
    w.check(validTeamUser(by), 'by "$by"');
    w.field('team', team);
    w.field('resource', resource);
    w.field('lease', lease);
    w.field('by', by);
    w.time('at', at);
    return w.done();
  }

  @override
  Map<String, Object?> toJson() => {'team': team, 'resource': resource, 'lease': lease, 'by': by, 'at': at};
}

/// The fields an ask's qhash is computed from. [question] and [options] are
/// the raw texts: the statement carries their hashes. Never signed.
class AskStatement extends Statement {
  const AskStatement({
    required this.team,
    required this.ask,
    required this.from,
    required this.to,
    required this.question,
    this.options = const [],
    this.task = '',
    required this.created,
  });

  factory AskStatement.fromJson(Map<String, Object?> j) => AskStatement(
    team: _str(j, 'team'),
    ask: _str(j, 'ask'),
    from: _str(j, 'from'),
    to: _str(j, 'to'),
    question: _str(j, 'question'),
    options: _strs(j, 'options'),
    task: _str(j, 'task'),
    created: _str(j, 'created'),
  );

  final String team;
  final String ask;
  final String from;
  final String to;
  final String question;
  final List<String> options;
  final String task;
  final String created;

  @override
  String get type => StatementType.ask;

  /// An option may not contain a newline (the join would be ambiguous); the
  /// question text may.
  @override
  Uint8List bytes() {
    final w = _Builder(type);
    w.check(validTeamName(team), 'team "$team"');
    w.check(ask.isNotEmpty, 'ask id is empty');
    w.check(from.isNotEmpty, 'from is empty');
    w.check(to.isNotEmpty, 'to is empty');
    w.check(question.isNotEmpty, 'question is empty');
    for (final o in options) {
      w.check(o.isNotEmpty && !RegExp('[\n\r\u0000]').hasMatch(o), 'option "$o"');
    }
    w.field('team', team);
    w.field('ask', ask);
    w.field('from', from);
    w.field('to', to);
    w.field('question', textHash(question));
    w.field('options', optionsHash(options));
    w.field('task', task);
    w.time('created', created);
    return w.done();
  }

  /// Hex SHA-256 of the ask statement bytes.
  String qhash() => this.sha256Hex();

  @override
  Map<String, Object?> toJson() => {
    'team': team,
    'ask': ask,
    'from': from,
    'to': to,
    'question': question,
    if (options.isNotEmpty) 'options': options,
    if (task.isNotEmpty) 'task': task,
    'created': created,
  };
}

/// The qhash of an ask (hex SHA-256 of its statement bytes).
String askQhash({
  required String team,
  required String ask,
  required String from,
  required String to,
  required String question,
  List<String> options = const [],
  String task = '',
  required String created,
}) => AskStatement(team: team, ask: ask, from: from, to: to, question: question, options: options, task: task, created: created).qhash();

/// Group join modes (roster `groups[].join` and group_create's `join`).
abstract final class GroupJoin {
  /// Any eligible member joins at once (the default).
  static const open = 'open';

  /// A join waits for an owner's (or admin's) group_approve.
  static const approval = 'approval';

  /// Only the roster's members; self-joins have no effect.
  static const closed = 'closed';
}

/// Group limits (Go constants, design §18.12).
abstract final class GroupLimits {
  /// Groups per team, roster and ledger groups together.
  static const maxGroups = 128;

  /// Memberships plus pending requests of one user.
  static const maxGroupsPerUser = 32;

  /// Display name bytes.
  static const maxDisplay = 128;
  static const maxStatementsPerHour = 30;
  static const maxLedgerFetch = 1000;
  static const maxLedgerEntries = 65536;

  /// A new statement's `at` may be at most this far in the future...
  static const clockSkew = Duration(minutes: 5);

  /// ...and at most this old.
  static const maxAge = Duration(hours: 1);
}

/// Whether [s] fits a group display name: at most 128 bytes, no control
/// characters (Go `ValidGroupDisplay`).
bool validGroupDisplay(String s) => utf8.encode(s).length <= GroupLimits.maxDisplay && !s.runes.any((r) => r < 0x20 || r == 0x7f);

/// Whether [s] is a join mode ("" is not).
bool validJoinMode(String s) => s == GroupJoin.open || s == GroupJoin.approval || s == GroupJoin.closed;

/// Group statement types (design §18.3).
abstract final class GroupStatementType {
  static const create = 'group_create';
  static const join = 'group_join';
  static const leave = 'group_leave';
  static const approve = 'group_approve';

  static const all = [create, join, leave, approve];
}

/// group_approve decisions.
abstract final class GroupDecision {
  static const approve = 'approve';
  static const deny = 'deny';
}

/// One member-signed group ledger statement (Go `GroupStatement`). [type]
/// selects the lines, in canonical order:
///
///     group_create:  team user seq prev roster group display join at
///     group_join:    team user seq prev roster group at
///     group_leave:   team user seq prev roster group at
///     group_approve: team user seq prev roster group member request decision at
///
/// [user] is the signer; [seq] starts at 1 per user; [prev] is the hex
/// SHA-256 of the user's previous group statement ([genesisPrev] for seq 1);
/// [roster] is the roster version the signer saw. Fields that do not belong
/// to the type must be empty.
class GroupStatement extends Statement {
  const GroupStatement({
    required this.type,
    required this.team,
    required this.user,
    required this.seq,
    required this.prev,
    required this.roster,
    required this.group,
    this.display = '',
    this.join = '',
    this.member = '',
    this.request = '',
    this.decision = '',
    required this.at,
  });

  /// group_create: [display] may be empty; [join] is open | approval | closed.
  const GroupStatement.create({
    required this.team,
    required this.user,
    required this.seq,
    required this.prev,
    required this.roster,
    required this.group,
    this.display = '',
    this.join = GroupJoin.open,
    required this.at,
  }) : type = GroupStatementType.create,
       member = '',
       request = '',
       decision = '';

  const GroupStatement.join({
    required this.team,
    required this.user,
    required this.seq,
    required this.prev,
    required this.roster,
    required this.group,
    required this.at,
  }) : type = GroupStatementType.join,
       display = '',
       join = '',
       member = '',
       request = '',
       decision = '';

  const GroupStatement.leave({
    required this.team,
    required this.user,
    required this.seq,
    required this.prev,
    required this.roster,
    required this.group,
    required this.at,
  }) : type = GroupStatementType.leave,
       display = '',
       join = '',
       member = '',
       request = '',
       decision = '';

  /// group_approve: [request] is the `pending[].request` of [member]'s join.
  const GroupStatement.approve({
    required this.team,
    required this.user,
    required this.seq,
    required this.prev,
    required this.roster,
    required this.group,
    required this.member,
    required this.request,
    required this.decision,
    required this.at,
  }) : type = GroupStatementType.approve,
       display = '',
       join = '';

  factory GroupStatement.fromJson(Map<String, Object?> j) => GroupStatement(
    type: _str(j, 'type'),
    team: _str(j, 'team'),
    user: _str(j, 'user'),
    seq: _uint(j, 'seq'),
    prev: _str(j, 'prev'),
    roster: _uint(j, 'roster'),
    group: _str(j, 'group'),
    display: _str(j, 'display'),
    join: _str(j, 'join'),
    member: _str(j, 'member'),
    request: _str(j, 'request'),
    decision: _str(j, 'decision'),
    at: _str(j, 'at'),
  );

  @override
  final String type;
  final String team;
  final String user;
  final int seq;
  final String prev;
  final int roster;
  final String group;
  final String display;
  final String join;
  final String member;
  final String request;
  final String decision;
  final String at;

  @override
  Uint8List bytes() {
    if (!GroupStatementType.all.contains(type)) throw TeamFormatException('group statement type "$type"');
    final w = _Builder(type);
    w.check(validTeamName(team), 'team "$team"');
    w.check(validTeamUser(user), 'user "$user"');
    w.check(seq >= 1, 'seq must be >= 1');
    w.check(seq == 1 && prev == genesisPrev || seq > 1 && validHash(prev), 'prev "$prev" does not fit seq $seq');
    w.check(roster >= 1, 'roster must be >= 1');
    w.check(validTeamName(group), 'group "$group"');
    final create = type == GroupStatementType.create;
    final approve = type == GroupStatementType.approve;
    if (create) {
      w.check(validGroupDisplay(display), 'display');
      w.check(validJoinMode(join), 'join "$join"');
    } else {
      w.check(display.isEmpty && join.isEmpty, 'display/join only in group_create');
    }
    if (approve) {
      w.check(validTeamUser(member), 'member "$member"');
      w.check(validHash(request), 'request hash "$request"');
      w.check(decision == GroupDecision.approve || decision == GroupDecision.deny, 'decision "$decision"');
    } else {
      w.check(member.isEmpty && request.isEmpty && decision.isEmpty, 'member/request/decision only in group_approve');
    }
    w.field('team', team);
    w.field('user', user);
    w.field('seq', '$seq');
    w.field('prev', prev);
    w.field('roster', '$roster');
    w.field('group', group);
    if (create) {
      w.field('display', display);
      w.field('join', join);
    }
    if (approve) {
      w.field('member', member);
      w.field('request', request);
      w.field('decision', decision);
    }
    w.time('at', at);
    return w.done();
  }

  /// Hex SHA-256 of the statement bytes (the next statement's prev, a
  /// group_approve's request); "" when the statement is invalid.
  String get hash {
    try {
      return this.sha256Hex();
    } on TeamFormatException {
      return '';
    }
  }

  /// Checks the time at acceptance: not older than an hour, not more than 5
  /// minutes in the future (Go `CheckFresh`). Folding never checks it.
  void checkFresh(DateTime now) {
    final t = parseTeamTime(at);
    if (t.isAfter(now.add(GroupLimits.clockSkew)) || t.isBefore(now.subtract(GroupLimits.maxAge))) {
      throw TeamFormatException('at $at is outside the accepted window');
    }
  }

  /// The flat wire fields (Go JSON names; seq and roster are numbers; absent
  /// fields are left out).
  @override
  Map<String, Object?> toJson() => {
    'type': type,
    'team': team,
    'user': user,
    'seq': seq,
    'prev': prev,
    'roster': roster,
    'group': group,
    if (display.isNotEmpty) 'display': display,
    if (join.isNotEmpty) 'join': join,
    if (member.isNotEmpty) 'member': member,
    if (request.isNotEmpty) 'request': request,
    if (decision.isNotEmpty) 'decision': decision,
    'at': at,
  };
}

/// A signed group statement on the wire: `{type, team, user, seq, prev,
/// roster, group, display?, join?, member?, request?, decision?, at, kid,
/// sig}` (Go `SignedGroupStatement`).
typedef SignedGroupStatement = SignedStatement<GroupStatement>;

/// Parses a signed group statement wire object.
SignedGroupStatement signedGroupStatementFromJson(Map<String, Object?> j) => SignedStatement.fromJson(j, GroupStatement.fromJson);

/// One accepted group statement with its ledger position (Go `LedgerEntry`:
/// the wire object plus `lseq`, assigned by the hub in acceptance order).
class LedgerEntry {
  const LedgerEntry(this.lseq, this.signed);

  factory LedgerEntry.fromJson(Map<String, Object?> j) => LedgerEntry(_uint(j, 'lseq'), signedGroupStatementFromJson(j));

  final int lseq;
  final SignedGroupStatement signed;

  GroupStatement get statement => signed.statement;

  Map<String, Object?> toJson() => {'lseq': lseq, ...signed.toJson()};
}

/// Returns the SPKI DER of a key id; throws [TeamUnknownKidException] (or
/// another [TeamException]) when it cannot.
typedef PubResolver = Uint8List Function(String kid);

/// A statement with its signature: the wire object is the statement fields
/// plus `kid` and `sig` (base64url of the ES256 DER signature).
class SignedStatement<T extends Statement> {
  const SignedStatement(this.statement, {required this.kid, required this.sig});

  /// Parses a wire object with [parse] (e.g. `ReviewStatement.fromJson`).
  factory SignedStatement.fromJson(Map<String, Object?> j, T Function(Map<String, Object?>) parse) =>
      SignedStatement(parse(j), kid: _str(j, 'kid'), sig: _str(j, 'sig'));

  final T statement;
  final String kid;

  /// base64url (no padding) of the ES256 DER signature.
  final String sig;

  /// The wire object: statement fields + kid + sig.
  Map<String, Object?> toJson() => {...statement.toJson(), 'kid': kid, 'sig': sig};

  /// Rebuilds the bytes and checks the signature with the key [resolve]
  /// returns for [kid] (see [verifyStatement]).
  void verify(PubResolver resolve) => verifyStatement(statement, kid: kid, sig: sig, resolve: resolve);
}

/// Rebuilds [st]'s bytes and checks [sig] with the key [resolve] returns for
/// [kid]; the resolved key's id must equal the kid (Go `VerifyStatement`).
/// Throws [TeamFormatException], [TeamUnknownKidException],
/// [TeamKeyException], [TeamSignatureException] or what [resolve] throws.
void verifyStatement(Statement st, {required String kid, required String sig, required PubResolver resolve}) {
  final b = st.bytes();
  if (!validKid(kid)) throw TeamUnknownKidException('unknown key id "$kid"');
  final pub = resolve(kid);
  if (kidFromSpki(pub) != kid) throw TeamKeyException('key does not match kid $kid');
  final Uint8List der;
  try {
    der = b64urlDecode(sig);
  } on FormatException catch (e) {
    throw TeamSignatureException('signature: ${e.message}');
  }
  verifyEs256(spkiDer: pub, message: b, derSig: der);
}
