// The app's team device key (design team-channels.md §4, §16.1): one ES256
// key per install, held by the platform keystore (ChannelDeviceKey in
// device_key_channel.dart) or in memory (SoftwareDeviceKey, tests and
// platforms without a keystore). Never logs keys or signatures.

import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/api.dart' show KeyParameter, ParametersWithRandom, PrivateKeyParameter;
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:pointycastle/random/fortuna_random.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';

import 'codec.dart';
import 'keys.dart';
import 'statements.dart';

/// The public side of the device key.
class DeviceKeyInfo {
  const DeviceKeyInfo({required this.kid, required this.spki, required this.hw, required this.level});

  /// Builds the info from the SPKI DER; the kid is computed here, never
  /// trusted from the platform. Throws [TeamKeyException] for a bad key.
  factory DeviceKeyInfo.fromSpki(Uint8List spki, {required bool hw, required String level}) {
    parseP256Spki(spki);
    return DeviceKeyInfo(kid: kidFromSpki(spki), spki: spki, hw: hw, level: level);
  }

  final String kid;

  /// SPKI DER of the P-256 public key.
  final Uint8List spki;

  /// True for TEE, StrongBox and Secure Enclave keys.
  final bool hw;

  /// strongbox | tee | se | software
  final String level;

  /// base64url of [spki] (the roster's device `pub`).
  String get pub => b64urlEncode(spki);
}

/// A device key failure. [code] is the platform's: `no_key` (sign without a
/// key), `keystore` (the platform refused), `unsupported` (no native side),
/// `bad_key` (the platform returned an invalid key or signature), `bad_args`.
class DeviceKeyException implements Exception {
  const DeviceKeyException(this.code, [this.message = '']);

  final String code;
  final String message;

  @override
  String toString() => 'DeviceKeyException($code)${message.isEmpty ? '' : ': $message'}';
}

/// The app's device key.
abstract class DeviceKeyPort {
  /// The key, or null when there is none yet.
  Future<DeviceKeyInfo?> current();

  /// Creates the key if missing (idempotent) and returns it.
  Future<DeviceKeyInfo> ensure();

  /// DER ES256 signature over SHA-256([message]); throws
  /// [DeviceKeyException] `no_key` without a key.
  Future<Uint8List> sign(Uint8List message);

  /// Deletes the key ("reset device key" in settings).
  Future<void> delete();
}

/// An in-memory P-256 key (level software, hw false). Signatures are
/// randomized unless [deterministic] (RFC 6979, for stable tests).
class SoftwareDeviceKey implements DeviceKeyPort {
  /// [privateScalar] fixes the key (32-byte big-endian, tests only); without
  /// it [ensure] generates one.
  SoftwareDeviceKey({Uint8List? privateScalar, this.deterministic = false}) {
    if (privateScalar != null) _d = _checkScalar(bigIntFromBytes(privateScalar));
  }

  final bool deterministic;
  BigInt? _d;
  final _rng = Random.secure();

  static BigInt _checkScalar(BigInt d) {
    if (d <= BigInt.zero || d >= p256.n) throw ArgumentError('scalar out of range');
    return d;
  }

  DeviceKeyInfo _info(BigInt d) {
    final q = (p256.G * d)!;
    return DeviceKeyInfo.fromSpki(spkiFromPublicKey(ECPublicKey(q, p256)), hw: false, level: 'software');
  }

  @override
  Future<DeviceKeyInfo?> current() async => _d == null ? null : _info(_d!);

  @override
  Future<DeviceKeyInfo> ensure() async {
    while (_d == null) {
      final b = Uint8List.fromList(List.generate(32, (_) => _rng.nextInt(256)));
      final d = bigIntFromBytes(b);
      if (d > BigInt.zero && d < p256.n) _d = d;
    }
    return _info(_d!);
  }

  @override
  Future<Uint8List> sign(Uint8List message) async {
    final d = _d;
    if (d == null) throw const DeviceKeyException('no_key');
    final priv = PrivateKeyParameter<ECPrivateKey>(ECPrivateKey(d, p256));
    final ECDSASigner signer;
    if (deterministic) {
      signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))..init(true, priv);
    } else {
      final rnd = FortunaRandom()..seed(KeyParameter(Uint8List.fromList(List.generate(32, (_) => _rng.nextInt(256)))));
      signer = ECDSASigner(SHA256Digest())..init(true, ParametersWithRandom(priv, rnd));
    }
    final s = signer.generateSignature(message) as ECSignature;
    return encodeDerSignature(s.r, s.s);
  }

  @override
  Future<void> delete() async => _d = null;
}

/// Signs [st] with the device key: the statement bytes are validated, signed
/// and the signature is checked against the key before it is returned (a
/// platform returning a raw r||s or a wrong key fails here, not at the
/// daemon). Throws [TeamFormatException] for a bad statement and
/// [DeviceKeyException] (`no_key`, `bad_key`, ...).
Future<SignedStatement<T>> signStatement<T extends Statement>(DeviceKeyPort key, T st) async {
  final bytes = st.bytes();
  final info = await key.current();
  if (info == null) throw const DeviceKeyException('no_key');
  final der = await key.sign(bytes);
  if (!es256Valid(spkiDer: info.spki, message: bytes, derSig: der)) {
    throw const DeviceKeyException('bad_key', 'the signature does not verify with the device key');
  }
  return SignedStatement<T>(st, kid: info.kid, sig: b64urlEncode(der));
}
