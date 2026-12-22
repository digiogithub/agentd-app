import 'dart:convert';
import 'dart:io';

import 'package:agentd_app/src/stepup/approval_key.dart';
import 'package:agentd_app/src/stepup/stepup.dart';
import 'package:agentd_app/src/team/codec.dart';
import 'package:agentd_app/src/team/device_key.dart';
import 'package:agentd_app/src/team/keys.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Shared vectors of alchemai-sentinel internal/stepup/testdata/vectors.json
// (copied unchanged).
final List<Map<String, dynamic>> vectors =
    (jsonDecode(File('test/stepup/testdata/vectors.json').readAsStringSync()) as List).cast<Map<String, dynamic>>();

// Display rule cases of alchemai-sentinel display-vectors.json (copied unchanged).
final List<Map<String, dynamic>> displayVectors =
    (jsonDecode(File('test/stepup/testdata/display-vectors.json').readAsStringSync()) as List).cast<Map<String, dynamic>>();

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

String envelope({required Uint8List request, required String broker, required Uint8List sig, Map<String, Object?> extra = const {}}) =>
    jsonEncode({'v': 2, 'request': b64urlEncode(request), 'broker': broker, 'sig': b64urlEncode(sig), ...extra});

/// A broker of our own, to sign crafted (bad) requests so the strict parser,
/// not the signature, has to refuse them.
class TestBroker {
  TestBroker() : key = SoftwareDeviceKey(privateScalar: Uint8List.fromList(List.filled(31, 0) + [7]));
  final SoftwareDeviceKey key;
  late Uint8List spki;
  late String kid;

  Future<void> init() async {
    final i = await key.ensure();
    spki = i.spki;
    kid = i.kid;
  }

  Future<String> sign(Uint8List request) async =>
      envelope(request: request, broker: kid, sig: await key.sign(requestMessage(request)));
}

StepUpRequest sample(String brokerKid, {DateTime? now, StepUpKind kind = StepUpKind.run}) {
  final t = now ?? DateTime.utc(2026, 12, 21, 22);
  return StepUpRequest(
    id: '0123456789abcdef01234567',
    host: 'workstation',
    broker: brokerKid,
    kind: kind,
    project: 'demo',
    profile: 'aws',
    effect: StepUpEffect.modify,
    secrets: const ['aws/demo'],
    argv: kind == StepUpKind.run ? const ['/usr/bin/aws', 'ecs', 'describe'] : const [],
    cwd: '/srv/demo',
    user: 'sentinel-run',
    scripts: const [],
    allows: kind == StepUpKind.window
        ? const [StepUpAllowed(effect: StepUpEffect.modify, command: '/usr/bin/aws ecs update-service', dirs: ['/srv/demo'])]
        : const [],
    ttlSeconds: 900,
    uses: kind == StepUpKind.window ? 0 : 1,
    declaredSession: 'claude@demo',
    declaredReason: 'check',
    nonce: b64urlEncode(List.filled(32, 1)),
    created: formatStepUpTime(t),
    expires: formatStepUpTime(t.add(const Duration(minutes: 5))),
  );
}

void main() {
  final vectorNow = DateTime.utc(2026, 12, 21, 22, 1);

  group('shared vectors', () {
    for (final v in vectors) {
      final name = v['name'] as String;
      if (v['reject'] == true) {
        test('$name: broker signature verifies, strict parse refuses', () {
          final req = b(v['request'] as String);
          final brokerSpki = b64urlDecode(v['broker_spki'] as String);
          final sig = b64urlDecode(v['broker_sig'] as String);
          expect(es256Valid(spkiDer: brokerSpki, message: requestMessage(req), derSig: sig), isTrue);
          expect(
            () => verifyEnvelope(envelope(request: req, broker: kidFromSpki(brokerSpki), sig: sig), brokerSpki: brokerSpki, now: vectorNow),
            throwsA(isA<StepUpException>().having((e) => e.code, 'code', anyOf('invalid', 'not_canonical'))),
          );
        });
        continue;
      }
      test('$name: broker signature, strict parse, canonical, approval', () {
        final req = b(v['request'] as String);
        final brokerSpki = b64urlDecode(v['broker_spki'] as String);
        final brokerKid = kidFromSpki(brokerSpki);
        final ok = verifyEnvelope(
          envelope(request: req, broker: brokerKid, sig: b64urlDecode(v['broker_sig'] as String)),
          brokerSpki: brokerSpki,
          now: vectorNow,
        );
        expect(ok.bytes, req);
        if (StepUpKind.values.any((k) => k.name == name)) expect(ok.request.kind.name, name);
        expect(ok.request.broker, brokerKid);
        expect(encodeRequest(ok.request), req, reason: 'Dart encoder must equal the Go encoder');
        final deviceSpki = b64urlDecode(v['device_spki'] as String);
        expect(kidFromSpki(deviceSpki), v['device_kid']);
        expect(
          es256Valid(spkiDer: deviceSpki, message: approvalMessage(req), derSig: b64urlDecode(v['approval_sig'] as String)),
          isTrue,
        );
      });
    }

    test('run vector keeps HTML and bidi characters raw and shows them escaped', () {
      final r = parseRequest(b(vectors.first['request'] as String));
      expect(r.argv.last, contains('<b>&'));
      expect(r.argv.last, contains('\u202e'));
      expect(displayText(r.argv.last), contains('<U+202E>'));
      expect(r.scripts.single.text, isNotEmpty);
      expect(r.scripts.single.path, '/srv/demo/x.sh');
      expect(r.declaredSession, 'claude@demo');
    });
  });

  group('refusals', () {
    final v = vectors.first;
    final req = b(v['request'] as String);
    final brokerSpki = b64urlDecode(v['broker_spki'] as String);
    final brokerKid = kidFromSpki(brokerSpki);
    final sig = b64urlDecode(v['broker_sig'] as String);

    void refuses(String env, String code, {Uint8List? spki, DateTime? now}) {
      expect(
        () => verifyEnvelope(env, brokerSpki: spki ?? brokerSpki, now: now ?? vectorNow),
        throwsA(isA<StepUpException>().having((e) => e.code, 'code', code)),
      );
    }

    test('a changed byte breaks the broker signature', () {
      final bad = Uint8List.fromList(req)..[30] ^= 1;
      refuses(envelope(request: bad, broker: brokerKid, sig: sig), 'signature');
    });

    test('a changed signature byte', () {
      final bad = Uint8List.fromList(sig)..[10] ^= 1;
      refuses(envelope(request: req, broker: brokerKid, sig: bad), 'signature');
    });

    test('approval signature is not a broker signature (purpose separation)', () {
      final deviceSpki = b64urlDecode(v['device_spki'] as String);
      refuses(
        envelope(request: req, broker: kidFromSpki(deviceSpki), sig: b64urlDecode(v['approval_sig'] as String)),
        'signature',
        spki: deviceSpki,
      );
    });

    test('wrong key: another enrolled broker', () async {
      final other = TestBroker();
      await other.init();
      refuses(envelope(request: req, broker: brokerKid, sig: sig), 'unknown_broker', spki: other.spki);
      refuses(envelope(request: req, broker: other.kid, sig: sig), 'signature', spki: other.spki);
    });

    test('expired', () {
      refuses(envelope(request: req, broker: brokerKid, sig: sig), 'expired', now: DateTime.utc(2026, 12, 21, 22, 5, 1));
      // expires is the last moment accepted
      expect(verifyEnvelope(envelope(request: req, broker: brokerKid, sig: sig), brokerSpki: brokerSpki, now: DateTime.utc(2026, 12, 21, 22, 5)).request.id,
          '0123456789abcdef01234567');
    });

    test('envelope: unknown field, version, missing field, not base64url, not JSON', () {
      refuses(envelope(request: req, broker: brokerKid, sig: sig, extra: {'x': 1}), 'envelope');
      refuses(jsonEncode({'v': 3, 'request': b64urlEncode(req), 'broker': brokerKid, 'sig': b64urlEncode(sig)}), 'version');
      refuses(jsonEncode({'v': 2, 'request': b64urlEncode(req), 'broker': brokerKid}), 'envelope');
      refuses(jsonEncode({'v': 2, 'request': '***', 'broker': brokerKid, 'sig': b64urlEncode(sig)}), 'envelope');
      refuses('not json', 'envelope');
    });

    group('signed by the broker but not a valid request', () {
      late TestBroker broker;
      setUp(() async {
        broker = TestBroker();
        await broker.init();
      });

      Future<void> refusesSigned(String request, String code) async {
        refuses(await broker.sign(b(request)), code, spki: broker.spki);
      }

      String good() => utf8.decode(encodeRequest(sample(broker.kid)));

      test('baseline sample verifies', () async {
        final env = await broker.sign(b(good()));
        expect(verifyEnvelope(env, brokerSpki: broker.spki, now: vectorNow).request.kind, StepUpKind.run);
      });

      test('unknown field', () async => refusesSigned(good().replaceFirst('}', ',"extra":1}', good().length - 2), 'invalid'));
      test('unknown kind', () async => refusesSigned(good().replaceFirst('"kind":"run"', '"kind":"shell"'), 'invalid'));
      test('unknown effect', () async => refusesSigned(good().replaceFirst('"effect":"modify"', '"effect":"nuke"'), 'invalid'));
      test('unknown version', () async => refusesSigned(good().replaceFirst('"v":2', '"v":3'), 'version'));
      test('version as float', () async => refusesSigned(good().replaceFirst('"v":2', '"v":2.0'), 'invalid'));
      test('missing field', () async => refusesSigned(good().replaceFirst('"user":"sentinel-run",', ''), 'invalid'));
      test('whitespace is not canonical', () async => refusesSigned(good().replaceFirst('"v":2,', '"v": 2,'), 'not_canonical'));
      test('reordered fields are not canonical',
          () async => refusesSigned(good().replaceFirst('"v":2,"id":"0123456789abcdef01234567"', '"id":"0123456789abcdef01234567","v":2'), 'not_canonical'));
      test('duplicate key is not canonical',
          () async => refusesSigned(good().replaceFirst('"host":"workstation"', '"host":"evil","host":"workstation"'), 'not_canonical'));
      test('escaped slash is not canonical', () async => refusesSigned(good().replaceFirst('/usr/bin/aws', r'\/usr\/bin\/aws'), 'not_canonical'));
      test('html-escaped char is not canonical', () async {
        final r = sample(broker.kid);
        final withAmp = StepUpRequest(
          id: r.id, host: r.host, broker: r.broker, kind: r.kind, project: r.project, profile: r.profile, effect: r.effect, //
          secrets: r.secrets, argv: const ['/bin/echo', 'a&b'], cwd: r.cwd, user: r.user, scripts: r.scripts,
          ttlSeconds: r.ttlSeconds, uses: r.uses, declaredSession: r.declaredSession, declaredReason: r.declaredReason,
          nonce: r.nonce, created: r.created, expires: r.expires,
        );
        final s = utf8.decode(encodeRequest(withAmp));
        expect(s, contains('a&b'));
        await refusesSigned(s.replaceFirst('a&b', r'a\u0026b'), 'not_canonical');
      });
      test('NUL is refused', () async => refusesSigned(good().replaceFirst('"check"', r'"ch\u0000eck"'), 'invalid'));
      test('invalid UTF-8 is refused', () async {
        final bytes = Uint8List.fromList([...b(good())]..[good().indexOf('check')] = 0xff);
        refuses(await broker.sign(bytes), 'invalid', spki: broker.spki);
      });
      test('window with destroy', () async {
        final s = utf8.decode(encodeRequest(sample(broker.kid, kind: StepUpKind.window)));
        await refusesSigned(s.replaceFirst('"effect":"modify"', '"effect":"destroy"'), 'invalid');
      });
      test('run with a relative program', () async => refusesSigned(good().replaceFirst('/usr/bin/aws', 'aws'), 'invalid'));
      test('time not UTC whole seconds', () async =>
          refusesSigned(good().replaceFirst('"created":"2026-12-21T22:00:00Z"', '"created":"2026-12-21T22:00:00.5Z"'), 'invalid'));
      test('request naming another broker', () async {
        final kid = (await SoftwareDeviceKey().ensure()).kid;
        await refusesSigned(utf8.decode(encodeRequest(sample(kid))), 'unknown_broker');
      });
      test('too large', () async {
        final r = sample(broker.kid);
        final big = StepUpRequest(
          id: r.id, host: r.host, broker: r.broker, kind: r.kind, project: r.project, profile: r.profile, effect: r.effect, //
          secrets: r.secrets, argv: r.argv, cwd: r.cwd, user: r.user, scripts: r.scripts, ttlSeconds: r.ttlSeconds,
          uses: r.uses, declaredSession: r.declaredSession, declaredReason: 'x' * (70 << 10),
          nonce: r.nonce, created: r.created, expires: r.expires,
        );
        expect(() => encodeRequest(big), throwsA(isA<StepUpException>().having((e) => e.code, 'code', 'too_large')));
      });
    });
  });

  group('display rule (display-vectors.json)', () {
    for (final v in displayVectors) {
      test(v['name'] as String, () {
        expect(displayText(v['in'] as String, lines: v['lines'] as bool), v['out']);
      });
    }
  });

  group('cleanPath mirrors Go path.Clean', () {
    test('cases', () {
      expect(cleanPath('/srv/web'), '/srv/web');
      expect(cleanPath('/srv/web/'), '/srv/web');
      expect(cleanPath('/srv//web'), '/srv/web');
      expect(cleanPath('/srv/./web/../x'), '/srv/x');
      expect(cleanPath('/..'), '/');
      expect(cleanPath('/'), '/');
    });
  });

  group('Go-compatible JSON strings', () {
    test('escapes like encoding/json with SetEscapeHTML(false)', () {
      expect(goJsonString('a"b\\c'), r'"a\"b\\c"');
      expect(goJsonString('\b\f\n\r\t'), r'"\b\f\n\r\t"');
      expect(goJsonString('\u0001\u001f'), r'"\u0001\u001f"');
      expect(goJsonString('\u2028\u2029'), r'"\u2028\u2029"');
      expect(goJsonString('<>&\u007f\u202e\u00f1\u{1F600}'), '"<>&\u007f\u202e\u00f1\u{1F600}"');
    });
  });

  group('approval', () {
    test('signs the received bytes with the approval key and builds the envelope', () async {
      final broker = TestBroker();
      await broker.init();
      final bytes = encodeRequest(sample(broker.kid));
      final verified = verifyEnvelope(await broker.sign(bytes), brokerSpki: broker.spki, now: vectorNow);
      final key = SoftwareApprovalKey();
      final info = await key.ensure();
      final env = await approveEnvelope(
        verified,
        deviceKid: info.kid,
        deviceSpki: info.spki,
        sign: (m) => key.sign(m, title: 'Aprobar'),
      );
      expect(key.prompts, 1);
      final m = jsonDecode(env) as Map<String, dynamic>;
      expect(m.keys.toList(), ['v', 'id', 'decision', 'device', 'sig']);
      expect(m['decision'], 'approve');
      expect(m['device'], info.kid);
      expect(es256Valid(spkiDer: info.spki, message: approvalMessage(bytes), derSig: b64urlDecode(m['sig'] as String)), isTrue);
      expect(denyEnvelope(verified.request), '{"v":2,"id":"0123456789abcdef01234567","decision":"deny"}');
    });

    test('a signature by another key is refused before it is returned', () async {
      final broker = TestBroker();
      await broker.init();
      final verified = verifyEnvelope(await broker.sign(encodeRequest(sample(broker.kid))), brokerSpki: broker.spki, now: vectorNow);
      final key = SoftwareApprovalKey();
      final info = await key.ensure();
      final other = SoftwareApprovalKey();
      await other.ensure();
      expect(
        () => approveEnvelope(verified, deviceKid: info.kid, deviceSpki: info.spki, sign: (m) => other.sign(m, title: 'x')),
        throwsA(isA<StepUpException>().having((e) => e.code, 'code', 'signature')),
      );
    });

    test('prompt errors pass through with their code', () async {
      final key = SoftwareApprovalKey();
      await key.ensure();
      for (final code in ['cancelled', 'no_biometrics', 'invalidated', 'locked_out']) {
        key.error = code;
        expect(() => key.sign(Uint8List(1), title: 't'), throwsA(isA<ApprovalKeyException>().having((e) => e.code, 'code', code)));
      }
      expect(const ApprovalKeyException('invalidated').userMessage, contains('Bórrala'));
      expect(const ApprovalKeyException('no_biometrics').userMessage, contains('huella'));
    });
  });

  group('ChannelApprovalKey', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(ChannelApprovalKey.channelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Uint8List spki;
    setUpAll(() async => spki = (await SoftwareDeviceKey().ensure()).spki);
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('maps keys, levels and errors', () async {
      final calls = <MethodCall>[];
      String level = 'strongbox';
      String? fail;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (fail != null) throw PlatformException(code: fail);
        return switch (call.method) {
          'current' || 'ensure' => {'spki': spki, 'level': level},
          'create' => {'spki': spki, 'level': level, 'chain': [Uint8List.fromList([0x30, 1]), Uint8List.fromList([0x30, 2])]},
          'sign' => Uint8List.fromList([1, 2]),
          _ => null,
        };
      });
      final k = ChannelApprovalKey();
      final info = await k.ensure();
      expect(info.level, 'strongbox');
      expect(info.kid, kidFromSpki(spki));
      expect(await k.sign(Uint8List(3), title: 'Aprobar', subtitle: 'run'), [1, 2]);
      expect(calls.last.arguments, {'slot': '', 'message': Uint8List(3), 'title': 'Aprobar', 'subtitle': 'run'});
      final made = await k.create(slot: 'kabcdefghijklmnop', challenge: Uint8List(32));
      expect(made.chain.length, 2);
      expect(calls.last.arguments, {'slot': 'kabcdefghijklmnop', 'challenge': Uint8List(32)});
      level = 'software';
      expect(() => k.current(), throwsA(isA<ApprovalKeyException>().having((e) => e.code, 'code', 'software_key')));
      fail = 'invalidated';
      expect(() => k.sign(Uint8List(1), title: 't'), throwsA(isA<ApprovalKeyException>().having((e) => e.code, 'code', 'invalidated')));
    });

    test('no native side is unsupported', () async {
      expect(() => ChannelApprovalKey().current(), throwsA(isA<ApprovalKeyException>().having((e) => e.code, 'code', 'unsupported')));
    });
  });
}
