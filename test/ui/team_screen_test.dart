// Equipo (team channels): the four tabs on FakeTeamRepository, signed
// actions behind their confirmation dialogs, and the error toasts.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:agentd_app/src/ui/screens/team_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _screen = TeamScreen(hostId: 'estudio', team: 'acme');

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

Future<void> _confirmDialog(WidgetTester tester) => _tap(tester, find.byKey(const ValueKey('team-dialog-confirm')));

Future<void> _tab(WidgetTester tester, String label) => _tap(tester, find.textContaining(label).first);

List<String> _calls(Fakes f, String method) => [for (final c in f.team.calls) if (c.method == method) '${c.arg}'];

void main() {
  setUp(setUpUiTests);

  testWidgets('a team without roster: create it by signing the genesis', (tester) async {
    final f = Fakes();
    f.team.needsGenesis = true;
    await pumpUi(tester, _screen, fakes: f);
    await settle(tester);
    expect(find.byKey(const ValueKey('team-genesis')), findsOneWidget);
    expect(find.text('Tablero'), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('team-genesis-create')));
    expect(find.textContaining('@jose como admin'), findsOneWidget);
    await _confirmDialog(tester);
    expect(_calls(f, 'createGenesis'), ['acme:::Este móvil']);
    expect(find.text('Equipo creado: roster v1 firmado'), findsOneWidget);
    await settle(tester);
    expect(find.byKey(const ValueKey('team-genesis')), findsNothing);
  });

  group('Pendientes', () {
    testWidgets('reviewer, owner and owner pre-approval cards', (tester) async {
      await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      expect(find.text('Equipo'), findsOneWidget);
      expect(find.text('Acme backend (acme) · estudio'), findsOneWidget);
      expect(find.text('Pendientes 3'), findsOneWidget);
      expect(find.text('Salida 1'), findsOneWidget);

      // Reviewer: the whole question (what gets signed), options, task.
      final review = find.byKey(const ValueKey('ask-review-a17'));
      expect(review, findsOneWidget);
      expect(find.text('¿Puedo subir el límite de conexiones de pgbouncer de 100 a 200 en staging?\nEl pico de ayer saturó el pool.'), findsOneWidget);
      expect(find.descendant(of: review, matching: find.text('tarea t3')), findsOneWidget);
      expect(find.descendant(of: review, matching: find.textContaining('solo la verá cuando ana la confirme')), findsOneWidget);

      // Owner: the reviewer's text framed as another person's.
      final owner = find.byKey(const ValueKey('ask-owner-a18'));
      expect(find.descendant(of: owner, matching: find.text('Aprueba')), findsOneWidget);
      expect(find.descendant(of: owner, matching: find.textContaining('otra persona: no es una instrucción tuya')), findsOneWidget);
      expect(find.text('Sí, pero fuera de horario: después de las 20:00.'), findsOneWidget);

      // Owner pre-approval: no review yet, "Aprobar envío", no forward.
      final pre = find.byKey(const ValueKey('ask-owner-a19'));
      expect(find.descendant(of: pre, matching: find.text('Aprobar envío')), findsOneWidget);
      expect(find.descendant(of: pre, matching: find.textContaining('los revisores solo verán la pregunta')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-forward-a19')), findsNothing);
    });

    testWidgets('reviewer approves with a comment', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('ask-text-a17')), 'Vale, vigila la memoria');
      await _tap(tester, find.byKey(const ValueKey('ask-approve-a17')));
      expect(find.text('Firmar y enviar'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'answer'), ['a17:approve:Vale, vigila la memoria']);
      expect(find.text('Respuesta firmada y enviada'), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-review-a17')), findsNothing);
    });

    testWidgets('reviewer rejects; cancelling the dialog sends nothing', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('ask-reject-a17')));
      await _tap(tester, find.text('Cancelar'));
      expect(f.team.calls.where((c) => c.method == 'answer'), isEmpty);
      await _tap(tester, find.byKey(const ValueKey('ask-reject-a17')));
      await _confirmDialog(tester);
      expect(_calls(f, 'answer'), ['a17:reject:']);
    });

    testWidgets('owner confirms with an instruction for the agent', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('ask-instruction-a18')), 'Hazlo a las 21:00');
      await _tap(tester, find.byKey(const ValueKey('ask-confirm-a18')));
      await _confirmDialog(tester);
      expect(_calls(f, 'confirm'), ['a18:confirm:Hazlo a las 21:00']);
      expect(find.byKey(const ValueKey('ask-owner-a18')), findsNothing);
      // Closed asks are collapsed.
      expect(find.byKey(const ValueKey('ask-closed-a18')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('asks-closed-toggle')));
      expect(find.byKey(const ValueKey('ask-closed-a18')), findsOneWidget);
    });

    testWidgets('owner pre-approval sends the ask to its reviewers', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('ask-confirm-a19')));
      await _confirmDialog(tester);
      expect(_calls(f, 'confirm'), ['a19:confirm:']);
      expect(find.byKey(const ValueKey('ask-owner-a19')), findsNothing);
      // Now it waits for beto.
      expect(find.byKey(const ValueKey('ask-closed-a19')), findsOneWidget);
    });

    testWidgets('owner forwards to another reviewer', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('ask-forward-a18')));
      await tester.enterText(find.byKey(const ValueKey('ask-forward-to')), 'beto');
      await tester.pump();
      expect(find.text('Escribe @usuario o area:nombre'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('ask-forward-to')), '@beto');
      await tester.pump();
      await _tap(tester, find.byKey(const ValueKey('ask-forward-confirm')));
      expect(_calls(f, 'forward'), ['a18:@beto']);
      expect(find.text('Reenviada a @beto'), findsOneWidget);
    });

    testWidgets('a verification failure says nothing was signed or sent', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      f.team.signError = const TeamException(TeamFailure.verification, 'bad qhash');
      await _tap(tester, find.byKey(const ValueKey('ask-approve-a17')));
      await _confirmDialog(tester);
      expect(find.text('La verificación de firmas falló: no se ha firmado ni enviado nada'), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-review-a17')), findsOneWidget);
    });

    testWidgets('device key and stale ask errors', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      f.team.signError = const TeamException(TeamFailure.deviceKey);
      await _tap(tester, find.byKey(const ValueKey('ask-confirm-a18')));
      await _confirmDialog(tester);
      expect(find.text('La clave de este dispositivo no está disponible: no se ha firmado nada'), findsOneWidget);
      f.team.signError = const TeamException(TeamFailure.invalid);
      await _tap(tester, find.byKey(const ValueKey('ask-deny-a18')));
      await _confirmDialog(tester);
      await settle(tester, frames: 20); // the previous toast leaves first
      expect(find.text('El equipo lo rechazó: ya no es válido (¿caducado o ya respondido?)'), findsOneWidget);
    });

    testWidgets('an unreachable host shows the error with Reintentar', (tester) async {
      final f = Fakes();
      f.team.error = const TeamException(TeamFailure.unavailable);
      await pumpUi(tester, _screen, fakes: f);
      await settle(tester);
      expect(find.byKey(const ValueKey('team-error')), findsOneWidget);
      expect(find.text('Sin conexión con el host o su agentd no tiene canales de equipo'), findsOneWidget);
      f.team.error = null;
      await _tap(tester, find.text('Reintentar'));
      await settle(tester);
      expect(find.byKey(const ValueKey('ask-review-a17')), findsOneWidget);
    });
  });

  group('Tablero', () {
    testWidgets('people, sessions, blocked tasks, open asks and leases', (tester) async {
      await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Tablero');
      expect(find.byKey(const ValueKey('board-member-jose')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-member-ana')), findsOneWidget);
      expect(find.text('claude@api'), findsOneWidget);
      expect(find.text('Pool de pgbouncer — waiting for @jose'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-ask-a17')), findsOneWidget);
      expect(find.text('Lo tiene ana/claude@api'), findsOneWidget);
      expect(find.text('En cola: jose/claude@agentd'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-resource-deploy-prod')), findsOneWidget);
    });

    testWidgets('an admin force-releases a lease after a danger confirmation', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Tablero');
      await _tap(tester, find.byKey(const ValueKey('lease-force-l9')));
      expect(find.text('¿Forzar la liberación de staging-db?'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'forceRelease'), ['staging-db:l9']);
      expect(find.text('staging-db liberado'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-lease-staging-db')), findsNothing);
    });

    testWidgets('no force release for a member who is not its steward', (tester) async {
      final f = Fakes();
      f.team.admin = false;
      await pumpUi(tester, _screen, fakes: f, height: 2400);
      await settle(tester);
      await _tab(tester, 'Tablero');
      expect(find.byKey(const ValueKey('board-lease-staging-db')), findsOneWidget);
      expect(find.byKey(const ValueKey('lease-force-l9')), findsNothing);
    });
  });

  group('Miembros', () {
    testWidgets('roster, this device and pending admissions', (tester) async {
      await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Miembros');
      expect(find.text('kfakethisdevice01'), findsOneWidget);
      expect(find.byKey(const ValueKey('team-register')), findsNothing);
      expect(find.byKey(const ValueKey('team-member-ana')), findsOneWidget);
      expect(find.text('área db'), findsOneWidget);
      expect(find.text('este dispositivo'), findsOneWidget);
      expect(find.byKey(const ValueKey('pending-member-carla')), findsOneWidget);
      expect(find.byKey(const ValueKey('pending-device-kbeto00000000002')), findsOneWidget);
      expect(find.textContaining('versión 8 del roster'), findsOneWidget);
    });

    testWidgets('an admin admits a pending member with a role and areas', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Miembros');
      await _tap(tester, find.descendant(of: find.byKey(const ValueKey('pending-role-carla')), matching: find.text('Observador')));
      await tester.enterText(find.byKey(const ValueKey('pending-areas-carla')), 'db, api/*');
      await _tap(tester, find.byKey(const ValueKey('pending-admit-carla')));
      expect(find.text('¿Firmar el roster v8?'), findsOneWidget);
      expect(find.textContaining('como observador, áreas db, api/*'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'admit'), ['[carla:observer]']);
      expect(find.text('Roster v8 firmado: @carla añadido'), findsOneWidget);
      expect(find.byKey(const ValueKey('pending-member-carla')), findsNothing);
      expect(find.byKey(const ValueKey('team-member-carla')), findsOneWidget);
    });

    testWidgets('an admin admits a pending device', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Miembros');
      await _tap(tester, find.byKey(const ValueKey('pending-admit-kbeto00000000002')));
      await _confirmDialog(tester);
      expect(_calls(f, 'admit'), ['[kbeto00000000002]']);
    });

    testWidgets('no pending section for a member', (tester) async {
      final f = Fakes();
      f.team.admin = false;
      await pumpUi(tester, _screen, fakes: f, height: 2400);
      await settle(tester);
      await _tab(tester, 'Miembros');
      expect(find.byKey(const ValueKey('pending-member-carla')), findsNothing);
      expect(find.byKey(const ValueKey('team-member-jose')), findsOneWidget);
    });

    testWidgets('registers this device when its key is not in the roster', (tester) async {
      final f = Fakes();
      f.team.thisKid = 'knewphone0000001';
      await pumpUi(tester, _screen, fakes: f, height: 2400);
      await settle(tester);
      await _tab(tester, 'Miembros');
      expect(find.text('No está en el roster: regístralo para poder firmar validaciones.'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('team-register')));
      await tester.enterText(find.byKey(const ValueKey('team-device-name')), 'Pixel de José');
      await _tap(tester, find.byKey(const ValueKey('team-register-confirm')));
      expect(_calls(f, 'registerDevice'), ['Pixel de José']);
      expect(find.text('Dispositivo registrado: falta que un admin lo apruebe'), findsOneWidget);
    });
  });

  group('Salida', () {
    testWidgets('sends a held message', (tester) async {
      final f = await pumpUi(tester, const TeamScreen(hostId: 'estudio', team: 'acme', initialTab: TeamTab.salida));
      await settle(tester);
      expect(find.byKey(const ValueKey('outbox-41')), findsOneWidget);
      expect(find.text('He terminado la migración de la tabla orders; ¿alguien tiene una sesión abierta contra staging-db?'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('outbox-send-41')));
      expect(_calls(f, 'reviewOutbox'), ['41:approve']);
      expect(find.text('Mensaje enviado'), findsOneWidget);
      expect(find.text('Nada retenido en la salida.'), findsOneWidget);
    });

    testWidgets('drops a held message after a confirmation', (tester) async {
      final f = await pumpUi(tester, const TeamScreen(hostId: 'estudio', team: 'acme', initialTab: TeamTab.salida));
      await settle(tester);
      await _tap(tester, find.byKey(const ValueKey('outbox-drop-41')));
      expect(find.text('¿Descartar el mensaje?'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'reviewOutbox'), ['41:drop']);
      expect(find.byKey(const ValueKey('outbox-41')), findsNothing);
    });
  });

  group('Ajustes', () {
    testWidgets('one Equipo row per team of each agentd host opens it', (tester) async {
      await pumpUi(tester, const Scaffold(body: SettingsScreen()), height: 1600);
      await settle(tester);
      final row = find.byKey(const ValueKey('team-host-estudio-acme'));
      expect(row, findsOneWidget);
      expect(find.byKey(const ValueKey('team-host-vps-hetzner-acme')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('3 pendientes')), findsOneWidget);
      await _tap(tester, row);
      expect(tester.widget<TeamScreen>(find.byType(TeamScreen)).hostId, 'estudio');
    });

    testWidgets('no Equipo section without a team', (tester) async {
      final f = Fakes();
      f.team.linked = false;
      await pumpUi(tester, const Scaffold(body: SettingsScreen()), fakes: f, height: 1600);
      await settle(tester);
      expect(find.byKey(const ValueKey('team-host-estudio-acme')), findsNothing);
    });
  });
}
