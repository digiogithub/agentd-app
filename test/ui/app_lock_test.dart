// The app lock in the app: locked at start with a PIN set (biometrics
// offered), locked by the screen turning off and by a minute or more in the
// background, the PIN wait, and Ajustes > Bloqueo de la app.

import 'dart:async';

import 'package:agentd_app/src/platform/background.dart';
import 'package:agentd_app/src/ui/app.dart';
import 'package:agentd_app/src/ui/fakes/fake_app_lock_repository.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/app_lock_settings_screen.dart';
import 'package:agentd_app/src/ui/screens/panel_screen.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

final _lockScreen = find.byKey(const ValueKey('app-lock-screen'));

class _Bridge extends NoopBackgroundBridge {
  int allowVoice_ = 0;
  @override
  Future<void> allowVoice() async => allowVoice_++;
}

class _Clock {
  DateTime now = DateTime.utc(2026, 12, 5, 10);
  DateTime call() => now;
}

Future<void> _type(WidgetTester tester, String pin) async {
  for (final d in pin.split('')) {
    await tester.tap(find.byKey(ValueKey('pin-key-$d')).last); // the top one (a closing route may still show its pad)
    await tester.pump();
  }
  await settle(tester);
}

Future<(FakeAppLockRepository, _Clock, StreamController<void>)> _pumpApp(WidgetTester tester, {String? pin = '482915', bool biometrics = false, bool biometricAnswer = false, BackgroundBridge? bridge}) async {
  tester.view.physicalSize = const Size(390, 1000) * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final clock = _Clock();
  final repo = FakeAppLockRepository(pin: pin, biometrics: biometrics, biometricAnswer: biometricAnswer, now: clock.call);
  final screen = StreamController<void>.broadcast();
  addTearDown(screen.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...Fakes().overrides,
        appLockRepositoryProvider.overrideWithValue(repo),
        initialAppLockProvider.overrideWithValue(await repo.status()),
        screenOffProvider.overrideWithValue(screen.stream),
        appLockClockProvider.overrideWithValue(clock.call),
        if (bridge != null) backgroundBridgeProvider.overrideWithValue(bridge),
      ],
      child: const AgentdApp(),
    ),
  );
  await settle(tester);
  return (repo, clock, screen);
}

void _life(WidgetTester tester, AppLifecycleState s) => tester.binding.handleAppLifecycleStateChanged(s);

void _background(WidgetTester tester) {
  _life(tester, AppLifecycleState.inactive);
  _life(tester, AppLifecycleState.hidden);
  _life(tester, AppLifecycleState.paused);
}

void _foreground(WidgetTester tester) {
  _life(tester, AppLifecycleState.hidden);
  _life(tester, AppLifecycleState.inactive);
  _life(tester, AppLifecycleState.resumed);
}

void main() {
  setUp(setUpUiTests);

  testWidgets('without a PIN the app never locks', (tester) async {
    final (_, clock, screen) = await _pumpApp(tester, pin: null);
    expect(_lockScreen, findsNothing);
    screen.add(null);
    _background(tester);
    clock.now = clock.now.add(const Duration(hours: 1));
    _foreground(tester);
    await settle(tester);
    expect(_lockScreen, findsNothing);
  });

  testWidgets('starts locked: the app below cannot be touched; wrong PIN, then the right one', (tester) async {
    final (repo, _, _) = await _pumpApp(tester);
    expect(_lockScreen, findsOneWidget);
    expect(find.text('agentd está bloqueada'), findsOneWidget);
    expect(find.byKey(const ValueKey('pin-biometric')), findsNothing); // biometrics off
    expect(find.byType(PanelScreen).hitTestable(), findsNothing);

    await _type(tester, '000000');
    expect(find.text('PIN incorrecto'), findsOneWidget);
    expect(_lockScreen, findsOneWidget);
    await _type(tester, '482915');
    expect(_lockScreen, findsNothing);
    expect(find.byType(PanelScreen).hitTestable(), findsOneWidget);
    expect(repo.failures, 0);
  });

  testWidgets('biometrics are offered at start and unlock', (tester) async {
    final (repo, _, _) = await _pumpApp(tester, biometrics: true, biometricAnswer: true);
    expect(repo.prompts, hasLength(1));
    expect(_lockScreen, findsNothing);
  });

  testWidgets('a cancelled biometric prompt leaves the PIN and the biometric key', (tester) async {
    final (repo, _, _) = await _pumpApp(tester, biometrics: true);
    expect(repo.prompts, hasLength(1));
    expect(_lockScreen, findsOneWidget);
    expect(find.text('Usa huella o escribe tu PIN'), findsOneWidget);
    repo.biometricAnswer = true;
    await tester.tap(find.byKey(const ValueKey('pin-biometric')));
    await settle(tester);
    expect(_lockScreen, findsNothing);
  });

  testWidgets('a minute or more in the background locks; less does not', (tester) async {
    final (_, clock, _) = await _pumpApp(tester);
    await _type(tester, '482915');
    expect(_lockScreen, findsNothing);

    _background(tester);
    clock.now = clock.now.add(const Duration(seconds: 59));
    _foreground(tester);
    await settle(tester);
    expect(_lockScreen, findsNothing);

    _background(tester);
    clock.now = clock.now.add(const Duration(minutes: 1));
    _foreground(tester);
    await settle(tester);
    expect(_lockScreen, findsOneWidget);
  });

  testWidgets('the screen turning off locks at once; biometrics are offered when the app comes back', (tester) async {
    final (repo, clock, screen) = await _pumpApp(tester, biometrics: true, biometricAnswer: true);
    expect((repo.prompts.length, _lockScreen.evaluate().isEmpty), (1, true));

    // Screen off in the foreground: the app goes to the background and the
    // event arrives (no frames are drawn until it comes back).
    repo.biometricAnswer = false;
    _background(tester);
    screen.add(null);
    await settle(tester);
    clock.now = clock.now.add(const Duration(seconds: 5)); // well under a minute
    _foreground(tester);
    await settle(tester);
    expect(_lockScreen, findsOneWidget);
    expect(repo.prompts, hasLength(2)); // offered again on the way back
    // A failed prompt (inactive -> resumed, no trip to the background) is
    // not repeated in a loop.
    _life(tester, AppLifecycleState.inactive);
    _life(tester, AppLifecycleState.resumed);
    await settle(tester);
    expect(repo.prompts, hasLength(2));
    await _type(tester, '482915');
    expect(_lockScreen, findsNothing);
  });

  testWidgets('five wrong PINs: the pad waits 30 s, then takes the PIN again', (tester) async {
    final (repo, clock, _) = await _pumpApp(tester);
    for (var i = 0; i < 4; i++) {
      await _type(tester, '000000');
    }
    expect(find.text('PIN incorrecto. Te quedan 1 intentos antes de esperar'), findsOneWidget);
    await _type(tester, '000000');
    expect(find.text('Demasiados intentos. Espera 0:30'), findsOneWidget);
    await _type(tester, '482915'); // ignored while waiting
    expect(_lockScreen, findsOneWidget);
    expect(repo.failures, 5);

    clock.now = clock.now.add(const Duration(seconds: 31));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('pin-error')), findsNothing);
    await _type(tester, '482915');
    expect(_lockScreen, findsNothing);
  });

  testWidgets('Ajustes: turn on (PIN twice), biometrics, change the PIN and turn off', (tester) async {
    final (repo, _, screen) = await _pumpApp(tester, pin: null, biometricAnswer: true);
    await tester.tap(find.text('Ajustes').last);
    await settle(tester);
    final row = find.byKey(const ValueKey('app-lock-row'));
    await tester.ensureVisible(row);
    await tester.pump();
    expect(find.descendant(of: row, matching: find.text('Desactivado')), findsOneWidget);
    await tester.tap(row);
    await settle(tester);
    expect(find.byType(AppLockSettingsScreen), findsOneWidget);

    // On: a too easy PIN, a mismatch, then twice the same.
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('app-lock-switch')), matching: find.byType(AppSwitch)));
    await settle(tester);
    await _type(tester, '111111');
    expect(find.text('Demasiado fácil de adivinar: elige otro'), findsOneWidget);
    await _type(tester, '482915');
    expect(find.text('Repite el PIN'), findsOneWidget);
    await _type(tester, '482916');
    expect(find.text('No coinciden: empieza otra vez'), findsOneWidget);
    await _type(tester, '482915');
    await _type(tester, '482915');
    expect(repo.pin, '482915');
    expect(find.byType(AppLockSettingsScreen), findsOneWidget);

    // Biometrics: asks for them once.
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('app-lock-biometrics')), matching: find.byType(AppSwitch)));
    await settle(tester);
    expect((repo.biometrics, repo.prompts.length), (true, 1));

    // Change: current PIN (a wrong one first), then the new one twice.
    await tester.tap(find.byKey(const ValueKey('app-lock-change')));
    await settle(tester);
    await _type(tester, '000000');
    expect(find.text('PIN incorrecto'), findsOneWidget);
    await _type(tester, '482915');
    await _type(tester, '739164');
    await _type(tester, '739164');
    expect((repo.pin, repo.biometrics), ('739164', true));

    // The screen turning off now locks the app (the biometric prompt shown
    // on the lock screen is cancelled: the PIN unlocks).
    repo.biometricAnswer = false;
    screen.add(null);
    await settle(tester);
    expect(_lockScreen, findsOneWidget);
    await _type(tester, '739164');
    expect(_lockScreen, findsNothing);

    // Off: asks for the PIN.
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('app-lock-switch')), matching: find.byType(AppSwitch)));
    await settle(tester);
    await _type(tester, '739164');
    expect(repo.pin, isNull);
    screen.add(null);
    await settle(tester);
    expect(_lockScreen, findsNothing);
  });

  testWidgets('the voice mode is allowed outside the app only once it was unlocked', (tester) async {
    final bridge = _Bridge();
    final (_, clock, screen) = await _pumpApp(tester, bridge: bridge);
    expect(bridge.allowVoice_, 0);
    await _type(tester, '482915');
    expect(bridge.allowVoice_, 1);
    screen.add(null); // locking again does not take it back, nor ask twice
    await settle(tester);
    await _type(tester, '482915');
    expect(bridge.allowVoice_, 1);
  });

  testWidgets('without a PIN the voice mode is allowed as soon as the app shows', (tester) async {
    final bridge = _Bridge();
    await _pumpApp(tester, pin: null, bridge: bridge);
    expect(bridge.allowVoice_, 1);
  });
}
