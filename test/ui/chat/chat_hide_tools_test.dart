import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/fakes/sample_data.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/chat_tab.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:agentd_app/src/ui/widgets/common.dart' show AppSwitch;
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers.dart';

AgentSession _session(String name) => sampleSessions(DateTime.now()).firstWhere((s) => s.name == name);

const _tool = ChatItem(role: ChatRole.tool, title: 'go test ./...', text: 'ok');
const _agent = ChatItem(role: ChatRole.agent, text: 'Hecho');

Future<void> _menu(WidgetTester tester, String item) async {
  await tester.tap(find.bySemanticsLabel('Más acciones'));
  await settle(tester);
  await tester.tap(find.text(item));
  await settle(tester);
}

void main() {
  setUp(setUpUiTests);

  group('hidden kinds', () {
    test('tools, reasoning and status notes hide; prompts and prose show', () {
      expect(chatItemHidden(_tool), isTrue);
      expect(chatItemHidden(const ChatItem(role: ChatRole.reasoning, text: 'x')), isTrue);
      expect(chatItemHidden(const ChatItem(role: ChatRole.system, text: 'Turno terminado')), isTrue);
      expect(chatItemHidden(const ChatItem(role: ChatRole.user, text: 'x')), isFalse);
      expect(chatItemHidden(_agent), isFalse);
    });

    test('the working row names the last hidden tool call of the tail', () {
      expect(hiddenWorkTitle(const []), isNull);
      expect(hiddenWorkTitle(const [_tool, _agent]), isNull);
      expect(hiddenWorkTitle(const [_agent, _tool, ChatItem(role: ChatRole.reasoning, text: 'x')]), 'go test ./...');
      expect(hiddenWorkTitle(const [_tool, _agent, ChatItem(role: ChatRole.system, text: 'x')]), 'Trabajando…');
    });
  });

  group('chat view', () {
    Widget chat(AgentSession s, List<ChatItem> items, {required bool hide}) => Scaffold(
      body: ChatTab(
        session: s,
        view: SessionView(session: s, items: items),
        composerFocus: FocusNode(),
        onOpenMailbox: () {},
        hideTools: hide,
      ),
    );

    testWidgets('while working, a hidden tail shows one row with its tool', (tester) async {
      final s = _session('pando@agentd');
      await pumpUi(tester, chat(s, const [_agent, _tool], hide: true));
      expect(find.text('Hecho'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-hidden-work')), findsOneWidget);
      expect(find.text('go test ./...'), findsOneWidget);
    });

    testWidgets('no row when the last entry shows or the agent is not working', (tester) async {
      await pumpUi(tester, chat(_session('pando@agentd'), const [_tool, _agent], hide: true));
      expect(find.byKey(const ValueKey('chat-hidden-work')), findsNothing);
      expect(find.text('go test ./...'), findsNothing);
      await pumpUi(tester, chat(_session('codex@api'), const [_agent, _tool], hide: true));
      expect(find.byKey(const ValueKey('chat-hidden-work')), findsNothing);
    });

    testWidgets('shown tools give no working row', (tester) async {
      await pumpUi(tester, chat(_session('pando@agentd'), const [_agent, _tool], hide: false));
      expect(find.byKey(const ValueKey('chat-hidden-work')), findsNothing);
      expect(find.text('go test ./...'), findsOneWidget);
    });
  });

  group('session screen', () {
    testWidgets('the setting hides tools; the chat menu shows them for this chat only', (tester) async {
      await pumpUi(tester, SessionScreen(session: _session('codex@api')), height: 1300);
      final c = ProviderScope.containerOf(tester.element(find.byType(SessionScreen)));
      expect(find.text('go test ./...'), findsOneWidget);
      c.read(settingsProvider.notifier).update((x) => x.copyWith(chatHideTools: true));
      await settle(tester);
      expect(find.text('go test ./...'), findsNothing);
      expect(find.text('Añade expiración a los tokens de sesión y migra la base de datos.'), findsOneWidget);

      await _menu(tester, 'Mostrar herramientas');
      expect(find.text('go test ./...'), findsOneWidget);
      expect(c.read(settingsProvider).chatHideTools, isTrue);

      await _menu(tester, 'Mostrar herramientas');
      expect(find.text('go test ./...'), findsNothing);
    });

    testWidgets('an open tool card stays open after hiding and showing tools', (tester) async {
      await pumpUi(tester, SessionScreen(session: _session('codex@api')), height: 1300);
      await tester.tap(find.text('go test ./...'));
      await tester.pump();
      expect(find.textContaining('api/internal/auth'), findsOneWidget);
      await _menu(tester, 'Mostrar herramientas');
      expect(find.text('go test ./...'), findsNothing);
      await _menu(tester, 'Mostrar herramientas');
      expect(find.textContaining('api/internal/auth'), findsOneWidget);
    });

    testWidgets('the settings switch stores the default', (tester) async {
      await pumpUi(tester, const Scaffold(body: SettingsScreen()), height: 1100);
      final sw = find.byKey(const ValueKey('chat-hide-tools-switch'));
      await tester.scrollUntilVisible(sw, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.descendant(of: sw, matching: find.byType(AppSwitch)));
      await tester.pump();
      final c = ProviderScope.containerOf(tester.element(find.byType(SettingsScreen)));
      expect(c.read(settingsProvider).chatHideTools, isTrue);
    });
  });
}
