// App lock storage. The PIN is kept as PBKDF2-HMAC-SHA256 with a random salt
// in secure storage, next to the count of wrong PINs and the time of the next
// allowed try, so killing the app does not reset a wait. Biometrics only gate
// the UI: the keys stay where they are (Keystore / Keychain).
//
// A random install id in plain preferences ties the record to this install.
// iOS keeps the Keychain across a reinstall while preferences go: a lock left
// by an earlier install (its PIN maybe forgotten) is dropped, like the hosts.
//
// Never logs a PIN or its hash.

import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/contracts.dart';

/// A string key-value store (secure storage, preferences, memory in tests).
abstract class KeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class SecureKeyValueStore implements KeyValueStore {
  const SecureKeyValueStore([this._s = const FlutterSecureStorage()]);
  final FlutterSecureStorage _s;
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class PrefsKeyValueStore implements KeyValueStore {
  PrefsKeyValueStore([SharedPreferencesAsync? prefs]) : _p = prefs ?? SharedPreferencesAsync();
  final SharedPreferencesAsync _p;
  @override
  Future<String?> read(String key) => _p.getString(key);
  @override
  Future<void> write(String key, String value) => _p.setString(key, value);
  @override
  Future<void> delete(String key) => _p.remove(key);
}

/// The platform's biometric prompt (local_auth on devices).
abstract class BiometricPort {
  Future<BiometricKind> kind();

  /// True when the user passed; false on cancel or error (never throws).
  Future<bool> authenticate(String reason);
}

class NoBiometrics implements BiometricPort {
  const NoBiometrics();
  @override
  Future<BiometricKind> kind() async => BiometricKind.none;
  @override
  Future<bool> authenticate(String reason) async => false;
}

class SecureAppLockRepository implements AppLockRepository {
  SecureAppLockRepository({KeyValueStore? secrets, KeyValueStore? prefs, BiometricPort? biometrics, DateTime Function()? now, this.iterations = 100000, Random? random})
    : _secrets = secrets ?? const SecureKeyValueStore(),
      _prefs = prefs ?? PrefsKeyValueStore(),
      _bio = biometrics ?? const NoBiometrics(),
      _now = now ?? DateTime.now,
      _random = random ?? Random.secure();

  static const recordKey = 'agentd.applock.v1';
  static const installKey = 'agentd.install.v1';

  final KeyValueStore _secrets;
  final KeyValueStore _prefs;
  final BiometricPort _bio;
  final DateTime Function() _now;
  final Random _random;

  /// PBKDF2 rounds of a new PIN (a stored PIN keeps its own count).
  final int iterations;

  List<int> _bytes(int n) => [for (var i = 0; i < n; i++) _random.nextInt(256)];

  /// This install's id, created on first use.
  Future<String> _install() async {
    final id = await _prefs.read(installKey);
    if (id != null && id.isNotEmpty) return id;
    final fresh = base64Url.encode(_bytes(12));
    await _prefs.write(installKey, fresh);
    return fresh;
  }

  /// The stored record of this install, or null (none, broken, or left by
  /// an earlier install: then it is deleted).
  Future<Map<String, Object?>?> _read() async {
    final raw = await _secrets.read(recordKey);
    if (raw == null) return null;
    Map<String, Object?>? r;
    try {
      final j = jsonDecode(raw);
      if (j is Map<String, Object?> && j['hash'] is String && j['salt'] is String && j['iter'] is int) r = j;
    } catch (_) {}
    if (r == null || r['install'] != await _install()) {
      await _secrets.delete(recordKey);
      return null;
    }
    return r;
  }

  Future<void> _write(Map<String, Object?> r) => _secrets.write(recordKey, jsonEncode(r));

  static Future<String> _hash(String pin, List<int> salt, int iterations) => Isolate.run(() async {
    final k = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256);
    final key = await k.deriveKeyFromPassword(password: pin, nonce: salt);
    return base64.encode(await key.extractBytes());
  });

  static DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v) : null;

  @override
  Future<AppLockStatus> status() async {
    final r = await _read();
    if (r == null) return const AppLockStatus();
    return AppLockStatus(enabled: true, biometrics: r['bio'] == true, failures: r['failures'] is int ? r['failures'] as int : 0, retryAt: _time(r['retryAt']));
  }

  @override
  Future<void> setPin(String pin, {required bool biometrics}) async {
    if (!validAppLockPin(pin)) throw ArgumentError('the PIN must be $kAppLockPinLength digits');
    final salt = _bytes(16);
    await _write({
      'v': 1,
      'install': await _install(),
      'salt': base64.encode(salt),
      'iter': iterations,
      'hash': await _hash(pin, salt, iterations),
      'bio': biometrics,
      'failures': 0,
    });
  }

  @override
  Future<PinCheck> checkPin(String pin) async {
    final r = await _read();
    if (r == null) return const PinCheck(ok: true);
    final failures = r['failures'] is int ? r['failures'] as int : 0;
    final retryAt = _time(r['retryAt']);
    if (retryAt != null && _now().isBefore(retryAt)) return PinCheck(ok: false, failures: failures, retryAt: retryAt);
    final hash = await _hash(pin, base64.decode(r['salt']! as String), r['iter']! as int);
    if (_same(hash, r['hash']! as String)) {
      if (failures != 0 || retryAt != null) await _write({...r, 'failures': 0}..remove('retryAt'));
      return const PinCheck(ok: true);
    }
    final n = failures + 1;
    final wait = pinRetryDelay(n);
    final next = wait == Duration.zero ? null : _now().add(wait);
    await _write({...r, 'failures': n}..remove('retryAt')..addAll({if (next != null) 'retryAt': next.toIso8601String()}));
    return PinCheck(ok: false, failures: n, retryAt: next);
  }

  /// Constant-time comparison of two base64 hashes.
  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

  @override
  Future<void> setBiometrics(bool on) async {
    final r = await _read();
    if (r == null) return;
    await _write({...r, 'bio': on});
  }

  @override
  Future<void> disable() => _secrets.delete(recordKey);

  @override
  Future<BiometricKind> biometricKind() async {
    try {
      return await _bio.kind();
    } catch (_) {
      return BiometricKind.none;
    }
  }

  @override
  Future<bool> authenticate(String reason) async {
    try {
      return await _bio.authenticate(reason);
    } catch (_) {
      return false;
    }
  }
}
