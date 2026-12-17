import Flutter
import UIKit

/// The headless Flutter engine of the CarPlay client: Dart entry point
/// `carMain` (lib/main.dart -> lib/src/car/car_bridge.dart), with its own
/// repositories and connections, separate from the app's, as `CarEngine.kt`
/// on Android. Channel `agentd/car` (protocol at the top of car_bridge.dart).
///
/// Started when a CarPlay scene connects; stopped when no CarPlay scene has
/// been connected for two minutes. Main thread only.
final class CarEngine {
  static let shared = CarEngine()

  private static let idleStop: TimeInterval = 120

  private var engine: FlutterEngine?
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var queue: [() -> Void] = []
  private var listeners: [UUID: () -> Void] = [:]
  private var sessions = 0
  private var stopWork: DispatchWorkItem?

  /// The last Panel snapshot from Dart (nil before the first one).
  private(set) var snapshot: [String: Any]?

  var running: Bool { engine != nil }

  /// A CarPlay scene connected.
  func sessionStarted() {
    sessions += 1
    stopWork?.cancel()
    stopWork = nil
    ensure()
  }

  /// A CarPlay scene disconnected: the engine stops after a while without one.
  func sessionEnded() {
    sessions = max(0, sessions - 1)
    guard sessions == 0 else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.sessions == 0 else { return }
      self.stop()
    }
    stopWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleStop, execute: work)
  }

  /// Called on every new snapshot; returns a token for [removeListener].
  func addListener(_ l: @escaping () -> Void) -> UUID {
    let id = UUID()
    listeners[id] = l
    return id
  }

  func removeListener(_ id: UUID) {
    listeners[id] = nil
  }

  /// Calls Dart once it is ready. [onError] gets the Spanish message of a
  /// refusal (`PlatformException(code: refused)`).
  func call(_ method: String, _ args: Any? = nil, onResult: @escaping (Any?) -> Void = { _ in }, onError: @escaping (String) -> Void = { _ in }) {
    ensure()
    let send = { [weak self] in
      guard let ch = self?.channel else {
        onError("agentd no está en marcha")
        return
      }
      ch.invokeMethod(method, arguments: args) { result in
        if let e = result as? FlutterError {
          onError(e.message ?? "No se pudo")
        } else if (result as AnyObject) === FlutterMethodNotImplemented {
          onError("No disponible")
        } else {
          onResult(result)
        }
      }
    }
    if ready { send() } else { queue.append(send) }
  }

  private func ensure() {
    guard engine == nil else { return }
    let e = FlutterEngine(name: "agentd-car", project: nil, allowHeadlessExecution: true)
    guard e.run(withEntrypoint: "carMain") else { return }
    GeneratedPluginRegistrant.register(with: e)
    let ch = FlutterMethodChannel(name: "agentd/car", binaryMessenger: e.binaryMessenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "ready":
        self.ready = true
        let pending = self.queue
        self.queue = []
        pending.forEach { $0() }
      case "snapshot":
        self.snapshot = call.arguments as? [String: Any]
        self.listeners.values.forEach { $0() }
      case "notify", "cancel":
        // CarPlay shows no app notifications without SiriKit messaging: not yet.
        break
      default:
        return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
    engine = e
    channel = ch
  }

  private func stop() {
    channel?.setMethodCallHandler(nil)
    engine?.destroyContext()
    engine = nil
    channel = nil
    ready = false
    queue = []
    snapshot = nil
  }
}
