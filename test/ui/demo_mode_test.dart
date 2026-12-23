import 'package:agentd_app/main.dart' show DemoRoot, buildDemoApp;
import 'package:agentd_app/src/ui/app.dart';
import 'package:agentd_app/src/ui/demo_mode.dart';
import 'package:agentd_app/src/ui/screens/hosts_screen.dart';
import 'package:agentd_app/src/ui/screens/panel_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  setUp(setUpUiTests);

  DemoControl control(List<bool> calls, {bool active = false}) => DemoControl(active: active, setActive: (on) async => calls.add(on));

  testWidgets('no hosts: Panel and Hosts offer the demo', (tester) async {
    final calls = <bool>[];
    await pumpUi(
      tester,
      const Scaffold(body: PanelScreen()),
      fakes: Fakes(hosts: const [], boards: const {}),
      extraOverrides: [demoControlProvider.overrideWithValue(control(calls))],
    );
    await settle(tester);
    expect(find.textContaining('Aún no hay hosts'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('demo-start')));
    expect(calls, [true]);

    await pumpUi(
      tester,
      const Scaffold(body: HostsScreen()),
      fakes: Fakes(hosts: const [], boards: const {}),
      extraOverrides: [demoControlProvider.overrideWithValue(control(calls))],
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('demo-start')), findsOneWidget);
  });

  testWidgets('without a demo switch (tests, fake build) nothing is offered', (tester) async {
    await pumpUi(
      tester,
      const Scaffold(body: PanelScreen()),
      fakes: Fakes(hosts: const [], boards: const {}),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('demo-start')), findsNothing);
  });

  testWidgets('the demo shows a banner with Salir', (tester) async {
    final calls = <bool>[];
    await pumpUi(tester, const AppShell(), extraOverrides: [demoControlProvider.overrideWithValue(control(calls, active: true))]);
    expect(find.text('Modo demostración · datos de ejemplo'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('demo-exit')));
    expect(calls, [false]);
  });

  testWidgets('DemoRoot swaps the app and saves the choice', (tester) async {
    tester.view.physicalSize = const Size(390, 844) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final saved = <bool>[];
    final empty = Fakes(hosts: const [], boards: const {});
    await tester.pumpWidget(
      DemoRoot(
        initial: false,
        save: (on) async => saved.add(on),
        build: (c) =>
            c.active ? buildDemoApp(c) : ProviderScope(overrides: [...empty.overrides, demoControlProvider.overrideWithValue(c)], child: const AgentdApp()),
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('demo-banner')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('demo-start')));
    await settle(tester);
    expect(saved, [true]);
    expect(find.byKey(const ValueKey('demo-banner')), findsOneWidget);
    // The sample data: the Panel lists the sample agents.
    expect(find.byKey(const ValueKey('demo-start')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('demo-exit')));
    await settle(tester);
    expect(saved, [true, false]);
    expect(find.byKey(const ValueKey('demo-banner')), findsNothing);
    expect(find.byKey(const ValueKey('demo-start')), findsOneWidget);
  });
}
