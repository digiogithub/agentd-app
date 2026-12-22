import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentd_app/src/stepup/enrol.dart';
import 'package:agentd_app/src/team/codec.dart';
import 'package:agentd_app/src/team/keys.dart';
import 'package:flutter_test/flutter_test.dart';

// Shared vectors of alchemai-sentinel internal/device/testdata/enroll-vectors.json
// (copied unchanged). The app side: QR, text, MAC, comparison code, challenge,
// signature and the answer the app builds.
final vectors = (jsonDecode(File('test/stepup/testdata/enroll-vectors.json').readAsStringSync()) as List).cast<Map<String, dynamic>>();

void main() {
  for (final v in vectors.where((v) => v['reject'] == null || v['reject'] == '')) {
    test('${v['name']}: QR, text, MAC, comparison code, challenge, signature', () {
      final qr = EnrolQr.parse(v['uri'] as String);
      expect(qr.host, v['host']);
      expect(qr.id, v['id']);
      expect(qr.brokerKid, v['broker_kid']);
      expect(b64urlEncode(qr.challenge), v['attestation_challenge']);
      final device = b64urlDecode(v['device_spki'] as String);
      expect(kidFromSpki(device), v['device_kid']);
      final text = enrolText(qr.id, qr.brokerSpki, device);
      expect(utf8.decode(text), v['text']);
      expect(b64urlEncode(enrolMac(qr.code, text)), v['mac']);
      expect(comparisonCode(text), v['compare']);
      expect(es256Valid(spkiDer: device, message: text, derSig: b64urlDecode(v['sig'] as String)), isTrue);
      final answer = jsonDecode(v['answer'] as String) as Map<String, Object?>;
      final built = jsonDecode(enrolAnswer(
        id: qr.id,
        deviceSpki: device,
        name: answer['name'] as String,
        mac: enrolMac(qr.code, text),
        sig: b64urlDecode(v['sig'] as String),
        attestation: [for (final c in answer['attestation'] as List) b64urlDecode(c as String)],
      ));
      expect(built, answer);
      qr.wipe();
      expect(qr.code.every((b) => b == 0), isTrue);
    });
  }

  test('the answer has the eight fields in the documented order', () {
    final s = enrolAnswer(id: 'a' * 24, deviceSpki: Uint8List(1), name: 'Pixel', mac: Uint8List(1), sig: Uint8List(1), attestation: const []);
    expect(s, '{"v":2,"id":"${'a' * 24}","decision":"enroll","spki":"AA","name":"Pixel","mac":"AA","sig":"AA","attestation":[]}');
    expect(enrolDeny('a' * 24), '{"v":2,"id":"${'a' * 24}","decision":"deny"}');
  });

  test('QRs that are refused', () {
    final good = vectors.first['uri'] as String;
    for (final bad in [
      'https://x/sentinel?v=2',
      good.replaceFirst('v=2', 'v=3'),
      good.replaceFirst('&i=', '&i=A'),
      good.replaceFirst(RegExp('&c=[^&]+'), '&c=AAAA'),
      good.replaceFirst('&k=', '&k=AA'),
      '$good&i=${vectors.first['id']}',
      good.replaceFirst(RegExp('&h=[^&]+'), ''),
    ]) {
      expect(() => EnrolQr.parse(bad), throwsA(isA<EnrolException>()), reason: bad);
    }
  });

  test('device names', () {
    expect(validDeviceName('Pixel 8 de José'), isTrue);
    expect(validDeviceName(''), isFalse);
    expect(validDeviceName(' Pixel'), isFalse);
    expect(validDeviceName('a' * 65), isFalse);
    expect(validDeviceName('Pi\u202exel'), isFalse);
    expect(validDeviceName('Pi\u200dxel'), isFalse);
    expect(validDeviceName('Pi\nxel'), isFalse);
  });

  test('courier envelopes', () {
    const id = '0123456789abcdef01234567';
    expect(courierEnrolId('{"v":2,"enroll":"$id"}'), id);
    expect(courierEnrolId('{"v":2,"request":"x","broker":"k","sig":"s"}'), isNull);
    expect(courierEnrolId('not json'), isNull);
    for (final bad in [
      '{"v":3,"enroll":"$id"}',
      '{"v":2,"enroll":"$id","x":1}',
      '{"v":2,"enroll":"ABC"}',
      '{"v":2,"enroll":"$id","request":"x"}',
      '{"v":2,"enroll":"0000","enroll":"$id"}',
    ]) {
      expect(() => courierEnrolId(bad), throwsA(isA<EnrolException>()), reason: bad);
    }
  });
}
