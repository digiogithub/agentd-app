import 'dart:convert';
import 'dart:typed_data';

import 'package:agentd_app/src/team/team.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  test('kid shape and value', () async {
    final info = (await testKey('a').current())!;
    expect(validKid(info.kid), isTrue);
    expect(info.kid, hasLength(kidLength));
    // Independent check: lowercase base32 of SHA-256(SPKI), first 16 chars.
    final sum = sha256(info.spki);
    const alpha = 'abcdefghijklmnopqrstuvwxyz234567';
    final bits = sum.take(10).map((b) => b.toRadixString(2).padLeft(8, '0')).join();
    final want = 'k${[for (var i = 0; i < 80; i += 5) alpha[int.parse(bits.substring(i, i + 5), radix: 2)]].join()}';
    expect(info.kid, want);
    for (final bad in ['', 'x${info.kid.substring(1)}', info.kid.substring(0, 16), '${info.kid}a', 'kAAAAAAAAAAAAAAAA', 'k0000000000000000']) {
      expect(validKid(bad), isFalse, reason: bad);
    }
  });

  test('sign and verify', () async {
    final k = testKey('a');
    final spki = (await k.current())!.spki;
    final msg = utf8.encode('agentd-team/1 test\n');
    final sig = await k.sign(msg);
    verifyEs256(spkiDer: spki, message: msg, derSig: sig);
    // Randomized: two signatures differ, both verify.
    final sig2 = await k.sign(msg);
    expect(sig2, isNot(sig));
    verifyEs256(spkiDer: spki, message: msg, derSig: sig2);
    expect(() => verifyEs256(spkiDer: spki, message: Uint8List.fromList([...msg, 0x78]), derSig: sig), throwsA(isA<TeamSignatureException>()));
    final other = (await testKey('other').current())!.spki;
    expect(() => verifyEs256(spkiDer: other, message: msg, derSig: sig), throwsA(isA<TeamSignatureException>()));
    expect(() => verifyEs256(spkiDer: spki, message: msg, derSig: Uint8List.fromList([0x30, 0x01])), throwsA(isA<TeamSignatureException>()));
    // Trailing data after the DER signature.
    expect(() => verifyEs256(spkiDer: spki, message: msg, derSig: Uint8List.fromList([...sig, 0])), throwsA(isA<TeamSignatureException>()));
  });

  test('strict DER signatures', () {
    final r = BigInt.parse('80' * 32, radix: 16);
    final der = encodeDerSignature(r, BigInt.one);
    expect(parseDerSignature(der), (r, BigInt.one));
    // Non-minimal integer (leading zero not needed).
    expect(parseDerSignature(Uint8List.fromList([0x30, 0x07, 0x02, 0x02, 0x00, 0x01, 0x02, 0x01, 0x01])), isNull);
    // Negative integer.
    expect(parseDerSignature(Uint8List.fromList([0x30, 0x06, 0x02, 0x01, 0x81, 0x02, 0x01, 0x01])), isNull);
    // Long-form length that is not minimal.
    expect(parseDerSignature(Uint8List.fromList([0x30, 0x81, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01])), isNull);
    // Wrong outer length.
    expect(parseDerSignature(Uint8List.fromList([0x30, 0x07, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01])), isNull);
    expect(parseDerSignature(Uint8List.fromList([0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01])), (BigInt.one, BigInt.one));
  });

  test('SPKI parsing refuses anything but canonical P-256', () async {
    final good = (await testKey('a').current())!.spki;
    parseP256Spki(good);
    final notOnCurve = Uint8List.fromList(good)..[good.length - 1] ^= 1;
    final compressedTag = Uint8List.fromList(good)..[p256SpkiPrefix.length] = 0x02;
    final otherCurve = Uint8List.fromList(good)..[25] ^= 1; // the curve OID's last byte
    for (final e in {
      'empty': Uint8List(0),
      'garbage': utf8.encode('not der'),
      'trailing': Uint8List.fromList([...good, 0]),
      'truncate': Uint8List.sublistView(good, 0, good.length - 1),
      'not on curve': notOnCurve,
      'compressed tag': compressedTag,
      'other curve oid': otherCurve,
    }.entries) {
      expect(() => parseP256Spki(e.value), throwsA(isA<TeamKeyException>()), reason: e.key);
    }
    // iOS wrapping of the raw X9.63 point.
    expect(spkiFromX963(Uint8List.sublistView(good, p256SpkiPrefix.length)), good);
    expect(() => spkiFromX963(Uint8List(65)), throwsA(isA<TeamKeyException>()));
    expect(() => spkiFromX963(Uint8List(64)), throwsA(isA<TeamKeyException>()));
  });
}
