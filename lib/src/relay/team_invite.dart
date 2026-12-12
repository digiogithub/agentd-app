// Team invite links `agentd://team?v=1&u&r&k&i&c&t&g` (agentd
// `internal/team/invite.go`). The app only checks the link and shows what it
// names; the host's daemon redeems it (op team_join_link).

import '../core/contracts.dart';
import 'wire.dart';

final _teamName = RegExp(r'^[a-z0-9._-]{1,64}$');
final _genesis = RegExp(r'^[0-9a-f]{64}$');

/// Parses and validates a team invite (Go `ParseInvite`). [text] may be
/// pasted or scanned: surrounding text and terminal line wraps are tolerated
/// ([teamLinkCandidates]). Throws [InviteFormatError]; the message never
/// contains the link or its code.
TeamInvite parseTeamInvite(String text) {
  InviteFormatError? first;
  for (final c in teamLinkCandidates(text)) {
    try {
      return _parseStrict(c);
    } on InviteFormatError catch (e) {
      first ??= e;
    }
  }
  throw first ?? const InviteFormatError('team invite: not an agentd team link');
}

TeamInvite _parseStrict(String link) {
  final Map<String, List<String>> all;
  try {
    all = Uri.parse(link).queryParametersAll;
  } on FormatException {
    throw const InviteFormatError('team invite: bad query');
  } on ArgumentError {
    throw const InviteFormatError('team invite: bad query');
  }
  // A repeated field could show one team here and join another one there.
  if (all.values.any((v) => v.length != 1)) throw const InviteFormatError('team invite: repeated field');
  String q(String k) => all[k]?.single ?? '';
  if (q('v') != '1') throw const InviteFormatError('team invite: unsupported version');
  final relayUrl = q('u');
  checkRelayUrl(relayUrl);
  if (!validRoute(q('r'))) throw const InviteFormatError('team invite: bad route');
  if (!_isKey(q('k'))) throw const InviteFormatError('team invite: bad hub key');
  if (!_isKey(q('c'))) throw const InviteFormatError('team invite: bad code');
  if (!validInviteId(q('i'))) throw const InviteFormatError('team invite: bad invite id');
  if (!_teamName.hasMatch(q('t'))) throw const InviteFormatError('team invite: bad team name');
  final genesis = q('g');
  if (genesis.isNotEmpty && !_genesis.hasMatch(genesis)) throw const InviteFormatError('team invite: bad genesis hash');
  return TeamInvite(link: link, team: q('t'), relayUrl: relayUrl, hubRoute: q('r'), bootstrap: genesis.isEmpty);
}

bool _isKey(String s) {
  try {
    return unb64url(s).length == 32;
  } on FormatException {
    return false;
  }
}
