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
