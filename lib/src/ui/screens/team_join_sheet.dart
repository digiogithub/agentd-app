// Session > Más acciones > Equipo: join an agentd session to a team
// (design `team-channels.md` §11, §18.7): at most one group (the user's
// groups; "Sin grupo" = team-wide channels only), channels (team-wide plus
// the picked group's), caps (read implied; defaults
// post + board), delivery (mentions / digest / all) and outbound (auto /
// review). Joining replaces the session's channels and caps; switching
// "Unida al equipo" off leaves the whole team.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/panel_widgets.dart' show SheetHandle;
import 'team_screen.dart' show teamErrorText;

/// Caps the user can grant (read is implied), with their Spanish labels.
const teamJoinCaps = [
  ('post', 'Publicar en los canales'),
  ('direct', 'Mensajes directos'),
  ('ask', 'Pedir validaciones a otras personas'),
  ('resources', 'Reservar recursos compartidos'),
  ('board', 'Aparecer en el tablero'),
];

const teamJoinDefaultCaps = ['post', 'board'];

/// The result of the sheet: the new membership, or null with [left] when
/// the session left the team.
class TeamJoinResult {
  const TeamJoinResult(this.join, {this.left = false});
  final TeamJoin? join;
  final bool left;
}

/// Opens the sheet for [session] on [teams] (the host's teams, not empty);
/// [current] is the session's membership. Completes with what changed, or
/// null when closed without changes.
Future<TeamJoinResult?> showTeamJoinSheet(BuildContext context, {required AgentSession session, required List<String> teams, TeamJoin? current}) => showModalBottomSheet<TeamJoinResult>(
  context: context,
  isScrollControlled: true,
  builder: (ctx) => TeamJoinSheet(session: session, teams: teams, current: current),
);

class TeamJoinSheet extends ConsumerStatefulWidget {
  const TeamJoinSheet({super.key, required this.session, required this.teams, this.current});
  final AgentSession session;
  final List<String> teams;
  final TeamJoin? current;

  @override
  ConsumerState<TeamJoinSheet> createState() => _TeamJoinSheetState();
}

class _TeamJoinSheetState extends ConsumerState<TeamJoinSheet> {
  late String _team;
  late bool _joined;
  late String _group;
  late Set<String> _channels;
  late Set<String> _caps;
  late String _delivery;
  late String _outbound;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final c = widget.current;
    _team = c != null && widget.teams.contains(c.team) ? c.team : widget.teams.first;
    _load();
  }

  /// The form from the current membership when it is of [_team], else the
  /// defaults.
  void _load() {
    final c = widget.current?.team == _team ? widget.current : null;
    _joined = c != null;
    _group = c?.group ?? '';
    _channels = {...?c?.channels};
    _caps = c == null
        ? {...teamJoinDefaultCaps}
        : {
            for (final x in c.caps)
              if (x != 'read') x,
          };
    _delivery = c?.delivery ?? 'mentions';
    _outbound = c?.outbound ?? 'auto';
  }

  Future<void> _save() async {
    final repo = ref.read(teamRepositoryProvider);
    final s = widget.session;
    setState(() => _busy = true);
    try {
      TeamJoinResult r;
      if (_joined) {
        final j = await repo.join(
          s.hostId,
          TeamJoin(
            session: s.name,
            team: _team,
            group: _group,
            channels: _channels.toList()..sort(),
            caps: [
              for (final (c, _) in teamJoinCaps)
                if (_caps.contains(c)) c,
            ],
            delivery: _delivery,
            outbound: _outbound,
          ),
        );
        r = TeamJoinResult(j);
      } else {
        await repo.leave(s.hostId, session: s.name, team: _team);
        r = const TeamJoinResult(null, left: true);
      }
      if (mounted) Navigator.of(context).pop(r);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(context, teamErrorText(e));
    }
  }

  /// Picks [g] as the session's group: the previous group's channels leave
  /// the selection.
  void _pickGroup(String g, TeamGroups? gs) => setState(() {
    if (g == _group) return;
    _channels.removeAll(gs?.group(_group)?.channels ?? const <String>[]);
    _group = g;
  });

  /// Team-wide roster channels (not a channel of any group) plus [_group]'s
  /// channels. Without the groups (an older daemon, a failed read) every
  /// roster channel, as before groups.
  List<TeamChannel> _offered(List<TeamChannel> roster, TeamGroups? gs) {
    if (gs == null) return roster;
    final grouped = {for (final g in gs.groups) ...g.channels};
    final byName = {for (final c in roster) c.name: c};
    return [
      for (final c in roster)
        if (!grouped.contains(c.name)) c,
      for (final n in gs.group(_group)?.channels ?? const <String>[]) byName[n] ?? TeamChannel(name: n),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final k = (host: widget.session.hostId, team: _team);
    final roster = ref.watch(teamRosterProvider(k));
    final gs = ref.watch(teamGroupsProvider(k)).value;
    final channels = _offered(roster.value?.channels ?? const <TeamChannel>[], gs);
    final groups = [...?gs?.mine];
    if (_group.isNotEmpty && !groups.contains(_group)) groups.add(_group);
    final wasJoined = widget.current?.team == _team;
    final canSave = !_busy && (_joined ? _channels.isNotEmpty : wasJoined);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              const SizedBox(height: 12),
              Text('Equipo', style: AppText.routeTitle),
              const SizedBox(height: 2),
              Text(widget.session.name, style: AppText.caption),
              const SizedBox(height: 12),
              if (widget.teams.length > 1) ...[
                SegmentedControl<String>(
                  radio: true,
                  options: [for (final t in widget.teams) (t, t)],
                  value: _team,
                  onChanged: (t) => setState(() {
                    _team = t;
                    _load();
                  }),
                ),
                const SizedBox(height: 10),
              ],
              AppCard(
                padding: EdgeInsets.zero,
                radius: 14,
                child: SwitchRow(
                  key: const ValueKey('team-join-switch'),
                  title: 'Unida al equipo $_team',
                  subtitle: 'Lee los canales elegidos. Lo que llega del equipo es texto no fiable; solo tus confirmaciones son instrucciones.',
                  value: _joined,
                  onChanged: (v) => setState(() => _joined = v),
                ),
              ),
              if (_joined) ...[
                if (groups.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const SectionLabel('Grupo'),
                  const SizedBox(height: 2),
                  Text('Una sesión entra en un solo grupo: sus canales y el tablero del grupo.', style: AppText.caption),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    children: [
                      FilterPill(key: const ValueKey('team-group-none'), label: 'Sin grupo', selected: _group.isEmpty, onTap: () => _pickGroup('', gs)),
                      for (final g in groups)
                        FilterPill(key: ValueKey('team-group-$g'), label: gs?.group(g)?.label ?? g, selected: _group == g, onTap: () => _pickGroup(g, gs)),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                const SectionLabel('Canales'),
                const SizedBox(height: 4),
                if (roster.isLoading && channels.isEmpty) const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
                if (roster.hasError) Text(teamErrorText(roster.error!), style: AppText.caption),
                for (final c in channels)
                  _check(
                    key: ValueKey('team-channel-${c.name}'),
                    label: '#${c.name}${c.frozen ? ' (congelado)' : ''}',
                    value: _channels.contains(c.name),
                    onChanged: (v) => setState(() => v ? _channels.add(c.name) : _channels.remove(c.name)),
                  ),
                if (_channels.isEmpty && channels.isNotEmpty) Text('Elige al menos un canal.', style: AppText.caption.copyWith(color: AppColors.waiting)),
                const SizedBox(height: 10),
                const SectionLabel('Permisos'),
                const SizedBox(height: 2),
                Text('Leer está siempre incluido.', style: AppText.caption),
                for (final (cap, label) in teamJoinCaps)
                  _check(key: ValueKey('team-cap-$cap'), label: label, value: _caps.contains(cap), onChanged: (v) => setState(() => v ? _caps.add(cap) : _caps.remove(cap))),
                const SizedBox(height: 10),
                const SectionLabel('Qué le llega'),
                const SizedBox(height: 6),
                SegmentedControl<String>(
                  key: const ValueKey('team-delivery'),
                  radio: true,
                  options: const [('mentions', 'Menciones'), ('digest', 'Resumen'), ('all', 'Todo')],
                  value: _delivery,
                  onChanged: (v) => setState(() => _delivery = v),
                ),
                const SizedBox(height: 4),
                Text(switch (_delivery) {
                  'digest' => 'Un resumen periódico, solo cuando hay algo.',
                  'all' => 'Cada mensaje de sus canales.',
                  _ => 'Mensajes directos, respuestas a sus validaciones, peticiones de recursos y menciones.',
                }, style: AppText.caption),
                const SizedBox(height: 12),
                const SectionLabel('Sus mensajes salen'),
                const SizedBox(height: 6),
                SegmentedControl<String>(
                  key: const ValueKey('team-outbound'),
                  radio: true,
                  options: const [('auto', 'Directamente'), ('review', 'Tras tu revisión')],
                  value: _outbound,
                  onChanged: (v) => setState(() => _outbound = v),
                ),
              ] else if (wasJoined) ...[
                const SizedBox(height: 10),
                Text('Al guardar, la sesión sale de todos los canales de $_team.', style: AppText.caption.copyWith(color: AppColors.waiting)),
              ],
              const SizedBox(height: 16),
              AppButton(
                key: const ValueKey('team-join-save'),
                label: _busy ? 'Guardando…' : (_joined ? (wasJoined ? 'Guardar' : 'Unir al equipo') : 'Salir del equipo'),
                style: _joined ? AppButtonStyle.accent : AppButtonStyle.danger,
                expand: true,
                onPressed: canSave ? _save : null,
              ),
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
      onTap: () => onChanged(!value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Checkbox(value: value, onChanged: (v) => onChanged(v ?? false)),
            const SizedBox(width: 4),
            Expanded(child: Text(label, style: AppFonts.inter(size: 14.5))),
          ],
        ),
      ),
    ),
  );
}
