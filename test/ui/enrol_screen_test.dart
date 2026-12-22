import 'dart:convert';
import 'dart:io';

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/stepup/approval_key.dart';
import 'package:agentd_app/src/stepup/broker_pins.dart';
import 'package:agentd_app/src/stepup/enrol.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/approval_screen.dart';
import 'package:agentd_app/src/ui/screens/brokers_screen.dart';
import 'package:agentd_app/src/ui/screens/enrol_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

final plain = (jsonDecode(File('test/stepup/testdata/enroll-vectors.json').readAsStringSync()) as List).first as Map<String, dynamic>;
final id = plain['id'] as String;

void main() {
  setUpAll(setUpUiTests);

  Future<(Fakes, MemoryBrokerPins, SoftwareApprovalKey)> pump(WidgetTester t, Widget w, {bool courier = true, String? scanned}) async {
    final fakes = Fakes();
    if (courier) {
      fakes.board.approvalEnvelopes['estudio/$id.0000aaaa'] = jsonEncode({'v': 2, 'enroll': id});
      fakes.board.set(HostBoard(hostId: 'estudio', approvals: [PendingApproval(hostId: 'estudio', id: '$id.0000aaaa', requester: 'human:jose', createdAt: DateTime.utc(2026, 12, 22))]));
    }
    final pins = MemoryBrokerPins();
    final keys = SoftwareApprovalKey();
    await pumpUi(t, w, fakes: fakes, height: 1400, extraOverrides: [
      approvalKeyProvider.overrideWithValue(keys),
      brokerPinsProvider.overrideWithValue(pins),
      qrScannerProvider.overrideWithValue((_) async => scanned),
    ]);
    await settle(t);
    return (fakes, pins, keys);
  }

  Future<void> tap(WidgetTester t, String key) async {
    await t.ensureVisible(find.byKey(Key(key)));
    await t.tap(find.byKey(Key(key)));
    await settle(t, frames: 10);
  }

  testWidgets('scan, sign once, deliver to the courier, compare, pin only on match', (t) async {
    final (fakes, pins, keys) = await pump(t, const EnrolScreen(), scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    expect(find.text('workstation'), findsOneWidget);
    expect(find.textContaining(plain['code'] as String), findsNothing, reason: 'the code is never shown');
    await t.enterText(find.byKey(const Key('enrol-name')), 'Pixel');
    await tap(t, 'enrol-create');
    expect(keys.prompts, 1);
    final call = fakes.board.calls.singleWhere((c) => c.method == 'answerApproval');
    expect(call.session, '$id.0000aaaa');
    final answer = jsonDecode(call.arg as String) as Map<String, Object?>;
    expect((answer['id'], answer['decision'], answer['name']), (id, 'enroll', 'Pixel'));
    expect(find.byKey(const Key('enrol-compare')), findsOneWidget);
    expect(find.textContaining('Eso no significa que el alta esté hecha'), findsOneWidget);
    expect(find.textContaining('atestación del hardware'), findsOneWidget);
    expect(await pins.list(), isEmpty);
    await tap(t, 'enrol-match');
    expect((await pins.list()).single.kid, plain['broker_kid']);
    expect(find.byKey(const Key('enrol-done')), findsOneWidget);
  });

  testWidgets('a courier that asks again gets the answer again while the code is on screen', (t) async {
    final (fakes, _, _) = await pump(t, const EnrolScreen(), scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    await tap(t, 'enrol-create');
    expect(find.byKey(const Key('enrol-compare')), findsOneWidget);
    fakes.board.approvalEnvelopes['estudio/$id.0000bbbb'] = jsonEncode({'v': 2, 'enroll': id});
    fakes.board.set(HostBoard(hostId: 'estudio', approvals: [PendingApproval(hostId: 'estudio', id: '$id.0000bbbb', requester: 'human:jose', createdAt: DateTime.utc(2026, 12, 22, 0, 1))]));
    await t.pump(const Duration(seconds: 4));
    await settle(t, frames: 10);
    final answered = fakes.board.calls.where((c) => c.method == 'answerApproval').map((c) => c.session).toList();
    expect(answered, ['$id.0000aaaa', '$id.0000bbbb']);
    expect(find.byKey(const Key('enrol-copy')), findsOneWidget, reason: 'copy stays next to the code');
    await tap(t, 'enrol-match');
  });

  testWidgets('an unreachable host is tried again', (t) async {
    final (fakes, _, _) = await pump(t, const EnrolScreen(), scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    fakes.board.approvalError = const ApprovalException(ApprovalFailure.unavailable);
    await tap(t, 'enrol-create');
    expect(find.byKey(const Key('enrol-compare')), findsNothing);
    fakes.board.approvalError = null;
    await t.pump(const Duration(seconds: 4));
    await settle(t, frames: 10);
    expect(fakes.board.calls.where((c) => c.method == 'answerApproval').length, greaterThanOrEqualTo(1));
    expect(find.byKey(const Key('enrol-compare')), findsOneWidget);
    await tap(t, 'enrol-match');
  });

  testWidgets('leaving before confirming deletes the new key', (t) async {
    final (_, pins, keys) = await pump(t, const EnrolScreen(), scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    await tap(t, 'enrol-create');
    expect(keys.lastSlot, isNotNull);
    final slot = keys.lastSlot!;
    expect(await keys.current(slot: slot), isNotNull);
    await t.pumpWidget(const SizedBox());
    await settle(t);
    expect(await keys.current(slot: slot), isNull);
    expect(await pins.list(), isEmpty);
  });

  testWidgets('no match: nothing pinned, the key goes', (t) async {
    final (_, pins, keys) = await pump(t, const EnrolScreen(), scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    await tap(t, 'enrol-create');
    await tap(t, 'enrol-mismatch');
    expect(await pins.list(), isEmpty);
    expect(await keys.current(slot: keys.lastSlot!), isNull);
    expect(find.byKey(const Key('enrol-error')), findsOneWidget);
  });

  testWidgets('a QR of another enrolment is refused when a courier opened the screen', (t) async {
    await pump(t, const EnrolScreen(expectId: 'ffffffffffffffffffffffff'), scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    expect(find.textContaining('Ese QR es de otra alta'), findsOneWidget);
    expect(find.byKey(const Key('enrol-name')), findsNothing);
  });

  testWidgets('without a courier it waits and offers the answer to copy', (t) async {
    await pump(t, const EnrolScreen(), courier: false, scanned: plain['uri'] as String);
    await tap(t, 'enrol-scan');
    await tap(t, 'enrol-create');
    expect(find.textContaining('sentinel device courier $id'), findsOneWidget);
    await tap(t, 'enrol-copy');
    expect(find.byKey(const Key('enrol-compare')), findsOneWidget);
  });

  testWidgets('a courier approval opens the enrolment view; deny ends it', (t) async {
    final (fakes, _, _) = await pump(t, ApprovalScreen(hostId: 'estudio', approvalId: '$id.0000aaaa'));
    expect(find.byKey(const Key('approval-courier')), findsOneWidget);
    expect(find.byKey(const Key('approval-card')), findsNothing);
    await tap(t, 'approval-courier-deny');
    final call = fakes.board.calls.singleWhere((c) => c.method == 'answerApproval');
    expect(jsonDecode(call.arg as String), {'v': 2, 'id': id, 'decision': 'deny'});
  });

  testWidgets('brokers screen lists and forgets pins', (t) async {
    final fakes = Fakes();
    final pins = MemoryBrokerPins();
    final keys = SoftwareApprovalKey();
    final e = await keys.ensure(slot: plain['broker_kid'] as String);
    await pins.pin(PinnedBroker.fromSpki(EnrolQr.parse(plain['uri'] as String).brokerSpki, host: 'workstation', deviceKid: e.kid, attested: true));
    await pumpUi(t, const BrokersScreen(), fakes: fakes, extraOverrides: [approvalKeyProvider.overrideWithValue(keys), brokerPinsProvider.overrideWithValue(pins)]);
    await settle(t);
    expect(find.text('workstation'), findsOneWidget);
    expect(find.text('Hardware atestado'), findsOneWidget);
    await t.tap(find.text('Olvidar'));
    await settle(t);
    await t.tap(find.byKey(const Key('brokers-forget-ok')));
    await settle(t);
    expect(find.byKey(const Key('brokers-empty')), findsOneWidget);
    expect(await keys.current(slot: plain['broker_kid'] as String), isNull);
  });

  test('findCourier picks the newest pending courier with the id', () async {
    final f = Fakes();
    f.board.approvalEnvelopes['h/a'] = jsonEncode({'v': 2, 'enroll': id});
    f.board.approvalEnvelopes['h/b'] = jsonEncode({'v': 2, 'enroll': id});
    f.board.approvalEnvelopes['h/c'] = jsonEncode({'v': 2, 'enroll': 'ffffffffffffffffffffffff'});
    f.board.approvalEnvelopes['h/d'] = '{"v":2,"enroll":"$id","x":1}';
    final b = HostBoard(hostId: 'h', approvals: [
      PendingApproval(hostId: 'h', id: 'a', createdAt: DateTime.utc(2026, 1, 1)),
      PendingApproval(hostId: 'h', id: 'b', createdAt: DateTime.utc(2026, 1, 2)),
      PendingApproval(hostId: 'h', id: 'c', createdAt: DateTime.utc(2026, 1, 3)),
      PendingApproval(hostId: 'h', id: 'd', createdAt: DateTime.utc(2026, 1, 4)),
    ]);
    expect((await findCourier(f.board, [b], id))!.id, 'b');
    expect(await findCourier(f.board, [b], '0' * 24), isNull);
  });
}
