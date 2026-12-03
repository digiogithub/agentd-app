// Typed errors of the team core. They mirror the Go sentinel errors of
// agentd internal/team so callers can tell a fork from a stale push.

/// Base of every team core error.
sealed class TeamException implements Exception {
  const TeamException(this.message);

  /// Human readable detail (never carries keys or signatures).
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// A statement (or one of its fields) is malformed: Go `ErrBadStatement`.
class TeamFormatException extends TeamException {
  const TeamFormatException(super.message);
}

/// A public key is not a canonical P-256 SPKI DER: Go `ErrBadKey`.
class TeamKeyException extends TeamException {
  const TeamKeyException(super.message);
}

/// A signature does not verify (or is not a valid DER / base64url value):
/// Go `ErrBadSignature`.
class TeamSignatureException extends TeamException {
  const TeamSignatureException(super.message);
}

/// The key id is malformed or unknown to the resolver: Go `ErrUnknownKID`.
class TeamUnknownKidException extends TeamException {
  const TeamUnknownKidException(super.message);
}

/// Roster error kinds, one per Go roster sentinel.
enum RosterErrorKind {
  /// Go `ErrBadRoster`: the body does not parse or validate.
  badRoster,

  /// Go `ErrBodyMismatch`: body hash, team or version differ from the statement.
  bodyMismatch,

  /// Go `ErrNotAdmin`: not signed by an admin device of the right version.
  notAdmin,

  /// Go `ErrGenesis`: not the expected genesis.
  genesis,

  /// Go `ErrRosterOlder`: older than the head.
  older,

  /// Go `ErrRosterEqual`: already the head.
  equal,

  /// Go `ErrRosterFork`: another version at the same height, or wrong prev/team.
  fork,

  /// Go `ErrRosterGap`: skips the next version.
  gap,
}

/// A roster body or chain error.
class RosterException extends TeamException {
  const RosterException(this.kind, super.message);

  final RosterErrorKind kind;

  @override
  String toString() => 'RosterException(${kind.name}): $message';
}

/// Group error kinds (design §18.12), one per Go group sentinel.
enum GroupErrorKind {
  /// Go `ErrBadStatement` / `ErrGroupLimit`: malformed statement, `at` outside
  /// the window, a group limit (code `invalid`).
  invalid,

  /// Go `ErrLedgerStale`: seq/prev are not the signer's chain head; re-read
  /// and sign again (code `conflict`).
  stale,

  /// Go `ErrGroupConflict`: no effect in the current state (code `conflict`).
  conflict,

  /// Go `ErrGroupNotFound` (code `not_found`).
  notFound,

  /// Go `ErrGroupDenied`, `ErrLedgerChain`, a key of another user or a bad
  /// signature (code `forbidden`).
  forbidden,
}

/// A group statement refused by [GroupState.check] or a ledger entry that
/// breaks its chain.
class GroupException extends TeamException {
  const GroupException(this.kind, super.message);

  final GroupErrorKind kind;

  /// The daemon/hub error code: invalid | conflict | not_found | forbidden.
  String get code => switch (kind) {
    GroupErrorKind.invalid => 'invalid',
    GroupErrorKind.stale || GroupErrorKind.conflict => 'conflict',
    GroupErrorKind.notFound => 'not_found',
    GroupErrorKind.forbidden => 'forbidden',
  };

  @override
  String toString() => 'GroupException(${kind.name}): $message';
}
