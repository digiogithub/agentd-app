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
      expect(find.textContaining(RegExp(r'^Lo pide jose/claude@agentd · (lo liberará en|prometió liberarlo) ')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-resource-deploy-prod')), findsOneWidget);
    });

    testWidgets('a lease escalation shows on its card until the lease ends', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Tablero');
      expect(find.byKey(const ValueKey('lease-escalation-l9')), findsNothing);
      const host = 'estudio';
      f.team.emitLease(host, lease: 'l9', resource: 'staging-db', state: 'requested', reason: 'unanswered');
      await settle(tester);
      expect(find.descendant(of: find.byKey(const ValueKey('lease-escalation-l9')), matching: find.text('El titular no ha respondido')), findsOneWidget);
      f.team.emitLease(host, lease: 'l9', resource: 'staging-db', state: 'requested', reason: 'eta_passed');
      await settle(tester);
      expect(find.descendant(of: find.byKey(const ValueKey('lease-escalation-l9')), matching: find.text('Pasó la hora prometida')), findsOneWidget);
      f.team.emitLease(host, lease: 'l9', resource: 'staging-db', state: 'released');
      await settle(tester);
      expect(find.byKey(const ValueKey('lease-escalation-l9')), findsNothing);
    });

    testWidgets('the owner answers for its session: escalated lease from the hub listing', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2600);
      await settle(tester);
      await _tab(tester, 'Tablero');
      // ci-runner: held by jose/claude@agentd, asked by beto, escalated (unanswered) by the hub.
      expect(find.byKey(const ValueKey('lease-escalation-l12')), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Lo pide beto/codex@web hace .+ · sin respuesta$')), findsOneWidget);
      // Not for a lease another user holds.
      expect(find.byKey(const ValueKey('lease-respond-release-l9')), findsNothing);

      await _tap(tester, find.byKey(const ValueKey('lease-respond-eta-l12')));
      await _tap(tester, find.byKey(const ValueKey('lease-eta-30')));
      expect(_calls(f, 'respondLease'), ['l12:eta:30']);
      expect(find.text('ci-runner: respondido «en 30 min»'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('lease-respond-release-l12')));
      expect(find.text('¿Liberar ci-runner?'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'respondLease'), ['l12:eta:30', 'l12:release']);
      expect(find.byKey(const ValueKey('board-lease-ci-runner')), findsNothing);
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

  group('Tablero: vista por grupos', () {
    testWidgets('my groups by default, one group, the whole team (admins)', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      await _tab(tester, 'Tablero');
      expect(_calls(f, 'board').last, 'groups:');
      expect(find.byKey(const ValueKey('board-view-mine')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-view-group-backend')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-view-group-ops')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-view-group-web')), findsNothing, reason: 'not my group');
      expect(find.byKey(const ValueKey('board-view-team')), findsOneWidget);
      // Default: my groups and ungrouped sessions; each row tagged with its group.
      expect(find.text('claude@api'), findsOneWidget);
      expect(find.text('claude@docs'), findsOneWidget);
      expect(find.text('codex@web'), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('board-session-group-claude@api')), matching: find.text('Backend')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-session-group-claude@docs')), findsNothing);

      await _tap(tester, find.byKey(const ValueKey('board-view-group-backend')));
      expect(_calls(f, 'board').last, 'groups:backend');
      expect(find.text('Solo las sesiones del grupo Backend.'), findsOneWidget);
      expect(find.text('claude@docs'), findsNothing);
      expect(find.text('claude@api'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('board-view-team')));
      expect(_calls(f, 'board').last, 'team:');
      expect(find.text('codex@web'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-session-group-codex@web')), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('board-view-mine')));
      expect(_calls(f, 'board').last, 'groups:');
      expect(find.text('codex@web'), findsNothing);
    });

    testWidgets('no "Todo el equipo" for a member', (tester) async {
      final f = Fakes();
      f.team.admin = false;
      await pumpUi(tester, _screen, fakes: f, height: 2400);
      await settle(tester);
      await _tab(tester, 'Tablero');
      expect(find.byKey(const ValueKey('board-view-mine')), findsOneWidget);
      expect(find.byKey(const ValueKey('board-view-team')), findsNothing);
    });
  });

  group('Grupos', () {
    Future<Fakes> open(WidgetTester tester, {Fakes? fakes}) async {
      final f = await pumpUi(tester, const TeamScreen(hostId: 'estudio', team: 'acme', initialTab: TeamTab.grupos), fakes: fakes, height: 2400);
      await settle(tester);
      return f;
    }

    Finder inGroup(String g, Finder m) => find.descendant(of: find.byKey(ValueKey('group-$g')), matching: m);

    testWidgets('lists groups with mode, members, my role and the roster pin', (tester) async {
      await open(tester);
      expect(find.text('Grupos 1'), findsOneWidget, reason: "beto's request to ops, which I own");
      expect(find.text('TUS GRUPOS · 2'), findsOneWidget);
      expect(find.text('OTROS GRUPOS · 2'), findsOneWidget);
      expect(inGroup('backend', find.text('Backend')), findsOneWidget);
      expect(inGroup('backend', find.text('tú: miembro')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-pinned-backend')), findsOneWidget);
      expect(inGroup('backend', find.textContaining('2 miembros')), findsOneWidget);
      expect(inGroup('backend', find.text('#backend  #backend-ci')), findsOneWidget);
      expect(inGroup('ops', find.text('tú: propietario')), findsOneWidget);
      expect(inGroup('ops', find.text('con aprobación')), findsOneWidget);
      expect(inGroup('sec', find.text('cerrado')), findsOneWidget);
      // Pinned by the roster: no Salir; closed: no join.
      expect(find.byKey(const ValueKey('group-leave-backend')), findsNothing);
      expect(inGroup('backend', find.textContaining('El roster te fija')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-join-sec')), findsNothing);
      expect(inGroup('sec', find.textContaining('Grupo cerrado')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-leave-ops')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('group-join-web')), matching: find.text('Unirme')), findsOneWidget);
    });

    testWidgets('joins an open group after a signing confirmation', (tester) async {
      final f = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('group-join-web')));
      expect(find.text('¿Unirte a «Web»?'), findsOneWidget);
      expect(find.textContaining('Se firma con este dispositivo'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'joinGroup'), ['web']);
      expect(find.text('Ya eres miembro de «Web»'), findsOneWidget);
      expect(inGroup('web', find.text('tú: miembro')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-leave-web')), findsOneWidget);
    });

    testWidgets('asks to join an approval group, then withdraws', (tester) async {
      final f = await open(tester);
      // Let beto into ops and leave it (no longer the owner): ops is then
      // an approval group of someone else.
      await _tap(tester, find.byKey(const ValueKey('group-approve-ops-beto')));
      await _confirmDialog(tester);
      await _tap(tester, find.byKey(const ValueKey('group-leave-ops')));
      expect(find.text('¿Salir de «Operaciones»?'), findsOneWidget);
      expect(find.textContaining('Eres el último miembro'), findsNothing);
      await _confirmDialog(tester);
      await settle(tester);
      expect(_calls(f, 'leaveGroup'), ['ops']);
      expect(find.text('Has salido de «Operaciones»'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('group-join-ops')));
      expect(find.text('¿Solicitar unirte a «Operaciones»?'), findsOneWidget);
      await _confirmDialog(tester);
      await settle(tester); // the previous toast leaves first
      expect(_calls(f, 'joinGroup'), ['ops']);
      expect(find.text('Solicitud enviada: falta que la aprueben en «Operaciones»'), findsOneWidget);
      expect(inGroup('ops', find.text('tú: solicitado')), findsOneWidget);
      // An admin decides any group's requests, but not its own.
      expect(find.byKey(const ValueKey('group-request-ops-jose')), findsNothing);

      await _tap(tester, find.byKey(const ValueKey('group-withdraw-ops')));
      await _confirmDialog(tester);
      await settle(tester);
      expect(_calls(f, 'leaveGroup'), ['ops', 'ops']);
      expect(find.text('Solicitud para «Operaciones» retirada'), findsOneWidget);
      expect(find.byKey(const ValueKey('group-join-ops')), findsOneWidget);
    });

    testWidgets('leaving as the last member warns that the group dissolves', (tester) async {
      final f = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('group-leave-ops')));
      expect(find.textContaining('Eres el último miembro: el grupo se disuelve.'), findsOneWidget);
      await _confirmDialog(tester);
      expect(find.text('Has salido y «Operaciones» se ha disuelto'), findsOneWidget);
      expect(find.byKey(const ValueKey('group-ops')), findsNothing);
      expect(_calls(f, 'leaveGroup'), ['ops']);
    });

    testWidgets('the owner approves a join request', (tester) async {
      final f = await open(tester);
      expect(find.text('SOLICITUDES POR DECIDIR · 1'), findsOneWidget);
      expect(find.text('@beto quiere entrar en Operaciones'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('group-approve-ops-beto')));
      expect(find.text('¿Aceptar a @beto en «Operaciones»?'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'decideGroupRequest'), ['ops:beto:approve']);
      expect(find.text('@beto ya es miembro de «Operaciones»'), findsOneWidget);
      expect(find.byKey(const ValueKey('group-request-ops-beto')), findsNothing);
      expect(inGroup('ops', find.textContaining('2 miembros')), findsOneWidget);
      expect(find.text('Grupos'), findsOneWidget);
    });

    testWidgets('the owner denies a join request', (tester) async {
      final f = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('group-deny-ops-beto')));
      expect(find.text('¿Rechazar a @beto?'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'decideGroupRequest'), ['ops:beto:deny']);
      expect(find.text('Solicitud de @beto rechazada'), findsOneWidget);
      expect(inGroup('ops', find.textContaining('1 miembro')), findsOneWidget);
    });

    testWidgets('a failed signature shows the team error and changes nothing', (tester) async {
      final f = await open(tester);
      f.team.signError = const TeamException(TeamFailure.deviceKey);
      await _tap(tester, find.byKey(const ValueKey('group-approve-ops-beto')));
      await _confirmDialog(tester);
      expect(find.text('La clave de este dispositivo no está disponible: no se ha firmado nada'), findsOneWidget);
      expect(find.byKey(const ValueKey('group-request-ops-beto')), findsOneWidget);
    });

    testWidgets('a pending request shows in Pendientes and leads to Grupos', (tester) async {
      await pumpUi(tester, _screen, height: 2400);
      await settle(tester);
      expect(find.text('1 solicitud para unirse a un grupo espera tu decisión'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('pending-group-requests')));
      expect(find.byKey(const ValueKey('group-request-ops-beto')), findsOneWidget);
    });

    testWidgets('creates a group: name validated, display and join mode', (tester) async {
      final f = await open(tester);
      await _tap(tester, find.byKey(const ValueKey('group-create')));
      final confirm = find.byKey(const ValueKey('group-create-confirm'));
      bool enabled() => tester.widget<TextButton>(confirm).onPressed != null;
      expect(enabled(), isFalse);
      await tester.enterText(find.byKey(const ValueKey('group-create-name')), 'Data Team');
      await tester.pump();
      expect(find.text('Solo minúsculas, números, «.», «_» y «-» (hasta 64)'), findsOneWidget);
      expect(enabled(), isFalse);
      await tester.enterText(find.byKey(const ValueKey('group-create-name')), 'backend');
      await tester.pump();
      expect(find.text('Ya hay un grupo o canal con ese nombre'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('group-create-name')), 'releases');
      await tester.pump();
      expect(find.text('Ya hay un grupo o canal con ese nombre'), findsOneWidget, reason: 'a roster channel');
      await tester.enterText(find.byKey(const ValueKey('group-create-name')), 'data.team');
      await tester.pump();
      expect(find.byKey(const ValueKey('group-create-error')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('group-create-display')), 'Datos');
      await _tap(tester, find.descendant(of: find.byKey(const ValueKey('group-create-join')), matching: find.text('Aprobación')));
      expect(find.text('Cada solicitud la aprueba un propietario (o un admin).'), findsOneWidget);
      await _tap(tester, confirm);
      expect(_calls(f, 'createGroup'), ['data.team:Datos:approval']);
      expect(find.text('Grupo «Datos» creado: eres su propietario'), findsOneWidget);
      expect(inGroup('data.team', find.text('tú: propietario')), findsOneWidget);
    });

    testWidgets('a read error shows the team error text', (tester) async {
      final f = Fakes();
      f.team.error = const TeamException(TeamFailure.unavailable);
      await open(tester, fakes: f);
      expect(find.byKey(const ValueKey('team-error')), findsOneWidget);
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

    testWidgets('a device of an admin member is admitted as an admin device by default', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2600);
      await settle(tester);
      await _tab(tester, 'Miembros');
      // Beto is a member: no admin switch on his device.
      expect(find.byKey(const ValueKey('pending-admin-kbeto00000000002')), findsNothing);
      expect(find.byKey(const ValueKey('pending-admin-kjosedesktop0001')), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('pending-admit-kjosedesktop0001')));
      expect(find.textContaining('como dispositivo administrador'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'admit'), ['[kjosedesktop0001:admin]']);
      expect(find.byKey(const ValueKey('device-admin-kjosedesktop0001')), findsOneWidget);
      expect(find.text('Quitar admin'), findsNWidgets(2));
    });

    testWidgets('switching admin off admits a plain device', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2600);
      await settle(tester);
      await _tab(tester, 'Miembros');
      await _tap(tester, find.byKey(const ValueKey('pending-admin-kjosedesktop0001')));
      await _tap(tester, find.byKey(const ValueKey('pending-admit-kjosedesktop0001')));
      expect(find.textContaining('como dispositivo administrador'), findsNothing);
      await _confirmDialog(tester);
      expect(_calls(f, 'admit'), ['[kjosedesktop0001]']);
    });

    testWidgets('makes an admin member device an admin, then removes it; never the last signer', (tester) async {
      final f = await pumpUi(tester, _screen, height: 2600);
      await settle(tester);
      await _tab(tester, 'Miembros');
      // This phone is the only signer: no "Quitar admin"; member devices get no button.
      expect(find.byKey(const ValueKey('device-admin-kfakethisdevice01')), findsNothing);
      expect(find.byKey(const ValueKey('device-admin-kbeto00000000001')), findsNothing);
      // Admitted as a plain device first.
      await _tap(tester, find.byKey(const ValueKey('pending-admin-kjosedesktop0001')));
      await _tap(tester, find.byKey(const ValueKey('pending-admit-kjosedesktop0001')));
      await _confirmDialog(tester);
      expect(_calls(f, 'admit'), ['[kjosedesktop0001]']);
      await _tap(tester, find.byKey(const ValueKey('device-admin-kjosedesktop0001')));
      expect(find.textContaining('pasa a ser dispositivo administrador'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'setDeviceAdmin'), ['jose/kjosedesktop0001:true']);
      expect(find.text('firma roster'), findsNWidgets(2));
      // Two signers now: either can be removed.
      await _tap(tester, find.byKey(const ValueKey('device-admin-kfakethisdevice01')));
      expect(find.textContaining('deja de poder firmar el roster'), findsOneWidget);
      await _confirmDialog(tester);
      expect(_calls(f, 'setDeviceAdmin'), ['jose/kjosedesktop0001:true', 'jose/kfakethisdevice01:false']);
      expect(find.byKey(const ValueKey('device-admin-kjosedesktop0001')), findsNothing);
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
