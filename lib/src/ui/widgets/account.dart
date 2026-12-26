// The account (profile) an agent runs with: its color, the name chip and the
// stripe of the list cards. The color never goes alone: the chip names it.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../providers.dart';
import '../theme.dart';

/// Hues for accounts without a configured color. Same list, order and hash as
/// agentd-desktop, so a profile has one color on both: do not reorder.
const _hues = <Color>[
  Color(0xFFE5534B),
  Color(0xFFD9822B),
  Color(0xFFB8961A),
  Color(0xFF3FA672),
  Color(0xFF1F9AAE),
  Color(0xFF4C7FD9),
  Color(0xFF8A63D2),
  Color(0xFFC454A6),
];

/// Color of an account id: [configured] (`#RRGGBB`) when set, else a hue
/// derived from the id (32-bit FNV-1a; ids are ASCII, so code units = UTF-8).
Color accountColor(String id, {String? configured}) {
  final rgb = configured != null && configured.length == 7 ? int.tryParse(configured.substring(1), radix: 16) : null;
  if (rgb != null) return Color(0xFF000000 | rgb);
  var h = 0x811C9DC5;
  for (final c in id.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
  }
  return _hues[h % _hues.length];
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
          border: Border.all(color: color.withValues(alpha: 0.55)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                account.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.inter(size: 10.5, weight: FontWeight.w600, color: AppColors.text),
              ),
            ),
          ],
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
