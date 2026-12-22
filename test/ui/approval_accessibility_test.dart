import 'dart:convert';

import 'package:agentd_app/src/stepup/approval_key.dart';
import 'package:agentd_app/src/stepup/broker_pins.dart';
import 'package:agentd_app/src/stepup/stepup.dart';
import 'package:agentd_app/src/team/codec.dart';
import 'package:agentd_app/src/team/device_key.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/approval_screen.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

// SEN-US-0100 part D: a long request at large text sizes. Everything is
// drawn (nothing cut), nothing overflows, approve waits for the end.
void main() {
  setUpAll(setUpUiTests);

  Future<void> pumpRequest(WidgetTester t, {required List<String> argv, double scale = 1}) async {
    final broker = SoftwareDeviceKey();
    final b = await broker.ensure();
    final now = DateTime.utc(2026, 12, 22, 10);
    final bytes = encodeRequest(StepUpRequest(
      id: '0123456789abcdef01234567',
      host: 'workstation',
      broker: b.kid,
      kind: StepUpKind.run,
      project: 'demo',
      profile: 'aws',
      effect: StepUpEffect.modify,
      secrets: const ['aws/demo'],
      argv: argv,
      cwd: '/srv/demo',
      user: 'sentinel-run',
      scripts: const [],
      ttlSeconds: 900,
      uses: 1,
      declaredSession: 'claude@demo',
      declaredReason: 'long',
      nonce: b64urlEncode(List.filled(32, 3)),
      created: formatStepUpTime(now),
      expires: formatStepUpTime(now.add(const Duration(minutes: 5))),
    ));
    final env = jsonEncode({'v': 2, 'request': b64urlEncode(bytes), 'broker': b.kid, 'sig': b64urlEncode(await broker.sign(requestMessage(bytes)))});
    final fakes = Fakes();
    fakes.board.approvalEnvelopes['h1/x'] = env;
    final key = SoftwareApprovalKey();
    await key.ensure();
    await pumpUi(
      t,
      Builder(
        builder: (c) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: const ApprovalScreen(hostId: 'h1', approvalId: 'x'),
        ),
      ),
      fakes: fakes,
      extraOverrides: [
        approvalKeyProvider.overrideWithValue(key),
        brokerPinsProvider.overrideWithValue(MemoryBrokerPins([PinnedBroker.fromSpki(b.spki, slot: '')])),
        stepUpClockProvider.overrideWithValue(() => now.add(const Duration(minutes: 1))),
      ],
    );
    await settle(t);
  }

  bool approveOn(WidgetTester t) => t.widget<AppButton>(find.byKey(const ValueKey('approval-approve'))).onPressed != null;

  Future<void> toEnd(WidgetTester t) async {
    await t.scrollUntilVisible(find.byKey(const Key('approval-end')), 600, scrollable: find.byType(Scrollable).first, maxScrolls: 400);
    await settle(t);
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('100 arguments, every one drawn on its own line, at text scale $scale', (t) async {
      final argv = ['/usr/bin/aws', for (var i = 1; i < 100; i++) '--arg-$i=value-$i'];
      await pumpRequest(t, argv: argv, scale: scale);
      expect(t.takeException(), isNull);
      expect(find.text('Orden: 100 argumentos, uno por línea'), findsOneWidget);
      // Non-lazy: every line exists even off screen.
      for (final a in [argv.first, argv[50], argv.last]) {
        expect(find.text(a, skipOffstage: false), findsOneWidget);
      }
      expect(find.text('100', skipOffstage: false), findsOneWidget, reason: 'line numbers in the gutter');
      expect(approveOn(t), isFalse);
      await toEnd(t);
      expect(approveOn(t), isTrue);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a very long argument wraps whole, without overflow, at text scale 2', (t) async {
    final long = 'x' * 3000;
    await pumpRequest(t, argv: ['/bin/echo', long, 'tail\u202e'], scale: 2);
    expect(t.takeException(), isNull);
    expect(find.text(long, skipOffstage: false), findsOneWidget);
    expect(find.text('tail<U+202E>', skipOffstage: false), findsOneWidget);
    await toEnd(t);
    expect(approveOn(t), isTrue);
  });
}
