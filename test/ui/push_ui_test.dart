// Push in the app: the token is registered on the fakes' agentd hosts, a
// tapped permission push opens the session's chat, a question push the
// Panel, a team push Equipo > Pendientes, and Ajustes > Notificaciones push turns it off.

import 'dart:async';

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/platform/push.dart';
import 'package:agentd_app/src/ui/app.dart';
import 'package:agentd_app/src/ui/fakes/fake_repositories.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:agentd_app/src/ui/screens/team_screen.dart';
import 'package:agentd_app/src/ui/widgets/bottom_nav.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

class _Messaging implements PushMessaging {
  final taps = StreamController<PushOpen>.broadcast();
  @override
  Future<bool> init() async => true;
  @override
  Future<void> requestPermission() async {}
  @override
  Future<String?> token() async => 'tok';
  @override
  Stream<String> get tokenRefresh => const Stream.empty();
  @override
  Stream<PushOpen> get foreground => const Stream.empty();
  @override
  Stream<PushOpen> get opens => taps.stream;
  @override
  Future<PushOpen?> initialOpen() async => null;
}

Future<(_Messaging, FakePushRepository)> _pumpApp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 1600) * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final m = _Messaging();
  final repo = FakePushRepository();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [...Fakes().overrides, pushMessagingProvider.overrideWithValue(m), pushRepositoryProvider.overrideWithValue(repo)],
      child: const AgentdApp(),
    ),
  );
  await settle(tester);
  return (m, repo);
}

int _tab(WidgetTester tester) => tester.widget<AppBottomNav>(find.byType(AppBottomNav)).index;

void main() {
  setUp(setUpUiTests);

  testWidgets('registers on the online agentd hosts with their saved ids', (tester) async {
    final (_, repo) = await _pumpApp(tester);
    expect(repo.registered.keys, containsAll(['estudio', 'vps-hetzner']));
    expect(repo.registered.containsKey('portatil'), isFalse);
  });

  testWidgets('a permission push opens that chat; a question push the Panel', (tester) async {
    final (m, _) = await _pumpApp(tester);
    await tester.tap(find.text('Ajustes').last);
    await settle(tester);
    expect(_tab(tester), 4);

    m.taps.add(const PushOpen(hostId: 'estudio', session: 'claude@webapp', reason: 'permission'));
    await settle(tester);
    expect(find.byType(SessionScreen), findsOneWidget);
    expect(tester.widget<SessionScreen>(find.byType(SessionScreen)).session.name, 'claude@webapp');

    m.taps.add(const PushOpen(hostId: 'estudio', session: 'claude@webapp', reason: 'question', messageId: 3));
    await settle(tester, frames: 20);
    expect(find.byType(SessionScreen), findsNothing);
    expect(_tab(tester), 0);
  });

  testWidgets('a team push opens Equipo > Pendientes of that team', (tester) async {
    final (m, _) = await _pumpApp(tester);
    // On top of an open session: back to the shell first.
    m.taps.add(const PushOpen(hostId: 'estudio', session: 'claude@webapp', reason: 'permission'));
    await settle(tester);
    expect(find.byType(SessionScreen), findsOneWidget);

    final p = PushOpen.fromData({'v': '1', 'host_ref': 'h1', 'reason': 'team_ask', 'team': 'acme', 'ask': 'a17'});
    expect((p?.isTeam, p?.team, p?.ask, p?.session), (true, 'acme', 'a17', ''));
    m.taps.add(p!);
    await settle(tester, frames: 20);
    expect(find.byType(SessionScreen), findsNothing);
    final screen = tester.widget<TeamScreen>(find.byType(TeamScreen));
    expect((screen.hostId, screen.team, screen.initialTab), ('h1', 'acme', TeamTab.pendientes));

    // team_confirm too; a second push replaces the screen instead of stacking.
    m.taps.add(PushOpen.fromData({'v': '1', 'host_ref': 'estudio', 'reason': 'team_confirm', 'team': 'acme', 'ask': 'a18'})!);
    await settle(tester, frames: 20);
    expect(find.byType(TeamScreen), findsOneWidget);
    expect(tester.widget<TeamScreen>(find.byType(TeamScreen)).hostId, 'estudio');
  });

  testWidgets('a group join request push opens Equipo > Grupos with the request', (tester) async {
    final (m, _) = await _pumpApp(tester);
    final p = PushOpen.fromData({'v': '1', 'host_ref': 'estudio', 'reason': 'team_group_request', 'team': 'acme', 'group': 'ops', 'user': 'beto'});
    expect((p?.isTeam, p?.group, p?.user), (true, 'ops', 'beto'));
    m.taps.add(p!);
    await settle(tester, frames: 20);
    final screen = tester.widget<TeamScreen>(find.byType(TeamScreen));
    expect((screen.hostId, screen.team, screen.initialTab), ('estudio', 'acme', TeamTab.grupos));
    expect(find.byKey(const ValueKey('group-request-ops-beto')), findsOneWidget);
  });

  testWidgets('a team message push (team_direct) opens the Panel, where its card is', (tester) async {
    final (m, _) = await _pumpApp(tester);
    m.taps.add(const PushOpen(hostId: 'estudio', session: 'claude@webapp', reason: 'permission'));
    await settle(tester);
    expect(find.byType(SessionScreen), findsOneWidget);
    m.taps.add(PushOpen.fromData({'v': '1', 'host_ref': 'estudio', 'reason': 'team_direct', 'team': 'acme', 'message_id': '41'})!);
    await settle(tester, frames: 20);
    expect(find.byType(SessionScreen), findsNothing);
    expect(find.byType(TeamScreen), findsNothing);
    expect(_tab(tester), 0);
  });

  testWidgets('a lease escalation push opens Equipo > Tablero', (tester) async {
    final (m, _) = await _pumpApp(tester);
    m.taps.add(PushOpen.fromData({'v': '1', 'host_ref': 'estudio', 'reason': 'team_lease', 'team': 'acme', 'resource': 'ci-runner', 'lease': 'l12', 'cause': 'unanswered', 'user': 'jose', 'by': 'beto'})!);
    await settle(tester, frames: 20);
    final screen = tester.widget<TeamScreen>(find.byType(TeamScreen));
    expect((screen.hostId, screen.team, screen.initialTab), ('estudio', 'acme', TeamTab.tablero));
  });

  testWidgets('Notificaciones push off unregisters every host', (tester) async {
    final (_, repo) = await _pumpApp(tester);
    expect(repo.registered, isNotEmpty);
    await tester.tap(find.text('Ajustes').last);
    await settle(tester);
    final sw = find.byKey(const ValueKey('push-switch'));
    await tester.scrollUntilVisible(sw, 200, scrollable: find.descendant(of: find.byType(SettingsScreen), matching: find.byType(Scrollable)).first);
    await tester.ensureVisible(sw);
    await tester.pump();
    expect(find.text('Notificaciones push'), findsOneWidget);
    await tester.tap(find.descendant(of: sw, matching: find.byType(AppSwitch)));
    await settle(tester);
    expect(repo.registered, isEmpty);
  });
}
