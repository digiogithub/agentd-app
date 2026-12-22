import 'dart:convert';
import 'dart:io';

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/stepup/approval_key.dart';
import 'package:agentd_app/src/stepup/broker_pins.dart';
import 'package:agentd_app/src/stepup/stepup.dart';
import 'package:agentd_app/src/team/codec.dart';
import 'package:agentd_app/src/team/keys.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:agentd_app/src/ui/panel_model.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/approval_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

// The approval card (SEN-US-0100) over the shared vectors of
// alchemai-sentinel: verify against a pinned broker, draw with the Display
// rule, approve only after the end was on screen, answer through agentd.
final vectors = {
  for (final v in (jsonDecode(File('test/stepup/testdata/vectors.json').readAsStringSync()) as List).cast<Map<String, dynamic>>()) v['name'] as String: v,
};

const id = 'appr1';

String envelopeOf(Map<String, dynamic> v) {
  final spki = b64urlDecode(v['broker_spki'] as String);
  return jsonEncode({'v': 2, 'request': b64urlEncode(utf8.encode(v['request'] as String)), 'broker': kidFromSpki(spki), 'sig': v['broker_sig']});
}

void main() {
  setUpAll(setUpUiTests);

  Future<(Fakes, SoftwareApprovalKey)> open(
    WidgetTester t,
    String vector, {
    bool pin = true,
    DateTime? now,
    double height = 844,
  }) async {
    final v = vectors[vector]!;
    final fakes = Fakes();
    fakes.board.approvalEnvelopes['h1/$id'] = envelopeOf(v);
    final key = SoftwareApprovalKey();
    await key.ensure();
    final pins = MemoryBrokerPins([if (pin) PinnedBroker.fromSpki(b64urlDecode(v['broker_spki'] as String), slot: '')]);
    await pumpUi(
      t,
      const ApprovalScreen(hostId: 'h1', approvalId: id, requester: 'claude@demo'),
      fakes: fakes,
      height: height,
      extraOverrides: [
        approvalKeyProvider.overrideWithValue(key),
        brokerPinsProvider.overrideWithValue(pins),
        stepUpClockProvider.overrideWithValue(() => now ?? DateTime.utc(2026, 12, 21, 22, 1)),
      ],
    );
    await settle(t);
    return (fakes, key);
  }

  bool enabled(WidgetTester t, String key) => t.widget<AppButton>(find.byKey(ValueKey(key))).onPressed != null;

  Future<void> scrollToEnd(WidgetTester t) async {
    await t.scrollUntilVisible(find.byKey(const Key('approval-end')), 400, scrollable: find.byType(Scrollable).first);
    await settle(t);
  }

  testWidgets('run: argv one per line with the Display rule, script text, declared labelled', (t) async {
    await open(t, 'run', height: 2400);
    expect(find.byKey(const Key('approval-card')), findsOneWidget);
    expect(find.textContaining('<U+202E>'), findsWidgets);
    expect(find.textContaining('\u202e'), findsNothing, reason: 'no raw bidi character is drawn');
    expect(find.text('Declarado por quien pide (no verificado)'), findsOneWidget);
    expect(find.textContaining('Puede ejecutarse una vez, en cualquier momento hasta las'), findsOneWidget);
    expect(find.textContaining('ahora'), findsNothing);
    expect(find.byKey(const Key('approval-script')), findsOneWidget);
    // The requester comes from agentd: inside the not-verified block.
    expect(find.text('Según agentd'), findsOneWidget);
    expect(find.textContaining('Pide '), findsNothing);
  });

  testWidgets('approve stays off until the end was on screen; one prompt; signed received bytes', (t) async {
    final (fakes, key) = await open(t, 'script-text-longest');
    expect(enabled(t, 'approval-approve'), isFalse);
    expect(find.byKey(const Key('approval-hint')), findsOneWidget);
    expect(enabled(t, 'approval-deny'), isTrue);
    await scrollToEnd(t);
    expect(enabled(t, 'approval-approve'), isTrue);
    await t.tap(find.byKey(const ValueKey('approval-approve')));
    await settle(t);
    expect(key.prompts, 1);
    final call = fakes.board.calls.singleWhere((c) => c.method == 'answerApproval');
    expect(call.session, id);
    final response = jsonDecode(call.arg as String) as Map<String, Object?>;
    expect(response['decision'], 'approve');
    final info = (await key.current())!;
    expect(response['device'], info.kid);
    final req = utf8.encode(vectors['script-text-longest']!['request'] as String);
    expect(es256Valid(spkiDer: info.spki, message: approvalMessage(req), derSig: b64urlDecode(response['sig'] as String)), isTrue);
  });

  testWidgets('script text not shown: the warning in its place', (t) async {
    await open(t, 'script-text-not-shown', height: 2400);
    expect(find.textContaining('Texto del script no mostrado'), findsOneWidget);
    expect(find.byKey(const Key('approval-script')), findsNothing);
  });

  testWidgets('window: each allowed command with effect and dirs', (t) async {
    await open(t, 'window', height: 2400);
    final r = parseRequest(utf8.encode(vectors['window']!['request'] as String));
    for (final (i, a) in r.allows.indexed) {
      expect(find.byKey(Key('approval-allow-$i')), findsOneWidget);
      expect(find.text(displayText(a.command)), findsWidgets);
      if (a.open) expect(find.textContaining('Puede ejecutar código o configuración'), findsWidgets);
    }
  });

  testWidgets('deny is one tap, no prompt', (t) async {
    final (fakes, key) = await open(t, 'export', height: 2400);
    expect(find.textContaining('no se puede retirar'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('approval-deny')));
    await settle(t);
    expect(key.prompts, 0);
    final call = fakes.board.calls.singleWhere((c) => c.method == 'answerApproval');
    expect(jsonDecode(call.arg as String), {'v': 2, 'id': parseRequest(utf8.encode(vectors['export']!['request'] as String)).id, 'decision': 'deny'});
  });

  testWidgets('unknown broker: no approve', (t) async {
    await open(t, 'run', pin: false, height: 2400);
    expect(find.textContaining('broker que este teléfono no conoce'), findsOneWidget);
    expect(enabled(t, 'approval-approve'), isFalse);
  });

  testWidgets('a refused request draws no card', (t) async {
    await open(t, 'reject-allows-hidden-character', height: 2400);
    expect(find.byKey(const Key('approval-problem')), findsOneWidget);
    expect(find.byKey(const Key('approval-card')), findsNothing);
    expect(enabled(t, 'approval-approve'), isFalse);
  });

  testWidgets('an expired request cannot be approved', (t) async {
    await open(t, 'run', now: DateTime.utc(2026, 12, 21, 22, 6), height: 2400);
    expect(find.text('La petición ha caducado.'), findsOneWidget);
    expect(enabled(t, 'approval-approve'), isFalse);
  });

  testWidgets('cancelled prompt sends nothing; a closed approval says so', (t) async {
    final (fakes, key) = await open(t, 'run', height: 2400);
    key.error = 'cancelled';
    await scrollToEnd(t);
    await t.tap(find.byKey(const ValueKey('approval-approve')));
    await settle(t);
    expect(fakes.board.calls.where((c) => c.method == 'answerApproval'), isEmpty);
    key.error = null;
    fakes.board.approvalError = const ApprovalException(ApprovalFailure.closed);
    await t.tap(find.byKey(const ValueKey('approval-approve')));
    await settle(t);
    expect(find.byKey(const Key('approval-error')), findsOneWidget);
    expect(find.text('Esta aprobación ya no está pendiente.'), findsOneWidget);
  });

  test('push data of an approval, with and without a session', () {
    final s = PushOpen.fromData({'v': '1', 'host': 'estudio', 'host_ref': 'h1', 'requester': 'claude@x', 'session': 'claude@x', 'reason': 'approval', 'approval_id': id})!;
    expect((s.reason, s.approvalId, s.session, s.isTeam), ('approval', id, 'claude@x', false));
    final h = PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'requester': 'human:jose', 'reason': 'approval', 'approval_id': id})!;
    expect((h.approvalId, h.session), (id, ''));
    expect(PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'reason': 'approval'}), isNull);
    expect(PushOpen.fromOpenKey('agentd-push:?host_ref=h1&reason=approval&approval_id=$id'), h);
  });

  test('the Panel lists approvals first', () {
    final p = buildPanel(boards: [
      HostBoard(hostId: 'h1', approvals: [PendingApproval(hostId: 'h1', id: id, requester: 'human:jose', createdAt: DateTime.utc(2026))], sessions: [
        BoardSession(hostId: 'h1', name: 'claude@x', questions: [AgentQuestion(id: 1, body: 'q', createdAt: DateTime.utc(2025))]),
      ]),
    ], sessions: const []);
    expect(p.waiting.first, isA<ApprovalWaiting>());
    expect(p.waiting.first.name, 'human:jose');
  });
}
