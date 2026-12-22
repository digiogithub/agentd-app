import 'dart:typed_data';

import 'package:agentd_app/src/stepup/broker_pins.dart';
import 'package:agentd_app/src/team/device_key.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('stored pins round-trip, replace by kid, remove; corrupt entries are dropped', () async {
    String? stored;
    final pins = StoredBrokerPins(read: () async => stored, write: (v) async => stored = v);
    final a = await SoftwareDeviceKey().ensure();
    final b = await SoftwareDeviceKey().ensure();
    await pins.pin(PinnedBroker.fromSpki(a.spki, host: 'one'));
    await pins.pin(PinnedBroker.fromSpki(b.spki));
    await pins.pin(PinnedBroker.fromSpki(a.spki, host: 'again'));
    expect((await pins.list()).map((p) => p.kid), [b.kid, a.kid]);
    expect((await pins.byKid(a.kid))!.host, 'again');
    expect(await pins.byKid('knope'), isNull);

    stored = stored!.replaceFirst(a.kid, 'kforged');
    expect((await pins.list()).map((p) => p.kid), [b.kid], reason: 'a kid that does not match its key is dropped');

    await pins.remove(b.kid);
    expect(await pins.list(), isEmpty);
    stored = 'not json';
    expect(await pins.list(), isEmpty);
  });

  test('only P-256 SPKIs pin', () {
    expect(() => PinnedBroker.fromSpki(Uint8List(10)), throwsFormatException);
  });

  test('envelopeBrokerKid reads the named broker without trusting it', () {
    expect(envelopeBrokerKid('{"v":2,"broker":"kabc"}'), 'kabc');
    expect(envelopeBrokerKid('{"broker":1}'), isNull);
    expect(envelopeBrokerKid('nope'), isNull);
  });
}
