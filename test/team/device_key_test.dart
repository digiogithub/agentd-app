import 'dart:convert';

import 'package:agentd_app/src/team/device_key_channel.dart';
import 'package:agentd_app/src/team/team.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const _review = ReviewStatement(
  team: 'acme',
  ask: 'a17',
  qhash: 'abababababababababababababababababababababababababababababababab',
  reviewer: 'beto',
  decision: Decision.approve,
  text: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  at: '2026-12-02T10:05:00Z',
  expires: '2026-12-03T10:00:00Z',
);

/// A key that returns a fixed signature (to test the self-check).
class _BadSigner implements DeviceKeyPort {
  _BadSigner(this.inner, this.sig);
  final DeviceKeyPort inner;
  final Uint8List sig;
  @override
  Future<DeviceKeyInfo?> current() => inner.current();
  @override
  Future<DeviceKeyInfo> ensure() => inner.ensure();
  @override
  Future<Uint8List> sign(Uint8List message) async => sig;
  @override
  Future<void> delete() => inner.delete();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SoftwareDeviceKey', () {
    test('ensure is idempotent, delete resets', () async {
      final k = SoftwareDeviceKey();
      expect(await k.current(), isNull);
      await expectLater(k.sign(Uint8List(1)), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'no_key')));
      final a = await k.ensure();
      final b = await k.ensure();
      expect(a.kid, b.kid);
      expect(a.spki, b.spki);
      expect(a.hw, isFalse);
      expect(a.level, KeyLevel.software);
      expect(a.kid, kidFromSpki(a.spki));
      expect(a.pub, b64urlEncode(a.spki));
      await k.delete();
      expect(await k.current(), isNull);
      final c = await k.ensure();
      expect(c.kid, isNot(a.kid));
    });

    test('sign + verify round trip', () async {
      final k = SoftwareDeviceKey();
      final info = await k.ensure();
      final msg = utf8.encode('hello');
      verifyEs256(spkiDer: info.spki, message: msg, derSig: await k.sign(msg));
    });

    test('signStatement output verifies and travels as a wire object', () async {
      final f = Fixture();
      final signed = await signStatement(f.beto, _review);
      expect(signed.kid, (await f.beto.current())!.kid);
      final body = await f.body(1, withBeto: true);
      signed.verify(body.resolver());
      final back = SignedStatement.fromJson(jsonDecode(jsonEncode(signed.toJson())) as Map<String, Object?>, ReviewStatement.fromJson);
      back.verify(body.resolver());
      // A bad statement is refused before signing.
      await expectLater(
        signStatement(f.beto, const ForceReleaseStatement(team: 'acme', resource: 'DB', lease: 'l', by: 'ana', at: '2026-12-02T10:00:00Z')),
        throwsA(isA<TeamFormatException>()),
      );
      // No key yet.
      await expectLater(signStatement(SoftwareDeviceKey(), _review), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'no_key')));
      // A platform returning a signature that does not verify is caught here.
      final other = await testKey('other').sign(_review.bytes());
      await expectLater(
        signStatement(_BadSigner(f.beto, other), _review),
        throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'bad_key')),
      );
    });
  });

  group('ChannelDeviceKey', () {
    const channel = MethodChannel(ChannelDeviceKey.channelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late SoftwareDeviceKey backing;
    late List<String> calls;

    Map<String, Object?> reply(DeviceKeyInfo i) => {'spki': i.spki, 'hw': true, 'level': KeyLevel.strongbox};

    setUp(() {
      backing = SoftwareDeviceKey();
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'current':
            final i = await backing.current();
            return i == null ? null : reply(i);
          case 'ensure':
            return reply(await backing.ensure());
          case 'sign':
            if (await backing.current() == null) throw PlatformException(code: 'no_key', message: 'no device key');
            return backing.sign((call.arguments as Map)['message'] as Uint8List);
          case 'delete':
            await backing.delete();
            return null;
        }
        throw MissingPluginException();
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('current / ensure / sign / delete', () async {
      final k = ChannelDeviceKey();
      expect(await k.current(), isNull);
      final info = await k.ensure();
      expect(info.hw, isTrue);
      expect(info.level, KeyLevel.strongbox);
      expect(info.kid, kidFromSpki(info.spki)); // computed in Dart
      expect((await k.current())!.kid, info.kid);
      final signed = await signStatement(k, _review);
      expect(signed.kid, info.kid);
      verifyStatement(_review, kid: signed.kid, sig: signed.sig, resolve: (_) => info.spki);
      await k.delete();
      expect(await k.current(), isNull);
      expect(calls, ['current', 'ensure', 'current', 'current', 'sign', 'delete', 'current']);
    });

    test('maps PlatformException to DeviceKeyException', () async {
      final k = ChannelDeviceKey();
      await expectLater(
        k.sign(Uint8List(1)),
        throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'no_key').having((e) => e.message, 'message', 'no device key')),
      );
      messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'keystore', message: 'refused'));
      await expectLater(k.ensure(), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'keystore')));
    });

    test('no native side is unsupported', () async {
      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(ChannelDeviceKey().current(), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'unsupported')));
    });

    test('malformed replies are bad_key', () async {
      final k = ChannelDeviceKey();
      messenger.setMockMethodCallHandler(channel, (call) async => {'spki': Uint8List(91), 'hw': true, 'level': 'tee'});
      await expectLater(k.ensure(), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'bad_key')));
      messenger.setMockMethodCallHandler(channel, (call) async => {'spki': 'x', 'hw': true, 'level': 'tee'});
      await expectLater(k.current(), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'bad_key')));
      messenger.setMockMethodCallHandler(channel, (call) async => 'not bytes');
      await expectLater(k.sign(Uint8List(1)), throwsA(isA<DeviceKeyException>().having((e) => e.code, 'code', 'bad_key')));
    });
  });
}
