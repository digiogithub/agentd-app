// The lock screen, drawn above the navigator (MaterialApp.builder) so it also
// covers dialogs and sheets. The app below stays mounted but cannot be
// touched, focused or read by a screen reader. Biometrics are offered when
// the screen shows and each time the app comes back from the background;
// the PIN always works.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../app_lock.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/pin_pad.dart';

/// Wraps the navigator: the app, and the lock screen on top while locked.
class AppLockGate extends ConsumerWidget {
  const AppLockGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locked = ref.watch(appLockProvider.select((s) => s.locked));
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: locked,
          child: ExcludeSemantics(excluding: locked, child: IgnorePointer(ignoring: locked, child: child)),
        ),
        if (locked) const AppLockScreen(),
      ],
    );
  }
}

class AppLockScreen extends ConsumerStatefulWidget {
  const AppLockScreen({super.key});

  @override
  ConsumerState<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends ConsumerState<AppLockScreen> with WidgetsBindingObserver {
  String? _error;
  DateTime? _retryAt;
  Timer? _tick;
  bool _checking = false;
  bool _prompting = false;
  bool _away = false;
  BiometricKind _kind = BiometricKind.none;

  AppLockRepository get _repo => ref.read(appLockRepositoryProvider);
  DateTime _now() => ref.read(appLockClockProvider)();
  bool get _waiting => _retryAt != null && _now().isBefore(_retryAt!);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  Future<void> _load() async {
    final s = await _repo.status();
    final kind = s.biometrics ? await _repo.biometricKind() : BiometricKind.none;
    if (!mounted) return;
    setState(() => _kind = kind);
    _wait(s.retryAt);
    // Locked while on screen (the app started): offer biometrics now; locked
    // in the background: when the app comes back.
    final life = WidgetsBinding.instance.lifecycleState;
    if (life == null || life == AppLifecycleState.resumed) unawaited(_biometric());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        _away = true;
      case AppLifecycleState.resumed:
        // Only after a real trip to the background: a failed Face ID passes
        // through inactive and must not prompt again in a loop.
        if (_away) unawaited(_biometric());
        _away = false;
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  void _wait(DateTime? until) {
    _tick?.cancel();
    _retryAt = until;
    if (!_waiting) {
      _retryAt = null;
      return;
    }
    setState(() => _error = pinWaitText(until!, _now()));
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_waiting) {
        setState(() => _error = pinWaitText(_retryAt!, _now()));
      } else {
        t.cancel();
        setState(() {
          _retryAt = null;
          _error = null;
        });
      }
    });
  }

  Future<void> _biometric() async {
    if (_prompting || _kind == BiometricKind.none || !ref.read(appLockProvider).locked) return;
    _prompting = true;
    final ok = await _repo.authenticate('Desbloquea agentd para seguir');
    _prompting = false;
    if (ok && mounted) ref.read(appLockProvider.notifier).unlock();
  }

  Future<void> _submit(String pin) async {
    if (_checking || _waiting) return;
    setState(() => _checking = true);
    final r = await _repo.checkPin(pin);
    if (!mounted) return;
    setState(() => _checking = false);
    if (r.ok) {
      ref.read(appLockProvider.notifier).unlock();
      return;
    }
    if (r.retryAt != null && _now().isBefore(r.retryAt!)) {
      _wait(r.retryAt);
    } else {
      final left = 5 - r.failures;
      setState(() => _error = left > 0 && left < 3 ? 'PIN incorrecto. Te quedan $left intentos antes de esperar' : 'PIN incorrecto');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = Platform.isIOS;
    return Material(
      key: const ValueKey('app-lock-screen'),
      color: AppColors.bg,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, size: 34, color: AppColors.accent),
                const SizedBox(height: 14),
                PinPad(
                  title: 'agentd está bloqueada',
                  subtitle: _kind == BiometricKind.none ? 'Escribe tu PIN' : 'Usa ${biometricLabel(_kind, ios: ios)} o escribe tu PIN',
                  error: _error,
                  enabled: !_checking && !_waiting,
                  onCompleted: _submit,
                  biometricIcon: _kind == BiometricKind.none ? null : biometricIcon(_kind),
                  biometricLabel: 'Usar ${biometricLabel(_kind, ios: ios)}',
                  onBiometric: _kind == BiometricKind.none ? null : () => unawaited(_biometric()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
