// The questions of one agent, opened from the badge in its chat: its open
// mailbox questions (answered with the Panel's question sheet) and its team
// asks waiting for this user as owner (the Equipo owner card). The Panel
// keeps showing every agent; this screen answers one without leaving it.
// Answering the last one leaves the screen empty (it does not close itself).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../panel_model.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'panel_agent_screen.dart';
import 'panel_screen.dart';
import 'panel_sheets.dart';
import 'team_ask_card.dart';
import 'watch_screen.dart';

class AgentQuestionsScreen extends ConsumerWidget {
  const AgentQuestionsScreen({super.key, required this.hostId, required this.name, this.onOpenChat});
  final String hostId;
  final String name;

  /// "Abrir chat": back to the chat this screen was opened from (pops).
  final VoidCallback? onOpenChat;

  void _back(BuildContext context) {
    if (onOpenChat != null) {
      onOpenChat!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _answer(BuildContext context, WidgetRef ref, BoardSession s, AgentQuestion q) async {
    if (await openWatchProposal(context, ref, s.hostId, q) || !context.mounted) return;
    final r = await showQuestionSheet(context, session: s, question: q);
    if (!context.mounted) return;
    if (r == PanelSheetResult.openAgent) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PanelAgentScreen(hostId: hostId, name: name)));
    } else if (r == PanelSheetResult.openChat) {
      _back(context);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final k = (host: hostId, name: name);
    final q = ref.watch(agentQuestionsProvider(k));
    final host = ref.watch(hostNamesProvider)[hostId] ?? '';
    final canOperate = ref.watch(hostConfigProvider(hostId))?.canOperate ?? true;
    final session = q.session;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Container(
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.divider))),
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
              child: Row(
                children: [
                  RoundIconButton(icon: Icons.chevron_left, label: 'Volver al chat', onPressed: () => Navigator.of(context).maybePop()),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text('Preguntas de $name', style: AppFonts.inter(size: 16, weight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                        ),
                        if (host.isNotEmpty) ...[const SizedBox(height: 2), Text(host, style: AppText.caption, overflow: TextOverflow.ellipsis)],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppButton(key: const ValueKey('agent-questions-chat'), label: 'Abrir chat', style: AppButtonStyle.outline, onPressed: () => _back(context)),
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(agentTeamAsksProvider(k));
                  ref.invalidate(teamStatusProvider(hostId));
                },
                child: q.count == 0
                    ? ListView(
                        padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
                        children: [
                          Text('Sin preguntas pendientes', key: const ValueKey('agent-questions-empty'), textAlign: TextAlign.center, style: AppText.body.copyWith(color: AppColors.muted)),
                          const SizedBox(height: 16),
                          Center(
                            child: AppButton(label: 'Volver al chat', style: AppButtonStyle.outline, onPressed: () => Navigator.of(context).maybePop()),
                          ),
                        ],
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                        children: [
                          if (session != null)
                            for (final question in q.questions) ...[
                              PanelWaitingCard(
                                key: ValueKey('agent-question-${question.id}'),
                                name: name,
                                hostName: host,
                                kind: 'Pregunta',
                                since: question.createdAt,
                                text: splitQuestion(question.body).$1,
                                actions: [
                                  AppButton(
                                    key: ValueKey('agent-question-answer-${question.id}'),
                                    label: canOperate ? 'Responder' : 'Ver',
                                    style: canOperate ? AppButtonStyle.waiting : AppButtonStyle.outline,
                                    expand: true,
                                    onPressed: () => _answer(context, ref, session, question),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                            ],
                          for (final a in q.asks) ...[
                            TeamOwnerAskCard(
                              key: ValueKey('agent-ask-${a.team}-${a.ask}'),
                              hostId: hostId,
                              ask: a,
                              onChanged: () => ref.invalidate(teamAsksProvider((host: hostId, team: a.team))),
                            ),
                            const SizedBox(height: 10),
                          ],
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The badge of an agent's chat header: how many questions wait for the
/// user (mailbox questions + owner team asks); hidden at zero. Opens
/// [AgentQuestionsScreen].
class AgentQuestionsBadge extends ConsumerWidget {
  const AgentQuestionsBadge({super.key, required this.hostId, required this.name});
  final String hostId;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(agentQuestionsProvider((host: hostId, name: name))).count;
    if (n == 0) return const SizedBox.shrink();
    final label = n == 1 ? '1 pregunta pendiente' : '$n preguntas pendientes';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: InkWell(
          key: const ValueKey('agent-questions-badge'),
          borderRadius: BorderRadius.circular(22),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (ctx) => AgentQuestionsScreen(hostId: hostId, name: name, onOpenChat: () => Navigator.of(ctx).pop()),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.contact_support_outlined, size: 20, color: AppColors.waiting),
                  const SizedBox(width: 4),
                  Text('$n', style: AppFonts.inter(size: 14, weight: FontWeight.w700, color: AppColors.waiting)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
