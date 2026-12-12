// Unirse a un equipo: redeems a team invite (`agentd://team?...`) on a host.
// The link is pasted, scanned or opened from another app; it is checked here
// to show the team and its hub, and the host's daemon redeems it. It carries a
// one-time code: never logged, and cleared once used.

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'team_screen.dart';

/// User names the hub accepts (agentd `team.ValidUser`).
final _userRe = RegExp(r'^[a-z0-9._-]{1,32}$');

/// User-facing (Spanish) text for a failed join.
String teamLinkErrorText(Object e, String team) => switch (e is TeamException ? e.failure : TeamFailure.unavailable) {
  TeamFailure.conflict => 'Este host ya está en un equipo llamado «$team». Dos equipos del mismo host no pueden llamarse igual, aunque estén en hubs distintos.',
  TeamFailure.forbidden => 'Invitación rechazada: no existe, ya se usó, ha caducado o la denegaron. Pide una nueva a un admin del equipo.',
  TeamFailure.invalid => 'El host no acepta el enlace o el usuario. Revisa los datos o actualiza agentd.',
  TeamFailure.busy => 'El host está ocupado: prueba dentro de un rato.',
  _ => 'No se pudo llegar al host, al relay o al hub del equipo. Inténtalo de nuevo.',
};

class TeamLinkScreen extends ConsumerStatefulWidget {
  /// [link] fills the invite in (a deep link).
  const TeamLinkScreen({super.key, this.link});
  final String? link;

  @override
  ConsumerState<TeamLinkScreen> createState() => _TeamLinkScreenState();
}

class _TeamLinkScreenState extends ConsumerState<TeamLinkScreen> {
  late final _link = TextEditingController(text: widget.link);
  final _user = TextEditingController();
  final _display = TextEditingController();
  String? _hostId;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _link.dispose();
    _user.dispose();
    _display.dispose();
    super.dispose();
  }

  /// The invite in the field, null while it is not a valid one.
  TeamInvite? get _invite {
    if (_link.text.trim().isEmpty) return null;
    try {
      return ref.read(teamRepositoryProvider).parseInvite(_link.text);
    } on TeamException {
      return null;
    }
  }

  void _fill(String text, String otherwise) {
    if (teamLinkCandidates(text).isEmpty) {
      showToast(context, otherwise);
      return;
    }
    setState(() {
      _link.text = text.trim();
      _error = null;
    });
  }

  Future<void> _paste() async {
    final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (mounted) _fill(t, 'El portapapeles no contiene un enlace agentd://team?…');
  }

  Future<void> _scan() async {
    final t = await ref.read(teamQrScannerProvider)(context);
    if (mounted && t != null) _fill(t, 'Ese QR no es una invitación de equipo');
  }

  Future<void> _join(TeamInvite invite, String hostId) async {
    final user = _user.text.trim();
    if (user.isNotEmpty && !_userRe.hasMatch(user)) {
      setState(() => _error = 'El usuario solo admite minúsculas, números, punto, guion y guion bajo (32 como máximo).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(teamRepositoryProvider).joinLink(hostId, invite, user: user, display: _display.text.trim());
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = teamLinkErrorText(e, invite.team);
        });
      }
      return;
    }
    if (!mounted) return;
    _link.clear();
    ref.invalidate(teamStatusProvider(hostId));
    showToast(context, invite.bootstrap ? 'Host vinculado: ahora crea el equipo' : 'Solicitud enviada: falta que un admin la apruebe');
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => TeamScreen(hostId: hostId, team: invite.team, bootstrap: invite.bootstrap)));
  }

  @override
  Widget build(BuildContext context) {
    final hosts = [
      for (final h in ref.watch(hostsProvider).value ?? const <HostStatus>[])
        if (h.state == HostState.online && h.capabilities?.agentdSocket != null && h.config.canManageTeams) h.config,
    ];
    final picked = hosts.length == 1 ? hosts.single.id : hosts.where((h) => h.id == _hostId).firstOrNull?.id;
    final invite = _invite;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const RouteHeader(title: 'Unirse a un equipo', close: true),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                children: [
                  Text('Pega o escanea la invitación que te dio un admin del equipo. Vale una sola vez.', style: AppText.body),
                  const SizedBox(height: 16),
                  LabeledField(
                    label: 'Invitación del equipo',
                    child: AppTextField(
                      key: const ValueKey('team-link'),
                      controller: _link,
                      hint: 'agentd://team?v=1&u=…',
                      mono: true,
                      enabled: !_busy,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.done,
                      maxLines: 4,
                      onChanged: (_) => setState(() => _error = null),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      AppButton(label: 'Escanear QR', style: AppButtonStyle.outline, icon: Icons.qr_code_scanner, onPressed: _busy ? null : _scan),
                      AppButton(label: 'Pegar del portapapeles', style: AppButtonStyle.outline, icon: Icons.content_paste, onPressed: _busy ? null : _paste),
                    ],
                  ),
                  if (invite == null && _link.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Ese enlace no es una invitación de equipo válida. Cópialo completo.', key: const ValueKey('team-link-invalid'), style: AppFonts.inter(size: 13.5, color: AppColors.danger)),
                  ],
                  if (invite != null) ...[
                    const SizedBox(height: 16),
                    AppCard(
                      key: const ValueKey('team-link-preview'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(invite.team, style: AppText.cardTitle),
                          const SizedBox(height: 4),
                          Text('Hub ${invite.hubLabel}', style: AppText.caption),
                          const SizedBox(height: 6),
                          Text(
                            invite.bootstrap
                                ? 'Invitación de arranque: serás el primer admin y crearás el equipo.'
                                : 'Un admin del equipo tendrá que aprobar la entrada.',
                            style: AppText.body,
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  const SectionLabel('Host que se une'),
                  const SizedBox(height: 8),
                  if (hosts.isEmpty) Text('No hay ningún host conectado con agentd en el que puedas hacerlo.', key: const ValueKey('team-link-no-host'), style: AppText.caption),
                  for (final h in hosts) ...[
                    SelectTile(
                      key: ValueKey('team-link-host-${h.id}'),
                      selected: picked == h.id,
                      radio: true,
                      minHeight: 48,
                      onTap: _busy ? null : () => setState(() => _hostId = h.id),
                      child: Align(alignment: Alignment.centerLeft, child: Text(h.name, style: AppFonts.inter(size: 14.5))),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const SizedBox(height: 8),
                  LabeledField(
                    label: 'Tu usuario en el equipo (opcional)',
                    child: AppTextField(key: const ValueKey('team-link-user'), controller: _user, hint: 'El usuario del host', mono: true, enabled: !_busy),
                  ),
                  const SizedBox(height: 12),
                  LabeledField(
                    label: 'Nombre visible (opcional)',
                    child: AppTextField(key: const ValueKey('team-link-display'), controller: _display, hint: 'Ana García', enabled: !_busy),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: Container(
                        key: const ValueKey('team-link-error'),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: AppColors.dangerBg, borderRadius: BorderRadius.circular(12)),
                        child: Text(_error!, style: AppText.body),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  AppButton(
                    key: const ValueKey('team-link-join'),
                    label: _busy ? 'Uniendo…' : (invite == null ? 'Unirse' : 'Unirse a ${invite.team}'),
                    expand: true,
                    onPressed: _busy || invite == null || picked == null ? null : () => _join(invite, picked),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
