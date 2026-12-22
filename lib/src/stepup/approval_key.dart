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
  const ApprovalKeyInfo({required this.kid, required this.spki, required this.level, this.chain = const []});

  /// Builds the info from the SPKI DER; the kid is computed here, never taken
  /// from the platform. Throws [ApprovalKeyException] `bad_key`.
  factory ApprovalKeyInfo.fromSpki(Uint8List spki, {required String level, List<Uint8List> chain = const []}) {
    try {
      parseP256Spki(spki);
    } on TeamException catch (e) {
      throw ApprovalKeyException('bad_key', e.message);
    }
    return ApprovalKeyInfo(kid: kidFromSpki(spki), spki: spki, level: level, chain: chain);
  }

  final String kid;

  /// SPKI DER of the P-256 public key.
  final Uint8List spki;

  /// strongbox | tee | se | software (software only from the test key).
  final String level;

  bool get hardware => level == 'strongbox' || level == 'tee' || level == 'se';

  /// The key attestation chain (DER, leaf first) when the key was just made
  /// by [ApprovalKeyPort.create]; empty otherwise.
  final List<Uint8List> chain;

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
/// One key per enrolled broker: [slot] is the broker's kid, optionally with
/// a `-<suffix>` (a re-enrolment makes its key beside the working one); ""
/// is the debug screen's key.
abstract class ApprovalKeyPort {
  /// The key, or null when there is none.
  Future<ApprovalKeyInfo?> current({String slot = ''});

  /// Creates the key if missing (idempotent). Refuses a software key.
  Future<ApprovalKeyInfo> ensure({String slot = ''});

  /// Makes a NEW key for [slot] (the old one is deleted) whose attestation
  /// carries [challenge] (32 bytes: SHA-256 of the enrolment code). The
  /// result has the attestation chain.
  Future<ApprovalKeyInfo> create({required String slot, required Uint8List challenge});

  /// DER ES256 over SHA-256([message]) after a biometric prompt showing
  /// [title] and [subtitle]. One prompt per signature.
  Future<Uint8List> sign(Uint8List message, {required String title, String subtitle = '', String slot = ''});

  Future<void> delete({String slot = ''});
}

/// [ApprovalKeyPort] over MethodChannel('agentd/approvalkey').
///
/// Methods (all take `slot`): `current` -> null | {spki, level}; `ensure`
/// -> {spki, level}; `create` {challenge} -> {spki, level, chain};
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
    final chain = v['chain'];
    if (spki is! Uint8List || level is! String) throw const ApprovalKeyException('bad_key', 'unexpected reply');
    final info = ApprovalKeyInfo.fromSpki(spki, level: level, chain: [if (chain is List) for (final c in chain) if (c is Uint8List) c]);
    if (!info.hardware) throw const ApprovalKeyException('software_key');
    return info;
  }

  @override
  Future<ApprovalKeyInfo?> current({String slot = ''}) async {
    final v = await _call<Object?>('current', {'slot': slot});
    return v == null ? null : _info(v);
  }

  @override
  Future<ApprovalKeyInfo> ensure({String slot = ''}) async => _info(await _call<Object?>('ensure', {'slot': slot}));

  @override
  Future<ApprovalKeyInfo> create({required String slot, required Uint8List challenge}) async =>
      _info(await _call<Object?>('create', {'slot': slot, 'challenge': challenge}));

  @override
  Future<Uint8List> sign(Uint8List message, {required String title, String subtitle = '', String slot = ''}) async {
    final v = await _call<Object?>('sign', {'slot': slot, 'message': message, 'title': title, 'subtitle': subtitle});
    if (v is! Uint8List) throw const ApprovalKeyException('bad_key', 'unexpected signature reply');
    return v;
  }

  @override
  Future<void> delete({String slot = ''}) => _call<Object?>('delete', {'slot': slot});
}

/// In-memory approval keys for tests and the fake UI (level software: the
/// real flow never accepts it), one per slot. [error] makes the next [sign]
/// fail with that code; [challenges] records what [create] was given.
class SoftwareApprovalKey implements ApprovalKeyPort {
  SoftwareApprovalKey({Uint8List? privateScalar}) : _first = privateScalar;

  final Uint8List? _first;
  final Map<String, SoftwareDeviceKey> _keys = {};
  final List<Uint8List> challenges = [];
  String? error;
  int prompts = 0;

  /// The slot of the last signature.
  String? lastSlot;

  SoftwareDeviceKey _key(String slot) => _keys.putIfAbsent(slot, () => SoftwareDeviceKey(privateScalar: _keys.isEmpty ? _first : null));

  @override
  Future<ApprovalKeyInfo?> current({String slot = ''}) async {
    final k = await _keys[slot]?.current();
    return k == null ? null : ApprovalKeyInfo.fromSpki(k.spki, level: 'software');
  }

  @override
  Future<ApprovalKeyInfo> ensure({String slot = ''}) async => ApprovalKeyInfo.fromSpki((await _key(slot).ensure()).spki, level: 'software');

  @override
  Future<ApprovalKeyInfo> create({required String slot, required Uint8List challenge}) async {
    challenges.add(challenge);
    await _keys.remove(slot)?.delete();
    _keys[slot] = SoftwareDeviceKey();
    final k = await _keys[slot]!.ensure();
    return ApprovalKeyInfo.fromSpki(k.spki, level: 'software', chain: [Uint8List.fromList(const [0x30, 0x00])]);
  }

  @override
  Future<Uint8List> sign(Uint8List message, {required String title, String subtitle = '', String slot = ''}) async {
    prompts++;
    lastSlot = slot;
    final e = error;
    if (e != null) {
      error = null;
      throw ApprovalKeyException(e);
    }
    final k = _keys[slot];
    if (k == null || await k.current() == null) throw const ApprovalKeyException('no_key');
    return k.sign(message);
  }

  @override
  Future<void> delete({String slot = ''}) async => _keys.remove(slot)?.delete();
}
