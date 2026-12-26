import 'package:agentd_app/src/agentd/models.dart' show AgentdAccount;
import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/ui/fakes/sample_data.dart';
import 'package:agentd_app/src/ui/format.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/agents_screen.dart';
import 'package:agentd_app/src/ui/screens/session_screen.dart';
import 'package:agentd_app/src/ui/widgets/account.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

AgentSession _s(String name, {String host = 'h', AgentAccount? account}) =>
    AgentSession(hostId: host, source: SessionSource.agentd, name: name, account: account);

AgentSession _sample(String name) => sampleSessions(DateTime.now()).firstWhere((s) => s.name == name);

final _byProfile = [initialSettingsProvider.overrideWithValue(const AppSettings(agentsGrouping: AgentsGrouping.profile))];
const _orange = Color(0xFFE07A5F); // configured for `trabajo` in the sample data

void main() {
  setUp(setUpUiTests);

  test('wire account: bad ids are unknown, bad colors are dropped', () {
    expect(AgentdAccount.parse(null), isNull);
    expect(AgentdAccount.parse({'id': ''}), isNull);
    expect(AgentdAccount.parse({'id': 'a b'}), isNull);
    expect(AgentdAccount.parse({'id': 'x', 'color': 'red'})!.color, isNull);
    expect(AgentdAccount.parse({'id': 'x', 'color': '#aabbcc'})!.color, '#aabbcc');
  });

  test('color: configured, else the hash of the id over the palette shared with the desktop', () {
    expect(accountColor('x', configured: '#112233'), const Color(0xFF112233));
    expect(accountColor('trabajo'), const Color(0xFFE5534B));
    expect(accountColor('default'), const Color(0xFF8A63D2));
    expect(accountColor('personal'), const Color(0xFF4C7FD9));
    expect(accountColor('claude-2'), const Color(0xFF1F9AAE));
  });

  test('groups by host + id, unknown last', () {
    const w = AgentAccount(id: 'w', label: 'Work');
    const a = AgentAccount(id: 'a');
    final g = groupByAccount([_s('n'), _s('2', account: w), _s('1', account: w), _s('3', account: a), _s('4', host: 'k', account: w)]);
    expect(g.map((x) => (x.hostId, x.label, x.sessions.map((s) => s.name).join())), [('h', 'a', '3'), ('h', 'Work', '12'), ('k', 'Work', '4'), ('h', 'Sin perfil', 'n')]);
  });

  testWidgets('list: stripe and name, one color per id across hosts', (t) async {
    await pumpUi(t, const Scaffold(body: AgentsScreen()), height: 2000);
    expect(find.byType(AccountStripe), findsNWidgets(3));
    expect(find.descendant(of: find.byType(AccountChip), matching: find.text('Trabajo')), findsOneWidget);
    expect(find.descendant(of: find.byType(AccountChip), matching: find.text('personal')), findsOneWidget);
    // codex@api is on a host with no color configured for the same id.
    final stripes = t.widgetList<ColoredBox>(find.descendant(of: find.byType(AccountStripe), matching: find.byType(ColoredBox)));
    expect(stripes.where((b) => b.color == _orange), hasLength(2));
  });

  testWidgets('the profile filter narrows the list and toggles off', (t) async {
    await pumpUi(t, const Scaffold(body: AgentsScreen()), height: 2000);
    await t.ensureVisible(find.byKey(const ValueKey('account:personal')));
    await t.tap(find.byKey(const ValueKey('account:personal')));
    await t.pump();
    expect(find.text('claude@docs'), findsWidgets);
    expect(find.byType(AccountStripe), findsOneWidget);
    expect(find.text('Todos · 1'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('account:personal')));
    await t.tap(find.byKey(const ValueKey('account:personal')));
    await t.pump();
    expect(find.text('Todos · 7'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('account:trabajo')));
    await t.tap(find.byKey(const ValueKey('account:trabajo')));
    await t.pump();
    expect(find.text('Todos · 2'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('account-all')));
    await t.tap(find.byKey(const ValueKey('account-all')));
    await t.pump();
    expect(find.text('Todos · 7'), findsOneWidget);
  });

  testWidgets('Perfil groups by account', (t) async {
    await pumpUi(t, const Scaffold(body: AgentsScreen()), height: 2000, extraOverrides: _byProfile);
    expect(find.textContaining('Sin perfil', findRichText: true), findsWidgets);
    expect(find.byIcon(Icons.person), findsNWidgets(3));
    expect(find.byIcon(Icons.folder_outlined), findsNothing);
  });

  testWidgets('older daemons: nothing about profiles, Perfil falls back to projects', (t) async {
    final plain = [_s('claude@a'), _s('claude@b')];
    await pumpUi(
      t,
      const Scaffold(body: AgentsScreen()),
      extraOverrides: [..._byProfile, sessionsProvider.overrideWith((ref) => Stream.value(plain))],
    );
    expect(find.text('claude@a'), findsOneWidget);
    expect(find.text('Perfil'), findsNothing);
    expect(find.byKey(const ValueKey('account-filter')), findsNothing);
    expect(find.byType(AccountStripe), findsNothing);
    expect(find.byType(AccountChip), findsNothing);
  });

  testWidgets('session: chip and tint in the header, border on the terminal', (t) async {
    await pumpUi(t, SessionScreen(session: _sample('claude@webapp'), initialTab: SessionTab.terminal));
    await settle(t);
    expect(find.descendant(of: find.byKey(const ValueKey('session-header')), matching: find.byType(AccountChip)), findsOneWidget);
    final header = t.widget<Container>(find.byKey(const ValueKey('session-header'))).decoration! as BoxDecoration;
    expect(header.color, isNotNull);
    final frame = t.widget<DecoratedBox>(find.byKey(const ValueKey('terminal-frame'))).decoration as BoxDecoration;
    expect((frame.border! as Border).top.color, _orange.withValues(alpha: 0.75));
  });

  testWidgets('session without account: plain header and terminal', (t) async {
    await pumpUi(t, SessionScreen(session: _sample('pando@agentd'), initialTab: SessionTab.terminal));
    await settle(t);
    expect(find.byType(AccountChip), findsNothing);
    final header = t.widget<Container>(find.byKey(const ValueKey('session-header'))).decoration! as BoxDecoration;
    expect(header.color, isNull);
    final frame = t.widget<DecoratedBox>(find.byKey(const ValueKey('terminal-frame'))).decoration as BoxDecoration;
    expect(frame.border, isNull);
  });
}
