// Ajustes > Aprobaciones: the alchemai-sentinel brokers this phone approves
// for (pinned at enrolment), with the key that answers each one. Forgetting a
// broker deletes its pin and its approval key; the broker side has to revoke
// the device too (`sentinel device revoke`).

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../stepup/broker_pins.dart';
import '../../stepup/enrolment.dart';
import '../../stepup/stepup.dart' show displayText;
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'enrol_screen.dart';

class BrokersScreen extends ConsumerStatefulWidget {
  const BrokersScreen({super.key});

  @override
  ConsumerState<BrokersScreen> createState() => _BrokersScreenState();
}

class _BrokersScreenState extends ConsumerState<BrokersScreen> {
  List<PinnedBroker>? _pins;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final l = await ref.read(brokerPinsProvider).list();
    if (mounted) setState(() => _pins = l);
  }

  Future<void> _enrol() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const EnrolScreen()));
    await _load();
  }

  Future<void> _forget(PinnedBroker b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('¿Olvidar este broker?'),
        content: Text('Se borra la clave de aprobación de ${displayText(b.host)} en este teléfono. Revoca también el dispositivo en el ordenador.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('Cancelar')),
          TextButton(key: const Key('brokers-forget-ok'), onPressed: () => Navigator.of(c).pop(true), child: const Text('Olvidar')),
        ],
      ),
    );
    if (ok != true) return;
    await Enrolment(keys: ref.read(approvalKeyProvider), pins: ref.read(brokerPinsProvider)).forget(b);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final pins = _pins;
    return Scaffold(
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const RouteHeader(title: 'Aprobaciones'),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
              Text(
                'Brokers de alchemai-sentinel que pueden pedirte aprobar órdenes. Cada uno tiene su propia clave en este teléfono, que pide tu huella para cada firma.',
                style: AppText.body,
              ),
              const SizedBox(height: 14),
              if (pins == null)
                const Center(child: CircularProgressIndicator())
              else if (pins.isEmpty)
                Text('Ninguno todavía.', key: const Key('brokers-empty'), style: AppText.caption)
              else
                for (final b in pins)
                  AppCard(
                    key: Key('broker-${b.kid}'),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Text(b.host.isEmpty ? b.kid : displayText(b.host), style: AppText.cardTitle),
                      const SizedBox(height: 4),
                      Text('broker ${b.kid}', style: AppFonts.mono(size: 12)),
                      if (b.deviceKid.isNotEmpty) Text('clave ${b.deviceKid}', style: AppFonts.mono(size: 12)),
                      Text(
                        b.keySlot.isEmpty ? 'Fijado a mano (depuración)' : (b.attested ? 'Hardware atestado' : 'Sin atestación'),
                        style: AppText.caption,
                      ),
                      const SizedBox(height: 8),
                      AppButton(label: 'Olvidar', style: AppButtonStyle.outline, onPressed: () => _forget(b)),
                    ]),
                  ),
              const SizedBox(height: 16),
              AppButton(key: const Key('brokers-enrol'), label: 'Dar de alta con un QR', icon: Icons.qr_code_scanner, onPressed: _enrol),
            ]),
          ),
        ]),
      ),
    );
  }
}
