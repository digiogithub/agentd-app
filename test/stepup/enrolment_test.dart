import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentd_app/src/stepup/approval_key.dart';
import 'package:agentd_app/src/stepup/broker_pins.dart';
import 'package:agentd_app/src/stepup/enrol.dart';
import 'package:agentd_app/src/stepup/enrolment.dart';
import 'package:agentd_app/src/team/codec.dart';
import 'package:agentd_app/src/team/keys.dart';
import 'package:flutter_test/flutter_test.dart';

final plain = (jsonDecode(File('test/stepup/testdata/enroll-vectors.json').readAsStringSync()) as List).first as Map<String, dynamic>;

void main() {
  test('prepare: new key per broker with the challenge, MAC and signature verify, code wiped', () async {
    final keys = SoftwareApprovalKey();
    final pins = MemoryBrokerPins();
    final e = Enrolment(keys: keys, pins: pins, clock: () => DateTime.utc(2026, 12, 22));
    final qr = EnrolQr.parse(plain['uri'] as String);
    final code = Uint8List.fromList(qr.code);
    final p = await e.prepare(qr, name: 'Pixel');
    expect(qr.code.every((b) => b == 0), isTrue, reason: 'code wiped');
    expect(keys.challenges.single, b64urlDecode(plain['attestation_challenge'] as String));
    expect(keys.prompts, 1);
    expect(keys.lastSlot, p.slot);
    expect(p.slot, startsWith('${plain['broker_kid']}-'));
    expect(RegExp(r'^k[a-z2-7]{16}-[a-z0-9]{1,13}$').hasMatch(p.slot), isTrue, reason: 'the native side accepts it');

    final a = jsonDecode(p.answer) as Map<String, Object?>;
    expect(a.keys, ['v', 'id', 'decision', 'spki', 'name', 'mac', 'sig', 'attestation']);
    final spki = b64urlDecode(a['spki'] as String);
    expect(kidFromSpki(spki), p.deviceKid);
    final text = enrolText(plain['id'] as String, b64urlDecode(plain['broker_spki'] as String), spki);
    expect(b64urlDecode(a['mac'] as String), enrolMac(code, text));
    expect(es256Valid(spkiDer: spki, message: text, derSig: b64urlDecode(a['sig'] as String)), isTrue);
    expect(p.comparison, comparisonCode(text));
    expect((a['attestation'] as List).length, p.chainLength);

    expect(await pins.list(), isEmpty, reason: 'nothing pinned before the user compares');
    final pin = await e.confirm(p);
    expect((pin.kid, pin.keySlot, pin.deviceKid, pin.attested, pin.host), (plain['broker_kid'], p.slot, p.deviceKid, true, 'workstation'));
    expect((await pins.byKid(pin.kid))!.deviceKid, p.deviceKid);

    await e.forget(pin);
    expect(await pins.list(), isEmpty);
    expect(await keys.current(slot: pin.kid), isNull);
  });

  test('discard deletes the key; a bad name or a cancelled prompt still wipes the code', () async {
    final keys = SoftwareApprovalKey();
    final e = Enrolment(keys: keys, pins: MemoryBrokerPins());
    final p = await e.prepare(EnrolQr.parse(plain['uri'] as String), name: 'Pixel');
    await e.discard(p);
    expect(await keys.current(slot: p.slot), isNull);

    final q1 = EnrolQr.parse(plain['uri'] as String);
    await expectLater(e.prepare(q1, name: ' bad'), throwsA(isA<EnrolException>()));
    expect(q1.code.every((b) => b == 0), isTrue);

    final q2 = EnrolQr.parse(plain['uri'] as String);
    keys.error = 'cancelled';
    await expectLater(e.prepare(q2, name: 'Pixel'), throwsA(isA<ApprovalKeyException>()));
    expect(q2.code.every((b) => b == 0), isTrue);
  });

  test('enrolling again keeps the working key until the new one is confirmed', () async {
    final keys = SoftwareApprovalKey();
    final pins = MemoryBrokerPins();
    var t = DateTime.utc(2026, 12, 22);
    final e = Enrolment(keys: keys, pins: pins, clock: () => t = t.add(const Duration(seconds: 1)));
    final first = await e.prepare(EnrolQr.parse(plain['uri'] as String), name: 'Pixel');
    await e.confirm(first);

    // Cancelled prompt: the old key and pin stay, the new key goes.
    keys.error = 'cancelled';
    await expectLater(e.prepare(EnrolQr.parse(plain['uri'] as String), name: 'Pixel'), throwsA(isA<ApprovalKeyException>()));
    expect(await keys.current(slot: first.slot), isNotNull);
    expect((await pins.byKid(first.brokerKid))!.keySlot, first.slot);

    // Codes differ: same.
    final second = await e.prepare(EnrolQr.parse(plain['uri'] as String), name: 'Pixel');
    expect(second.slot, isNot(first.slot));
    await e.discard(second);
    expect(await keys.current(slot: first.slot), isNotNull);
    expect(await keys.current(slot: second.slot), isNull);

    // Confirmed: the pin moves to the new key, the old key goes.
    final third = await e.prepare(EnrolQr.parse(plain['uri'] as String), name: 'Pixel');
    await e.confirm(third);
    expect((await pins.byKid(first.brokerKid))!.keySlot, third.slot);
    expect(await keys.current(slot: first.slot), isNull);
    expect(await keys.current(slot: third.slot), isNotNull);
  });
}
