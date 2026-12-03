// ES256 device keys of team channels (design team-channels.md §4): P-256
// SPKI DER, key ids and DER signature verification. Mirrors agentd
// internal/team/keys.go.

import 'dart:typed_data';

import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/ecc/curves/secp256r1.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';
import 'package:pointycastle/api.dart' show PublicKeyParameter;

import 'codec.dart';
import 'errors.dart';

/// Length of a key id: "k" + 16 base32 characters.
const int kidLength = 17;

/// The fixed DER prefix of a P-256 SubjectPublicKeyInfo with an uncompressed
/// point: SEQUENCE { SEQUENCE { id-ecPublicKey, prime256v1 }, BIT STRING (66) }.
final Uint8List p256SpkiPrefix = hexDecode('3059301306072a8648ce3d020106082a8648ce3d030107034200');

/// Length of a canonical P-256 SPKI DER (prefix + 65-byte X9.63 point).
const int p256SpkiLength = 91;

final _p = BigInt.parse('ffffffff00000001000000000000000000000000ffffffffffffffffffffffff', radix: 16);
final _b = BigInt.parse('5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b', radix: 16);

/// The secp256r1 domain parameters.
final ECDomainParameters p256 = ECCurve_secp256r1();

const _b32 = 'abcdefghijklmnopqrstuvwxyz234567';

/// Key id of a device key: "k" + the first 16 characters of the lowercase,
/// unpadded base32 of SHA-256(SPKI DER) (Go `KeyID`).
String kidFromSpki(Uint8List spkiDer) {
  final sum = sha256(spkiDer);
  // 16 base32 characters = 80 bits = the first 10 bytes.
  final sb = StringBuffer('k');
  var buf = 0;
  var bits = 0;
  for (var i = 0; i < 10; i++) {
    buf = (buf << 8) | sum[i];
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      sb.write(_b32[(buf >> bits) & 31]);
    }
    buf &= (1 << bits) - 1;
  }
  return sb.toString();
}

/// Whether [s] has the shape of a key id (Go `ValidKID`).
bool validKid(String s) => s.length == kidLength && _kidRE.hasMatch(s);
final _kidRE = RegExp(r'^k[a-z2-7]{16}$');

/// Wraps a 65-byte uncompressed X9.63 P-256 point (what iOS
/// `SecKeyCopyExternalRepresentation` returns) into SPKI DER. Throws
/// [TeamKeyException] when the point is not on the curve.
Uint8List spkiFromX963(Uint8List point) {
  final spki = Uint8List.fromList([...p256SpkiPrefix, ...point]);
  parseP256Spki(spki);
  return spki;
}

/// Parses an SPKI DER public key. Only P-256 keys in canonical DER (the bytes
/// Go `x509.MarshalPKIXPublicKey` produces: uncompressed point) are accepted,
/// so a key has exactly one key id (Go `ParsePublicKey`). Throws
/// [TeamKeyException].
ECPublicKey parseP256Spki(Uint8List spki) {
  if (spki.length != p256SpkiLength) throw const TeamKeyException('not a P-256 SPKI public key');
  for (var i = 0; i < p256SpkiPrefix.length; i++) {
    if (spki[i] != p256SpkiPrefix[i]) throw const TeamKeyException('not a P-256 SPKI public key');
  }
  final off = p256SpkiPrefix.length;
  if (spki[off] != 0x04) throw const TeamKeyException('not an uncompressed point');
  final x = _bigInt(spki.sublist(off + 1, off + 33));
  final y = _bigInt(spki.sublist(off + 33, off + 65));
  if (x >= _p || y >= _p) throw const TeamKeyException('point out of range');
  final lhs = (y * y) % _p;
  final rhs = (x * x * x - BigInt.from(3) * x + _b) % _p;
  if (lhs != rhs) throw const TeamKeyException('point not on P-256');
  return ECPublicKey(p256.curve.createPoint(x, y), p256);
}

/// SPKI DER of a P-256 public key.
Uint8List spkiFromPublicKey(ECPublicKey pub) {
  final q = pub.Q!;
  return Uint8List.fromList([
    ...p256SpkiPrefix,
    0x04,
    ..._fixed(q.x!.toBigInteger()!),
    ..._fixed(q.y!.toBigInteger()!),
  ]);
}

/// Verifies an ES256 signature: ECDSA P-256 over SHA-256([message]), ASN.1 DER
/// [derSig], against [spkiDer]. Throws [TeamKeyException] for a bad key and
/// [TeamSignatureException] when the signature does not verify. Any valid
/// signature is accepted (production signatures are randomized).
void verifyEs256({required Uint8List spkiDer, required Uint8List message, required Uint8List derSig}) {
  final pub = parseP256Spki(spkiDer);
  final rs = parseDerSignature(derSig);
  if (rs == null) throw const TeamSignatureException('signature does not verify');
  final signer = ECDSASigner(SHA256Digest())..init(false, PublicKeyParameter<ECPublicKey>(pub));
  if (!signer.verifySignature(message, ECSignature(rs.$1, rs.$2))) {
    throw const TeamSignatureException('signature does not verify');
  }
}

/// Whether [verifyEs256] accepts the signature.
bool es256Valid({required Uint8List spkiDer, required Uint8List message, required Uint8List derSig}) {
  try {
    verifyEs256(spkiDer: spkiDer, message: message, derSig: derSig);
    return true;
  } on TeamException {
    return false;
  }
}

/// Parses a strict DER ECDSA signature `SEQUENCE { INTEGER r, INTEGER s }`
/// (minimal lengths and integers, positive, no trailing data); null when malformed.
(BigInt, BigInt)? parseDerSignature(Uint8List der) {
  var i = 0;
  int? len() {
    if (i >= der.length) return null;
    final b = der[i++];
    if (b < 0x80) return b;
    if (b != 0x81 || i >= der.length) return null; // a P-256 signature is < 256 bytes
    final v = der[i++];
    return v < 0x80 ? null : v; // minimal length encoding
  }

  BigInt? integer() {
    if (i >= der.length || der[i++] != 0x02) return null;
    final n = len();
    if (n == null || n == 0 || i + n > der.length) return null;
    final v = der.sublist(i, i + n);
    i += n;
    if (v[0] & 0x80 != 0) return null; // negative
    if (n > 1 && v[0] == 0 && v[1] & 0x80 == 0) return null; // non-minimal
    return _bigInt(v);
  }

  if (der.isEmpty || der[i++] != 0x30) return null;
  final n = len();
  if (n == null || i + n != der.length) return null;
  final r = integer();
  final s = integer();
  if (r == null || s == null || i != der.length) return null;
  return (r, s);
}

/// DER encoding of an ECDSA signature.
Uint8List encodeDerSignature(BigInt r, BigInt s) {
  List<int> intDer(BigInt v) {
    var b = _minimal(v);
    if (b[0] & 0x80 != 0) b = [0, ...b];
    return [0x02, b.length, ...b];
  }

  final body = [...intDer(r), ...intDer(s)];
  return Uint8List.fromList([0x30, if (body.length >= 0x80) 0x81, body.length, ...body]);
}

BigInt _bigInt(List<int> b) {
  var v = BigInt.zero;
  for (final x in b) {
    v = (v << 8) | BigInt.from(x);
  }
  return v;
}

List<int> _minimal(BigInt v) {
  final out = <int>[];
  while (v > BigInt.zero) {
    out.insert(0, (v & BigInt.from(0xff)).toInt());
    v >>= 8;
  }
  return out.isEmpty ? [0] : out;
}

/// 32-byte big-endian of a field element or scalar.
Uint8List fixed32(BigInt v) => _fixed(v);

Uint8List _fixed(BigInt v) {
  final m = _minimal(v);
  if (m.length > 32) throw ArgumentError('value larger than 32 bytes');
  return Uint8List.fromList([...List.filled(32 - m.length, 0), ...m]);
}

/// Big-endian bytes to a non-negative integer.
BigInt bigIntFromBytes(List<int> b) => _bigInt(b);
