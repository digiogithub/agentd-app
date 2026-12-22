// Debug-only screen for the step-up approval key (alchemai-sentinel
// SEN-US-0088): create / delete the biometric-bound key, sign a sample request
// from a throwaway in-app broker, or verify and approve a pasted broker
// envelope. Reached from Ajustes only when kDebugMode, so release builds drop
// it. Shows no secret values (requests carry secret names only). Until
// enrolment exists, it also pins a broker SPKI for the approval card.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../stepup/approval_key.dart';
import '../../stepup/broker_pins.dart';
import '../../stepup/stepup.dart';
import '../../team/codec.dart' show b64urlDecode, b64urlEncode;
import '../../team/device_key.dart' show SoftwareDeviceKey;
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';

class DebugApprovalScreen extends ConsumerStatefulWidget {
  const DebugApprovalScreen({super.key});

  @override
  ConsumerState<DebugApprovalScreen> createState() => _DebugApprovalScreenState();
}

class _DebugApprovalScreenState extends ConsumerState<DebugApprovalScreen> {
  ApprovalKeyInfo? _key;
  String _keyStatus = 'Comprobando…';
  VerifiedStepUp? _pending;
  String _log = '';
  bool _busy = false;
  final _spki = TextEditingController();
  final _envelope = TextEditingController();

  ApprovalKeyPort get _port => ref.read(approvalKeyProvider);

  /// Brokers the approval card accepts (until enrolment exists, pinned here).
  List<PinnedBroker> _pins = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    unawaited(_loadPins());
  }

  @override
  void dispose() {
    _spki.dispose();
    _envelope.dispose();
    super.dispose();
  }

  String _err(Object e) => switch (e) {
        ApprovalKeyException() => '${e.code}: ${e.userMessage}',
        StepUpException() => 'rechazada (${e.code}): ${e.message}',
        _ => e.runtimeType.toString(),
      };

  Future<void> _run(Future<void> Function() f) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
    } catch (e) {
      setState(() => _log = 'Error ${_err(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    try {
      final k = await _port.current();
      setState(() {
        _key = k;
        _keyStatus = k == null ? 'Sin clave' : '${k.kid} · ${k.level}';
      });
    } catch (e) {
      setState(() {
        _key = null;
        _keyStatus = 'Error ${_err(e)}';
      });
    }
  }

  Future<void> _loadPins() async {
    final l = await ref.read(brokerPinsProvider).list();
    if (mounted) setState(() => _pins = l);
  }

  Future<void> _pinPasted() => _run(() async {
        // A debug pin is answered by the debug key (slot "").
        final p = PinnedBroker.fromSpki(b64urlDecode(_spki.text.trim()), pinnedAt: DateTime.now(), slot: '');
        await ref.read(brokerPinsProvider).pin(p);
        setState(() => _log = 'Broker fijado: ${p.kid}. Sus peticiones abren la tarjeta de aprobación.');
        await _loadPins();
      });

  Future<void> _unpin(String kid) => _run(() async {
        await ref.read(brokerPinsProvider).remove(kid);
        setState(() => _log = 'Broker quitado: $kid.');
        await _loadPins();
      });

  Future<void> _create() => _run(() async {
        final k = await _port.ensure();
        setState(() => _log = 'Clave creada: ${k.kid} (${k.level}).\nSPKI para el alta: ${k.pub}');
        await _refresh();
      });

  Future<void> _delete() => _run(() async {
        await _port.delete();
        setState(() {
          _pending = null;
          _log = 'Clave borrada.';
        });
        await _refresh();
      });

  /// A sample request signed by a throwaway broker made here (not a real
  /// broker: this only exercises verify + biometric sign on the phone).
  Future<void> _sample() => _run(() async {
        final broker = SoftwareDeviceKey();
        final b = await broker.ensure();
        final rnd = Random.secure();
        final now = DateTime.now().toUtc();
        final req = StepUpRequest(
          id: List.generate(12, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join(),
          host: 'debug-host',
          broker: b.kid,
          kind: StepUpKind.run,
          project: 'demo',
          profile: 'aws',
          effect: StepUpEffect.read,
          secrets: const ['aws/demo'],
          argv: const ['/usr/bin/aws', 's3', 'ls', 'evil\u202etxt.sh'],
          cwd: '/srv/demo',
          user: 'sentinel-run',
          scripts: const [],
          ttlSeconds: 900,
          uses: 1,
          declaredSession: 'claude@demo',
          declaredReason: 'prueba de la pantalla de depuración',
          nonce: b64urlEncode(List.generate(nonceSize, (_) => rnd.nextInt(256))),
          created: formatStepUpTime(now),
          expires: formatStepUpTime(now.add(const Duration(minutes: 5))),
        );
        final bytes = encodeRequest(req);
        final env = jsonEncode({
          'v': stepUpVersion,
          'request': b64urlEncode(bytes),
          'broker': b.kid,
          'sig': b64urlEncode(await broker.sign(requestMessage(bytes))),
        });
        final v = verifyEnvelope(env, brokerSpki: b.spki, now: DateTime.now());
        setState(() {
          _pending = v;
          _log = 'Petición de ejemplo verificada (${bytes.length} bytes). Aprueba o deniega abajo.';
        });
      });

  Future<void> _verifyPasted() => _run(() async {
        final v = verifyEnvelope(_envelope.text.trim(), brokerSpki: b64urlDecode(_spki.text.trim()), now: DateTime.now());
        setState(() {
          _pending = v;
          _log = 'Sobre verificado (${v.bytes.length} bytes).';
        });
      });

  Future<void> _approve() => _run(() async {
        final v = _pending!;
        final k = _key ?? await _port.current();
        if (k == null) throw const ApprovalKeyException('no_key');
        final sw = Stopwatch()..start();
        final out = await approveEnvelope(
          v,
          deviceKid: k.kid,
          deviceSpki: k.spki,
          sign: (m) => _port.sign(m, title: 'Aprobar en ${v.request.host}', subtitle: '${v.request.kind.name} · ${v.request.project}'),
        );
        sw.stop();
        setState(() {
          _pending = null;
          _log = 'Aprobada en ${sw.elapsedMilliseconds} ms (firma verificada con la clave).\n$out';
        });
      });

  void _deny() {
    final out = denyEnvelope(_pending!.request);
    setState(() {
      _pending = null;
      _log = 'Denegada.\n$out';
    });
  }

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 92, child: Text(k, style: AppText.caption)),
          Expanded(child: SelectableText(v, style: AppFonts.mono(size: 12.5))),
        ]),
      );

  Widget _card(StepUpRequest r) {
    final end = r.ttlSeconds > 3600 ? ' (hasta ${DateTime.now().add(Duration(seconds: r.ttlSeconds)).toLocal()})' : '';
    return AppCard(
      key: const ValueKey('debug-approval-card'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _row('host', displayText(r.host)),
        _row('tipo', '${r.kind.name} · ${r.effect.name}'),
        if (r.kind == StepUpKind.export) _row('', 'Entrega el valor: no se puede recuperar.'),
        _row('proyecto', '${displayText(r.project)} / ${displayText(r.profile)}'),
        _row('secretos', r.secrets.map(displayText).join(', ')),
        if (r.argv.isNotEmpty) _row('argv', r.argv.map(displayText).join('\n')),
        _row('cwd · user', '${displayText(r.cwd)} · ${displayText(r.user)}'),
        _row('ttl · usos', '${r.ttlSeconds} s$end · ${r.uses}'),
        _row('declarado', '${displayText(r.declaredSession)}: ${displayText(r.declaredReason)} (lo dice el agente)'),
        _row('caduca', r.expires),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    return Scaffold(
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const RouteHeader(title: 'Clave de aprobación (debug)'),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
              const SectionLabel('Clave'),
              const SizedBox(height: 8),
              Text(_keyStatus, key: const ValueKey('debug-approval-key'), style: AppFonts.mono(size: 13)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                AppButton(key: const ValueKey('debug-approval-create'), label: 'Crear clave', onPressed: _busy ? null : _create),
                AppButton(
                  key: const ValueKey('debug-approval-delete'),
                  label: 'Borrar clave',
                  style: AppButtonStyle.outline,
                  onPressed: _busy || _key == null ? null : _delete,
                ),
              ]),
              const SizedBox(height: 18),
              const SectionLabel('Petición'),
              const SizedBox(height: 8),
              AppButton(key: const ValueKey('debug-approval-sample'), label: 'Petición de ejemplo', onPressed: _busy ? null : _sample),
              const SizedBox(height: 12),
              LabeledField(label: 'SPKI del broker (base64url)', child: AppTextField(controller: _spki, mono: true, hint: 'MFkw…')),
              const SizedBox(height: 8),
              LabeledField(label: 'Sobre del broker (JSON)', child: AppTextField(controller: _envelope, mono: true, maxLines: 4, hint: '{"v":2,…}')),
              const SizedBox(height: 8),
              AppButton(label: 'Verificar sobre pegado', style: AppButtonStyle.outline, onPressed: _busy ? null : _verifyPasted),
              const SizedBox(height: 8),
              AppButton(
                key: const ValueKey('debug-approval-pin'),
                label: 'Fijar este broker',
                style: AppButtonStyle.outline,
                onPressed: _busy ? null : _pinPasted,
              ),
              const SizedBox(height: 14),
              const SectionLabel('Brokers fijados'),
              const SizedBox(height: 6),
              if (_pins.isEmpty) Text('Ninguno.', style: AppText.caption),
              for (final p in _pins)
                Row(key: ValueKey('debug-approval-pin-${p.kid}'), children: [
                  Expanded(child: Text(p.kid, style: AppFonts.mono(size: 12.5))),
                  AppButton(label: 'Quitar', style: AppButtonStyle.outline, onPressed: _busy ? null : () => _unpin(p.kid)),
                ]),
              if (pending != null) ...[
                const SizedBox(height: 16),
                _card(pending.request),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: AppButton(
                      key: const ValueKey('debug-approval-approve'),
                      label: 'Aprobar con huella',
                      expand: true,
                      onPressed: _busy ? null : _approve,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AppButton(
                      key: const ValueKey('debug-approval-deny'),
                      label: 'Denegar',
                      style: AppButtonStyle.outline,
                      expand: true,
                      onPressed: _busy ? null : _deny,
                    ),
                  ),
                ]),
              ],
              if (_log.isNotEmpty) ...[
                const SizedBox(height: 16),
                SelectableText(_log, key: const ValueKey('debug-approval-log'), style: AppFonts.mono(size: 12)),
                const SizedBox(height: 6),
                AppButton(
                  label: 'Copiar',
                  style: AppButtonStyle.outline,
                  onPressed: () => unawaited(Clipboard.setData(ClipboardData(text: _log))),
                ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

