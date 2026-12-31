// Session cards of the Agents inbox: approval card (permission), question
// card and the compact row used for working and finished sessions.

import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../format.dart';
import '../theme.dart';
import 'account.dart';
import 'common.dart';

String _subtitle(AgentSession s, String hostName) => [
  if (hostName.isNotEmpty) hostName,
  sourceLabel(s.source),
  if (s.source == SessionSource.agentd && s.updatedAt != null) relativeTime(s.updatedAt),
  if (s.source != SessionSource.agentd && s.detail != null) s.detail!,
].join(' · ');

/// Waiting on a permission: shows the command and Permitir / Denegar.
class ApprovalCard extends StatelessWidget {
  const ApprovalCard({
    super.key,
    required this.session,
    required this.hostName,
    required this.onAllow,
    required this.onDeny,
    required this.onOpen,
    this.busy = false,
    this.badge,
  });
  final AgentSession session;
  final String hostName;
  final VoidCallback? onAllow;
  final VoidCallback? onDeny;
  final VoidCallback onOpen;
  final bool busy;

  /// Questions icon ([QuestionsBadge]); null = none pending.
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final p = session.pending!;
    return AppCard(
      borderColor: AppColors.waitingBorder,
      semanticLabel: '${sessionTitle(session)}: pide permiso',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CardHead(session: session, subtitle: _subtitle(session, hostName), pill: 'Permiso', badge: badge, avatarBg: AppColors.waitingBg, avatarFg: AppColors.waiting),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(10)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(pendingSubject(p), style: AppFonts.mono(size: 12.5, color: AppColors.secondary, height: 1.5)),
                if (p.detail != null && p.question.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(p.question, style: AppText.caption),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: AppButton(label: 'Permitir', style: AppButtonStyle.light, onPressed: busy ? null : onAllow, expand: true),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: AppButton(label: 'Denegar', style: AppButtonStyle.outline, onPressed: busy ? null : onDeny, expand: true),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 44,
                height: 44,
                child: Semantics(
                  container: true,
                  button: true,
                  label: 'Abrir sesión',
                  excludeSemantics: true,
                  child: Material(
                    color: Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: AppColors.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onOpen,
                      child: Icon(Icons.chevron_right, size: 20, color: AppColors.text),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Waiting on a question with options: tap to answer in the session.
class QuestionCard extends StatelessWidget {
  const QuestionCard({super.key, required this.session, required this.hostName, required this.onOpen, this.badge});
  final AgentSession session;
  final String hostName;
  final VoidCallback onOpen;

  /// Questions icon ([QuestionsBadge]); null = none pending.
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final p = session.pending;
    final n = p?.options.length ?? 0;
    return AppCard(
      onTap: onOpen,
      semanticLabel: '${sessionTitle(session)}: ${p?.kind == PendingKind.plan ? 'plan' : 'pregunta'}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CardHead(
            session: session,
            subtitle: _subtitle(session, hostName),
            pill: p == null ? 'Pregunta' : pendingLabel(p),
            avatarBg: AppColors.accentBg,
            avatarFg: AppColors.accent,
            badge: badge,
          ),
          const SizedBox(height: 8),
          InlineCodeText(
            p?.question ?? session.preview ?? 'Esperando una respuesta',
            style: AppFonts.inter(size: 14, color: AppColors.secondary, height: 1.45),
            codeSize: 13,
          ),
          const SizedBox(height: 8),
          Text(n > 0 ? '${plural(n, 'opción', 'opciones')} · toca para responder' : 'Toca para responder', style: AppText.caption),
        ],
      ),
    );
  }
}

class _CardHead extends StatelessWidget {
  const _CardHead({required this.session, required this.subtitle, required this.pill, required this.avatarBg, required this.avatarFg, this.badge});
  final AgentSession session;
  final String subtitle;
  final String pill;
  final Color avatarBg;
  final Color avatarFg;

  /// Questions icon ([QuestionsBadge]); null = none pending.
  final Widget? badge;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Avatar(letter: avatarLetter(session), bg: avatarBg, fg: avatarFg),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(sessionTitle(session), style: AppText.cardTitle, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Row(
              children: [
                if (session.account case final a?) ...[AccountChip(a, maxWidth: 96), const SizedBox(width: 6)],
                Flexible(child: Text(subtitle, style: AppText.caption, overflow: TextOverflow.ellipsis)),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(width: 8),
      ?badge,
      StatusPill(pill, bg: AppColors.waiting, fg: AppColors.onWaiting),
    ],
  );
}

/// Compact row: working sessions (blue) and finished ones (neutral).
class SessionRow extends StatelessWidget {
  const SessionRow({super.key, required this.session, required this.hostName, required this.onOpen, this.badge});
  final AgentSession session;
  final String hostName;
  final VoidCallback onOpen;

  /// Questions icon ([QuestionsBadge]); null = none pending.
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final working = s.status == AgentStatus.working || s.status == AgentStatus.starting;
    final mux = s.source != SessionSource.agentd;

    final Widget avatar = mux
        ? Avatar(icon: Icons.space_dashboard_outlined, bg: AppColors.raised, fg: AppColors.secondary)
        : Avatar(letter: avatarLetter(s), bg: working ? AppColors.workingBg : AppColors.raised, fg: working ? AppColors.working : AppColors.muted);

    final String sub;
    final bool monoSub;
    if (mux) {
      sub = [if (hostName.isNotEmpty) hostName, 'SSH', ?s.detail].join(' · ');
      monoSub = false;
    } else if (working) {
      sub = s.status == AgentStatus.starting ? 'Arrancando…' : (s.preview ?? 'Trabajando…');
      monoSub = s.status == AgentStatus.working && s.preview != null;
    } else if (s.status == AgentStatus.exited) {
      sub = 'Sesión terminada${s.preview != null ? ' · «${s.preview}»' : ''}';
      monoSub = false;
    } else {
      sub = s.preview != null ? 'Turno terminado · «${s.preview}»' : 'Turno terminado';
      monoSub = false;
    }

    Widget? trailing;
    if (working) {
      trailing = Text(mux ? 'activo' : shortDuration(s.updatedAt), style: AppFonts.inter(size: 12, color: AppColors.working));
    } else if (s.attention) {
      trailing = Semantics(
        label: 'Sin ver',
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(4)),
        ),
      );
    }

    return AppCard(
      onTap: onOpen,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      semanticLabel: '${sessionTitle(s)}${s.acp ? ' (ACP)' : ''}: ${statusLabel(s.status)}',
      child: Row(
        children: [
          avatar,
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(child: Text(sessionTitle(s), style: AppText.cardTitle, overflow: TextOverflow.ellipsis)),
                    if (s.acp) ...[const SizedBox(width: 6), const AcpTag()],
                    if (s.account case final a?) ...[const SizedBox(width: 6), AccountChip(a)],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoSub ? AppFonts.mono(size: 12, color: AppColors.muted) : AppFonts.inter(size: 12, color: AppColors.muted),
                ),
              ],
            ),
          ),
          ?badge,
          if (trailing != null) ...[SizedBox(width: badge == null ? 10 : 4), trailing],
        ],
      ),
    );
  }
}

/// Small "ACP" mark of an agentd ACP session (chat only, no terminal).
class AcpTag extends StatelessWidget {
  const AcpTag({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'sesión ACP',
    excludeSemantics: true,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(color: AppColors.accentBg, borderRadius: BorderRadius.circular(5)),
      child: Text('ACP', style: AppFonts.inter(size: 10.5, weight: FontWeight.w600, color: AppColors.accentLight)),
    ),
  );
}

/// Row of the selection mode (broadcast prompt): a checkbox instead of a
/// link. [reason] says why the session cannot be picked; null = selectable.
class PickRow extends StatelessWidget {
  const PickRow({super.key, required this.session, required this.hostName, required this.picked, required this.onToggle, this.reason});
  final AgentSession session;
  final String hostName;
  final bool picked;
  final String? reason;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final enabled = reason == null;
    final on = enabled && picked;
    final sub = [if (hostName.isNotEmpty) hostName, reason ?? statusLabel(s.status)].join(' · ');
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Semantics(
        container: true,
        checked: on,
        enabled: enabled,
        label: 'Seleccionar ${sessionTitle(s)}${s.account == null ? '' : ', perfil ${s.account!.name}'}',
        excludeSemantics: true,
        child: Material(
          color: on ? AppColors.accentBg : AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: on ? AppColors.accent : AppColors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onToggle : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: on ? AppColors.accent : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: on ? AppColors.accent : AppColors.border, width: 2),
                      ),
                      child: on ? Icon(Icons.check, size: 14, color: AppColors.bg) : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(child: Text(sessionTitle(s), style: AppText.cardTitle, overflow: TextOverflow.ellipsis)),
                              if (s.account case final a?) ...[const SizedBox(width: 6), AccountChip(a)],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.inter(size: 12, color: AppColors.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
