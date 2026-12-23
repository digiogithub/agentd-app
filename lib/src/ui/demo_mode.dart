// Demo mode: the whole app on the in-memory sample data (the fakes), started
// from the app itself, so anyone without an agentd host (store reviewers,
// people trying the app) can see every screen. main.dart swaps the provider
// scope between the real repositories and the fakes; the choice is kept in
// the preferences so a restart stays in the same mode.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets/common.dart';

/// Preferences key of the demo mode (a bool).
const demoModePrefKey = 'agentd.demo.v1';

/// The demo switch main.dart provides; null where the app cannot switch
/// (tests, the `AGENTD_APP_FAKE` build, the car engine).
class DemoControl {
  const DemoControl({required this.active, required this.setActive});

  /// The app runs on the sample data.
  final bool active;

  /// Restarts the app on the sample data (true) or on the real hosts.
  final Future<void> Function(bool active) setActive;
}

final demoControlProvider = Provider<DemoControl?>((ref) => null);

/// Strip on top of the app while the demo runs, with the way out.
class DemoBanner extends ConsumerWidget {
  const DemoBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final demo = ref.watch(demoControlProvider);
    if (demo == null || !demo.active) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('demo-banner'),
      color: AppColors.accentBg,
      padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
      child: Row(
        children: [
          Icon(Icons.science_outlined, size: 18, color: AppColors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Modo demostración · datos de ejemplo',
              style: AppFonts.inter(size: 13, weight: FontWeight.w600, color: AppColors.text),
            ),
          ),
          TextButton(
            key: const ValueKey('demo-exit'),
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            onPressed: () => demo.setActive(false),
            child: Text(
              'Salir',
              style: AppFonts.inter(size: 14, weight: FontWeight.w600, color: AppColors.accent),
            ),
          ),
        ],
      ),
    );
  }
}

/// "Probar la demostración": shown where there are no hosts yet.
class DemoStartButton extends ConsumerWidget {
  const DemoStartButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final demo = ref.watch(demoControlProvider);
    if (demo == null || demo.active) return const SizedBox.shrink();
    return AppButton(key: const ValueKey('demo-start'), label: 'Probar la demostración', style: AppButtonStyle.outline, onPressed: () => demo.setActive(true));
  }
}

/// Empty state of a screen with no hosts: [text], then the demo button.
class NoHostsHint extends StatelessWidget {
  const NoHostsHint({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(32),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: AppText.body.copyWith(color: AppColors.muted),
        ),
        const SizedBox(height: 16),
        const DemoStartButton(),
      ],
    ),
  );
}
