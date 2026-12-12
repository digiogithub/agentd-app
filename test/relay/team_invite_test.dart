// Team invite links: the rules of agentd `internal/team/invite.go`.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/relay/team_invite.dart';
import 'package:agentd_app/src/relay/wire.dart';
import 'package:flutter_test/flutter_test.dart';

const _code = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE';

String _link({String u = 'https%3A%2F%2Frelay.example%3A8443', String r = 'abcdefghijklmnopqrstuvwx27', String k = _code, String i = '0123456789abcdef', String c = _code, String t = 'acme', String? g, String v = '1'}) =>
    'agentd://team?v=$v&u=$u&r=$r&k=$k&i=$i&c=$c&t=$t${g == null ? '' : '&g=$g'}';

void main() {
  test('a member invite and a bootstrap invite', () {
    final m = parseTeamInvite(_link(g: 'a' * 64));
    expect((m.team, m.relayUrl, m.bootstrap, m.hubLabel), ('acme', 'https://relay.example:8443', false, 'relay.example:8443 · abcdef…'));
    expect(m.link, _link(g: 'a' * 64));
    expect(parseTeamInvite(_link()).bootstrap, isTrue);
  });

  test('text around it and terminal line wraps', () {
    final l = _link();
    expect(parseTeamInvite('Link:  ${l.substring(0, 70)}\n${l.substring(70)}\nExpires: 1h').link, l);
    expect(teamLinkCandidates('agentd://relay?v=1'), isEmpty);
    expect(relayLinkCandidates(l), isEmpty);
  });

  test('malformed links are refused without quoting the code', () {
    for (final bad in [
      '',
      'https://example.com',
      _link(v: '2'),
      _link(u: 'http%3A%2F%2Frelay.example'),
      _link(r: 'short'),
      _link(k: 'AAAA'),
      _link(c: 'AAAA'),
      _link(i: 'XYZ'),
      _link(t: 'Not%20Valid'),
      _link(t: ''),
      _link(g: 'abc'),
      '${_link()}&t=other',
    ]) {
      expect(() => parseTeamInvite(bad), throwsA(isA<InviteFormatError>().having((e) => e.message, 'message', isNot(contains(_code)))), reason: bad);
    }
  });
}
