// The enrolment flow of one QR (enrol.dart has the wire). Kept out of the
// widgets so it is tested: make the key for the broker with the attestation
// challenge, sign the text with it (one biometric prompt), build the answer,
// wipe the code; after the user compared the codes, pin the broker.

import 'dart:typed_data';

import 'approval_key.dart';
import 'broker_pins.dart';
import 'enrol.dart';
import 'stepup.dart' show displayText;

/// An answer ready to send, and what the screen shows next to it.
class PreparedEnrolment {
  const PreparedEnrolment({
    required this.id,
    required this.host,
    required this.brokerSpki,
    required this.brokerKid,
    required this.slot,
    required this.deviceKid,
    required this.answer,
    required this.comparison,
    required this.chainLength,
    required this.level,
  });

  /// The enrolment id (the courier's `enroll`).
  final String id;
  final String host;
  final Uint8List brokerSpki;
  final String brokerKid;

  /// The key slot made for this enrolment: `<kid>-<suffix>`, beside any
  /// working key of the same broker until the user confirms.
  final String slot;
  final String deviceKid;

  /// The JSON to deliver (not secret: the broker trusts no courier).
  final String answer;

  /// The 16 hex characters both screens show.
  final String comparison;

  /// Certificates sent in `attestation` (0: hardware not proven to root).
  final int chainLength;

  /// strongbox | tee (| software in tests).
  final String level;
}

class Enrolment {
  Enrolment({required this.keys, required this.pins, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final ApprovalKeyPort keys;
  final BrokerPins pins;
  final DateTime Function() _clock;

  /// Makes a new key for the QR's broker in a slot of its own (an earlier
  /// key of that broker keeps working until [confirm]), signs the enrolment
  /// text with one prompt and builds the answer.
  /// The code is wiped before returning, also on failure. Throws
  /// [ApprovalKeyException] or [EnrolException].
  Future<PreparedEnrolment> prepare(EnrolQr qr, {required String name}) async {
    try {
      if (!validDeviceName(name)) throw const EnrolException('name', 'not a valid device name');
      final slot = '${qr.brokerKid}-${_clock().microsecondsSinceEpoch.toRadixString(36)}';
      final key = await keys.create(slot: slot, challenge: qr.challenge);
      final text = enrolText(qr.id, qr.brokerSpki, key.spki);
      final mac = enrolMac(qr.code, text);
      qr.wipe();
      final Uint8List sig;
      try {
        sig = await keys.sign(text, title: 'Dar de alta en ${displayText(qr.host)}', subtitle: 'Firma la clave de aprobación de este teléfono', slot: slot);
      } catch (_) {
        await keys.delete(slot: slot);
        rethrow;
      }
      return PreparedEnrolment(
        id: qr.id,
        host: qr.host,
        brokerSpki: qr.brokerSpki,
        brokerKid: qr.brokerKid,
        slot: slot,
        deviceKid: key.kid,
        answer: enrolAnswer(id: qr.id, deviceSpki: key.spki, name: name, mac: mac, sig: sig, attestation: key.chain),
        comparison: comparisonCode(text),
        chainLength: key.chain.length,
        level: key.level,
      );
    } finally {
      qr.wipe();
    }
  }

  /// The user saw the same comparison code on the computer: trust the broker
  /// with the new key; the key of an earlier enrolment of it goes.
  Future<PinnedBroker> confirm(PreparedEnrolment p) async {
    final old = await pins.byKid(p.brokerKid);
    final pin = PinnedBroker.fromSpki(
      p.brokerSpki,
      host: p.host,
      pinnedAt: _clock(),
      slot: p.slot,
      deviceKid: p.deviceKid,
      attested: p.chainLength > 0,
    );
    await pins.pin(pin);
    if (old != null && old.keySlot.isNotEmpty && old.keySlot != p.slot) await keys.delete(slot: old.keySlot);
    return pin;
  }

  /// The codes differ or the user gave up: the key made for it goes, the
  /// broker is not pinned and an earlier enrolment of it stays as it was.
  Future<void> discard(PreparedEnrolment p) => keys.delete(slot: p.slot);

  /// Forgets a broker: its pin and its approval key.
  Future<void> forget(PinnedBroker b) async {
    await pins.remove(b.kid);
    if (b.keySlot.isNotEmpty) await keys.delete(slot: b.keySlot);
  }
}
