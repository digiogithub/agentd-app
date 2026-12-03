import Flutter
import Foundation
import Security

/// Channel `agentd/devicekey`: the team device key (ES256, P-256), one per
/// app install. Secure Enclave when available (level "se"), else a software
/// keychain key (level "software", e.g. the simulator). Never exported, no
/// user-presence binding. Swift only does key operations; the kid and every
/// decision live in Dart (lib/src/team/device_key_channel.dart).
///
/// Dart -> iOS:
///  - current -> nil | {spki: bytes, hw: bool, level: se|software}
///  - ensure  -> {spki, hw, level} (creates the key if missing)
///  - sign {message: bytes} -> DER ECDSA signature over SHA-256(message)
///  - delete  -> nil
/// Errors: no_key (sign without a key), keystore, bad_args.
final class DeviceKeyChannel: NSObject, FlutterPlugin {
  static let name = "agentd/devicekey"
  private static let tag = "dev.digio.agentd_app.team_device_key_v1".data(using: .utf8)!

  /// Fixed DER prefix of a P-256 SubjectPublicKeyInfo (uncompressed point).
  private static let spkiPrefix: [UInt8] = [
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
    0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
  ]

  private let queue = DispatchQueue(label: "agentd.devicekey")

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(DeviceKeyChannel(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    var message: Data?
    switch call.method {
    case "current", "ensure", "delete":
      break
    case "sign":
      guard let args = call.arguments as? [String: Any],
            let m = args["message"] as? FlutterStandardTypedData else {
        result(FlutterError(code: "bad_args", message: "message is missing", details: nil))
        return
      }
      message = m.data
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    queue.async {
      let reply: Any?
      do {
        switch call.method {
        case "current":
          reply = try self.current()
        case "ensure":
          reply = try self.current() ?? self.create()
        case "sign":
          reply = FlutterStandardTypedData(bytes: try self.sign(message!))
        default:
          self.delete()
          reply = nil
        }
      } catch KeyError.noKey {
        DispatchQueue.main.async { result(FlutterError(code: "no_key", message: "no device key", details: nil)) }
        return
      } catch {
        DispatchQueue.main.async { result(FlutterError(code: "keystore", message: "\(error)", details: nil)) }
        return
      }
      DispatchQueue.main.async { result(reply) }
    }
  }

  private enum KeyError: Error {
    case noKey
    case status(OSStatus)
    case cf(String)
  }

  private func query() -> [String: Any] {
    [
      kSecClass as String: kSecClassKey,
      kSecAttrApplicationTag as String: Self.tag,
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecReturnRef as String: true,
    ]
  }

  /// The private key and whether it lives in the Secure Enclave.
  private func load() throws -> (SecKey, Bool)? {
    var q = query()
    q[kSecReturnAttributes as String] = true
    var item: CFTypeRef?
    let st = SecItemCopyMatching(q as CFDictionary, &item)
    if st == errSecItemNotFound { return nil }
    guard st == errSecSuccess, let dict = item as? [String: Any], let ref = dict[kSecValueRef as String] else {
      throw KeyError.status(st)
    }
    let key = ref as! SecKey
    let token = dict[kSecAttrTokenID as String] as? String
    return (key, token == (kSecAttrTokenIDSecureEnclave as String))
  }

  private func info(_ key: SecKey, se: Bool) throws -> [String: Any] {
    guard let pub = SecKeyCopyPublicKey(key) else { throw KeyError.cf("no public key") }
    var err: Unmanaged<CFError>?
    guard let raw = SecKeyCopyExternalRepresentation(pub, &err) as Data? else {
      throw KeyError.cf(err.map { "\($0.takeRetainedValue())" } ?? "public key export")
    }
    // raw is the 65-byte X9.63 uncompressed point.
    var spki = Data(Self.spkiPrefix)
    spki.append(raw)
    return [
      "spki": FlutterStandardTypedData(bytes: spki),
      "hw": se,
      "level": se ? "se" : "software",
    ]
  }

  private func current() throws -> [String: Any]? {
    guard let loaded = try load() else { return nil }
    return try info(loaded.0, se: loaded.1)
  }

  private func create() throws -> [String: Any] {
    if let key = try? generate(secureEnclave: true) {
      return try info(key, se: true)
    }
    // No Secure Enclave (simulator, old devices): a software keychain key.
    return try info(try generate(secureEnclave: false), se: false)
  }

  private func generate(secureEnclave: Bool) throws -> SecKey {
    var attrs: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeySizeInBits as String: 256,
      kSecPrivateKeyAttrs as String: [
        kSecAttrIsPermanent as String: true,
        kSecAttrApplicationTag as String: Self.tag,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      ] as [String: Any],
    ]
    if secureEnclave {
      attrs[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
    }
    var err: Unmanaged<CFError>?
    guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err) else {
      throw KeyError.cf(err.map { "\($0.takeRetainedValue())" } ?? "key generation")
    }
    return key
  }

  private func sign(_ message: Data) throws -> Data {
    guard let key = try load()?.0 else { throw KeyError.noKey }
    var err: Unmanaged<CFError>?
    guard let sig = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, &err) as Data? else {
      throw KeyError.cf(err.map { "\($0.takeRetainedValue())" } ?? "sign")
    }
    return sig
  }

  private func delete() {
    let q: [String: Any] = [
      kSecClass as String: kSecClassKey,
      kSecAttrApplicationTag as String: Self.tag,
    ]
    SecItemDelete(q as CFDictionary)
  }
}
