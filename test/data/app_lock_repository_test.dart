// The app lock store: PIN hashed with a salt, wrong PINs counted and waited
// for across restarts, a record left by an earlier install dropped.

import 'dart:convert';

import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/app_lock_repository.dart';
import 'package:flutter_test/flutter_test.dart';

class _Bio implements BiometricPort {
  bool answer = true;
  bool throws = false;
  @override
  Future<BiometricKind> kind() async => throws ? throw StateError('x') : BiometricKind.face;
  @override
  Future<bool> authenticate(String reason) async => throws ? throw StateError('x') : answer;
}

void main() {
  late MemoryKeyValueStore secrets;
  late MemoryKeyValueStore prefs;
  late DateTime now;
  SecureAppLockRepository repo({BiometricPort? bio}) => SecureAppLockRepository(secrets: secrets, prefs: prefs, biometrics: bio, now: () => now, iterations: 1000);

  setUp(() {
    secrets = MemoryKeyValueStore();
    prefs = MemoryKeyValueStore();
    now = DateTime.utc(2026, 12, 5, 10);
  });

  test('off until a PIN is set; the PIN is stored hashed, never in clear', () async {
    final r = repo();
    expect((await r.status()).enabled, isFalse);
    expect((await r.checkPin('000000')).ok, isTrue); // nothing to check
    await r.setPin('482915', biometrics: true);
    final s = await r.status();
    expect((s.enabled, s.biometrics, s.failures), (true, true, 0));
    final raw = secrets.values[SecureAppLockRepository.recordKey]!;
    expect(raw.contains('482915'), isFalse);
    expect((jsonDecode(raw) as Map)['iter'], 1000);
    expect((await r.checkPin('482915')).ok, isTrue);
    expect((await r.checkPin('482916')).ok, isFalse);
  });

  test('only six digits', () async {
    final r = repo();
    for (final bad in ['12345', '1234567', '12a456', '']) {
      expect(() => r.setPin(bad, biometrics: false), throwsArgumentError, reason: bad);
    }
  });

  test('five wrong PINs make the next try wait, even after a restart; a right one resets', () async {
    var r = repo();
    await r.setPin('482915', biometrics: false);
    for (var i = 1; i <= 4; i++) {
      final c = await r.checkPin('000000');
      expect((c.ok, c.failures, c.retryAt), (false, i, null));
    }
    final fifth = await r.checkPin('000000');
    expect(fifth.retryAt, now.add(const Duration(seconds: 30)));

    // A new instance (the app was killed) keeps the wait; the right PIN is
    // not even checked during it.
    r = repo();
    expect((await r.status()).failures, 5);
    final during = await r.checkPin('482915');
    expect((during.ok, during.retryAt), (false, now.add(const Duration(seconds: 30))));

    now = now.add(const Duration(seconds: 31));
    final sixth = await r.checkPin('111111');
    expect(sixth.retryAt, now.add(const Duration(minutes: 1)));
    now = now.add(const Duration(minutes: 2));
    expect((await r.checkPin('482915')).ok, isTrue);
    final s = await r.status();
    expect((s.failures, s.retryAt), (0, null));
  });

  test('the wait grows to an hour', () {
    expect([for (var i = 4; i <= 10; i++) pinRetryDelay(i).inSeconds], [0, 30, 60, 300, 900, 3600, 3600]);
  });

  test('a record from an earlier install (Keychain kept, preferences wiped) is dropped', () async {
    await repo().setPin('482915', biometrics: false);
    prefs.values.clear(); // reinstall
    expect((await repo().status()).enabled, isFalse);
    expect(secrets.values.containsKey(SecureAppLockRepository.recordKey), isFalse);
  });

  test('a broken record counts as no lock', () async {
    await repo().status(); // creates the install id
    secrets.values[SecureAppLockRepository.recordKey] = '{not json';
    expect((await repo().status()).enabled, isFalse);
  });

  test('biometrics on and off, disable forgets the PIN', () async {
    final r = repo();
    await r.setPin('482915', biometrics: false);
    await r.setBiometrics(true);
    expect((await r.status()).biometrics, isTrue);
    expect((await r.checkPin('482915')).ok, isTrue); // the PIN still works
    await r.disable();
    expect((await r.status()).enabled, isFalse);
    await r.setBiometrics(true); // no lock: nothing to change
    expect((await r.status()).enabled, isFalse);
  });

  test('the biometric prompt never throws', () async {
    final bio = _Bio();
    final r = repo(bio: bio);
    expect(await r.biometricKind(), BiometricKind.face);
    expect(await r.authenticate('x'), isTrue);
    bio.answer = false;
    expect(await r.authenticate('x'), isFalse);
    bio.throws = true;
    expect(await r.biometricKind(), BiometricKind.none);
    expect(await r.authenticate('x'), isFalse);
    expect(await repo().biometricKind(), BiometricKind.none);
  });
}
