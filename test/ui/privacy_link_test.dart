import 'package:agentd_app/src/ui/chat/links.dart';
import 'package:agentd_app/src/ui/screens/settings_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  setUpAll(setUpUiTests);

  testWidgets('Ajustes opens the privacy policy in the browser', (t) async {
    final opened = <Uri>[];
    await pumpUi(
      t,
      const Scaffold(body: SettingsScreen()),
      height: 1100,
      extraOverrides: [
        urlLauncherProvider.overrideWithValue((u) async {
          opened.add(u);
          return true;
        }),
      ],
    );
    await settle(t);
    final row = find.byKey(const ValueKey('privacy-row'));
    await t.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Política de privacidad'), findsOneWidget);
    await t.ensureVisible(row);
    await settle(t);
    await t.tap(row);
    await settle(t);
    expect(opened, [privacyPolicyUrl]);
    expect(privacyPolicyUrl.toString(), 'https://digiogithub.github.io/agentd/es/privacy/');
  });
}
