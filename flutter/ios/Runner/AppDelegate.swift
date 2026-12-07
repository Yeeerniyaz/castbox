import UIKit
import Flutter
import AVFoundation
import Security

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var deviceIdChannelRegistered = false

  private func getPersistentDeviceId() -> String {
    let service = "kz.yeee.castbox.device_id"
    let account = "device_id"
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var item: CFTypeRef?
    if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
       let data = item as? Data,
       let existing = String(data: data, encoding: .utf8),
       existing.count >= 6 {
      return existing
    }
    let fresh = UUID().uuidString.lowercased()
    if let data = fresh.data(using: .utf8) {
      let addQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        kSecValueData as String: data
      ]
      SecItemAdd(addQuery as CFDictionary, nil)
    }
    return fresh
  }

  private func registerDeviceIdChannelIfNeeded() {
    if deviceIdChannelRegistered { return }
    guard let controller = self.window?.rootViewController as? FlutterViewController else {
      return
    }
    deviceIdChannelRegistered = true
    let channel = FlutterMethodChannel(
      name: "castbox/device_id",
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "getDeviceId" {
        result(self?.getPersistentDeviceId() ?? "")
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      // Mix remote audio with other apps while still respecting silent mode.
      try AVAudioSession.sharedInstance().setCategory(.ambient)
    } catch {
      NSLog("Failed to configure audio mixing: %@", error.localizedDescription)
    }
    dummyMethodToEnforceBundling();
    let ok = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    registerDeviceIdChannelIfNeeded()
    return ok
  }

  // With the UIScene life cycle, the FlutterViewController only exists once the scene
  // connects, and FlutterAppDelegate reaches its engine through `window`. A launch URL
  // also arrives with the scene instead of in launchOptions, so forward it to plugins here.
  func sceneWillConnect(window: UIWindow?, launchURL: URL?) {
    self.window = window
    GeneratedPluginRegistrant.register(with: self)
    registerDeviceIdChannelIfNeeded()
    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let launchURL = launchURL {
      launchOptions[.url] = launchURL
    }
    _ = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
  }
    
  public func dummyMethodToEnforceBundling() {
      dummy_method_to_enforce_bundling();
    session_get_rgba(nil, 0);
  }
}
