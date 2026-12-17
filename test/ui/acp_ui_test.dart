import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/new_session_screen.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:agentd_app/src/ui/screens/terminal_tab.dart';
import 'package:agentd_app/src/ui/widgets/common.dart';
import 'package:agentd_app/src/ui/widgets/session_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _acpHost = LaunchSupport(harnessBins: {'claude': true, 'codex': true}, acp: true, acpBins: {'claude': true, 'codex': false});

List<Override> _defaultMode(LaunchMode m) => [initialSettingsProvider.overrideWithValue(AppSettings(launchMode: m))];

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

AgentSession _acpSession() => const AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: 'claude@acp', harness: 'claude', project: 'acp', status: AgentStatus.idle, acp: true);

void main() {
  setUp(setUpUiTests);

  group('new session: launch mode', () {
    testWidgets('ACP is disabled with its reason on a daemon without it; the launch is terminal', (tester) async {
      final f = await pumpUi(tester, const NewSessionScreen(hostId: 'estudio'), height: 1400);
      await settle(tester);
      expect(find.text('MODO'), findsOneWidget);
      expect(find.byKey(const ValueKey('acp-unavailable')), findsOneWidget);
      expect(find.textContaining('no lanza sesiones ACP'), findsOneWidget);
      await _tap(tester, find.text('ACP'));
      await _tap(tester, find.text('Lanzar'));
      final call = f.sessions.calls.singleWhere((c) => c.method == 'launch');
      expect((call.arg! as Map).containsKey('mode'), isFalse);
    });

    testWidgets('choosing ACP launches an ACP session that opens as chat only', (tester) async {
      final f = Fakes();
      f.sessions.launchSupports['estudio'] = _acpHost;
      await pumpUi(tester, const NewSessionScreen(hostId: 'estudio'), fakes: f, height: 1400);
      await settle(tester);
      expect(find.byKey(const ValueKey('acp-unavailable')), findsNothing);
      await _tap(tester, find.text('ACP'));
      expect(find.textContaining('solo chat'), findsOneWidget);
      await _tap(tester, find.text('Lanzar'));
      final call = f.sessions.calls.singleWhere((c) => c.method == 'launch');
      expect(call.arg, containsPair('mode', 'acp'));
      // Pushed into the session: no Chat/Terminal selector.
      await settle(tester, frames: 12);
      expect(find.byType(NewSessionScreen), findsNothing);
      expect(find.byType(SessionScreen), findsOneWidget);
      expect(find.byWidgetPredicate((w) => w is SegmentedControl<SessionTab>), findsNothing);
    });

    testWidgets('the default comes from the setting, and an agent without an ACP adapter falls back to Terminal', (tester) async {
      final f = Fakes();
      f.sessions.launchSupports['estudio'] = _acpHost;
      await pumpUi(tester, const NewSessionScreen(hostId: 'estudio'), fakes: f, height: 1400, extraOverrides: _defaultMode(LaunchMode.acp));
      await settle(tester);
      expect(find.textContaining('solo chat'), findsOneWidget); // claude has ACP
      await _tap(tester, find.text('Codex'));
      expect(find.textContaining('codex no tiene adaptador ACP'), findsOneWidget);
      await _tap(tester, find.text('Lanzar'));
      final call = f.sessions.calls.singleWhere((c) => c.method == 'launch');
      expect((call.arg! as Map).containsKey('mode'), isFalse);
    });

    testWidgets('no Modo for a terminal-only launch or outside agentd', (tester) async {
      final f = Fakes();
      f.sessions.launchSupports['estudio'] = _acpHost;
      await pumpUi(tester, const NewSessionScreen(hostId: 'estudio'), fakes: f, height: 1400);
      await settle(tester);
      await _tap(tester, find.text('zellij'));
      expect(find.text('MODO'), findsNothing);
      await _tap(tester, find.text('agentd').first);
      await _tap(tester, find.text('Solo terminal'));
      expect(find.text('MODO'), findsNothing);
    });
  });

  group('ACP session', () {
    testWidgets('chat only: no Chat/Terminal selector and no terminal, even when asked for it', (tester) async {
      await pumpUi(tester, SessionScreen(session: _acpSession(), initialTab: SessionTab.terminal), height: 1400);
      await settle(tester);
      expect(find.text('Chat'), findsNothing);
      expect(find.text('Terminal'), findsNothing);
      expect(find.byType(TerminalTab), findsNothing);
      expect(find.textContaining('ACP'), findsWidgets); // subtitle
    });

    testWidgets('a terminal session keeps the selector', (tester) async {
      await pumpUi(tester, const SessionScreen(session: AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: 'claude@term', status: AgentStatus.idle)), height: 1400);
      await settle(tester);
      expect(find.text('Chat'), findsOneWidget);
      expect(find.text('Terminal'), findsOneWidget);
    });

    testWidgets('lists mark ACP sessions', (tester) async {
      await pumpUi(
        tester,
        Scaffold(
          body: Column(
            children: [
              SessionRow(session: _acpSession(), hostName: 'estudio', onOpen: () {}),
              SessionRow(session: const AgentSession(hostId: 'estudio', source: SessionSource.agentd, name: 'codex@api'), hostName: 'estudio', onOpen: () {}),
            ],
          ),
        ),
      );
      expect(find.byType(AcpTag), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'\(ACP\)')), findsOneWidget);
    });
  });

  group('settings', () {
    test('launch mode round trips and defaults to terminal', () {
      expect(appSettingsFromJson(const AppSettings(launchMode: LaunchMode.acp, muted: []).toJson()).launchMode, LaunchMode.acp);
      expect(appSettingsFromJson(<String, Object?>{}).launchMode, LaunchMode.terminal);
      expect(appSettingsFromJson({'launchMode': 'pty'}).launchMode, LaunchMode.terminal);
    });

    testWidgets('Ajustes sets the default launch mode', (tester) async {
      await pumpUi(tester, const Scaffold(body: SettingsScreen()), height: 1100);
      await settle(tester);
      final control = find.byKey(const ValueKey('launch-mode'));
      await tester.scrollUntilVisible(control, 200, scrollable: find.byType(Scrollable).first);
      expect(control, findsOneWidget);
      await _tap(tester, find.descendant(of: control, matching: find.text('ACP')));
      final ctx = tester.element(control);
      expect(ProviderScope.containerOf(ctx).read(settingsProvider).launchMode, LaunchMode.acp);
      expect(find.byKey(const ValueKey('launch-mode-help')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('launch-mode-help'))).data, contains('solo chat'));
    });
  });
}
