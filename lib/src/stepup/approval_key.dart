// The step-up approval key (alchemai-sentinel ADR-010): a SECOND P-256 key,
// separate from the team device key, held by the platform keystore and usable
// only after a strong biometric check for each signature. The native side
// (Android: ApprovalKeyChannel.kt) creates and uses it; Dart computes the kid
// and decides everything else. Never logs keys or signatures.


import 'package:flutter/services.dart';

import '../team/codec.dart' show b64urlEncode;
import '../team/device_key.dart' show SoftwareDeviceKey;
import '../team/errors.dart';
import '../team/keys.dart';

/// The public side of the approval key.
class ApprovalKeyInfo {
  const ApprovalKeyInfo({required this.kid, required this.spki, required this.level});

  /// Builds the info from the SPKI DER; the kid is computed here, never taken
  /// from the platform. Throws [ApprovalKeyException] `bad_key`.
  factory ApprovalKeyInfo.fromSpki(Uint8List spki, {required String level}) {
    try {
      parseP256Spki(spki);
    } on TeamException catch (e) {
      throw ApprovalKeyException('bad_key', e.message);
    }
    return ApprovalKeyInfo(kid: kidFromSpki(spki), spki: spki, level: level);
  }

  final String kid;

  /// SPKI DER of the P-256 public key.
  final Uint8List spki;

  /// strongbox | tee | se | software (software only from the test key).
  final String level;

  bool get hardware => level == 'strongbox' || level == 'tee' || level == 'se';

  /// base64url of [spki], for enrolment.
  String get pub => b64urlEncode(spki);
}

/// An approval key failure. Codes:
/// - `cancelled`: the user dismissed the biometric prompt.
/// - `no_biometrics`: no strong biometric is enrolled (create or sign).
/// - `no_biometric_hardware`: the device has no strong biometric sensor, or it
///   is unavailable.
/// - `locked_out`: too many failed attempts; try later or unlock the phone.
/// - `invalidated`: biometrics changed since the key was made; it is unusable
///   and must be deleted, created again and enrolled again.
/// - `software_key`: the platform would only give a software key: refused.
/// - `no_key`, `busy` (a prompt is already open), `keystore`, `biometric`
///   (other prompt errors), `bad_key`, `unsupported` (no native side, e.g.
///   iOS today), `bad_args`.
class ApprovalKeyException implements Exception {
  const ApprovalKeyException(this.code, [this.message = '']);

  final String code;
  final String message;

  /// Spanish text for the UI.
  String get userMessage => switch (code) {
        'cancelled' => 'Cancelado.',
        'no_biometrics' => 'No hay huella ni cara registradas en el teléfono. Regístralas en Ajustes del sistema.',
        'no_biometric_hardware' => 'Este teléfono no tiene un sensor biométrico fuerte disponible.',
        'locked_out' => 'Demasiados intentos fallidos. Desbloquea el teléfono y vuelve a probar.',
        'invalidated' =>
          'La clave de aprobación ya no vale porque cambiaron las huellas o caras registradas. Bórrala, créala de nuevo y vuelve a darla de alta.',
        'software_key' => 'El teléfono no ofrece almacén de claves por hardware: no se puede aprobar desde aquí.',
        'no_key' => 'No hay clave de aprobación. Créala primero.',
        'busy' => 'Ya hay una petición de huella abierta.',
        'unsupported' => 'Este dispositivo aún no admite la clave de aprobación.',
        _ => 'Error de la clave de aprobación ($code).',
      };

  @override
  String toString() => 'ApprovalKeyException($code)${message.isEmpty ? '' : ': $message'}';
}

/// The approval key.
abstract class ApprovalKeyPort {
  /// The key, or null when there is none.
  Future<ApprovalKeyInfo?> current();

  /// Creates the key if missing (idempotent). Refuses a software key.
  Future<ApprovalKeyInfo> ensure();

  /// DER ES256 over SHA-256([message]) after a biometric prompt showing
  /// [title] and [subtitle]. One prompt per signature.
  Future<Uint8List> sign(Uint8List message, {required String title, String subtitle = ''});

  Future<void> delete();
}

/// [ApprovalKeyPort] over MethodChannel('agentd/approvalkey').
///
/// Methods: `current` -> null | {spki, level}; `ensure` -> {spki, level};
/// `sign` {message, title, subtitle} -> DER bytes; `delete` -> null.
/// Errors: PlatformException with the codes of [ApprovalKeyException].
class ChannelApprovalKey implements ApprovalKeyPort {
  ChannelApprovalKey({MethodChannel? channel}) : _ch = channel ?? const MethodChannel(channelName);

  static const channelName = 'agentd/approvalkey';

  final MethodChannel _ch;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw ApprovalKeyException(e.code, e.message ?? '');
    } on MissingPluginException {
      throw const ApprovalKeyException('unsupported', 'no approval key on this platform');
    }
  }

  ApprovalKeyInfo _info(Object? v) {
    if (v is! Map) throw const ApprovalKeyException('bad_key', 'unexpected reply');
    final spki = v['spki'];
    final level = v['level'];
    if (spki is! Uint8List || level is! String) throw const ApprovalKeyException('bad_key', 'unexpected reply');
    final info = ApprovalKeyInfo.fromSpki(spki, level: level);
    if (!info.hardware) throw const ApprovalKeyException('software_key');
    return info;
  }

  @override
  Future<ApprovalKeyInfo?> current() async {
    final v = await _call<Object?>('current');
    return v == null ? null : _info(v);
  }

  @override
  Future<ApprovalKeyInfo> ensure() async => _info(await _call<Object?>('ensure'));

  @override
  Future<Uint8List> sign(Uint8List message, {required String title, String subtitle = ''}) async {
    final v = await _call<Object?>('sign', {'message': message, 'title': title, 'subtitle': subtitle});
    if (v is! Uint8List) throw const ApprovalKeyException('bad_key', 'unexpected signature reply');
    return v;
  }

  @override
  Future<void> delete() => _call<Object?>('delete');
}

/// In-memory approval key for tests and the fake UI (level software: the real
/// flow never accepts it). [error] makes the next [sign] fail with that code.
class SoftwareApprovalKey implements ApprovalKeyPort {
  SoftwareApprovalKey({Uint8List? privateScalar}) : _key = SoftwareDeviceKey(privateScalar: privateScalar);

  final SoftwareDeviceKey _key;
  String? error;
  int prompts = 0;

  @override
  Future<ApprovalKeyInfo?> current() async {
    final k = await _key.current();
    return k == null ? null : ApprovalKeyInfo.fromSpki(k.spki, level: 'software');
  }

  @override
  Future<ApprovalKeyInfo> ensure() async => ApprovalKeyInfo.fromSpki((await _key.ensure()).spki, level: 'software');

  @override
  Future<Uint8List> sign(Uint8List message, {required String title, String subtitle = ''}) async {
    prompts++;
    final e = error;
    if (e != null) {
      error = null;
      throw ApprovalKeyException(e);
    }
    if (await _key.current() == null) throw const ApprovalKeyException('no_key');
    return _key.sign(message);
  }

  @override
  Future<void> delete() => _key.delete();
}
