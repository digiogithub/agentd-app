import 'package:agentd_app/src/stepup/approval_key.dart';
import 'package:agentd_app/src/ui/providers.dart';
import 'package:agentd_app/src/ui/screens/debug_approval_screen.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  setUpAll(setUpUiTests);

  String log(WidgetTester t) => t.widget<SelectableText>(find.byKey(const ValueKey('debug-approval-log'))).data!;

  Future<void> tap(WidgetTester t, String key) async {
    final f = find.byKey(ValueKey(key));
    await t.ensureVisible(f);
    await t.tap(f);
    await settle(t);
  }

  testWidgets('create key, verify a sample request, approve with one prompt', (t) async {
    final key = SoftwareApprovalKey();
    await pumpUi(t, const DebugApprovalScreen(), height: 1400, extraOverrides: [approvalKeyProvider.overrideWithValue(key)]);
    await settle(t);
    expect(find.text('Sin clave'), findsOneWidget);
    await tap(t, 'debug-approval-create');
    expect(log(t), contains('Clave creada'));
    await tap(t, 'debug-approval-sample');
    expect(find.byKey(const ValueKey('debug-approval-card')), findsOneWidget);
    // bidi override in the sample argv is shown escaped
    expect(find.textContaining(r'evil\u{202E}txt.sh'), findsOneWidget);
    expect(find.textContaining('(lo dice el agente)'), findsOneWidget);
    await tap(t, 'debug-approval-approve');
    expect(key.prompts, 1);
    expect(log(t), contains('Aprobada'));
    expect(log(t), contains('"decision":"approve"'));
    expect(find.byKey(const ValueKey('debug-approval-card')), findsNothing);
  });

  testWidgets('cancelled prompt and deny', (t) async {
    final key = SoftwareApprovalKey();
    await key.ensure();
    await pumpUi(t, const DebugApprovalScreen(), height: 1400, extraOverrides: [approvalKeyProvider.overrideWithValue(key)]);
    await settle(t);
    await tap(t, 'debug-approval-sample');
    key.error = 'cancelled';
    await tap(t, 'debug-approval-approve');
    expect(log(t), contains('cancelled'));
    expect(find.byKey(const ValueKey('debug-approval-card')), findsOneWidget);
    await tap(t, 'debug-approval-deny');
    expect(log(t), contains('"decision":"deny"'));
  });

  testWidgets('Ajustes shows the entry only in debug builds', (t) async {
    await pumpUi(t, const Scaffold(body: SettingsScreen()), height: 1100);
    await settle(t);
    final version = find.byKey(const ValueKey('app-version'));
    await t.scrollUntilVisible(version, 300, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('debug-approval-row')), kDebugMode ? findsOneWidget : findsNothing);
    if (!kDebugMode) return;
    await t.tap(find.text('Clave de aprobación'));
    await settle(t);
    expect(find.byType(DebugApprovalScreen), findsOneWidget);
  });
}
