// Ajustes > Suscripciones: proposals, subscriptions and sources of a host.

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/fakes/fake_app_lock_repository.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/panel_screen.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:agentd_app/src/ui/screens/watch_screen.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

Finder k(String key) => find.byKey(ValueKey(key));

Future<void> tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await settle(t, frames: 12);
}

void main() {
  setUpAll(setUpUiTests);

  const proposal = WatchSource(name: 'cola-trabajos', type: 'exec', state: WatchSourceState.pending, proposedBy: 'claude@docs', hash: 'h3', questionId: 901);

  Future<(Fakes, FakeAppLockRepository)> open(WidgetTester t, Widget w, {BiometricKind kind = BiometricKind.fingerprint, bool answer = true, Fakes? fakes}) async {
    final lock = FakeAppLockRepository(kind: kind, biometricAnswer: answer);
    final f = await pumpUi(t, w, height: 2600, fakes: fakes, extraOverrides: [appLockRepositoryProvider.overrideWithValue(lock)]);
    await settle(t);
    return (f, lock);
  }

  List<Object?> args(Fakes f, String method) => [for (final c in f.watch.calls) if (c.method == method) c.arg];

  testWidgets('Ajustes lists the hosts that serve it, with the proposals to review', (t) async {
    await open(t, const Scaffold(body: SettingsScreen()));
    expect(find.descendant(of: k('watch-host-estudio'), matching: find.text('1 fuente por revisar')), findsOneWidget);
    expect(find.descendant(of: k('watch-host-vps-hetzner'), matching: find.text('servicio parado')), findsOneWidget);
    await tap(t, k('watch-host-estudio'));
    await settle(t, frames: 12);
    expect(find.byType(WatchScreen), findsOneWidget);
  });

  testWidgets('no section when no host serves it', (t) async {
    final f = Fakes();
    f.watch.hosts.clear();
    await open(t, const Scaffold(body: SettingsScreen()), fakes: f);
    expect(find.text('SUSCRIPCIONES'), findsNothing);
    expect(find.text('Suscripciones'), findsNothing);
  });

  testWidgets('a stopped service says how to start it', (t) async {
    await open(t, const WatchScreen(hostId: 'vps-hetzner'));
    expect(k('watch-stopped'), findsOneWidget);
    expect(find.text('systemctl --user enable --now agentd-watch'), findsOneWidget);
  });

  testWidgets('a proposal is approved with the hash on screen, behind the biometric prompt', (t) async {
    final (f, lock) = await open(t, const WatchScreen(hostId: 'estudio'));
    expect(k('watch-source-cola-trabajos'), findsNothing);
    await tap(t, k('watch-review-cola-trabajos'));
    final text = t.widget<SelectableText>(k('watch-review-text')).data!;
    expect(text, contains('./scripts/cola-trabajos.sh'));
    expect(text, contains('Huella: h3'));
    await tap(t, k('watch-approve'));
    expect(lock.prompts.single, contains('cola-trabajos'));
    expect(args(f, 'approve'), [('cola-trabajos', 'h3')]);
    await settle(t, frames: 12);
    expect(k('watch-proposal-cola-trabajos'), findsNothing);
    expect(k('watch-source-cola-trabajos'), findsOneWidget);
  });

  testWidgets('a failed biometric prompt approves nothing', (t) async {
    final (f, _) = await open(t, const WatchSourceScreen(hostId: 'estudio', name: 'cola-trabajos'), answer: false);
    await tap(t, k('watch-approve'));
    expect(args(f, 'approve'), isEmpty);
    expect(find.text('No se ha aprobado'), findsOneWidget);
  });

  testWidgets('without biometrics it asks for a confirmation; rejecting needs neither', (t) async {
    final (f, lock) = await open(t, const WatchSourceScreen(hostId: 'estudio', name: 'cola-trabajos'), kind: BiometricKind.none);
    await tap(t, k('watch-approve'));
    expect(args(f, 'approve'), isEmpty);
    await tap(t, find.text('Volver'));
    expect(args(f, 'approve'), isEmpty);
    await tap(t, k('watch-reject'));
    expect(args(f, 'reject'), [('cola-trabajos', 'h3')]);
    expect(lock.prompts, isEmpty);
  });

  testWidgets('a proposal that changed is shown again and never retried', (t) async {
    final (f, _) = await open(t, const WatchSourceScreen(hostId: 'estudio', name: 'cola-trabajos'));
    f.watch.setSource('estudio', const WatchSource(name: 'cola-trabajos', type: 'exec', state: WatchSourceState.pending, proposedBy: 'claude@docs', hash: 'h9'));
    await settle(t);
    expect(t.widget<SelectableText>(k('watch-review-text')).data, contains('Huella: h3'));
    await tap(t, k('watch-approve'));
    expect(args(f, 'approve'), [('cola-trabajos', 'h3')]);
    expect(k('watch-changed'), findsOneWidget);
    expect(t.widget<SelectableText>(k('watch-review-text')).data, contains('Huella: h9'));
    expect(f.watch.hosts['estudio']!.proposals, hasLength(1));
  });

  testWidgets('decided elsewhere: no buttons left', (t) async {
    final (f, _) = await open(t, const WatchSourceScreen(hostId: 'estudio', name: 'cola-trabajos'));
    f.watch.setSource('estudio', const WatchSource(name: 'cola-trabajos', type: 'exec', hash: 'h3', running: true));
    await tap(t, k('watch-approve'));
    expect(find.textContaining('ya se había decidido'), findsOneWidget);
    expect(k('watch-approve'), findsNothing);
  });

  testWidgets('pause, resume, renew and cancel a subscription', (t) async {
    final (f, _) = await open(t, const WatchScreen(hostId: 'estudio'));
    expect(find.textContaining('2 avisos sin leer'), findsOneWidget);
    await tap(t, k('watch-pause-w1'));
    expect(k('watch-resume-w1'), findsOneWidget);
    await tap(t, k('watch-resume-w1'));
    await tap(t, k('watch-renew-w1'));
    await tap(t, k('watch-cancel-w1'));
    expect(args(f, 'cancel'), isEmpty);
    await tap(t, k('watch-confirm'));
    expect([args(f, 'pause'), args(f, 'resume'), args(f, 'renew'), args(f, 'cancel')], everyElement(['w1']));
    expect(k('watch-sub-w1'), findsNothing);
  });

  testWidgets('sources: errors are shown, the built-in one stays, others go after a confirmation', (t) async {
    final (f, _) = await open(t, const WatchScreen(hostId: 'estudio'));
    expect(find.text('imap: login: authentication failed'), findsOneWidget);
    expect(k('watch-remove-agentd'), findsNothing);
    await tap(t, k('watch-remove-errores-web'));
    expect(find.textContaining('cancela su suscripción'), findsOneWidget);
    await tap(t, k('watch-confirm'));
    expect(args(f, 'removeSource'), ['errores-web']);
    expect(k('watch-source-errores-web'), findsNothing);
  });

  testWidgets('subscribe an agent: test the filter, pick a session, once', (t) async {
    final (f, _) = await open(t, const WatchScreen(hostId: 'estudio'));
    await tap(t, k('watch-subscribe-errores-web'));
    await t.enterText(k('watch-match'), 'ERROR');
    await tap(t, k('watch-test'));
    expect(args(f, 'test'), [('errores-web', 'ERROR')]);
    expect(find.text('Coinciden 2 de 42 eventos.'), findsOneWidget);
    expect(find.text('ERROR db: too many connections'), findsOneWidget);
    await tap(t, k('watch-subscribe'));
    expect(args(f, 'subscribe'), isEmpty, reason: 'no session picked');
    await tap(t, k('watch-pick-claude@webapp'));
    await tap(t, find.byType(AppSwitch));
    await tap(t, k('watch-subscribe'));
    expect(args(f, 'subscribe'), [('errores-web', 'claude@webapp', 'ERROR', true)]);
    expect(k('watch-sub-w3'), findsOneWidget);
  });

  testWidgets('a refused filter keeps the sheet open', (t) async {
    final (f, _) = await open(t, const WatchScreen(hostId: 'estudio'));
    await tap(t, k('watch-subscribe-errores-web'));
    f.watch.error = const WatchException(WatchFailure.invalid);
    await tap(t, k('watch-test'));
    expect(find.text('El host no acepta ese filtro'), findsOneWidget);
  });

  testWidgets('the counters are read again while it is open', (t) async {
    final (f, _) = await open(t, const WatchScreen(hostId: 'estudio'));
    final before = f.watch.loads;
    await t.pump(const Duration(seconds: 11));
    expect(f.watch.loads, before + 1);
    f.watch.loadError = const WatchException(WatchFailure.unavailable);
    await t.pump(const Duration(seconds: 11));
    await settle(t);
    expect(k('watch-sub-w1'), findsOneWidget, reason: 'a failed refresh keeps the list');
  });

  testWidgets('the question of a proposal opens its review, another question its sheet', (t) async {
    HostBoard board(int id) => HostBoard(
      hostId: 'estudio',
      sessions: [
        BoardSession(hostId: 'estudio', name: 'claude@docs', questions: [AgentQuestion(id: id, body: 'Fuente cola-trabajos', options: const ['Aprobar', 'Rechazar'])]),
      ],
    );
    for (final (id, review) in [(901, true), (902, false)]) {
      final f = Fakes(boards: {'estudio': board(id)});
      f.watch.setSource('estudio', proposal);
      await t.pumpWidget(const SizedBox());
      await open(t, const PanelScreen(), fakes: f);
      await tap(t, find.descendant(of: k('panel-question-estudio-$id'), matching: find.text('Responder')));
      expect(find.byType(WatchSourceScreen), review ? findsOneWidget : findsNothing);
      expect(find.text('Rechazar'), findsOneWidget);
    }
  });

  test('reasons and summary in Spanish', () {
    expect(watchReason('12 events unread since 2026-12-29 10:00'), '12 avisos sin leer desde 2026-12-29 10:00');
    expect(watchReason('by human:ana'), 'por human:ana');
    expect(watchReason('something new'), 'something new');
    expect(watchSummary(const HostWatch(service: WatchService.running)), '0 suscripciones');
  });
}
