// Equipo: one team of one host (agentd team channels, design
// `team-channels.md` §10-§13, §16). Tabs:
//   Pendientes  cross asks waiting for this user: review (sign an answer) or
//               confirm (sign the owner's decision, or forward); closed asks.
//   Tablero     per person their sessions and tasks, open asks, resources
//               and leases ("Forzar liberación" for stewards and admins);
//               a view selector: my groups (default), one group, or the
//               whole team (admins).
//   Grupos      the team's groups (design §18): join / request / leave /
//               withdraw, owners and admins decide join requests, create a
//               group. Every action signs a group statement with the device key.
//   Miembros    roster, this device's key ("Registrar este dispositivo"),
//               members and devices waiting for an admin ("Aprobar" signs
//               the next roster version).
//   Salida      outgoing messages held for review (Enviar / Descartar).
// Every list is read again on the host's `team.*` events (providers.dart)
// and on pull-to-refresh. Signing happens in the repository with this
// app's device key; this screen only asks for a confirmation first.

import 'dart:convert' show utf8;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../format.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'team_ask_card.dart';

enum TeamTab { pendientes, tablero, grupos, miembros, salida }

/// User-facing (Spanish) text for a team failure.
String teamErrorText(Object e, {bool signing = false}) {
  final f = e is TeamException ? e.failure : TeamFailure.unavailable;
  return switch (f) {
    TeamFailure.forbidden => 'Este dispositivo no tiene permiso para hacer eso en el equipo',
    TeamFailure.notFound => 'Ya no existe: quizá se resolvió desde otro dispositivo',
    TeamFailure.invalid => 'El equipo lo rechazó: ya no es válido (¿caducado o ya respondido?)',
    TeamFailure.conflict => 'Ya estaba hecho o cambió mientras tanto: vuelve a cargar',
    TeamFailure.busy => 'Demasiadas solicitudes seguidas: prueba dentro de un rato',
    TeamFailure.verification => 'La verificación de firmas falló: no se ha firmado ni enviado nada',
    TeamFailure.deviceKey => 'La clave de este dispositivo no está disponible: no se ha firmado nada',
    TeamFailure.unavailable => signing ? 'Sin conexión con el host: no se ha enviado nada' : 'Sin conexión con el host o su agentd no tiene canales de equipo',
  };
}

String teamAskStateLabel(TeamAskState s) => switch (s) {
  TeamAskState.pendingOwnerPre => 'Espera al propietario',
  TeamAskState.pendingReviewer => 'Espera revisión',
  TeamAskState.pendingOwner => 'Espera confirmación',
  TeamAskState.confirmed => 'Confirmada',
  TeamAskState.rejected => 'Rechazada',
  TeamAskState.expired => 'Caducada',
  TeamAskState.verifyFailed => 'Verificación fallida',
  TeamAskState.cancelled => 'Cancelada',
  TeamAskState.unknown => 'Desconocido',
};

String reviewDecisionLabel(ReviewDecision d) => switch (d) {
  ReviewDecision.approve => 'Aprueba',
  ReviewDecision.reject => 'Rechaza',
  ReviewDecision.changes => 'Pide cambios',
};

String teamRoleLabel(TeamRole r) => switch (r) {
  TeamRole.admin => 'admin',
  TeamRole.member => 'miembro',
  TeamRole.observer => 'observador',
  TeamRole.guest => 'invitado',
};

String teamLinkLabel(TeamLinkState s) => switch (s) {
  TeamLinkState.online => 'conectado',
  TeamLinkState.offline => 'sin conexión',
  TeamLinkState.connecting => 'conectando',
  TeamLinkState.paused => 'en pausa',
  TeamLinkState.pending => 'pendiente de aprobar',
  TeamLinkState.unknown => 'estado desconocido',
};

/// Why a lease request reached the owner and the stewards.
String _escalationText(String reason) => switch (reason) {
  'deadlock' => 'Interbloqueo: se esperan entre sí',
  'refused' => 'El titular se niega a liberarlo',
  'unanswered' => 'El titular no ha respondido',
  'eta_passed' => 'Pasó la hora prometida',
  _ => 'Escalado: $reason',
};

/// The holder's answer to the request on [l], '' when it has none yet.
String _leaseAnswer(TeamLease l) => switch (l.answer) {
  TeamLeaseAnswer.none => l.requestedBy == null ? '' : 'sin respuesta',
  TeamLeaseAnswer.release => 'lo libera',
  TeamLeaseAnswer.eta =>
    l.eta == null
        ? 'lo liberará pronto'
        : l.eta!.isBefore(DateTime.now())
        ? 'prometió liberarlo ${relativeTime(l.eta!)}'
        : 'lo liberará ${teamUntil(l.eta)}',
  TeamLeaseAnswer.refuse => 'se niega',
};

/// "en 23 h", "en 5 min", "caducada".
String teamUntil(DateTime? t) {
  if (t == null) return '';
  final d = t.difference(DateTime.now());
  if (d.isNegative) return 'caducada';
  if (d.inMinutes < 60) return 'en ${d.inMinutes < 1 ? 1 : d.inMinutes} min';
  if (d.inHours < 48) return 'en ${d.inHours} h';
  return 'en ${d.inDays} días';
}

/// A signing confirmation: pops true on [action] (key `team-dialog-confirm`).
Future<bool> showTeamConfirmDialog(BuildContext context, {required String title, required String body, required String action, bool danger = false, Widget? extra}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title, style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(body, style: AppText.body),
            if (extra != null) ...[const SizedBox(height: 10), extra],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
        TextButton(
          key: const ValueKey('team-dialog-confirm'),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(action, style: TextStyle(color: danger ? AppColors.danger : AppColors.accentLight)),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// A labelled block of text (the question, the other person's answer).
Widget teamQuote(String label, String text, {Key? key, Color? border}) => Container(
  key: key,
  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
  decoration: BoxDecoration(
    color: AppColors.bg,
    borderRadius: BorderRadius.circular(10),
    border: Border.all(color: border ?? AppColors.border),
  ),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label, style: AppText.caption),
      const SizedBox(height: 4),
      SelectableText(text, style: AppFonts.inter(size: 14.5, color: AppColors.text, height: 1.45)),
    ],
  ),
);

Widget teamMeta(List<String> parts) => Text(parts.where((p) => p.isNotEmpty).join(' · '), style: AppText.caption);

/// Title, state, id, target, age and expiry of a cross ask.
Widget teamAskHeader(TeamAsk a, String title) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Row(
      children: [
        Expanded(child: Text(title, style: AppText.cardTitle)),
        const SizedBox(width: 8),
        StatusPill(teamAskStateLabel(a.state), bg: AppColors.waiting, fg: AppColors.onWaiting),
      ],
    ),
    const SizedBox(height: 4),
    teamMeta(['#${a.ask}', a.to, relativeTime(a.createdAt), if (a.expiresAt != null) 'caduca ${teamUntil(a.expiresAt)}']),
  ],
);

/// The question with its options and task.
Widget teamAskDetails(TeamAsk a) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    teamQuote('Pregunta', a.question, key: ValueKey('ask-question-${a.ask}')),
    if (a.options.isNotEmpty || a.task.isNotEmpty) ...[
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (a.options.isNotEmpty) Text('Opciones:', style: AppText.caption),
          for (final o in a.options) TagChip(o),
          if (a.task.isNotEmpty) TagChip('tarea ${a.task}'),
        ],
      ),
    ],
  ],
);


/// `@user` or `area:x`: where a cross ask can be forwarded.
final teamAddressRe = RegExp(r'^(@[A-Za-z0-9._-]+|area:\S+)$');

/// Group (and channel) names: design §18.2.
final teamGroupNameRe = RegExp(r'^[a-z0-9._-]{1,64}$');

String teamGroupJoinLabel(TeamGroupJoinMode m) => switch (m) {
  TeamGroupJoinMode.open => 'abierto',
  TeamGroupJoinMode.approval => 'con aprobación',
  TeamGroupJoinMode.closed => 'cerrado',
};

/// The toast after a signed group statement.
String teamGroupResultText(TeamGroupResult r, String group, {String user = ''}) => switch (r) {
  TeamGroupResult.created => 'Grupo «$group» creado: eres su propietario',
  TeamGroupResult.member => 'Ya eres miembro de «$group»',
  TeamGroupResult.pending => 'Solicitud enviada: falta que la aprueben en «$group»',
  TeamGroupResult.left => 'Has salido de «$group»',
  TeamGroupResult.withdrawn => 'Solicitud para «$group» retirada',
  TeamGroupResult.dissolved => 'Has salido y «$group» se ha disuelto',
  TeamGroupResult.approved => '@$user ya es miembro de «$group»',
  TeamGroupResult.denied => 'Solicitud de @$user rechazada',
  TeamGroupResult.unknown => 'Firmado y enviado',
};

class TeamScreen extends ConsumerStatefulWidget {
  const TeamScreen({super.key, required this.hostId, required this.team, this.initialTab = TeamTab.pendientes, this.bootstrap});
  final String hostId;
  final String team;
  final TeamTab initialTab;

  /// Right after joining by link: whether the invite creates the team. Null
  /// when not known (the daemon does not report it later).
  final bool? bootstrap;

  @override
  ConsumerState<TeamScreen> createState() => _TeamScreenState();
}

class _TeamScreenState extends ConsumerState<TeamScreen> {
  late TeamTab _tab = widget.initialTab;
  final Set<String> _busy = {};
  final Map<String, TextEditingController> _texts = {};
  final Map<String, TeamRole> _roles = {};

  /// Pending devices of admin members: sign rosters once admitted (default on).
  final Map<String, bool> _deviceAdmin = {};
  bool _showClosed = false;

  /// The host left the team while this screen was open.
  bool _unlinked = false;

  TeamRef get _k => (host: widget.hostId, team: widget.team);
  TeamRepository get _repo => ref.read(teamRepositoryProvider);

  TextEditingController _text(String key) => _texts.putIfAbsent(key, TextEditingController.new);

  @override
  void dispose() {
    for (final c in _texts.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _invalidateAll() {
    ref.invalidate(teamAsksProvider(_k));
    ref.invalidate(teamBoardProvider(_k));
    ref.invalidate(teamRosterProvider(_k));
    ref.invalidate(teamPendingProvider(_k));
    ref.invalidate(teamOutboxProvider(_k));
    ref.invalidate(teamGroupsProvider(_k));
    ref.invalidate(teamProjectsProvider(_k));
    ref.invalidate(teamAgentsProvider(_k));
  }

  /// Runs [f] with [key] busy; a failure becomes a toast, a success [ok].
  Future<bool> _act(String key, Future<void> Function() f, {String? ok, bool signing = false}) async {
    setState(() => _busy.add(key));
    try {
      await f();
    } catch (e) {
      if (mounted) {
        setState(() => _busy.remove(key));
        showToast(context, teamErrorText(e, signing: signing));
        _invalidateAll();
      }
      return false;
    }
    if (!mounted) return true;
    setState(() => _busy.remove(key));
    if (ok != null) showToast(context, ok);
    _invalidateAll();
    return true;
  }

  Future<bool> _confirmDialog({required String title, required String body, required String action, bool danger = false, Widget? extra}) =>
      showTeamConfirmDialog(context, title: title, body: body, action: action, danger: danger, extra: extra);

  // -------------------------------------------------------------------------
  // Actions
  // -------------------------------------------------------------------------

  Future<void> _answer(TeamAsk a, ReviewDecision d) async {
    final text = _text('review-${a.ask}').text.trim();
    final ok = await _confirmDialog(
      title: '¿Firmar «${reviewDecisionLabel(d).toLowerCase()}»?',
      body:
          'Tu respuesta a ${a.fromUser} se firma con este dispositivo y se envía al equipo. El agente no la verá hasta que ${a.fromUser} la confirme.'
          '${text.isEmpty ? '' : '\n\nTu comentario: «$text»'}',
      action: 'Firmar y enviar',
      danger: d == ReviewDecision.reject,
    );
    if (!ok || !mounted) return;
    final sent = await _act('ask-${a.ask}', () => _repo.answer(widget.hostId, a, d, text), ok: 'Respuesta firmada y enviada', signing: true);
    if (sent) _text('review-${a.ask}').clear();
  }

  Future<void> _admitMember(PendingTeamMember m, int version) async {
    final role = _roles[m.user] ?? m.requestedRole ?? TeamRole.member;
    final areas = [
      for (final a in _text('areas-${m.user}').text.split(RegExp(r'[,\s]+')))
        if (a.trim().isNotEmpty) a.trim(),
    ];
    final ok = await _confirmDialog(
      title: '¿Firmar el roster v${version + 1}?',
      body:
          'Se firma la versión ${version + 1} del roster con este dispositivo y se propone al equipo: añade a ${m.display.isEmpty ? m.user : m.display} (@${m.user}) como ${teamRoleLabel(role)}'
          '${areas.isEmpty ? '' : ', áreas ${areas.join(', ')}'}.',
      action: 'Firmar y aprobar',
    );
    if (!ok || !mounted) return;
    await _act('admit-${m.user}', () async {
      final v = await _repo.admit(
        widget.hostId,
        widget.team,
        members: [TeamAdmission(m, role: role, areas: areas)],
      );
      if (mounted) showToast(context, 'Roster v$v firmado: @${m.user} añadido');
    }, signing: true);
  }

  Future<void> _admitDevice(PendingTeamDevice d, int version, {required bool admin}) async {
    final ok = await _confirmDialog(
      title: '¿Firmar el roster v${version + 1}?',
      body:
          'Se firma la versión ${version + 1} del roster con este dispositivo y se propone al equipo: añade el dispositivo «${d.name.isEmpty ? d.kid : d.name}» de @${d.user}'
          '${admin ? ' como dispositivo administrador (podrá firmar el roster)' : ''}.',
      action: 'Firmar y aprobar',
    );
    if (!ok || !mounted) return;
    await _act('admit-${d.kid}', () async {
      final v = await _repo.admit(widget.hostId, widget.team, devices: [d], adminDevices: {if (admin) d.kid});
      if (mounted) showToast(context, 'Roster v$v firmado: dispositivo añadido');
    }, signing: true);
  }

  Future<void> _setDeviceAdmin(TeamMember m, TeamDevice d, int version, {required bool admin}) async {
    final name = d.name.isEmpty ? d.kid : d.name;
    final ok = await _confirmDialog(
      title: '¿Firmar el roster v${version + 1}?',
      body: admin
          ? 'Se firma la versión ${version + 1} del roster con este dispositivo: «$name» de @${m.user} pasa a ser dispositivo administrador y podrá firmar el roster.'
          : 'Se firma la versión ${version + 1} del roster con este dispositivo: «$name» de @${m.user} deja de poder firmar el roster.',
      action: admin ? 'Firmar y hacer admin' : 'Firmar y quitar',
      danger: !admin,
    );
    if (!ok || !mounted) return;
    await _act('device-admin-${d.kid}', () async {
      final v = await _repo.setDeviceAdmin(widget.hostId, widget.team, user: m.user, kid: d.kid, admin: admin);
      if (mounted) showToast(context, admin ? 'Roster v$v firmado: «$name» firma el roster' : 'Roster v$v firmado: «$name» ya no firma el roster');
    }, signing: true);
  }

  Future<void> _createGenesis(TeamStatus st) async {
    final ok = await _confirmDialog(
      title: '¿Crear el equipo ${widget.team}?',
      body:
          'Se firma con este dispositivo la versión 1 del roster: @${st.user} como admin, este host${st.hostLabel.isEmpty ? '' : ' (${st.hostLabel})'} y este dispositivo como dispositivo admin, con un canal #general. Después podrás invitar a más personas.',
      action: 'Firmar y crear',
    );
    if (!ok || !mounted) return;
    await _act(
      'genesis',
      () async {
        await _repo.createGenesis(widget.hostId, widget.team, deviceName: 'Este móvil');
        ref.invalidate(teamStatusProvider(widget.hostId));
        _invalidateAll();
      },
      ok: 'Equipo creado: roster v1 firmado',
      signing: true,
    );
  }

  Future<void> _unlink({bool force = false, String why = ''}) async {
    final host = ref.read(hostNamesProvider)[widget.hostId] ?? widget.hostId;
    final ok = force
        ? await _confirmDialog(
            title: '¿Desvincular de todos modos?',
            body: '$host es el único host de un admin en ${widget.team}: nadie podrá invitar ni administrar el equipo.\n\nRespuesta de agentd: $why',
            action: 'Desvincular de todos modos',
            danger: true,
          )
        : await _confirmDialog(
            title: '¿Desvincular $host de ${widget.team}?',
            body:
                'El host sale del equipo y sus sesiones dejan los canales. Los mensajes pendientes de envío se descartan y las preguntas abiertas al equipo se cancelan. El historial del buzón se conserva. Para volver hará falta una invitación nueva.',
            action: 'Desvincular',
            danger: true,
          );
    if (!ok || !mounted) return;
    setState(() => _busy.add('unlink'));
    final TeamUnlinkResult r;
    try {
      r = await _repo.unlink(widget.hostId, widget.team, force: force);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy.remove('unlink'));
      if (!force && e is TeamException && e.failure == TeamFailure.conflict) return _unlink(force: true, why: e.message);
      showToast(context, teamErrorText(e));
      ref.invalidate(teamStatusProvider(widget.hostId));
      return;
    }
    if (!mounted) return;
    ref.invalidate(teamStatusProvider(widget.hostId));
    setState(() {
      _busy.remove('unlink');
      _unlinked = true;
    });
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('team-unlink-result'),
        title: Text('$host ya no está en ${widget.team}', style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
        content: SingleChildScrollView(
          child: Text(
            [
              if (r.sessions.isNotEmpty) 'Sesiones que han salido: ${r.sessions.join(', ')}.',
              'Mensajes descartados: ${r.droppedMessages}. Preguntas canceladas: ${r.cancelledAsks}.',
              if (r.inRoster) 'El roster del equipo aún incluye este host: pide a un admin que lo quite.',
            ].join('\n\n'),
            style: AppText.body,
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
      ),
    );
    if (mounted) Navigator.of(context).maybePop();
  }

  /// Waiting for an admin, or (bootstrap invite) for this user to create the
  /// team.
  Widget _noRosterView(TeamStatus st) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
    children: [
      if (widget.bootstrap != true) ...[
        AppCard(
          key: const ValueKey('team-waiting-admin'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Pendiente de aprobar', style: AppText.cardTitle),
              const SizedBox(height: 6),
              Text('Un admin del equipo tiene que aprobar a @${st.user}. Cuando lo haga, aquí aparecerán el tablero y los miembros.', style: AppText.body),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],
      if (widget.bootstrap != false) _genesisCard(st),
    ],
  );

  Widget _genesisCard(TeamStatus st) =>
      AppCard(
        key: const ValueKey('team-genesis'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('El equipo aún no tiene roster', style: AppText.cardTitle),
            const SizedBox(height: 6),
            Text(
              '${widget.bootstrap == true ? 'Este host canjeó' : 'Solo si este host canjeó'} la invitación de arranque del hub: para crear el equipo, firma desde este móvil el roster inicial: tú (@${st.user}) quedas como admin y la clave de este dispositivo firmará las aprobaciones y los cambios del roster.',
              style: AppText.body,
            ),
            const SizedBox(height: 12),
            if (_canOperate)
              AppButton(
                key: const ValueKey('team-genesis-create'),
                label: _busy.contains('genesis') ? 'Firmando…' : 'Crear el equipo',
                onPressed: _busy.contains('genesis') ? null : () => _createGenesis(st),
              )
            else
              Text('Este dispositivo solo puede ver: crea el equipo desde un dispositivo con permiso para operar.', style: AppText.caption),
          ],
        ),
      );

  Future<void> _register() async {
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => const TeamTextPromptDialog(
        title: 'Registrar este dispositivo',
        body: 'Su clave queda pendiente hasta que un admin del equipo la apruebe. Con ella firmarás tus validaciones.',
        hint: 'Nombre del dispositivo',
        initial: 'Este móvil',
        fieldKey: ValueKey('team-device-name'),
        actionKey: ValueKey('team-register-confirm'),
        action: 'Registrar',
      ),
    );
    if (name == null || !mounted) return;
    await _act('register', () async {
      // true: the key is already active in the roster; false: pending until an admin signs it in.
      final active = await _repo.registerDevice(widget.hostId, widget.team, name: name.isEmpty ? 'Móvil' : name);
      if (mounted) showToast(context, active ? 'Este dispositivo ya está en el roster' : 'Dispositivo registrado: falta que un admin lo apruebe');
    });
  }

  Future<void> _reviewOutbox(TeamOutboxItem it, bool approve) async {
    if (!approve) {
      final ok = await _confirmDialog(title: '¿Descartar el mensaje?', body: 'El mensaje de ${it.session} para ${it.to} no se enviará.', action: 'Descartar', danger: true);
      if (!ok || !mounted) return;
    }
    await _act('outbox-${it.id}', () => _repo.reviewOutbox(widget.hostId, it.id, approve: approve), ok: approve ? 'Mensaje enviado' : 'Mensaje descartado');
  }

  /// The owner answers a request for a lease its session holds.
  Future<void> _respondLease(TeamLease l, TeamLeaseAnswer answer) async {
    int? minutes;
    final who = l.requestedBy?.toString() ?? 'otra sesión';
    final session = l.holder?.session ?? '';
    if (answer == TeamLeaseAnswer.eta) {
      minutes = await showDialog<int>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text('¿Cuándo lo liberará $session?', style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
          children: [
            for (final m in const [15, 30, 60, 120])
              SimpleDialogOption(
                key: ValueKey('lease-eta-$m'),
                onPressed: () => Navigator.pop(ctx, m),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(m < 60 ? 'En $m min' : 'En ${m ~/ 60} h', style: AppText.body),
                ),
              ),
          ],
        ),
      );
      if (minutes == null || !mounted) return;
    } else {
      final release = answer == TeamLeaseAnswer.release;
      final ok = await _confirmDialog(
        title: release ? '¿Liberar ${l.resource}?' : '¿Negarse a liberar ${l.resource}?',
        body: release
            ? 'Respondes por $session: libera el recurso para $who. Se avisa a $session de que debe dejarlo en un estado seguro y dejar de usarlo.'
            : 'Respondes por $session: se queda el recurso. Se avisa a $who, y al dueño de la petición y a los stewards del recurso.',
        action: release ? 'Liberar' : 'Negarse',
        danger: release,
      );
      if (!ok || !mounted) return;
    }
    final okText = switch (answer) {
      TeamLeaseAnswer.release => '${l.resource}: respondido «liberar»',
      TeamLeaseAnswer.eta => '${l.resource}: respondido «en $minutes min»',
      _ => '${l.resource}: respondido «se niega»',
    };
    await _act('lease-${l.lease}', () => _repo.respondLease(widget.hostId, widget.team, l, answer, etaMinutes: minutes), ok: okText);
  }

  Future<void> _forceRelease(TeamLease l) async {
    final ok = await _confirmDialog(
      title: '¿Forzar la liberación de ${l.resource}?',
      body: 'Se firma con este dispositivo una liberación forzada: ${l.holder ?? 'quien lo tiene'} pierde el recurso al momento y se le avisa. Queda registrado en la auditoría del equipo.',
      action: 'Forzar liberación',
      danger: true,
    );
    if (!ok || !mounted) return;
    await _act('lease-${l.lease}', () => _repo.forceRelease(widget.hostId, widget.team, l), ok: '${l.resource} liberado', signing: true);
  }

  /// Runs a signed group statement; its result becomes the toast.
  Future<bool> _groupAct(String key, Future<TeamGroupResult> Function() f, String label, {String user = ''}) => _act(key, () async {
    final r = await f();
    if (mounted) showToast(context, teamGroupResultText(r, label, user: user));
  }, signing: true);

  Future<void> _joinGroup(TeamGroup g) async {
    final approval = g.join == TeamGroupJoinMode.approval;
    final ok = await _confirmDialog(
      title: approval ? '¿Solicitar unirte a «${g.label}»?' : '¿Unirte a «${g.label}»?',
      body: approval
          ? 'Se firma con este dispositivo una solicitud para entrar en el grupo. Sus propietarios (o un admin) la aprueban o la rechazan.'
          : 'Se firma con este dispositivo tu entrada en el grupo: verás sus sesiones en el tablero y tus sesiones podrán usar sus canales.',
      action: approval ? 'Firmar y solicitar' : 'Firmar y unirme',
    );
    if (!ok || !mounted) return;
    await _groupAct('group-${g.name}', () => _repo.joinGroup(widget.hostId, widget.team, g.name), g.label);
  }

  Future<void> _leaveGroup(TeamGroup g, {required bool withdraw}) async {
    final last = !withdraw && g.members.length == 1;
    final ok = await _confirmDialog(
      title: withdraw ? '¿Retirar la solicitud?' : '¿Salir de «${g.label}»?',
      body: withdraw
          ? 'Se firma con este dispositivo la retirada de tu solicitud para «${g.label}».'
          : 'Se firma con este dispositivo tu salida. Tus sesiones unidas a este grupo pierden sus canales de grupo.${last ? ' Eres el último miembro: el grupo se disuelve.' : ''}',
      action: withdraw ? 'Firmar y retirar' : 'Firmar y salir',
      danger: !withdraw,
    );
    if (!ok || !mounted) return;
    final done = await _groupAct('group-${g.name}', () => _repo.leaveGroup(widget.hostId, widget.team, g.name), g.label);
    // The board filtered by a group this user just left would be refused.
    if (done && !withdraw && mounted && ref.read(teamBoardViewProvider(_k)).group == g.name) {
      ref.read(teamBoardViewProvider(_k).notifier).set((scope: TeamBoardScope.groups, group: ''));
    }
  }

  Future<void> _decideGroup(TeamGroup g, TeamGroupRequest r, bool approve) async {
    final ok = await _confirmDialog(
      title: approve ? '¿Aceptar a @${r.user} en «${g.label}»?' : '¿Rechazar a @${r.user}?',
      body: approve
          ? 'Se firma con este dispositivo tu aprobación: @${r.user} entra en «${g.label}» y ve sus sesiones y canales.'
          : 'Se firma con este dispositivo el rechazo de la solicitud de @${r.user} para «${g.label}».',
      action: approve ? 'Firmar y aprobar' : 'Firmar y rechazar',
      danger: !approve,
    );
    if (!ok || !mounted) return;
    await _groupAct('request-${g.name}-${r.user}', () => _repo.decideGroupRequest(widget.hostId, widget.team, g.name, r, approve: approve), g.label, user: r.user);
  }

  Future<void> _createGroup(TeamGroups gs) async {
    final taken = {for (final g in gs.groups) g.name, ...?ref.read(teamRosterProvider(_k)).value?.channels.map((c) => c.name)};
    final v = await showDialog<_NewGroup>(context: context, builder: (ctx) => _CreateGroupDialog(taken: taken));
    if (v == null || !mounted) return;
    await _groupAct('group-create', () => _repo.createGroup(widget.hostId, widget.team, v.name, display: v.display, join: v.join), v.display.isEmpty ? v.name : v.display);
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final hostName = ref.watch(hostNamesProvider)[widget.hostId] ?? widget.hostId;
    // The team left the host's list (unlinked here or from another device).
    ref.listen(teamStatusProvider(widget.hostId), (before, now) {
      bool has(AsyncValue<List<TeamStatus>>? v) => v?.value?.any((t) => t.team == widget.team) ?? false;
      if (now.hasValue && has(before) != has(now)) setState(() => _unlinked = !has(now));
    });
    if (_unlinked) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RouteHeader(title: 'Equipo', subtitle: '${widget.team} · $hostName'),
              KeyedSubtree(key: const ValueKey('team-unlinked'), child: _empty('$hostName ya no está en el equipo ${widget.team}. Para volver hace falta una invitación nueva.')),
            ],
          ),
        ),
      );
    }
    final st = _status;
    final canUnlink = (ref.watch(hostConfigProvider(widget.hostId))?.canManageTeams ?? false) && (ref.watch(teamCanUnlinkProvider(widget.hostId)).value ?? false);
    final roster = ref.watch(teamRosterProvider(_k)).value;
    final teamName = roster == null || roster.name.isEmpty ? widget.team : '${roster.name} (${widget.team})';
    final waiting = ref.watch(teamAsksProvider(_k)).value?.waiting ?? 0;
    final outbox = ref.watch(teamOutboxProvider(_k)).value?.length ?? 0;
    final requests = _groupRequests(ref.watch(teamGroupsProvider(_k)).value).length;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RouteHeader(
              title: 'Equipo',
              subtitle: '$teamName · $hostName',
              trailing: [
                if (canUnlink && st != null)
                  RoundIconButton(
                    key: const ValueKey('team-unlink'),
                    icon: Icons.link_off,
                    label: 'Desvincular este host del equipo',
                    fg: AppColors.danger,
                    onPressed: _busy.contains('unlink') ? null : _unlink,
                  ),
              ],
            ),
            if (st != null && st.hubLabel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text('Hub ${st.hubLabel}', key: const ValueKey('team-hub'), style: AppText.caption, overflow: TextOverflow.ellipsis),
              ),
            if (st != null && st.needsGenesis)
              Expanded(child: _noRosterView(st))
            else ...[
              if (st?.state == TeamLinkState.pending)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                  child: Text('Pendiente: un admin del equipo tiene que aprobar a @${st!.user}.', key: const ValueKey('team-pending-note'), style: AppFonts.inter(size: 13, color: AppColors.waiting)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                // Five tabs do not fit a narrow phone: below the minimum
                // width the bar scrolls sideways instead of wrapping labels.
                child: LayoutBuilder(
                  builder: (context, c) {
                    final bar = SegmentedControl<TeamTab>(
                      options: [
                        (TeamTab.pendientes, waiting > 0 ? 'Pendientes $waiting' : 'Pendientes'),
                        (TeamTab.tablero, 'Tablero'),
                        (TeamTab.grupos, requests > 0 ? 'Grupos $requests' : 'Grupos'),
                        (TeamTab.miembros, 'Miembros'),
                        (TeamTab.salida, outbox > 0 ? 'Salida $outbox' : 'Salida'),
                      ],
                      value: _tab,
                      onChanged: (t) => setState(() => _tab = t),
                    );
                    const minWidth = 450.0;
                    if (c.maxWidth >= minWidth) return bar;
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(width: minWidth, child: bar),
                    );
                  },
                ),
              ),
              Expanded(
                child: switch (_tab) {
                  TeamTab.pendientes => _asyncList(teamAsksProvider(_k), _pendingTab),
                  TeamTab.tablero => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _boardSelector(),
                      Expanded(child: _asyncList(teamBoardProvider(_k), _boardTab)),
                    ],
                  ),
                  TeamTab.grupos => _asyncList(teamGroupsProvider(_k), _groupsTab),
                  TeamTab.miembros => _asyncList(teamRosterProvider(_k), _membersTab),
                  TeamTab.salida => _asyncList(teamOutboxProvider(_k), _outboxTab),
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  bool get _canOperate => ref.watch(hostConfigProvider(widget.hostId))?.canOperate ?? true;

  TeamStatus? get _status => ref.watch(teamStatusProvider(widget.hostId)).value?.where((s) => s.team == widget.team).firstOrNull;

  Widget _asyncList<T>(ProviderListenable<AsyncValue<T>> p, List<Widget> Function(T) build) {
    final v = ref.watch(p);
    Future<void> refresh() async {
      _invalidateAll();
      ref.invalidate(teamStatusProvider(widget.hostId));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    return v.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                teamErrorText(e),
                key: const ValueKey('team-error'),
                textAlign: TextAlign.center,
                style: AppText.body.copyWith(color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              AppButton(label: 'Reintentar', style: AppButtonStyle.outline, onPressed: refresh),
            ],
          ),
        ),
      ),
      data: (d) => RefreshIndicator(
        onRefresh: refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            if (!_canOperate) ...[
              Text('Este dispositivo solo puede ver en este host: para responder, confirmar o aprobar necesita permiso de operar.', style: AppText.caption),
              const SizedBox(height: 10),
            ],
            ...build(d),
          ],
        ),
      ),
    );
  }

  Widget _empty(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 8),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: AppText.body.copyWith(color: AppColors.muted),
    ),
  );

  // --- Pendientes ----------------------------------------------------------

  List<Widget> _pendingTab(TeamAskLists l) => [
    ..._groupRequestsLink(),
    if (l.review.isEmpty && l.owner.isEmpty) _empty('Nada pendiente: ninguna validación espera tu respuesta.'),
    if (l.review.isNotEmpty) ...[
      SectionLabel('Te piden validar · ${l.review.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      for (final a in l.review) ...[_reviewCard(a), const SizedBox(height: 12)],
    ],
    if (l.owner.isNotEmpty) ...[
      SectionLabel('Para confirmar · ${l.owner.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      for (final a in l.owner) ...[TeamOwnerAskCard(key: ValueKey('ask-owner-card-${a.ask}'), hostId: widget.hostId, ask: a, onChanged: _invalidateAll), const SizedBox(height: 12)],
    ],
    if (l.open.isNotEmpty) ...[
      SectionLabel('Esperando a otra persona · ${l.open.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      for (final a in l.open) ...[_closedRow(a), const SizedBox(height: 8)],
    ],
    if (l.closed.isNotEmpty) ...[
      Semantics(
        button: true,
        expanded: _showClosed,
        child: InkWell(
          key: const ValueKey('asks-closed-toggle'),
          onTap: () => setState(() => _showClosed = !_showClosed),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                Expanded(child: SectionLabel('Cerradas recientes · ${l.closed.length}')),
                Icon(_showClosed ? Icons.expand_less : Icons.expand_more, color: AppColors.muted),
              ],
            ),
          ),
        ),
      ),
      if (_showClosed)
        for (final a in l.closed) ...[const SizedBox(height: 8), _closedRow(a)],
    ],
  ];

  Widget _reviewCard(TeamAsk a) {
    final busy = _busy.contains('ask-${a.ask}');
    final can = _canOperate && !busy;
    return AppCard(
      key: ValueKey('ask-review-${a.ask}'),
      borderColor: AppColors.waitingBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          teamAskHeader(a, '${a.fromUser} pregunta desde ${a.fromSession}'),
          const SizedBox(height: 10),
          teamAskDetails(a),
          if (_canOperate) ...[
            const SizedBox(height: 10),
            AppTextField(key: ValueKey('ask-text-${a.ask}'), controller: _text('review-${a.ask}'), hint: 'Comentario (opcional)', maxLines: 4, enabled: !busy),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: AppButton(key: ValueKey('ask-approve-${a.ask}'), label: 'Aprobar', expand: true, onPressed: can ? () => _answer(a, ReviewDecision.approve) : null),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    key: ValueKey('ask-reject-${a.ask}'),
                    label: 'Rechazar',
                    style: AppButtonStyle.danger,
                    expand: true,
                    onPressed: can ? () => _answer(a, ReviewDecision.reject) : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            AppButton(key: ValueKey('ask-changes-${a.ask}'), label: 'Pedir cambios', style: AppButtonStyle.outline, expand: true, onPressed: can ? () => _answer(a, ReviewDecision.changes) : null),
            const SizedBox(height: 8),
            Text(busy ? 'Firmando…' : 'Tu respuesta se firma con este dispositivo. El agente de ${a.fromUser} solo la verá cuando ${a.fromUser} la confirme.', style: AppText.caption),
          ],
        ],
      ),
    );
  }

  Widget _closedRow(TeamAsk a) => AppCard(
    key: ValueKey('ask-closed-${a.ask}'),
    radius: 12,
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(a.question.split('\n').first, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppFonts.inter(size: 13.5)),
            ),
            const SizedBox(width: 8),
            TagChip(teamAskStateLabel(a.state)),
          ],
        ),
        const SizedBox(height: 4),
        teamMeta(['#${a.ask}', '${a.from} → ${a.to}', if (a.review != null) '${a.review!.reviewer}: ${reviewDecisionLabel(a.review!.decision).toLowerCase()}', relativeTime(a.createdAt)]),
      ],
    ),
  );

  /// Join requests this user decides: a link to Grupos from Pendientes.
  List<Widget> _groupRequestsLink() {
    final n = _groupRequests(ref.watch(teamGroupsProvider(_k)).value).length;
    if (n == 0) return const [];
    return [
      AppCard(
        key: const ValueKey('pending-group-requests'),
        borderColor: AppColors.waitingBorder,
        padding: EdgeInsets.zero,
        child: Semantics(
          button: true,
          child: InkWell(
            onTap: () => setState(() => _tab = TeamTab.grupos),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.group_add_outlined, size: 20, color: AppColors.waiting),
                    const SizedBox(width: 10),
                    Expanded(child: Text(n == 1 ? '1 solicitud para unirse a un grupo espera tu decisión' : '$n solicitudes para unirse a grupos esperan tu decisión', style: AppFonts.inter(size: 14))),
                    Icon(Icons.chevron_right, color: AppColors.muted),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
    ];
  }

  // --- Tablero -------------------------------------------------------------

  /// My groups (default), one of my groups, or the whole team (admins).
  Widget _boardSelector() {
    final view = ref.watch(teamBoardViewProvider(_k));
    final gs = ref.watch(teamGroupsProvider(_k)).value;
    final admin = _status?.isAdmin ?? false;
    final mine = [...?(ref.watch(teamBoardProvider(_k)).value?.groups ?? gs?.mine)];
    if (view.group.isNotEmpty && !mine.contains(view.group)) mine.add(view.group);
    if (mine.isEmpty && !admin) return const SizedBox.shrink();
    void pick(TeamBoardScope scope, String group) => ref.read(teamBoardViewProvider(_k).notifier).set((scope: scope, group: group));
    return SingleChildScrollView(
      key: const ValueKey('board-view'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(
        children: [
          FilterPill(
            key: const ValueKey('board-view-mine'),
            label: 'Mis grupos',
            selected: view.scope == TeamBoardScope.groups && view.group.isEmpty,
            onTap: () => pick(TeamBoardScope.groups, ''),
          ),
          for (final g in mine) ...[
            const SizedBox(width: 6),
            FilterPill(
              key: ValueKey('board-view-group-$g'),
              label: gs?.group(g)?.label ?? g,
              selected: view.scope == TeamBoardScope.groups && view.group == g,
              onTap: () => pick(TeamBoardScope.groups, g),
            ),
          ],
          if (admin) ...[
            const SizedBox(width: 6),
            FilterPill(key: const ValueKey('board-view-team'), label: 'Todo el equipo', selected: view.scope == TeamBoardScope.team, onTap: () => pick(TeamBoardScope.team, '')),
          ],
        ],
      ),
    );
  }

  String _boardViewText(TeamBoard b) {
    if (b.scope == TeamBoardScope.team) return 'Todas las sesiones del equipo (vista de admin).';
    if (b.group.isNotEmpty) return 'Solo las sesiones del grupo ${ref.watch(teamGroupsProvider(_k)).value?.group(b.group)?.label ?? b.group}.';
    return 'Tus sesiones, las de tus grupos y las sin grupo de los canales que lees.';
  }

  /// The owner answers for its own session when someone asked for the lease.
  bool _canRespond(TeamLease l) {
    final me = _status?.user;
    return _canOperate && me != null && l.holder?.user == me && l.requestedBy != null && l.answer != TeamLeaseAnswer.release;
  }

  bool _canForce(TeamLease l) {
    final st = _status;
    if (st == null) return false;
    if (st.isAdmin) return true;
    final res = ref.watch(teamRosterProvider(_k)).value?.resources.where((r) => r.id == l.resource).firstOrNull;
    return res?.stewards.contains(st.user) ?? false;
  }

  List<Widget> _boardTab(TeamBoard b) {
    final openAsks = [
      for (final a in b.asks)
        if (a.state == TeamAskState.pendingReviewer || a.state == TeamAskState.pendingOwner || a.state == TeamAskState.pendingOwnerPre) a,
    ];
    final resources = ref.watch(teamRosterProvider(_k)).value?.resources ?? const <TeamResource>[];
    final leased = {for (final l in b.leases) l.resource};
    return [
      Text(_boardViewText(b), key: const ValueKey('board-view-text'), style: AppText.caption),
      const SizedBox(height: 8),
      const SectionLabel('Personas', padding: EdgeInsets.fromLTRB(2, 4, 2, 8)),
      if (b.members.isEmpty) _empty('Nadie publica sesiones en el tablero todavía.'),
      for (final m in b.members) ...[_boardMember(m), const SizedBox(height: 10)],
      const SizedBox(height: 8),
      SectionLabel('Validaciones abiertas · ${openAsks.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      if (openAsks.isEmpty) Text('Ninguna.', style: AppText.caption),
      for (final a in openAsks) ...[
        AppCard(
          key: ValueKey('board-ask-${a.ask}'),
          radius: 12,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${a.from} → ${a.to}', style: AppFonts.mono(size: 12.5, color: AppColors.text)),
                    const SizedBox(height: 2),
                    Text('#${a.ask} · hace ${_age(a.age)}', style: AppText.caption),
                  ],
                ),
              ),
              TagChip(teamAskStateLabel(a.state)),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
      const SizedBox(height: 8),
      const SectionLabel('Recursos', padding: EdgeInsets.fromLTRB(2, 4, 2, 8)),
      if (b.leases.isEmpty && resources.isEmpty) Text('El equipo no declara recursos compartidos.', style: AppText.caption),
      for (final l in b.leases) ...[_leaseCard(l), const SizedBox(height: 8)],
      for (final r in resources)
        if (!leased.contains(r.id)) ...[
          AppCard(
            key: ValueKey('board-resource-${r.id}'),
            radius: 12,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(r.id, style: AppFonts.mono(size: 13, color: AppColors.text)),
                ),
                TagChip('libre', bg: AppColors.successBg, fg: AppColors.successText),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
    ];
  }

  static String _age(Duration d) => d.inMinutes < 60 ? '${d.inMinutes < 1 ? 1 : d.inMinutes} min' : (d.inHours < 48 ? '${d.inHours} h' : '${d.inDays} días');

  Widget _boardMember(TeamBoardMember m) => AppCard(
    key: ValueKey('board-member-${m.user}'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(m.label, style: AppText.cardTitle),
        Text('@${m.user}', style: AppText.caption),
        if (m.sessions.isEmpty) ...[const SizedBox(height: 6), Text('Sin sesiones en el tablero', style: AppText.caption)],
        for (final s in m.sessions) ...[const SizedBox(height: 10), _boardSession(s)],
      ],
    ),
  );

  Widget _boardSession(TeamBoardSession s) {
    final total = s.tasks.where((t) => t.status != TaskStatus.cancelled).length;
    final done = s.count(TaskStatus.done);
    final blocked = [
      for (final t in s.tasks)
        if (t.status == TaskStatus.blocked) t,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: StatusColors.of(s.status).fg),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                s.name,
                style: AppFonts.mono(size: 13, color: AppColors.text),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (s.attention) ...[Icon(Icons.priority_high, size: 16, color: AppColors.waiting), const SizedBox(width: 4)],
            Text([statusLabel(s.status), if (total > 0) '$done/$total tareas'].join(' · '), style: AppText.caption),
          ],
        ),
        if (s.group.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 16, top: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TagChip(ref.watch(teamGroupsProvider(_k)).value?.group(s.group)?.label ?? s.group, key: ValueKey('board-session-group-${s.name}')),
            ),
          ),
        for (final t in blocked)
          Padding(
            padding: const EdgeInsets.only(left: 16, top: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.block, size: 14, color: AppColors.danger),
                const SizedBox(width: 6),
                Expanded(
                  child: Text([t.title, if (t.note != null && t.note!.isNotEmpty) t.note!].join(' — '), style: AppFonts.inter(size: 12.5, color: AppColors.secondary)),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _leaseCard(TeamLease l) {
    final busy = _busy.contains('lease-${l.lease}');
    final escalation = l.escalation.isNotEmpty ? l.escalation : (ref.watch(teamLeaseEscalationsProvider(_k))[l.lease] ?? '');
    final answer = _leaseAnswer(l);
    return AppCard(
      key: ValueKey('board-lease-${l.resource}'),
      radius: 14,
      borderColor: escalation.isNotEmpty ? AppColors.dangerBorder : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (escalation.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: TagChip(_escalationText(escalation), key: ValueKey('lease-escalation-${l.lease}'), bg: AppColors.dangerBg, fg: AppColors.danger),
            ),
            const SizedBox(height: 6),
          ],
          Row(
            children: [
              Expanded(
                child: Text(l.resource, style: AppFonts.mono(size: 13.5, color: AppColors.text)),
              ),
              TagChip(l.mode.isEmpty ? 'en uso' : 'en uso · ${l.mode}', bg: AppColors.waitingBg, fg: AppColors.waiting),
            ],
          ),
          const SizedBox(height: 6),
          if (l.holder != null) Text('Lo tiene ${l.holder}', style: AppFonts.inter(size: 13.5)),
          if (l.purpose.isNotEmpty) Text('Para: ${l.purpose}', style: AppText.caption),
          teamMeta([if (l.expires != null) 'caduca ${teamUntil(l.expires)}', if (l.token > 0) 'token ${l.token}']),
          if (l.requestedBy != null) ...[
            const SizedBox(height: 4),
            Text(
              'Lo pide ${l.requestedBy}${l.requestedAt == null ? '' : ' ${relativeTime(l.requestedAt!)}'}${answer.isEmpty ? '' : ' · $answer'}',
              style: AppFonts.inter(size: 13, color: AppColors.secondary),
            ),
          ],
          if (l.queue.isNotEmpty) ...[const SizedBox(height: 4), Text('En cola: ${l.queue.join(', ')}', style: AppText.caption)],
          if (_canRespond(l)) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AppButton(
                  key: ValueKey('lease-respond-release-${l.lease}'),
                  label: 'Liberar',
                  radius: 10,
                  fontSize: 13,
                  onPressed: busy ? null : () => _respondLease(l, TeamLeaseAnswer.release),
                ),
                AppButton(
                  key: ValueKey('lease-respond-eta-${l.lease}'),
                  label: 'Dar plazo',
                  style: AppButtonStyle.outline,
                  radius: 10,
                  fontSize: 13,
                  onPressed: busy ? null : () => _respondLease(l, TeamLeaseAnswer.eta),
                ),
                AppButton(
                  key: ValueKey('lease-respond-refuse-${l.lease}'),
                  label: 'Negarse',
                  style: AppButtonStyle.outline,
                  radius: 10,
                  fontSize: 13,
                  onPressed: busy ? null : () => _respondLease(l, TeamLeaseAnswer.refuse),
                ),
              ],
            ),
          ],
          if (_canForce(l) && _canOperate) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton(
                key: ValueKey('lease-force-${l.lease}'),
                label: busy ? 'Liberando…' : 'Forzar liberación',
                style: AppButtonStyle.danger,
                radius: 10,
                fontSize: 13,
                onPressed: busy ? null : () => _forceRelease(l),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // --- Grupos --------------------------------------------------------------

  /// Open join requests this user decides (owners, or admins), not its own.
  List<(TeamGroup, TeamGroupRequest)> _groupRequests(TeamGroups? gs) {
    if (gs == null) return const [];
    final admin = _status?.isAdmin ?? false;
    return [
      for (final g in gs.groups)
        if (gs.canApprove(g, isAdmin: admin))
          for (final r in g.pending)
            if (r.user != gs.user) (g, r),
    ];
  }

  List<Widget> _groupsTab(TeamGroups gs) {
    final requests = _groupRequests(gs);
    bool involved(TeamGroup g) => g.members.contains(gs.user) || gs.requested.contains(g.name) || g.pending.any((r) => r.user == gs.user);
    final mine = [for (final g in gs.groups) if (involved(g)) g];
    final others = [for (final g in gs.groups) if (!involved(g)) g];
    final creating = _busy.contains('group-create');
    return [
      Text('Tus grupos deciden qué sesiones ves en el tablero y a qué canales de grupo puede unirse una sesión. Cada cambio se firma con este dispositivo.', style: AppText.caption),
      const SizedBox(height: 10),
      if (gs.canCreate && _canOperate) ...[
        AppButton(
          key: const ValueKey('group-create'),
          label: creating ? 'Firmando…' : 'Crear grupo',
          icon: Icons.add,
          style: AppButtonStyle.soft,
          expand: true,
          onPressed: creating ? null : () => _createGroup(gs),
        ),
        const SizedBox(height: 6),
      ] else if (!gs.canCreate && gs.adminsOnlyCreate) ...[
        Text('En este equipo solo los admins crean grupos.', style: AppText.caption),
        const SizedBox(height: 6),
      ],
      if (requests.isNotEmpty) ...[
        const SizedBox(height: 8),
        SectionLabel('Solicitudes por decidir · ${requests.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
        for (final (g, r) in requests) ...[_requestCard(g, r), const SizedBox(height: 10)],
      ],
      const SizedBox(height: 8),
      SectionLabel('Tus grupos · ${mine.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      if (mine.isEmpty) _empty('Aún no estás en ningún grupo.'),
      for (final g in mine) ...[_groupCard(gs, g), const SizedBox(height: 10)],
      if (others.isNotEmpty) ...[
        const SizedBox(height: 8),
        SectionLabel('Otros grupos · ${others.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
        for (final g in others) ...[_groupCard(gs, g), const SizedBox(height: 10)],
      ],
      Text('Roster v${gs.rosterVersion}', style: AppText.caption),
    ];
  }

  Widget _requestCard(TeamGroup g, TeamGroupRequest r) {
    final busy = _busy.contains('request-${g.name}-${r.user}');
    final can = _canOperate && !busy;
    return AppCard(
      key: ValueKey('group-request-${g.name}-${r.user}'),
      borderColor: AppColors.waitingBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('@${r.user} quiere entrar en ${g.label}', style: AppText.cardTitle),
          teamMeta([g.name, relativeTime(DateTime.tryParse(r.at))]),
          if (_canOperate) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: AppButton(key: ValueKey('group-approve-${g.name}-${r.user}'), label: 'Aprobar', expand: true, onPressed: can ? () => _decideGroup(g, r, true) : null),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    key: ValueKey('group-deny-${g.name}-${r.user}'),
                    label: 'Rechazar',
                    style: AppButtonStyle.danger,
                    expand: true,
                    onPressed: can ? () => _decideGroup(g, r, false) : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(busy ? 'Firmando…' : 'Tu decisión se firma con este dispositivo.', style: AppText.caption),
          ],
        ],
      ),
    );
  }

  Widget _groupCard(TeamGroups gs, TeamGroup g) {
    final me = gs.user;
    final member = g.members.contains(me);
    final owner = g.owners.contains(me);
    final requested = !member && (gs.requested.contains(g.name) || g.pending.any((r) => r.user == me));
    // The roster pins the people it lists for a group: the app cannot sign
    // them out (an admin edits the roster). Others who joined can leave.
    final pinned = member && g.pinned.contains(me);
    final busy = _busy.contains('group-${g.name}');
    final others = g.pending.where((r) => r.user != me).length;
    Widget action(String label, VoidCallback f, {AppButtonStyle style = AppButtonStyle.accent, required String key}) => Align(
      alignment: Alignment.centerLeft,
      child: AppButton(key: ValueKey(key), label: busy ? 'Firmando…' : label, style: style, radius: 10, fontSize: 13, onPressed: busy ? null : f),
    );
    return AppCard(
      key: ValueKey('group-${g.name}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (g.fromRoster) ...[Icon(Icons.push_pin_outlined, size: 16, color: AppColors.muted, semanticLabel: 'del roster'), const SizedBox(width: 6)],
              Expanded(child: Text(g.label, style: AppText.cardTitle)),
            ],
          ),
          teamMeta([g.name, g.members.length == 1 ? '1 miembro' : '${g.members.length} miembros', if (g.owners.isNotEmpty) 'propietarios: ${g.owners.join(', ')}']),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              TagChip(teamGroupJoinLabel(g.join)),
              if (g.fromRoster) TagChip('del roster', key: ValueKey('group-pinned-${g.name}')),
              if (owner)
                TagChip('tú: propietario', bg: AppColors.accentBg, fg: AppColors.accentLight)
              else if (member)
                TagChip('tú: miembro', bg: AppColors.successBg, fg: AppColors.successText),
              if (requested) TagChip('tú: solicitado', bg: AppColors.waitingBg, fg: AppColors.waiting),
              if (others > 0) TagChip(others == 1 ? '1 solicitud' : '$others solicitudes'),
            ],
          ),
          if (g.channels.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(g.channels.map((c) => '#$c').join('  '), style: AppFonts.mono(size: 12.5, color: AppColors.secondary)),
          ],
          if (_canOperate) ...[
            const SizedBox(height: 10),
            if (pinned)
              Text('El roster te fija en este grupo: solo un admin puede sacarte.', style: AppText.caption)
            else if (member)
              action('Salir', () => _leaveGroup(g, withdraw: false), style: AppButtonStyle.outline, key: 'group-leave-${g.name}')
            else if (requested)
              action('Retirar solicitud', () => _leaveGroup(g, withdraw: true), style: AppButtonStyle.outline, key: 'group-withdraw-${g.name}')
            else
              switch (g.join) {
                TeamGroupJoinMode.open => action('Unirme', () => _joinGroup(g), key: 'group-join-${g.name}'),
                TeamGroupJoinMode.approval => action('Solicitar unirme', () => _joinGroup(g), key: 'group-join-${g.name}'),
                TeamGroupJoinMode.closed => Text('Grupo cerrado: solo un admin puede añadirte en el roster.', style: AppText.caption),
              },
          ],
        ],
      ),
    );
  }

  // --- Miembros ------------------------------------------------------------

  List<Widget> _membersTab(TeamRoster r) {
    final key = ref.watch(teamDeviceKeyProvider).value;
    final st = _status;
    final admin = st?.isAdmin ?? false;
    final listed = key != null && r.members.any((m) => m.devices.any((d) => d.kid == key.kid));
    return [
      const SectionLabel('Este dispositivo', padding: EdgeInsets.fromLTRB(2, 4, 2, 8)),
      AppCard(
        key: const ValueKey('team-this-device'),
        child: key == null
            ? Text('Leyendo la clave…', style: AppText.caption)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(key.kid, style: AppFonts.mono(size: 13, color: AppColors.text)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: [TagChip(key.hw ? 'clave hardware' : 'clave software'), TagChip(key.level)]),
                  const SizedBox(height: 8),
                  Text(listed ? 'En el roster v${r.version}: tus firmas valen en este equipo.' : 'No está en el roster: regístralo para poder firmar validaciones.', style: AppText.caption),
                  if (!listed && _canOperate) ...[
                    const SizedBox(height: 10),
                    AppButton(
                      key: const ValueKey('team-register'),
                      label: _busy.contains('register') ? 'Registrando…' : 'Registrar este dispositivo',
                      style: AppButtonStyle.soft,
                      expand: true,
                      onPressed: _busy.contains('register') ? null : _register,
                    ),
                  ],
                ],
              ),
      ),
      if (admin) ..._pendingSection(r),
      const SizedBox(height: 14),
      SectionLabel('Miembros · ${r.members.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      for (final m in r.members) ...[_memberCard(m, key?.kid, r, canEdit: admin && _canOperate), const SizedBox(height: 10)],
      Text('Roster v${r.version}${r.approvalsRequireHw ? ' · las validaciones exigen clave hardware' : ''}', style: AppText.caption),
      ..._agentsSection(),
      ..._projectsSection(),
    ];
  }

  /// "Agentes del equipo": every agent joined to the team this user may see
  /// (op team_agents; hidden with an older daemon).
  List<Widget> _agentsSection() {
    final agents = ref.watch(teamAgentsProvider(_k)).value;
    if (agents == null) return const [];
    return [
      const SizedBox(height: 18),
      SectionLabel('Agentes del equipo · ${agents.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      if (agents.isEmpty) Text('Ningún agente unido al equipo.', style: AppText.caption),
      for (final a in agents) ...[
        AppCard(
          key: ValueKey('team-agent-${a.user}-${a.session}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text(a.session, style: AppFonts.mono(size: 13.5, weight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  Text(statusLabel(a.status), style: AppFonts.inter(size: 12, color: StatusColors.of(a.status).fg)),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                [a.display.isEmpty ? '@${a.user}' : '${a.display} (@${a.user})', if (a.group.isNotEmpty) 'grupo ${a.group}', ...a.channels.map((c) => '#$c')].join(' · '),
                style: AppText.caption,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    ];
  }

  /// "Proyectos recordados": the project directories whose new agents are
  /// asked to join this team (or join on their own with Recordar).
  List<Widget> _projectsSection() {
    final projects = ref.watch(teamProjectsProvider(_k)).value;
    if (projects == null) return const [];
    return [
      const SizedBox(height: 18),
      SectionLabel('Proyectos recordados · ${projects.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
      Text('Un agente nuevo en uno de estos directorios pregunta si se une al equipo; con «Recordar» se une sin preguntar.', style: AppText.caption),
      const SizedBox(height: 8),
      if (projects.isEmpty) Text('Ningún proyecto recordado todavía.', style: AppText.caption),
      for (final p in projects) ...[_projectCard(p), const SizedBox(height: 8)],
    ];
  }

  Widget _projectCard(TeamProject p) {
    final busy = _busy.contains('project:${p.dir}');
    return AppCard(
      key: ValueKey('team-project-${p.dir}'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(p.dir, style: AppFonts.mono(size: 13, color: AppColors.text), maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text(
                  [if (p.group.isNotEmpty) 'grupo ${p.group}', ...p.channels.map((c) => '#$c'), if (p.lastSession.isNotEmpty) 'último: ${p.lastSession}'].join(' · '),
                  style: AppText.caption,
                ),
              ],
            ),
          ),
          if (_canOperate) ...[
            SwitchRow(
              key: ValueKey('team-project-remember-${p.dir}'),
              title: 'Recordar',
              subtitle: 'Los agentes nuevos se unen sin preguntar',
              value: p.remember,
              onChanged: (v) {
                if (busy) return;
                _act('project:${p.dir}', () => _repo.setProjectRemember(widget.hostId, p.dir, remember: v));
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: AppButton(
                key: ValueKey('team-project-forget-${p.dir}'),
                label: 'Olvidar',
                style: AppButtonStyle.outline,
                expand: true,
                onPressed: busy ? null : () => _forgetProject(p),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _forgetProject(TeamProject p) async {
    final ok = await _confirmDialog(
      title: '¿Olvidar ${p.dir}?',
      body: 'Los agentes nuevos en este directorio ya no preguntarán si se unen a ${widget.team}. Los que ya están unidos siguen igual.',
      action: 'Olvidar',
      danger: true,
    );
    if (!ok) return;
    await _act('project:${p.dir}', () => _repo.forgetProject(widget.hostId, p.dir), ok: 'Proyecto olvidado');
  }

  /// Admin devices of admin members: the keys that can sign the next roster.
  static int _rosterSigners(TeamRoster r) => r.members.where((m) => m.role == TeamRole.admin).expand((m) => m.devices).where((d) => d.admin).length;

  Widget _memberCard(TeamMember m, String? thisKid, TeamRoster r, {bool canEdit = false}) => AppCard(
    key: ValueKey('team-member-${m.user}'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.label, style: AppText.cardTitle),
                  Text(['@${m.user}', if (m.hosts.isNotEmpty) m.hosts.join(', ')].join(' · '), style: AppText.caption),
                ],
              ),
            ),
            TagChip(teamRoleLabel(m.role), bg: m.role == TeamRole.admin ? AppColors.accentBg : null, fg: m.role == TeamRole.admin ? AppColors.accentLight : null),
          ],
        ),
        if (m.areas.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [for (final a in m.areas) TagChip('área $a')]),
        ],
        for (final d in m.devices) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.smartphone, size: 16, color: AppColors.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(d.name.isEmpty ? d.kid : d.name, style: AppFonts.inter(size: 13.5), overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 22),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                TagChip(d.hw ? 'hardware' : 'software'),
                TagChip(d.level),
                if (d.admin) const TagChip('firma roster'),
                if (d.isThisDevice || d.kid == thisKid) TagChip('este dispositivo', bg: AppColors.accentBg, fg: AppColors.accentLight),
              ],
            ),
          ),
          // Only admin members' devices sign rosters; the last signer stays.
          if (canEdit && m.role == TeamRole.admin && (!d.admin || _rosterSigners(r) > 1)) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 22),
              child: AppButton(
                key: ValueKey('device-admin-${d.kid}'),
                label: _busy.contains('device-admin-${d.kid}') ? 'Firmando…' : (d.admin ? 'Quitar admin' : 'Hacer administrador'),
                style: d.admin ? AppButtonStyle.outline : AppButtonStyle.soft,
                expand: true,
                onPressed: _busy.contains('device-admin-${d.kid}') ? null : () => _setDeviceAdmin(m, d, r.version, admin: !d.admin),
              ),
            ),
          ],
        ],
      ],
    ),
  );

  List<Widget> _pendingSection(TeamRoster r) {
    final version = r.version;
    final p = ref.watch(teamPendingProvider(_k));
    final pending = p.value;
    if (pending == null || pending.isEmpty) return const [];
    return [
      const SizedBox(height: 14),
      SectionLabel('Pendientes de aprobar · ${pending.members.length + pending.devices.length}', padding: const EdgeInsets.fromLTRB(2, 4, 2, 4)),
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
        child: Text('Aprobar firma con este dispositivo la versión ${version + 1} del roster y la propone al equipo.', style: AppText.caption),
      ),
      for (final m in pending.members) ...[_pendingMember(m, version), const SizedBox(height: 10)],
      for (final d in pending.devices) ...[_pendingDevice(d, version, adminMember: r.member(d.user)?.role == TeamRole.admin), const SizedBox(height: 10)],
    ];
  }

  Widget _pendingMember(PendingTeamMember m, int version) {
    final busy = _busy.contains('admit-${m.user}');
    final role = _roles[m.user] ?? m.requestedRole ?? TeamRole.member;
    return AppCard(
      key: ValueKey('pending-member-${m.user}'),
      borderColor: AppColors.waitingBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${m.display.isEmpty ? m.user : m.display} quiere entrar', style: AppText.cardTitle),
          teamMeta(['@${m.user}', if (m.hostLabel.isNotEmpty) 'host ${m.hostLabel}', relativeTime(m.requestedAt)]),
          if (_canOperate) ...[
            const SizedBox(height: 10),
            Text('Rol', style: AppFonts.inter(size: 13, color: AppColors.secondary)),
            const SizedBox(height: 6),
            SegmentedControl<TeamRole>(
              key: ValueKey('pending-role-${m.user}'),
              radio: true,
              options: const [(TeamRole.member, 'Miembro'), (TeamRole.observer, 'Observador'), (TeamRole.guest, 'Invitado'), (TeamRole.admin, 'Admin')],
              value: role,
              onChanged: (r) => setState(() => _roles[m.user] = r),
            ),
            const SizedBox(height: 10),
            AppTextField(key: ValueKey('pending-areas-${m.user}'), controller: _text('areas-${m.user}'), hint: 'Áreas que valida (db, api/*)', mono: true),
            const SizedBox(height: 10),
            AppButton(key: ValueKey('pending-admit-${m.user}'), label: busy ? 'Firmando…' : 'Aprobar', expand: true, onPressed: busy ? null : () => _admitMember(m, version)),
          ],
        ],
      ),
    );
  }

  Widget _pendingDevice(PendingTeamDevice d, int version, {bool adminMember = false}) {
    final busy = _busy.contains('admit-${d.kid}');
    final admin = adminMember && (_deviceAdmin[d.kid] ?? true);
    return AppCard(
      key: ValueKey('pending-device-${d.kid}'),
      borderColor: AppColors.waitingBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Dispositivo nuevo de @${d.user}', style: AppText.cardTitle),
          teamMeta([if (d.name.isNotEmpty) d.name, relativeTime(d.requestedAt)]),
          const SizedBox(height: 6),
          Text(d.kid, style: AppFonts.mono(size: 12, color: AppColors.secondary)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [TagChip(d.hw ? 'hardware' : 'software'), TagChip(d.level)]),
          if (_canOperate) ...[
            if (adminMember) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Dispositivo administrador', style: AppFonts.inter(size: 13.5, color: AppColors.text)),
                        Text('Podrá firmar el roster: aprobar personas y dispositivos', style: AppText.caption),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  AppSwitch(
                    key: ValueKey('pending-admin-${d.kid}'),
                    value: admin,
                    label: 'Dispositivo administrador',
                    onChanged: busy ? null : (v) => setState(() => _deviceAdmin[d.kid] = v),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            AppButton(key: ValueKey('pending-admit-${d.kid}'), label: busy ? 'Firmando…' : 'Aprobar', expand: true, onPressed: busy ? null : () => _admitDevice(d, version, admin: admin)),
          ],
        ],
      ),
    );
  }

  // --- Salida --------------------------------------------------------------

  List<Widget> _outboxTab(List<TeamOutboxItem> items) => [
    Text('Mensajes de agentes con salida en revisión: no salen del host hasta que los envíes.', style: AppText.caption),
    const SizedBox(height: 10),
    if (items.isEmpty) _empty('Nada retenido en la salida.'),
    for (final it in items) ...[_outboxCard(it), const SizedBox(height: 10)],
  ];

  Widget _outboxCard(TeamOutboxItem it) {
    final busy = _busy.contains('outbox-${it.id}');
    final can = _canOperate && !busy;
    return AppCard(
      key: ValueKey('outbox-${it.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(it.session, style: AppFonts.mono(size: 13, color: AppColors.text)),
          teamMeta(['para ${it.to}', relativeTime(it.createdAt)]),
          if (it.subject.isNotEmpty) ...[const SizedBox(height: 8), Text(it.subject, style: AppText.cardTitle)],
          const SizedBox(height: 8),
          teamQuote('Mensaje', it.body),
          if (_canOperate) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: AppButton(key: ValueKey('outbox-send-${it.id}'), label: busy ? 'Enviando…' : 'Enviar', expand: true, onPressed: can ? () => _reviewOutbox(it, true) : null),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(key: ValueKey('outbox-drop-${it.id}'), label: 'Descartar', style: AppButtonStyle.danger, expand: true, onPressed: can ? () => _reviewOutbox(it, false) : null),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A dialog with one text field; pops with the trimmed text. Owns its
/// controller (disposed with the route, after the closing animation).
class TeamTextPromptDialog extends StatefulWidget {
  const TeamTextPromptDialog({
    super.key,
    required this.title,
    required this.body,
    required this.hint,
    required this.fieldKey,
    required this.actionKey,
    required this.action,
    this.initial = '',
    this.mono = false,
    this.error,
    this.valid,
  });
  final String title;
  final String body;
  final String hint;
  final Key fieldKey;
  final Key actionKey;
  final String action;
  final String initial;
  final bool mono;
  final String? Function(String)? error;
  final bool Function(String)? valid;

  @override
  State<TeamTextPromptDialog> createState() => _TeamTextPromptDialogState();
}

class _TeamTextPromptDialogState extends State<TeamTextPromptDialog> {
  late final _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _c.text.trim();
    final error = widget.error?.call(v);
    final ok = widget.valid?.call(v) ?? true;
    return AlertDialog(
      title: Text(widget.title, style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.body, style: AppText.body),
          const SizedBox(height: 10),
          AppTextField(key: widget.fieldKey, controller: _c, hint: widget.hint, mono: widget.mono, onChanged: (_) => setState(() {})),
          if (error != null) ...[const SizedBox(height: 6), Text(error, style: AppText.caption.copyWith(color: AppColors.danger))],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        TextButton(key: widget.actionKey, onPressed: ok ? () => Navigator.pop(context, v) : null, child: Text(widget.action)),
      ],
    );
  }
}

typedef _NewGroup = ({String name, String display, TeamGroupJoinMode join});

/// "Crear grupo": name (§18.2 syntax, not taken), optional display name and
/// join mode. Pops with the new group; the screen signs it.
class _CreateGroupDialog extends StatefulWidget {
  const _CreateGroupDialog({required this.taken});
  final Set<String> taken;

  @override
  State<_CreateGroupDialog> createState() => _CreateGroupDialogState();
}

class _CreateGroupDialogState extends State<_CreateGroupDialog> {
  final _name = TextEditingController();
  final _display = TextEditingController();
  TeamGroupJoinMode _join = TeamGroupJoinMode.open;

  @override
  void dispose() {
    _name.dispose();
    _display.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _name.text.trim();
    final display = _display.text.trim();
    final String? error;
    if (name.isNotEmpty && !teamGroupNameRe.hasMatch(name)) {
      error = 'Solo minúsculas, números, «.», «_» y «-» (hasta 64)';
    } else if (widget.taken.contains(name)) {
      error = 'Ya hay un grupo o canal con ese nombre';
    } else if (utf8.encode(display).length > 128) {
      error = 'El nombre visible es demasiado largo';
    } else {
      error = null;
    }
    final ok = name.isNotEmpty && error == null;
    return AlertDialog(
      title: Text('Crear grupo', style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(key: const ValueKey('group-create-name'), controller: _name, hint: 'nombre (backend, ops-db)', mono: true, onChanged: (_) => setState(() {})),
            if (error != null) ...[const SizedBox(height: 6), Text(error, key: const ValueKey('group-create-error'), style: AppText.caption.copyWith(color: AppColors.danger))],
            const SizedBox(height: 10),
            AppTextField(key: const ValueKey('group-create-display'), controller: _display, hint: 'Nombre visible (opcional)', onChanged: (_) => setState(() {})),
            const SizedBox(height: 12),
            Text('Quién entra', style: AppFonts.inter(size: 13, color: AppColors.secondary)),
            const SizedBox(height: 6),
            SegmentedControl<TeamGroupJoinMode>(
              key: const ValueKey('group-create-join'),
              radio: true,
              options: const [(TeamGroupJoinMode.open, 'Abierto'), (TeamGroupJoinMode.approval, 'Aprobación'), (TeamGroupJoinMode.closed, 'Cerrado')],
              value: _join,
              onChanged: (v) => setState(() => _join = v),
            ),
            const SizedBox(height: 6),
            Text(switch (_join) {
              TeamGroupJoinMode.open => 'Cualquier miembro del equipo se une directamente.',
              TeamGroupJoinMode.approval => 'Cada solicitud la aprueba un propietario (o un admin).',
              TeamGroupJoinMode.closed => 'Nadie se une desde la app: solo un admin en el roster.',
            }, style: AppText.caption),
            const SizedBox(height: 10),
            Text('Se firma con este dispositivo; quedas como propietario y el grupo tiene su canal #${name.isEmpty ? 'nombre' : name}.', style: AppText.caption),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        TextButton(
          key: const ValueKey('group-create-confirm'),
          onPressed: ok ? () => Navigator.pop<_NewGroup>(context, (name: name, display: display, join: _join)) : null,
          child: const Text('Firmar y crear'),
        ),
      ],
    );
  }
}
