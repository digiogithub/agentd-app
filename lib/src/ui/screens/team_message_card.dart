// A message a person of a team wrote to this user (`team:<t>/@<user>`,
// board `team_messages`): the Panel card "Mensaje de equipo" with Asignar
// (hand it to a running agent of that host, which may answer it; one not in
// the team joins it on the picked channels) and Descartar (mark it read).
// The body is the other person's text: shown as theirs, never as an
// instruction of this app.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../format.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/panel_widgets.dart' show SheetHandle;
import 'team_screen.dart' show teamErrorText;

class TeamMessageCard extends ConsumerStatefulWidget {
  const TeamMessageCard({super.key, required this.message, this.hostName = ''});
  final TeamMessage message;

  /// The host's name when the Panel shows several hosts ('' otherwise).
  final String hostName;

  @override
  ConsumerState<TeamMessageCard> createState() => _TeamMessageCardState();
}

class _TeamMessageCardState extends ConsumerState<TeamMessageCard> {
  bool _busy = false;

  TeamMessage get _m => widget.message;

  Future<void> _dismiss() async {
    setState(() => _busy = true);
    try {
      await ref.read(boardRepositoryProvider).dismissTeamMessage(_m.hostId, _m.id);
      if (mounted) showToast(context, 'Mensaje descartado');
    } catch (e) {
      if (mounted) showToast(context, teamErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _assign() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => TeamMessageAssignSheet(message: _m),
  );

  @override
  Widget build(BuildContext context) {
    final canOperate = ref.watch(hostConfigProvider(_m.hostId))?.canOperate ?? true;
    final since = _m.createdAt;
    return AppCard(
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      color: AppColors.questionBg,
      borderColor: AppColors.waitingBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: _m.sender, style: AppFonts.mono(size: 13, weight: FontWeight.w500)),
                      if (widget.hostName.isNotEmpty) TextSpan(text: '  ${widget.hostName}', style: AppFonts.inter(size: 12, color: AppColors.muted)),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                ['Mensaje de equipo', if (since != null) shortDuration(since)].join(' · '),
                style: AppFonts.inter(size: 12, weight: FontWeight.w600, color: AppColors.waiting),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('Equipo ${_m.team} · texto de ${_m.fromUser.isEmpty ? 'otra persona' : _m.fromUser}, no de tus agentes', style: AppText.caption),
          if (_m.subject.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_m.subject, style: AppFonts.inter(size: 14, weight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            child: Text(_m.body, key: const ValueKey('team-message-body'), style: AppFonts.inter(size: 14, height: 1.4), maxLines: 8, overflow: TextOverflow.ellipsis),
          ),
          if (canOperate) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    key: const ValueKey('team-message-assign'),
                    label: 'Asignar',
                    style: AppButtonStyle.waiting,
                    expand: true,
                    onPressed: _busy ? null : _assign,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    key: const ValueKey('team-message-dismiss'),
                    label: 'Descartar',
                    style: AppButtonStyle.outline,
                    expand: true,
                    onPressed: _busy ? null : _dismiss,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Whether [user] may read [c] (an empty member list or `*` = everyone).
bool teamChannelReadable(TeamChannel c, String user) => c.members.isEmpty || c.members.contains('*') || c.members.contains(user);

/// The running agentd sessions of [hostId] that can take a team message:
/// those joined to [team] first, then by name.
List<AgentSession> teamAssignCandidates(Iterable<AgentSession> sessions, {required String hostId, required String team}) {
  bool joined(AgentSession s) => s.team?.team == team;
  return [
    for (final s in sessions)
      if (s.hostId == hostId && s.source == SessionSource.agentd && s.status != AgentStatus.exited) s,
  ]..sort((a, b) {
    final ja = joined(a), jb = joined(b);
    if (ja != jb) return ja ? -1 : 1;
    return a.name.compareTo(b.name);
  });
}

/// The channels offered first to [session] when it joins [team] for a
/// message: those the host remembers for its project directory, else the
/// first channel [readable] lists.
List<String> teamAssignDefaultChannels(AgentSession session, {required String team, List<TeamProject>? projects, required List<String> readable}) {
  final cwd = session.cwd;
  final remembered = cwd == null ? null : projects?.where((p) => p.team == team && p.dir == cwd).firstOrNull;
  if (remembered != null && remembered.channels.isNotEmpty) return [...remembered.channels];
  return readable.isEmpty ? const [] : [readable.first];
}

class TeamMessageAssignSheet extends ConsumerStatefulWidget {
  const TeamMessageAssignSheet({super.key, required this.message});
  final TeamMessage message;

  @override
  ConsumerState<TeamMessageAssignSheet> createState() => _TeamMessageAssignSheetState();
}

class _TeamMessageAssignSheetState extends ConsumerState<TeamMessageAssignSheet> {
  String? _session;

  /// The channels for a session that joins (null until a session not in the
  /// team is picked: filled with its defaults then).
  Set<String>? _channels;
  bool _busy = false;

  TeamMessage get _m => widget.message;
  TeamRef get _k => (host: _m.hostId, team: _m.team);

  void _pick(AgentSession s, List<String> readable) {
    final joined = s.team?.team == _m.team;
    setState(() {
      _session = s.name;
      _channels = joined ? null : teamAssignDefaultChannels(s, team: _m.team, projects: ref.read(teamProjectsProvider(_k)).value, readable: readable).toSet();
    });
  }

  Future<void> _assign() async {
    final session = _session;
    if (session == null || _busy) return;
    final channels = _channels == null ? null : (_channels!.toList()..sort());
    setState(() => _busy = true);
    final TeamMessageAssignment r;
    try {
      r = await ref.read(boardRepositoryProvider).assignTeamMessage(_m.hostId, _m.id, session: session, channels: channels);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(context, teamErrorText(e));
      return;
    }
    if (!mounted) return;
    final joined = r.joined ? ', unido al equipo en ${r.channels.map((c) => '#$c').join(', ')}' : '';
    showToast(context, r.warning == null ? 'Asignado a ${r.session}$joined' : 'Asignado a ${r.session}$joined. Aviso: ${r.warning}');
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final sessions = teamAssignCandidates(ref.watch(sessionsProvider).value ?? const [], hostId: _m.hostId, team: _m.team);
    final me = ref.watch(teamStatusProvider(_m.hostId)).value?.where((t) => t.team == _m.team).firstOrNull?.user ?? '';
    final roster = ref.watch(teamRosterProvider(_k));
    // Read the remembered projects now: the defaults of a picked session.
    ref.watch(teamProjectsProvider(_k));
    final readable = [
      for (final c in roster.value?.channels ?? const <TeamChannel>[])
        if (teamChannelReadable(c, me)) c.name,
    ];
    final picked = sessions.where((s) => s.name == _session).firstOrNull;
    final joining = picked != null && picked.team?.team != _m.team;
    final channels = _channels ?? const <String>{};
    final offered = {...readable, ...channels}.toList();
    final canAssign = picked != null && !_busy && (!joining || channels.isNotEmpty);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              const SizedBox(height: 14),
              Semantics(
                header: true,
                child: Text('Asignar a', style: AppFonts.inter(size: 16, weight: FontWeight.w600)),
              ),
              const SizedBox(height: 2),
              Text(
                'Mensaje de ${_m.sender} (equipo ${_m.team}). El agente lo recibe en su buzón y puede responder.',
                style: AppText.caption,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 14),
              if (sessions.isEmpty)
                Text('No hay agentes en marcha en este host. Lanza uno desde «Agentes» y asígnalo después.', style: AppText.body.copyWith(color: AppColors.secondary))
              else ...[
                for (final s in sessions) ...[
                  SelectTile(
                    key: ValueKey('team-assign-session-${s.name}'),
                    selected: _session == s.name,
                    radio: true,
                    minHeight: 48,
                    semanticLabel: '${s.name}, ${s.team?.team == _m.team ? 'en el equipo' : statusLabel(s.status)}',
                    onTap: _busy ? null : () => _pick(s, readable),
                    child: Row(
                      children: [
                        Expanded(child: Text(s.name, style: AppFonts.mono(size: 13.5, weight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
                        const SizedBox(width: 8),
                        if (s.team?.team == _m.team)
                          const TagChip('en el equipo')
                        else
                          Text(statusLabel(s.status), style: AppFonts.inter(size: 12, color: StatusColors.of(s.status).fg)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (joining) ...[
                  const SizedBox(height: 6),
                  Text('${picked.name} no está en el equipo: se une en estos canales', style: AppFonts.inter(size: 13, color: AppColors.secondary)),
                  const SizedBox(height: 4),
                  if (roster.isLoading && offered.isEmpty) const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
                  if (roster.hasError) Text(teamErrorText(roster.error!), style: AppText.caption),
                  for (final c in offered)
                    _check(
                      key: ValueKey('team-assign-channel-$c'),
                      label: '#$c',
                      value: channels.contains(c),
                      onChanged: (v) => setState(() => _channels = v ? {...channels, c} : ({...channels}..remove(c))),
                    ),
                  if (channels.isEmpty) Text('Elige al menos un canal.', style: AppText.caption.copyWith(color: AppColors.waiting)),
                ],
                const SizedBox(height: 14),
                AppButton(
                  key: const ValueKey('team-assign-confirm'),
                  label: _busy ? 'Asignando…' : 'Asignar',
                  expand: true,
                  onPressed: canAssign ? _assign : null,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _check({required Key key, required String label, required bool value, required ValueChanged<bool> onChanged}) => Semantics(
    key: key,
    container: true,
    checked: value,
    button: true,
    label: label,
    excludeSemantics: true,
    child: InkWell(
      onTap: _busy ? null : () => onChanged(!value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Checkbox(value: value, onChanged: _busy ? null : (v) => onChanged(v ?? false)),
            const SizedBox(width: 4),
            Expanded(child: Text(label, style: AppFonts.mono(size: 14))),
          ],
        ),
      ),
    ),
  );
}
