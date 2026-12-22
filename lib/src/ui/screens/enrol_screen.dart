// Enrolment of this phone with an alchemai-sentinel broker (SEN-US-0100,
// broker-protocol.md "Enrolment" and "The enrolment courier"):
//
// 1. Scan (or paste) the QR of `sudo sentinel device add`.
// 2. Name the phone; "Crear clave y firmar" makes a new attested key for that
//    broker and signs the enrolment text (one biometric prompt).
// 3. The answer goes back through the agentd approval that
//    `sentinel device courier <id>` opened (the newest pending one with that
//    id, on any connected host). Until it shows up, the screen waits for it;
//    the answer can also be copied for `--answer-from`.
// 4. Both screens show the comparison code. Only "Coincide" pins the broker;
//    "No coincide" deletes the key made for it.
//
// The QR text and its code are never logged, kept or shown.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../../stepup/approval_key.dart';
import '../../stepup/enrol.dart';
import '../../stepup/enrolment.dart';
import '../../stepup/stepup.dart' show displayText;
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// The newest pending courier approval for enrolment [id] among [boards];
/// null when none is pending (yet). Envelopes that are not couriers, or are
/// malformed ones, are skipped.
Future<PendingApproval?> findCourier(BoardRepository repo, Iterable<HostBoard> boards, String id, {Set<String> skip = const {}}) async {
  PendingApproval? best;
  for (final b in boards) {
    for (final a in b.approvals) {
      if (skip.contains('${b.hostId}/${a.id}')) continue;
      try {
        if (courierEnrolId(await repo.approvalEnvelope(b.hostId, a.id)) != id) continue;
      } on ApprovalException {
        continue;
      } on EnrolException {
        continue;
      }
      final t = a.createdAt ?? DateTime(0);
      if (best == null || t.isAfter(best.createdAt ?? DateTime(0))) best = a;
    }
  }
  return best;
}

enum _Step { scan, name, waiting, compare, done }

class EnrolScreen extends ConsumerStatefulWidget {
  const EnrolScreen({super.key, this.expectId});

  /// The enrolment id of the courier that opened this screen: a QR with
  /// another id is refused.
  final String? expectId;

  @override
  ConsumerState<EnrolScreen> createState() => _EnrolScreenState();
}

class _EnrolScreenState extends ConsumerState<EnrolScreen> {
  _Step _step = _Step.scan;
  EnrolQr? _qr;
  PreparedEnrolment? _prepared;
  final _paste = TextEditingController();
  final _name = TextEditingController(text: 'Teléfono agentd');
  String? _error;
  bool _busy = false;
  Timer? _poll;

  /// Where the answer went: `host · approval` once delivered.
  String? _deliveredTo;

  /// The user answered "Coincide" (the new key is in use) or the key is
  /// already gone.
  bool _settled = false;

  /// Courier approvals already answered: a courier that asks again opens a
  /// new one, which gets the same answer.
  final Set<String> _answered = {};

  @override
  void dispose() {
    _poll?.cancel();
    _qr?.wipe();
    // Left before confirming: the key made for this enrolment goes.
    final p = _prepared;
    if (p != null && !_settled) unawaited(_enrolment.discard(p));
    _paste.dispose();
    _name.dispose();
    super.dispose();
  }

  /// Made once: [dispose] cannot read providers any more.
  late final Enrolment _enrolment = Enrolment(keys: ref.read(approvalKeyProvider), pins: ref.read(brokerPinsProvider), clock: ref.read(stepUpClockProvider));

  @override
  void initState() {
    super.initState();
    _enrolment; // resolve while ref is usable
  }

  void _read(String? text) {
    if (text == null || text.trim().isEmpty) return;
    try {
      final qr = EnrolQr.parse(text);
      if (widget.expectId != null && qr.id != widget.expectId) {
        qr.wipe();
        setState(() => _error = 'Ese QR es de otra alta. Escanea el que muestra ahora el ordenador.');
        return;
      }
      _qr?.wipe();
      _paste.clear();
      setState(() {
        _qr = qr;
        _error = null;
        _step = _Step.name;
      });
    } on EnrolException {
      setState(() => _error = 'No es un QR de alta de sentinel.');
    }
  }

  Future<void> _scan() async {
    final text = await ref.read(qrScannerProvider)(context);
    if (mounted) _read(text);
  }

  Future<void> _prepare() async {
    final qr = _qr;
    if (qr == null) return;
    final name = _name.text.trim();
    if (!validDeviceName(name)) {
      setState(() => _error = 'El nombre debe tener de 1 a 64 letras, números o signos, sin caracteres especiales.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final p = await _enrolment.prepare(qr, name: name);
      if (!mounted) {
        // Left during the prompt: the new key goes.
        await _enrolment.discard(p);
        return;
      }
      setState(() {
        _qr = null;
        _prepared = p;
        _busy = false;
        _step = _Step.waiting;
      });
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(_deliver()));
      unawaited(_deliver());
    } on ApprovalKeyException catch (e) {
      // The code was wiped: scan the QR again.
      if (!mounted) return;
      setState(() {
        _qr = null;
        _busy = false;
        _step = _Step.scan;
        _error = '${e.code == 'cancelled' ? 'Cancelado.' : e.userMessage} Escanea el QR otra vez.';
      });
    }
  }

  bool _delivering = false;

  /// Answers the newest courier for this enrolment not answered yet. Runs
  /// while the comparison code is on screen too: the courier asks again (up
  /// to 5 times) when the broker refused an answer, and any process of the
  /// agents' user may open an approval with the same id first.
  Future<void> _deliver() async {
    final p = _prepared;
    if (p == null || _delivering || (_step != _Step.waiting && _step != _Step.compare)) return;
    _delivering = true;
    try {
      final repo = ref.read(boardRepositoryProvider);
      final hosts = await ref.read(hostsProvider.future).timeout(const Duration(seconds: 5), onTimeout: () => const []);
      final boards = <HostBoard>[];
      for (final h in hosts) {
        try {
          boards.add(await ref.read(boardProvider(h.config.id).future).timeout(const Duration(seconds: 2)));
        } catch (_) {
          // Offline or slow host: looked at again on the next poll.
        }
      }
      final c = await findCourier(repo, boards, p.id, skip: _answered);
      if (c == null || !mounted) return;
      final key = '${c.hostId}/${c.id}';
      _answered.add(key);
      try {
        await repo.answerApproval(c.hostId, c.id, p.answer);
      } on ApprovalException catch (e) {
        // Unreachable host: try this courier again on the next poll.
        if (e.failure == ApprovalFailure.unavailable) _answered.remove(key);
        rethrow;
      }
      if (!mounted) return;
      setState(() {
        _deliveredTo = ref.read(hostNamesProvider)[c.hostId] ?? c.hostId;
        _step = _Step.compare;
      });
    } on ApprovalException {
      // Taken by another answer, expired: keep waiting for the next one.
    } finally {
      _delivering = false;
    }
  }

  /// The courier did not show up: hand the answer over by hand (polling goes
  /// on, in case it shows up after all).
  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: _prepared!.answer)));
    if (_step == _Step.waiting) setState(() => _step = _Step.compare);
  }

  Future<void> _confirm(bool same) async {
    final p = _prepared;
    if (p == null) return;
    setState(() => _busy = true);
    _poll?.cancel();
    _settled = true;
    if (same) {
      await _enrolment.confirm(p);
    } else {
      await _enrolment.discard(p);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _step = _Step.done;
      _error = same ? null : 'No se ha guardado el broker y se ha borrado la clave creada. Avisa a quien administra el ordenador: alguien pudo responder antes que tú.';
    });
  }

  @override
  Widget build(BuildContext context) {
    // While waiting, keep every host's board live so a courier is seen.
    if (_step == _Step.waiting || _step == _Step.compare) {
      for (final h in ref.watch(hostsProvider).value ?? const <HostStatus>[]) {
        ref.watch(boardProvider(h.config.id));
      }
    }
    return _scaffold();
  }

  Widget _scaffold() => Scaffold(
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const RouteHeader(title: 'Alta en sentinel'),
              Expanded(
                child: ListView(
                  key: const Key('enrol-list'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    ..._body(),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, key: const Key('enrol-error'), style: AppText.body.copyWith(color: AppColors.danger)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  List<Widget> _body() => switch (_step) {
        _Step.scan => [
            Text('En el ordenador, como root: sudo sentinel device add. Escanea el QR que muestra.', style: AppText.body),
            const SizedBox(height: 12),
            AppButton(key: const Key('enrol-scan'), label: 'Escanear QR', icon: Icons.qr_code_scanner, onPressed: _scan),
            const SizedBox(height: 16),
            LabeledField(label: 'O pega el enlace del QR', child: AppTextField(key: const Key('enrol-paste'), controller: _paste, mono: true, hint: 'agentd://sentinel?…')),
            const SizedBox(height: 8),
            AppButton(key: const Key('enrol-paste-ok'), label: 'Usar enlace', style: AppButtonStyle.outline, onPressed: () => _read(_paste.text)),
          ],
        _Step.name => [
            _kv('Host', displayText(_qr!.host)),
            _kv('Clave del broker', _qr!.brokerKid),
            const SizedBox(height: 12),
            LabeledField(label: 'Nombre de este teléfono (lo verá root)', child: AppTextField(key: const Key('enrol-name'), controller: _name)),
            const SizedBox(height: 12),
            Text('Se crea una clave nueva solo para este broker, en el almacén seguro del teléfono, que pide tu huella para cada firma. Ahora la firmas una vez.', style: AppText.caption),
            const SizedBox(height: 12),
            AppButton(key: const Key('enrol-create'), label: 'Crear clave y firmar', onPressed: _busy ? null : _prepare),
          ],
        _Step.waiting => [
            _kv('Host', displayText(_prepared!.host)),
            const SizedBox(height: 8),
            Text('Respuesta lista. Esperando al courier: en el ordenador, como tu usuario, ejecuta', style: AppText.body),
            const SizedBox(height: 6),
            SelectableText('sentinel device courier ${_prepared!.id}', style: AppFonts.mono(size: 13, color: AppColors.text)),
            const SizedBox(height: 12),
            const Center(child: CircularProgressIndicator()),
            const SizedBox(height: 16),
            AppButton(
              key: const Key('enrol-copy'),
              label: 'Copiar respuesta (para --answer-from)',
              style: AppButtonStyle.outline,
              onPressed: _copy,
            ),
          ],
        _Step.compare => [
            if (_deliveredTo != null) Text('Respuesta entregada por $_deliveredTo. Eso no significa que el alta esté hecha.', style: AppText.body),
            const SizedBox(height: 12),
            Text('¿El ordenador muestra este mismo código?', style: AppText.cardTitle),
            const SizedBox(height: 10),
            Center(
              child: Text(
                _prepared!.comparison,
                key: const Key('enrol-compare'),
                style: AppFonts.mono(size: 30, weight: FontWeight.w700, color: AppColors.text),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _prepared!.chainLength > 0
                  ? 'Se envió la atestación del hardware (${_prepared!.chainLength} certificados, ${_prepared!.level}).'
                  : 'No se envió atestación: el ordenador verá «hardware no probado».',
              key: const Key('enrol-attestation'),
              style: AppText.caption,
            ),
            const SizedBox(height: 16),
            AppButton(key: const Key('enrol-copy'), label: 'Copiar respuesta (para --answer-from)', style: AppButtonStyle.outline, onPressed: _copy),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: AppButton(key: const Key('enrol-mismatch'), label: 'No coincide', style: AppButtonStyle.outline, onPressed: _busy ? null : () => _confirm(false))),
              const SizedBox(width: 10),
              Expanded(child: AppButton(key: const Key('enrol-match'), label: 'Coincide', onPressed: _busy ? null : () => _confirm(true))),
            ]),
          ],
        _Step.done => [
            if (_error == null) ...[
              Text('Broker guardado. Escribe «y» en el ordenador para terminar el alta.', key: const Key('enrol-done'), style: AppText.body),
              const SizedBox(height: 12),
              AppButton(label: 'Hecho', onPressed: () => Navigator.of(context).maybePop()),
            ],
          ],
      };

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 120, child: Text(k, style: AppText.caption)),
          Expanded(child: Text(v, style: AppFonts.mono(size: 13, color: AppColors.text))),
        ]),
      );
}
