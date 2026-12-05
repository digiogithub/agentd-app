// Platform side of the app lock: the biometric prompt (local_auth: Android
// BiometricPrompt, which needs MainActivity to be a FlutterFragmentActivity,
// and iOS LocalAuthentication) and the "screen turned off" events of channel
// `agentd/screen` (Android ACTION_SCREEN_OFF, iOS protected data going away
// when the device locks). Decisions live in ui/app_lock.dart.

import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';

import '../core/contracts.dart';
import '../data/app_lock_repository.dart';

class LocalAuthBiometrics implements BiometricPort {
  LocalAuthBiometrics([LocalAuthentication? auth]) : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  @override
  Future<BiometricKind> kind() async {
    if (!await _auth.canCheckBiometrics) return BiometricKind.none;
    final types = await _auth.getAvailableBiometrics();
    if (types.isEmpty) return BiometricKind.none;
    if (types.contains(BiometricType.face)) return BiometricKind.face;
    if (types.contains(BiometricType.fingerprint)) return BiometricKind.fingerprint;
    return BiometricKind.other;
  }

  @override
  Future<bool> authenticate(String reason) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: true,
        persistAcrossBackgrounding: true,
        authMessages: const [
          AndroidAuthMessages(signInTitle: 'Desbloquear agentd', cancelButton: 'Usar PIN'),
          IOSAuthMessages(cancelButton: 'Cancelar', localizedFallbackTitle: 'Usar PIN'),
        ],
      );
    } on LocalAuthException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// One event each time the screen turns off (iOS: the device locks).
Stream<void> screenOffEvents() {
  if (!Platform.isAndroid && !Platform.isIOS) return const Stream.empty();
  return const EventChannel('agentd/screen').receiveBroadcastStream().where((e) => e == 'off').map((_) {}).handleError((Object _) {});
}
