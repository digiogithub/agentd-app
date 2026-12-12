// Several teams per host: join by link (paste, QR, deep link), unlink, the
// hub of each team, and the team.status "unlinked" event.

import 'dart:async';

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/app.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:agentd_app/src/ui/screens/team_link_screen.dart';
import 'package:agentd_app/src/ui/screens/team_screen.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderContainer, ProviderScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _key = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE';
const _bootstrap = 'agentd://team?v=1&u=https%3A%2F%2Fhub.two&r=zyxwvutsrqponmlkjihgfedc27&k=$_key&i=0123456789abcdef&c=$_key&t=lab';
final _member = '$_bootstrap&g=${'a' * 64}';
const _lab = TeamStatus(team: 'lab', user: 'jose', state: TeamLinkState.online, rosterVersion: 1, relayUrl: 'https://hub.two', hubRoute: 'zyxwvutsrqponmlkjihgfedc27');

Finder _k(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester, frames: 12);
}

List<String> _calls(Fakes f, String method) => [for (final c in f.team.calls) if (c.method == method) '${c.session}:${c.arg}'];

void main() {
  setUp(setUpUiTests);

  group('join', () {
    testWidgets('paste, pick the host, join, wait for an admin', (tester) async {
      final f = await pumpUi(tester, const TeamLinkScreen(), height: 1400);
      await tester.enterText(_k('team-link'), 'Link: $_member');
      await settle(tester);
      expect(find.descendant(of: _k('team-link-preview'), matching: find.text('lab')), findsOneWidget);
      expect(find.text('Hub hub.two · zyxwvu…'), findsOneWidget);
      // Two hosts with agentd: one has to be picked.
      expect(tester.widget<AppButton>(_k('team-link-join')).onPressed, isNull);
      await _tap(tester, _k('team-link-host-vps-hetzner'));
      await _tap(tester, _k('team-link-join'));
      expect(_calls(f, 'joinLink'), ['vps-hetzner:lab::']);
      expect(_k('team-waiting-admin'), findsOneWidget);
      expect(_k('team-genesis'), findsNothing);
      expect(find.textContaining('(lab) · vps-hetzner'), findsOneWidget);
    });

    testWidgets('a bootstrap invite goes on to create the team', (tester) async {
      await pumpUi(tester, const TeamLinkScreen(link: _bootstrap), height: 1400);
      await settle(tester);
      await _tap(tester, _k('team-link-host-estudio'));
      await _tap(tester, _k('team-link-join'));
      expect(_k('team-genesis-create'), findsOneWidget);
      expect(_k('team-waiting-admin'), findsNothing);
    });

    testWidgets('each refusal has its text and keeps the form', (tester) async {
      final f = await pumpUi(tester, const TeamLinkScreen(link: _bootstrap), height: 1500);
      await settle(tester);
      await _tap(tester, _k('team-link-host-estudio'));
      for (final (failure, text) in [
        (TeamFailure.conflict, 'ya está en un equipo llamado «lab»'),
        (TeamFailure.forbidden, 'Invitación rechazada'),
        (TeamFailure.invalid, 'no acepta el enlace'),
        (TeamFailure.unavailable, 'No se pudo llegar'),
      ]) {
        f.team.joinError = TeamException(failure);
        await _tap(tester, _k('team-link-join'));
        expect(find.descendant(of: _k('team-link-error'), matching: find.textContaining(text)), findsOneWidget);
      }
      final before = f.team.calls.length;
      await tester.enterText(_k('team-link-user'), 'Not Valid');
      await _tap(tester, _k('team-link-join'));
      expect(f.team.calls.length, before);
      expect(find.textContaining('solo admite minúsculas'), findsOneWidget);
    });

    testWidgets('a scanned QR fills it; another text is refused', (tester) async {
      String? code = 'https://example.com';
      await pumpUi(tester, const TeamLinkScreen(), height: 1400, extraOverrides: [teamQrScannerProvider.overrideWithValue((_) async => code)]);
      await _tap(tester, find.text('Escanear QR'));
      expect(find.text('Ese QR no es una invitación de equipo'), findsOneWidget);
      code = _member;
      await _tap(tester, find.text('Escanear QR'));
      expect(_k('team-link-preview'), findsOneWidget);
      await tester.enterText(_k('team-link'), 'agentd://team?v=1');
      await settle(tester);
      expect(_k('team-link-invalid'), findsOneWidget);
    });

    testWidgets('an agentd://team link opens the screen filled in', (tester) async {
      tester.view.physicalSize = const Size(390, 1400) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final links = StreamController<Uri>();
      addTearDown(links.close);
      await tester.pumpWidget(ProviderScope(overrides: [...Fakes().overrides, appLinksProvider.overrideWithValue(links.stream)], child: const AgentdApp()));
      await tester.pump();
      links.add(Uri.parse(_member));
      await settle(tester, frames: 12);
      expect(find.text('Unirse a un equipo'), findsOneWidget);
      expect(_k('team-link-preview'), findsOneWidget);
    });

    testWidgets('Ajustes offers it when no host has a team', (tester) async {
      final f = Fakes();
      f.team.linked = false;
      await pumpUi(tester, const Scaffold(body: SettingsScreen()), fakes: f, height: 3600);
      await settle(tester);
      await _tap(tester, _k('team-link-open'));
      expect(_k('team-link'), findsOneWidget);
    });
  });

  group('unlink', () {
    const screen = TeamScreen(hostId: 'estudio', team: 'acme');

    testWidgets('confirm, then the result says the roster still lists the host', (tester) async {
      final f = await pumpUi(tester, screen);
      await settle(tester);
      await _tap(tester, _k('team-unlink'));
      await _tap(tester, find.text('Cancelar'));
      expect(_calls(f, 'unlink'), isEmpty);
      await _tap(tester, _k('team-unlink'));
      await _tap(tester, _k('team-dialog-confirm'));
      expect(_calls(f, 'unlink'), ['estudio:acme:false']);
      expect(find.textContaining('pide a un admin que lo quite'), findsOneWidget);
      await _tap(tester, find.text('Entendido'));
      expect(_k('team-unlinked'), findsOneWidget);
    });

    testWidgets('the only admin host: a second confirmation forces it', (tester) async {
      final f = Fakes();
      f.team.onlyAdminHost = true;
      await pumpUi(tester, screen, fakes: f);
      await settle(tester);
      await _tap(tester, _k('team-unlink'));
      await _tap(tester, _k('team-dialog-confirm'));
      expect(find.textContaining('this host is the only admin host'), findsOneWidget);
      expect(_calls(f, 'unlink'), ['estudio:acme:false']);
      await _tap(tester, _k('team-dialog-confirm'));
      expect(_calls(f, 'unlink'), ['estudio:acme:false', 'estudio:acme:true']);
      expect(_k('team-unlink-result'), findsOneWidget);
    });

    testWidgets('hidden on a daemon without team_unlink', (tester) async {
      final f = Fakes();
      f.team.unlinkSupported = false;
      await pumpUi(tester, screen, fakes: f);
      await settle(tester);
      expect(_k('team-hub'), findsOneWidget);
      expect(_k('team-unlink'), findsNothing);
    });

    testWidgets('unlinked from elsewhere: an open screen says so', (tester) async {
      final f = await pumpUi(tester, screen);
      await settle(tester);
      f.team.emitUnlinked('vps-hetzner', 'acme');
      await settle(tester);
      expect(_k('team-unlinked'), findsNothing, reason: 'the same team on another host');
      f.team.emitUnlinked('estudio', 'acme');
      await settle(tester);
      expect(_k('team-unlinked'), findsOneWidget);
    });
  });

  testWidgets('two teams on one host and one team on two hosts', (tester) async {
    final f = Fakes();
    f.team.extra['estudio'] = [_lab];
    await pumpUi(tester, const Scaffold(body: SettingsScreen()), fakes: f, height: 3600);
    await settle(tester);
    for (final row in ['estudio-acme', 'estudio-lab', 'vps-hetzner-acme']) {
      expect(_k('team-host-$row'), findsOneWidget);
    }
    expect(find.text('Hub hub.two · zyxwvu…'), findsOneWidget);
    f.team.emitUnlinked('estudio', 'acme');
    await settle(tester);
    expect(_k('team-host-estudio-acme'), findsNothing);
    expect(_k('team-host-estudio-lab'), findsOneWidget);
    expect(_k('team-host-vps-hetzner-acme'), findsOneWidget);
  });

  test('an unlinked team goes even when the next read fails', () async {
    final f = Fakes();
    f.team.extra['estudio'] = [_lab];
    final c = ProviderContainer(overrides: f.overrides);
    addTearDown(c.dispose);
    c.listen(teamStatusProvider('estudio'), (_, _) {});
    await c.read(teamStatusProvider('estudio').future);
    const k = (host: 'estudio', team: 'acme');
    c.read(teamBoardViewProvider(k).notifier).set((scope: TeamBoardScope.team, group: ''));
    f.team.error = const TeamException(TeamFailure.unavailable);
    f.team.emitUnlinked('estudio', 'acme');
    await pumpEventQueue();
    expect([for (final t in c.read(teamStatusProvider('estudio')).value!) t.team], ['lab']);
    expect(c.read(teamBoardViewProvider(k)).scope, TeamBoardScope.groups);
  });

  test('a limited or guest relay device cannot manage teams', () {
    HostConfig relay({RelayScope scope = RelayScope.operate, String kind = 'owner', List<String> sessions = const []}) => HostConfig(
      id: 'h',
      name: 'h',
      host: 'r',
      user: '',
      transport: HostTransport.relay,
      relay: RelayHostInfo(relayUrl: 'https://r', route: 'r', hostKey: 'k', deviceId: 'd', scope: scope, kind: kind, label: 'h', sessions: sessions),
    );
    expect(relay().canManageTeams, isTrue);
    expect(relay(scope: RelayScope.view).canManageTeams, isFalse);
    expect(relay(kind: 'guest').canManageTeams, isFalse);
    expect(relay(sessions: ['a']).canManageTeams, isFalse);
  });
}
