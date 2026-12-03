// The platform device key over MethodChannel('agentd/devicekey'): Android
// Keystore (StrongBox or TEE) and iOS Secure Enclave. The native side only
// does key operations; the kid is computed here from the SPKI.
//
// Methods (no arguments unless noted):
//  - current -> null | {spki: bytes (SPKI DER), hw: bool, level: String}
//  - ensure  -> {spki, hw, level} (creates the key if missing)
//  - sign {message: bytes} -> bytes (DER ES256 over SHA-256(message))
//  - delete  -> null
// Errors: PlatformException code no_key | keystore | bad_args.

import 'package:flutter/services.dart';

import 'device_key.dart';
import 'errors.dart';

/// [DeviceKeyPort] backed by the platform keystore.
class ChannelDeviceKey implements DeviceKeyPort {
  ChannelDeviceKey({MethodChannel? channel}) : _ch = channel ?? const MethodChannel(channelName);

  static const channelName = 'agentd/devicekey';

  final MethodChannel _ch;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw DeviceKeyException(e.code, e.message ?? '');
    } on MissingPluginException {
      throw const DeviceKeyException('unsupported', 'no device key on this platform');
    }
  }

  DeviceKeyInfo _info(Object? v) {
    if (v is! Map) throw const DeviceKeyException('bad_key', 'unexpected reply');
    final spki = v['spki'];
    final hw = v['hw'];
    final level = v['level'];
    if (spki is! Uint8List || hw is! bool || level is! String) {
      throw const DeviceKeyException('bad_key', 'unexpected reply');
    }
    try {
      return DeviceKeyInfo.fromSpki(spki, hw: hw, level: level);
    } on TeamKeyException catch (e) {
      throw DeviceKeyException('bad_key', e.message);
    }
  }

  @override
  Future<DeviceKeyInfo?> current() async {
    final v = await _call<Object?>('current');
    return v == null ? null : _info(v);
  }

  @override
  Future<DeviceKeyInfo> ensure() async => _info(await _call<Object?>('ensure'));

  @override
  Future<Uint8List> sign(Uint8List message) async {
    final v = await _call<Object?>('sign', {'message': message});
    if (v is! Uint8List) throw const DeviceKeyException('bad_key', 'unexpected signature reply');
    return v;
  }

  @override
  Future<void> delete() => _call<Object?>('delete');
}
