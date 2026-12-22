// Enrolment of this phone with an alchemai-sentinel broker (broker-protocol.md,
// "Enrolment", "The enrolment courier", "Attestation checks"; reference code
// internal/device; vectors internal/device/testdata/enroll-vectors.json).
//
// `sudo sentinel device add` shows a QR with the broker key and a one-time
// code. The app makes a new approval key for that broker whose attestation
// carries SHA-256(code), proves it holds the key (signature) and knows the
// code (HMAC), and sends the answer through an agentd approval opened by
// `sentinel device courier <id>`. Both screens then show the comparison code;
// the app pins the broker only after its user confirms they match.
//
// The code is a secret: it is never logged, kept or shown, and its bytes are
// wiped once the MAC and the challenge are computed.

import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:pointycastle/api.dart' show KeyParameter;

import '../team/codec.dart' show b64urlDecode, b64urlEncode;
import '../team/errors.dart';
import '../team/keys.dart';
import 'stepup.dart' show stepUpDomain, stepUpVersion;

/// Why a QR, a courier envelope or a name was refused.
class EnrolException implements Exception {
  const EnrolException(this.code, [this.message = '']);

  /// `qr` (not a sentinel QR), `courier` (not an enrolment courier), `name`.
  final String code;
  final String message;

  @override
  String toString() => 'EnrolException($code): $message';
}

final _hex24 = RegExp(r'^[0-9a-f]{24}$');

/// Most characters of the device name (Go MaxNameLen).
const maxDeviceNameLength = 64;

/// What the QR of `sentinel device add` carries. [code] is secret: call
/// [wipe] once it was used.
class EnrolQr {
  EnrolQr._({required this.host, required this.brokerSpki, required this.id, required this.code});

  /// `agentd://sentinel?v=2&h=<host>&k=<b64url broker SPKI>&i=<id>&c=<b64url code>`.
  /// Throws [EnrolException] `qr`. The text is never kept.
  factory EnrolQr.parse(String text) {
    Never bad(String m) => throw EnrolException('qr', m);
    final Uri u;
    try {
      u = Uri.parse(text.trim());
    } on FormatException {
      bad('not a link');
    }
    if (u.scheme != 'agentd' || u.host != 'sentinel') bad('not a sentinel enrolment link');
    final all = u.queryParametersAll;
    String one(String k) {
      final v = all[k];
      if (v == null || v.length != 1 || v.single.isEmpty) bad('missing or repeated $k');
      return v.single;
    }

    if (one('v') != '$stepUpVersion') bad('version');
    final id = one('i');
    if (!_hex24.hasMatch(id)) bad('enrolment id');
    Uint8List b64(String k) {
      final s = one(k);
      if (s.contains(RegExp('[\r\n=]'))) bad('$k is not base64url');
      try {
        return b64urlDecode(s);
      } on FormatException {
        bad('$k is not base64url');
      }
    }

    final spki = b64('k');
    try {
      parseP256Spki(spki);
    } on TeamException {
      bad('broker key');
    }
    final code = b64('c');
    if (code.length != 32) bad('code');
    return EnrolQr._(host: one('h'), brokerSpki: spki, id: id, code: code);
  }

  /// The broker's host label, as root named it.
  final String host;
  final Uint8List brokerSpki;

  /// The enrolment id (24 hex).
  final String id;

  /// The one-time code (32 raw bytes).
  final Uint8List code;

  String get brokerKid => kidFromSpki(brokerSpki);

  /// SHA-256 of the raw code: the attestation challenge.
  Uint8List get challenge => SHA256Digest().process(code);

  /// Overwrites the code.
  void wipe() => code.fillRange(0, code.length, 0);
}

String _hex(Uint8List b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

/// `alchemai-sentinel/step-up/v2 LF enroll LF id LF hex(SHA-256 broker SPKI)
/// LF hex(SHA-256 device SPKI)`, no final LF.
Uint8List enrolText(String id, Uint8List brokerSpki, Uint8List deviceSpki) => Uint8List.fromList(utf8.encode(
      '$stepUpDomain\nenroll\n$id\n${_hex(SHA256Digest().process(brokerSpki))}\n${_hex(SHA256Digest().process(deviceSpki))}',
    ));

/// HMAC-SHA256 of [text] keyed with the raw code bytes.
Uint8List enrolMac(Uint8List code, Uint8List text) {
  final h = HMac(SHA256Digest(), 64)..init(KeyParameter(code));
  return h.process(text);
}

/// The first 16 hex characters of SHA-256([text]) in groups of four, as
/// both screens show it.
String comparisonCode(Uint8List text) {
  final h = _hex(SHA256Digest().process(text)).substring(0, 16);
  return '${h.substring(0, 4)} ${h.substring(4, 8)} ${h.substring(8, 12)} ${h.substring(12)}';
}

/// Whether [name] is a device name the broker accepts. A conservative subset
/// of Go's unicode.IsPrint (printable ASCII and the Latin-1 letters), so no
/// Unicode tables are needed: 1 to 64 characters, no space at either end.
bool validDeviceName(String name) {
  final rs = name.runes.toList();
  bool ok(int r) => (r >= 0x20 && r <= 0x7e) || (r >= 0xa1 && r <= 0xff && r != 0xad);
  return rs.isNotEmpty && rs.length <= maxDeviceNameLength && rs.every(ok) && name.trim() == name;
}

/// The answer to send: all eight fields, base64url without padding.
String enrolAnswer({
  required String id,
  required Uint8List deviceSpki,
  required String name,
  required Uint8List mac,
  required Uint8List sig,
  required List<Uint8List> attestation,
}) {
  if (!validDeviceName(name)) throw const EnrolException('name', 'not a valid device name');
  return jsonEncode({
    'v': stepUpVersion,
    'id': id,
    'decision': 'enroll',
    'spki': b64urlEncode(deviceSpki),
    'name': name,
    'mac': b64urlEncode(mac),
    'sig': b64urlEncode(sig),
    'attestation': [for (final c in attestation) b64urlEncode(c)],
  });
}

/// The answer that declines a courier (ends it; root's command waits on).
String enrolDeny(String id) => jsonEncode({'v': stepUpVersion, 'id': id, 'decision': 'deny'});

/// The enrolment id of a courier envelope, exactly `{"v":2,"enroll":"<id>"}`;
/// null when [envelope] is not a courier at all (no `enroll` field). Throws
/// [EnrolException] `courier` for anything that names `enroll` but is not
/// exactly that (another field, another `v`, a bad id, `request` too).
String? courierEnrolId(String envelope) {
  final Object? e;
  try {
    e = jsonDecode(envelope);
  } on FormatException {
    return null;
  }
  if (e is! Map<String, Object?> || !e.containsKey('enroll')) return null;
  final id = e['enroll'];
  if (e.length != 2 || e['v'] != stepUpVersion || id is! String || !_hex24.hasMatch(id)) {
    throw const EnrolException('courier', 'not an enrolment courier');
  }
  // Canonical form only: no duplicate keys or other spellings slip through.
  if (envelope.trim() != jsonEncode({'v': stepUpVersion, 'enroll': id}) && envelope.trim() != jsonEncode({'enroll': id, 'v': stepUpVersion})) {
    throw const EnrolException('courier', 'not an enrolment courier');
  }
  return id;
}
