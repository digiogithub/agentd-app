// Interop proof: the Dart team core reproduces the Go statement vectors
// (agentd internal/team/testdata/statements.json, copied here): keys and kids,
// statement bytes and hashes, signatures that verify and ones that must not,
// and the roster chain with a rejected version.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentd_app/src/team/team.dart';
import 'package:flutter_test/flutter_test.dart';

Statement _parse(String type, Map<String, Object?> j) => switch (type) {
  StatementType.ask => AskStatement.fromJson(j),
  StatementType.review => ReviewStatement.fromJson(j),
  StatementType.confirm => ConfirmStatement.fromJson(j),
  StatementType.forceRelease => ForceReleaseStatement.fromJson(j),
  StatementType.roster => RosterStatement.fromJson(j),
  GroupStatementType.create || GroupStatementType.join || GroupStatementType.leave || GroupStatementType.approve => GroupStatement.fromJson(j),
  _ => throw StateError('unknown type $type'),
};

void main() {
  final vf = jsonDecode(File('test/team/testdata/statements.json').readAsStringSync()) as Map<String, Object?>;
  final keys = (vf['keys'] as List).cast<Map<String, Object?>>();
  final statements = (vf['statements'] as List).cast<Map<String, Object?>>();
  final invalid = (vf['invalid_signatures'] as List).cast<Map<String, Object?>>();
  final chain = vf['roster_chain'] as Map<String, Object?>;
  final versions = (chain['versions'] as List).cast<Map<String, Object?>>();
  final rejected = (chain['rejected'] as List).cast<Map<String, Object?>>();

  final pubs = <String, Uint8List>{};
  for (final k in keys) {
    pubs[k['kid'] as String] = b64urlDecode(k['spki_der_b64url'] as String);
  }
  Uint8List resolve(String kid) => pubs[kid] ?? (throw TeamUnknownKidException(kid));

  test('the fixture has every section', () {
    expect(vf['time_layout'], teamTimeLayout);
    expect(keys, hasLength(5));
    expect(statements.map((s) => s['type']).toSet(), {
      'ask',
      'review',
      'confirm',
      'force_release',
      'group_create',
      'group_join',
      'group_leave',
      'group_approve',
    });
    expect(vf['group_ledger'], isA<Map<String, Object?>>());
    expect(invalid, isNotEmpty);
    expect(versions, hasLength(2));
    expect(rejected, isNotEmpty);
  });

  group('keys', () {
    for (final k in keys) {
      test(k['name'] as String, () async {
        final spki = b64urlDecode(k['spki_der_b64url'] as String);
        expect(kidFromSpki(spki), k['kid']);
        parseP256Spki(spki);
        // The test scalar rebuilds the same public key.
        final sk = SoftwareDeviceKey(privateScalar: hexDecode(k['private_scalar_hex'] as String));
        final info = (await sk.current())!;
        expect(info.spki, spki);
        expect(info.kid, k['kid']);
        // spkiFromX963 wraps the 65-byte point back into the same SPKI.
        expect(spkiFromX963(Uint8List.sublistView(spki, p256SpkiPrefix.length)), spki);
      });
    }
  });

  group('statements', () {
    for (final v in statements) {
      test(v['name'] as String, () {
        final st = _parse(v['type'] as String, (v['fields'] as Map).cast<String, Object?>());
        final b = st.bytes();
        expect(utf8.decode(b), v['statement']);
        expect(hexEncode(b), v['statement_hex']);
        expect(st.sha256Hex(), v['statement_sha256']);
        if (v['qhash'] != null) {
          expect((st as AskStatement).qhash(), v['qhash']);
          expect(
            askQhash(
              team: st.team,
              ask: st.ask,
              from: st.from,
              to: st.to,
              question: st.question,
              options: st.options,
              task: st.task,
              created: st.created,
            ),
            v['qhash'],
          );
        }
        // Fields round trip with the Go JSON names.
        expect(jsonEncode(st.toJson()), jsonEncode(v['fields']));
        final wire = v['wire'] as Map<String, Object?>?;
        if (wire != null) {
          final signed = SignedStatement.fromJson(wire, (j) => _parse(v['type'] as String, j));
          signed.verify(resolve);
          expect(jsonEncode(signed.toJson()), jsonEncode(wire));
          final signer = keys.firstWhere((k) => k['name'] == v['signer']);
          expect(signed.kid, signer['kid']);
        }
      });
    }

    test('deterministic Dart signatures equal the RFC 6979 vector signatures', () async {
      for (final v in statements.where((s) => s['wire'] != null)) {
        final signer = keys.firstWhere((k) => k['name'] == v['signer']);
        final sk = SoftwareDeviceKey(privateScalar: hexDecode(signer['private_scalar_hex'] as String), deterministic: true);
        final st = _parse(v['type'] as String, (v['fields'] as Map).cast<String, Object?>());
        final signed = await signStatement(sk, st);
        expect(signed.sig, (v['wire'] as Map)['sig'], reason: v['name'] as String);
      }
    });
  });

  group('invalid signatures are refused', () {
    for (final v in invalid) {
      test(v['name'] as String, () {
        final wire = (v['wire'] as Map).cast<String, Object?>();
        final signed = SignedStatement.fromJson(wire, (j) => _parse(v['type'] as String, j));
        final matcher = switch (v['reason']) {
          'bad_signature' => throwsA(isA<TeamSignatureException>()),
          'bad_statement' => throwsA(isA<TeamFormatException>()),
          _ => throwsA(isA<TeamException>()),
        };
        expect(() => signed.verify(resolve), matcher);
      });
    }
  });

  group('roster chain', () {
    test('versions are accepted in order from the genesis hash; rejected ones are refused', () {
      RosterChain? c;
      for (final v in versions) {
        final body = b64urlDecode(v['body_b64url'] as String);
        expect(utf8.decode(body), v['body']);
        expect(sha256Hex(body), v['body_sha256']);
        final signed = SignedStatement.fromJson((v['wire'] as Map).cast<String, Object?>(), RosterStatement.fromJson);
        expect(utf8.decode(signed.statement.bytes()), v['statement']);
        if (c == null) {
          c = RosterChain.genesis(signed, body, chain['genesis_hash'] as String);
          expect(c.head.hash, chain['genesis_hash']);
        } else {
          c.accept(signed, body);
        }
        expect(c.head.hash, v['statement_sha256']);
        expect(c.head.version, v['version']);
        // The same through RosterUpdate on the wire.
        final upd = RosterUpdate.fromJson({'statement': v['wire'], 'body': v['body_b64url']});
        expect(upd.body, body);
        expect(jsonEncode(upd.toJson()), jsonEncode({'statement': v['wire'], 'body': v['body_b64url']}));
      }
      final head = c!.head;
      for (final v in rejected) {
        final body = b64urlDecode(v['body_b64url'] as String);
        final signed = SignedStatement.fromJson((v['wire'] as Map).cast<String, Object?>(), RosterStatement.fromJson);
        expect(
          () => c!.accept(signed, body),
          throwsA(isA<RosterException>().having((e) => e.kind, 'kind', RosterErrorKind.notAdmin)),
        );
        expect(c.head, same(head));
      }
    });
  });

  group('group ledger', () {
    final gl = vf['group_ledger'] as Map<String, Object?>;
    final body = RosterBody.parse(utf8.encode(gl['roster_body'] as String));
    final entries = [for (final v in (gl['entries'] as List).cast<Map<String, Object?>>()) LedgerEntry.fromJson((v['entry'] as Map).cast<String, Object?>())];
    final expectedGroups = jsonEncode(gl['expected_groups']);
    final expectedSelf = (gl['expected_self'] as Map).cast<String, Object?>();

    void expectState(GroupState s, String name) {
      expect(s.problems, isEmpty, reason: name);
      expect(jsonEncode([for (final g in s.groups()) g.toJson()]), expectedGroups, reason: name);
      // The parsed form round trips too.
      expect(jsonEncode([for (final g in (gl['expected_groups'] as List)) GroupInfo.fromJson((g as Map).cast<String, Object?>()).toJson()]), expectedGroups);
      for (final MapEntry(:key, :value) in expectedSelf.entries) {
        expect(jsonEncode(s.selfOf(key).toJson()), jsonEncode(value), reason: '$name self $key');
        expect(jsonEncode(GroupsSelf.fromJson((value as Map).cast<String, Object?>()).toJson()), jsonEncode(value));
      }
    }

    test('the roster body parses and round trips byte-identically', () {
      expect(body.team, gl['team']);
      expect(body.version, gl['roster_version']);
      expect(jsonEncode(body.toJson()), gl['roster_body']);
    });

    test('entries round trip on the wire', () {
      for (final v in (gl['entries'] as List).cast<Map<String, Object?>>()) {
        expect(jsonEncode(LedgerEntry.fromJson((v['entry'] as Map).cast<String, Object?>()).toJson()), jsonEncode(v['entry']));
      }
    });

    test('incremental append produces each state, then expected groups and self', () {
      final s = GroupState.fold(body);
      final vs = (gl['entries'] as List).cast<Map<String, Object?>>();
      for (var i = 0; i < entries.length; i++) {
        expect(s.append(entries[i]), vs[i]['state'], reason: vs[i]['name'] as String);
      }
      expect(s.lseq, entries.last.lseq);
      expectState(s, 'incremental');
    });

    test('one fold equals the expected state', () {
      final s = GroupState.fold(body, entries);
      expect(s.lseq, entries.last.lseq);
      expectState(s, 'fold');
    });

    test('every refused statement is refused with its code', () {
      final incremental = GroupState.fold(body);
      for (final e in entries) {
        incremental.append(e);
      }
      for (final s in [GroupState.fold(body, entries), incremental]) {
        for (final v in (gl['refused'] as List).cast<Map<String, Object?>>()) {
          final st = signedGroupStatementFromJson((v['statement'] as Map).cast<String, Object?>());
          // The signature itself is valid: the refusal is about the state.
          st.verify(body.resolver());
          expect(
            () => s.check(st),
            throwsA(isA<GroupException>().having((e) => e.code, 'code', v['code'])),
            reason: v['name'] as String,
          );
        }
      }
    });
  });
}
