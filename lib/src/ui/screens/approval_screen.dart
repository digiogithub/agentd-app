// The approval card of an alchemai-sentinel step-up request (SEN-US-0100;
// contract: alchemai-sentinel docs/broker-protocol.md, "What the card must
// show"; transport: agentd approvals). It fetches the envelope through
// agentd, verifies it against a pinned broker, draws only the verified bytes
// with the Display rule, and answers through agentd: approve signs the
// received bytes with the biometric-bound key (one prompt), deny is one tap.
//
// The approve button stays off until the end of the card has been on screen,
// the request is verified and not past `expires`. Nothing here is logged.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../../stepup/approval_key.dart';
import '../../stepup/broker_pins.dart';
import '../../stepup/card_text.dart';
import '../../stepup/stepup.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';

class ApprovalScreen extends ConsumerStatefulWidget {
  const ApprovalScreen({super.key, required this.hostId, required this.approvalId, this.requester = ''});

  final String hostId;
  final String approvalId;

  /// Who asked (session or `human:<user>`), from the board or the push.
  final String requester;

  @override
  ConsumerState<ApprovalScreen> createState() => _ApprovalScreenState();
}

class _ApprovalScreenState extends ConsumerState<ApprovalScreen> {
  final _scroll = ScrollController();
  Timer? _tick;

  bool _loading = true;

  /// Why the card cannot be approved (closed, unknown broker, refused
  /// request...); null when [_verified] is set.
  String? _problem;
  VerifiedStepUp? _verified;
  PinnedBroker? _broker;

  /// The end of the card has been on screen for this request.
  bool _seenEnd = false;
  bool _busy = false;
  String? _error;

  DateTime _now() => ref.read(stepUpClockProvider)();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkEnd);
    // The duration text counts from now and the request expires: redraw.
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final board = ref.read(boardRepositoryProvider);
    final pins = ref.read(brokerPinsProvider);
    String? problem;
    VerifiedStepUp? verified;
    PinnedBroker? broker;
    try {
      final env = await board.approvalEnvelope(widget.hostId, widget.approvalId);
      final kid = envelopeBrokerKid(env);
      broker = kid == null ? null : await pins.byKid(kid);
      if (broker == null) {
        problem = 'La petición viene de un broker que este teléfono no conoce. No se puede aprobar.';
      } else {
        verified = verifyEnvelope(env, brokerSpki: broker.spki, now: _now());
      }
    } on ApprovalException catch (e) {
      problem = switch (e.failure) {
        ApprovalFailure.closed => 'Esta aprobación ya no está pendiente.',
        ApprovalFailure.forbidden => 'Este dispositivo no puede responder a esta aprobación.',
        _ => 'No se pudo leer la petición del host.',
      };
    } on StepUpException catch (e) {
      problem = switch (e.code) {
        'expired' => 'La petición ha caducado.',
        'signature' => 'La firma del broker no es válida. No se puede aprobar.',
        'unknown_broker' => 'La petición no la firma un broker conocido. No se puede aprobar.',
        _ => 'La petición no es válida (${e.code}). No se puede aprobar.',
      };
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _problem = problem;
      _verified = verified;
      _broker = broker;
      _seenEnd = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkEnd());
  }

  /// Marks the end as seen once the last pixel of the card was on screen
  /// (or the card fits). Re-checked after every layout.
  void _checkEnd() {
    if (_seenEnd || _verified == null || !_scroll.hasClients) return;
    final p = _scroll.position;
    if (p.pixels >= p.maxScrollExtent - 4) setState(() => _seenEnd = true);
  }

  bool get _expired => _verified != null && !_now().isBefore(_verified!.request.expiresAt);

  Future<void> _approve() async {
    final v = _verified;
    if (v == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final key = ref.read(approvalKeyProvider);
      final info = await key.current();
      if (info == null) throw const ApprovalKeyException('no_key');
      final r = v.request;
      final response = await approveEnvelope(
        v,
        deviceKid: info.kid,
        deviceSpki: info.spki,
        sign: (m) => key.sign(m, title: 'Aprobar en ${displayText(r.host)}', subtitle: kindLabel(r.kind)),
      );
      await ref.read(boardRepositoryProvider).answerApproval(widget.hostId, widget.approvalId, response);
      _done('Aprobada.');
    } on ApprovalKeyException catch (e) {
      _fail(e.code == 'cancelled' ? null : e.userMessage);
    } on ApprovalException catch (e) {
      _fail(_answerError(e));
    } on StepUpException {
      _fail('La firma de este teléfono no se pudo comprobar. No se ha enviado nada.');
    }
  }

  Future<void> _deny() async {
    final v = _verified;
    if (v == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(boardRepositoryProvider).answerApproval(widget.hostId, widget.approvalId, denyEnvelope(v.request));
      _done('Rechazada.');
    } on ApprovalException catch (e) {
      _fail(_answerError(e));
    }
  }

  String _answerError(ApprovalException e) => switch (e.failure) {
        ApprovalFailure.closed => 'Esta aprobación ya no está pendiente.',
        ApprovalFailure.forbidden => 'Este dispositivo no puede responder a esta aprobación.',
        ApprovalFailure.invalid => 'El host rechazó la respuesta.',
        ApprovalFailure.unavailable => 'No se pudo contactar con el host. Prueba otra vez.',
      };

  void _done(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
    Navigator.of(context).maybePop();
  }

  void _fail(String? text) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = text;
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = _verified;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            RouteHeader(title: 'Aprobación', subtitle: widget.requester.isEmpty ? null : 'Pide ${widget.requester}'),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        WidgetsBinding.instance.addPostFrameCallback((_) => _checkEnd());
                        return false;
                      },
                      child: SingleChildScrollView(
                        key: const Key('approval-scroll'),
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        child: v == null ? _Problem(text: _problem ?? '') : _Card(v.request, broker: _broker, now: _now()),
                      ),
                    ),
            ),
            if (!_loading) _actions(v),
          ],
        ),
      ),
    );
  }

  Widget _actions(VerifiedStepUp? v) {
    final expired = _expired;
    final canApprove = v != null && _seenEnd && !expired && !_busy;
    final hint = v == null
        ? null
        : expired
            ? 'La petición ha caducado.'
            : !_seenEnd
                ? 'Lee la tarjeta hasta el final para poder aprobar.'
                : null;
    return Container(
      decoration: BoxDecoration(color: AppColors.surface, border: Border(top: BorderSide(color: AppColors.border))),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, key: const Key('approval-error'), style: AppText.body.copyWith(color: AppColors.danger)),
            ),
          if (hint != null)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(hint, key: const Key('approval-hint'), style: AppText.caption)),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  key: const Key('approval-deny'),
                  label: 'Rechazar',
                  style: AppButtonStyle.outline,
                  onPressed: v == null || _busy ? null : _deny,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: AppButton(
                  key: const Key('approval-approve'),
                  label: 'Aprobar con huella',
                  style: v != null && v.request.effect == StepUpEffect.destroy ? AppButtonStyle.danger : AppButtonStyle.accent,
                  onPressed: canApprove ? _approve : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Text(text, key: const Key('approval-problem'), style: AppText.body),
      );
}

/// Monospace without ligatures, left to right, every space kept.
TextStyle get _mono => AppFonts.mono(size: 13, color: AppColors.text, height: 1.35)
    .copyWith(fontFeatures: const [FontFeature.disable('liga'), FontFeature.disable('calt'), FontFeature.disable('dlig')]);

/// The verified request, every field drawn with the Display rule.
class _Card extends StatelessWidget {
  const _Card(this.r, {required this.broker, required this.now});
  final StepUpRequest r;
  final PinnedBroker? broker;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final skew = clockSkewed(r, now);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        key: const Key('approval-card'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (skew) _Warning('El reloj de este teléfono o el del host no está en hora: la petición se creó más de 2 minutos en el futuro.'),
          _Field('Host', r.host),
          _Field('Qué', kindLabel(r.kind), raw: true),
          _Field('Efecto', effectLabel(r.effect), raw: true, danger: r.effect == StepUpEffect.destroy),
          _Field('Proyecto', r.project),
          if (r.kind == StepUpKind.window || r.profile.isNotEmpty) _Field('Perfil', r.profile),
          _Field('Usuario', r.user),
          _Label('Secretos (${r.secrets.length})'),
          _Lines(r.secrets, keyName: 'approval-secrets', bullet: true),
          if (r.secrets.isEmpty) Text('ninguno', style: AppText.caption),
          const SizedBox(height: 10),
          _Label('Duración'),
          for (final l in durationLines(r, now)) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(l, key: const Key('approval-duration'), style: AppText.body.copyWith(color: AppColors.text))),
          if (r.kind == StepUpKind.export) _Warning('Entrega el valor del secreto: una vez fuera, no se puede retirar.'),
          if (r.kind == StepUpKind.run) ..._run(),
          if (r.kind == StepUpKind.window) ..._window(),
          const SizedBox(height: 10),
          _Label('Declarado por quien pide (no verificado)'),
          _Field('Sesión', r.declaredSession),
          _Field('Motivo', r.declaredReason),
          const SizedBox(height: 14),
          Text('Fin de la petición ${r.id}.', key: const Key('approval-end'), style: AppText.caption),
        ],
      ),
    );
  }

  List<Widget> _run() => [
        const SizedBox(height: 10),
        _Label('Orden: ${r.argv.length} argumentos, uno por línea'),
        _Lines(r.argv, keyName: 'approval-argv', numbered: true),
        _Field('Directorio', r.cwd),
        for (final s in r.scripts) ...[
          const SizedBox(height: 10),
          _Label('Script'),
          _Field('Ruta', s.path),
          _Field('SHA-256', '${shortDigest(s.sha256)}…', raw: true),
          if (s.text.isEmpty)
            _Warning('Texto del script no mostrado. Estás aprobando un contenido que no puedes leer aquí.')
          else ...[
            _Field('Líneas', '${lineCount(s.text)}', raw: true),
            _Lines(_scriptLines(s.text), keyName: 'approval-script', numbered: true),
          ],
        ],
      ];

  List<Widget> _window() => [
        const SizedBox(height: 10),
        _Label('Órdenes permitidas (${r.allows.length})'),
        for (final (i, a) in r.allows.indexed)
          Container(
            key: Key('approval-allow-$i'),
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(8)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${i + 1}. ${effectLabel(a.effect)}', style: AppText.caption),
                const SizedBox(height: 4),
                _Lines([a.command], keyName: 'approval-allow-$i-command'),
                _Label('Directorios'),
                _Lines(a.dirs, keyName: 'approval-allow-$i-dirs', bullet: true),
                if (a.open) _Warning('Puede ejecutar código o configuración de su directorio de trabajo, que no se muestra aquí.'),
              ],
            ),
          ),
      ];
}

/// Script text split into its lines (a final newline ends the last line).
List<String> _scriptLines(String text) {
  final l = text.split('\n');
  if (text.endsWith('\n')) l.removeLast();
  return l;
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(top: 6, bottom: 4), child: Text(text, style: AppText.sectionLabel));
}

/// A labelled value. [raw]: app text, drawn as is; anything from the request
/// goes through the Display rule.
class _Field extends StatelessWidget {
  const _Field(this.label, this.value, {this.raw = false, this.danger = false});
  final String label;
  final String value;
  final bool raw;
  final bool danger;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 92, child: Text(label, style: AppText.caption)),
            Expanded(
              child: raw
                  ? Text(value, style: AppText.body.copyWith(color: danger ? AppColors.danger : AppColors.text, fontWeight: danger ? FontWeight.w700 : null))
                  : Text(displayText(value), style: _mono, softWrap: true),
            ),
          ],
        ),
      );
}

/// Logical lines, each in its own row behind a gutter mark (number or
/// bullet): a wrapped line continues without a mark, so it never looks like
/// a new one. Nothing is cut or folded.
class _Lines extends StatelessWidget {
  const _Lines(this.lines, {required this.keyName, this.numbered = false, this.bullet = false});
  final List<String> lines;
  final String keyName;
  final bool numbered;
  final bool bullet;

  @override
  Widget build(BuildContext context) {
    final width = numbered ? 12.0 + 8 * '${lines.length}'.length : (bullet ? 16.0 : 0.0);
    return Container(
      key: Key(keyName),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
      decoration: BoxDecoration(color: AppColors.raised, borderRadius: BorderRadius.circular(6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, l) in lines.indexed)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (width > 0)
                  SizedBox(
                    width: width,
                    child: Text(numbered ? '${i + 1}' : '•', style: _mono.copyWith(color: AppColors.muted), textAlign: numbered ? TextAlign.right : TextAlign.left),
                  ),
                if (width > 0) const SizedBox(width: 8),
                Expanded(child: Text(displayText(l), style: _mono, softWrap: true)),
              ],
            ),
        ],
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: AppColors.dangerBg, border: Border.all(color: AppColors.dangerBorder), borderRadius: BorderRadius.circular(8)),
        child: Text(text, style: AppText.body.copyWith(color: AppColors.danger)),
      );
}
