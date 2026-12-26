// The account (profile) an agent runs with: its color, the name chip and the
// stripe of the list cards. The color never goes alone: the chip names it.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../providers.dart';
import '../theme.dart';

/// Distinct hues for accounts without a configured color: one shade for the
/// dark schemes and a darker one for the light schemes.
const _hues = <(Color, Color)>[
  (Color(0xFF60A5FA), Color(0xFF1D4ED8)), // blue
  (Color(0xFFFB923C), Color(0xFFC2410C)), // orange
  (Color(0xFF4ADE80), Color(0xFF15803D)), // green
  (Color(0xFFF472B6), Color(0xFFBE185D)), // pink
  (Color(0xFFFACC15), Color(0xFFA16207)), // yellow
  (Color(0xFFA78BFA), Color(0xFF6D28D9)), // violet
  (Color(0xFF2DD4BF), Color(0xFF0F766E)), // teal
  (Color(0xFFF87171), Color(0xFFB91C1C)), // red
];

/// Color of an account id: [configured] (`#RRGGBB`) when set, else a hue
/// derived from the id (FNV-1a, stable across runs and devices).
Color accountColor(String id, {String? configured, Brightness? brightness}) {
  final rgb = configured != null && configured.length == 7 ? int.tryParse(configured.substring(1), radix: 16) : null;
  if (rgb != null) return Color(0xFF000000 | rgb);
  var h = 0x811C9DC5;
  for (final c in id.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
  }
  final (dark, light) = _hues[h % _hues.length];
  return (brightness ?? AppColors.palette.brightness) == Brightness.dark ? dark : light;
}

/// The color configured for an account id on any host, so that one id has one
/// color in the whole app; hosts that disagree: the first by host id.
final accountConfiguredColorProvider = Provider.family<String?, String>((ref, id) {
  final sessions = ref.watch(sessionsProvider).value ?? const <AgentSession>[];
  final set = [
    for (final s in sessions)
      if (s.account?.id == id && s.account?.color != null) s,
  ]..sort((a, b) => a.key.compareTo(b.key));
  return set.firstOrNull?.account?.color;
});

/// [accountColor] of [a] with the color configured on any host.
Color watchAccountColor(WidgetRef ref, AgentAccount a) => accountColor(a.id, configured: ref.watch(accountConfiguredColorProvider(a.id)) ?? a.color);

/// Name of the account on a tint of its color.
class AccountChip extends ConsumerWidget {
  const AccountChip(this.account, {super.key, this.maxWidth = 110});
  final AgentAccount account;
  final double maxWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = watchAccountColor(ref, account);
    return Semantics(
      label: 'perfil ${account.name}',
      excludeSemantics: true,
      child: Container(
        constraints: BoxConstraints(maxWidth: maxWidth),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          color: Color.lerp(AppColors.surface, color, 0.16),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: color),
        ),
        child: Text(
          account.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.inter(size: 10.5, weight: FontWeight.w600, color: AppColors.text),
        ),
      ),
    );
  }
}

/// Thin stripe of the account color on the left edge of a list card.
class AccountStripe extends ConsumerWidget {
  const AccountStripe({super.key, required this.account, required this.child, this.radius = 18});
  final AgentAccount account;
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: Stack(
      children: [
        child,
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 4,
          child: IgnorePointer(child: ColoredBox(color: watchAccountColor(ref, account))),
        ),
      ],
    ),
  );
}
