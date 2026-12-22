// Brokers this phone trusts to sign step-up requests (alchemai-sentinel
// broker-protocol.md, "Enrolment"): the broker's SPKI, pinned after the user
// confirmed the comparison code. The approval card verifies an envelope only
// against a pinned broker, chosen by the kid the envelope names (the kid is
// recomputed from the pinned SPKI, so a wrong name just fails).
//
// Enrolment (QR, comparison code) is not built yet; debug builds pin a broker
// by pasting its SPKI (debug_approval_screen.dart). The store holds public
// keys only.

import 'dart:convert';
import 'dart:typed_data';

import '../team/codec.dart' show b64urlDecode, b64urlEncode;
import '../team/errors.dart';
import '../team/keys.dart';

/// A broker key this phone accepts requests from.
class PinnedBroker {
  const PinnedBroker({required this.kid, required this.spki, this.host = '', this.pinnedAt, this.slot, this.deviceKid = '', this.attested = false});

  /// Builds the pin from the SPKI DER; the kid is computed here. Throws
  /// [FormatException] for anything but a P-256 SPKI.
  factory PinnedBroker.fromSpki(Uint8List spki, {String host = '', DateTime? pinnedAt, String? slot, String deviceKid = '', bool attested = false}) {
    try {
      parseP256Spki(spki);
      return PinnedBroker(kid: kidFromSpki(spki), spki: spki, host: host, pinnedAt: pinnedAt, slot: slot, deviceKid: deviceKid, attested: attested);
    } on TeamException catch (e) {
      throw FormatException('not a P-256 SPKI: ${e.message}');
    }
  }

  final String kid;
  final Uint8List spki;

  /// The broker's host label, as the user saw it when pinning.
  final String host;
  final DateTime? pinnedAt;

  /// The approval key slot that answers this broker: its kid after an
  /// enrolment (one key per broker), "" for a debug pin (the debug key).
  final String? slot;
  String get keySlot => slot ?? kid;

  /// The kid of this phone's key that the broker enrolled ('' for a debug
  /// pin) and whether an attestation chain was sent with it.
  final String deviceKid;
  final bool attested;

  Map<String, Object?> toJson() => {
        'kid': kid,
        'spki': b64urlEncode(spki),
        'host': host,
        if (pinnedAt != null) 'pinned_at': pinnedAt!.toUtc().toIso8601String(),
        'slot': ?slot,
        'device_kid': deviceKid,
        'attested': attested,
      };

  static PinnedBroker? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final spki = j['spki'];
    if (spki is! String) return null;
    try {
      String str(String k) => j[k] is String ? j[k] as String : '';
      final p = PinnedBroker.fromSpki(
        b64urlDecode(spki),
        host: str('host'),
        pinnedAt: DateTime.tryParse('${j['pinned_at']}'),
        slot: j['slot'] is String ? j['slot'] as String : null,
        deviceKid: str('device_kid'),
        attested: j['attested'] == true,
      );
      // A stored kid that does not match its key is a corrupt entry.
      return p.kid == j['kid'] ? p : null;
    } on FormatException {
      return null;
    }
  }
}

/// The pinned brokers.
abstract class BrokerPins {
  Future<List<PinnedBroker>> list();

  /// Adds or replaces the pin of [b.kid].
  Future<void> pin(PinnedBroker b);

  Future<void> remove(String kid);

  /// The pin whose kid is [kid], if any.
  Future<PinnedBroker?> byKid(String kid) async => (await list()).where((b) => b.kid == kid).firstOrNull;
}

/// [BrokerPins] in memory (tests, fakes).
class MemoryBrokerPins extends BrokerPins {
  MemoryBrokerPins([Iterable<PinnedBroker> pins = const []]) {
    for (final p in pins) {
      _pins[p.kid] = p;
    }
  }
  final Map<String, PinnedBroker> _pins = {};

  @override
  Future<List<PinnedBroker>> list() async => [..._pins.values];

  @override
  Future<void> pin(PinnedBroker b) async => _pins[b.kid] = b;

  @override
  Future<void> remove(String kid) async => _pins.remove(kid);
}

/// [BrokerPins] kept as one JSON list through [read] / [write] (secure
/// storage on devices: the pins decide whose requests can be approved).
class StoredBrokerPins extends BrokerPins {
  StoredBrokerPins({required this.read, required this.write});

  /// Storage key used by the app.
  static const storageKey = 'stepup.brokers.v1';

  final Future<String?> Function() read;
  final Future<void> Function(String value) write;

  @override
  Future<List<PinnedBroker>> list() async {
    final s = await read();
    if (s == null || s.isEmpty) return [];
    try {
      final l = jsonDecode(s);
      return [if (l is List) for (final j in l) ?PinnedBroker.fromJson(j)];
    } on FormatException {
      return [];
    }
  }

  Future<void> _save(List<PinnedBroker> l) => write(jsonEncode([for (final b in l) b.toJson()]));

  @override
  Future<void> pin(PinnedBroker b) async => _save([...(await list()).where((x) => x.kid != b.kid), b]);

  @override
  Future<void> remove(String kid) async => _save([...(await list()).where((x) => x.kid != kid)]);
}

/// The broker kid an envelope names, read without trusting it (only to pick
/// the pin to verify with); null when the envelope is not readable.
String? envelopeBrokerKid(String envelope) {
  try {
    final e = jsonDecode(envelope);
    return e is Map<String, Object?> && e['broker'] is String ? e['broker'] as String : null;
  } on FormatException {
    return null;
  }
}
