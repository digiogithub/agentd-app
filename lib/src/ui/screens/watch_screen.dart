// Ajustes > Suscripciones: the watch service of one host. The proposals that
// wait for the user first, then the subscriptions of the agents, then the
// sources. A source opens with its review text, where a proposal is approved
// (behind the biometric prompt) or rejected. Sources are not created here:
// the daemon takes them only on the host.

import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../format.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/panel_widgets.dart';

const _startCommand = 'systemctl --user enable --now agentd-watch';

/// The counters are not announced by events: read again while on screen.
const _refreshEvery = Duration(seconds: 10);

/// One line about a host for its row in Ajustes.
String watchSummary(HostWatch w) {
  if (w.service == WatchService.stopped) return 'servicio parado';
  if (w.proposals.isNotEmpty) return plural(w.proposals.length, 'fuente por revisar', 'fuentes por revisar');
  return plural(w.subs.length, 'suscripción', 'suscripciones');
}

/// User-facing (Spanish) text for a failure.
String watchErrorText(Object e) => switch (e is WatchException ? e.failure : WatchFailure.unavailable) {
  WatchFailure.forbidden => 'Este dispositivo no puede hacer eso en el host',
  WatchFailure.notFound => 'Ya no existe en el host',
  WatchFailure.conflict => 'Ha cambiado en el host: revísalo de nuevo',
  WatchFailure.invalid => 'El host no acepta ese filtro',
  WatchFailure.busy => 'Ese agente ya tiene demasiadas suscripciones',
  WatchFailure.stopped => 'El servicio agentd-watch no está en marcha',
  WatchFailure.unavailable => 'No se pudo completar: el host no responde',
};

/// The type of a source in words.
String watchTypeLabel(String type) => switch (type) {
  'exec' => 'comando',
  'http' => 'HTTP',
  'prometheus' => 'Prometheus',
  'webhook' => 'webhook',
  'lua' => 'script Lua',
  'ext' => 'extensión',
  'agentd' => 'sesiones de agentd',
  _ => type,
};

/// The service's reasons (English) in Spanish; an unknown one as it is.
String watchReason(String r) {
  final unread = RegExp(r'^(\d+) events unread since (.+)$').firstMatch(r);
  if (unread != null) return '${unread[1]} avisos sin leer desde ${unread[2]}';
  return switch (r) {
    'waiting for the user to approve the source' => 'la fuente espera tu aprobación',
    'the user rejected the source' => 'rechazaste la fuente',
    'source down' => 'la fuente falla',
    _ when r.startsWith('by ') => 'por ${r.substring(3)}',
    _ => r,
  };
}

/// Opens the review of the proposal [question] asks about, instead of a plain
/// answer: the question's text may be cut, and approving asks for the
/// biometric prompt. False when the question is about something else (or the
/// daemon does not say): answer it as any other.
Future<bool> openWatchProposal(BuildContext context, WidgetRef ref, String hostId, AgentQuestion question) async {
  if (!listEquals(question.options, const ['Aprobar', 'Rechazar'])) return false;
  final WatchSource? source;
  try {
    source = (await ref.read(watchRepositoryProvider).load(hostId)).proposals.where((s) => s.questionId == question.id).firstOrNull;
  } on WatchException {
    return false;
  }
  if (source == null || !context.mounted) return false;
  final name = source.name;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => WatchSourceScreen(hostId: hostId, name: name)));
  return true;
}

Future<bool> _confirm(BuildContext context, {required String title, required String text, required String action, bool danger = true}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
        content: Text(text, style: AppText.body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Volver')),
          TextButton(
            key: const ValueKey('watch-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action, style: danger ? TextStyle(color: AppColors.danger) : null),
          ),
        ],
      ),
    ) ??
    false;

class WatchScreen extends ConsumerStatefulWidget {
  const WatchScreen({super.key, required this.hostId});
  final String hostId;

  @override
  ConsumerState<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends ConsumerState<WatchScreen> {
  final Set<String> _busy = {};
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(_refreshEvery, (_) {
      final life = WidgetsBinding.instance.lifecycleState;
      if (life != null && life != AppLifecycleState.resumed) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
      ref.read(watchProvider(widget.hostId).notifier).refresh();
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  Future<void> _refresh() => ref.read(watchProvider(widget.hostId).notifier).refresh();

  /// Runs [op] with the buttons of [key] disabled, and reads the host again.
  Future<void> _do(String key, String done, Future<void> Function(WatchRepository r) op) async {
    setState(() => _busy.add(key));
    var text = done;
    try {
      await op(ref.read(watchRepositoryProvider));
    } catch (e) {
      text = watchErrorText(e);
    }
    if (!mounted) return;
    setState(() => _busy.remove(key));
    showToast(context, text);
    await _refresh();
  }

  void _open(WatchSource s) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => WatchSourceScreen(hostId: widget.hostId, name: s.name)));

  Future<void> _cancel(WatchSubscription s) async {
    final ok = await _confirm(context, title: '¿Cancelar la suscripción?', text: '${s.session} dejará de recibir avisos de ${s.source}.', action: 'Cancelar suscripción');
    if (ok && mounted) await _do('sub-${s.id}', 'Suscripción cancelada', (r) => r.cancel(widget.hostId, s.id));
  }

  Future<void> _remove(WatchSource s) async {
    final subs = s.subs == 0 ? '' : ' También se ${s.subs == 1 ? 'cancela su suscripción' : 'cancelan sus ${s.subs} suscripciones'}.';
    final ok = await _confirm(context, title: '¿Quitar ${s.name}?', text: 'El host dejará de vigilar esta fuente.$subs Para usarla otra vez habrá que proponerla y aprobarla de nuevo.', action: 'Quitar');
    if (ok && mounted) await _do('source-${s.name}', '${s.name} quitada', (r) => r.removeSource(widget.hostId, s.name));
  }

  Future<void> _subscribe(WatchSource s) async {
    final done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => WatchSubscribeSheet(hostId: widget.hostId, source: s),
    );
    if (!(done ?? false) || !mounted) return;
    showToast(context, 'Agente suscrito a ${s.name}');
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final hostName = ref.watch(hostConfigProvider(widget.hostId))?.name ?? widget.hostId;
    final watch = ref.watch(watchProvider(widget.hostId));
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RouteHeader(title: 'Suscripciones', subtitle: hostName),
            Expanded(
              child: watch.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => _Problem(text: watchErrorText(e), onRetry: () => ref.invalidate(watchProvider(widget.hostId))),
                data: (w) => switch (w.service) {
                  WatchService.unsupported => const _Problem(text: 'El agentd de este host no ofrece suscripciones a este dispositivo.'),
                  WatchService.stopped => _stopped(),
                  WatchService.running => RefreshIndicator(onRefresh: _refresh, child: _list(w)),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stopped() => ListView(
    key: const ValueKey('watch-stopped'),
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
    children: [
      Text('El servicio agentd-watch no está en marcha en este host. Es el que vigila las fuentes (comandos, webs, correo) y avisa a los agentes suscritos.', style: AppText.body),
      const SizedBox(height: 12),
      Text('Para arrancarlo, en el host:', style: AppText.caption),
      const SizedBox(height: 6),
      AppCard(
        radius: 12,
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        child: Row(
          children: [
            Expanded(child: SelectableText(_startCommand, style: AppFonts.mono(size: 12.5, color: AppColors.text))),
            RoundIconButton(
              icon: Icons.copy,
              label: 'Copiar comando',
              onPressed: () async {
                await Clipboard.setData(const ClipboardData(text: _startCommand));
                if (mounted) showToast(context, 'Comando copiado');
              },
            ),
          ],
        ),
      ),
    ],
  );

  Widget _list(HostWatch w) {
    final proposals = w.proposals;
    // A first proposal is only in its own section until it is decided.
    final sources = [for (final s in w.sources) if (s.state != WatchSourceState.pending) s];
    Widget empty(String t) => Text(t, style: AppText.body.copyWith(color: AppColors.muted));
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
      children: [
        if (proposals.isNotEmpty) ...[
          const SectionLabel('Por revisar'),
          const SizedBox(height: 8),
          for (final s in proposals) ...[_proposalCard(s), const SizedBox(height: 10)],
          const SizedBox(height: 10),
        ],
        const SectionLabel('Agentes suscritos'),
        const SizedBox(height: 8),
        if (w.subs.isEmpty) empty('Ningún agente suscrito.'),
        for (final s in w.subs) ...[_subCard(s), const SizedBox(height: 10)],
        const SizedBox(height: 10),
        const SectionLabel('Fuentes'),
        const SizedBox(height: 8),
        if (sources.isEmpty) empty('Ninguna fuente.'),
        for (final s in sources) ...[_sourceCard(s), const SizedBox(height: 10)],
        Text('Las fuentes nuevas las propone un agente o se crean en el host con agentd watch.', style: AppText.caption),
      ],
    );
  }

  Widget _button(String key, String label, String semantic, String busyKey, VoidCallback onTap, {AppButtonStyle style = AppButtonStyle.outline}) => AppButton(
    key: ValueKey(key),
    label: label,
    semanticLabel: semantic,
    style: style,
    radius: 10,
    fontSize: 13,
    onPressed: _busy.contains(busyKey) ? null : onTap,
  );

  Widget _proposalCard(WatchSource s) => AppCard(
    key: ValueKey('watch-proposal-${s.name}'),
    radius: 14,
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(s.name, style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: AppColors.text)),
        const SizedBox(height: 4),
        Text(
          [
            if (s.proposedBy.isNotEmpty) '${s.proposedBy} ${s.updatePending ? 'propone un cambio' : 'propone esta fuente'}' else 'Fuente propuesta',
            watchTypeLabel(s.type),
          ].join(' · '),
          style: AppText.caption,
        ),
        const SizedBox(height: 10),
        AppButton(key: ValueKey('watch-review-${s.name}'), label: 'Revisar', semanticLabel: 'Revisar ${s.name}', style: AppButtonStyle.waiting, expand: true, onPressed: () => _open(s)),
      ],
    ),
  );

  Widget _subCard(WatchSubscription s) {
    final key = 'sub-${s.id}';
    final filter = [
      if (s.match.isNotEmpty) s.match,
      if (s.exclude.isNotEmpty) 'excepto ${s.exclude}',
      for (final e in s.where.entries) '${e.key}=${e.value}',
    ].join(' · ');
    return AppCard(
      key: ValueKey('watch-sub-${s.id}'),
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(s.session, style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: AppColors.text), overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 8),
              TagChip(s.paused ? 'en pausa' : 'activa'),
            ],
          ),
          const SizedBox(height: 4),
          Text([s.source, if (s.once) 'un solo aviso', if (s.expiresAt != null) 'caduca ${shortDate(s.expiresAt!)}'].join(' · '), style: AppText.caption),
          if (filter.isNotEmpty) ...[const SizedBox(height: 4), Text(filter, style: AppFonts.mono(size: 12, color: AppColors.secondary))],
          if (s.reason.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('${s.paused ? 'En pausa' : 'Sin avisos'}: ${watchReason(s.reason)}', style: AppText.caption.copyWith(color: AppColors.waiting)),
          ],
          if (s.unread > 0) ...[
            const SizedBox(height: 4),
            Text(
              '${plural(s.unread, 'aviso sin leer', 'avisos sin leer')}${s.oldestUnread == null ? '' : ', el más antiguo ${relativeTime(s.oldestUnread)}'}',
              style: AppText.caption,
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (s.paused)
                _button('watch-resume-${s.id}', 'Reanudar', 'Reanudar ${s.session}', key, () => _do(key, 'Suscripción reanudada', (r) => r.resume(widget.hostId, s.id)))
              else
                _button('watch-pause-${s.id}', 'Pausar', 'Pausar ${s.session}', key, () => _do(key, 'Suscripción en pausa', (r) => r.pause(widget.hostId, s.id))),
              _button('watch-renew-${s.id}', 'Renovar', 'Renovar ${s.session}', key, () => _do(key, 'Suscripción renovada', (r) => r.renew(widget.hostId, s.id))),
              _button('watch-cancel-${s.id}', 'Cancelar', 'Cancelar la suscripción de ${s.session}', key, () => _cancel(s), style: AppButtonStyle.danger),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceCard(WatchSource s) {
    final rejected = s.state == WatchSourceState.rejected;
    final (label, color) = rejected
        ? ('rechazada', AppColors.faint)
        : s.down
        ? ('falla', AppColors.danger)
        : s.running
        ? ('en marcha', AppColors.success)
        : ('parada', AppColors.faint);
    final key = 'source-${s.name}';
    return AppCard(
      key: ValueKey('watch-source-${s.name}'),
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ExcludeSemantics(child: Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: color))),
              const SizedBox(width: 8),
              Expanded(child: Text(s.name, style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: AppColors.text), overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 8),
              TagChip(label),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            [watchTypeLabel(s.type), plural(s.subs, 'suscripción', 'suscripciones'), if (s.lastRun != null) 'leída ${relativeTime(s.lastRun)}'].join(' · '),
            style: AppText.caption,
          ),
          if (s.lastError.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(s.lastError, maxLines: 4, overflow: TextOverflow.ellipsis, style: AppFonts.mono(size: 12, color: AppColors.danger)),
          ],
          ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!rejected) _button('watch-subscribe-${s.name}', 'Suscribir agente', 'Suscribir un agente a ${s.name}', key, () => _subscribe(s), style: AppButtonStyle.soft),
                if (!s.builtin) ...[
                  if (!rejected) _button('watch-show-${s.name}', 'Ver', 'Ver qué hace ${s.name}', key, () => _open(s)),
                  _button('watch-remove-${s.name}', 'Quitar', 'Quitar ${s.name}', key, () => _remove(s), style: AppButtonStyle.danger),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.text, this.onRetry});
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, key: const ValueKey('watch-problem'), textAlign: TextAlign.center, style: AppText.body.copyWith(color: AppColors.muted)),
          if (onRetry != null) ...[const SizedBox(height: 12), AppButton(label: 'Reintentar', style: AppButtonStyle.outline, onPressed: onRetry)],
        ],
      ),
    ),
  );
}

/// What a source does, as the service describes it, and the decision when it
/// waits for one. The hash sent is always the one of the text on screen.
class WatchSourceScreen extends ConsumerStatefulWidget {
  const WatchSourceScreen({super.key, required this.hostId, required this.name});
  final String hostId;
  final String name;

  @override
  ConsumerState<WatchSourceScreen> createState() => _WatchSourceScreenState();
}

class _WatchSourceScreenState extends ConsumerState<WatchSourceScreen> {
  WatchSource? _source;
  Object? _error;
  bool _busy = false;

  /// The proposal was another one when the user decided.
  bool _changed = false;

  /// Why nothing was sent, above the buttons (a toast would cover them).
  String? _notice;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _source = null;
      _error = null;
    });
    try {
      final s = await ref.read(watchRepositoryProvider).source(widget.hostId, widget.name);
      if (mounted) setState(() => _source = s);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// The biometric prompt, or a dialog on a phone without one.
  Future<bool> _authorize(String hostName) async {
    final lock = ref.read(appLockRepositoryProvider);
    if (await lock.biometricKind() != BiometricKind.none) return lock.authenticate('Aprobar la fuente ${widget.name} en $hostName');
    if (!mounted) return false;
    return _confirm(
      context,
      title: '¿Aprobar ${widget.name}?',
      text: 'Se ejecutará en $hostName sin supervisión y con tus permisos, tal como lo describe el texto.',
      action: 'Aprobar',
      danger: false,
    );
  }

  Future<void> _decide(WatchSource s, bool approve) async {
    final hostName = ref.read(hostConfigProvider(widget.hostId))?.name ?? widget.hostId;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (approve && !await _authorize(hostName)) {
        _notice = 'No se ha aprobado';
        return;
      }
      if (!mounted) return;
      await ref.read(watchRepositoryProvider).decide(widget.hostId, s.name, hash: s.hash, approve: approve);
      if (!mounted) return;
      showToast(context, approve ? '${s.name} aprobada' : '${s.name} rechazada');
      ref.invalidate(watchProvider(widget.hostId));
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      if (e is WatchException && e.failure == WatchFailure.conflict) {
        _changed = true;
        await _load();
      } else {
        _notice = watchErrorText(e);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hostName = ref.watch(hostConfigProvider(widget.hostId))?.name ?? widget.hostId;
    final s = _source;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RouteHeader(title: widget.name, subtitle: hostName),
            Expanded(
              child: _error != null
                  ? _Problem(text: watchErrorText(_error!), onRetry: _load)
                  : s == null
                  ? const Center(child: CircularProgressIndicator())
                  : _review(s),
            ),
            if (_notice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Text(_notice!, key: const ValueKey('watch-notice'), textAlign: TextAlign.center, style: AppText.caption.copyWith(color: AppColors.waiting)),
              ),
            if (s != null && s.needsDecision && s.review.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: AppButton(key: const ValueKey('watch-reject'), label: 'Rechazar', style: AppButtonStyle.outline, expand: true, onPressed: _busy ? null : () => _decide(s, false)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AppButton(key: const ValueKey('watch-approve'), label: 'Aprobar', style: AppButtonStyle.waiting, expand: true, onPressed: _busy ? null : () => _decide(s, true)),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _review(WatchSource s) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
    children: [
      if (_changed) ...[
        Text(
          s.needsDecision ? 'La propuesta ha cambiado mientras la revisabas. No se ha enviado tu decisión: lee el texto nuevo.' : 'Esta propuesta ya se había decidido. No se ha enviado tu decisión.',
          key: const ValueKey('watch-changed'),
          style: AppText.body.copyWith(color: AppColors.waiting),
        ),
        const SizedBox(height: 12),
      ],
      if (s.needsDecision && s.proposedBy.isNotEmpty) ...[Text('Propuesta por ${s.proposedBy}', style: AppText.caption), const SizedBox(height: 8)],
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
        // Written by the service around what an agent proposed: plain text.
        child: SelectableText(
          s.review.isEmpty ? 'El host no ha enviado el texto de revisión.' : s.review,
          key: const ValueKey('watch-review-text'),
          textDirection: TextDirection.ltr,
          style: AppFonts.mono(size: 12.5, color: AppColors.text, height: 1.45),
        ),
      ),
    ],
  );
}

/// Subscribes a running agent of the host to [source]; pops true when done.
class WatchSubscribeSheet extends ConsumerStatefulWidget {
  const WatchSubscribeSheet({super.key, required this.hostId, required this.source});
  final String hostId;
  final WatchSource source;

  @override
  ConsumerState<WatchSubscribeSheet> createState() => _WatchSubscribeSheetState();
}

class _WatchSubscribeSheetState extends ConsumerState<WatchSubscribeSheet> {
  final _match = TextEditingController();
  String? _session;
  bool _once = false;
  bool _busy = false;
  WatchTest? _test;
  String? _error;

  @override
  void dispose() {
    _match.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(WatchRepository r) op) async {
    setState(() {
      _busy = true;
      _error = null;
      _test = null;
    });
    try {
      await op(ref.read(watchRepositoryProvider));
    } catch (e) {
      if (mounted) setState(() => _error = watchErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sessions = [
      for (final s in ref.watch(sessionsProvider).value ?? const <AgentSession>[])
        if (s.hostId == widget.hostId && s.source == SessionSource.agentd && s.status != AgentStatus.exited) s.name,
    ];
    final session = sessions.contains(_session) ? _session : null;
    final t = _test;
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
              Text('Suscribir a ${widget.source.name}', style: AppText.routeTitle),
              const SizedBox(height: 4),
              Text('El agente recibirá un aviso en su buzón cuando haya algo nuevo.', style: AppText.caption),
              const SizedBox(height: 14),
              if (sessions.isEmpty) Text('No hay agentes en marcha en este host.', style: AppText.body.copyWith(color: AppColors.muted)),
              for (final name in sessions) ...[
                SelectTile(
                  key: ValueKey('watch-pick-$name'),
                  selected: session == name,
                  radio: true,
                  minHeight: 48,
                  onTap: () => setState(() => _session = name),
                  child: Align(alignment: Alignment.centerLeft, child: Text(name, style: AppFonts.mono(size: 13.5, color: AppColors.text))),
                ),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 6),
              LabeledField(
                label: 'Filtro (expresión regular, opcional)',
                child: AppTextField(key: const ValueKey('watch-match'), controller: _match, hint: 'ERROR|panic', mono: true, onChanged: (_) => setState(() => _test = null)),
              ),
              SwitchRow(title: 'Un solo aviso', subtitle: 'La suscripción termina con el primer aviso.', value: _once, onChanged: (v) => setState(() => _once = v)),
              if (_error != null) Text(_error!, key: const ValueKey('watch-sheet-error'), style: AppText.caption.copyWith(color: AppColors.danger)),
              if (t != null) ...[
                Text(
                  t.seen == 0 ? 'La fuente aún no tiene eventos con los que probar.' : 'Coinciden ${t.matched} de ${plural(t.seen, 'evento', 'eventos')}.',
                  key: const ValueKey('watch-test-result'),
                  style: AppText.caption,
                ),
                // External text, drawn as it is.
                for (final x in t.samples) ...[
                  const SizedBox(height: 4),
                  Text(x, maxLines: 3, overflow: TextOverflow.ellipsis, style: AppFonts.mono(size: 11.5, color: AppColors.secondary)),
                ],
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  if (widget.source.state == WatchSourceState.approved) ...[
                    Expanded(
                      child: AppButton(
                        key: const ValueKey('watch-test'),
                        label: 'Probar',
                        style: AppButtonStyle.outline,
                        expand: true,
                        onPressed: _busy
                            ? null
                            : () => _run((r) async {
                                final res = await r.test(widget.hostId, source: widget.source.name, match: _match.text.trim());
                                if (mounted) setState(() => _test = res);
                              }),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: AppButton(
                      key: const ValueKey('watch-subscribe'),
                      label: 'Suscribir',
                      expand: true,
                      onPressed: _busy || session == null
                          ? null
                          : () => _run((r) async {
                              await r.subscribe(widget.hostId, source: widget.source.name, session: session, match: _match.text.trim(), once: _once);
                              if (context.mounted) Navigator.of(context).pop(true);
                            }),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
