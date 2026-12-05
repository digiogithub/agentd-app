import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Team device key (`agentd/devicekey`): key operations only.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviceKeyChannel") {
      DeviceKeyChannel.register(with: registrar)
    }
    // App lock (`agentd/screen`): "off" when the device locks.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ScreenEvents") {
      FlutterEventChannel(name: "agentd/screen", binaryMessenger: registrar.messenger())
        .setStreamHandler(ScreenEvents.shared)
    }
  }
}

/// Events `agentd/screen`: "off" when protected data becomes unavailable
/// (the device locked). The app lock decides in Dart.
final class ScreenEvents: NSObject, FlutterStreamHandler {
  static let shared = ScreenEvents()
  private var observer: NSObjectProtocol?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stop()
    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main
    ) { _ in events("off") }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func stop() {
    if let o = observer { NotificationCenter.default.removeObserver(o) }
    observer = nil
  }
}
