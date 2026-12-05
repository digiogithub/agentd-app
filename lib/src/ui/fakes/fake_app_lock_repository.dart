// App lock in memory (fakes, tests): the PIN in clear, the same wait rule as
// the real repository, a biometric prompt answering [biometricAnswer].

import '../../core/contracts.dart';

class FakeAppLockRepository implements AppLockRepository {
  FakeAppLockRepository({this.pin, this.biometrics = false, this.kind = BiometricKind.fingerprint, this.biometricAnswer = true, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  String? pin;
  bool biometrics;
  BiometricKind kind;
  bool biometricAnswer;
  int failures = 0;
  DateTime? retryAt;
  final DateTime Function() _now;

  /// Reasons of the biometric prompts shown.
  final List<String> prompts = [];

  @override
  Future<AppLockStatus> status() async => AppLockStatus(enabled: pin != null, biometrics: pin != null && biometrics, failures: failures, retryAt: retryAt);

  @override
  Future<void> setPin(String pin, {required bool biometrics}) async {
    if (!validAppLockPin(pin)) throw ArgumentError('the PIN must be $kAppLockPinLength digits');
    this.pin = pin;
    this.biometrics = biometrics;
    failures = 0;
    retryAt = null;
  }

  @override
  Future<PinCheck> checkPin(String typed) async {
    if (pin == null) return const PinCheck(ok: true);
    final wait = retryAt;
    if (wait != null && _now().isBefore(wait)) return PinCheck(ok: false, failures: failures, retryAt: wait);
    if (typed == pin) {
      failures = 0;
      retryAt = null;
      return const PinCheck(ok: true);
    }
    failures++;
    final d = pinRetryDelay(failures);
    retryAt = d == Duration.zero ? null : _now().add(d);
    return PinCheck(ok: false, failures: failures, retryAt: retryAt);
  }

  @override
  Future<void> setBiometrics(bool on) async => biometrics = on;

  @override
  Future<void> disable() async {
    pin = null;
    biometrics = false;
    failures = 0;
    retryAt = null;
  }

  @override
  Future<BiometricKind> biometricKind() async => kind;

  @override
  Future<bool> authenticate(String reason) async {
    prompts.add(reason);
    return kind != BiometricKind.none && biometricAnswer;
  }
}
