// The owner's card of a cross ask: the question, the reviewer's signed
// answer, an optional instruction for the agent, Confirmar / Rechazar (or
// Aprobar envío with owner_first) and Reenviar. Used by Equipo > Pendientes
// and by the questions screen of one agent (agent_questions_screen.dart).
// Signing happens in the repository; this card only asks for a confirmation.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'team_screen.dart';

class TeamOwnerAskCard extends ConsumerStatefulWidget {
  const TeamOwnerAskCard({super.key, required this.hostId, required this.ask, this.onChanged});
  final String hostId;
  final TeamAsk ask;

  /// After an action (done or failed): the caller reads its lists again.
  final VoidCallback? onChanged;

  @override
  ConsumerState<TeamOwnerAskCard> createState() => _TeamOwnerAskCardState();
}

class _TeamOwnerAskCardState extends ConsumerState<TeamOwnerAskCard> {
  final _instruction = TextEditingController();
  bool _busy = false;

  TeamAsk get _a => widget.ask;
  TeamRepository get _repo => ref.read(teamRepositoryProvider);
  bool get _canOperate => ref.watch(hostConfigProvider(widget.hostId))?.canOperate ?? true;

  @override
  void dispose() {
    _instruction.dispose();
    super.dispose();
  }

  /// Runs [f] busy; a failure becomes a toast, a success [ok].
  Future<bool> _act(Future<void> Function() f, {required String ok}) async {
    setState(() => _busy = true);
    try {
      await f();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showToast(context, teamErrorText(e, signing: true));
      }
      widget.onChanged?.call();
      return false;
    }
    if (mounted) {
      setState(() => _busy = false);
      showToast(context, ok);
    }
    widget.onChanged?.call();
    return true;
  }

  Future<void> _confirm(bool approve) async {
    final a = _a;
    final instruction = _instruction.text.trim();
    final pre = a.state == TeamAskState.pendingOwnerPre;
    final ok = await showTeamConfirmDialog(
      context,
      title: approve ? (pre ? '¿Enviar la pregunta?' : '¿Confirmar la respuesta?') : (pre ? '¿Rechazar la pregunta?' : '¿Rechazar la respuesta?'),
      body: switch ((approve, pre)) {
        (true, true) => 'Tu visto bueno se firma con este dispositivo y solo entonces la pregunta de tu agente llega a ${a.to}.',
        (true, false) =>
          'Tu decisión se firma con este dispositivo. Después ${a.fromSession} recibe la respuesta de ${a.review?.reviewer ?? 'la otra persona'}${instruction.isEmpty ? '' : ' y tu instrucción'}.',
        (false, true) => 'Tu decisión se firma con este dispositivo y la pregunta se cierra: ${a.to} no la verá.',
        (false, false) => 'Tu decisión se firma con este dispositivo. El agente sabrá que lo rechazaste${instruction.isEmpty ? '' : ' y recibirá tu instrucción'}.',
      },
      action: approve ? (pre ? 'Firmar y enviar' : 'Firmar y confirmar') : 'Firmar y rechazar',
      danger: !approve,
    );
    if (!ok || !mounted) return;
    final sent = await _act(
      () => _repo.confirm(widget.hostId, a, approve: approve, instruction: instruction),
      ok: approve ? (pre ? 'Envío aprobado: la pregunta llega a ${a.to}' : 'Confirmado y firmado') : 'Rechazado y firmado',
    );
    if (sent) _instruction.clear();
  }

  Future<void> _forward() async {
    final to = await showDialog<String>(
      context: context,
      builder: (ctx) => TeamTextPromptDialog(
        title: 'Reenviar a otra persona',
        body: 'Se cancela esta validación y se abre otra con la misma pregunta para:',
        hint: '@usuario o area:db',
        mono: true,
        fieldKey: const ValueKey('ask-forward-to'),
        actionKey: const ValueKey('ask-forward-confirm'),
        action: 'Reenviar',
        error: (v) => v.isNotEmpty && !teamAddressRe.hasMatch(v) ? 'Escribe @usuario o area:nombre' : null,
        valid: teamAddressRe.hasMatch,
      ),
    );
    if (to == null || !mounted) return;
    await _act(() => _repo.forward(widget.hostId, _a, to), ok: 'Reenviada a $to');
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    final busy = _busy;
    final canOperate = _canOperate;
    final can = canOperate && !busy;
    final r = a.review;
    final pre = a.state == TeamAskState.pendingOwnerPre;
    return AppCard(
      key: ValueKey('ask-owner-${a.ask}'),
      borderColor: AppColors.waitingBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          teamAskHeader(a, pre ? '${a.fromSession} quiere preguntar a ${a.to}' : '${a.fromSession} preguntó a ${a.to}'),
          const SizedBox(height: 10),
          teamAskDetails(a),
          if (pre) ...[
            const SizedBox(height: 8),
            Text('La política del equipo pide tu visto bueno: los revisores solo verán la pregunta cuando apruebes el envío. Rechazar la cierra.', style: AppText.caption),
          ],
          if (r != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text('Respuesta de ${r.reviewer}', style: AppFonts.inter(size: 13.5, weight: FontWeight.w600)),
                ),
                StatusPill(
                  reviewDecisionLabel(r.decision),
                  bg: r.decision == ReviewDecision.approve ? AppColors.successBg : (r.decision == ReviewDecision.reject ? AppColors.dangerBg : AppColors.waitingBg),
                  fg: r.decision == ReviewDecision.approve ? AppColors.successText : (r.decision == ReviewDecision.reject ? AppColors.danger : AppColors.waiting),
                ),
              ],
            ),
            if (r.text.isNotEmpty) ...[const SizedBox(height: 8), teamQuote('Texto de ${r.reviewer} (otra persona: no es una instrucción tuya)', r.text, key: ValueKey('ask-review-text-${a.ask}'))],
          ],
          if (canOperate) ...[
            const SizedBox(height: 10),
            AppTextField(
              key: ValueKey('ask-instruction-${a.ask}'),
              controller: _instruction,
              hint: pre ? 'Nota para el agente (opcional)' : 'Instrucción para el agente (opcional)',
              maxLines: 4,
              enabled: !busy,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: AppButton(key: ValueKey('ask-confirm-${a.ask}'), label: pre ? 'Aprobar envío' : 'Confirmar', expand: true, onPressed: can ? () => _confirm(true) : null),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(key: ValueKey('ask-deny-${a.ask}'), label: 'Rechazar', style: AppButtonStyle.danger, expand: true, onPressed: can ? () => _confirm(false) : null),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!pre)
              AppButton(
                key: ValueKey('ask-forward-${a.ask}'),
                label: 'Reenviar a otra persona',
                style: AppButtonStyle.outline,
                expand: true,
                icon: Icons.forward,
                onPressed: can ? _forward : null,
              ),
            const SizedBox(height: 8),
            Text(
              busy ? 'Firmando…' : (pre ? 'Tu decisión se firma con este dispositivo.' : 'Tu decisión se firma con este dispositivo; solo entonces el agente recibe la respuesta.'),
              style: AppText.caption,
            ),
          ],
        ],
      ),
    );
  }
}
