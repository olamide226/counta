import DeviceCheck
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Held for the life of the app: the channel owns the motion manager.
  private var headphoneMotion: HeadphoneMotionChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    headphoneMotion = HeadphoneMotionChannel(messenger: engineBridge.applicationRegistrar.messenger())
    registerDeviceProof(messenger: engineBridge.applicationRegistrar.messenger())
  }

  /// A DeviceCheck token for the free trial: the server asks Apple whether
  /// this device has had it, so a reinstall cannot claim it twice. Nil on a
  /// simulator, where DeviceCheck is not supported.
  private func registerDeviceProof(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.ruachtech.counta/device_proof",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "token" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard DCDevice.current.isSupported else {
        result(nil)
        return
      }
      DCDevice.current.generateToken { data, _ in
        DispatchQueue.main.async { result(data?.base64EncodedString()) }
      }
    }
  }
}
