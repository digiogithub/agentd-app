// The "questions pending" icon: how many questions of an agent wait for the
// user. Shared by the chat header and the cards of the Agents list.

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

const questionsIcon = Icons.contact_support_outlined;

String questionsLabel(int n) => n == 1 ? '1 pregunta pendiente' : '$n preguntas pendientes';

class QuestionsBadge extends StatelessWidget {
  const QuestionsBadge({super.key, required this.count, required this.onTap, this.hint});
  final int count;
  final VoidCallback onTap;

  /// Where the tap goes, added to the label.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final label = [questionsLabel(count), ?hint].join(': ');
    return Semantics(
      container: true,
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(questionsIcon, size: 20, color: AppColors.waiting),
                  const SizedBox(width: 4),
                  Text('$count', style: AppFonts.inter(size: 14, weight: FontWeight.w700, color: AppColors.waiting)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
