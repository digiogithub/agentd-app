// App lock decisions. With a PIN set the app is locked when it starts, when
// the screen turns off (even in the background) and when it comes back after
// [kAppLockGrace] or more in the background. The lock only covers the UI:
// connections, notifications, voice mode and Android Auto keep running.
// Unlocking (PIN or biometrics) happens in screens/app_lock_screen.dart.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/contracts.dart';
import 'providers.dart';

/// Time in the background after which the app locks on its return.
const Duration kAppLockGrace = Duration(minutes: 1);

class AppLockState {
  const AppLockState({this.enabled = false, this.biometrics = false, this.locked = false});
  final bool enabled;
  final bool biometrics;
  final bool locked;
}

class AppLockNotifier extends Notifier<AppLockState> {
  DateTime? _hiddenAt;

  @override
  AppLockState build() {
    final sub = ref.watch(screenOffProvider).listen((_) => screenOff());
    ref.onDispose(sub.cancel);
    final s = ref.watch(initialAppLockProvider);
    return AppLockState(enabled: s.enabled, biometrics: s.biometrics, locked: s.enabled);
  }

  DateTime _now() => ref.read(appLockClockProvider)();

  /// The app left the screen (paused, hidden): its time away starts.
  void hidden() => _hiddenAt ??= _now();

  /// The app is back: locks if it was away for [kAppLockGrace] or more.
  void resumed() {
    final at = _hiddenAt;
    _hiddenAt = null;
    if (at != null && state.enabled && !_now().isBefore(at.add(kAppLockGrace))) lock();
  }

  void screenOff() {
    if (state.enabled) lock();
  }

  void lock() {
    if (state.enabled && !state.locked) state = AppLockState(enabled: true, biometrics: state.biometrics, locked: true);
  }

  void unlock() {
    _hiddenAt = null;
    if (state.locked) state = AppLockState(enabled: state.enabled, biometrics: state.biometrics, locked: false);
  }

  /// Ajustes changed the lock (PIN set or removed, biometrics): unlocked.
  void configured(AppLockStatus s) => state = AppLockState(enabled: s.enabled, biometrics: s.biometrics);
}

final appLockProvider = NotifierProvider<AppLockNotifier, AppLockState>(AppLockNotifier.new);
