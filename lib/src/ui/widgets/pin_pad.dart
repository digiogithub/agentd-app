// PIN entry of the app lock: the dots, a message line and a numeric keypad
// (no system keyboard, so it also works above the navigator, where there is
// no Overlay). Used by the lock screen and by Ajustes > Bloqueo de la app.

import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../theme.dart';

class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.title,
    this.subtitle,
    this.error,
    required this.onCompleted,
    this.enabled = true,
    this.biometricIcon,
    this.biometricLabel,
    this.onBiometric,
  });

  final String title;
  final String? subtitle;

  /// Shown under the dots in the danger color (wrong PIN, wait).
  final String? error;

  /// Called with the PIN when its last digit is typed; the dots clear after.
  final Future<void> Function(String pin) onCompleted;

  /// False while a PIN is being checked or a wait runs.
  final bool enabled;

  /// The biometric key, left of 0 (none: an empty cell).
  final IconData? biometricIcon;
  final String? biometricLabel;
  final VoidCallback? onBiometric;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _pin = '';
  bool _busy = false;

  Future<void> _digit(String d) async {
    if (!widget.enabled || _busy || _pin.length >= kAppLockPinLength) return;
    setState(() => _pin += d);
    if (_pin.length < kAppLockPinLength) return;
    _busy = true;
    try {
      await widget.onCompleted(_pin);
    } finally {
      _busy = false;
      if (mounted) setState(() => _pin = '');
    }
  }

  void _backspace() {
    if (_busy || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Widget _key({required Key key, required String label, Widget? child, VoidCallback? onTap}) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: SizedBox(
      width: 76,
      height: 76,
      child: Material(
        color: onTap == null ? const Color(0x00000000) : AppColors.raised,
        shape: const CircleBorder(),
        child: InkWell(
          key: key,
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Center(child: child ?? Text(label, style: AppFonts.inter(size: 26, weight: FontWeight.w500))),
        ),
      ),
    ),
  );

  Widget _digitKey(String d) => _key(key: ValueKey('pin-key-$d'), label: d, onTap: widget.enabled ? () => _digit(d) : null);

  @override
  Widget build(BuildContext context) {
    final rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
    ];
    final bio = widget.biometricIcon;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(header: true, child: Text(widget.title, textAlign: TextAlign.center, style: AppText.routeTitle)),
        if (widget.subtitle != null) ...[const SizedBox(height: 6), Text(widget.subtitle!, textAlign: TextAlign.center, style: AppText.body)],
        const SizedBox(height: 22),
        Semantics(
          label: '${_pin.length} de $kAppLockPinLength dígitos',
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < kAppLockPinLength; i++)
                Container(
                  key: ValueKey('pin-dot-$i'),
                  width: 14,
                  height: 14,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < _pin.length ? AppColors.accent : const Color(0x00000000),
                    border: Border.all(color: i < _pin.length ? AppColors.accent : AppColors.muted, width: 1.5),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 36,
          child: widget.error == null
              ? null
              : Semantics(
                  liveRegion: true,
                  child: Text(widget.error!, key: const ValueKey('pin-error'), textAlign: TextAlign.center, style: AppFonts.inter(size: 13, color: AppColors.danger)),
                ),
        ),
        const SizedBox(height: 8),
        for (final r in rows) ...[
          Row(mainAxisSize: MainAxisSize.min, children: [for (final d in r) Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: _digitKey(d))]),
          const SizedBox(height: 14),
        ],
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: bio == null
                  ? const SizedBox(width: 76, height: 76)
                  : _key(
                      key: const ValueKey('pin-biometric'),
                      label: widget.biometricLabel ?? 'Biometría',
                      onTap: widget.onBiometric,
                      child: Icon(bio, size: 30, color: AppColors.accent),
                    ),
            ),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: _digitKey('0')),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _key(
                key: const ValueKey('pin-backspace'),
                label: 'Borrar',
                onTap: _pin.isEmpty ? null : _backspace,
                child: Icon(Icons.backspace_outlined, size: 24, color: AppColors.secondary),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// "Face ID", "Touch ID", "huella" or "biometría" for [k] on this platform.
String biometricLabel(BiometricKind k, {required bool ios}) => switch (k) {
  BiometricKind.face => ios ? 'Face ID' : 'reconocimiento facial',
  BiometricKind.fingerprint => ios ? 'Touch ID' : 'huella',
  _ => 'biometría',
};

IconData biometricIcon(BiometricKind k) => k == BiometricKind.face ? Icons.face : Icons.fingerprint;

/// "Espera 0:30" for the time left until [until].
String pinWaitText(DateTime until, DateTime now) {
  final s = (until.difference(now).inMilliseconds / 1000).ceil().clamp(0, 999999);
  final m = s ~/ 60;
  final h = m ~/ 60;
  final mm = h > 0 ? (m % 60).toString().padLeft(2, '0') : '$m';
  final ss = (s % 60).toString().padLeft(2, '0');
  return 'Demasiados intentos. Espera ${h > 0 ? '$h:' : ''}$mm:$ss';
}
