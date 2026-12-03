import 'dart:convert';

import 'package:agentd_app/src/team/team.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

AskStatement sampleAsk({String question = 'May I add an index on users(email)?\nIt locks for ~2s.', List<String> options = const ['yes', 'no'], String task = 't3', String to = 'area:db'}) =>
    AskStatement(team: 'acme', ask: 'a17', from: 'ana/claude@api', to: to, question: question, options: options, task: task, created: '2026-12-02T10:00:00Z');

ReviewStatement review({String ask = 'a1', String decision = Decision.approve, String? text, String reviewer = 'beto', String at = '2026-12-02T10:00:00Z', String expires = '2026-12-03T10:00:00Z'}) =>
    ReviewStatement(team: 'acme', ask: ask, qhash: h64, reviewer: reviewer, decision: decision, text: text ?? textHash(''), at: at, expires: expires);

ConfirmStatement confirm({String decision = Decision.confirm, String review = ''}) => ConfirmStatement(
  team: 'acme',
  ask: 'a1',
  qhash: h64,
  owner: 'ana',
  review: review.isEmpty ? h64 : review,
  decision: decision,
  text: textHash(''),
  at: '2026-12-02T10:00:00Z',
);

RosterStatement roster({String team = 'acme', int version = 2, String? prev, String? body}) =>
    RosterStatement(team: team, version: version, prev: prev ?? h64, body: body ?? h64, issuedAt: '2026-12-02T10:00:00Z');

void main() {
  test('exact bytes', () {
    final ask = sampleAsk();
    expect(
      utf8.decode(ask.bytes()),
      'agentd-team/1 ask\nteam=acme\nask=a17\nfrom=ana/claude@api\nto=area:db\nquestion=${textHash(ask.question)}'
      '\noptions=${textHash('yes\nno')}\ntask=t3\ncreated=2026-12-02T10:00:00Z\n',
    );
    final bare = sampleAsk(options: const [], task: '');
    expect(utf8.decode(bare.bytes()), contains('\noptions=${textHash('')}\ntask=\n'));
    expect(bare.toJson().containsKey('options'), isFalse);
    expect(bare.toJson().containsKey('task'), isFalse);
    const fr = ForceReleaseStatement(team: 'acme', resource: 'staging-db', lease: 'l9', by: 'ana', at: '2026-12-02T10:00:00Z');
    expect(utf8.decode(fr.bytes()), 'agentd-team/1 force_release\nteam=acme\nresource=staging-db\nlease=l9\nby=ana\nat=2026-12-02T10:00:00Z\n');
    final r = roster(version: 1, prev: '-');
    expect(utf8.decode(r.bytes()), 'agentd-team/1 roster\nteam=acme\nversion=1\nprev=-\nbody=$h64\nissued_at=2026-12-02T10:00:00Z\n');
  });

  test('hash helpers', () {
    expect(textHash(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(optionsHash(const []), textHash(''));
    expect(optionsHash(const ['a', 'b']), textHash('a\nb'));
    expect(textHash('ñ'), sha256Hex(utf8.encode('ñ')));
  });

  final cases = <String, (Statement, bool)>{
    'review ok': (review(), true),
    'review changes': (review(decision: Decision.changes), true),
    'review bad decision': (review(decision: 'confirm'), false),
    'review newline': (review(ask: 'a\n1'), false),
    'review cr': (review(ask: 'a\r1'), false),
    'review nul': (review(ask: 'a\u00001'), false),
    'review empty ask': (review(ask: ''), false),
    'review text not hash': (review(text: 'hello'), false),
    'review expires before at': (review(expires: '2026-12-02T10:00:00Z'), false),
    'review fractional': (review(at: '2026-12-02T10:00:00.5Z'), false),
    'review offset': (review(at: '2026-12-02T11:00:00+01:00'), false),
    'review lowercase z': (review(at: '2026-12-02t10:00:00z'), false),
    'review bad user': (review(reviewer: 'Beto'), false),
    'confirm ok': (confirm(), true),
    'confirm reject': (confirm(decision: Decision.reject), true),
    'confirm approve': (confirm(decision: Decision.approve), false),
    'confirm empty review': (
      const ConfirmStatement(team: 'acme', ask: 'a1', qhash: '', owner: 'ana', review: '', decision: 'confirm', text: '', at: ''),
      false,
    ),
    'confirm pre-approval': (confirm(review: preReview), true),
    'confirm review not hash': (confirm(review: 'x'), false),
    'confirm review upper hex': (confirm(review: h64.toUpperCase()), false),
    'roster ok': (roster(), true),
    'roster genesis prev hash': (roster(version: 1), false),
    'roster v2 prev dash': (roster(prev: '-'), false),
    'roster v0': (roster(version: 0, prev: '-'), false),
    'roster upper hex': (roster(body: h64.toUpperCase()), false),
    'roster bad team': (roster(team: 'Acme'), false),
    'ask option newline': (sampleAsk(options: const ['a\nb']), false),
    'ask empty option': (sampleAsk(options: const ['']), false),
    'ask empty question': (sampleAsk(question: ''), false),
    'ask task newline': (sampleAsk(task: 't\n'), false),
    'force bad resource': (const ForceReleaseStatement(team: 'acme', resource: 'DB', lease: 'l', by: 'ana', at: '2026-12-02T10:00:00Z'), false),
    'force empty lease': (const ForceReleaseStatement(team: 'acme', resource: 'db', lease: '', by: 'ana', at: '2026-12-02T10:00:00Z'), false),
  };
  for (final e in cases.entries) {
    test('validation: ${e.key}', () {
      final (st, ok) = e.value;
      if (ok) {
        st.validate();
      } else {
        expect(st.validate, throwsA(isA<TeamFormatException>()));
      }
    });
  }

  test('owner_first pre-approval confirm', () {
    final pre = confirm(review: preReview);
    expect(pre.isPre, isTrue);
    expect(confirm().isPre, isFalse);
    expect(utf8.decode(pre.bytes()), contains('\nreview=-\n'));
    expect(ConfirmStatement.fromJson(pre.toJson()).isPre, isTrue);
  });

  test('qhash binds the question', () {
    final h1 = sampleAsk().qhash();
    for (final other in [
      sampleAsk(question: 'May I add an index on users(email)?\nIt locks for ~2s.!'),
      sampleAsk(options: const ['yes']),
      sampleAsk(options: const ['yes ', 'no']),
      sampleAsk(task: ''),
      sampleAsk(to: '@beto'),
    ]) {
      expect(other.qhash(), isNot(h1));
    }
  });

  test('times: strict layout', () {
    expect(parseTeamTime('2026-12-02T10:00:00Z'), DateTime.utc(2026, 12, 2, 10));
    expect(formatTeamTime(DateTime.utc(2026, 1, 2, 3, 4, 5, 678)), '2026-01-02T03:04:05Z');
    expect(formatTeamTime(DateTime.utc(2026, 1, 2, 3, 4, 5).toLocal()), '2026-01-02T03:04:05Z');
    for (final bad in [
      '',
      '2026-12-02T10:00:00',
      '2026-12-02T10:00:00.000Z',
      '2026-12-02T10:00:00+00:00',
      '2026-12-02 10:00:00Z',
      '2026-02-30T10:00:00Z',
      '2026-13-01T10:00:00Z',
      '2026-12-02T24:00:00Z',
      '2026-12-02T10:60:00Z',
      '2026-12-02T10:00:60Z',
      '2026-12-2T10:00:00Z',
    ]) {
      expect(() => parseTeamTime(bad), throwsA(isA<TeamFormatException>()), reason: bad);
    }
  });

  test('base64url is strict', () {
    expect(() => b64urlDecode('AA=='), throwsFormatException);
    expect(() => b64urlDecode('AB'), throwsFormatException); // non-zero trailing bits
    expect(() => b64urlDecode('A+/A'), throwsFormatException); // standard alphabet
    expect(() => b64urlDecode('A'), throwsFormatException);
    expect(b64urlDecode(b64urlEncode([0xfb, 0xff])), [0xfb, 0xff]);
    expect(b64urlEncode([0xfb, 0xff]), '-_8');
    expect(b64urlDecode(''), isEmpty);
  });

  test('durations', () {
    expect(parseTeamDuration('90m'), const Duration(minutes: 90));
    expect(parseTeamDuration('30d'), const Duration(hours: 720));
    expect(parseTeamDuration('1d12h'), const Duration(hours: 36));
    expect(parseTeamDuration('1.5h'), const Duration(minutes: 90));
    expect(parseTeamDurationNanos('0'), 0);
    expect(parseTeamDurationNanos('-1h'), lessThan(0));
    for (final bad in ['', 'd', '1x', '99999d', '1d1', 'soon', '1', '.h', '1h-']) {
      expect(() => parseTeamDuration(bad), throwsFormatException, reason: bad);
    }
  });

  test('signed statement wire object and fromJson', () async {
    final f = Fixture();
    final rv = review(text: textHash('ok, at night'));
    final signed = await signStatement(f.beto, rv);
    final j = signed.toJson();
    expect(j['reviewer'], 'beto');
    expect(j['kid'], (await f.beto.current())!.kid);
    final back = SignedStatement.fromJson(jsonDecode(jsonEncode(j)) as Map<String, Object?>, ReviewStatement.fromJson);
    final body = await f.body(1, withBeto: true);
    back.verify(body.resolver());
    // Wrong JSON types are format errors.
    expect(() => ReviewStatement.fromJson({'team': 1}), throwsA(isA<TeamFormatException>()));
    expect(() => RosterStatement.fromJson({'version': '2'}), throwsA(isA<TeamFormatException>()));
    expect(() => RosterStatement.fromJson({'version': -1}), throwsA(isA<TeamFormatException>()));
  });

  test('verifyStatement refusals', () async {
    final f = Fixture();
    final resolve = (await f.body(1, withBeto: true)).resolver();
    final rv = review(text: textHash('ok'));
    final sig = await signStatement(f.beto, rv);
    sig.verify(resolve);
    // Tampered fields.
    expect(
      () => SignedStatement(review(text: textHash('ok'), decision: Decision.reject), kid: sig.kid, sig: sig.sig).verify(resolve),
      throwsA(isA<TeamSignatureException>()),
    );
    // Eve is not in the roster.
    final eve = await signStatement(f.eve, rv);
    expect(() => eve.verify(resolve), throwsA(isA<TeamUnknownKidException>()));
    // Eve's signature under beto's kid.
    expect(() => SignedStatement(rv, kid: sig.kid, sig: eve.sig).verify(resolve), throwsA(isA<TeamSignatureException>()));
    // A resolver returning a key whose id is not the kid.
    final eveSpki = (await f.eve.current())!.spki;
    expect(() => sig.verify((_) => eveSpki), throwsA(isA<TeamKeyException>()));
    expect(() => SignedStatement(rv, kid: sig.kid, sig: '!!').verify(resolve), throwsA(isA<TeamSignatureException>()));
    expect(() => SignedStatement(rv, kid: 'nope', sig: sig.sig).verify(resolve), throwsA(isA<TeamUnknownKidException>()));
    // Statement errors come first.
    expect(() => SignedStatement(review(ask: ''), kid: sig.kid, sig: sig.sig).verify(resolve), throwsA(isA<TeamFormatException>()));
  });
}
