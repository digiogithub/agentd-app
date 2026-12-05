// Ajustes > Bloqueo de la app: turn the PIN lock on (choose a PIN twice), off
// or change it (both ask for the current PIN), and let biometrics unlock too
// (turning it on asks for them once).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../app_lock.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/pin_pad.dart';

/// "PIN y huella", "PIN" or "Desactivado" for the Ajustes row.
String appLockSummary(AppLockState s, BiometricKind kind) {
  if (!s.enabled) return 'Desactivado';
  if (s.biometrics && kind != BiometricKind.none) return 'PIN y ${biometricLabel(kind, ios: Platform.isIOS)}';
  return 'PIN';
}

class AppLockSettingsScreen extends ConsumerWidget {
  const AppLockSettingsScreen({super.key});

  Future<void> _turnOn(BuildContext context, WidgetRef ref) async {
    final pin = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const ChoosePinScreen()));
    if (pin == null || !context.mounted) return;
    final repo = ref.read(appLockRepositoryProvider);
    await repo.setPin(pin, biometrics: false);
    ref.read(appLockProvider.notifier).configured(await repo.status());
    if (context.mounted) showToast(context, 'Bloqueo activado');
  }

  Future<void> _turnOff(BuildContext context, WidgetRef ref) async {
    if (!await _verify(context, 'Desactivar el bloqueo') || !context.mounted) return;
    final repo = ref.read(appLockRepositoryProvider);
    await repo.disable();
    ref.read(appLockProvider.notifier).configured(await repo.status());
    if (context.mounted) showToast(context, 'Bloqueo desactivado');
  }

  Future<void> _change(BuildContext context, WidgetRef ref) async {
    if (!await _verify(context, 'Cambiar el PIN') || !context.mounted) return;
    final pin = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const ChoosePinScreen(title: 'Nuevo PIN')));
    if (pin == null || !context.mounted) return;
    final repo = ref.read(appLockRepositoryProvider);
    await repo.setPin(pin, biometrics: ref.read(appLockProvider).biometrics);
    ref.read(appLockProvider.notifier).configured(await repo.status());
    if (context.mounted) showToast(context, 'PIN cambiado');
  }

  Future<bool> _verify(BuildContext context, String title) async =>
      await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => VerifyPinScreen(title: title))) ?? false;

  Future<void> _biometrics(BuildContext context, WidgetRef ref, BiometricKind kind, bool on) async {
    final repo = ref.read(appLockRepositoryProvider);
    if (on && !await repo.authenticate('Confirma para desbloquear agentd con ${biometricLabel(kind, ios: Platform.isIOS)}')) {
      if (context.mounted) showToast(context, 'No se ha activado: no se confirmó la identidad');
      return;
    }
    await repo.setBiometrics(on);
    ref.read(appLockProvider.notifier).configured(await repo.status());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appLockProvider);
    final kind = ref.watch(biometricKindProvider).value ?? BiometricKind.none;
    final label = biometricLabel(kind, ios: Platform.isIOS);

    Widget group(List<Widget> children) => Container(
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const RouteHeader(title: 'Bloqueo de la app'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  group([
                    SwitchRow(
                      key: const ValueKey('app-lock-switch'),
                      title: 'Bloquear con PIN',
                      subtitle: 'PIN de $kAppLockPinLength dígitos al abrir la app',
                      value: s.enabled,
                      divider: s.enabled,
                      onChanged: (v) => unawaited(v ? _turnOn(context, ref) : _turnOff(context, ref)),
                    ),
                    if (s.enabled && kind != BiometricKind.none)
                      SwitchRow(
                        key: const ValueKey('app-lock-biometrics'),
                        title: 'Desbloquear con $label',
                        subtitle: 'El PIN sigue sirviendo siempre',
                        value: s.biometrics,
                        divider: true,
                        onChanged: (v) => unawaited(_biometrics(context, ref, kind, v)),
                      ),
                    if (s.enabled)
                      Semantics(
                        button: true,
                        label: 'Cambiar el PIN',
                        excludeSemantics: true,
                        child: InkWell(
                          key: const ValueKey('app-lock-change'),
                          onTap: () => unawaited(_change(context, ref)),
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 52),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Row(
                              children: [
                                Expanded(child: Text('Cambiar el PIN', style: AppFonts.inter(size: 14.5))),
                                Icon(Icons.chevron_right, size: 16, color: AppColors.muted),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  Text(
                    'Con el bloqueo activado, agentd pide el PIN${s.biometrics && kind != BiometricKind.none ? ' o $label' : ''} al abrirse, al apagar la pantalla y al volver después de un minuto o más en segundo plano. '
                    'Las conexiones, los avisos, el modo voz y Android Auto siguen funcionando mientras está bloqueada.',
                    style: AppText.caption,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Tras cinco PIN incorrectos hay que esperar antes de probar otro (30 s, luego más). Si olvidas el PIN, borra los datos de la app o reinstálala: tendrás que volver a añadir los hosts.',
                    style: AppText.caption,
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

/// Choose a PIN: typed twice; pops it (null when abandoned).
class ChoosePinScreen extends StatefulWidget {
  const ChoosePinScreen({super.key, this.title = 'Elige un PIN'});
  final String title;

  @override
  State<ChoosePinScreen> createState() => _ChoosePinScreenState();
}

class _ChoosePinScreenState extends State<ChoosePinScreen> {
  String? _first;
  String? _error;

  Future<void> _done(String pin) async {
    if (_first == null) {
      if (RegExp(r'^(\d)\1+$').hasMatch(pin) || '01234567890'.contains(pin) || '09876543210'.contains(pin)) {
        setState(() => _error = 'Demasiado fácil de adivinar: elige otro');
        return;
      }
      setState(() {
        _first = pin;
        _error = null;
      });
      return;
    }
    if (pin != _first) {
      setState(() {
        _first = null;
        _error = 'No coinciden: empieza otra vez';
      });
      return;
    }
    Navigator.of(context).pop(pin);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          RouteHeader(title: widget.title, close: true),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: PinPad(
                  key: ValueKey(_first == null ? 'choose-pin-1' : 'choose-pin-2'),
                  title: _first == null ? 'Escribe un PIN de $kAppLockPinLength dígitos' : 'Repite el PIN',
                  subtitle: 'Lo pedirá agentd para abrirse',
                  error: _error,
                  onCompleted: _done,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Asks for the current PIN; pops true when it was right. Wrong ones count
/// towards the wait like on the lock screen.
class VerifyPinScreen extends ConsumerStatefulWidget {
  const VerifyPinScreen({super.key, required this.title});
  final String title;

  @override
  ConsumerState<VerifyPinScreen> createState() => _VerifyPinScreenState();
}

class _VerifyPinScreenState extends ConsumerState<VerifyPinScreen> {
  String? _error;
  bool _checking = false;

  Future<void> _done(String pin) async {
    setState(() => _checking = true);
    final r = await ref.read(appLockRepositoryProvider).checkPin(pin);
    if (!mounted) return;
    if (r.ok) {
      Navigator.of(context).pop(true);
      return;
    }
    final now = ref.read(appLockClockProvider)();
    setState(() {
      _checking = false;
      _error = r.retryAt != null && now.isBefore(r.retryAt!) ? pinWaitText(r.retryAt!, now) : 'PIN incorrecto';
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          RouteHeader(title: widget.title, close: true),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: PinPad(title: 'Escribe tu PIN actual', error: _error, enabled: !_checking, onCompleted: _done),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
